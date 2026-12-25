import LedgerCore
import SwiftUI

struct LedgerTabView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let onOpenQuickEntry: (EntryMode, TransactionDetail?, UUID?, TransactionDetail?) -> Void

    private enum SearchScope: String, CaseIterable, Identifiable {
        case currentMonth
        case allTime

        var id: String { rawValue }
        var label: String {
            switch self {
            case .currentMonth: "本月"
            case .allTime: "全部时间"
            }
        }
    }

    private struct SalaryEditContext: Identifiable {
        let id = UUID()
        let recordID: UUID
    }

    private struct WorkLogCheckInContext: Identifiable {
        let id = UUID()
        let ledgerID: UUID
        let profiles: [WorkProfile]
        let workDate: String
    }

    @State private var selectedYear: Int
    @State private var selectedMonth: Int

    @State private var activeLedger: Ledger?
    @State private var summary: MonthlySummary?
    @State private var cockpitDashboard: CockpitDashboardSummary?
    @State private var budgetPace: BudgetPace?
    @State private var needsSalarySlip: Bool = false
    @State private var activeWorkProfiles: [WorkProfile] = []
    @State private var unloggedWorkProfiles: [WorkProfile] = []
    @State private var reflectionSummary: SpendReflectionSummary?
    @State private var dueRecurringBills: [UpcomingRecurringBill] = []
    @State private var dashboardCommentary: CompanionCommentary?
    @State private var showSavingsTargetSheet: Bool = false
    @State private var showBudgetEditor: Bool = false
    @State private var showWorkProfileEditor: Bool = false
    @State private var showVoiceConcierge: Bool = false
    @State private var pendingInboxCount: Int = 0
    @State private var transactions: [TransactionDetail] = []
    @State private var categoriesByID: [UUID: LedgerCore.Category] = [:]
    @State private var categories: [LedgerCore.Category] = []
    @State private var accountsByID: [UUID: Account] = [:]
    @State private var accounts: [Account] = []

    @State private var searchText: String = ""
    @State private var searchScope: SearchScope = .currentMonth
    @State private var filterKind: TransactionKind? = nil
    @State private var filterSpendIntent: SpendIntent? = nil
    @State private var filterCategoryID: UUID? = nil
    @State private var filterAccountID: UUID? = nil
    @State private var showFilterRow: Bool = false

    @State private var inspectedDetail: TransactionDetail?
    @State private var pendingQuickEntry: (EntryMode, TransactionDetail?, UUID?, TransactionDetail?)?
    @State private var pendingSalaryEditRecordID: UUID?
    @State private var salaryEditContext: SalaryEditContext?
    @State private var workLogCheckInContext: WorkLogCheckInContext?
    @State private var pendingSalaryDeleteDetail: TransactionDetail?
    @State private var detectedClipboardEntry: DetectedClipboardEntry?
    @State private var clipboardEditText: String?
    @State private var isBatchSelecting: Bool = false
    @State private var selectedBatchIDs: Set<UUID> = []
    @State private var showBatchCategoryPicker: Bool = false
    @State private var showBatchIntentPicker: Bool = false
    @State private var showBatchTagPrompt: Bool = false
    @State private var batchTagInput: String = ""
    @State private var isConfirmingBatchDelete: Bool = false
    @State private var batchStatusMessage: String?
    @State private var errorMessage: String?
    @Environment(\.scenePhase) private var scenePhase

    private static let gregorianCalendar = Calendar(identifier: .gregorian)
    private static let searchLimit = 200

    init(onOpenQuickEntry: @escaping (EntryMode, TransactionDetail?, UUID?, TransactionDetail?) -> Void) {
        self.onOpenQuickEntry = onOpenQuickEntry
        let comps = Self.gregorianCalendar.dateComponents([.year, .month], from: Date())
        _selectedYear = State(initialValue: comps.year ?? 2026)
        _selectedMonth = State(initialValue: comps.month ?? 1)
    }

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    private var isSelectedCurrentMonth: Bool {
        let now = Self.gregorianCalendar.dateComponents([.year, .month], from: Date())
        return now.year == selectedYear && now.month == selectedMonth
    }

    private var selectedYearMonth: String {
        String(format: "%04d-%02d", selectedYear, selectedMonth)
    }

    private var hasFilterValues: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || filterKind != nil
            || filterSpendIntent != nil
            || filterCategoryID != nil
            || filterAccountID != nil
    }

    private var isSearchActive: Bool {
        hasFilterValues || searchScope == .allTime
    }

    private var filterableAccounts: [Account] {
        accounts.filter { $0.type != .receivable }
    }

    private var filterableCategories: [LedgerCore.Category] {
        let roots = categories.filter { $0.parentID == nil }
        let childrenByParent = Dictionary(grouping: categories.filter { $0.parentID != nil }, by: \.parentID)
        var ordered: [LedgerCore.Category] = []
        for root in roots {
            ordered.append(root)
            if let children = childrenByParent[root.id] {
                ordered.append(contentsOf: children)
            }
        }
        let seen = Set(ordered.map(\.id))
        ordered.append(contentsOf: categories.filter { !seen.contains($0.id) })
        return ordered
    }

    private struct DayGroup: Identifiable {
        let id: String
        let title: String
        let items: [TransactionDetail]
        let netExpenseMinor: Int64
    }

    private var dayGroups: [DayGroup] {
        let calendar = Self.gregorianCalendar
        var grouped: [String: [TransactionDetail]] = [:]
        var orderedKeys: [String] = []

        for detail in transactions {
            let date = Date(timeIntervalSince1970: TimeInterval(detail.transaction.occurredAt) / 1000)
            let comps = calendar.dateComponents([.year, .month, .day], from: date)
            let key = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
            if grouped[key] == nil {
                orderedKeys.append(key)
            }
            grouped[key, default: []].append(detail)
        }

        return orderedKeys.map { key in
            let items = grouped[key] ?? []
            let title = Self.dayHeaderTitle(for: key, items: items)
            let expenseSum = items.reduce(Int64(0)) { partial, detail in
                guard detail.transaction.kind == .expense else { return partial }
                let personal = detail.netPaidMinor - detail.pendingReimbursableMinor - detail.transaction.reimbursedMinor
                return partial + max(0, personal)
            }
            return DayGroup(id: key, title: title, items: items, netExpenseMinor: expenseSum)
        }
    }

    var body: some View {
        NavigationStack {
            ledgerMainContent
                .navigationTitle(isBatchSelecting ? "已选 \(selectedBatchIDs.count) 笔" : (activeLedger?.name ?? "明细"))
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        HStack(spacing: 12) {
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    isBatchSelecting.toggle()
                                    if !isBatchSelecting {
                                        selectedBatchIDs.removeAll()
                                    }
                                }
                            } label: {
                                Image(systemName: isBatchSelecting ? "checkmark.circle.fill" : "checklist")
                            }
                            .accessibilityLabel(isBatchSelecting ? "退出批量多选" : "批量多选整理")

                            Button {
                                showVoiceConcierge = true
                            } label: {
                                Image(systemName: "waveform.circle.fill")
                            }
                            .accessibilityLabel("AI 语音财务管家")

                            Button {
                                withAnimation(.snappy(duration: 0.18)) {
                                    environment.isPrivacyMaskEnabled.toggle()
                                }
                            } label: {
                                Image(systemName: environment.isPrivacyMaskEnabled ? "eye.slash.fill" : "eye.fill")
                            }
                            .sensoryFeedback(.selection, trigger: environment.isPrivacyMaskEnabled)
                            .accessibilityLabel(environment.isPrivacyMaskEnabled ? "显示金额" : "隐藏金额")
                        }
                    }
                }
                .sheet(item: $inspectedDetail, onDismiss: {
                if let request = pendingQuickEntry {
                    pendingQuickEntry = nil
                    onOpenQuickEntry(request.0, request.1, request.2, request.3)
                } else if let recordID = pendingSalaryEditRecordID {
                    pendingSalaryEditRecordID = nil
                    salaryEditContext = SalaryEditContext(recordID: recordID)
                }
            }) { detail in
                TransactionDetailSheet(
                    detail: detail,
                    categoriesByID: categoriesByID,
                    accountsByID: accountsByID,
                    lifeRate: cockpitDashboard?.lifeRate,
                    onRequestEdit: { target in
                        pendingQuickEntry = (Self.entryMode(for: target.transaction.kind), nil, nil, target)
                        inspectedDetail = nil
                    },
                    onRequestEditSalary: { recordID in
                        pendingSalaryEditRecordID = recordID
                        inspectedDetail = nil
                    },
                    onRequestRefund: { parent in
                        pendingQuickEntry = (.refund, parent, nil, nil)
                        inspectedDetail = nil
                    },
                    onRequestReimbursement: { expenseID in
                        pendingQuickEntry = (.reimbursement, nil, expenseID, nil)
                        inspectedDetail = nil
                    },
                    onMutated: {
                        loadData()
                    }
                )
            }
            .sheet(
                isPresented: Binding(
                    get: { clipboardEditText != nil },
                    set: { if !$0 { clipboardEditText = nil } }
                )
            ) {
                NaturalLanguageEntrySheet(initialText: clipboardEditText) {
                    detectedClipboardEntry = nil
                    clipboardEditText = nil
                    loadData()
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    checkClipboardForEntry()
                }
            }
            .onChange(of: environment.pendingSpotlightTransactionID) { _, newID in
                openSpotlightTransactionIfNeeded(newID)
            }
            .onAppear {
                checkClipboardForEntry()
                openSpotlightTransactionIfNeeded(environment.pendingSpotlightTransactionID)
            }
            .sheet(item: $salaryEditContext) { context in
                SalarySlipConfirmationSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    currencyCode: currencyCode,
                    initialEditingRecordID: context.recordID
                ) {
                    loadData()
                }
            }
            .sheet(item: $workLogCheckInContext) { context in
                WorkLogCheckInSheet(
                    ledgerID: context.ledgerID,
                    profiles: context.profiles,
                    initialProfileID: context.profiles.first?.id,
                    initialWorkDate: context.workDate,
                    onSaved: { savedLog in
                        refreshWorkLogReminder()
                        loadData()
                        let remark = environment.companionEngine.commentOnWorkLog(
                            persona: environment.companionPersona,
                            regularMinutes: savedLog.regularMinutes,
                            overtimeMinutes: savedLog.overtimeMinutes,
                            isRestDay: savedLog.isRestDay,
                            actualHourlyRateMinor: cockpitDashboard?.lifeRate?.hourlyRateMinor,
                            currencyCode: currencyCode,
                            isBreakevenReached: cockpitDashboard?.safeToSpend.isBreakevenReached ?? false
                        )
                        environment.latestCompanionCommentary = remark
                    },
                    onDeleted: {
                        refreshWorkLogReminder()
                        loadData()
                    }
                )
            }
            .sheet(isPresented: $showSavingsTargetSheet) {
                SavingsTargetSheet(currencyCode: currencyCode) {
                    loadData()
                }
            }
            .sheet(isPresented: $showBudgetEditor) {
                BudgetEditorSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    yearMonth: selectedYearMonth,
                    currencyCode: currencyCode,
                    existingBudget: budgetPace?.budget
                ) {
                    loadData()
                }
            }
            .sheet(isPresented: $showVoiceConcierge) {
                VoiceConciergeSheet()
            }
            .sheet(isPresented: $showWorkProfileEditor) {
                WorkProfileEditorSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    onSaved: { _ in
                        refreshWorkLogReminder()
                        loadData()
                    }
                )
            }
            .alert(
                "确认删除工资单",
                isPresented: Binding(
                    get: { pendingSalaryDeleteDetail != nil },
                    set: { if !$0 { pendingSalaryDeleteDetail = nil } }
                ),
                presenting: pendingSalaryDeleteDetail
            ) { detail in
                Button("取消", role: .cancel) {
                    pendingSalaryDeleteDetail = nil
                }
                Button("删除整月工资单", role: .destructive) {
                    pendingSalaryDeleteDetail = nil
                    deleteTransaction(detail)
                }
            } message: { _ in
                Text("删除后将移除本月整条工资单记录（含关联公积金入账），并同步更新账户余额。")
            }
            .onAppear {
                refreshPendingCount()
                refreshWorkLogReminder()
            }
            .onChange(of: environment.activeLedgerID) { _, _ in
                refreshWorkLogReminder()
            }
            .onChange(of: environment.workReminderEnabled) { _, _ in
                refreshWorkLogReminder()
            }
            .onChange(of: environment.companionPersona) { _, _ in
                environment.latestCompanionCommentary = nil
                refreshDashboardCommentary()
            }
            .task(id: queryTaskKey) {
                loadData()
            }
        }
    }

    private var queryTaskKey: String {
        let kindKey = filterKind?.rawValue ?? "all"
        let intentKey = filterSpendIntent?.rawValue ?? "all"
        let catKey = filterCategoryID?.uuidString ?? "all"
        let accKey = filterAccountID?.uuidString ?? "all"
        return "\(environment.activeLedgerID)-\(environment.refreshToken)-\(environment.monthlySavingsTargetMinor)-\(selectedYear)-\(selectedMonth)-\(searchScope.rawValue)-\(kindKey)-\(intentKey)-\(catKey)-\(accKey)-\(searchText)"
    }

    private var searchAndFilterCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let shouldShowFilters = showFilterRow || isSearchActive

        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                TextField("搜索商户、备注或分类", text: $searchText)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索词")
                }

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        showFilterRow.toggle()
                    }
                } label: {
                    Image(systemName: isSearchActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.body.weight(.medium))
                        .foregroundStyle(isSearchActive ? accent : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("筛选条件")
            }
            .padding(.horizontal, 12)
            .frame(height: 40)

            if shouldShowFilters {
                Divider().opacity(0.45)

                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                searchScope = searchScope == .currentMonth ? .allTime : .currentMonth
                            } label: {
                                filterPillLabel(
                                    text: searchScope.label,
                                    systemImage: searchScope == .allTime ? "clock.arrow.circlepath" : "calendar",
                                    isActive: searchScope == .allTime
                                )
                            }
                            .buttonStyle(.plain)

                            Menu {
                                Button("全部类型") { filterKind = nil }
                                ForEach(TransactionKind.allCases, id: \.self) { kind in
                                    Button {
                                        filterKind = kind
                                    } label: {
                                        if filterKind == kind {
                                            Label(Self.kindFilterLabel(kind), systemImage: "checkmark")
                                        } else {
                                            Text(Self.kindFilterLabel(kind))
                                        }
                                    }
                                }
                            } label: {
                                filterPillLabel(
                                    text: filterKind.map(Self.kindFilterLabel) ?? "类型",
                                    systemImage: "tag",
                                    isActive: filterKind != nil
                                )
                            }

                            Menu {
                                Button("全部意图") { filterSpendIntent = nil }
                                ForEach(SpendIntent.allCases) { intent in
                                    Button {
                                        filterSpendIntent = intent
                                    } label: {
                                        if filterSpendIntent == intent {
                                            Label(intent.displayName, systemImage: "checkmark")
                                        } else {
                                            Label(intent.displayName, systemImage: intent.systemImage)
                                        }
                                    }
                                }
                            } label: {
                                filterPillLabel(
                                    text: filterSpendIntent?.displayName ?? "意图",
                                    systemImage: "sparkles",
                                    isActive: filterSpendIntent != nil
                                )
                            }

                            Menu {
                                Button("全部分类") { filterCategoryID = nil }
                                ForEach(filterableCategories) { category in
                                    Button {
                                        filterCategoryID = category.id
                                    } label: {
                                        let prefix = category.parentID == nil ? "" : "└ "
                                        if filterCategoryID == category.id {
                                            Label("\(prefix)\(category.name)", systemImage: "checkmark")
                                        } else {
                                            Text("\(prefix)\(category.name)")
                                        }
                                    }
                                }
                            } label: {
                                filterPillLabel(
                                    text: filterCategoryID.flatMap { categoriesByID[$0]?.name } ?? "分类",
                                    systemImage: "square.grid.2x2",
                                    isActive: filterCategoryID != nil
                                )
                            }

                            Menu {
                                Button("全部账户") { filterAccountID = nil }
                                ForEach(filterableAccounts) { account in
                                    Button {
                                        filterAccountID = account.id
                                    } label: {
                                        let suffix = account.isArchived ? "（已归档）" : ""
                                        if filterAccountID == account.id {
                                            Label("\(account.name)\(suffix)", systemImage: "checkmark")
                                        } else {
                                            Text("\(account.name)\(suffix)")
                                        }
                                    }
                                }
                            } label: {
                                filterPillLabel(
                                    text: filterAccountID.flatMap { accountsByID[$0]?.name } ?? "账户",
                                    systemImage: "creditcard",
                                    isActive: filterAccountID != nil
                                )
                            }

                            if isSearchActive {
                                Button {
                                    resetFilters()
                                } label: {
                                    Text("重置")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.red)
                                        .padding(.horizontal, 10)
                                        .frame(height: 30)
                                        .background(Capsule().fill(Color.red.opacity(0.12)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                    }
                }
            }
        }
        .cardContainerStyle(padding: 0, cornerRadius: 20)
    }

    private func filterPillLabel(text: String, systemImage: String, isActive: Bool) -> some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption2)
            Text(text)
                .font(.caption.weight(isActive ? .semibold : .medium))
                .lineLimit(1)
        }
        .foregroundStyle(isActive ? .white : .primary)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(
            Capsule()
                .fill(isActive ? accent.opacity(0.92) : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.055))
        )
    }

    private var searchResultBadge: some View {
        HStack {
            Label(
                transactions.count >= Self.searchLimit
                    ? "显示前 \(transactions.count) 条匹配记录"
                    : "共 \(transactions.count) 条匹配记录",
                systemImage: "sparkle.magnifyingglass"
            )
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(environment.themeAccent.accentColor(for: colorScheme))
            Spacer()
            Text(searchScope == .allTime ? "全部时间" : "\(String(selectedYear))年\(selectedMonth)月")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .cardContainerStyle(padding: 0, cornerRadius: 16)
    }

    private func dayGroupCard(_ group: DayGroup) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(group.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if group.netExpenseMinor > 0 {
                    Text(dayGroupExpenseLabel(group.netExpenseMinor))
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()
                .opacity(0.6)

            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, detail in
                let canEditRow = detail.transaction.kind != .reimbursementSettlement
                    && (detail.transaction.kind != .salaryCredit || detail.transaction.salaryRecordID != nil)
                let canDuplicateRow = detail.transaction.kind == .expense
                    || detail.transaction.kind == .income
                    || detail.transaction.kind == .transfer

                SwipeableTransactionRow(
                    isSwipeEnabled: !isBatchSelecting,
                    canEdit: canEditRow,
                    canDuplicate: canDuplicateRow,
                    onDuplicate: {
                        duplicateTransactionAsToday(detail)
                    },
                    onEdit: {
                        if detail.transaction.kind == .salaryCredit, let recordID = detail.transaction.salaryRecordID {
                            salaryEditContext = SalaryEditContext(recordID: recordID)
                        } else if detail.transaction.kind != .reimbursementSettlement {
                            onOpenQuickEntry(Self.entryMode(for: detail.transaction.kind), nil, nil, detail)
                        }
                    },
                    onDelete: {
                        if detail.transaction.kind == .salaryCredit && detail.transaction.salaryRecordID != nil {
                            pendingSalaryDeleteDetail = detail
                        } else {
                            deleteTransaction(detail)
                        }
                    }
                ) {
                    HStack(spacing: 0) {
                        if isBatchSelecting {
                            let isChecked = selectedBatchIDs.contains(detail.id)
                            Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isChecked ? environment.themeAccent.accentColor(for: colorScheme) : .secondary)
                                .padding(.leading, 12)
                        }

                        TransactionRowView(
                            detail: detail,
                            categoriesByID: categoriesByID,
                            accountsByID: accountsByID,
                            lifeRate: cockpitDashboard?.lifeRate,
                            displayInLifeHours: environment.displayInLifeHours
                        )
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if isBatchSelecting {
                            if selectedBatchIDs.contains(detail.id) {
                                selectedBatchIDs.remove(detail.id)
                            } else {
                                selectedBatchIDs.insert(detail.id)
                            }
                        } else {
                            inspectedDetail = detail
                        }
                    }
                }
                .contextMenu {
                    if detail.transaction.kind == .salaryCredit {
                        if let recordID = detail.transaction.salaryRecordID {
                            Button {
                                salaryEditContext = SalaryEditContext(recordID: recordID)
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                        }
                    } else if detail.transaction.kind != .reimbursementSettlement {
                        Button {
                            onOpenQuickEntry(Self.entryMode(for: detail.transaction.kind), nil, nil, detail)
                        } label: {
                            Label("编辑", systemImage: "pencil")
                        }
                    }

                    if detail.transaction.kind == .expense {
                        Button {
                            onOpenQuickEntry(.refund, detail, nil, nil)
                        } label: {
                            Label("发起退款", systemImage: "arrow.uturn.backward")
                        }
                    }

                    if detail.transaction.kind == .expense
                        || detail.transaction.kind == .income
                        || detail.transaction.kind == .transfer {
                        Button {
                            duplicateTransactionAsToday(detail)
                        } label: {
                            Label("再记一笔（复制为今日）", systemImage: "doc.on.doc")
                        }
                    }

                    Button(role: .destructive) {
                        if detail.transaction.kind == .salaryCredit && detail.transaction.salaryRecordID != nil {
                            pendingSalaryDeleteDetail = detail
                        } else {
                            deleteTransaction(detail)
                        }
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }

                if index < group.items.count - 1 {
                    Divider()
                        .padding(.leading, 66)
                        .opacity(0.55)
                }
            }
        }
        .cardContainerStyle(padding: 0, cornerRadius: 22)
    }

    private var pendingInboxBanner: some View {
        let tint = Color.orange
        return NavigationLink {
            PendingInboxView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "tray.full.fill")
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(tint.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("待确认收件箱 (\(pendingInboxCount))")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text("有 \(pendingInboxCount) 笔自动识别草稿等待核对入账")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .liquidGlassTintedCard(tint: tint, padding: 14, cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }

    private var workLogCheckInBanner: some View {
        let tint = environment.themeAccent.accentColor(for: colorScheme)
        let count = unloggedWorkProfiles.count
        let firstName = unloggedWorkProfiles.first?.name ?? "工时项目"

        return Button {
            guard let ledgerID = activeLedger?.id ?? Optional(environment.activeLedgerID),
                  !unloggedWorkProfiles.isEmpty else {
                return
            }
            workLogCheckInContext = WorkLogCheckInContext(
                ledgerID: ledgerID,
                profiles: unloggedWorkProfiles,
                workDate: WorkHoursFormat.todayWorkDate()
            )
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(tint.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(count > 1 ? "今日工时未打卡 (\(count))" : "今日工时未打卡")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text(
                        count > 1
                            ? "\(firstName) 等 \(count) 个项目 · 轻点快速打卡或标记休息"
                            : "\(firstName) · 轻点快速打卡或标记休息"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .liquidGlassTintedCard(tint: tint, padding: 14, cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }

    private var dueRecurringBillsBanner: some View {
        let firstBill = dueRecurringBills[0]
        let tint: Color = firstBill.isOverdue ? .red : .orange

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "repeat.circle.fill")
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(tint.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(dueRecurringBills.count > 1 ? "到期固定账单 (\(dueRecurringBills.count))" : "固定账单到期：\(firstBill.rule.title)")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(
                        "\(firstBill.isOverdue ? "已逾期" : "今日到期") · \(environment.maskedMoney(firstBill.rule.amountMinor, currencyCode: firstBill.rule.currencyCode))"
                            + (dueRecurringBills.count > 1 ? " 等 \(dueRecurringBills.count) 笔" : "")
                    )
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    postDueBillNow(firstBill)
                } label: {
                    Text("一键入账")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(tint))
                }
                .buttonStyle(.plain)
            }

            if dueRecurringBills.count > 1 {
                NavigationLink {
                    RecurringRulesView()
                } label: {
                    HStack {
                        Text("查看全部 \(dueRecurringBills.count) 笔到期规则")
                            .font(.caption2.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                    }
                    .foregroundStyle(tint)
                }
                .buttonStyle(.plain)
            }
        }
        .liquidGlassTintedCard(tint: tint, padding: 14, cornerRadius: 22)
    }

    private func clipboardBanner(_ entry: DetectedClipboardEntry) -> some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.clipboard.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                Text("\(entry.sourceLabel)：\(entry.merchant) \(Money.format(entry.amountMinor, currencyCode: currencyCode))")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Button {
                    ClipboardSmartDetector.shared.markDismissed(entry)
                    detectedClipboardEntry = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Button {
                    quickSaveClipboardEntry(entry)
                } label: {
                    Text("一键入账")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)

                Button {
                    clipboardEditText = entry.rawText
                } label: {
                    Text("编辑详情")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(accent.opacity(0.14)))
                }
                .buttonStyle(.plain)

                Spacer()
            }
        }
        .liquidGlassTintedCard(tint: accent, padding: 12, cornerRadius: 18)
    }

    private func checkClipboardForEntry() {
        guard environment.clipboardDetectionEnabled, !environment.isDatabaseUnavailable else { return }
        Task {
            if let candidate = await ClipboardSmartDetector.shared.detectCandidateIfChanged() {
                await MainActor.run {
                    detectedClipboardEntry = candidate
                }
            }
        }
    }

    private func quickSaveClipboardEntry(_ entry: DetectedClipboardEntry) {
        guard let ledgerID = activeLedger?.id ?? Optional(environment.activeLedgerID) else { return }
        let usableAccounts = accounts.filter { !$0.isArchived && $0.type != .receivable }
        let matchedRule = try? environment.merchantRuleRepository.match(
            ledgerID: ledgerID,
            merchant: entry.merchant,
            itemDescription: "",
            direction: entry.kind == .income ? .income : .expense
        )
        let targetAccount = matchedRule?.defaultAccountID.flatMap { id in usableAccounts.first(where: { $0.id == id }) }
            ?? environment.lastUsedAccountID.flatMap { id in usableAccounts.first(where: { $0.id == id }) }
            ?? usableAccounts.first
        guard let accountID = targetAccount?.id else {
            clipboardEditText = entry.rawText
            return
        }

        do {
            if entry.kind == .income {
                _ = try environment.transactionRepository.createIncome(
                    CreateIncomeInput(
                        ledgerID: ledgerID,
                        accountID: accountID,
                        categoryID: matchedRule?.categoryID,
                        amountMinor: entry.amountMinor,
                        occurredAtMs: entry.occurredAtMs,
                        merchant: entry.merchant,
                        note: "剪贴板快捷入账",
                        actorID: environment.localUserID
                    )
                )
            } else {
                let created = try environment.transactionRepository.createExpense(
                    CreateExpenseInput(
                        ledgerID: ledgerID,
                        accountID: accountID,
                        categoryID: matchedRule?.categoryID,
                        amountMinor: entry.amountMinor,
                        occurredAtMs: entry.occurredAtMs,
                        merchant: entry.merchant,
                        note: "剪贴板快捷入账",
                        spendIntent: matchedRule?.defaultSpendIntent,
                        actorID: environment.localUserID
                    )
                )
                _ = try? environment.spendReflectionRepository.enqueueIfEligible(
                    transactionID: created.id,
                    thresholdMinor: environment.reflectionThresholdMinor
                )
            }
            ClipboardSmartDetector.shared.markDismissed(entry)
            detectedClipboardEntry = nil
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func openSpotlightTransactionIfNeeded(_ targetID: UUID?) {
        guard let targetID, !environment.isDatabaseUnavailable else { return }
        environment.pendingSpotlightTransactionID = nil
        if let local = transactions.first(where: { $0.id == targetID }) {
            inspectedDetail = local
            return
        }
        if let fetched = (try? environment.transactionRepository.fetchLedgerTransactions(
            ledgerID: environment.activeLedgerID,
            fromMs: nil,
            toMs: nil
        ))?.first(where: { $0.id == targetID }) {
            inspectedDetail = fetched
        }
    }

    private var ledgerMainContent: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 16) {
                    LiquidGlassMonthSwitcher(year: selectedYear, month: selectedMonth) { delta in
                        shiftMonth(by: delta)
                    }

                    searchAndFilterCard

                    if let autoPostSummary = environment.latestAutoPostSummary {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                            Text(autoPostSummary)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            Button {
                                environment.latestAutoPostSummary = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .liquidGlassTintedCard(
                            tint: environment.themeAccent.incomeColor(for: colorScheme),
                            padding: 12,
                            cornerRadius: 18
                        )
                    }

                    if let clipEntry = detectedClipboardEntry {
                        clipboardBanner(clipEntry)
                    }

                    if pendingInboxCount > 0 {
                        pendingInboxBanner
                    }

                    if environment.workspaceConfig.showRecurringReminder, !dueRecurringBills.isEmpty {
                        dueRecurringBillsBanner
                    }

                    if environment.workspaceConfig.showWorkReminder,
                       activeLedger?.kind == .personal,
                       environment.workReminderEnabled,
                       !unloggedWorkProfiles.isEmpty {
                        workLogCheckInBanner
                    }

                    if isSearchActive {
                        searchResultBadge
                    } else {
                        if environment.workspaceConfig.showCockpitHero, let summary, let cockpitDashboard {
                            CockpitHeroCard(
                                summary: summary,
                                dashboard: cockpitDashboard,
                                budgetPace: budgetPace,
                                currencyCode: currencyCode,
                                isCurrentMonth: isSelectedCurrentMonth,
                                canQuickCheckInWork: activeLedger?.kind == .personal && !activeWorkProfiles.isEmpty,
                                hasUnloggedWorkToday: !unloggedWorkProfiles.isEmpty,
                                onTapSavingsTarget: {
                                    showSavingsTargetSheet = true
                                },
                                onTapWorkCheckIn: {
                                    guard let ledgerID = activeLedger?.id ?? Optional(environment.activeLedgerID),
                                          !activeWorkProfiles.isEmpty else {
                                        return
                                    }
                                    workLogCheckInContext = WorkLogCheckInContext(
                                        ledgerID: ledgerID,
                                        profiles: unloggedWorkProfiles.isEmpty ? activeWorkProfiles : unloggedWorkProfiles,
                                        workDate: WorkHoursFormat.todayWorkDate()
                                    )
                                },
                                onTapConfigureBudget: {
                                    showBudgetEditor = true
                                },
                                onTapConfigureWorkProfile: {
                                    showWorkProfileEditor = true
                                }
                            )
                        } else if let summary {
                            MonthlySummaryCard(
                                summary: summary,
                                budgetPace: budgetPace,
                                currencyCode: currencyCode
                            )
                        }

                        if environment.workspaceConfig.showReflectionAlert, let reflectionSummary, reflectionSummary.pendingDueCount > 0 {
                            dueReflectionBanner(count: reflectionSummary.pendingDueCount)
                        }

                        if environment.workspaceConfig.showCompanionBanner, let activeCommentary = environment.latestCompanionCommentary ?? dashboardCommentary {
                            companionCard(activeCommentary)
                        }

                        if needsSalarySlip {
                            salaryBanner
                        }
                    }

                    if let batchStatusMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                            Text(batchStatusMessage)
                                .font(.caption.weight(.medium))
                            Spacer()
                            Button {
                                self.batchStatusMessage = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .liquidGlassTintedCard(tint: environment.themeAccent.incomeColor(for: colorScheme), padding: 12, cornerRadius: 18)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if dayGroups.isEmpty {
                        if isSearchActive {
                            VStack(spacing: 10) {
                                ContentUnavailableView(
                                    "未找到匹配记录",
                                    systemImage: "magnifyingglass",
                                    description: Text("尝试调整筛选条件，或切换至「全部时间」查找。")
                                )
                                Button("重置筛选") {
                                    resetFilters()
                                }
                                .font(.subheadline.weight(.semibold))
                                .buttonStyle(.bordered)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .cardContainerStyle(padding: 12, cornerRadius: 24)
                        } else {
                            ContentUnavailableView(
                                "本月暂无记录",
                                systemImage: "tray",
                                description: Text("轻点右下角「+」开始记录第一笔收支。")
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .cardContainerStyle(padding: 12, cornerRadius: 24)
                        }
                    } else {
                        ForEach(dayGroups) { group in
                            dayGroupCard(group)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 92)
            }
            .scrollDismissesKeyboard(.interactively)

            if isBatchSelecting {
                VStack {
                    Spacer()
                    batchActionBar
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .confirmationDialog("批量修改支出分类", isPresented: $showBatchCategoryPicker, titleVisibility: .visible) {
            ForEach(categories.filter { $0.direction == .expense }) { cat in
                Button(cat.name) {
                    performBatchUpdate(categoryID: cat.id, spendIntent: nil, appendTag: nil)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("批量设置消费意图", isPresented: $showBatchIntentPicker, titleVisibility: .visible) {
            ForEach(SpendIntent.allCases, id: \.self) { intent in
                Button(intent.displayName) {
                    performBatchUpdate(categoryID: nil, spendIntent: intent, appendTag: nil)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("批量追加 #标签", isPresented: $showBatchTagPrompt) {
            TextField("如：出差 / 成都游", text: $batchTagInput)
            Button("取消", role: .cancel) { batchTagInput = "" }
            Button("应用") {
                let tag = batchTagInput
                batchTagInput = ""
                performBatchUpdate(categoryID: nil, spendIntent: nil, appendTag: tag)
            }
        } message: {
            Text("将为已选中的 \(selectedBatchIDs.count) 笔流水追加该标签。")
        }
        .alert("批量删除流水", isPresented: $isConfirmingBatchDelete) {
            Button("取消", role: .cancel) {}
            Button("确认删除", role: .destructive) {
                performBatchDelete()
            }
        } message: {
            Text("将删除选中的 \(selectedBatchIDs.count) 笔流水（已关联退款或报销的支出会自动跳过保护）。")
        }
    }

    private var batchActionBar: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let hasSelection = !selectedBatchIDs.isEmpty

        return HStack(spacing: 8) {
            Button {
                let allIDs = Set(transactions.map(\.id))
                if selectedBatchIDs.count == allIDs.count {
                    selectedBatchIDs.removeAll()
                } else {
                    selectedBatchIDs = allIDs
                }
            } label: {
                Text(selectedBatchIDs.count == transactions.count && !transactions.isEmpty ? "全不选" : "全选")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
            }
            .buttonStyle(.plain)

            Spacer()

            Button("改分类") { showBatchCategoryPicker = true }
                .font(.caption.weight(.semibold))
                .disabled(!hasSelection)

            Button("意图") { showBatchIntentPicker = true }
                .font(.caption.weight(.semibold))
                .disabled(!hasSelection)

            Button("#标签") { showBatchTagPrompt = true }
                .font(.caption.weight(.semibold))
                .disabled(!hasSelection)

            Button("删除", role: .destructive) { isConfirmingBatchDelete = true }
                .font(.caption.weight(.semibold))
                .disabled(!hasSelection)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .cardContainerStyle(padding: 0, cornerRadius: 22)
    }

    private func performBatchUpdate(categoryID: UUID?, spendIntent: SpendIntent?, appendTag: String?) {
        guard !selectedBatchIDs.isEmpty else { return }
        do {
            let count = try environment.transactionRepository.batchUpdate(
                transactionIDs: Array(selectedBatchIDs),
                ledgerID: environment.activeLedgerID,
                categoryID: categoryID,
                spendIntent: spendIntent,
                appendTag: appendTag,
                actorID: environment.localUserID
            )
            batchStatusMessage = "已批量更新 \(count) 笔流水"
            isBatchSelecting = false
            selectedBatchIDs.removeAll()
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func performBatchDelete() {
        guard !selectedBatchIDs.isEmpty else { return }
        do {
            let res = try environment.transactionRepository.batchSoftDelete(
                transactionIDs: Array(selectedBatchIDs),
                actorID: environment.localUserID
            )
            batchStatusMessage = res.skippedCount > 0
                ? "已删除 \(res.deletedCount) 笔，跳过 \(res.skippedCount) 笔关联账单"
                : "已批量删除 \(res.deletedCount) 笔流水"
            isBatchSelecting = false
            selectedBatchIDs.removeAll()
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func postDueBillNow(_ bill: UpcomingRecurringBill) {
        do {
            _ = try environment.recurringRuleRepository.postDueRule(
                id: bill.rule.id,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private func dueReflectionBanner(count: Int) -> some View {
        let tint = Color.purple
        return NavigationLink {
            SpendReflectionView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.uturn.left.circle.fill")
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(tint.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("7 天消费回访 (\(count))")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text("有 \(count) 笔冲动或大额消费到期复盘，来看看值不值")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .liquidGlassTintedCard(tint: tint, padding: 14, cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }

    private func companionCard(_ commentary: CompanionCommentary) -> some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: commentary.persona.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(accent.opacity(0.14)))

                Text(commentary.headline)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)

                Spacer(minLength: 4)

                Menu {
                    ForEach(CompanionPersona.allCases) { persona in
                        Button {
                            environment.companionPersona = persona
                        } label: {
                            if environment.companionPersona == persona {
                                Label(persona.displayName, systemImage: "checkmark")
                            } else {
                                Text("\(persona.displayName) · \(persona.subtitle)")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(environment.companionPersona.displayName)
                            .font(.caption2.weight(.semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(accent.opacity(colorScheme == .dark ? 0.22 : 0.12)))
                }
            }

            Text(commentary.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardContainerStyle(padding: 14, cornerRadius: 20)
    }

    private func refreshDashboardCommentary() {
        guard let dashboard = cockpitDashboard else { return }
        let summary = reflectionSummary ?? SpendReflectionSummary()
        let persona = environment.companionPersona
        let useOnDevice = environment.useOnDeviceAI
        let byok = environment.byokConfiguration
        let engine = environment.companionEngine
        let secretStore = environment.secretStore
        Task {
            let remark = await engine.commentOnDashboard(
                persona: persona,
                dashboard: dashboard,
                reflectionSummary: summary,
                useOnDeviceAI: useOnDevice,
                byokConfiguration: byok,
                secretStore: secretStore,
                httpTransport: URLSessionHTTPTransport()
            )
            await MainActor.run {
                dashboardCommentary = remark
            }
        }
    }

    private var salaryBanner: some View {
        let incomeTint = environment.themeAccent.incomeColor(for: colorScheme)
        return Button {
            onOpenQuickEntry(.salary, nil, nil, nil)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "banknote.fill")
                    .font(.title3)
                    .foregroundStyle(incomeTint)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(incomeTint.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("本月工资待确认")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("已到发薪日，轻点确认本月工资单并自动入账")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .liquidGlassTintedCard(tint: incomeTint, padding: 14, cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }

    private func refreshPendingCount() {
        let ledgerID = activeLedger?.id ?? environment.activeLedgerID
        pendingInboxCount = (try? environment.pendingInboxRepository.pendingCount(ledgerID: ledgerID)) ?? 0
    }

    private func refreshWorkLogReminder(for resolvedLedger: Ledger? = nil) {
        guard environment.workReminderEnabled else {
            unloggedWorkProfiles = []
            return
        }
        let targetLedger: Ledger?
        if let resolvedLedger, resolvedLedger.id == environment.activeLedgerID {
            targetLedger = resolvedLedger
        } else if let activeLedger, activeLedger.id == environment.activeLedgerID {
            targetLedger = activeLedger
        } else {
            targetLedger = (try? environment.ledgerRepository.listLedgers())?
                .first(where: { $0.id == environment.activeLedgerID })
        }
        guard let targetLedger, targetLedger.kind == .personal else {
            unloggedWorkProfiles = []
            return
        }
        let today = WorkHoursFormat.todayWorkDate()
        unloggedWorkProfiles = (try? environment.workLogRepository.unloggedActiveProfiles(
            ledgerID: targetLedger.id,
            workDate: today
        )) ?? []
    }

    private func shiftMonth(by delta: Int) {
        let comps = DateComponents(year: selectedYear, month: selectedMonth + delta, day: 1)
        if let date = Self.gregorianCalendar.date(from: comps) {
            let next = Self.gregorianCalendar.dateComponents([.year, .month], from: date)
            selectedYear = next.year ?? selectedYear
            selectedMonth = next.month ?? selectedMonth
        }
    }

    private func resetFilters() {
        searchText = ""
        searchScope = .currentMonth
        filterKind = nil
        filterSpendIntent = nil
        filterCategoryID = nil
        filterAccountID = nil
    }

    private func loadData() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            let ledger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
            activeLedger = ledger
            guard let ledgerID = ledger?.id else { return }

            pendingInboxCount = try environment.pendingInboxRepository.pendingCount(ledgerID: ledgerID)
            dueRecurringBills = (try? environment.recurringRuleRepository.upcomingBills(
                ledgerID: ledgerID,
                withinDays: 0,
                referenceDate: Date()
            ))?.filter { $0.rule.kind != .salaryCredit } ?? []
            refreshWorkLogReminder(for: ledger)

            let allCategories = try environment.ledgerRepository.listCategories(
                ledgerID: ledgerID,
                includeDeleted: true
            )
            categoriesByID = Dictionary(uniqueKeysWithValues: allCategories.map { ($0.id, $0) })
            let activeCategories = allCategories.filter { $0.deletedAt == nil }
            categories = activeCategories
            let effectiveFilterCategoryID: UUID?
            if let filterCategoryID, activeCategories.contains(where: { $0.id == filterCategoryID }) {
                effectiveFilterCategoryID = filterCategoryID
            } else {
                if filterCategoryID != nil {
                    self.filterCategoryID = nil
                }
                effectiveFilterCategoryID = nil
            }

            let accountSnapshots = try environment.accountRepository.listAccountBalances(
                ledgerID: ledgerID,
                asOfMs: nil,
                includeArchived: true
            )
            accounts = accountSnapshots.map(\.account)
            accountsByID = Dictionary(uniqueKeysWithValues: accountSnapshots.map { ($0.account.id, $0.account) })

            let range = Self.monthRangeMs(year: selectedYear, month: selectedMonth)
            if isSearchActive {
                let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                let filter = TransactionSearchFilter(
                    query: query.isEmpty ? nil : query,
                    kind: filterKind,
                    spendIntent: filterSpendIntent,
                    categoryID: effectiveFilterCategoryID,
                    accountID: filterAccountID,
                    fromMs: searchScope == .currentMonth ? range.fromMs : nil,
                    toMs: searchScope == .currentMonth ? range.toMs : nil,
                    limit: Self.searchLimit
                )
                transactions = try environment.transactionRepository.searchTransactions(
                    ledgerID: ledgerID,
                    filter: filter
                )
            } else {
                summary = try environment.insightsService.monthlySummary(
                    ledgerID: ledgerID,
                    year: selectedYear,
                    month: selectedMonth,
                    refundMode: .byOccurrenceMonth
                )
                budgetPace = try environment.insightsService.budgetPace(
                    ledgerID: ledgerID,
                    year: selectedYear,
                    month: selectedMonth,
                    referenceDate: Date(),
                    refundMode: .byOccurrenceMonth
                )
                cockpitDashboard = try environment.lifeHoursService.computeDashboard(
                    ledgerID: ledgerID,
                    year: selectedYear,
                    month: selectedMonth,
                    referenceDate: Date(),
                    savingsTargetMinor: environment.monthlySavingsTargetMinor,
                    refundMode: .byOccurrenceMonth
                )
                reflectionSummary = try environment.spendReflectionRepository.summary(
                    ledgerID: ledgerID,
                    year: selectedYear,
                    month: selectedMonth
                )
                refreshDashboardCommentary()

                if ledger?.kind == .personal {
                    needsSalarySlip = try environment.salaryRepository.needsCurrentMonthSlip(
                        ledgerID: ledgerID,
                        referenceDate: Date()
                    )
                    activeWorkProfiles = try environment.workLogRepository.listProfiles(
                        ledgerID: ledgerID,
                        includeInactive: false
                    )
                } else {
                    needsSalarySlip = false
                    activeWorkProfiles = []
                }

                transactions = try environment.transactionRepository.fetchLedgerTransactions(
                    ledgerID: ledgerID,
                    fromMs: range.fromMs,
                    toMs: range.toMs
                )
            }
            errorMessage = nil
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private func dayGroupExpenseLabel(_ minor: Int64) -> String {
        if environment.displayInLifeHours,
           let rate = cockpitDashboard?.lifeRate,
           let life = LifeHoursFormatter.compactLabel(
               amountMinor: minor,
               hourlyRateMinor: rate.hourlyRateMinor,
               dailyStandardMinutes: rate.dailyStandardMinutes
           ) {
            return "⏱ \(life) · \(Money.format(minor, currencyCode: currencyCode))"
        }
        return "支 \(Money.format(minor, currencyCode: currencyCode))"
    }

    private static func kindFilterLabel(_ kind: TransactionKind) -> String {
        switch kind {
        case .expense: "支出"
        case .income: "收入"
        case .transfer: "转账"
        case .refund: "退款"
        case .reimbursementSettlement: "报销"
        case .salaryCredit: "工资"
        case .balanceAdjustment: "校准"
        }
    }

    private static func entryMode(for kind: TransactionKind) -> EntryMode {
        switch kind {
        case .expense: .expense
        case .income: .income
        case .transfer: .transfer
        case .refund: .refund
        case .reimbursementSettlement: .reimbursement
        case .salaryCredit: .salary
        case .balanceAdjustment: .expense
        }
    }

    private func duplicateTransactionAsToday(_ detail: TransactionDetail) {
        let tx = detail.transaction
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        do {
            switch tx.kind {
            case .expense:
                let splits = detail.splits.map {
                    SplitInput(
                        categoryID: $0.categoryID,
                        amountMinor: $0.amountMinor,
                        reimbursableMinor: $0.reimbursableMinor,
                        note: $0.note
                    )
                }
                let created = try environment.transactionRepository.createExpense(
                    CreateExpenseInput(
                        ledgerID: tx.ledgerID,
                        accountID: tx.accountID,
                        categoryID: tx.categoryID,
                        amountMinor: tx.amountMinor,
                        reimbursableMinor: splits.isEmpty ? tx.reimbursableMinor : 0,
                        splits: splits,
                        occurredAtMs: nowMs,
                        merchant: tx.merchant,
                        note: tx.note,
                        spendIntent: tx.spendIntent,
                        actorID: environment.localUserID
                    )
                )
                if (try? environment.spendReflectionRepository.enqueueIfEligible(
                    transactionID: created.id,
                    thresholdMinor: environment.reflectionThresholdMinor
                )) != nil {
                    let env = environment
                    Task {
                        await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: env)
                    }
                }
            case .income:
                _ = try environment.transactionRepository.createIncome(
                    CreateIncomeInput(
                        ledgerID: tx.ledgerID,
                        accountID: tx.accountID,
                        categoryID: tx.categoryID,
                        amountMinor: tx.amountMinor,
                        occurredAtMs: nowMs,
                        merchant: tx.merchant,
                        note: tx.note,
                        actorID: environment.localUserID
                    )
                )
            case .transfer:
                guard let toID = tx.counterpartyAccountID else { return }
                _ = try environment.transactionRepository.createTransfer(
                    CreateTransferInput(
                        ledgerID: tx.ledgerID,
                        fromAccountID: tx.accountID,
                        toAccountID: toID,
                        amountMinor: tx.amountMinor,
                        feeMinor: tx.feeMinor,
                        occurredAtMs: nowMs,
                        note: tx.note,
                        actorID: environment.localUserID
                    )
                )
            default:
                return
            }
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private func deleteTransaction(_ detail: TransactionDetail) {
        do {
            let tx = detail.transaction
            if tx.kind == .salaryCredit, let recordID = tx.salaryRecordID {
                try environment.salaryRepository.softDeleteSalarySlip(
                    recordID: recordID,
                    actorID: environment.localUserID
                )
            } else {
                try environment.transactionRepository.softDeleteTransaction(
                    id: tx.id,
                    actorID: environment.localUserID
                )
            }
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private static func monthRangeMs(year: Int, month: Int) -> (fromMs: Int64, toMs: Int64) {
        let startComponents = DateComponents(year: year, month: month, day: 1)
        let startDate = gregorianCalendar.date(from: startComponents) ?? Date()
        let nextMonthDate = gregorianCalendar.date(byAdding: .month, value: 1, to: startDate) ?? startDate
        let fromMs = Int64((startDate.timeIntervalSince1970 * 1000).rounded())
        let endExclusiveMs = Int64((nextMonthDate.timeIntervalSince1970 * 1000).rounded())
        return (fromMs, max(fromMs, endExclusiveMs - 1))
    }

    private static func dayHeaderTitle(for key: String, items: [TransactionDetail]) -> String {
        guard let first = items.first else { return key }
        let date = Date(timeIntervalSince1970: TimeInterval(first.transaction.occurredAt) / 1000)
        if gregorianCalendar.isDateInToday(date) {
            return "今天"
        }
        if gregorianCalendar.isDateInYesterday(date) {
            return "昨天"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: date)
    }
}
