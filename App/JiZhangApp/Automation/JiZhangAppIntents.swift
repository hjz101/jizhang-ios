import AppIntents
import Foundation
import LedgerCore
import UniformTypeIdentifiers

enum JiZhangIntentError: LocalizedError, Sendable {
    case invalidAmount

    var errorDescription: String? {
        switch self {
        case .invalidAmount:
            "请输入大于 0 的有效金额。"
        }
    }
}

struct QuickAddTransactionIntent: AppIntent {
    static let title: LocalizedStringResource = "快速记账"
    static let description = IntentDescription("通过 Apple Pay、Siri 或快捷指令快速记账或加入待确认收件箱。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "金额")
    var amount: Double

    @Parameter(title: "商户")
    var merchant: String?

    @Parameter(title: "账户名称")
    var accountName: String?

    @Parameter(title: "备注")
    var note: String?

    @Parameter(title: "直接入账", default: false)
    var saveDirectly: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard amount.isFinite, amount > 0 else {
            throw JiZhangIntentError.invalidAmount
        }
        let formattedAmount = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), amount)
        guard let amountMinor = try? Money.parseMinorUnits(formattedAmount), amountMinor > 0 else {
            throw JiZhangIntentError.invalidAmount
        }

        let cleanMerchant = AutomationIntentExecutor.trimmedNonEmpty(merchant)
        let cleanAccountName = AutomationIntentExecutor.trimmedNonEmpty(accountName)
        let cleanNote = AutomationIntentExecutor.trimmedNonEmpty(note)
        let source: InboxSource = cleanAccountName != nil ? .applePay : .shortcut
        let occurredAtMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())

        let rawSummary = [
            cleanMerchant,
            formattedAmount,
            cleanAccountName,
            cleanNote
        ]
        .compactMap { $0 }
        .joined(separator: " | ")

        let draft = ParsedAutomationDraft(
            source: source,
            kind: .expense,
            amountMinor: amountMinor,
            occurredAtMs: occurredAtMs,
            merchant: cleanMerchant,
            accountHint: cleanAccountName,
            cardLast4: nil,
            note: cleanNote,
            confidence: cleanAccountName != nil ? 90 : 70,
            rawText: rawSummary
        )

        let dialogText = try AutomationIntentExecutor.process(
            draft: draft,
            shouldSaveDirectly: { matchedAccountID in
                saveDirectly && draft.confidence >= 85 && matchedAccountID != nil
            }
        )
        return .result(dialog: IntentDialog(stringLiteral: dialogText))
    }
}

struct ParseBankSMSIntent: AppIntent {
    static let title: LocalizedStringResource = "解析银行动账短信"
    static let description = IntentDescription("解析银行动账短信（优先适配建行 95533），自动入账或写入待确认收件箱。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "短信内容")
    var smsText: String

    @Parameter(title: "高置信度自动入账", default: false)
    var autoSaveHighConfidence: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let draft = BankSMSParser.parse(smsText) else {
            return .result(dialog: IntentDialog("未识别为有效的银行动账短信，已忽略。"))
        }

        let dialogText = try AutomationIntentExecutor.process(
            draft: draft,
            shouldSaveDirectly: { matchedAccountID in
                autoSaveHighConfidence
                    && draft.confidence >= 85
                    && matchedAccountID != nil
                    && (draft.kind == .expense || draft.kind == .income)
            }
        )
        return .result(dialog: IntentDialog(stringLiteral: dialogText))
    }
}

