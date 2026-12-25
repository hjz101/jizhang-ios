import Foundation
import GRDB

public struct RecurringRuleRepository: Sendable {
    private static let detectionWindowDays = 185
    private static let monthlyGapRange = 25...35
    private static let weeklyGapRange = 6...8

    private let database: DatabaseManager
    private let calendar: Calendar

    public init(
        database: DatabaseManager,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) {
        self.database = database
        self.calendar = calendar
    }

    public func listRules(
        ledgerID: UUID,
        includeInactive: Bool = true,
        includeDeleted: Bool = false
    ) throws -> [RecurringRule] {
        try database.reader.read { db in
            var request = RecurringRule.filter(Column("ledger_id") == ledgerID.uuidString)
            if !includeInactive {
                request = request.filter(Column("is_active") == true)
            }
            if !includeDeleted {
                request = request.filter(Column("deleted_at") == nil)
            }
            return try request
                .order(Column("next_due_at").asc, Column("id").asc)
                .fetchAll(db)
        }
    }

    public func createRule(_ input: CreateRecurringRuleInput) throws -> RecurringRule {
        let trimmedTitle = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw RecurringRepositoryError.invalidTitle
        }
        guard input.amountMinor > 0 else {
            throw RecurringRepositoryError.invalidAmount
        }
        guard input.intervalCount >= 1 else {
            throw RecurringRepositoryError.invalidIntervalCount
        }
        let normalizedNote = Self.trimToNil(input.note)

