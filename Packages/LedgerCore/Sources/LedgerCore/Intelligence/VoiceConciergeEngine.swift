import Foundation

public enum ConciergeActionKind: Sendable, Equatable {
    case logExpense(amountMinor: Int64, merchant: String, note: String?)
    case logIncome(amountMinor: Int64, merchant: String, note: String?)
    case addCoolingWishlist(title: String, amountMinor: Int64)
    case queryBudgetSummary
    case updateLastLoggedAmount(newAmountMinor: Int64)
}

public struct ConciergeTurnResponse: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let userUtterance: String
    public let assistantReply: String
    public let plannedActions: [ConciergeActionKind]
    public let createdTransactionIDs: [UUID]
    public let createdWishlistIDs: [UUID]

    public init(
        id: UUID = UUID(),
        userUtterance: String,
        assistantReply: String,
        plannedActions: [ConciergeActionKind],
        createdTransactionIDs: [UUID] = [],
        createdWishlistIDs: [UUID] = []
    ) {
        self.id = id
        self.userUtterance = userUtterance
        self.assistantReply = assistantReply
        self.plannedActions = plannedActions
        self.createdTransactionIDs = createdTransactionIDs
        self.createdWishlistIDs = createdWishlistIDs
    }
}

/// Multi-turn conversational voice financial concierge & daily audio briefing generator.
/// Works 100% offline with zero network required; handles multi-intent utterances + contextual correction.
public struct VoiceConciergeEngine: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    /// Splits a natural multi-intent Chinese utterance into concrete executable actions.
    public static func planActions(from utterance: String) -> [ConciergeActionKind] {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Context correction intent: "刚才那笔改成 32 块" / "改成 45"
        if (trimmed.contains("刚才") || trimmed.contains("改成") || trimmed.contains("改一下")),
           let corrected = extractFirstPositiveMinor(from: trimmed) {
            return [.updateLastLoggedAmount(newAmountMinor: corrected)]
        }

        // Split clauses by common Chinese conjunctions & punctuation
        let separators = ["，", ",", "。", "；", ";", "然后", "顺便", "还有", "另外", "再把", "以及"]
        var normalized = trimmed
        for sep in separators {
            normalized = normalized.replacingOccurrences(of: sep, with: "|")
        }
        let clauses = normalized
            .split(separator: "|")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var actions: [ConciergeActionKind] = []
        var appendedQuery = false

        for clause in clauses {
            if clause.contains("预算") || clause.contains("花了多少") || clause.contains("剩多少") || clause.contains("总结") || clause.contains("花销") {
                if !appendedQuery {
                    actions.append(.queryBudgetSummary)
                    appendedQuery = true
                }
                continue
            }

            if clause.contains("冷静期") || clause.contains("心愿") || clause.contains("想买") {
                if let minor = extractFirstPositiveMinor(from: clause) {
                    let title = extractWishlistTitle(from: clause)
                    actions.append(.addCoolingWishlist(title: title, amountMinor: minor))
                }
                continue
            }

            // Otherwise parse as one or more expense/income entries via RuleBasedNaturalLanguageParser
            let drafts = RuleBasedNaturalLanguageParser.parse(clause)
            for d in drafts {
                if d.kind == .income {
                    actions.append(.logIncome(amountMinor: d.amountMinor, merchant: d.merchant, note: d.note))
                } else {
                    actions.append(.logExpense(amountMinor: d.amountMinor, merchant: d.merchant, note: d.note))
                }
            }
        }
        return actions
    }

    /// Executes a full multi-intent turn directly against local SQLite repositories and returns a spoken-ready reply.
    public func executeTurn(
        utterance: String,
        ledgerID: UUID,
        actorID: UUID,
        defaultAccountID: UUID?,
        lastCreatedTransactionID: UUID?,
        persona: CompanionPersona = .sharpTongue,
        currencyCode: String = "CNY"
    ) throws -> ConciergeTurnResponse {
        let actions = Self.planActions(from: utterance)
        guard !actions.isEmpty else {
            return ConciergeTurnResponse(
                userUtterance: utterance,
                assistantReply: "没太听懂具体金额或指令，你可以试试说：「午饭35，打车22，看看本月花了多少，再把1999的耳机放进冷静期」。",
                plannedActions: []
            )
        }

        let txRepo = TransactionRepository(database: database)
        let accRepo = AccountRepository(database: database)
        let ledgerRepo = LedgerRepository(database: database)
        let ruleRepo = MerchantRuleRepository(database: database)
        let wishRepo = CoolingWishlistRepository(database: database)

        let resolvedAccountID: UUID? = try {
            if let defaultAccountID { return defaultAccountID }
            return try accRepo.listAccountBalances(ledgerID: ledgerID, includeArchived: false)
                .map(\.account)
                .first { $0.type != .receivable }?.id
        }()
        let expenseCategories = try ledgerRepo.listCategories(ledgerID: ledgerID, direction: .expense)
        let incomeCategories = try ledgerRepo.listCategories(ledgerID: ledgerID, direction: .income)
        let nowMs = currentTimestampMs()

        var replyParts: [String] = []
        var createdTxIDs: [UUID] = []
        var createdWishIDs: [UUID] = []

        for action in actions {
            switch action {
            case .logExpense(let amountMinor, let merchant, let note):
                guard let accountID = resolvedAccountID else {
                    replyParts.append("找不到可用账户，请先新建一个收支账户。")
                    continue
                }
                let matched = try? ruleRepo.match(ledgerID: ledgerID, merchant: merchant, itemDescription: note ?? "", direction: .expense)
                let created = try txRepo.createExpense(
                    CreateExpenseInput(
                        ledgerID: ledgerID,
                        accountID: matched?.defaultAccountID ?? accountID,
                        categoryID: matched?.categoryID ?? expenseCategories.first?.id,
                        amountMinor: amountMinor,
                        occurredAtMs: nowMs,
                        merchant: merchant,
                        note: note,
                        spendIntent: matched?.defaultSpendIntent,
                        actorID: actorID
                    )
                )
                createdTxIDs.append(created.id)
                replyParts.append("已记支出「\(merchant)」\(Money.format(amountMinor, currencyCode: currencyCode))")

            case .logIncome(let amountMinor, let merchant, let note):
                guard let accountID = resolvedAccountID else { continue }
                let tx = try txRepo.createIncome(
                    CreateIncomeInput(
                        ledgerID: ledgerID,
                        accountID: accountID,
                        categoryID: incomeCategories.first?.id,
                        amountMinor: amountMinor,
                        occurredAtMs: nowMs,
                        merchant: merchant,
                        note: note,
                        actorID: actorID
                    )
                )
                createdTxIDs.append(tx.id)
                replyParts.append("已记收入「\(merchant)」\(Money.format(amountMinor, currencyCode: currencyCode))")

            case .addCoolingWishlist(let title, let amountMinor):
                let item = try wishRepo.addItem(
                    ledgerID: ledgerID,
                    title: title,
                    amountMinor: amountMinor,
                    currencyCode: currencyCode,
                    coolingHours: 72
                )
                createdWishIDs.append(item.id)
                replyParts.append("已把「\(title)」(\(Money.format(amountMinor, currencyCode: currencyCode))) 锁进 72 小时冷静期")

            case .queryBudgetSummary:
                let brief = try generateDailyBriefing(ledgerID: ledgerID, persona: persona, currencyCode: currencyCode)
                replyParts.append(brief)

            case .updateLastLoggedAmount(let newAmountMinor):
                if let lastID = lastCreatedTransactionID ?? createdTxIDs.last,
                   let detail = try? txRepo.fetchLedgerTransactions(ledgerID: ledgerID, fromMs: nil, toMs: nil).first(where: { $0.transaction.id == lastID }) {
                    let tx = detail.transaction
                    _ = try txRepo.updateTransaction(
                        UpdateTransactionInput(
                            transactionID: tx.id,
                            amountMinor: newAmountMinor,
                            occurredAtMs: tx.occurredAt,
                            accountID: tx.accountID,
                            categoryID: tx.categoryID,
                            merchant: tx.merchant,
                            note: tx.note,
                            spendIntent: tx.spendIntent,
                            actorID: actorID
                        )
                    )
                    replyParts.append("已把刚才那笔「\(tx.merchant ?? "账单")」修改为 \(Money.format(newAmountMinor, currencyCode: currencyCode))")
                } else {
                    replyParts.append("本轮对话还没有刚记的账单可以修改。")
                }
            }
        }

        return ConciergeTurnResponse(
            userUtterance: utterance,
            assistantReply: replyParts.joined(separator: "；") + "。",
            plannedActions: actions,
            createdTransactionIDs: createdTxIDs,
            createdWishlistIDs: createdWishIDs
        )
    }

    /// Generates a 30-second spoken-style daily financial briefing tailored to user's CompanionPersona.
    public func generateDailyBriefing(
        ledgerID: UUID,
        persona: CompanionPersona,
        currencyCode: String = "CNY",
        referenceDate: Date = Date()
    ) throws -> String {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month], from: referenceDate)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1

        let insights = InsightsService(database: database)
        let summary = try insights.monthlySummary(ledgerID: ledgerID, year: year, month: month, refundMode: .byOccurrenceMonth)
        let dashboard = try LifeHoursAndSafeSpendService(database: database).computeDashboard(
            ledgerID: ledgerID,
            year: year,
            month: month,
            referenceDate: referenceDate,
            savingsTargetMinor: 0,
            refundMode: .byOccurrenceMonth
        )

        let monthSpend = Money.format(summary.netExpenseMinor, currencyCode: currencyCode)
        let dailySafe = Money.format(dashboard.safeToSpend.dailyBudgetFromStartOfTodayMinor, currencyCode: currencyCode)

        switch persona {
        case .sharpTongue:
            return "本月你已经花了 \(monthSpend)，接下来每天安全额度只剩 \(dailySafe)。管住手，别给商家做慈善！"
        case .warmCoach:
            return "辛苦啦～本月累计支出 \(monthSpend)，剩余天数每天可以安心花费 \(dailySafe)，继续保持节奏就很棒哦。"
        case .rationalCFO:
            return "财务简报：截至今日，当月净支出 \(monthSpend)，剩余周期日均安全现金流预算为 \(dailySafe)，建议优先保障储蓄率。"
        }
    }

    private static func extractFirstPositiveMinor(from text: String) -> Int64? {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d{1,2})?)"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: range)
        for m in matches {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let token = String(text[r])
            // Skip "72" when it's explicitly "72小时"
            if token == "72", text.contains("72小时") { continue }
            if let minor = try? Money.parseMinorUnits(token), minor > 0 {
                return minor
            }
        }
        return nil
    }

    private static func extractWishlistTitle(from clause: String) -> String {
        let stripped = clause
            .replacingOccurrences(of: #"\d+(?:\.\d{1,2})?\s*(元|块|rmb|RMB)?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "冷静期", with: "")
            .replacingOccurrences(of: "放进", with: "")
            .replacingOccurrences(of: "加入", with: "")
            .replacingOccurrences(of: "记到", with: "")
            .replacingOccurrences(of: "心愿单", with: "")
            .replacingOccurrences(of: "心愿", with: "")
            .replacingOccurrences(of: "想买", with: "")
            .replacingOccurrences(of: "把", with: "")
            .replacingOccurrences(of: "的", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? "待冷静好物" : String(stripped.prefix(20))
    }
}