struct ParsePaymentScreenshotIntent: AppIntent {
    static let title: LocalizedStringResource = "识别支付截图记账"
    static let description = IntentDescription("通过本地 Vision OCR 识别支付截图，自动入账或写入待确认收件箱。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "支付截图", supportedContentTypes: [.image])
    var screenshot: IntentFile

    @Parameter(title: "高置信度自动入账", default: true)
    var autoSaveHighConfidence: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let lines = try await VisionOCRService.recognizeTextLines(from: screenshot.data)
        let resolvedDraft: ParsedAutomationDraft?
        if let parsed = PaymentScreenshotParser.parse(lines: lines) {
            resolvedDraft = parsed
        } else {
            let joined = lines.joined(separator: " ")
            if let nl = RuleBasedNaturalLanguageParser.parse(joined, referenceDate: Date()).first {
                resolvedDraft = ParsedAutomationDraft(
                    source: .screenshotOCR,
                    kind: nl.kind,
                    amountMinor: nl.amountMinor,
                    occurredAtMs: nl.occurredAtMs,
                    merchant: nl.merchant,
                    accountHint: nil,
                    cardLast4: nil,
                    note: nl.note,
                    confidence: nl.confidence,
                    rawText: joined
                )
            } else {
                resolvedDraft = nil
            }
        }

        guard let draft = resolvedDraft else {
            return .result(dialog: IntentDialog("未能从截图中识别出有效支付金额。"))
        }

        let dialogText = try AutomationIntentExecutor.process(
            draft: draft,
            shouldSaveDirectly: { matchedAccountID in
                autoSaveHighConfidence
                    && draft.confidence >= 80
                    && matchedAccountID != nil
                    && (draft.kind == .expense || draft.kind == .income)
            },
            fallbackToLastUsedAccount: autoSaveHighConfidence
        )
        return .result(dialog: IntentDialog(stringLiteral: dialogText))
    }
}

struct ImportBillFileIntent: AppIntent {
    static let title: LocalizedStringResource = "智能导入账单文件"
    static let description = IntentDescription("接收微信、支付宝或建行账单文件（ZIP/CSV/XLSX/PDF），打开账单导入中心进行智能识别。")
    static let openAppWhenRun: Bool = true

    @Parameter(
        title: "账单文件",
        supportedContentTypes: [
            .zip,
            .commaSeparatedText,
            .pdf,
            .spreadsheet
        ]
    )
    var billFile: IntentFile

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let stagedURL = try StagedBillImportStore.stage(
            data: billFile.data,
            suggestedFilename: billFile.filename,
            contentType: billFile.type
        )
        StagedBillImportStore.savePendingURL(stagedURL)
        NotificationCenter.default.post(
            name: .jiZhangStagedImportReceived,
            object: nil,
            userInfo: ["path": stagedURL.path]
        )
        return .result(dialog: IntentDialog("已收到账单文件，正在打开账单导入中心进行智能识别。"))
    }
}

struct NaturalLanguageLogIntent: AppIntent {
    static let title: LocalizedStringResource = "一句话语音记账"
    static let description = IntentDescription("说一句话或传入自然语言文本（支持一句多笔，如「午饭32，咖啡25」），自动解析入账或加入待确认收件箱。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "消费描述", requestValueDialog: IntentDialog("请说要记的账单，例如：午饭拉面32元"))
    var utterance: String

    @Parameter(title: "高置信度自动入账", default: true)
    var autoSaveHighConfidence: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(dialog: IntentDialog("未收到消费描述，请重新说出金额和事项。"))
        }

        let drafts = RuleBasedNaturalLanguageParser.parse(trimmed, referenceDate: Date())
        guard !drafts.isEmpty else {
            return .result(dialog: IntentDialog("未能从「\(trimmed)」中识别出金额，请换种说法再试。"))
        }

        var summaries: [String] = []
        for item in drafts {
            let automationDraft = ParsedAutomationDraft(
                source: .naturalLanguage,
                kind: item.kind,
                amountMinor: item.amountMinor,
                occurredAtMs: item.occurredAtMs,
                merchant: item.merchant,
                accountHint: nil,
                cardLast4: nil,
                note: item.note,
                confidence: item.confidence,
                rawText: trimmed
            )
            let result = try AutomationIntentExecutor.process(
                draft: automationDraft,
                shouldSaveDirectly: { matchedAccountID in
                    autoSaveHighConfidence
                        && item.confidence >= 80
                        && matchedAccountID != nil
                        && (item.kind == .expense || item.kind == .income)
                },
                fallbackToLastUsedAccount: true
            )
            summaries.append(result)
        }
        return .result(dialog: IntentDialog(stringLiteral: summaries.joined(separator: "；")))
    }
}

