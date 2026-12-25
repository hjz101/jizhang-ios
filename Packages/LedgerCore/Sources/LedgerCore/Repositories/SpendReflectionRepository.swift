import Foundation
import GRDB

public struct SpendReflectionRepository: Sendable {
    public static let defaultLargeExpenseThresholdMinor: Int64 = 30_000 // ¥300.00
    public static let reflectionDelayMs: Int64 = 7 * 24 * 60 * 60 * 1000

    private let database: DatabaseManager
    private let calendar: Calendar

    public init(
        database: DatabaseManager,
        calendar: Calendar = {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .current
            return cal
        }()
    ) {
        self.database = database
        self.calendar = calendar
    }

    /// Fetches the existing reflection record for a transaction, if any.
    public func fetchReflection(transactionID: UUID) throws -> SpendReflection? {
        try database.reader.read { db in
            try SpendReflection
                .filter(Column("transaction_id") == transactionID.uuidString)
                .fetchOne(db)
        }
    }

    /// Manually enqueues any non-deleted expense for 7-day reflection (reactivating if previously dismissed).
    @discardableResult
    public func enqueueManual(transactionID: UUID) throws -> SpendReflection? {
        try database.writer.write { db in
            guard let tx = try Transaction
                .filter(Column("id") == transactionID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db),
                  tx.kind == .expense else {
                return nil
            }
            let nowMs = currentTimestampMs()
            if var existing = try SpendReflection
                .filter(Column("transaction_id") == tx.id.uuidString)
                .fetchOne(db) {
                if existing.isDismissed {
                    existing.isDismissed = false
                    existing.updatedAt = nowMs
                    try existing.update(db)
                }
                return existing
            }
            let reflection = SpendReflection(
                ledgerID: tx.ledgerID,
                transactionID: tx.id,
                verdict: nil,
                dueAt: tx.occurredAt + Self.reflectionDelayMs,
                reviewedAt: nil,
                isDismissed: false,
                note: nil,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try reflection.insert(db)
            return reflection
        }
    }

    /// Enqueues a 7-day reflection for an expense if it is marked `.impulse` or its net personal spend >= threshold.
    @discardableResult
    public func enqueueIfEligible(
        transactionID: UUID,
        thresholdMinor: Int64 = defaultLargeExpenseThresholdMinor
    ) throws -> SpendReflection? {
        try database.writer.write { db in
            guard let tx = try Transaction
                .filter(Column("id") == transactionID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db),
                  tx.kind == .expense else {
                return nil
            }

            let netPersonalMinor = max(0, tx.amountMinor - tx.reimbursableMinor)
            let isEligible = tx.spendIntent == .impulse || netPersonalMinor >= max(1, thresholdMinor)
            guard isEligible else { return nil }

            if let existing = try SpendReflection
                .filter(Column("transaction_id") == tx.id.uuidString)
                .fetchOne(db) {
                return existing
            }

            let nowMs = currentTimestampMs()
            let reflection = SpendReflection(
                ledgerID: tx.ledgerID,
                transactionID: tx.id,
                verdict: nil,
                dueAt: tx.occurredAt + Self.reflectionDelayMs,
                reviewedAt: nil,
                isDismissed: false,
                note: nil,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try reflection.insert(db)
            return reflection
        }
    }

    public func listDueReflections(
        ledgerID: UUID,
        asOfMs: Int64? = nil
    ) throws -> [PendingReflectionItem] {
        let resolvedAsOfMs = asOfMs ?? currentTimestampMs()
        return try database.reader.read { db in
            let reflections = try SpendReflection
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("verdict") == nil
                        && Column("is_dismissed") == false
                        && Column("due_at") <= resolvedAsOfMs
                )
                .order(Column("due_at").asc, Column("created_at").asc)
                .fetchAll(db)

            guard !reflections.isEmpty else { return [] }
            let txIDs = reflections.map { $0.transactionID.uuidString }
            let txs = try Transaction
                .filter(txIDs.contains(Column("id")) && Column("deleted_at") == nil)
                .fetchAll(db)
            let txMap = Dictionary(uniqueKeysWithValues: txs.map { ($0.id, $0) })

            let categories = try Category
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .fetchAll(db)
            let catMap = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })

            return reflections.compactMap { reflection in
                guard let tx = txMap[reflection.transactionID] else { return nil }
                let netMinor = max(0, tx.amountMinor - tx.reimbursableMinor)
                guard netMinor > 0 else { return nil }
                let title = tx.merchant?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
                    ?? tx.note?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
                    ?? (tx.categoryID.flatMap { catMap[$0] } ?? "消费")
                let categoryName = tx.categoryID.flatMap { catMap[$0] } ?? (tx.isSplit ? "多分类拆单" : "未分类")
                return PendingReflectionItem(
                    reflection: reflection,
                    transactionID: tx.id,
                    title: title,
                    categoryName: categoryName,
                    amountMinor: netMinor,
                    currencyCode: tx.currencyCode,
                    occurredAt: tx.occurredAt,
                    spendIntent: tx.spendIntent
                )
            }
        }
    }

    public func listUpcomingReflections(
        ledgerID: UUID,
        afterMs: Int64? = nil,
        limit: Int = 20
    ) throws -> [SpendReflection] {
        let resolvedAfterMs = afterMs ?? currentTimestampMs()
        return try database.reader.read { db in
            try SpendReflection
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("verdict") == nil
                        && Column("is_dismissed") == false
                        && Column("due_at") > resolvedAfterMs
                )
                .order(Column("due_at").asc)
                .limit(max(1, limit))
                .fetchAll(db)
        }
    }

    @discardableResult
    public func submitVerdict(
        transactionID: UUID,
        verdict: ReflectionVerdict,
        note: String? = nil
    ) throws -> SpendReflection? {
        try database.writer.write { db in
            guard let tx = try Transaction
                .filter(Column("id") == transactionID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                return nil
            }
            let nowMs = currentTimestampMs()
            let cleanNote = note?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil

            if var existing = try SpendReflection
                .filter(Column("transaction_id") == tx.id.uuidString)
                .fetchOne(db) {
                existing.verdict = verdict
                existing.reviewedAt = nowMs
                existing.isDismissed = false
                existing.note = cleanNote
                existing.updatedAt = nowMs
                try existing.update(db)
                return existing
            }

            let created = SpendReflection(
                ledgerID: tx.ledgerID,
                transactionID: tx.id,
                verdict: verdict,
                dueAt: tx.occurredAt + Self.reflectionDelayMs,
                reviewedAt: nowMs,
                isDismissed: false,
                note: cleanNote,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try created.insert(db)
            return created
        }
    }

    public func dismissReflection(transactionID: UUID) throws {
        try database.writer.write { db in
            let nowMs = currentTimestampMs()
            try db.execute(
                sql: """
                UPDATE spend_reflections
                SET is_dismissed = 1, updated_at = ?
                WHERE transaction_id = ?
                """,
                arguments: [nowMs, transactionID.uuidString]
            )
        }
    }

    public func summary(
        ledgerID: UUID,
        asOfMs: Int64? = nil,
        year: Int? = nil,
        month: Int? = nil
    ) throws -> SpendReflectionSummary {
        let resolvedAsOfMs = asOfMs ?? currentTimestampMs()
        return try database.reader.read { db in
            let reflections = try SpendReflection
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .fetchAll(db)
            let categories = try Category
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .fetchAll(db)
            let catMap = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })

            let allExpenses = try Transaction
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("kind") == TransactionKind.expense.rawValue
                        && Column("deleted_at") == nil
                )
                .fetchAll(db)
            let expenseMap = Dictionary(uniqueKeysWithValues: allExpenses.map { ($0.id, $0) })

            // Optional month filter window
            let rangeMs: (Int64, Int64)?
            if let year, let month,
               let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
               let end = calendar.date(byAdding: .month, value: 1, to: start) {
                rangeMs = (Int64(start.timeIntervalSince1970 * 1000), Int64(end.timeIntervalSince1970 * 1000))
            } else {
                rangeMs = nil
            }

            func inWindow(_ ms: Int64) -> Bool {
                guard let (startMs, endMs) = rangeMs else { return true }
                return ms >= startMs && ms < endMs
            }

            var worthItCount = 0
            var neutralCount = 0
            var regretCount = 0
            var pendingDueCount = 0
            var regretTotalMinor: Int64 = 0
            var worthItItems: [ReflectionRankedItem] = []
            var regretItems: [ReflectionRankedItem] = []
            var intentTotals: [SpendIntent: (reviewed: Int, regret: Int)] = [:]

            for reflection in reflections {
                guard let tx = expenseMap[reflection.transactionID] else { continue }
                if reflection.verdict == nil && !reflection.isDismissed && reflection.dueAt <= resolvedAsOfMs {
                    pendingDueCount += 1
                }
                guard let verdict = reflection.verdict, inWindow(tx.occurredAt) else { continue }
                let netMinor = max(0, tx.amountMinor - tx.reimbursableMinor)
                let title = tx.merchant?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
                    ?? tx.note?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
                    ?? (tx.categoryID.flatMap { catMap[$0] } ?? "消费")
                let categoryName = tx.categoryID.flatMap { catMap[$0] } ?? (tx.isSplit ? "多分类拆单" : "未分类")

                let ranked = ReflectionRankedItem(
                    transactionID: tx.id,
                    title: title,
                    categoryName: categoryName,
                    amountMinor: netMinor,
                    currencyCode: tx.currencyCode,
                    occurredAt: tx.occurredAt,
                    spendIntent: tx.spendIntent,
                    verdict: verdict,
                    reflectionNote: reflection.note
                )

                if let intent = tx.spendIntent {
                    var stat = intentTotals[intent] ?? (0, 0)
                    stat.reviewed += 1
                    if verdict == .regret { stat.regret += 1 }
                    intentTotals[intent] = stat
                }

                switch verdict {
                case .worthIt:
                    worthItCount += 1
                    worthItItems.append(ranked)
                case .neutral:
                    neutralCount += 1
                case .regret:
                    regretCount += 1
                    regretTotalMinor += netMinor
                    regretItems.append(ranked)
                }
            }

            // Late-night (22:00 - 04:00) impulse or regretted expenses in window
            let regrettedTxIDs = Set(regretItems.map(\.transactionID))
            var lateNightCount = 0
            var lateNightMinor: Int64 = 0
            for tx in allExpenses where inWindow(tx.occurredAt) {
                let isImpulseOrRegret = tx.spendIntent == .impulse || regrettedTxIDs.contains(tx.id)
                guard isImpulseOrRegret else { continue }
                let hour = calendar.component(.hour, from: Date(timeIntervalSince1970: TimeInterval(tx.occurredAt) / 1000))
                if hour >= 22 || hour < 4 {
                    lateNightCount += 1
                    lateNightMinor += max(0, tx.amountMinor - tx.reimbursableMinor)
                }
            }

            let regretStatsByIntent: [IntentRegretStat] = SpendIntent.allCases.compactMap { intent in
                guard let stat = intentTotals[intent], stat.reviewed > 0 else { return nil }
                return IntentRegretStat(
                    intent: intent,
                    reviewedCount: stat.reviewed,
                    regretCount: stat.regret,
                    regretRatio: Decimal(stat.regret) / Decimal(stat.reviewed)
                )
            }
            .sorted { $0.regretRatio > $1.regretRatio }

            return SpendReflectionSummary(
                worthItCount: worthItCount,
                neutralCount: neutralCount,
                regretCount: regretCount,
                pendingDueCount: pendingDueCount,
                regretTotalMinor: regretTotalMinor,
                worthItTopItems: Array(worthItItems.sorted { $0.amountMinor > $1.amountMinor }.prefix(5)),
                regretTopItems: Array(regretItems.sorted { $0.amountMinor > $1.amountMinor }.prefix(5)),
                lateNightImpulseCount: lateNightCount,
                lateNightImpulseMinor: lateNightMinor,
                regretStatsByIntent: regretStatsByIntent
            )
        }
    }
}

private extension String {
    var nonEmptyOrNil: String? {
        isEmpty ? nil : self
    }
}
