import LedgerCore
import SwiftUI

struct NaturalLanguageEntrySheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let autoStartVoice: Bool
    let initialText: String?
    let onSaved: (() -> Void)?

    @State private var voiceController = VoiceDictationController()

    private struct EditableDraft: Identifiable {
        let id: UUID
        let tierUsed: ParsingTier
        let confidence: Int
        var isSelected: Bool
        var kind: TransactionKind
        var amountText: String
        var merchant: String
        var note: String
        var categoryID: UUID?
        var accountID: UUID?
        var counterpartyAccountID: UUID?
        var refundParentID: UUID?
        var occurredAt: Date
        var spendIntent: SpendIntent? = nil
    }

    private static let supportedKinds: [TransactionKind] = [.expense, .income, .transfer, .refund]

    @State private var inputText: String = ""
    @State private var activeLedger: Ledger?
    @State private var loadedLedgerID: UUID?
    @State private var accounts: [Account] = []
    @State private var expenseCategories: [LedgerCore.Category] = []
    @State private var incomeCategories: [LedgerCore.Category] = []
    @State private var recentExpenses: [TransactionDetail] = []

    @State private var draftItems: [EditableDraft] = []
    @State private var isParsing: Bool = false
    @State private var isSaving: Bool = false
    @State private var hasParsedOnce: Bool = false
    @State private var parseGeneration: UUID = UUID()
    @State private var errorMessage: String?

    init(
        autoStartVoice: Bool = false,
        initialText: String? = nil,
        onSaved: (() -> Void)? = nil
    ) {
        self.autoStartVoice = autoStartVoice
        self.initialText = initialText
        self.onSaved = onSaved
    }

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    private var selectedDrafts: [EditableDraft] {
        draftItems.filter(\.isSelected)
    }

    private var canParse: Bool {
        !isParsing && !isSaving && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canBatchSave: Bool {
        let validExpenseIDs = Set(recentExpenses.map(\.id))
        let hasUnlinkedRefund = selectedDrafts.contains { draft in
            guard draft.kind == .refund else { return false }
            guard let parentID = draft.refundParentID else { return true }
            return !validExpenseIDs.contains(parentID)
        }
        return !isParsing && !isSaving && !selectedDrafts.isEmpty && !accounts.isEmpty && !hasUnlinkedRefund
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                VStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            inputCard

                            if let errorMessage {
                                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                            }

                            if accounts.isEmpty {
                                Label("当前账本还没有可用资金账户，请先创建账户后再批量入账。", systemImage: "wallet.bifold")
                                    .font(.footnote)
                                    .foregroundStyle(.orange)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .liquidGlassTintedCard(tint: .orange, padding: 12, cornerRadius: 18)
                            }

                            if !draftItems.isEmpty {
                                GlassSectionHeader(
                                    title: "解析预览（可编辑后批量入账）",
                                    trailing: "已选 \(selectedDrafts.count)/\(draftItems.count) 笔",
                                    trailingMonospaced: true
                                )

                                ForEach($draftItems) { $draft in
                                    draftCard($draft)
                                }
                            } else if hasParsedOnce && !isParsing && errorMessage == nil {
                                ContentUnavailableView(
                                    "未识别出有效账单",
                                    systemImage: "text.magnifyingglass",
                                    description: Text("请补充金额与事项描述，例如：今天早饭15元，买奶茶22.5，打车38")
                                )
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .cardContainerStyle(padding: 12, cornerRadius: 22)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 20)
                    }
                    .scrollDismissesKeyboard(.interactively)

                    if !draftItems.isEmpty {
                        batchSaveBar
                    }
                }
            }
            .navigationTitle("一句话速记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
            .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
                loadContext()
            }
            .onAppear {
                if let initialText, !initialText.isEmpty, inputText.isEmpty {
                    inputText = initialText
                    triggerParse()
                } else if autoStartVoice && !voiceController.isRecording {
                    toggleVoiceRecording()
                }
            }
            .onDisappear {
                voiceController.stopListening()
            }
        }
    }

    private var inputCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            TextField(
                "例如：今天早饭15元，买奶茶22.5，打车38",
                text: $inputText,
                axis: .vertical
            )
            .font(.body)
            .lineLimit(3...6)
            .disabled(isSaving)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
            )

            if let voiceError = voiceController.errorMessage {
                Label(voiceError, systemImage: "mic.slash.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                Button {
                    toggleVoiceRecording()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: voiceController.isRecording ? "stop.circle.fill" : "mic.fill")
                            .font(.subheadline.weight(.semibold))
                            .symbolEffect(.pulse, isActive: voiceController.isRecording)
                        Text(voiceController.isRecording ? "说完点停" : "语音输入")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(voiceController.isRecording ? .white : accent)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .background(
                        Capsule().fill(voiceController.isRecording ? Color.red : accent.opacity(0.14))
                    )
                }
                .buttonStyle(.plain)
                .disabled(isSaving)

                if voiceController.isRecording {
                    HStack(spacing: 3) {
                        ForEach(0..<4, id: \.self) { idx in
                            let h = max(6, min(22, 6 + voiceController.normalizedLevel * Double((idx + 2) * 5)))
                            Capsule()
                                .fill(Color.red.opacity(0.85))
                                .frame(width: 3, height: h)
                                .animation(.easeOut(duration: 0.1), value: voiceController.normalizedLevel)
                        }
                    }
                } else {
                    Text(parsingModeHint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    if voiceController.isRecording {
                        voiceController.stopListening()
                    }
                    triggerParse()
                } label: {
                    HStack(spacing: 6) {
                        if isParsing {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.caption.weight(.semibold))
                        }
                        Text(isParsing ? "解析中…" : "智能解析")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(height: 38)
                    .background(Capsule().fill(canParse ? accent : Color.gray.opacity(0.45)))
                }
                .buttonStyle(.plain)
                .disabled(!canParse)
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 22)
    }

    private var parsingModeHint: String {
        if environment.byokConfiguration.isEnabled {
            return "本地规则优先 · 可按需调用端侧/BYOK"
        }
        if environment.useOnDeviceAI && FoundationModelsParser.isHardwareAvailable {
            return "本地规则优先 · 复杂句启用端侧 AI"
        }
        return "100% 本地离线规则解析"
    }

    private func draftCard(_ draft: Binding<EditableDraft>) -> some View {
        let item = draft.wrappedValue
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let availableCategories = item.kind == .income ? incomeCategories : expenseCategories

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    draft.isSelected.wrappedValue.toggle()
                } label: {
                    Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(item.isSelected ? accent : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(isSaving)

                tierBadge(item.tierUsed)

                Text("置信度 \(item.confidence)%")
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Spacer()

                Picker("类型", selection: draft.kind) {
                    ForEach(Self.supportedKinds, id: \.self) { kind in
                        Text(Self.kindLabel(kind)).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .disabled(isSaving)
                .onChange(of: item.kind) { _, newKind in
                    if newKind == .expense && !expenseCategories.contains(where: { $0.id == draft.categoryID.wrappedValue }) {
                        draft.categoryID.wrappedValue = expenseCategories.first?.id
                    } else if newKind == .income && !incomeCategories.contains(where: { $0.id == draft.categoryID.wrappedValue }) {
                        draft.categoryID.wrappedValue = incomeCategories.first?.id
                    } else if newKind == .transfer {
                        draft.categoryID.wrappedValue = nil
                        if draft.counterpartyAccountID.wrappedValue == nil {
                            draft.counterpartyAccountID.wrappedValue = accounts.first(where: { $0.id != draft.accountID.wrappedValue })?.id
                        }
                    } else if newKind == .refund {
                        draft.categoryID.wrappedValue = nil
                    }
                }
            }

            Divider().opacity(0.45)

            HStack {
                Text("金额")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .leading)
                Spacer()
                TextField("0.00", text: draft.amountText)
                    .font(.headline.weight(.bold))
                    .monospacedDigit()
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .disabled(isSaving)
                    .frame(width: 140)
            }

            HStack {
                Text("商户")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .leading)
                TextField("商户或事项", text: draft.merchant)
                    .font(.subheadline)
                    .multilineTextAlignment(.trailing)
                    .disabled(isSaving)
            }

            if item.kind == .expense || item.kind == .income {
                HStack {
                    Text("分类")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 60, alignment: .leading)
                    Spacer()
                    Picker("分类", selection: draft.categoryID) {
                        Text("不分类").tag(UUID?.none)
                        ForEach(availableCategories) { category in
                            let prefix = category.parentID == nil ? "" : "└ "
                            Text("\(prefix)\(category.name)").tag(UUID?.some(category.id))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .disabled(isSaving)
                }
            }

            HStack {
                Text(item.kind == .transfer ? "转出账户" : "账户")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .leading)
                Spacer()
                Picker("账户", selection: draft.accountID) {
                    Text("请选择账户").tag(UUID?.none)
                    ForEach(accounts) { account in
                        Text(account.name).tag(UUID?.some(account.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .disabled(isSaving)
            }

            if item.kind == .transfer {
                HStack {
                    Text("转入账户")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 60, alignment: .leading)
                    Spacer()
                    Picker("转入账户", selection: draft.counterpartyAccountID) {
                        Text("请选择转入账户").tag(UUID?.none)
                        ForEach(accounts) { account in
                            Text(account.name).tag(UUID?.some(account.id))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .disabled(isSaving)
                }
            }

            if item.kind == .refund {
                HStack {
                    Text("关联支出")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 60, alignment: .leading)
                    Spacer()
                    if recentExpenses.isEmpty {
                        Text("暂无可关联支出")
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
                        .disabled(isSaving)
                    }
                }

                if item.refundParentID == nil {
                    Text("退款须手动选择对应原支出后才可入账")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }

            HStack {
                Text("日期")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .leading)
                Spacer()
                DatePicker("", selection: draft.occurredAt, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .disabled(isSaving)
            }

            HStack {
                Text("备注")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .leading)
                TextField("备注（可选）", text: draft.note)
                    .font(.subheadline)
                    .multilineTextAlignment(.trailing)
                    .disabled(isSaving)
            }

            if item.kind == .expense {
                HStack(spacing: 6) {
                    Text("意图")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .leading)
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
                        .disabled(isSaving)
                    }
                }
            }
        }
        .opacity(item.isSelected ? 1 : 0.6)
        .cardContainerStyle(padding: 14, cornerRadius: 22)
    }

    private func tierBadge(_ tier: ParsingTier) -> some View {
        let info: (label: String, icon: String, tint: Color) = switch tier {
        case .tier1Rules: ("Tier 1 本地规则", "bolt.shield.fill", environment.themeAccent.accentColor(for: colorScheme))
        case .tier2OnDevice: ("端侧 AI", "cpu", .teal)
        case .tier2BYOK: ("BYOK 云端 AI", "cloud.fill", .purple)
        }
        return Label(info.label, systemImage: info.icon)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(info.tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(info.tint.opacity(0.14)))
    }

    private var batchSaveBar: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return VStack(spacing: 0) {
            Button {
                saveSelectedDrafts()
            } label: {
                HStack(spacing: 8) {
                    if isSaving {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(isSaving ? "正在入账…" : "一键批量入账（\(selectedDrafts.count) 笔）")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Capsule().fill(canBatchSave ? accent : Color.gray.opacity(0.45)))
            }
            .buttonStyle(.plain)
            .disabled(!canBatchSave)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(.ultraThinMaterial)
    }

    // MARK: - Data & Actions

    private func loadContext() {
        let targetLedgerID = environment.activeLedgerID
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            guard let ledger = ledgers.first(where: { $0.id == targetLedgerID }) ?? ledgers.first else {
                return
            }

            let ledgerChanged = loadedLedgerID != ledger.id
            activeLedger = ledger
            loadedLedgerID = ledger.id

            if ledgerChanged {
                parseGeneration = UUID()
                draftItems = []
                hasParsedOnce = false
                errorMessage = nil
            }

            let fetchedAccounts = try environment.accountRepository
                .listAccountBalances(ledgerID: ledger.id, asOfMs: nil, includeArchived: false)
                .map(\.account)
                .filter { $0.type != .receivable }
            accounts = fetchedAccounts

            let allCategories = try environment.ledgerRepository.listCategories(
                ledgerID: ledger.id,
                includeDeleted: false
            )
            expenseCategories = orderedCategories(allCategories.filter { $0.direction == .expense })
            incomeCategories = orderedCategories(allCategories.filter { $0.direction == .income })
            recentExpenses = try environment.transactionRepository.fetchRecentExpenses(
                ledgerID: ledger.id,
                limit: 300
            )

            let validAccountIDs = Set(fetchedAccounts.map(\.id))
            let validCategoryIDs = Set(allCategories.map(\.id))
            let validExpenseIDs = Set(recentExpenses.map(\.id))
            for idx in draftItems.indices {
                if let accID = draftItems[idx].accountID, !validAccountIDs.contains(accID) {
                    draftItems[idx].accountID = fetchedAccounts.first?.id
                }
                if let targetID = draftItems[idx].counterpartyAccountID, !validAccountIDs.contains(targetID) {
                    draftItems[idx].counterpartyAccountID = nil
                }
                if let catID = draftItems[idx].categoryID, !validCategoryIDs.contains(catID) {
                    draftItems[idx].categoryID = nil
                }
                if let parentID = draftItems[idx].refundParentID, !validExpenseIDs.contains(parentID) {
                    draftItems[idx].refundParentID = nil
                }
            }
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private func triggerParse() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isParsing, !isSaving else { return }
        guard let ledgerID = activeLedger?.id, ledgerID == environment.activeLedgerID else {
            loadContext()
            return
        }

        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)

        let generation = UUID()
        parseGeneration = generation
        isParsing = true
        hasParsedOnce = false
        errorMessage = nil

        Task {
            defer {
                if parseGeneration == generation {
                    isParsing = false
                }
            }

            let parsed = await environment.smartEntryCoordinator.parseNaturalLanguage(
                trimmed,
                ledgerID: ledgerID,
                referenceDate: Date()
            )
            guard !Task.isCancelled,
                  parseGeneration == generation,
                  environment.activeLedgerID == ledgerID else {
                return
            }

            let defaultAccountID = accounts.first?.id
            let secondAccountID = accounts.dropFirst().first?.id
            draftItems = parsed.map { item in
                let supportedKind = Self.supportedKinds.contains(item.kind) ? item.kind : .expense
                return EditableDraft(
                    id: item.id,
                    tierUsed: item.tierUsed,
                    confidence: item.confidence,
                    isSelected: true,
                    kind: supportedKind,
                    amountText: Self.plainAmount(from: item.amountMinor),
                    merchant: item.merchant,
                    note: item.note ?? "",
                    categoryID: item.matchedCategoryID,
                    accountID: item.matchedAccountID ?? defaultAccountID,
                    counterpartyAccountID: supportedKind == .transfer ? secondAccountID : nil,
                    refundParentID: nil,
                    occurredAt: Date(timeIntervalSince1970: TimeInterval(item.occurredAtMs) / 1000),
                    spendIntent: item.matchedSpendIntent
                )
            }
            hasParsedOnce = true
        }
    }

    private func toggleVoiceRecording() {
        if voiceController.isRecording {
            voiceController.stopListening()
            if !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                triggerParse()
            }
        } else {
            let prefix = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
            voiceController.startListening { text in
                if prefix.isEmpty {
                    inputText = text
                } else {
                    inputText = "\(prefix)，\(text)"
                }
            }
        }
    }

    private func saveSelectedDrafts() {
        guard !isSaving, !isParsing else { return }
        guard let ledgerID = activeLedger?.id,
              loadedLedgerID == ledgerID,
              ledgerID == environment.activeLedgerID else {
            errorMessage = "当前账本已切换，请重新解析后保存。"
            loadContext()
            return
        }

        let toSave = selectedDrafts
        guard !toSave.isEmpty else {
            errorMessage = "请至少勾选一笔要入账的记录。"
            return
        }

        struct ValidatedEntry {
            let draftID: UUID
            let draft: EditableDraft
            let amountMinor: Int64
            let accountID: UUID
        }

        // Pre-validate every row before inserting so typos never partially commit the batch.
        var validated: [ValidatedEntry] = []
        validated.reserveCapacity(toSave.count)
        let validAccountIDs = Set(accounts.map(\.id))

        for (index, draft) in toSave.enumerated() {
            let rowNumber = index + 1
            let rawAmount = draft.amountText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let amountMinor = try? Money.parseMinorUnits(rawAmount), amountMinor > 0 else {
                errorMessage = "第 \(rowNumber) 笔金额格式无效，请输入大于 0 的数字。"
                return
            }
            guard let accountID = draft.accountID, validAccountIDs.contains(accountID) else {
                errorMessage = "第 \(rowNumber) 笔请选择有效账户。"
                return
            }
            if draft.kind == .transfer {
                guard let targetID = draft.counterpartyAccountID,
                      validAccountIDs.contains(targetID),
                      targetID != accountID else {
                    errorMessage = "第 \(rowNumber) 笔转账请选择不同的转入账户。"
                    return
                }
            }
            if draft.kind == .refund, draft.refundParentID == nil {
                errorMessage = "第 \(rowNumber) 笔退款请选择关联的原支出。"
                return
            }
            validated.append(
                ValidatedEntry(draftID: draft.id, draft: draft, amountMinor: amountMinor, accountID: accountID)
            )
        }

        isSaving = true
        defer { isSaving = false }

        var savedIDs: Set<UUID> = []
        var enqueuedReflection = false
        var lastExpenseForCompanion: (amountMinor: Int64, merchant: String?, intent: SpendIntent?, occurredMs: Int64)?
        do {
            for entry in validated {
                let occurredMs = Int64((entry.draft.occurredAt.timeIntervalSince1970 * 1000).rounded())
                let merchant = entry.draft.merchant.nonEmpty
                let note = entry.draft.note.nonEmpty

                switch entry.draft.kind {
                case .expense:
                    let created = try environment.transactionRepository.createExpense(
                        CreateExpenseInput(
                            ledgerID: ledgerID,
                            accountID: entry.accountID,
                            categoryID: entry.draft.categoryID,
                            amountMinor: entry.amountMinor,
                            occurredAtMs: occurredMs,
                            merchant: merchant,
                            note: note,
                            spendIntent: entry.draft.spendIntent,
                            actorID: environment.localUserID
                        )
                    )
                    environment.lastUsedAccountID = entry.accountID
                    if (try? environment.spendReflectionRepository.enqueueIfEligible(
                        transactionID: created.id,
                        thresholdMinor: environment.reflectionThresholdMinor
                    )) != nil {
                        enqueuedReflection = true
                    }
                    lastExpenseForCompanion = (entry.amountMinor, merchant, entry.draft.spendIntent, occurredMs)
                case .income:
                    _ = try environment.transactionRepository.createIncome(
                        CreateIncomeInput(
                            ledgerID: ledgerID,
                            accountID: entry.accountID,
                            categoryID: entry.draft.categoryID,
                            amountMinor: entry.amountMinor,
                            occurredAtMs: occurredMs,
                            merchant: merchant,
                            note: note,
                            actorID: environment.localUserID
                        )
                    )
                case .transfer:
                    guard let targetID = entry.draft.counterpartyAccountID else { continue }
                    _ = try environment.transactionRepository.createTransfer(
                        CreateTransferInput(
                            ledgerID: ledgerID,
                            fromAccountID: entry.accountID,
                            toAccountID: targetID,
                            amountMinor: entry.amountMinor,
                            occurredAtMs: occurredMs,
                            note: note ?? merchant,
                            actorID: environment.localUserID
                        )
                    )
                case .refund:
                    guard let parentID = entry.draft.refundParentID else { continue }
                    _ = try environment.transactionRepository.createRefund(
                        CreateRefundInput(
                            parentTransactionID: parentID,
                            accountID: entry.accountID,
                            amountMinor: entry.amountMinor,
                            occurredAtMs: occurredMs,
                            note: note ?? merchant,
                            actorID: environment.localUserID
                        )
                    )
                default:
                    continue
                }
                savedIDs.insert(entry.draftID)
            }

            errorMessage = nil
            environment.notifyMutation()
            if enqueuedReflection || lastExpenseForCompanion != nil {
                let env = environment
                let lastExp = lastExpenseForCompanion
                let currency = currencyCode
                Task {
                    if enqueuedReflection {
                        await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: env)
                    }
                    if let lastExp {
                        let remark = await env.companionEngine.commentOnExpense(
                            persona: env.companionPersona,
                            amountMinor: lastExp.amountMinor,
                            currencyCode: currency,
                            merchant: lastExp.merchant,
                            spendIntent: lastExp.intent,
                            occurredAtMs: lastExp.occurredMs,
                            lifeMinutes: nil,
                            todayRemainingMinor: nil,
                            useOnDeviceAI: env.useOnDeviceAI,
                            byokConfiguration: env.byokConfiguration,
                            secretStore: env.secretStore,
                            httpTransport: URLSessionHTTPTransport()
                        )
                        await MainActor.run {
                            env.latestCompanionCommentary = remark
                        }
                    }
                }
            }
            onSaved?()
            dismiss()
        } catch {
            // Drop already-committed rows so retrying does not create duplicates.
            if !savedIDs.isEmpty {
                draftItems.removeAll { savedIDs.contains($0.id) }
                environment.notifyMutation()
                errorMessage = "已成功入账 \(savedIDs.count) 笔；剩余记录保存失败：\(QuickEntrySheet.friendlyError(error))"
            } else {
                errorMessage = QuickEntrySheet.friendlyError(error)
            }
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

    private static func plainAmount(from minorUnits: Int64) -> String {
        let magnitude = minorUnits.magnitude
        let major = magnitude / 100
        let minor = magnitude % 100
        return "\(major).\(minor < 10 ? "0\(minor)" : "\(minor)")"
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
}