struct JiZhangAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: NaturalLanguageLogIntent(),
            phrases: [
                "用\(.applicationName)说一句记账",
                "用\(.applicationName)语音记一笔",
                "让\(.applicationName)记一笔"
            ],
            shortTitle: "语音一句记账",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: QuickAddTransactionIntent(),
            phrases: [
                "用\(.applicationName)快速记账",
                "在\(.applicationName)记一笔"
            ],
            shortTitle: "快速记账",
            systemImageName: "plus.circle.fill"
        )
        AppShortcut(
            intent: ParseBankSMSIntent(),
            phrases: [
                "用\(.applicationName)解析银行短信"
            ],
            shortTitle: "解析银行短信",
            systemImageName: "message.badge.filled.fill"
        )
        AppShortcut(
            intent: ParsePaymentScreenshotIntent(),
            phrases: [
                "用\(.applicationName)识别截图记账"
            ],
            shortTitle: "识别截图记账",
            systemImageName: "doc.text.viewfinder"
        )
        AppShortcut(
            intent: ImportBillFileIntent(),
            phrases: [
                "用\(.applicationName)导入账单"
            ],
            shortTitle: "导入账单",
            systemImageName: "tray.and.arrow.down.fill"
        )
    }
}

private enum AutomationIntentExecutor {
    static func process(
        draft: ParsedAutomationDraft,
        shouldSaveDirectly: (UUID?) -> Bool,
        fallbackToLastUsedAccount: Bool = false
    ) throws -> String {
        let database: DatabaseManager
        let ownsDatabase: Bool
        if let activeDatabase = AppEnvironment.activeDatabaseManager() {
            database = activeDatabase
            ownsDatabase = false
        } else {
            let paths = try AppEnvironment.sharedDatabasePaths()
            database = try DatabaseManager(
                path: paths.databaseURL.path,
                backupsDirectory: paths.backupsDirectoryURL
            )
            ownsDatabase = true
        }
        defer {
            if ownsDatabase {
                try? database.writer.close()
            }
        }

        let defaults = UserDefaults.standard
        let storedUserID = defaults.string(forKey: AppEnvironment.Keys.localUserID)
            .flatMap(UUID.init(uuidString:))
        let resolvedUserID = storedUserID ?? UUID()
        let bootstrap = try database.bootstrapDefaultPersonalLedger(localUserID: resolvedUserID)
        if storedUserID == nil || bootstrap.userID != storedUserID {
            defaults.set(bootstrap.userID.uuidString, forKey: AppEnvironment.Keys.localUserID)
        }

        let ledgerRepo = LedgerRepository(database: database)
        let ledgers = try ledgerRepo.listLedgers()
        let storedActiveLedgerID = defaults.string(forKey: AppEnvironment.Keys.activeLedgerID)
            .flatMap(UUID.init(uuidString:))
        let ledgerID: UUID
        if let storedActiveLedgerID, ledgers.contains(where: { $0.id == storedActiveLedgerID }) {
            ledgerID = storedActiveLedgerID
        } else {
            ledgerID = bootstrap.ledgerID
            defaults.set(ledgerID.uuidString, forKey: AppEnvironment.Keys.activeLedgerID)
        }

        let accountRepo = AccountRepository(database: database)
        let accounts = try accountRepo
            .listAccountBalances(ledgerID: ledgerID, includeArchived: false)
            .map(\.account)
            .filter { $0.type != .receivable }

        let expectedDirection: CategoryDirection? = switch draft.kind {
        case .expense, .refund: .expense
        case .income: .income
        case .transfer, .reimbursementSettlement, .salaryCredit, .balanceAdjustment: nil
        }

        let ruleRepo = MerchantRuleRepository(database: database)
        let ruleMatch = try ruleRepo.match(
            ledgerID: ledgerID,
            merchant: draft.merchant ?? "",
            itemDescription: draft.note ?? "",
            direction: expectedDirection
        )

        var matchedAccount = matchAccount(
            cardLast4: draft.cardLast4,
            accountHint: draft.accountHint,
            ruleDefaultAccountID: ruleMatch?.defaultAccountID,
            in: accounts
        )
        if matchedAccount == nil && fallbackToLastUsedAccount {
            let lastID = defaults.string(forKey: AppEnvironment.Keys.lastUsedAccountID).flatMap(UUID.init(uuidString:))
            matchedAccount = accounts.first(where: { $0.id == lastID }) ?? accounts.first
        }
        let matchedCategoryID = try resolveCategoryID(
            ruleMatch: ruleMatch,
            for: draft.kind,
            ledgerID: ledgerID,
            ledgerRepository: ledgerRepo
        )

        let savedDirectly: Bool
        if shouldSaveDirectly(matchedAccount?.id), let accountID = matchedAccount?.id {
            let txRepo = TransactionRepository(database: database)
            switch draft.kind {
            case .expense:
                _ = try txRepo.createExpense(
                    CreateExpenseInput(
                        ledgerID: ledgerID,
                        accountID: accountID,
                        categoryID: matchedCategoryID,
                        amountMinor: draft.amountMinor,
                        occurredAtMs: draft.occurredAtMs,
                        merchant: draft.merchant,
                        note: draft.note,
                        spendIntent: ruleMatch?.defaultSpendIntent,
                        actorID: bootstrap.userID
                    )
                )
                savedDirectly = true
            case .income:
                _ = try txRepo.createIncome(
                    CreateIncomeInput(
                        ledgerID: ledgerID,
                        accountID: accountID,
                        categoryID: matchedCategoryID,
                        amountMinor: draft.amountMinor,
                        occurredAtMs: draft.occurredAtMs,
                        merchant: draft.merchant,
                        note: draft.note,
                        actorID: bootstrap.userID
                    )
                )
                savedDirectly = true
            default:
                savedDirectly = false
            }
        } else {
            savedDirectly = false
        }

        if !savedDirectly {
            let inboxRepo = PendingInboxRepository(database: database)
            try inboxRepo.enqueue(
                ledgerID: ledgerID,
                draft: draft,
                matchedAccountID: matchedAccount?.id,
                matchedCategoryID: matchedCategoryID
            )
        }

        AppEnvironment.recordExternalMutation(userDefaults: defaults)
        NotificationCenter.default.post(name: .jizhangExternalDataDidChange, object: nil)

        let label = trimmedNonEmpty(draft.merchant) ?? fallbackLabel(for: draft.kind)
        let currencyCode = matchedAccount?.currencyCode ?? "CNY"
        let amountText = Money.format(draft.amountMinor, currencyCode: currencyCode)
        return savedDirectly
            ? "已入账：\(label) \(amountText)"
            : "已加入待确认收件箱：\(label) \(amountText)"
    }

