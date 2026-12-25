import Foundation
import GRDB

/// Device-local installment and loan tracker. Intentionally NEVER written to `sync_outbox`.
public struct InstallmentPlanRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    @discardableResult
    public func createPlan(
        ledgerID: UUID,
        title: String,
        kind: InstallmentPlanKind,
        totalPrincipalMinor: Int64,
        totalPeriods: Int,
        paidPeriods: Int = 0,
        perPeriodMinor: Int64,
        feePerPeriodMinor: Int64 = 0,
        currencyCode: String = "CNY",
        accountID: UUID? = nil,
        categoryID: UUID? = nil,
        dueDay: Int = 15,
        startYearMonth: String,
        note: String? = nil,
        nowMs: Int64? = nil
    ) throws -> InstallmentPlan {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw InstallmentPlanError.invalidTitle }
        guard totalPrincipalMinor > 0, perPeriodMinor > 0, feePerPeriodMinor >= 0 else {
            throw InstallmentPlanError.invalidAmount
        }
        guard (1...600).contains(totalPeriods), paidPeriods >= 0, paidPeriods <= totalPeriods else {
            throw InstallmentPlanError.invalidPeriods
        }
        let clampedDay = min(max(dueDay, 1), 28)
        let effectiveNow = nowMs ?? currentTimestampMs()
        let cleanedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNote = (cleanedNote?.isEmpty == false) ? cleanedNote : nil

        return try database.writer.write { db in
            let plan = InstallmentPlan(
                ledgerID: ledgerID,
                title: trimmed,
                kind: kind,
                totalPrincipalMinor: totalPrincipalMinor,
                totalPeriods: totalPeriods,
                paidPeriods: paidPeriods,
                perPeriodMinor: perPeriodMinor,
                feePerPeriodMinor: feePerPeriodMinor,
                currencyCode: currencyCode,
                accountID: accountID,
                categoryID: categoryID,
                dueDay: clampedDay,
                startYearMonth: startYearMonth,
                isArchived: false,
                note: normalizedNote,
                createdAt: effectiveNow,
                updatedAt: effectiveNow
            )
            try plan.insert(db)
            return plan
        }
    }

    @discardableResult
    public func updatePlan(
        id: UUID,
        title: String,
        kind: InstallmentPlanKind,
        totalPrincipalMinor: Int64,
        totalPeriods: Int,
        paidPeriods: Int,
        perPeriodMinor: Int64,
        feePerPeriodMinor: Int64,
        accountID: UUID?,
        categoryID: UUID?,
        dueDay: Int,
        note: String?,
        nowMs: Int64? = nil
    ) throws -> InstallmentPlan {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw InstallmentPlanError.invalidTitle }
        guard totalPrincipalMinor > 0, perPeriodMinor > 0, feePerPeriodMinor >= 0 else {
            throw InstallmentPlanError.invalidAmount
        }
        guard (1...600).contains(totalPeriods), paidPeriods >= 0, paidPeriods <= totalPeriods else {
            throw InstallmentPlanError.invalidPeriods
        }
        let effectiveNow = nowMs ?? currentTimestampMs()
        let cleanedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNote = (cleanedNote?.isEmpty == false) ? cleanedNote : nil

        return try database.writer.write { db in
            guard var plan = try InstallmentPlan.filter(Column("id") == id.uuidString).fetchOne(db) else {
                throw InstallmentPlanError.planNotFound(id)
            }
            plan.title = trimmed
            plan.kind = kind
            plan.totalPrincipalMinor = totalPrincipalMinor
            plan.totalPeriods = totalPeriods
            plan.paidPeriods = paidPeriods
            plan.perPeriodMinor = perPeriodMinor
            plan.feePerPeriodMinor = feePerPeriodMinor
            plan.accountID = accountID
            plan.categoryID = categoryID
            plan.dueDay = min(max(dueDay, 1), 28)
            plan.note = normalizedNote
            plan.updatedAt = effectiveNow
            try plan.update(db)
            return plan
        }
    }

    @discardableResult
    public func recordNextPeriodPayment(
        planID: UUID,
        accountID: UUID?,
        actorID: UUID,
        alsoCreateTransaction: Bool = true,
        occurredAtMs: Int64? = nil
    ) throws -> (plan: InstallmentPlan, transaction: Transaction?) {
        let txRepo = TransactionRepository(database: database)
        let effectiveNow = occurredAtMs ?? currentTimestampMs()

        return try database.writer.write { db in
            guard var plan = try InstallmentPlan.filter(Column("id") == planID.uuidString).fetchOne(db) else {
                throw InstallmentPlanError.planNotFound(planID)
            }
            guard plan.paidPeriods < plan.totalPeriods else {
                throw InstallmentPlanError.alreadyCompleted
            }

            let nextPeriodIndex = plan.paidPeriods + 1
            var createdTx: Transaction?

            if alsoCreateTransaction {
                guard let resolvedAccountID = accountID ?? plan.accountID else {
                    throw InstallmentPlanError.accountRequiredForTransaction
                }
                let periodLabel = "第 \(nextPeriodIndex)/\(plan.totalPeriods) 期"
                let noteText = [periodLabel, plan.note].compactMap { $0 }.joined(separator: " · ")

                if plan.kind.isDebtOutflow {
                    let detail = try txRepo.createExpense(
                        in: db,
                        CreateExpenseInput(
                            ledgerID: plan.ledgerID,
                            accountID: resolvedAccountID,
                            categoryID: plan.categoryID,
                            amountMinor: plan.monthlyPaymentMinor,
                            occurredAtMs: effectiveNow,
                            merchant: plan.title,
                            note: noteText,
                            spendIntent: .essential,
                            actorID: actorID
                        )
                    )
                    createdTx = detail.transaction
                } else {
                    createdTx = try txRepo.createIncome(
                        in: db,
                        CreateIncomeInput(
                            ledgerID: plan.ledgerID,
                            accountID: resolvedAccountID,
                            categoryID: plan.categoryID,
                            amountMinor: plan.monthlyPaymentMinor,
                            occurredAtMs: effectiveNow,
                            merchant: plan.title,
                            note: "收回借款 \(noteText)",
                            actorID: actorID
                        )
                    )
                }
            }

            plan.paidPeriods = nextPeriodIndex
            plan.updatedAt = currentTimestampMs()
            try plan.update(db)
            return (plan, createdTx)
        }
    }

    @discardableResult
    public func setArchived(id: UUID, isArchived: Bool, nowMs: Int64? = nil) throws -> InstallmentPlan {
        let effectiveNow = nowMs ?? currentTimestampMs()
        return try database.writer.write { db in
            guard var plan = try InstallmentPlan.filter(Column("id") == id.uuidString).fetchOne(db) else {
                throw InstallmentPlanError.planNotFound(id)
            }
            plan.isArchived = isArchived
            plan.updatedAt = effectiveNow
            try plan.update(db)
            return plan
        }
    }

    public func deletePlan(id: UUID) throws {
        try database.writer.write { db in
            let deleted = try InstallmentPlan.filter(Column("id") == id.uuidString).deleteAll(db)
            guard deleted > 0 else {
                throw InstallmentPlanError.planNotFound(id)
            }
        }
    }

    public func listPlans(ledgerID: UUID, includeArchived: Bool = false) throws -> [InstallmentPlan] {
        try database.reader.read { db in
            var request = InstallmentPlan.filter(Column("ledger_id") == ledgerID.uuidString)
            if !includeArchived {
                request = request.filter(Column("is_archived") == false)
            }
            return try request
                .order(Column("is_archived").asc, Column("created_at").desc, Column("id").asc)
                .fetchAll(db)
        }
    }

    public func summary(ledgerID: UUID) throws -> InstallmentSummary {
        let plans = try listPlans(ledgerID: ledgerID, includeArchived: false).filter { !$0.isCompleted }
        let monthlyLocked = plans.filter(\.kind.isDebtOutflow).reduce(Int64(0)) { $0 + $1.monthlyPaymentMinor }
        let remainingDebt = plans.filter(\.kind.isDebtOutflow).reduce(Int64(0)) { $0 + $1.remainingTotalMinor }
        let remainingLent = plans.filter { !$0.kind.isDebtOutflow }.reduce(Int64(0)) { $0 + $1.remainingTotalMinor }
        return InstallmentSummary(
            activePlanCount: plans.count,
            monthlyLockedOutflowMinor: monthlyLocked,
            totalRemainingDebtMinor: remainingDebt,
            totalRemainingLentMinor: remainingLent
        )
    }
}
