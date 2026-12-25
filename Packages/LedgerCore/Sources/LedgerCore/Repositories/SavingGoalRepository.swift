import Foundation
import GRDB

/// Device-local saving goals repository. Intentionally NEVER written to `sync_outbox`.
public struct SavingGoalRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    @discardableResult
    public func createGoal(
        ledgerID: UUID,
        title: String,
        targetMinor: Int64,
        initialSavedMinor: Int64 = 0,
        currencyCode: String = "CNY",
        icon: String = "banknote.fill",
        colorToken: String = "teal",
        deadlineAt: Int64? = nil,
        note: String? = nil,
        nowMs: Int64? = nil
    ) throws -> SavingGoal {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SavingGoalRepositoryError.invalidTitle
        }
        guard targetMinor > 0, initialSavedMinor >= 0 else {
            throw SavingGoalRepositoryError.invalidAmount
        }
        let effectiveNow = nowMs ?? currentTimestampMs()
        let cleanedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNote = (cleanedNote?.isEmpty == false) ? cleanedNote : nil

        return try database.writer.write { db in
            let goal = SavingGoal(
                ledgerID: ledgerID,
                title: trimmed,
                targetMinor: targetMinor,
                savedMinor: initialSavedMinor,
                currencyCode: currencyCode,
                icon: icon,
                colorToken: colorToken,
                deadlineAt: deadlineAt,
                isArchived: false,
                note: normalizedNote,
                createdAt: effectiveNow,
                updatedAt: effectiveNow
            )
            try goal.insert(db)
            if initialSavedMinor > 0 {
                let contribution = SavingGoalContribution(
                    goalID: goal.id,
                    amountMinor: initialSavedMinor,
                    note: "初始存入",
                    createdAt: effectiveNow
                )
                try contribution.insert(db)
            }
            return goal
        }
    }

    @discardableResult
    public func updateGoal(
        id: UUID,
        title: String,
        targetMinor: Int64,
        icon: String,
        colorToken: String,
        deadlineAt: Int64?,
        note: String?,
        nowMs: Int64? = nil
    ) throws -> SavingGoal {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SavingGoalRepositoryError.invalidTitle
        }
        guard targetMinor > 0 else {
            throw SavingGoalRepositoryError.invalidAmount
        }
        let effectiveNow = nowMs ?? currentTimestampMs()
        let cleanedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNote = (cleanedNote?.isEmpty == false) ? cleanedNote : nil

        return try database.writer.write { db in
            guard var goal = try SavingGoal
                .filter(Column("id") == id.uuidString)
                .fetchOne(db) else {
                throw SavingGoalRepositoryError.goalNotFound(id)
            }
            goal.title = trimmed
            goal.targetMinor = targetMinor
            goal.icon = icon
            goal.colorToken = colorToken
            goal.deadlineAt = deadlineAt
            goal.note = normalizedNote
            goal.updatedAt = effectiveNow
            try goal.update(db)
            return goal
        }
    }

    @discardableResult
    public func recordContribution(
        goalID: UUID,
        amountMinor: Int64,
        sourceWishlistItemID: UUID? = nil,
        note: String? = nil,
        nowMs: Int64? = nil
    ) throws -> (goal: SavingGoal, contribution: SavingGoalContribution) {
        guard amountMinor != 0 else {
            throw SavingGoalRepositoryError.invalidAmount
        }
        let effectiveNow = nowMs ?? currentTimestampMs()
        let cleanedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNote = (cleanedNote?.isEmpty == false) ? cleanedNote : nil

        return try database.writer.write { db in
            guard var goal = try SavingGoal
                .filter(Column("id") == goalID.uuidString)
                .fetchOne(db) else {
                throw SavingGoalRepositoryError.goalNotFound(goalID)
            }
            let (nextSaved, overflow) = goal.savedMinor.addingReportingOverflow(amountMinor)
            guard !overflow else {
                throw SavingGoalRepositoryError.invalidAmount
            }
            if nextSaved < 0 {
                throw SavingGoalRepositoryError.insufficientSavedBalance(
                    available: goal.savedMinor,
                    requested: -amountMinor
                )
            }
            goal.savedMinor = nextSaved
            goal.updatedAt = effectiveNow
            try goal.update(db)

            let contribution = SavingGoalContribution(
                goalID: goal.id,
                amountMinor: amountMinor,
                sourceWishlistItemID: sourceWishlistItemID,
                note: normalizedNote,
                createdAt: effectiveNow
            )
            try contribution.insert(db)
            return (goal, contribution)
        }
    }

    @discardableResult
    public func setArchived(id: UUID, isArchived: Bool, nowMs: Int64? = nil) throws -> SavingGoal {
        let effectiveNow = nowMs ?? currentTimestampMs()
        return try database.writer.write { db in
            guard var goal = try SavingGoal
                .filter(Column("id") == id.uuidString)
                .fetchOne(db) else {
                throw SavingGoalRepositoryError.goalNotFound(id)
            }
            goal.isArchived = isArchived
            goal.updatedAt = effectiveNow
            try goal.update(db)
            return goal
        }
    }

    public func deleteGoal(id: UUID) throws {
        try database.writer.write { db in
            try db.execute(
                sql: "DELETE FROM saving_goal_contributions WHERE goal_id = ?",
                arguments: [id.uuidString]
            )
            let deleted = try SavingGoal
                .filter(Column("id") == id.uuidString)
                .deleteAll(db)
            guard deleted > 0 else {
                throw SavingGoalRepositoryError.goalNotFound(id)
            }
        }
    }

    public func listGoals(ledgerID: UUID, includeArchived: Bool = false) throws -> [SavingGoal] {
        try database.reader.read { db in
            var request = SavingGoal.filter(Column("ledger_id") == ledgerID.uuidString)
            if !includeArchived {
                request = request.filter(Column("is_archived") == false)
            }
            return try request
                .order(Column("is_archived").asc, Column("created_at").desc, Column("id").asc)
                .fetchAll(db)
        }
    }

    public func listContributions(goalID: UUID, limit: Int = 50) throws -> [SavingGoalContribution] {
        try database.reader.read { db in
            try SavingGoalContribution
                .filter(Column("goal_id") == goalID.uuidString)
                .order(Column("created_at").desc, Column("id").asc)
                .limit(max(1, limit))
                .fetchAll(db)
        }
    }

    public func summary(ledgerID: UUID) throws -> SavingGoalsSummary {
        let goals = try listGoals(ledgerID: ledgerID, includeArchived: false)
        let completed = goals.filter(\.isCompleted).count
        let totalTarget = goals.reduce(Int64(0)) { $0 + $1.targetMinor }
        let totalSaved = goals.reduce(Int64(0)) { $0 + $1.savedMinor }
        return SavingGoalsSummary(
            activeCount: goals.count,
            completedCount: completed,
            totalTargetMinor: totalTarget,
            totalSavedMinor: totalSaved
        )
    }
}
