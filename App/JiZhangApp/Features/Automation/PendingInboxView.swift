import LedgerCore
import SwiftUI

struct PendingInboxView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    private struct ItemDraft: Equatable {
        var accountID: UUID?
        var counterpartyAccountID: UUID?
        var categoryID: UUID?
        var refundParentID: UUID?
        var merchantText: String
        var noteText: String
        var spendIntent: SpendIntent? = nil
    }

    @State private var loadedLedgerID: UUID?
    @State private var activeLedger: Ledger?
    @State private var items: [PendingInboxItem] = []
    @State private var drafts: [UUID: ItemDraft] = [:]
    @State private var accounts: [Account] = []
    @State private var categories: [LedgerCore.Category] = []
    @State private var recentExpenses: [TransactionDetail] = []
    @State private var expandedRawIDs: Set<UUID> = []

    @State private var busyItemIDs: Set<UUID> = []
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    private var expenseCategories: [LedgerCore.Category] {
        orderedCategories(categories.filter { $0.direction == .expense })
    }

    private var incomeCategories: [LedgerCore.Category] {
        orderedCategories(categories.filter { $0.direction == .income })
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 12) {
                    if let statusMessage {
                        let incomeTint = environment.themeAccent.incomeColor(for: colorScheme)
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(incomeTint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: incomeTint, padding: 12, cornerRadius: 18)
                    }

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if accounts.isEmpty && !items.isEmpty {
                        Label("当前账本还没有可用资金账户，请先在「资产」或快速记账中创建账户后再确认入账。", systemImage: "wallet.bifold")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .orange, padding: 12, cornerRadius: 18)
                    }

                    if items.isEmpty {
                        ContentUnavailableView(
                            "暂无待确认项目",
                            systemImage: "tray",
                            description: Text("来自 Apple Pay、银行短信、支付截图 OCR 或快捷指令的草稿会显示在这里。")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .cardContainerStyle(padding: 12, cornerRadius: 24)
                    } else {
                        GlassSectionHeader(
                            title: "设备本地私密收件箱 · 确认后才会写入账本",
                            trailing: "\(items.count) 笔",
                            trailingMonospaced: true
                        )

                        if readyConfirmableItems.count > 1 {
                            Button {
                                confirmAllReadyItems()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                    Text("一键确认全部已就绪项（\(readyConfirmableItems.count) 笔）")
                                        .font(.subheadline.weight(.semibold))
                                        .monospacedDigit()
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(
                                    Capsule()
                                        .fill(environment.themeAccent.accentColor(for: colorScheme))
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(!busyItemIDs.isEmpty)
                        }

                        ForEach(items) { item in
                            itemCard(item)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("待确认收件箱")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    loadData()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(!busyItemIDs.isEmpty)
                .accessibilityLabel("刷新收件箱")
            }
        }
        .onAppear {
            loadData()
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            loadData()
        }
    }

    private func itemCard(_ item: PendingInboxItem) -> some View {
        let draft = binding(for: item)
        let isBusy = busyItemIDs.contains(item.id)
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let canConfirm = canConfirmItem(item, draft: draft.wrappedValue) && !isBusy

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        sourceBadge(item.source)
                        kindBadge(item.kind)
                        confidencePill(item.confidence)
                    }

                    Text(Self.formattedTimestamp(item.occurredAt))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Spacer(minLength: 8)

                Text(formattedAmount(for: item))
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(amountColor(for: item.kind))
            }

            Divider().opacity(0.5)

            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Label(item.kind == .transfer ? "转出账户" : "账户", systemImage: "creditcard")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 72, alignment: .leading)

                    Spacer(minLength: 0)

                    Picker("账户", selection: draft.accountID) {
                        Text("请选择账户").tag(UUID?.none)
                        ForEach(accounts) { account in
                            Text(account.name).tag(UUID?.some(account.id))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .disabled(isBusy)
                }

                if item.kind == .transfer {
                    HStack(spacing: 10) {
                        Label("转入账户", systemImage: "arrow.right.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .leading)

                        Spacer(minLength: 0)

                        Picker("转入账户", selection: draft.counterpartyAccountID) {
                            Text("请选择转入账户").tag(UUID?.none)
                            ForEach(accounts) { account in
                                Text(account.name).tag(UUID?.some(account.id))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .disabled(isBusy)
                    }
                } else if item.kind == .refund {
                    HStack(spacing: 10) {
                        Label("关联支出", systemImage: "link")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .leading)

                        Spacer(minLength: 0)

                        if recentExpenses.isEmpty {
                            Text("暂无可选支出")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Picker("关联支出", selection: draft.refundParentID) {
                                Text("请选择原支出").tag(UUID?.none)
                                ForEach(recentExpenses) { expense in
                                    Text(refundParentLabel(expense)).tag(UUID?.some(expense.id))
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .disabled(isBusy)
                        }
                    }

                    if draft.wrappedValue.refundParentID == nil {
                        Text("退款须手动选择对应原支出后才可确认入账")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                } else {
                    let availableCategories = item.kind == .income ? incomeCategories : expenseCategories
                    HStack(spacing: 10) {
                        Label("分类", systemImage: "square.grid.2x2")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .leading)

                        Spacer(minLength: 0)

                        Picker("分类", selection: draft.categoryID) {
                            Text("不分类").tag(UUID?.none)
                            ForEach(availableCategories) { category in
                                let prefix = category.parentID == nil ? "" : "└ "
                                Text("\(prefix)\(category.name)").tag(UUID?.some(category.id))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .disabled(isBusy)
                    }
                }

                HStack(spacing: 10) {
                    Label("商户", systemImage: "storefront")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 72, alignment: .leading)

                    TextField("商户（可选）", text: draft.merchantText)
                        .font(.subheadline)
                        .multilineTextAlignment(.trailing)
                        .disabled(isBusy)
                }

                HStack(spacing: 10) {
                    Label("备注", systemImage: "note.text")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 72, alignment: .leading)

                    TextField("备注（可选）", text: draft.noteText)
                        .font(.subheadline)
                        .multilineTextAlignment(.trailing)
                        .disabled(isBusy)
                }

                if item.kind == .expense {
                    HStack(spacing: 6) {
                        Label("意图", systemImage: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 58, alignment: .leading)
                        ForEach(SpendIntent.allCases) { intent in
                            let isSelected = draft.wrappedValue.spendIntent == intent
                            let tint: Color = switch intent {
                            case .essential: .blue
                            case .joy: .purple
                            case .impulse: .orange
                            case .social: .pink
                            }
                            Button {
                                draft.wrappedValue.spendIntent = isSelected ? nil : intent
                            } label: {
                                Text(intent.displayName)
                                    .font(.caption2.weight(isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? .white : tint)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 26)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? tint : tint.opacity(colorScheme == .dark ? 0.18 : 0.10))
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(isBusy)
                        }
                    }
                }
            }

            if !item.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DisclosureGroup(
                    isExpanded: Binding(
                        get: { expandedRawIDs.contains(item.id) },
                        set: { expanded in
                            if expanded {
                                expandedRawIDs.insert(item.id)
                            } else {
                                expandedRawIDs.remove(item.id)
                            }
                        }
                    )
                ) {
                    Text(item.rawText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
                        )
                        .padding(.top, 4)
                } label: {
                    Text("查看原文")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button(role: .destructive) {
                    dismissItem(item)
                } label: {
                    Text("忽略")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .disabled(isBusy)

                Button {
                    confirmItem(item)
                } label: {
                    HStack(spacing: 6) {
                        if isBusy {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                        Text("确认入账")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(
                        Capsule()
                            .fill(canConfirm ? accent : Color.gray.opacity(0.45))
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canConfirm)
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 22)
    }

    private func sourceBadge(_ source: InboxSource) -> some View {
        let info = Self.sourceInfo(source)
        return Label(info.label, systemImage: info.icon)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(info.tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(info.tint.opacity(0.14)))
    }

    private func kindBadge(_ kind: TransactionKind) -> some View {
        Text(Self.kindLabel(kind))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))
    }

    private func confidencePill(_ confidence: Int) -> some View {
        let tint: Color = confidence >= 85
            ? environment.themeAccent.incomeColor(for: colorScheme)
            : (confidence >= 60 ? .orange : .secondary)
        return Text("置信度 \(confidence)%")
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.14)))
    }

    private func binding(for item: PendingInboxItem) -> Binding<ItemDraft> {
        Binding(
            get: {
                drafts[item.id] ?? makeDefaultDraft(for: item)
            },
            set: { newValue in
                drafts[item.id] = newValue
            }
        )
    }

    private func makeDefaultDraft(for item: PendingInboxItem) -> ItemDraft {
        let validAccountIDs = Set(accounts.map(\.id))
        let validExpenseCategoryIDs = Set(expenseCategories.map(\.id))
        let validIncomeCategoryIDs = Set(incomeCategories.map(\.id))

        let matchedAccount = item.accountID.flatMap { validAccountIDs.contains($0) ? $0 : nil }
        let matchedCounterparty = item.counterpartyAccountID.flatMap { validAccountIDs.contains($0) ? $0 : nil }
        let matchedCategory: UUID? = {
            guard let id = item.categoryID else { return nil }
            switch item.kind {
            case .income:
                return validIncomeCategoryIDs.contains(id) ? id : nil
            case .expense:
                return validExpenseCategoryIDs.contains(id) ? id : nil
            default:
                return nil
            }
        }()

        return ItemDraft(
            accountID: matchedAccount,
            counterpartyAccountID: matchedCounterparty,
            categoryID: matchedCategory,
            refundParentID: nil,
            merchantText: item.merchant ?? "",
            noteText: item.note ?? ""
        )
    }

    private func canConfirmItem(_ item: PendingInboxItem, draft: ItemDraft) -> Bool {
        guard let accountID = draft.accountID, accounts.contains(where: { $0.id == accountID }) else {
            return false
        }
        switch item.kind {
        case .transfer:
            guard let targetID = draft.counterpartyAccountID,
                  accounts.contains(where: { $0.id == targetID }),
                  targetID != accountID else {
                return false
            }
            return true
        case .refund:
            guard let parentID = draft.refundParentID else { return false }
            return recentExpenses.contains(where: { $0.id == parentID })
        case .expense, .income:
            return true
        default:
            return false
        }
    }

    private func loadData() {
        let targetLedgerID = environment.activeLedgerID
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            let ledger = ledgers.first(where: { $0.id == targetLedgerID }) ?? ledgers.first
            guard let ledger else { return }

            let ledgerChanged = loadedLedgerID != ledger.id
            activeLedger = ledger
            loadedLedgerID = ledger.id

            let fetchedAccounts = try environment.accountRepository
                .listAccountBalances(ledgerID: ledger.id, asOfMs: nil, includeArchived: false)
                .map(\.account)
                .filter { $0.type != .receivable }
            accounts = fetchedAccounts

            categories = try environment.ledgerRepository.listCategories(
                ledgerID: ledger.id,
                includeDeleted: false
            )
            recentExpenses = try environment.transactionRepository.fetchRecentExpenses(
                ledgerID: ledger.id,
                limit: 300
            )
            let fetchedItems = try environment.pendingInboxRepository.listPending(ledgerID: ledger.id)
            items = fetchedItems

            var nextDrafts: [UUID: ItemDraft] = ledgerChanged ? [:] : drafts
            let activeItemIDs = Set(fetchedItems.map(\.id))
            nextDrafts = nextDrafts.filter { activeItemIDs.contains($0.key) }

            let validAccountIDs = Set(fetchedAccounts.map(\.id))
            let validCategoryIDs = Set(categories.map(\.id))
            let validExpenseIDs = Set(recentExpenses.map(\.id))
            for item in fetchedItems {
                if var existing = nextDrafts[item.id] {
                    if let accID = existing.accountID, !validAccountIDs.contains(accID) {
                        existing.accountID = nil
                    }
                    if let targetID = existing.counterpartyAccountID, !validAccountIDs.contains(targetID) {
                        existing.counterpartyAccountID = nil
                    }
                    if let catID = existing.categoryID, !validCategoryIDs.contains(catID) {
                        existing.categoryID = nil
                    }
                    if let parentID = existing.refundParentID, !validExpenseIDs.contains(parentID) {
                        existing.refundParentID = nil
                    }
                    nextDrafts[item.id] = existing
                } else {
                    nextDrafts[item.id] = makeDefaultDraft(for: item)
                }
            }
            drafts = nextDrafts
            errorMessage = nil
        } catch {
            errorMessage = Self.friendlyError(error)
        }
    }

    private var readyConfirmableItems: [PendingInboxItem] {
        items.filter { item in
            guard !busyItemIDs.contains(item.id) else { return false }
            let draft = drafts[item.id] ?? makeDefaultDraft(for: item)
            guard let accountID = draft.accountID else { return false }
            if item.kind == .transfer {
                guard let targetID = draft.counterpartyAccountID, targetID != accountID else { return false }
            }
            if item.kind == .refund {
                guard draft.refundParentID != nil else { return false }
            }
            return true
        }
    }

    private func confirmAllReadyItems() {
        let targets = readyConfirmableItems
        guard !targets.isEmpty else { return }
        guard loadedLedgerID == environment.activeLedgerID else {
            errorMessage = "当前账本已切换，已刷新收件箱。"
            loadData()
            return
        }

        var succeededCount = 0
        var enqueuedReflection = false
        for item in targets {
            let draft = drafts[item.id] ?? makeDefaultDraft(for: item)
            guard let accountID = draft.accountID else { continue }
            busyItemIDs.insert(item.id)
            do {
                let created = try environment.pendingInboxRepository.confirmItem(
                    id: item.id,
                    accountID: accountID,
                    categoryID: (item.kind == .expense || item.kind == .income) ? draft.categoryID : nil,
                    counterpartyAccountID: item.kind == .transfer ? draft.counterpartyAccountID : nil,
                    refundParentID: item.kind == .refund ? draft.refundParentID : nil,
                    merchant: draft.merchantText,
                    note: draft.noteText,
                    spendIntent: item.kind == .expense ? draft.spendIntent : nil,
                    actorID: environment.localUserID
                )
                if item.kind == .expense,
                   (try? environment.spendReflectionRepository.enqueueIfEligible(
                       transactionID: created.id,
                       thresholdMinor: environment.reflectionThresholdMinor
                   )) != nil {
                    enqueuedReflection = true
                }
                drafts.removeValue(forKey: item.id)
                succeededCount += 1
            } catch {
                errorMessage = "已确认 \(succeededCount) 笔，部分草稿失败：\(Self.friendlyError(error))"
                busyItemIDs.remove(item.id)
                break
            }
            busyItemIDs.remove(item.id)
        }

        if succeededCount > 0 {
            statusMessage = "已批量确认入账 \(succeededCount) 笔"
            environment.notifyMutation()
            if enqueuedReflection {
                let env = environment
                Task {
                    await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: env)
                }
            }
        }
        loadData()
    }

    private func confirmItem(_ item: PendingInboxItem) {
        guard !busyItemIDs.contains(item.id) else { return }
        guard loadedLedgerID == environment.activeLedgerID, item.ledgerID == environment.activeLedgerID else {
            errorMessage = "当前账本已切换，已刷新收件箱。"
            loadData()
            return
        }

        let draft = drafts[item.id] ?? makeDefaultDraft(for: item)
        guard let accountID = draft.accountID else {
            errorMessage = "请先选择入账账户。"
            return
        }
        if item.kind == .transfer {
            guard let targetID = draft.counterpartyAccountID, targetID != accountID else {
                errorMessage = "转账需选择不同的转入账户。"
                return
            }
        }
        if item.kind == .refund, draft.refundParentID == nil {
            errorMessage = "退款草稿需先选择关联的原支出。"
            return
        }

        busyItemIDs.insert(item.id)
        defer { busyItemIDs.remove(item.id) }

        do {
            let created = try environment.pendingInboxRepository.confirmItem(
                id: item.id,
                accountID: accountID,
                categoryID: (item.kind == .expense || item.kind == .income) ? draft.categoryID : nil,
                counterpartyAccountID: item.kind == .transfer ? draft.counterpartyAccountID : nil,
                refundParentID: item.kind == .refund ? draft.refundParentID : nil,
                merchant: draft.merchantText,
                note: draft.noteText,
                spendIntent: item.kind == .expense ? draft.spendIntent : nil,
                actorID: environment.localUserID
            )
            if item.kind == .expense,
               (try? environment.spendReflectionRepository.enqueueIfEligible(
                   transactionID: created.id,
                   thresholdMinor: environment.reflectionThresholdMinor
               )) != nil {
                let env = environment
                Task {
                    await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: env)
                }
            }
            let label = draft.merchantText.nonEmpty ?? Self.kindLabel(item.kind)
            statusMessage = "已确认入账：\(label) \(formattedAmount(for: item))"
            errorMessage = nil
            drafts.removeValue(forKey: item.id)
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = Self.friendlyError(error)
            loadData()
        }
    }

    private func dismissItem(_ item: PendingInboxItem) {
        guard !busyItemIDs.contains(item.id) else { return }
        guard loadedLedgerID == environment.activeLedgerID, item.ledgerID == environment.activeLedgerID else {
            errorMessage = "当前账本已切换，已刷新收件箱。"
            loadData()
            return
        }

        busyItemIDs.insert(item.id)
        defer { busyItemIDs.remove(item.id) }

        do {
            try environment.pendingInboxRepository.dismissItem(id: item.id)
            statusMessage = "已忽略一条待确认草稿"
            errorMessage = nil
            drafts.removeValue(forKey: item.id)
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = Self.friendlyError(error)
            loadData()
        }
    }

    private func formattedAmount(for item: PendingInboxItem) -> String {
        let prefix: String
        switch item.kind {
        case .income, .refund: prefix = "+"
        case .expense: prefix = "-"
        default: prefix = ""
        }
        return "\(prefix)\(Money.format(item.amountMinor, currencyCode: item.currencyCode))"
    }

    private func amountColor(for kind: TransactionKind) -> Color {
        switch kind {
        case .income, .refund:
            environment.themeAccent.incomeColor(for: colorScheme)
        case .expense:
            environment.themeAccent.expenseColor(for: colorScheme)
        default:
            .primary
        }
    }

    private func refundParentLabel(_ detail: TransactionDetail) -> String {
        let title = detail.transaction.merchant?.nonEmpty
            ?? detail.transaction.note?.nonEmpty
            ?? "支出"
        return "\(title) \(Money.format(detail.transaction.amountMinor, currencyCode: currencyCode))"
    }

    private func orderedCategories(_ list: [LedgerCore.Category]) -> [LedgerCore.Category] {
        let roots = list.filter { $0.parentID == nil }
        let childrenByParent = Dictionary(grouping: list.filter { $0.parentID != nil }, by: \.parentID)
        var ordered: [LedgerCore.Category] = []
        for root in roots {
            ordered.append(root)
            if let children = childrenByParent[root.id] {
                ordered.append(contentsOf: children)
            }
        }
        let seen = Set(ordered.map(\.id))
        ordered.append(contentsOf: list.filter { !seen.contains($0.id) })
        return ordered
    }

    private static func sourceInfo(_ source: InboxSource) -> (label: String, icon: String, tint: Color) {
        switch source {
        case .applePay: ("Apple Pay", "wave.3.right", .blue)
        case .bankSMS: ("银行短信", "message.badge.filled.fill", .orange)
        case .screenshotOCR: ("截图 OCR", "doc.text.viewfinder", .purple)
        case .naturalLanguage: ("一句话速记", "sparkles", .teal)
        case .shortcut: ("快捷指令", "bolt.fill", .indigo)
        }
    }

    private static func kindLabel(_ kind: TransactionKind) -> String {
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

    private static func formattedTimestamp(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    private static func friendlyError(_ error: Error) -> String {
        if let inboxError = error as? PendingInboxRepositoryError {
            switch inboxError {
            case .invalidAmount: return "金额无效，无法入账。"
            case .unsupportedDraftKind: return "暂不支持该类型的收件箱草稿。"
            case .ledgerNotFound: return "当前账本不存在，请刷新后重试。"
            case .itemNotFound: return "该草稿已不存在，已为您刷新列表。"
            case .itemNotPending: return "该草稿已被处理，已为您刷新列表。"
            case .accountNotFound: return "所选账户不存在或已归档，请重新选择。"
            case .categoryNotFound: return "所选分类已删除，请重新选择。"
            case .crossLedgerReference: return "所选账户、分类或关联记录不属于当前账本。"
            case .receivableAccountNotAllowed: return "不能选择系统待报销/应收账户。"
            case .missingCounterpartyAccount: return "转账草稿必须选择转入账户。"
            case .missingRefundParent: return "退款草稿必须选择关联的原支出。"
            }
        }
        return QuickEntrySheet.friendlyError(error)
    }
}