        return try database.writer.write { db in
            try ensureLedgerExists(in: db, ledgerID: input.ledgerID)
            let account = try validateReferences(
                in: db,
                ledgerID: input.ledgerID,
                kind: input.kind,
                accountID: input.accountID,
                counterpartyAccountID: input.counterpartyAccountID,
                categoryID: input.categoryID
            )

            let nowMs = currentTimestampMs()
            let rule = RecurringRule(
                ledgerID: input.ledgerID,
                title: trimmedTitle,
                kind: input.kind,
                frequency: input.frequency,
                intervalCount: input.intervalCount,
                nextDueAt: input.nextDueAt,
                anchorDay: anchorDay(for: input.nextDueAt, frequency: input.frequency),
                amountMinor: input.amountMinor,
                currencyCode: account.currencyCode,
                accountID: account.id,
                counterpartyAccountID: input.counterpartyAccountID,
                categoryID: input.categoryID,
                autoPost: input.autoPost,
                isActive: input.isActive,
                note: normalizedNote,
                createdBy: input.actorID,
                updatedBy: input.actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try rule.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .recurringRule,
                entityID: rule.id,
                ledgerID: rule.ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(rule),
                nowMs: nowMs
            )
            return rule
        }
    }

    public func updateRule(_ input: UpdateRecurringRuleInput) throws -> RecurringRule {
        let trimmedTitle = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw RecurringRepositoryError.invalidTitle
        }
        guard input.amountMinor > 0 else {
            throw RecurringRepositoryError.invalidAmount
        }
        guard input.intervalCount >= 1 else {
            throw RecurringRepositoryError.invalidIntervalCount
        }
        let normalizedNote = Self.trimToNil(input.note)

        return try database.writer.write { db in
            guard var rule = try RecurringRule
                .filter(Column("id") == input.id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw RecurringRepositoryError.ruleNotFound(input.id)
            }

            let account = try validateReferences(
                in: db,
                ledgerID: rule.ledgerID,
                kind: input.kind,
                accountID: input.accountID,
                counterpartyAccountID: input.counterpartyAccountID,
                categoryID: input.categoryID
            )

            let nowMs = currentTimestampMs()
            let updatedAnchorDay: Int?
            if input.frequency == .daily || input.frequency == .weekly {
                updatedAnchorDay = nil
            } else if input.nextDueAt != rule.nextDueAt || input.frequency != rule.frequency || rule.anchorDay == nil {
                updatedAnchorDay = anchorDay(for: input.nextDueAt, frequency: input.frequency)
            } else {
                updatedAnchorDay = rule.anchorDay
            }
            rule.title = trimmedTitle
            rule.kind = input.kind
            rule.frequency = input.frequency
            rule.intervalCount = input.intervalCount
            rule.nextDueAt = input.nextDueAt
            rule.anchorDay = updatedAnchorDay
            rule.amountMinor = input.amountMinor
            rule.currencyCode = account.currencyCode
            rule.accountID = account.id
            rule.counterpartyAccountID = input.counterpartyAccountID
            rule.categoryID = input.categoryID
            rule.autoPost = input.autoPost
            rule.isActive = input.isActive
            rule.note = normalizedNote
            rule.updatedBy = input.actorID
            rule.updatedAt = nowMs
            rule.syncVersion += 1
            try rule.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .recurringRule,
                entityID: rule.id,
                ledgerID: rule.ledgerID,
                operation: .update,
                payloadJSON: encodeSyncPayload(rule),
                nowMs: nowMs
            )
            return rule
        }
    }

    public func setRuleActive(id: UUID, isActive: Bool, actorID: UUID) throws -> RecurringRule {
        try database.writer.write { db in
            guard var rule = try RecurringRule
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw RecurringRepositoryError.ruleNotFound(id)
            }

            let nowMs = currentTimestampMs()
            rule.isActive = isActive
            rule.updatedBy = actorID
            rule.updatedAt = nowMs
            rule.syncVersion += 1
            try rule.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .recurringRule,
                entityID: rule.id,
                ledgerID: rule.ledgerID,
                operation: .update,
                payloadJSON: encodeSyncPayload(rule),
                nowMs: nowMs
            )
            return rule
        }
    }

    public func softDeleteRule(id: UUID, actorID: UUID) throws {
        try database.writer.write { db in
            guard var rule = try RecurringRule
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw RecurringRepositoryError.ruleNotFound(id)
            }

            let nowMs = currentTimestampMs()
            rule.deletedAt = nowMs
            rule.updatedBy = actorID
            rule.updatedAt = nowMs
            rule.syncVersion += 1
            try rule.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .recurringRule,
                entityID: rule.id,
                ledgerID: rule.ledgerID,
                operation: .delete,
                payloadJSON: encodeSyncPayload(rule),
                nowMs: nowMs
            )
        }
    }

    public func upcomingBills(
        ledgerID: UUID,
        withinDays: Int = 30,
        referenceDate: Date = Date()
    ) throws -> [UpcomingRecurringBill] {
        let startOfToday = calendar.startOfDay(for: referenceDate)
        let startOfTodayMs = Self.timestampMs(from: startOfToday)
        guard let endOfWindowExclusive = calendar.date(
            byAdding: .day,
            value: max(0, withinDays) + 1,
            to: startOfToday
        ) else {
            throw RecurringRepositoryError.invalidCalendarCalculation
        }
        let endOfWindowExclusiveMs = Self.timestampMs(from: endOfWindowExclusive)

        let rules = try database.reader.read { db in
            try RecurringRule.fetchAll(
                db,
                sql: """
                SELECT * FROM recurring_rules
                WHERE ledger_id = ?
                  AND is_active = 1
                  AND deleted_at IS NULL
                  AND next_due_at < ?
                ORDER BY next_due_at ASC, id ASC
                """,
                arguments: [ledgerID.uuidString, endOfWindowExclusiveMs]
            )
        }

        return try rules.map { rule in
            let dueStart = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(rule.nextDueAt) / 1000))
            guard let daysUntilDue = calendar.dateComponents([.day], from: startOfToday, to: dueStart).day else {
                throw RecurringRepositoryError.invalidCalendarCalculation
            }
            return UpcomingRecurringBill(
                rule: rule,
                daysUntilDue: daysUntilDue,
                isOverdue: rule.nextDueAt < startOfTodayMs
            )
        }
    }

    /// Atomically posts a due recurring rule into `transactions` and advances `next_due_at`,
    /// emitting both `.transaction` and `.recurringRule` sync outbox entries.
    public func postDueRule(
        id: UUID,
        actorID: UUID,
        occurredAt: Int64? = nil
    ) throws -> (transaction: Transaction, updatedRule: RecurringRule) {
        let txRepo = TransactionRepository(database: database)
        return try database.writer.write { db in
            guard var rule = try RecurringRule
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw RecurringRepositoryError.ruleNotFound(id)
            }
            guard rule.isActive else {
                throw RecurringRepositoryError.ruleInactive(id)
            }
            guard rule.kind != .salaryCredit else {
                throw RecurringRepositoryError.unsupportedAutoPostKind(.salaryCredit)
            }
            guard rule.amountMinor > 0 else {
                throw RecurringRepositoryError.invalidAmount
            }
            guard rule.intervalCount >= 1 else {
                throw RecurringRepositoryError.invalidIntervalCount
            }

            _ = try fetchActiveAccount(in: db, ledgerID: rule.ledgerID, accountID: rule.accountID)
            if rule.kind == .transfer {
                guard let counterpartyID = rule.counterpartyAccountID, counterpartyID != rule.accountID else {
                    throw RecurringRepositoryError.transferRequiresDistinctCounterparty
                }
                _ = try fetchActiveAccount(in: db, ledgerID: rule.ledgerID, accountID: counterpartyID)
            }

            let effectiveOccurredAt = occurredAt ?? rule.nextDueAt
            let postedTransaction: Transaction
            switch rule.kind {
            case .expense:
                postedTransaction = try txRepo.createExpense(
                    in: db,
                    CreateExpenseInput(
                        ledgerID: rule.ledgerID,
                        accountID: rule.accountID,
                        categoryID: rule.categoryID,
                        amountMinor: rule.amountMinor,
                        occurredAtMs: effectiveOccurredAt,
                        merchant: rule.title,
                        note: rule.note,
                        actorID: actorID
                    )
                ).transaction
            case .income:
                postedTransaction = try txRepo.createIncome(
                    in: db,
                    CreateIncomeInput(
                        ledgerID: rule.ledgerID,
                        accountID: rule.accountID,
                        categoryID: rule.categoryID,
                        amountMinor: rule.amountMinor,
                        occurredAtMs: effectiveOccurredAt,
                        merchant: rule.title,
                        note: rule.note,
                        actorID: actorID
                    )
                )
            case .transfer:
                guard let counterpartyID = rule.counterpartyAccountID, counterpartyID != rule.accountID else {
                    throw RecurringRepositoryError.transferRequiresDistinctCounterparty
                }
                postedTransaction = try txRepo.createTransfer(
                    in: db,
                    CreateTransferInput(
                        ledgerID: rule.ledgerID,
                        fromAccountID: rule.accountID,
                        toAccountID: counterpartyID,
                        amountMinor: rule.amountMinor,
                        occurredAtMs: effectiveOccurredAt,
                        note: rule.note ?? rule.title,
                        actorID: actorID
                    )
                )
            case .salaryCredit:
                throw RecurringRepositoryError.unsupportedAutoPostKind(.salaryCredit)
            }

            if rule.anchorDay == nil, rule.frequency == .monthly || rule.frequency == .yearly {
                rule.anchorDay = anchorDay(for: rule.nextDueAt, frequency: rule.frequency)
            }
            let nextDueMs = try advanceDueDate(
                fromMs: rule.nextDueAt,
                frequency: rule.frequency,
                intervalCount: rule.intervalCount,
                anchorDay: rule.anchorDay
            )
            let nowMs = currentTimestampMs()
            rule.nextDueAt = nextDueMs
            rule.updatedBy = actorID
            rule.updatedAt = nowMs
            rule.syncVersion += 1
            try rule.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .recurringRule,
                entityID: rule.id,
                ledgerID: rule.ledgerID,
                operation: .update,
                payloadJSON: encodeSyncPayload(rule),
                nowMs: nowMs
            )

            return (transaction: postedTransaction, updatedRule: rule)
        }
    }

    /// Automatically posts all active due recurring rules with `autoPost == true` (excluding `.salaryCredit`).
    /// Caps catch-up per rule to 12 occurrences to prevent runaway loops on stale dates.
    @discardableResult
    public func autoPostDueRules(
        ledgerID: UUID,
        actorID: UUID,
        referenceDate: Date = Date()
    ) throws -> AutoPostBatchResult {
        let startOfToday = calendar.startOfDay(for: referenceDate)
        guard let endOfTodayExclusive = calendar.date(byAdding: .day, value: 1, to: startOfToday) else {
            throw RecurringRepositoryError.invalidCalendarCalculation
        }
        let endOfTodayExclusiveMs = Self.timestampMs(from: endOfTodayExclusive)
        let activeAutoRules = try listRules(ledgerID: ledgerID, includeInactive: false, includeDeleted: false)
            .filter { $0.autoPost && $0.kind != .salaryCredit && $0.nextDueAt < endOfTodayExclusiveMs }

        var postedCount = 0
        var totalPostedMinor: Int64 = 0
        var postedTitles: [String] = []

        for initialRule in activeAutoRules {
            var currentRule = initialRule
            var iterations = 0
            while currentRule.nextDueAt < endOfTodayExclusiveMs && iterations < 12 {
                let result = try postDueRule(
                    id: currentRule.id,
                    actorID: actorID,
                    occurredAt: currentRule.nextDueAt
                )
                postedCount += 1
                totalPostedMinor += result.transaction.amountMinor
                if !postedTitles.contains(currentRule.title) {
                    postedTitles.append(currentRule.title)
                }
                currentRule = result.updatedRule
                iterations += 1
            }
        }

        return AutoPostBatchResult(
            postedCount: postedCount,
            totalPostedMinor: totalPostedMinor,
            postedTitles: postedTitles
        )
    }

    /// Computes annualized subscription/fixed expense radar metrics across all active expense recurring rules.
    public func subscriptionRadarSummary(
        ledgerID: UUID,
        hourlyRateMinor: Int64?,
        standardDayMinutes: Int = 480,
        referenceDate: Date = Date()
    ) throws -> SubscriptionRadarSummary {
        let expenseRules = try listRules(ledgerID: ledgerID, includeInactive: false, includeDeleted: false)
            .filter { $0.kind == .expense }
        let startOfToday = calendar.startOfDay(for: referenceDate)
        let end7DaysExclusive = calendar.date(byAdding: .day, value: 8, to: startOfToday) ?? referenceDate
        let end7DaysMs = Self.timestampMs(from: end7DaysExclusive)

        var annualizedTotal: Decimal = 0
        var renewingWithin7 = 0

        for rule in expenseRules {
            let interval = Decimal(max(1, rule.intervalCount))
            let amount = Decimal(rule.amountMinor)
            let yearlyForRule: Decimal
            switch rule.frequency {
            case .daily:
                yearlyForRule = amount * Decimal(365) / interval
            case .weekly:
                yearlyForRule = amount * Decimal(52) / interval
            case .monthly:
                yearlyForRule = amount * Decimal(12) / interval
            case .yearly:
                yearlyForRule = amount / interval
            }
            annualizedTotal += yearlyForRule
            if rule.nextDueAt < end7DaysMs {
                renewingWithin7 += 1
            }
        }

        var roundedAnnual = Decimal()
        NSDecimalRound(&roundedAnnual, &annualizedTotal, 0, .plain)
        let annualizedMinor = NSDecimalNumber(decimal: roundedAnnual).int64Value

        var monthlyRaw = Decimal(annualizedMinor) / Decimal(12)
        var roundedMonthly = Decimal()
        NSDecimalRound(&roundedMonthly, &monthlyRaw, 0, .plain)
        let monthlyEquivalentMinor = NSDecimalNumber(decimal: roundedMonthly).int64Value

        let annualizedWorkDays: Decimal?
        if let hourly = hourlyRateMinor, hourly > 0, annualizedMinor > 0 {
            let hoursPerDay = Decimal(max(60, standardDayMinutes)) / Decimal(60)
            let dailyPay = Decimal(hourly) * hoursPerDay
            if dailyPay > 0 {
                var daysRaw = Decimal(annualizedMinor) / dailyPay
                var daysRounded = Decimal()
                NSDecimalRound(&daysRounded, &daysRaw, 1, .plain)
                annualizedWorkDays = daysRounded
            } else {
                annualizedWorkDays = nil
            }
        } else {
            annualizedWorkDays = nil
        }

        return SubscriptionRadarSummary(
            activeExpenseRuleCount: expenseRules.count,
            monthlyEquivalentMinor: monthlyEquivalentMinor,
            annualizedMinor: annualizedMinor,
            annualizedWorkDays: annualizedWorkDays,
            renewingWithin7DaysCount: renewingWithin7
        )
    }

    public func detectSubscriptionCandidates(
        ledgerID: UUID,
        referenceDate: Date = Date()
    ) throws -> [DetectedSubscriptionCandidate] {
        guard let startDate = calendar.date(
            byAdding: .day,
            value: -Self.detectionWindowDays,
            to: referenceDate
        ) else {
            throw RecurringRepositoryError.invalidCalendarCalculation
        }
        let startMs = Self.timestampMs(from: startDate)
        let endMs = Self.timestampMs(from: referenceDate)

        let (rows, activeRuleTitles) = try database.reader.read { db -> ([CandidateExpenseRow], [String]) in
            let expenses = try CandidateExpenseRow.fetchAll(
                db,
                sql: """
                SELECT t.amount_minor,
                       t.occurred_at,
                       t.account_id,
                       a.currency_code,
                       t.category_id,
                       t.merchant,
                       t.note,
                       COALESCE((
                           SELECT SUM(r.amount_minor)
                           FROM transactions r
                           WHERE r.parent_transaction_id = t.id
                             AND r.kind = 'refund'
                             AND r.deleted_at IS NULL
                       ), 0) AS refunded_minor
                FROM transactions t
                INNER JOIN accounts a ON a.id = t.account_id
                WHERE t.ledger_id = ?
                  AND t.kind = 'expense'
                  AND t.deleted_at IS NULL
                  AND t.occurred_at >= ?
                  AND t.occurred_at <= ?
                ORDER BY t.occurred_at ASC, t.id ASC
                """,
                arguments: [ledgerID.uuidString, startMs, endMs]
            )
            let titles = try String.fetchAll(
                db,
                sql: """
                SELECT title FROM recurring_rules
                WHERE ledger_id = ?
                  AND kind = 'expense'
                  AND is_active = 1
                  AND deleted_at IS NULL
                """,
                arguments: [ledgerID.uuidString]
            )
            return (expenses, titles)
        }

        let trackedKeys = Set(activeRuleTitles.map(Self.normalizeKey).filter { !$0.isEmpty })

        struct CandidateGroupKey: Hashable {
            let normalizedKey: String
            let currencyCode: String
        }

        var grouped: [CandidateGroupKey: [CandidateExpenseRow]] = [:]
        for row in rows {
            guard row.amountMinor > 0, row.refundedMinor < row.amountMinor else {
                continue
            }
            guard let display = Self.label(for: row) else {
                continue
            }
            let key = Self.normalizeKey(display)
            guard !key.isEmpty, !trackedKeys.contains(key) else {
                continue
            }
            grouped[CandidateGroupKey(normalizedKey: key, currencyCode: row.currencyCode), default: []].append(row)
        }

        var candidates: [DetectedSubscriptionCandidate] = []
        for (groupKey, group) in grouped {
            guard group.count >= 2 else { continue }

            let amounts = group.map(\.amountMinor)
            let median = Self.medianMinor(of: amounts)
            let medianDecimal = Decimal(median)
            let withinTolerance = amounts.allSatisfy { amount in
                let absDiff = amount >= median ? (amount - median) : (median - amount)
                return Decimal(absDiff) * Decimal(10) <= medianDecimal
            }
            guard withinTolerance else { continue }

            var gaps: [Int] = []
            gaps.reserveCapacity(group.count - 1)
            for idx in 1..<group.count {
                gaps.append(try dayGap(from: group[idx - 1].occurredAt, to: group[idx].occurredAt))
            }

            let suggestedFrequency: RecurringFrequency
            if gaps.allSatisfy({ Self.monthlyGapRange.contains($0) }) {
                suggestedFrequency = .monthly
            } else if gaps.allSatisfy({ Self.weeklyGapRange.contains($0) }) {
                suggestedFrequency = .weekly
            } else {
                continue
            }

            guard let latest = group.last,
                  let display = Self.label(for: latest) else {
                continue
            }
            let estimatedNextDueAt = try advanceDueDate(
                fromMs: latest.occurredAt,
                frequency: suggestedFrequency,
                intervalCount: 1,
                anchorDay: nil
            )
            let suggestedCategoryID = group.last(where: { $0.categoryID != nil })?.categoryID

            candidates.append(
                DetectedSubscriptionCandidate(
                    merchantDisplay: display,
                    normalizedKey: groupKey.normalizedKey,
                    currencyCode: groupKey.currencyCode,
                    suggestedFrequency: suggestedFrequency,
                    medianAmountMinor: median,
                    occurrenceCount: group.count,
                    lastOccurredAt: latest.occurredAt,
                    estimatedNextDueAt: estimatedNextDueAt,
                    suggestedAccountID: latest.accountID,
                    suggestedCategoryID: suggestedCategoryID
                )
            )
        }

        return candidates.sorted { lhs, rhs in
            if lhs.estimatedNextDueAt != rhs.estimatedNextDueAt {
                return lhs.estimatedNextDueAt < rhs.estimatedNextDueAt
            }
            if lhs.normalizedKey != rhs.normalizedKey {
                return lhs.normalizedKey < rhs.normalizedKey
            }
            return lhs.currencyCode < rhs.currencyCode
        }
    }

    // MARK: - Helpers

    private struct CandidateExpenseRow: FetchableRecord, Sendable {
        let amountMinor: Int64
        let occurredAt: Int64
        let accountID: UUID
        let currencyCode: String
        let categoryID: UUID?
        let merchant: String?
        let note: String?
        let refundedMinor: Int64

        init(row: Row) throws {
            self.amountMinor = row["amount_minor"]
            self.occurredAt = row["occurred_at"]
            let accountString: String = row["account_id"]
            guard let accountID = UUID(uuidString: accountString) else {
                throw DatabaseError(resultCode: .SQLITE_MISMATCH, message: "Invalid account_id UUID: \(accountString)")
            }
            self.accountID = accountID
            self.currencyCode = row["currency_code"]
            if let categoryString: String = row["category_id"] {
                guard let categoryID = UUID(uuidString: categoryString) else {
                    throw DatabaseError(resultCode: .SQLITE_MISMATCH, message: "Invalid category_id UUID: \(categoryString)")
                }
                self.categoryID = categoryID
            } else {
                self.categoryID = nil
            }
            self.merchant = row["merchant"]
            self.note = row["note"]
            self.refundedMinor = row["refunded_minor"]
        }
    }

    private func ensureLedgerExists(in db: Database, ledgerID: UUID) throws {
        let exists = try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM ledgers WHERE id = ? AND deleted_at IS NULL)",
            arguments: [ledgerID.uuidString]
        ) ?? false
        guard exists else {
            throw RecurringRepositoryError.ledgerNotFound(ledgerID)
        }
    }

    private func validateReferences(
        in db: Database,
        ledgerID: UUID,
        kind: RecurringRuleKind,
        accountID: UUID,
        counterpartyAccountID: UUID?,
        categoryID: UUID?
    ) throws -> Account {
        let account = try fetchActiveAccount(in: db, ledgerID: ledgerID, accountID: accountID)

        switch kind {
        case .transfer:
            guard let counterpartyID = counterpartyAccountID, counterpartyID != account.id else {
                throw RecurringRepositoryError.transferRequiresDistinctCounterparty
            }
            _ = try fetchActiveAccount(in: db, ledgerID: ledgerID, accountID: counterpartyID)
            guard categoryID == nil else {
                throw RecurringRepositoryError.unexpectedCategoryForTransfer
            }
        case .expense:
            guard counterpartyAccountID == nil else {
                throw RecurringRepositoryError.unexpectedCounterpartyAccount
            }
            if let categoryID {
                try validateCategory(
                    in: db,
                    ledgerID: ledgerID,
                    categoryID: categoryID,
                    expectedDirection: .expense
                )
            }
        case .income, .salaryCredit:
            guard counterpartyAccountID == nil else {
                throw RecurringRepositoryError.unexpectedCounterpartyAccount
            }
            if let categoryID {
                try validateCategory(
                    in: db,
                    ledgerID: ledgerID,
                    categoryID: categoryID,
                    expectedDirection: .income
                )
            }
        }

        return account
    }

    private func fetchActiveAccount(in db: Database, ledgerID: UUID, accountID: UUID) throws -> Account {
        guard let account = try Account
            .filter(Column("id") == accountID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw RecurringRepositoryError.accountNotFound(accountID)
        }
        guard account.ledgerID == ledgerID else {
            throw RecurringRepositoryError.crossLedgerReference(
                expectedLedgerID: ledgerID,
                entityID: accountID
            )
        }
        guard !account.isArchived else {
            throw RecurringRepositoryError.accountArchived(accountID)
        }
        guard account.type != .receivable else {
            throw RecurringRepositoryError.receivableAccountNotAllowed(accountID: accountID)
        }
        return account
    }

    private func validateCategory(
        in db: Database,
        ledgerID: UUID,
        categoryID: UUID,
        expectedDirection: CategoryDirection
    ) throws {
        guard let category = try Category
            .filter(Column("id") == categoryID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw RecurringRepositoryError.categoryNotFound(categoryID)
        }
        guard category.ledgerID == ledgerID else {
            throw RecurringRepositoryError.crossLedgerReference(
                expectedLedgerID: ledgerID,
                entityID: categoryID
            )
        }
        guard category.direction == expectedDirection else {
            throw RecurringRepositoryError.categoryDirectionMismatch(
                categoryID: categoryID,
                expected: expectedDirection
            )
        }
    }

    private func anchorDay(for timestampMs: Int64, frequency: RecurringFrequency) -> Int? {
        switch frequency {
        case .monthly, .yearly:
            let date = Date(timeIntervalSince1970: Double(timestampMs) / 1000)
            return calendar.component(.day, from: date)
        case .daily, .weekly:
            return nil
        }
    }

    private func advanceDueDate(
        fromMs: Int64,
        frequency: RecurringFrequency,
        intervalCount: Int,
        anchorDay: Int?
    ) throws -> Int64 {
        guard intervalCount >= 1 else {
            throw RecurringRepositoryError.invalidIntervalCount
        }
        let baseDate = Date(timeIntervalSince1970: Double(fromMs) / 1000)
        let nextDate: Date?
        switch frequency {
        case .daily:
            nextDate = calendar.date(byAdding: .day, value: intervalCount, to: baseDate)
        case .weekly:
            let (days, overflow) = intervalCount.multipliedReportingOverflow(by: 7)
            guard !overflow else {
                throw RecurringRepositoryError.invalidCalendarCalculation
            }
            nextDate = calendar.date(byAdding: .day, value: days, to: baseDate)
        case .monthly, .yearly:
            let comps = calendar.dateComponents(
                [.year, .month, .day, .hour, .minute, .second, .nanosecond],
                from: baseDate
            )
            guard let baseYear = comps.year, let baseMonth = comps.month, let baseDay = comps.day else {
                throw RecurringRepositoryError.invalidCalendarCalculation
            }
            let targetDay = anchorDay ?? baseDay
            guard let baseMonthStart = calendar.date(from: DateComponents(year: baseYear, month: baseMonth, day: 1)),
                  let targetMonthStart = calendar.date(
                      byAdding: frequency == .monthly ? .month : .year,
                      value: intervalCount,
                      to: baseMonthStart
                  ),
                  let dayRange = calendar.range(of: .day, in: .month, for: targetMonthStart) else {
                throw RecurringRepositoryError.invalidCalendarCalculation
            }
            let targetYearMonth = calendar.dateComponents([.year, .month], from: targetMonthStart)
            var nextComps = DateComponents()
            nextComps.year = targetYearMonth.year
            nextComps.month = targetYearMonth.month
            nextComps.day = min(max(1, targetDay), dayRange.upperBound - 1)
            nextComps.hour = comps.hour
            nextComps.minute = comps.minute
            nextComps.second = comps.second
            nextComps.nanosecond = comps.nanosecond
            nextDate = calendar.date(from: nextComps)
        }
        guard let nextDate else {
            throw RecurringRepositoryError.invalidCalendarCalculation
        }
        return Self.timestampMs(from: nextDate)
    }

    private func dayGap(from olderMs: Int64, to newerMs: Int64) throws -> Int {
        let olderStart = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(olderMs) / 1000))
        let newerStart = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(newerMs) / 1000))
        guard let days = calendar.dateComponents([.day], from: olderStart, to: newerStart).day else {
            throw RecurringRepositoryError.invalidCalendarCalculation
        }
        return days
    }

    private static func timestampMs(from date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private static func trimToNil(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func label(for row: CandidateExpenseRow) -> String? {
        trimToNil(row.merchant) ?? trimToNil(row.note)
    }

    private static func normalizeKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .filter { !$0.isWhitespace }
    }

    private static func medianMinor(of values: [Int64]) -> Int64 {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            let low = sorted[mid - 1]
            let high = sorted[mid]
            return (low / 2) + (high / 2) + (((low % 2) + (high % 2)) / 2)
        }
        return sorted[mid]
    }
}
