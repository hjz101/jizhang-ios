import Foundation
import GRDB

public struct BudgetRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    /// Inserts or updates the active budget for `(ledgerID, categoryID, period, yearMonth)`
    /// and emits a matching `.budget` outbox entry atomically.
    public func upsertBudget(_ budget: Budget, actorID: UUID) throws {
        guard budget.limitMinor >= 0 else {
            throw BudgetRepositoryError.invalidAmount
        }
        guard Self.isValidPeriodKey(budget.yearMonth, period: budget.period) else {
            throw BudgetRepositoryError.invalidYearMonth(budget.yearMonth)
        }

        try database.writer.write { db in
            let ledgerExists = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM ledgers WHERE id = ? AND deleted_at IS NULL)",
                arguments: [budget.ledgerID.uuidString]
            ) ?? false
            guard ledgerExists else {
                throw BudgetRepositoryError.ledgerNotFound(budget.ledgerID)
            }

            if let categoryID = budget.categoryID {
                guard let category = try Category
                    .filter(Column("id") == categoryID.uuidString && Column("deleted_at") == nil)
                    .fetchOne(db) else {
                    throw BudgetRepositoryError.categoryNotFound(categoryID)
                }
                guard category.ledgerID == budget.ledgerID else {
                    throw BudgetRepositoryError.crossLedgerReference(
                        expectedLedgerID: budget.ledgerID,
                        entityID: categoryID
                    )
                }
                guard category.direction == .expense else {
                    throw BudgetRepositoryError.categoryDirectionMismatch(
                        categoryID: categoryID,
                        expected: .expense
                    )
                }
            }

            let nowMs = currentTimestampMs()
            let existingActive: Budget?
            if let categoryID = budget.categoryID {
                existingActive = try Budget
                    .filter(
                        Column("ledger_id") == budget.ledgerID.uuidString
                            && Column("category_id") == categoryID.uuidString
                            && Column("period") == budget.period.rawValue
                            && Column("year_month") == budget.yearMonth
                            && Column("deleted_at") == nil
                    )
                    .fetchOne(db)
            } else {
                existingActive = try Budget
                    .filter(
                        Column("ledger_id") == budget.ledgerID.uuidString
                            && Column("category_id") == nil
                            && Column("period") == budget.period.rawValue
                            && Column("year_month") == budget.yearMonth
                            && Column("deleted_at") == nil
                    )
                    .fetchOne(db)
            }

            if var current = existingActive {
                current.limitMinor = budget.limitMinor
                current.updatedBy = actorID
                current.updatedAt = nowMs
                current.syncVersion += 1
                try current.update(db)
                try SyncOutboxWriter.record(
                    db,
                    entityType: .budget,
                    entityID: current.id,
                    ledgerID: current.ledgerID,
                    operation: .update,
                    payloadJSON: encodeSyncPayload(current),
                    nowMs: nowMs
                )
                return
            }

            if let sameID = try Budget
                .filter(Column("id") == budget.id.uuidString)
                .fetchOne(db), sameID.ledgerID != budget.ledgerID {
                throw BudgetRepositoryError.crossLedgerReference(
                    expectedLedgerID: sameID.ledgerID,
                    entityID: budget.id
                )
            }

            var inserted = budget
            inserted.createdBy = actorID
            inserted.updatedBy = actorID
            inserted.createdAt = nowMs
            inserted.updatedAt = nowMs
            inserted.deletedAt = nil
            inserted.syncVersion = 0
            try inserted.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .budget,
                entityID: inserted.id,
                ledgerID: inserted.ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(inserted),
                nowMs: nowMs
            )
        }
    }

    public func deleteBudget(id: UUID, actorID: UUID) throws {
        try database.writer.write { db in
            guard var budget = try Budget
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw BudgetRepositoryError.budgetNotFound(id)
            }
            let nowMs = currentTimestampMs()
            budget.deletedAt = nowMs
            budget.updatedBy = actorID
            budget.updatedAt = nowMs
            budget.syncVersion += 1
            try budget.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .budget,
                entityID: budget.id,
                ledgerID: budget.ledgerID,
                operation: .delete,
                payloadJSON: encodeSyncPayload(budget),
                nowMs: nowMs
            )
        }
    }

    public func listBudgets(ledgerID: UUID, yearMonth: String) throws -> [Budget] {
        try database.reader.read { db in
            try Budget
                .fetchAll(
                    db,
                    sql: """
                    SELECT * FROM budgets
                    WHERE ledger_id = ?
                      AND year_month = ?
                      AND deleted_at IS NULL
                    ORDER BY CASE WHEN category_id IS NULL THEN 0 ELSE 1 END ASC,
                             category_id ASC,
                             id ASC
                    """,
                    arguments: [ledgerID.uuidString, yearMonth]
                )
        }
    }

    private static func isValidPeriodKey(_ value: String, period: BudgetPeriod) -> Bool {
        let bytes = Array(value.utf8)
        if period == .yearly && bytes.count == 4 {
            return bytes.allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
                && (Int(value) ?? 0) >= 1
        }
        guard bytes.count == 7, bytes[4] == UInt8(ascii: "-") else {
            return false
        }
        let digitIndices = [0, 1, 2, 3, 5, 6]
        guard digitIndices.allSatisfy({ bytes[$0] >= UInt8(ascii: "0") && bytes[$0] <= UInt8(ascii: "9") }) else {
            return false
        }
        guard let year = Int(value.prefix(4)),
              let month = Int(value.suffix(2)) else {
            return false
        }
        return year >= 1 && (1...12).contains(month)
    }
}
