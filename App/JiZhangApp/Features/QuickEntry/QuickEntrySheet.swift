import LedgerCore
import PhotosUI
import SwiftUI
import UIKit

enum EntryMode: String, CaseIterable, Identifiable {
    case expense
    case income
    case transfer
    case refund
    case reimbursement
    case salary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .expense: "支出"
        case .income: "收入"
        case .transfer: "转账"
        case .refund: "退款"
        case .reimbursement: "报销"
        case .salary: "发薪"
        }
    }
}

struct QuickEntrySheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let initialMode: EntryMode
    let initialRefundParent: TransactionDetail?
    let initialReimbursementExpenseID: UUID?
    let editingDetail: TransactionDetail?
    let onSaved: (() -> Void)?

    @State private var mode: EntryMode
    @State private var expression: String = ""
    @State private var occurredAt: Date = Date()
    @State private var note: String = ""
    @State private var merchant: String = ""
    @State private var selectedSpendIntent: SpendIntent? = nil
    @State private var merchantSuggestions: [String] = []
    @State private var lifeRate: LifeHoursReferenceRate? = nil
    @State private var todayRemainingMinor: Int64? = nil
    @State private var reimbursableText: String = ""
    @State private var transferFeeText: String = ""
    @State private var showExtraDetails: Bool = false

    @State private var activeLedger: Ledger?
    @State private var expenseCategories: [LedgerCore.Category] = []
    @State private var allExpenseCategoriesByID: [UUID: LedgerCore.Category] = [:]
    @State private var incomeCategories: [LedgerCore.Category] = []
    @State private var accounts: [Account] = []
    @State private var recentExpenses: [TransactionDetail] = []
    @State private var pendingReimbursements: [PendingReimbursementItem] = []

    @State private var selectedCategoryID: UUID?
    @State private var selectedAccountID: UUID?
    @State private var toAccountID: UUID?
    @State private var selectedEntryCurrencyCode: String = "CNY"
    @State private var quickTemplates: [QuickEntryTemplate] = QuickEntryTemplateStore.load()
    @State private var autoRuleHint: String?
    @State private var selectedTags: [String] = []
    @State private var newTagInput: String = ""
    @State private var recentTags: [String] = []
    @State private var pendingAttachmentImages: [UIImage] = []
    @State private var pendingPhotoPickerItem: PhotosPickerItem?

    @State private var splitDrafts: [SplitDraft] = []
    @State private var isShowingSplitEditor: Bool = false
    @State private var isShowingNaturalLanguageSheet: Bool = false
    @State private var shouldDismissAfterNaturalLanguageSave: Bool = false

    // Refund state
    @State private var selectedRefundParentID: UUID?
    @State private var selectedRefundSplitID: UUID?
    @State private var refundReimbursableOffsetText: String = ""
    @State private var pendingOverRefund: OverRefundConfirmation?

    // Reimbursement state
    @State private var selectedReimbursementIDs: Set<UUID> = []
    @State private var reimbursementAmountTexts: [UUID: String] = [:]
    @State private var reimbursementTargetAccountID: UUID?

    // Salary state
    @State private var salaryProfile: SalaryProfile?
    @State private var salaryYearMonth: String = QuickEntrySheet.formatYearMonth(Date())
    @State private var salaryAccountID: UUID?
    @State private var housingFundAccountID: UUID?
    @State private var baseSalaryText: String = ""
    @State private var bonusText: String = ""
    @State private var allowanceText: String = ""
    @State private var taxText: String = ""
    @State private var socialSecurityText: String = ""
    @State private var housingFundPersonalText: String = ""
    @State private var housingFundCompanyText: String = ""
    @State private var otherDeductionText: String = ""

    private enum FocusedField: Hashable {
        case reimbursable
        case transferFee
        case merchant
        case note
        case refundOffset
        case other
    }

    @FocusState private var focusedField: FocusedField?
    @State private var pendingWriteOffItem: PendingReimbursementItem?
    @State private var errorMessage: String?
    @State private var statusBanner: String?
    @State private var saveHapticTrigger: Int = 0
    @State private var isSaving: Bool = false
    @State private var didApplyInitialContext: Bool = false
    @State private var didLoadSalaryDefaults: Bool = false

    init(
        initialMode: EntryMode = .expense,
        initialRefundParent: TransactionDetail? = nil,
        initialReimbursementExpenseID: UUID? = nil,
        editingDetail: TransactionDetail? = nil,
        onSaved: (() -> Void)? = nil
    ) {
        self.initialMode = initialMode
        self.initialRefundParent = initialRefundParent
        self.initialReimbursementExpenseID = initialReimbursementExpenseID
        self.editingDetail = editingDetail
        self.onSaved = onSaved

        if let editingDetail {
            let tx = editingDetail.transaction
            let mappedMode: EntryMode = switch tx.kind {
            case .expense: .expense
            case .income: .income
            case .transfer: .transfer
            case .refund: .refund
            case .reimbursementSettlement: .reimbursement
            case .salaryCredit: .salary
            case .balanceAdjustment: .expense
            }
            _mode = State(initialValue: mappedMode)
            _expression = State(initialValue: Self.plainAmount(from: tx.amountMinor))
            _occurredAt = State(initialValue: Date(timeIntervalSince1970: TimeInterval(tx.occurredAt) / 1000))
            _note = State(initialValue: tx.note ?? "")
            _merchant = State(initialValue: tx.merchant ?? "")
            _selectedSpendIntent = State(initialValue: tx.spendIntent)
            _selectedTags = State(initialValue: tx.decodedTags)
            _selectedAccountID = State(initialValue: tx.accountID)
            _toAccountID = State(initialValue: tx.counterpartyAccountID)
            _selectedCategoryID = State(initialValue: tx.categoryID)
            if tx.kind == .expense {
                _showExtraDetails = State(initialValue: true)
                if !editingDetail.splits.isEmpty {
                    _splitDrafts = State(
                        initialValue: editingDetail.splits.map { split in
                            SplitDraft(
                                id: split.id,
                                categoryID: split.categoryID,
                                amountText: Self.plainAmount(from: split.amountMinor),
                                reimbursableText: split.reimbursableMinor > 0 ? Self.plainAmount(from: split.reimbursableMinor) : "",
                                note: split.note ?? ""
                            )
                        }
                    )
                } else if tx.reimbursableMinor > 0 {
                    _reimbursableText = State(initialValue: Self.plainAmount(from: tx.reimbursableMinor))
                }
            }
            if tx.kind == .transfer && tx.feeMinor > 0 {
                _transferFeeText = State(initialValue: Self.plainAmount(from: tx.feeMinor))
            }
            if tx.kind == .refund {
                _selectedRefundParentID = State(initialValue: tx.parentTransactionID)
                _selectedRefundSplitID = State(initialValue: tx.parentSplitID)
            }
        } else {
            _mode = State(initialValue: initialMode)
            if let initialRefundParent {
                _selectedRefundParentID = State(initialValue: initialRefundParent.id)
            }
            if let initialReimbursementExpenseID {
                _selectedReimbursementIDs = State(initialValue: [initialReimbursementExpenseID])
            }
        }
    }

    private var isEditing: Bool { editingDetail != nil }

    private var editingTransaction: LedgerCore.Transaction? { editingDetail?.transaction }

    private var isEditingBalanceAdjustment: Bool { editingTransaction?.kind == .balanceAdjustment }

    private var isReferencedExpense: Bool {
        guard let detail = editingDetail, detail.transaction.kind == .expense else { return false }
        return !detail.refunds.isEmpty
            || !detail.reimbursementLinks.isEmpty
            || detail.transaction.writtenOffMinor > 0
            || detail.transaction.reimbursedMinor > 0
    }

    private var sheetTitle: String {
        guard let tx = editingTransaction else { return "记一笔" }
        return switch tx.kind {
        case .expense: "编辑支出"
        case .income: "编辑收入"
        case .transfer: "编辑转账"
        case .refund: "编辑退款"
        case .balanceAdjustment: "编辑余额校准"
        case .reimbursementSettlement: "编辑报销核销"
        case .salaryCredit: "编辑工资单"
        }
    }

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    private var regularAccounts: [Account] {
        accounts.filter { account in
            guard account.type != .receivable else { return false }
            if !account.isArchived { return true }
            if let tx = editingTransaction {
                return account.id == tx.accountID || account.id == tx.counterpartyAccountID
            }
            return false
        }
    }

    private var orderedExpenseCategories: [LedgerCore.Category] {
        Self.orderExpenseCategories(expenseCategories, at: Date())
    }

    private var splitEditorCategories: [LedgerCore.Category] {
        var result = orderedExpenseCategories
        var existingIDs = Set(result.map(\.id))
        if let splits = editingDetail?.splits {
            for split in splits where existingIDs.insert(split.categoryID).inserted {
                if let category = allExpenseCategoriesByID[split.categoryID] {
                    result.append(category)
                }
            }
        }
        return result
    }

    private var selectedRefundParent: TransactionDetail? {
        if let id = selectedRefundParentID {
            if let found = recentExpenses.first(where: { $0.id == id }) {
                return found
            }
            if let initialRefundParent, initialRefundParent.id == id {
                return initialRefundParent
            }
        }
        return recentExpenses.first
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                VStack(spacing: 0) {
                    if !isEditing {
                        modePicker
                            .padding(.horizontal, 14)
                            .padding(.top, 8)
                            .padding(.bottom, 10)
                    }

                    ScrollView {
                        VStack(spacing: 12) {
                            if let statusBanner {
                                let income = environment.themeAccent.incomeColor(for: colorScheme)
                                Label(statusBanner, systemImage: "checkmark.circle.fill")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(income)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .liquidGlassTintedCard(tint: income, padding: 12, cornerRadius: 16)
                            }

                            if regularAccounts.isEmpty && !isEditing {
                                quickCreateAccountCard
                            }

                            if isEditingBalanceAdjustment {
                                balanceAdjustmentEditForm
                            } else {
                                switch mode {
                                case .expense:
                                    expenseForm
                                case .income:
                                    incomeForm
                                case .transfer:
                                    transferForm
                                case .refund:
                                    refundForm
                                case .reimbursement:
                                    reimbursementForm
                                case .salary:
                                    salaryForm
                                }
                            }

                            if let errorMessage {
                                Text(errorMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 16)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, isEditing ? 10 : 0)
                        .padding(.bottom, 16)
                    }

                    if usesKeypad {
                        if focusedField == nil {
                            CalculatorKeypadView(
                                expression: $expression,
                                currencyCode: currencyCode,
                                requirePositive: true,
                                primaryActionTitle: isEditing ? "保存修改" : (mode == .refund ? "确认退款" : "完成"),
                                showSaveAnother: !isEditing && (mode == .expense || mode == .income || mode == .transfer),
                                isActionEnabled: !isSaving && !regularAccounts.isEmpty,
                                onSaveAnother: { submit(dismissAfter: false) },
                                onPrimaryAction: { submit(dismissAfter: true) }
                            )
                            .padding(.horizontal, 12)
                            .padding(.bottom, 8)
                        }
                    } else {
                        nonKeypadActionBar
                    }
                }
            }
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if !isEditing {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            focusedField = nil
                            isShowingNaturalLanguageSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "sparkles")
                                    .font(.caption.weight(.semibold))
                                Text("一句话速记")
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(environment.themeAccent.accentColor(for: colorScheme).opacity(0.14))
                            )
                            .foregroundStyle(environment.themeAccent.accentColor(for: colorScheme))
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focusedField = nil }
                }
            }
            .sheet(isPresented: $isShowingNaturalLanguageSheet, onDismiss: {
                if shouldDismissAfterNaturalLanguageSave {
                    shouldDismissAfterNaturalLanguageSave = false
                    dismiss()
                }
            }) {
                NaturalLanguageEntrySheet {
                    onSaved?()
                    shouldDismissAfterNaturalLanguageSave = true
                }
            }
            .sheet(isPresented: $isShowingSplitEditor) {
                let totalMinor = (try? ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true).get()) ?? 0
                SplitEditorView(
                    totalAmountMinor: max(0, totalMinor),
                    categories: splitEditorCategories,
                    currencyCode: currencyCode,
                    drafts: $splitDrafts
                )
            }
            .alert(
                "确认超额退款",
                isPresented: Binding(
                    get: { pendingOverRefund != nil },
                    set: { if !$0 { pendingOverRefund = nil } }
                ),
                presenting: pendingOverRefund
            ) { info in
                Button("取消", role: .cancel) { pendingOverRefund = nil }
                Button(isEditing ? "仍要保存修改" : "仍要记录退款", role: .destructive) {
                    pendingOverRefund = nil
                    if let editingDetail {
                        saveEditedTransaction(editingDetail, allowOverRefund: true)
                    } else {
                        saveRefund(
                            amountMinor: info.requestedMinor,
                            dismissAfter: info.dismissAfter,
                            allowOverRefund: true
                        )
                    }
                }
            } message: { info in
                Text(
                    "已退款 \(Money.format(info.existingRefundMinor, currencyCode: currencyCode))，" +
                    "本次退款 \(Money.format(info.requestedMinor, currencyCode: currencyCode))，" +
                    "合计超过原支出 \(Money.format(info.limitMinor, currencyCode: currencyCode))。"
                )
            }
            .alert(
                "剩余待报销转个人支出",
                isPresented: Binding(
                    get: { pendingWriteOffItem != nil },
                    set: { if !$0 { pendingWriteOffItem = nil } }
                ),
                presenting: pendingWriteOffItem
            ) { item in
                Button("取消", role: .cancel) { pendingWriteOffItem = nil }
                Button("确认转个人", role: .destructive) {
                    pendingWriteOffItem = nil
                    writeOffItem(item)
                }
            } message: { item in
                Text("将剩余 \(Money.format(item.pendingMinor, currencyCode: currencyCode)) 待报销金额计入个人支出。")
            }
            .onChange(of: mode) { _, newMode in
                focusedField = nil
                errorMessage = nil
                statusBanner = nil
                syncCategoryForMode(newMode)
            }
            .onChange(of: selectedRefundParentID) { _, _ in
                selectedRefundSplitID = nil
                refundReimbursableOffsetText = ""
            }
            .onChange(of: selectedCategoryID) { _, _ in
                refreshMerchantSuggestions()
            }
            .task(id: environment.refreshToken) {
                loadContext()
            }
            .sensoryFeedback(.success, trigger: saveHapticTrigger)
        }
    }

    private var usesKeypad: Bool {
        if isEditingBalanceAdjustment || isReferencedExpense {
            return false
        }
        switch mode {
        case .expense, .income, .transfer, .refund: return true
        case .reimbursement, .salary: return false
        }
    }

    private var modePicker: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(EntryMode.allCases) { item in
                    let isSelected = mode == item
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            mode = item
                        }
                    } label: {
                        Text(item.title)
                            .font(.footnote.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .background(
                                Capsule()
                                    .fill(isSelected ? accent.opacity(0.92) : .clear)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(
                        isSelected ? .regular.tint(accent).interactive() : .regular.interactive(),
                        in: .capsule
                    )
                }
            }
        }
    }

    private var quickCreateAccountCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("还没有常用账户，先快速创建一个", systemImage: "wallet.bifold")
                .font(.subheadline.weight(.semibold))
            Text("系统默认仅创建「待报销/应收」账户。轻点即可添加常用资金账户并自动选中。")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    quickAccountPill(name: "微信零钱", type: .digitalWallet, icon: "message.fill")
                    quickAccountPill(name: "支付宝", type: .digitalWallet, icon: "qrcode")
                    quickAccountPill(name: "现金", type: .cash, icon: "banknote")
                    quickAccountPill(name: "招商储蓄卡", type: .debitCard, icon: "creditcard.fill")
                }
            }
        }
        .cardContainerStyle()
    }

    private func quickAccountPill(name: String, type: AccountType, icon: String) -> some View {
        Button {
            createQuickAccount(name: name, type: type, icon: icon)
        } label: {
            Label(name, systemImage: icon)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Expense Form

    private var expenseForm: some View {
        VStack(spacing: 12) {
            if isReferencedExpense, let tx = editingTransaction {
                VStack(alignment: .leading, spacing: 8) {
                    Label("此账单已有关联退款或报销，仅支持修改日期、分类（非拆单）、商户与备注", systemImage: "lock.shield")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.orange)
                    HStack {
                        Text("锁定金额")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(Money.format(tx.amountMinor, currencyCode: tx.currencyCode))
                            .font(.headline.weight(.bold))
                            .monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .liquidGlassTintedCard(tint: .orange, padding: 12, cornerRadius: 18)
            }

            if !(isReferencedExpense && editingTransaction?.isSplit == true) {
                if let liveBanner = liveLifeHoursPreview {
                    HStack(spacing: 8) {
                        Image(systemName: liveBanner.isHeavy ? "exclamationmark.triangle.fill" : "clock.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(liveBanner.isHeavy ? .orange : environment.themeAccent.accentColor(for: colorScheme))
                        Text(liveBanner.text)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(liveBanner.isHeavy ? .orange : .primary)
                        Spacer(minLength: 0)
                    }
                    .liquidGlassTintedCard(
                        tint: liveBanner.isHeavy ? .orange : environment.themeAccent.accentColor(for: colorScheme),
                        padding: 10,
                        cornerRadius: 16
                    )
                }

                categoryGrid(orderedExpenseCategories, isExpense: true)

                if editingDetail == nil {
                    quickTemplatesBar
                }

                if let autoRuleHint {
                    Label(autoRuleHint, systemImage: "wand.and.stars")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(environment.themeAccent.accentColor(for: colorScheme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }

                spendIntentPickerBar

                if !merchantSuggestions.isEmpty {
                    merchantSuggestionsBar
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "square.split.2x1")
                        .foregroundStyle(.secondary)
                    Text("拆单账单已关联退款或报销，不支持修改拆单明细与分类")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .cardContainerStyle(padding: 12, cornerRadius: 18)
            }

            VStack(spacing: 0) {
                accountPickerRow(title: "付款账户", selection: $selectedAccountID)
                    .disabled(isReferencedExpense)
                    .opacity(isReferencedExpense ? 0.6 : 1)
                Divider().padding(.leading, 14)

                Button {
                    isShowingSplitEditor = true
                } label: {
                    HStack {
                        Label("拆单", systemImage: "square.split.2x1")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(splitDrafts.isEmpty ? "未拆分" : "已拆 \(splitDrafts.count) 项")
                            .font(.subheadline)
                            .foregroundStyle(splitDrafts.isEmpty ? Color.secondary : Color.accentColor)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 46)
                }
                .buttonStyle(.plain)
                .disabled(isReferencedExpense)
                .opacity(isReferencedExpense ? 0.6 : 1)

                if splitDrafts.isEmpty {
                    Divider().padding(.leading, 14)
                    HStack {
                        Label("待报销 / AA", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                            .foregroundStyle(.primary)
                        Spacer()
                        TextField("0.00", text: $reimbursableText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($focusedField, equals: .reimbursable)
                            .disabled(isReferencedExpense)
                            .frame(width: 110)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 46)
                    .opacity(isReferencedExpense ? 0.6 : 1)
                }

                Divider().padding(.leading, 14)
                extraDetailsToggleRow

                if showExtraDetails {
                    Divider().padding(.leading, 14)
                    currencyConversionRow
                    Divider().padding(.leading, 14)
                    dateRow
                    Divider().padding(.leading, 14)
                    textInputRow(label: "商户", icon: "storefront", placeholder: "可选", text: $merchant, focus: .merchant)
                        .onChange(of: merchant) { _, newValue in
                            applyLiveMerchantAutoRule(for: newValue)
                        }
                    Divider().padding(.leading, 14)
                    textInputRow(label: "备注", icon: "note.text", placeholder: "可选", text: $note, focus: .note)
                    Divider().padding(.leading, 14)
                    tagsEditorRow
                    if editingDetail == nil {
                        Divider().padding(.leading, 14)
                        pendingAttachmentRow
                    }
                }
            }
            .cardContainerStyle(padding: 0)
        }
    }

    private var liveLifeHoursPreview: (text: String, isHeavy: Bool)? {
        guard let rate = lifeRate,
              case .success(let amountMinor) = ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true),
              amountMinor > 0,
              let mins = LifeHoursFormatter.minutes(forAmountMinor: amountMinor, hourlyRateMinor: rate.hourlyRateMinor) else {
            return nil
        }
        let formatted = LifeHoursFormatter.format(minutes: mins, dailyStandardMinutes: rate.dailyStandardMinutes)
        let isHeavy = mins >= Int64(max(60, rate.dailyStandardMinutes))
        if isHeavy {
            return ("折合工时 ≈ \(formatted) · 值得你上这么久吗？", true)
        }
        return ("折合工时 ≈ \(formatted)（按 \(Money.format(rate.hourlyRateMinor, currencyCode: rate.currencyCode))/h）", false)
    }

    private var spendIntentPickerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("消费意图（可选）")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if selectedSpendIntent == .impulse {
                    Text("7 天后自动提醒复盘")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            HStack(spacing: 8) {
                ForEach(SpendIntent.allCases) { intent in
                    let isSelected = selectedSpendIntent == intent
                    let tint: Color = switch intent {
                    case .essential: .blue
                    case .joy: .purple
                    case .impulse: .orange
                    case .social: .pink
                    }
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            selectedSpendIntent = isSelected ? nil : intent
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: intent.systemImage)
                                .font(.caption2)
                            Text(intent.displayName)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                        }
                        .foregroundStyle(isSelected ? .white : tint)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            Capsule()
                                .fill(isSelected ? tint : tint.opacity(colorScheme == .dark ? 0.18 : 0.10))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .cardContainerStyle(padding: 12, cornerRadius: 18)
    }

    private var merchantSuggestionsBar: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                ForEach(merchantSuggestions, id: \.self) { name in
                    let isSelected = merchant.trimmingCharacters(in: .whitespacesAndNewlines) == name
                    Button {
                        withAnimation(.snappy(duration: 0.16)) {
                            merchant = isSelected ? "" : name
                        }
                    } label: {
                        Text(name)
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(isSelected ? accent : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.055))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    // MARK: - Balance Adjustment Edit Form

    private var balanceAdjustmentEditForm: some View {
        let tx = editingTransaction
        let subtypeLabel = tx?.adjustmentSubtype == .valuationChange ? "估值变动" : "余额校准"
        let accountName = regularAccounts.first(where: { $0.id == tx?.accountID })?.name ?? "账户"
        let deltaMinor = tx?.signedDeltaMinor ?? 0
        let deltaColor = deltaMinor >= 0
            ? environment.themeAccent.incomeColor(for: colorScheme)
            : environment.themeAccent.expenseColor(for: colorScheme)

        return VStack(spacing: 12) {
            VStack(spacing: 6) {
                Text("\(subtypeLabel)（差额只读）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(Money.format(deltaMinor, currencyCode: tx?.currencyCode ?? currencyCode, showSign: true))
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(deltaColor)
                Text("账户：\(accountName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .cardContainerStyle(padding: 18, cornerRadius: 22)

            VStack(spacing: 0) {
                dateRow
                Divider().padding(.leading, 14)
                textInputRow(label: "备注", icon: "note.text", placeholder: "可选", text: $note)
            }
            .cardContainerStyle(padding: 0)
        }
    }

    // MARK: - Income Form

    private var incomeForm: some View {
        VStack(spacing: 12) {
            categoryGrid(incomeCategories, isExpense: false)

            VStack(spacing: 0) {
                accountPickerRow(title: "入账账户", selection: $selectedAccountID)
                Divider().padding(.leading, 14)
                dateRow
                if isEditing {
                    Divider().padding(.leading, 14)
                    textInputRow(label: "商户", icon: "storefront", placeholder: "可选", text: $merchant, focus: .merchant)
                        .onChange(of: merchant) { _, newValue in
                            applyLiveMerchantAutoRule(for: newValue)
                        }
                }
                Divider().padding(.leading, 14)
                textInputRow(label: "备注", icon: "note.text", placeholder: "可选", text: $note)
            }
            .cardContainerStyle(padding: 0)
        }
    }

    // MARK: - Transfer Form

    private var transferForm: some View {
        VStack(spacing: 0) {
            accountPickerRow(title: "转出账户", selection: $selectedAccountID)
            Divider().padding(.leading, 14)
            accountPickerRow(title: "转入账户", selection: $toAccountID)
            Divider().padding(.leading, 14)
            HStack {
                Label("手续费", systemImage: "percent")
                    .foregroundStyle(.primary)
                Spacer()
                TextField("0.00", text: $transferFeeText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .focused($focusedField, equals: .transferFee)
                    .frame(width: 110)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            Divider().padding(.leading, 14)
            dateRow
            Divider().padding(.leading, 14)
            textInputRow(label: "备注", icon: "note.text", placeholder: "可选", text: $note)
        }
        .cardContainerStyle(padding: 0)
    }

    // MARK: - Refund Form

    private var refundForm: some View {
        VStack(spacing: 12) {
            if !isEditing && recentExpenses.isEmpty && initialRefundParent == nil {
                ContentUnavailableView(
                    "暂无可退款支出",
                    systemImage: "arrow.uturn.backward.circle",
                    description: Text("请先记录一笔支出，再从这里或明细页发起退款。")
                )
                .cardContainerStyle()
            } else {
                VStack(spacing: 0) {
                    if isEditing, let tx = editingTransaction {
                        HStack {
                            Label("关联支出", systemImage: "link")
                            Spacer()
                            if let parent = recentExpenses.first(where: { $0.id == tx.parentTransactionID }) {
                                Text(refundParentLabel(parent))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("已关联原支出")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 46)

                        if tx.refundReimbursableOffsetMinor > 0 {
                            Divider().padding(.leading, 14)
                            HStack {
                                Text("已抵扣待报销")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Money.format(tx.refundReimbursableOffsetMinor, currencyCode: tx.currencyCode))（新金额不可低于此值）")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.orange)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                        }
                    } else {
                        HStack {
                            Label("关联支出", systemImage: "link")
                            Spacer()
                            Picker("关联支出", selection: $selectedRefundParentID) {
                                ForEach(refundParentCandidates) { detail in
                                    Text(refundParentLabel(detail)).tag(UUID?.some(detail.id))
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 46)

                        if let parent = selectedRefundParent {
                            if !parent.splits.isEmpty {
                                Divider().padding(.leading, 14)
                                HStack {
                                    Label("关联拆单行", systemImage: "square.split.2x1")
                                    Spacer()
                                    Picker("拆单行", selection: $selectedRefundSplitID) {
                                        Text("整笔支出").tag(UUID?.none)
                                        ForEach(parent.splits) { split in
                                            let catName = allExpenseCategoriesByID[split.categoryID]?.name ?? "分类"
                                            Text("\(catName) \(Money.format(split.amountMinor, currencyCode: currencyCode))")
                                                .tag(UUID?.some(split.id))
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.menu)
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 46)
                            }

                            Divider().padding(.leading, 14)
                            HStack {
                                Text("原支出 \(Money.format(parent.transaction.amountMinor, currencyCode: currencyCode))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("已退 \(Money.format(parent.totalRefundedMinor, currencyCode: currencyCode)) · 净付 \(Money.format(parent.netPaidMinor, currencyCode: currencyCode))")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)

                            if parent.pendingReimbursableMinor > 0 {
                                Divider().padding(.leading, 14)
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("抵扣待报销金额")
                                            .font(.subheadline)
                                        Text("当前待报销 \(Money.format(parent.pendingReimbursableMinor, currencyCode: currencyCode))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    TextField("默认自动抵扣", text: $refundReimbursableOffsetText)
                                        .keyboardType(.decimalPad)
                                        .multilineTextAlignment(.trailing)
                                        .monospacedDigit()
                                        .focused($focusedField, equals: .refundOffset)
                                        .frame(width: 110)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                            }
                        }
                    }

                    Divider().padding(.leading, 14)
                    accountPickerRow(title: "退回账户", selection: $selectedAccountID)
                    Divider().padding(.leading, 14)
                    dateRow
                    Divider().padding(.leading, 14)
                    textInputRow(label: "备注", icon: "note.text", placeholder: "可选", text: $note)
                }
                .cardContainerStyle(padding: 0)
            }
        }
    }

    // MARK: - Reimbursement Form

    private var reimbursementForm: some View {
        VStack(spacing: 12) {
            if pendingReimbursements.isEmpty {
                ContentUnavailableView(
                    "暂无待报销项目",
                    systemImage: "checkmark.seal",
                    description: Text("记账时填写「待报销 / AA」金额的支出会出现在这里等待核销。")
                )
                .cardContainerStyle()
            } else {
                VStack(spacing: 0) {
                    accountPickerRow(title: "收款账户", selection: $reimbursementTargetAccountID)
                    Divider().padding(.leading, 14)
                    dateRow
                    Divider().padding(.leading, 14)
                    textInputRow(label: "备注", icon: "note.text", placeholder: "可选", text: $note)
                }
                .cardContainerStyle(padding: 0)

                VStack(alignment: .leading, spacing: 8) {
                    Text("选择核销项目")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

                    ForEach(pendingReimbursements) { item in
                        reimbursementItemCard(item)
                    }
                }
            }
        }
    }

    private func reimbursementItemCard(_ item: PendingReimbursementItem) -> some View {
        let isSelected = selectedReimbursementIDs.contains(item.id)
        let title = item.expense.merchant?.nonEmpty
            ?? item.expense.categoryID.flatMap { allExpenseCategoriesByID[$0]?.name }
            ?? item.expense.note?.nonEmpty
            ?? "支出"

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    if isSelected {
                        selectedReimbursementIDs.remove(item.id)
                    } else {
                        selectedReimbursementIDs.insert(item.id)
                        if reimbursementAmountTexts[item.id] == nil {
                            reimbursementAmountTexts[item.id] = Self.plainAmount(from: item.pendingMinor)
                        }
                    }
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text("\(Self.formatShortDate(item.expense.occurredAt)) · 待报销 \(Money.format(item.pendingMinor, currencyCode: currencyCode))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("转个人") {
                    pendingWriteOffItem = item
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(.orange)
            }

            if isSelected {
                HStack {
                    Text("本次核销金额")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    TextField(
                        Self.plainAmount(from: item.pendingMinor),
                        text: Binding(
                            get: { reimbursementAmountTexts[item.id] ?? Self.plainAmount(from: item.pendingMinor) },
                            set: { reimbursementAmountTexts[item.id] = $0 }
                        )
                    )
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .other)
                    .frame(width: 120)
                }
            }
        }
        .cardContainerStyle()
    }

    // MARK: - Salary Form

    private var salaryForm: some View {
        VStack(spacing: 12) {
            if activeLedger?.kind != .personal {
                ContentUnavailableView(
                    "仅支持个人账本",
                    systemImage: "person.crop.circle.badge.exclamationmark",
                    description: Text("请切换到个人账本后记录发薪。")
                )
                .cardContainerStyle()
            } else {
                HStack(spacing: 10) {
                    Image(systemName: salaryProfile != nil ? "sparkles" : "info.circle")
                        .foregroundStyle(salaryProfile != nil ? Color.green : Color.orange)
                    Text(salaryProfile != nil ? "已根据薪资模板预填，确认后自动计入工资与公积金" : "未设置薪资模板，可直接录入本月一次性工资单")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .cardContainerStyle(padding: 12)

                VStack(spacing: 0) {
                    textInputRow(label: "月份", icon: "calendar", placeholder: "YYYY-MM", text: $salaryYearMonth)
                    Divider().padding(.leading, 14)
                    dateRow
                    Divider().padding(.leading, 14)
                    accountPickerRow(title: "工资卡", selection: $salaryAccountID)
                    Divider().padding(.leading, 14)
                    HStack {
                        Label("公积金账户", systemImage: "building.columns")
                        Spacer()
                        Picker("公积金账户", selection: $housingFundAccountID) {
                            Text("不单独入账").tag(UUID?.none)
                            ForEach(regularAccounts) { account in
                                Text(account.name).tag(UUID?.some(account.id))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 46)
                }
                .cardContainerStyle(padding: 0)

                VStack(spacing: 0) {
                    salaryAmountRow("基本工资", text: $baseSalaryText)
                    Divider().padding(.leading, 14)
                    salaryAmountRow("奖金", text: $bonusText)
                    Divider().padding(.leading, 14)
                    salaryAmountRow("津贴/补贴", text: $allowanceText)
                    Divider().padding(.leading, 14)
                    salaryAmountRow("个人所得税", text: $taxText)
                    Divider().padding(.leading, 14)
                    salaryAmountRow("社保（个人）", text: $socialSecurityText)
                    Divider().padding(.leading, 14)
                    salaryAmountRow("公积金（个人）", text: $housingFundPersonalText)
                    Divider().padding(.leading, 14)
                    salaryAmountRow("公积金（公司）", text: $housingFundCompanyText)
                    Divider().padding(.leading, 14)
                    salaryAmountRow("其他扣款", text: $otherDeductionText)
                    Divider().padding(.leading, 14)
                    textInputRow(label: "备注", icon: "note.text", placeholder: "可选", text: $note)
                }
                .cardContainerStyle(padding: 0)

                if let previewNetPay = computedSalaryNetPay {
                    HStack {
                        Text("预计实发到账")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(Money.format(previewNetPay, currencyCode: currencyCode))
                            .font(.title3.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(previewNetPay >= 0 ? Color.green : Color.red)
                    }
                    .cardContainerStyle()
                }
            }
        }
    }

    private func salaryAmountRow(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            TextField("0.00", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .focused($focusedField, equals: .other)
                .frame(width: 120)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
    }

    private var computedSalaryNetPay: Int64? {
        let earnings = [baseSalaryText, bonusText, allowanceText]
        let deductions = [taxText, socialSecurityText, housingFundPersonalText, otherDeductionText]
        var gross: Int64 = 0
        for field in earnings {
            guard let amount = parseStrictOptionalMinor(field) else { return nil }
            let (next, overflow) = gross.addingReportingOverflow(amount)
            guard !overflow else { return nil }
            gross = next
        }
        var totalDeductions: Int64 = 0
        for field in deductions {
            guard let amount = parseStrictOptionalMinor(field) else { return nil }
            let (next, overflow) = totalDeductions.addingReportingOverflow(amount)
            guard !overflow else { return nil }
            totalDeductions = next
        }
        let (net, overflow) = gross.subtractingReportingOverflow(totalDeductions)
        return overflow ? nil : net
    }

    private var nonKeypadActionBar: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let isEnabled = !isSaving && canSubmitNonKeypad
        return GlassEffectContainer {
            Button {
                submit(dismissAfter: true)
            } label: {
                Text(isEditing ? "保存修改" : (mode == .reimbursement ? "确认核销" : "确认发薪入账"))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(isEnabled ? Color.white : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(
                        Capsule()
                            .fill(isEnabled ? accent.opacity(0.92) : Color.primary.opacity(0.08))
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(
                isEnabled ? .regular.tint(accent).interactive() : .regular,
                in: .capsule
            )
            .disabled(!isEnabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var canSubmitNonKeypad: Bool {
        if isEditingBalanceAdjustment || isReferencedExpense {
            return true
        }
        switch mode {
        case .reimbursement:
            return !pendingReimbursements.isEmpty && !selectedReimbursementIDs.isEmpty && reimbursementTargetAccountID != nil
        case .salary:
            return activeLedger?.kind == .personal && salaryAccountID != nil
        default:
            return false
        }
    }

    // MARK: - Shared Form Components

    private func categoryGrid(_ categories: [LedgerCore.Category], isExpense: Bool) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 5)
        return VStack(alignment: .leading, spacing: 8) {
            if isExpense {
                HStack {
                    Text("分类")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(Self.timeHintLabel(at: Date()))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(categories) { category in
                    let isSelected = selectedCategoryID == category.id
                    let tint = LedgerTheme.color(for: category.colorToken)
                    Button {
                        selectedCategoryID = category.id
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: category.icon)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(isSelected ? .white : tint)
                                .frame(width: 40, height: 40)
                                .background(
                                    Circle()
                                        .fill(isSelected ? tint : tint.opacity(0.14))
                                )
                            Text(category.name)
                                .font(.caption2.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                            if category.deletedAt != nil {
                                Text("（已删除）")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .cardContainerStyle()
    }

    private func accountPickerRow(title: String, selection: Binding<UUID?>) -> some View {
        HStack {
            Label(title, systemImage: "creditcard")
            Spacer()
            if regularAccounts.isEmpty {
                Text("暂无账户")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Picker(title, selection: selection) {
                    ForEach(regularAccounts) { account in
                        Text(account.name).tag(UUID?.some(account.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
    }

    private var extraDetailsToggleRow: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                showExtraDetails.toggle()
            }
        } label: {
            HStack {
                Label("时间 · 商户 · 备注", systemImage: "slider.horizontal.3")
                    .foregroundStyle(.primary)
                Spacer()
                Text(showExtraDetails ? "收起" : "展开")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Image(systemName: showExtraDetails ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
    }

    private var dateRow: some View {
        DatePicker("日期", selection: $occurredAt, displayedComponents: [.date, .hourAndMinute])
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
    }

    private func textInputRow(
        label: String,
        icon: String,
        placeholder: String,
        text: Binding<String>,
        focus: FocusedField = .note
    ) -> some View {
        HStack {
            Label(label, systemImage: icon)
            Spacer()
            TextField(placeholder, text: text)
                .multilineTextAlignment(.trailing)
                .focused($focusedField, equals: focus)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
    }

    // MARK: - Data Loading & Submission

    private var refundParentCandidates: [TransactionDetail] {
        var list = recentExpenses
        if let initialRefundParent, !list.contains(where: { $0.id == initialRefundParent.id }) {
            list.insert(initialRefundParent, at: 0)
        }
        return list
    }

    private func refundParentLabel(_ detail: TransactionDetail) -> String {
        let name = detail.transaction.merchant?.nonEmpty
            ?? detail.transaction.categoryID.flatMap { allExpenseCategoriesByID[$0]?.name }
            ?? detail.transaction.note?.nonEmpty
            ?? "支出"
        return "\(name) \(Money.format(detail.transaction.amountMinor, currencyCode: currencyCode))"
    }

    private func loadContext() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            activeLedger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
            guard let ledgerID = activeLedger?.id else { return }

            let allExpense = try environment.ledgerRepository.listCategories(
                ledgerID: ledgerID,
                direction: .expense,
                includeDeleted: true
            )
            let allIncome = try environment.ledgerRepository.listCategories(
                ledgerID: ledgerID,
                direction: .income,
                includeDeleted: true
            )
            allExpenseCategoriesByID = Dictionary(uniqueKeysWithValues: allExpense.map { ($0.id, $0) })
            expenseCategories = allExpense.filter { category in
                category.deletedAt == nil
                    || (isEditing && editingTransaction?.kind == .expense && category.id == editingTransaction?.categoryID)
            }
            incomeCategories = allIncome.filter { category in
                category.deletedAt == nil
                    || (isEditing && editingTransaction?.kind == .income && category.id == editingTransaction?.categoryID)
            }
            accounts = try environment.accountRepository.listAccountBalances(
                ledgerID: ledgerID,
                asOfMs: nil,
                includeArchived: isEditing
            ).map(\.account)

            recentExpenses = try environment.transactionRepository.fetchRecentExpenses(
                ledgerID: ledgerID,
                limit: 30
            )
            pendingReimbursements = try environment.transactionRepository.listPendingReimbursements(ledgerID: ledgerID)

            let validRegular = regularAccounts
            if selectedAccountID == nil || !validRegular.contains(where: { $0.id == selectedAccountID }) {
                if let lastID = environment.lastUsedAccountID,
                   validRegular.contains(where: { $0.id == lastID }) {
                    selectedAccountID = lastID
                } else {
                    selectedAccountID = validRegular.first?.id
                }
            }
            if toAccountID == nil || !validRegular.contains(where: { $0.id == toAccountID }) {
                toAccountID = validRegular.dropFirst().first?.id ?? validRegular.first?.id
            }
            if reimbursementTargetAccountID == nil || !validRegular.contains(where: { $0.id == reimbursementTargetAccountID }) {
                reimbursementTargetAccountID = validRegular.first?.id
            }
            if selectedRefundParentID == nil {
                selectedRefundParentID = initialRefundParent?.id ?? recentExpenses.first?.id
            }
            for item in pendingReimbursements where reimbursementAmountTexts[item.id] == nil {
                reimbursementAmountTexts[item.id] = Self.plainAmount(from: item.pendingMinor)
            }
            selectedReimbursementIDs = selectedReimbursementIDs.filter { id in
                pendingReimbursements.contains(where: { $0.id == id })
            }
            if !didApplyInitialContext {
                didApplyInitialContext = true
                if let initialID = initialReimbursementExpenseID,
                   pendingReimbursements.contains(where: { $0.id == initialID }) {
                    selectedReimbursementIDs.insert(initialID)
                }
            }

            syncCategoryForMode(mode)
            refreshMerchantSuggestions()

            let now = Date()
            let nowComps = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: now)
            if let year = nowComps.year, let month = nowComps.month,
               let dashboard = try? environment.lifeHoursService.computeDashboard(
                   ledgerID: ledgerID,
                   year: year,
                   month: month,
                   referenceDate: now,
                   savingsTargetMinor: environment.monthlySavingsTargetMinor
               ) {
                lifeRate = dashboard.lifeRate
                todayRemainingMinor = dashboard.safeToSpend.status == .unconfigured
                    ? nil
                    : dashboard.safeToSpend.todayRemainingMinor
            }

            if activeLedger?.kind == .personal {
                let profile = try environment.salaryRepository.activeProfile(ledgerID: ledgerID)
                salaryProfile = profile
                if !didLoadSalaryDefaults {
                    didLoadSalaryDefaults = true
                    if let profile {
                        salaryAccountID = validRegular.contains(where: { $0.id == profile.salaryAccountID })
                            ? profile.salaryAccountID
                            : validRegular.first?.id
                        if let fundID = profile.housingFundAccountID,
                           validRegular.contains(where: { $0.id == fundID }) {
                            housingFundAccountID = fundID
                        } else {
                            housingFundAccountID = nil
                        }
                        if profile.baseSalaryMinor > 0 {
                            baseSalaryText = Self.plainAmount(from: profile.baseSalaryMinor)
                        }
                        if profile.fixedAllowanceMinor > 0 {
                            allowanceText = Self.plainAmount(from: profile.fixedAllowanceMinor)
                        }
                        if profile.estimatedTaxMinor > 0 {
                            taxText = Self.plainAmount(from: profile.estimatedTaxMinor)
                        }
                        let socialTotal = profile.pensionPersonalMinor
                            + profile.medicalPersonalMinor
                            + profile.unemploymentPersonalMinor
                            + profile.otherSocialSecurityMinor
                        if socialTotal > 0 {
                            socialSecurityText = Self.plainAmount(from: socialTotal)
                        }
                        if profile.housingFundPersonalMinor > 0 {
                            housingFundPersonalText = Self.plainAmount(from: profile.housingFundPersonalMinor)
                        }
                        if profile.housingFundCompanyMinor > 0 {
                            housingFundCompanyText = Self.plainAmount(from: profile.housingFundCompanyMinor)
                        }
                    } else if salaryAccountID == nil {
                        salaryAccountID = validRegular.first?.id
                    }
                } else {
                    if let currentSalaryID = salaryAccountID,
                       !validRegular.contains(where: { $0.id == currentSalaryID }) {
                        salaryAccountID = validRegular.first?.id
                    } else if salaryAccountID == nil {
                        salaryAccountID = validRegular.first?.id
                    }
                    if let currentFundID = housingFundAccountID,
                       !validRegular.contains(where: { $0.id == currentFundID }) {
                        housingFundAccountID = nil
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func refreshMerchantSuggestions() {
        guard let ledgerID = activeLedger?.id else {
            merchantSuggestions = []
            return
        }
        let catSuggestions = (try? environment.transactionRepository.recentMerchantSuggestions(
            ledgerID: ledgerID,
            categoryID: selectedCategoryID,
            limit: 6
        )) ?? []
        if catSuggestions.count >= 4 {
            merchantSuggestions = catSuggestions
            return
        }
        let globalSuggestions = (try? environment.transactionRepository.recentMerchantSuggestions(
            ledgerID: ledgerID,
            categoryID: nil,
            limit: 6
        )) ?? []
        var merged = catSuggestions
        for item in globalSuggestions where !merged.contains(item) && merged.count < 6 {
            merged.append(item)
        }
        merchantSuggestions = merged
    }

    private func syncCategoryForMode(_ targetMode: EntryMode) {
        if isEditing {
            if editingTransaction?.isSplit == true {
                return
            }
            if let originalID = editingTransaction?.categoryID,
               selectedCategoryID == originalID {
                return
            }
        }
        switch targetMode {
        case .expense:
            if selectedCategoryID == nil || !expenseCategories.contains(where: { $0.id == selectedCategoryID }) {
                selectedCategoryID = orderedExpenseCategories.first?.id
            }
        case .income:
            if selectedCategoryID == nil || !incomeCategories.contains(where: { $0.id == selectedCategoryID }) {
                selectedCategoryID = incomeCategories.first?.id
            }
        default:
            break
        }
    }

    private func createQuickAccount(name: String, type: AccountType, icon: String) {
        guard let ledgerID = activeLedger?.id else { return }
        do {
            let created = try environment.accountRepository.createAccount(
                CreateAccountInput(
                    ledgerID: ledgerID,
                    name: name,
                    type: type,
                    currencyCode: currencyCode,
                    icon: icon,
                    actorID: environment.localUserID
                )
            )
            environment.notifyMutation()
            loadContext()
            selectedAccountID = created.id
            reimbursementTargetAccountID = created.id
            salaryAccountID = created.id
            statusBanner = "已创建账户「\(name)」"
            errorMessage = nil
        } catch {
            errorMessage = Self.friendlyError(error)
        }
    }

    private func submit(dismissAfter: Bool) {
        errorMessage = nil
        statusBanner = nil
        isSaving = true
        defer { isSaving = false }

        if let editingDetail {
            saveEditedTransaction(editingDetail)
            return
        }

        switch mode {
        case .expense:
            saveExpense(dismissAfter: dismissAfter)
        case .income:
            saveIncome(dismissAfter: dismissAfter)
        case .transfer:
            saveTransfer(dismissAfter: dismissAfter)
        case .refund:
            guard case .success(let amountMinor) = ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true) else {
                errorMessage = "请输入大于 0 的有效金额"
                return
            }
            saveRefund(amountMinor: amountMinor, dismissAfter: dismissAfter, allowOverRefund: false)
        case .reimbursement:
            saveReimbursement()
        case .salary:
            saveSalary()
        }
    }

    private func saveEditedTransaction(_ detail: TransactionDetail, allowOverRefund: Bool = false) {
        let tx = detail.transaction
        let occurredMs = Self.timestampMs(occurredAt)

        do {
            switch tx.kind {
            case .balanceAdjustment:
                _ = try environment.transactionRepository.updateTransaction(
                    UpdateTransactionInput(
                        transactionID: tx.id,
                        amountMinor: tx.amountMinor,
                        occurredAtMs: occurredMs,
                        accountID: tx.accountID,
                        note: note.nonEmpty,
                        actorID: environment.localUserID
                    )
                )

            case .expense:
                if isReferencedExpense {
                    let preservedSplits = detail.splits.map {
                        SplitInput(
                            categoryID: $0.categoryID,
                            amountMinor: $0.amountMinor,
                            reimbursableMinor: $0.reimbursableMinor,
                            note: $0.note
                        )
                    }
                    _ = try environment.transactionRepository.updateTransaction(
                        UpdateTransactionInput(
                            transactionID: tx.id,
                            amountMinor: tx.amountMinor,
                            occurredAtMs: occurredMs,
                            accountID: tx.accountID,
                            categoryID: tx.isSplit ? tx.categoryID : selectedCategoryID,
                            merchant: merchant.nonEmpty,
                            note: note.nonEmpty,
                            spendIntent: selectedSpendIntent,
                            reimbursableMinor: preservedSplits.isEmpty ? tx.reimbursableMinor : 0,
                            splits: preservedSplits,
                            actorID: environment.localUserID
                        )
                    )
                } else {
                    guard let accountID = selectedAccountID else {
                        errorMessage = "请选择付款账户"
                        return
                    }
                    guard case .success(let amountMinor) = ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true) else {
                        errorMessage = "请输入大于 0 的有效金额"
                        return
                    }
                    guard let resolved = buildExpensePayload(amountMinor: amountMinor) else { return }
                    _ = try environment.transactionRepository.updateTransaction(
                        UpdateTransactionInput(
                            transactionID: tx.id,
                            amountMinor: amountMinor,
                            occurredAtMs: occurredMs,
                            accountID: accountID,
                            categoryID: resolved.categoryID,
                            merchant: merchant.nonEmpty,
                            note: note.nonEmpty,
                            spendIntent: selectedSpendIntent,
                            tagsJSON: TagCodec.encode(selectedTags),
                            reimbursableMinor: resolved.reimbursableMinor,
                            splits: resolved.splits,
                            actorID: environment.localUserID
                        )
                    )
                }
                if (try? environment.spendReflectionRepository.enqueueIfEligible(
                    transactionID: tx.id,
                    thresholdMinor: environment.reflectionThresholdMinor
                )) != nil {
                    let env = environment
                    Task {
                        await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: env)
                    }
                }

            case .income:
                guard let accountID = selectedAccountID else {
                    errorMessage = "请选择入账账户"
                    return
                }
                guard case .success(let amountMinor) = ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true) else {
                    errorMessage = "请输入大于 0 的有效金额"
                    return
                }
                _ = try environment.transactionRepository.updateTransaction(
                    UpdateTransactionInput(
                        transactionID: tx.id,
                        amountMinor: amountMinor,
                        occurredAtMs: occurredMs,
                        accountID: accountID,
                        categoryID: selectedCategoryID,
                        merchant: merchant.nonEmpty,
                        note: note.nonEmpty,
                        actorID: environment.localUserID
                    )
                )

            case .transfer:
                guard let fromID = selectedAccountID, let toID = toAccountID else {
                    errorMessage = "请选择转出和转入账户"
                    return
                }
                guard fromID != toID else {
                    errorMessage = "转出与转入账户不能相同"
                    return
                }
                guard case .success(let amountMinor) = ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true) else {
                    errorMessage = "请输入大于 0 的有效金额"
                    return
                }
                guard let feeMinor = parseStrictOptionalMinor(transferFeeText) else {
                    errorMessage = "手续费金额格式不正确"
                    return
                }
                _ = try environment.transactionRepository.updateTransaction(
                    UpdateTransactionInput(
                        transactionID: tx.id,
                        amountMinor: amountMinor,
                        feeMinor: feeMinor,
                        occurredAtMs: occurredMs,
                        accountID: fromID,
                        counterpartyAccountID: toID,
                        note: note.nonEmpty,
                        actorID: environment.localUserID
                    )
                )

            case .refund:
                guard let accountID = selectedAccountID else {
                    errorMessage = "请选择退回账户"
                    return
                }
                guard case .success(let amountMinor) = ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true) else {
                    errorMessage = "请输入大于 0 的有效金额"
                    return
                }
                guard amountMinor >= tx.refundReimbursableOffsetMinor else {
                    errorMessage = "退款金额不能低于已抵扣待报销金额 \(Money.format(tx.refundReimbursableOffsetMinor, currencyCode: tx.currencyCode))"
                    return
                }
                _ = try environment.transactionRepository.updateTransaction(
                    UpdateTransactionInput(
                        transactionID: tx.id,
                        amountMinor: amountMinor,
                        occurredAtMs: occurredMs,
                        accountID: accountID,
                        note: note.nonEmpty,
                        allowOverRefund: allowOverRefund,
                        actorID: environment.localUserID
                    )
                )

            case .salaryCredit, .reimbursementSettlement:
                errorMessage = "此类流水不支持在此直接编辑"
                return
            }

            finishMutation(dismissAfter: true, banner: "已保存修改")
        } catch TransactionValidationError.overRefundRequiresConfirmation(_, let existing, let requested, let limit) {
            pendingOverRefund = OverRefundConfirmation(
                existingRefundMinor: existing,
                requestedMinor: requested,
                limitMinor: limit,
                dismissAfter: true
            )
        } catch {
            errorMessage = Self.friendlyError(error)
        }
    }

    private func buildExpensePayload(amountMinor: Int64) -> (categoryID: UUID?, reimbursableMinor: Int64, splits: [SplitInput])? {
        if splitDrafts.isEmpty {
            guard let parsedReimb = parseStrictOptionalMinor(reimbursableText) else {
                errorMessage = "待报销金额格式不正确"
                return nil
            }
            return (selectedCategoryID, parsedReimb, [])
        }
        var built: [SplitInput] = []
        var sum: Int64 = 0
        var reimbSum: Int64 = 0
        for draft in splitDrafts {
            guard let catID = draft.categoryID,
                  let splitAmount = parseStrictOptionalMinor(draft.amountText),
                  splitAmount > 0 else {
                errorMessage = "拆单行分类或金额不完整"
                return nil
            }
            guard let splitReimb = parseStrictOptionalMinor(draft.reimbursableText) else {
                errorMessage = "拆单行待报销金额格式不正确"
                return nil
            }
            built.append(
                SplitInput(
                    categoryID: catID,
                    amountMinor: splitAmount,
                    reimbursableMinor: splitReimb,
                    note: draft.note.nonEmpty
                )
            )
            let (nextSum, sumOverflow) = sum.addingReportingOverflow(splitAmount)
            let (nextReimbSum, reimbOverflow) = reimbSum.addingReportingOverflow(splitReimb)
            guard !sumOverflow, !reimbOverflow else {
                errorMessage = "拆单金额合计超出范围"
                return nil
            }
            sum = nextSum
            reimbSum = nextReimbSum
        }
        guard sum == amountMinor else {
            errorMessage = "拆单合计须等于总金额"
            return nil
        }
        return (built.first?.categoryID, reimbSum, built)
    }

    private func saveExpense(dismissAfter: Bool) {
        guard let ledgerID = activeLedger?.id, let accountID = selectedAccountID else {
            errorMessage = "请先创建并选择付款账户"
            return
        }
        guard case .success(let rawMinor) = ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true) else {
            errorMessage = "请输入大于 0 的有效金额"
            return
        }

        do {
            let (amountMinor, origMinor, origCode) = try resolveConvertedAmount(rawMinor: rawMinor)
            let occurredMs = Self.timestampMs(occurredAt)
            guard let resolved = buildExpensePayload(amountMinor: amountMinor) else { return }

            let created = try environment.transactionRepository.createExpense(
                CreateExpenseInput(
                    ledgerID: ledgerID,
                    accountID: accountID,
                    categoryID: resolved.categoryID,
                    amountMinor: amountMinor,
                    reimbursableMinor: resolved.reimbursableMinor,
                    splits: resolved.splits,
                    occurredAtMs: occurredMs,
                    merchant: merchant.nonEmpty,
                    note: note.nonEmpty,
                    spendIntent: selectedSpendIntent,
                    originalAmountMinor: origMinor,
                    originalCurrencyCode: origCode,
                    tagsJSON: TagCodec.encode(selectedTags),
                    actorID: environment.localUserID
                )
            )
            savePendingAttachments(for: created.id, ledgerID: ledgerID)
            environment.lastUsedAccountID = accountID
            let enqueued = try? environment.spendReflectionRepository.enqueueIfEligible(
                transactionID: created.id,
                thresholdMinor: environment.reflectionThresholdMinor
            )
            let capturedIntent = selectedSpendIntent
            let capturedMerchant = merchant.nonEmpty
            let capturedRate = lifeRate
            let capturedRemaining = todayRemainingMinor.map { $0 - max(0, amountMinor - resolved.reimbursableMinor) }
            let capturedPersona = environment.companionPersona
            let capturedUseOnDevice = environment.useOnDeviceAI
            let capturedBYOK = environment.byokConfiguration
            let engine = environment.companionEngine
            let secretStore = environment.secretStore
            let env = environment
            let lifeMinutes = capturedRate.flatMap {
                LifeHoursFormatter.minutes(
                    forAmountMinor: max(0, amountMinor - resolved.reimbursableMinor),
                    hourlyRateMinor: $0.hourlyRateMinor
                )
            }
            Task {
                if enqueued != nil {
                    await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: env)
                }
                let commentary = await engine.commentOnExpense(
                    persona: capturedPersona,
                    amountMinor: amountMinor,
                    currencyCode: currencyCode,
                    merchant: capturedMerchant,
                    spendIntent: capturedIntent,
                    occurredAtMs: occurredMs,
                    lifeMinutes: lifeMinutes,
                    dailyStandardMinutes: capturedRate?.dailyStandardMinutes ?? 480,
                    todayRemainingMinor: capturedRemaining,
                    useOnDeviceAI: capturedUseOnDevice,
                    byokConfiguration: capturedBYOK,
                    secretStore: secretStore,
                    httpTransport: URLSessionHTTPTransport()
                )
                await MainActor.run {
                    env.latestCompanionCommentary = commentary
                }
            }
            let suffix = enqueued != nil ? " · 已加入 7 天回访" : ""
            finishMutation(dismissAfter: dismissAfter, banner: "已记录支出 \(Money.format(amountMinor, currencyCode: currencyCode))\(suffix)")
        } catch {
            errorMessage = Self.friendlyError(error)
        }
    }

    private func saveIncome(dismissAfter: Bool) {
        guard let ledgerID = activeLedger?.id, let accountID = selectedAccountID else {
            errorMessage = "请先创建并选择入账账户"
            return
        }
        guard case .success(let rawMinor) = ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true) else {
            errorMessage = "请输入大于 0 的有效金额"
            return
        }

        do {
            let (amountMinor, origMinor, origCode) = try resolveConvertedAmount(rawMinor: rawMinor)
            let created = try environment.transactionRepository.createIncome(
                CreateIncomeInput(
                    ledgerID: ledgerID,
                    accountID: accountID,
                    categoryID: selectedCategoryID,
                    amountMinor: amountMinor,
                    occurredAtMs: Self.timestampMs(occurredAt),
                    note: note.nonEmpty,
                    originalAmountMinor: origMinor,
                    originalCurrencyCode: origCode,
                    tagsJSON: TagCodec.encode(selectedTags),
                    actorID: environment.localUserID
                )
            )
            savePendingAttachments(for: created.id, ledgerID: ledgerID)
            environment.lastUsedAccountID = accountID
            finishMutation(dismissAfter: dismissAfter, banner: "已记录收入 \(Money.format(amountMinor, currencyCode: currencyCode))")
        } catch {
            errorMessage = Self.friendlyError(error)
        }
    }

    private var currencyConversionRow: some View {
        let foreignPreview: String? = {
            guard selectedEntryCurrencyCode != currencyCode,
                  case .success(let rawMinor) = ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true),
                  let rateMicros = try? environment.exchangeRateRepository.rateMicros(for: selectedEntryCurrencyCode) else {
                return nil
            }
            let converted = ExchangeRateRepository.convertToBaseMinor(originalMinor: rawMinor, rateToBaseMicros: rateMicros)
            return "折合 \(Money.format(converted, currencyCode: currencyCode))"
        }()

        return HStack(spacing: 8) {
            Label("币种", systemImage: "globe")
                .foregroundStyle(.primary)
            if let foreignPreview {
                Text(foreignPreview)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.indigo)
            }
            Spacer()
            Picker("币种", selection: $selectedEntryCurrencyCode) {
                ForEach(CurrencyMetadata.supported) { meta in
                    Text("\(meta.code) \(meta.chineseName)").tag(meta.code)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
    }

    private var quickTemplatesBar: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("1-Tap 快捷模板")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    saveCurrentAsTemplate()
                } label: {
                    Text("+ 存当前为模板")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(quickTemplates) { tpl in
                        Button {
                            applyQuickTemplate(tpl)
                        } label: {
                            HStack(spacing: 4) {
                                Text(tpl.title)
                                    .font(.caption.weight(.semibold))
                                Text(Money.format(tpl.amountMinor, currencyCode: currencyCode))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.055)))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                quickTemplates.removeAll { $0.id == tpl.id }
                                QuickEntryTemplateStore.save(quickTemplates)
                            } label: {
                                Label("删除模板", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    private func applyQuickTemplate(_ template: QuickEntryTemplate) {
        expression = Self.plainAmount(from: template.amountMinor)
        merchant = template.merchant
        selectedSpendIntent = template.spendIntent
        if let catID = template.categoryID,
           orderedExpenseCategories.contains(where: { $0.id == catID }) {
            selectedCategoryID = catID
        } else if let hint = template.categoryHint,
                  let matchedCat = orderedExpenseCategories.first(where: { $0.name.contains(hint) }) {
            selectedCategoryID = matchedCat.id
        }
        if let accID = template.accountID,
           regularAccounts.contains(where: { $0.id == accID }) {
            selectedAccountID = accID
        }
        statusBanner = "已套用模板「\(template.title)」，点右下角保存即可入账"
    }

    private func saveCurrentAsTemplate() {
        guard case .success(let minor) = ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true),
              minor > 0 else {
            errorMessage = "先输入金额，再存为快捷模板"
            return
        }
        let catName = orderedExpenseCategories.first(where: { $0.id == selectedCategoryID })?.name
        let title = merchant.nonEmpty ?? catName ?? "快捷记账"
        let template = QuickEntryTemplate(
            title: String(title.prefix(8)),
            amountMinor: minor,
            merchant: merchant.nonEmpty ?? title,
            categoryID: selectedCategoryID,
            categoryHint: catName,
            accountID: selectedAccountID,
            spendIntent: selectedSpendIntent
        )
        quickTemplates.insert(template, at: 0)
        if quickTemplates.count > 12 {
            quickTemplates = Array(quickTemplates.prefix(12))
        }
        QuickEntryTemplateStore.save(quickTemplates)
        statusBanner = "已保存快捷模板「\(template.title)」"
    }

    private func applyLiveMerchantAutoRule(for merchantText: String) {
        guard editingDetail == nil, mode == .expense || mode == .income else { return }
        let trimmed = merchantText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, let ledgerID = activeLedger?.id else {
            autoRuleHint = nil
            return
        }
        let dir: CategoryDirection = mode == .income ? .income : .expense
        guard let match = try? environment.merchantRuleRepository.match(
            ledgerID: ledgerID,
            merchant: trimmed,
            itemDescription: note,
            direction: dir
        ) else {
            autoRuleHint = nil
            return
        }
        selectedCategoryID = match.categoryID
        if let accID = match.defaultAccountID, regularAccounts.contains(where: { $0.id == accID }) {
            selectedAccountID = accID
        }
        if mode == .expense, let intent = match.defaultSpendIntent {
            selectedSpendIntent = intent
        }
        let catName = (mode == .income ? incomeCategories : orderedExpenseCategories)
            .first(where: { $0.id == match.categoryID })?.name ?? "已匹配分类"
        let intentSuffix = (mode == .expense ? match.defaultSpendIntent?.displayName : nil).map { " · \($0)" } ?? ""
        autoRuleHint = "已按规则自动归类：\(catName)\(intentSuffix)"
    }

    private var tagsEditorRow: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("标签", systemImage: "number")
                    .foregroundStyle(.primary)
                TextField("如：日本游 / 装修 / 出差", text: $newTagInput)
                    .multilineTextAlignment(.trailing)
                    .submitLabel(.done)
                    .onSubmit { addTagFromInput() }
                if !newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("添加") { addTagFromInput() }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .buttonStyle(.plain)
                }
            }

            if !selectedTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(selectedTags, id: \.self) { tag in
                            HStack(spacing: 4) {
                                Text("#\(tag)")
                                    .font(.caption2.weight(.semibold))
                                Button {
                                    selectedTags.removeAll { $0 == tag }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                            }
                            .foregroundStyle(.teal)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.teal.opacity(0.14)))
                        }
                    }
                }
            }

            let suggestions = recentTags.filter { candidate in
                !selectedTags.contains(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame })
            }
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(suggestions.prefix(8), id: \.self) { tag in
                            Button {
                                appendNormalizedTag(tag)
                            } label: {
                                Text("+#\(tag)")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .onAppear {
            if recentTags.isEmpty, let ledgerID = activeLedger?.id ?? Optional(environment.activeLedgerID) {
                recentTags = (try? environment.transactionRepository.distinctTags(ledgerID: ledgerID)) ?? []
            }
        }
    }

    private func addTagFromInput() {
        appendNormalizedTag(newTagInput)
        newTagInput = ""
    }

    private func appendNormalizedTag(_ raw: String) {
        guard let normalized = TagCodec.normalize(raw) else { return }
        guard selectedTags.count < TagCodec.maxTagsPerTransaction,
              !selectedTags.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) else {
            return
        }
        selectedTags.append(normalized)
    }

    private var pendingAttachmentRow: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("小票图片（\(pendingAttachmentImages.count)/\(AttachmentRepository.maxAttachmentsPerTransaction)）", systemImage: "photo.on.rectangle")
                    .foregroundStyle(.primary)
                Spacer()
                if pendingAttachmentImages.count < AttachmentRepository.maxAttachmentsPerTransaction {
                    PhotosPicker(selection: $pendingPhotoPickerItem, matching: .images) {
                        Text("+ 添加")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            if !pendingAttachmentImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(pendingAttachmentImages.enumerated()), id: \.offset) { idx, img in
                            ZStack(alignment: .topTrailing) {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                Button {
                                    pendingAttachmentImages.remove(at: idx)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.white, .black.opacity(0.65))
                                }
                                .offset(x: 4, y: -4)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .onChange(of: pendingPhotoPickerItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data),
                   pendingAttachmentImages.count < AttachmentRepository.maxAttachmentsPerTransaction {
                    pendingAttachmentImages.append(image)
                }
                pendingPhotoPickerItem = nil
            }
        }
    }

    private func resolveConvertedAmount(rawMinor: Int64) throws -> (baseMinor: Int64, originalMinor: Int64?, originalCode: String?) {
        if selectedEntryCurrencyCode == currencyCode {
            return (rawMinor, nil, nil)
        }
        let rateMicros = try environment.exchangeRateRepository.rateMicros(for: selectedEntryCurrencyCode)
        let converted = ExchangeRateRepository.convertToBaseMinor(originalMinor: rawMinor, rateToBaseMicros: rateMicros)
        return (converted, rawMinor, selectedEntryCurrencyCode)
    }

    private func savePendingAttachments(for transactionID: UUID, ledgerID: UUID) {
        guard !pendingAttachmentImages.isEmpty else { return }
        for img in pendingAttachmentImages.prefix(AttachmentRepository.maxAttachmentsPerTransaction) {
            if let saved = try? AttachmentStorage.saveCompressedJPEG(image: img, in: environment.attachmentsDirectoryURL) {
                _ = try? environment.attachmentRepository.addAttachment(
                    ledgerID: ledgerID,
                    transactionID: transactionID,
                    fileName: saved.fileName,
                    byteSize: saved.byteSize
                )
            }
        }
        pendingAttachmentImages = []
    }

    private func saveTransfer(dismissAfter: Bool) {
        guard let ledgerID = activeLedger?.id,
              let fromID = selectedAccountID,
              let toID = toAccountID else {
            errorMessage = "请选择转出和转入账户"
            return
        }
        guard fromID != toID else {
            errorMessage = "转出与转入账户不能相同"
            return
        }
        guard case .success(let amountMinor) = ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: true) else {
            errorMessage = "请输入大于 0 的有效金额"
            return
        }
        guard let feeMinor = parseStrictOptionalMinor(transferFeeText) else {
            errorMessage = "手续费金额格式不正确"
            return
        }

        do {
            _ = try environment.transactionRepository.createTransfer(
                CreateTransferInput(
                    ledgerID: ledgerID,
                    fromAccountID: fromID,
                    toAccountID: toID,
                    amountMinor: amountMinor,
                    feeMinor: feeMinor,
                    occurredAtMs: Self.timestampMs(occurredAt),
                    note: note.nonEmpty,
                    actorID: environment.localUserID
                )
            )
            finishMutation(dismissAfter: dismissAfter, banner: "已记录转账 \(Money.format(amountMinor, currencyCode: currencyCode))")
        } catch {
            errorMessage = Self.friendlyError(error)
        }
    }

    private func saveRefund(amountMinor: Int64, dismissAfter: Bool, allowOverRefund: Bool) {
        guard let parent = selectedRefundParent, let accountID = selectedAccountID else {
            errorMessage = "请选择关联支出和退回账户"
            return
        }
        guard let offsetMinor = parseOptionalMinorStrictOrNil(refundReimbursableOffsetText) else {
            errorMessage = "抵扣待报销金额格式不正确"
            return
        }

        do {
            _ = try environment.transactionRepository.createRefund(
                CreateRefundInput(
                    parentTransactionID: parent.id,
                    parentSplitID: selectedRefundSplitID,
                    accountID: accountID,
                    amountMinor: amountMinor,
                    reimbursableOffsetMinor: parent.pendingReimbursableMinor > 0 ? offsetMinor : nil,
                    allowOverRefund: allowOverRefund,
                    occurredAtMs: Self.timestampMs(occurredAt),
                    note: note.nonEmpty,
                    actorID: environment.localUserID
                )
            )
            finishMutation(dismissAfter: dismissAfter, banner: "已记录退款 \(Money.format(amountMinor, currencyCode: currencyCode))")
        } catch TransactionValidationError.overRefundRequiresConfirmation(_, let existing, let requested, let limit) {
            pendingOverRefund = OverRefundConfirmation(
                existingRefundMinor: existing,
                requestedMinor: requested,
                limitMinor: limit,
                dismissAfter: dismissAfter
            )
        } catch {
            errorMessage = Self.friendlyError(error)
        }
    }

    private func saveReimbursement() {
        guard let ledgerID = activeLedger?.id, let accountID = reimbursementTargetAccountID else {
            errorMessage = "请选择收款账户"
            return
        }

        var allocations: [ReimbursementAllocationInput] = []
        for item in pendingReimbursements where selectedReimbursementIDs.contains(item.id) {
            let text = reimbursementAmountTexts[item.id] ?? Self.plainAmount(from: item.pendingMinor)
            guard let amount = try? Money.parseMinorUnits(text), amount > 0 else {
                errorMessage = "请检查选中的核销金额"
                return
            }
            allocations.append(ReimbursementAllocationInput(expenseID: item.id, settledMinor: amount))
        }

        guard !allocations.isEmpty else {
            errorMessage = "请至少选择一笔待报销支出"
            return
        }

        do {
            _ = try environment.transactionRepository.settleReimbursements(
                SettleReimbursementsInput(
                    ledgerID: ledgerID,
                    accountID: accountID,
                    allocations: allocations,
                    occurredAtMs: Self.timestampMs(occurredAt),
                    note: note.nonEmpty,
                    actorID: environment.localUserID
                )
            )
            finishMutation(dismissAfter: true, banner: "已核销报销")
        } catch {
            errorMessage = Self.friendlyError(error)
        }
    }

    private func writeOffItem(_ item: PendingReimbursementItem) {
        do {
            let writeOffAt = max(Self.timestampMs(Date()), item.expense.occurredAt)
            _ = try environment.transactionRepository.writeOffReimbursement(
                expenseID: item.id,
                amountMinor: nil,
                writtenOffAtMs: writeOffAt,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            onSaved?()
            loadContext()
            statusBanner = "已将剩余待报销转个人支出"
            errorMessage = nil
        } catch {
            errorMessage = Self.friendlyError(error)
        }
    }

    private func saveSalary() {
        guard let ledgerID = activeLedger?.id, let accountID = salaryAccountID else {
            errorMessage = "请选择工资卡账户"
            return
        }
        guard let base = parseStrictOptionalMinor(baseSalaryText),
              let bonus = parseStrictOptionalMinor(bonusText),
              let allowance = parseStrictOptionalMinor(allowanceText),
              let tax = parseStrictOptionalMinor(taxText),
              let social = parseStrictOptionalMinor(socialSecurityText),
              let fundPersonal = parseStrictOptionalMinor(housingFundPersonalText),
              let fundCompany = parseStrictOptionalMinor(housingFundCompanyText),
              let otherDeduction = parseStrictOptionalMinor(otherDeductionText) else {
            errorMessage = "薪资字段金额格式不正确"
            return
        }

        do {
            let result = try environment.salaryRepository.recordSalarySlip(
                RecordSalarySlipInput(
                    ledgerID: ledgerID,
                    profileID: salaryProfile?.id,
                    yearMonth: salaryYearMonth.trimmingCharacters(in: .whitespacesAndNewlines),
                    payDateMs: Self.timestampMs(occurredAt),
                    salaryAccountID: accountID,
                    housingFundAccountID: housingFundAccountID,
                    baseSalaryMinor: base,
                    bonusMinor: bonus,
                    allowanceMinor: allowance,
                    taxMinor: tax,
                    socialSecurityMinor: social,
                    housingFundPersonalMinor: fundPersonal,
                    housingFundCompanyMinor: fundCompany,
                    otherDeductionMinor: otherDeduction,
                    note: note.nonEmpty,
                    actorID: environment.localUserID
                )
            )
            finishMutation(
                dismissAfter: true,
                banner: "已记录 \(result.record.yearMonth) 工资，实发 \(Money.format(result.record.netPayMinor, currencyCode: currencyCode))"
            )
        } catch {
            errorMessage = Self.friendlyError(error)
        }
    }

    private func finishMutation(dismissAfter: Bool, banner: String) {
        saveHapticTrigger &+= 1
        environment.notifyMutation()
        onSaved?()
        if dismissAfter {
            dismiss()
        } else {
            expression = ""
            note = ""
            merchant = ""
            selectedSpendIntent = nil
            reimbursableText = ""
            transferFeeText = ""
            splitDrafts = []
            refundReimbursableOffsetText = ""
            statusBanner = banner
            loadContext()
        }
    }

    // MARK: - Formatting & Helpers

    private func parseStrictOptionalMinor(_ raw: String) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        guard let value = try? Money.parseMinorUnits(trimmed), value >= 0 else { return nil }
        return value
    }

    private func parseOptionalMinorStrictOrNil(_ raw: String) -> Int64?? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .some(nil) }
        guard let value = try? Money.parseMinorUnits(trimmed), value >= 0 else { return nil }
        return .some(value)
    }

    private static func orderExpenseCategories(
        _ categories: [LedgerCore.Category],
        at date: Date,
        calendar: Calendar = .current
    ) -> [LedgerCore.Category] {
        let hour = calendar.component(.hour, from: date)
        let priority: [String]
        switch hour {
        case 5...10:
            priority = ["餐饮", "交通"]
        case 11...20:
            priority = ["餐饮", "购物", "日用"]
        default:
            return categories
        }
        return categories.enumerated().sorted { lhs, rhs in
            let lRank = priority.firstIndex(of: lhs.element.name) ?? Int.max
            let rRank = priority.firstIndex(of: rhs.element.name) ?? Int.max
            if lRank != rRank { return lRank < rRank }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func timeHintLabel(at date: Date, calendar: Calendar = .current) -> String {
        let hour = calendar.component(.hour, from: date)
        switch hour {
        case 5...10: return "晨间推荐排序"
        case 11...20: return "日间推荐排序"
        default: return "默认排序"
        }
    }

    private static func timestampMs(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private static func formatYearMonth(_ date: Date) -> String {
        let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", comps.year ?? 2026, comps.month ?? 1)
    }

    private static func formatShortDate(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let comps = Calendar.current.dateComponents([.month, .day], from: date)
        return "\(comps.month ?? 1)月\(comps.day ?? 1)日"
    }

    private static func plainAmount(from minorUnits: Int64) -> String {
        let magnitude = minorUnits.magnitude
        let major = magnitude / 100
        let minor = magnitude % 100
        return "\(major).\(minor < 10 ? "0\(minor)" : "\(minor)")"
    }

    static func friendlyError(_ error: Error) -> String {
        if let txError = error as? TransactionValidationError {
            switch txError {
            case .invalidAmount: return "金额无效，请检查后重试"
            case .invalidSplitConfiguration: return "拆单配置无效，每行金额须大于 0"
            case .splitSumMismatch: return "拆单金额合计与总金额不一致"
            case .splitReimbursableSumMismatch: return "拆单待报销合计不一致"
            case .reimbursableExceedsAmount: return "待报销金额不能大于支出金额"
            case .invalidTransferAccounts: return "转出与转入账户无效或相同"
            case .receivableAccountNotAllowed: return "不能选择系统待报销账户"
            case .reimbursementExceedsPending: return "核销金额超过待报销余额"
            case .invalidWriteOffTimestamp: return "转个人时间不能早于原支出时间"
            case .invalidWriteOffAmount: return "转个人金额无效或超过待报销余额"
            case .overRefundRequiresConfirmation: return "退款总额超过原支出金额"
            case .cannotDeleteReferencedExpense: return "该支出有关联退款或报销记录，请先删除关联记录"
            case .unsupportedEditKind: return "此类流水不支持在此直接编辑"
            case .cannotModifyAmountsOnReferencedExpense: return "此账单已有关联退款或报销，不可修改金额、账户、拆单或待报销金额"
            case .cannotModifySettledWorkIncome: return "该收入已关联工时结薪，不可修改金额或账户；如需调整请先删除此笔结薪收入"
            case .invalidReimbursableOffset(_, let maxAllowed):
                return "抵扣待报销金额不能超过 \(Money.format(maxAllowed))"
            default: return "数据校验未通过（\(txError)）"
            }
        }
        if let salaryError = error as? SalaryRepositoryError {
            switch salaryError {
            case .duplicateSalaryRecordForMonth(_, let ym): return "\(ym) 已有工资记录"
            case .negativeNetPay: return "扣款总额不能大于税前收入"
            case .invalidYearMonth: return "月份格式须为 YYYY-MM"
            case .nonPersonalLedgerNotAllowed: return "发薪仅支持个人账本"
            default: return "发薪保存失败（\(salaryError)）"
            }
        }
        return error.localizedDescription
    }
}

private struct OverRefundConfirmation: Identifiable {
    let id = UUID()
    let existingRefundMinor: Int64
    let requestedMinor: Int64
    let limitMinor: Int64
    let dismissAfter: Bool
}

extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