    static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func matchAccount(
        cardLast4: String?,
        accountHint: String?,
        ruleDefaultAccountID: UUID?,
        in accounts: [Account]
    ) -> Account? {
        if let last4 = trimmedNonEmpty(cardLast4) {
            let matches = accounts.filter { $0.name.contains(last4) }
            // Never fall through to a looser hint when an explicit card last-4 does not uniquely match.
            return matches.count == 1 ? matches[0] : nil
        }
        if let hint = trimmedNonEmpty(accountHint) {
            let exactMatches = accounts.filter {
                $0.name.compare(hint, options: .caseInsensitive) == .orderedSame
            }
            if exactMatches.count == 1 {
                return exactMatches[0]
            }
            if exactMatches.count > 1 {
                return nil
            }
            let containsMatches = accounts.filter {
                $0.name.localizedCaseInsensitiveContains(hint)
            }
            return containsMatches.count == 1 ? containsMatches[0] : nil
        }
        if let ruleDefaultAccountID,
           let byRule = accounts.first(where: { $0.id == ruleDefaultAccountID }) {
            return byRule
        }
        return nil
    }

    private static func resolveCategoryID(
        ruleMatch: MerchantRuleMatch?,
        for kind: TransactionKind,
        ledgerID: UUID,
        ledgerRepository: LedgerRepository
    ) throws -> UUID? {
        guard let candidateID = ruleMatch?.categoryID else {
            return nil
        }
        let expectedDirection: CategoryDirection?
        switch kind {
        case .expense, .refund:
            expectedDirection = .expense
        case .income:
            expectedDirection = .income
        case .transfer, .reimbursementSettlement, .salaryCredit, .balanceAdjustment:
            expectedDirection = nil
        }
        guard let expectedDirection else {
            return nil
        }
        let validCategories = try ledgerRepository.listCategories(
            ledgerID: ledgerID,
            direction: expectedDirection
        )
        return validCategories.contains(where: { $0.id == candidateID }) ? candidateID : nil
    }

    private static func fallbackLabel(for kind: TransactionKind) -> String {
        switch kind {
        case .expense: "支出"
        case .income: "收入"
        case .refund: "退款"
        case .transfer: "转账"
        case .reimbursementSettlement: "报销入账"
        case .salaryCredit: "工资入账"
        case .balanceAdjustment: "余额校准"
        }
    }
}
