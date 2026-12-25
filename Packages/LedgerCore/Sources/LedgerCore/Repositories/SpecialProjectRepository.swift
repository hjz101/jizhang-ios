import Foundation
import GRDB

public enum SpecialProjectError: Error, LocalizedError, Sendable, Equatable {
    case invalidInput(String)
    case projectNotFound

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let msg): msg
        case .projectNotFound: "未找到对应专项账本。"
        }
    }
}

public struct SpecialProjectRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    @discardableResult
    public func createProject(
        ledgerID: UUID,
        title: String,
        templateKind: ProjectTemplateKind,
        totalBudgetMinor: Int64,
        participantCount: Int = 1,
        currencyCode: String = "CNY",
        customStageNames: [String]? = nil,
        note: String? = nil
    ) throws -> SpecialProject {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw SpecialProjectError.invalidInput("项目名称不能为空。")
        }
        let nowMs = currentTimestampMs()
        let project = SpecialProject(
            ledgerID: ledgerID,
            title: cleanTitle,
            templateKind: templateKind,
            totalBudgetMinor: max(0, totalBudgetMinor),
            participantCount: max(1, participantCount),
            currencyCode: currencyCode,
            startDateMs: nowMs,
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: nowMs,
            updatedAt: nowMs
        )
        let stageNames = (customStageNames?.isEmpty == false ? customStageNames! : templateKind.defaultStageNames)
        let equalStageBudget: Int64 = (totalBudgetMinor > 0 && !stageNames.isEmpty)
            ? (totalBudgetMinor / Int64(stageNames.count))
            : 0

        try database.writer.write { db in
            try project.insert(db)
            for (idx, name) in stageNames.enumerated() {
                let stage = ProjectStage(
                    projectID: project.id,
                    name: name,
                    budgetMinor: equalStageBudget,
                    sortOrder: idx
                )
                try stage.insert(db)
            }
        }
        return project
    }

    public func listProjects(ledgerID: UUID) throws -> [ProjectDetailSummary] {
        let projects: [SpecialProject] = try database.reader.read { db in
            try SpecialProject
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .order(Column("is_completed").asc, Column("created_at").desc)
                .fetchAll(db)
        }
        return try projects.map { try projectDetail(projectID: $0.id) }
    }

    public func projectDetail(projectID: UUID) throws -> ProjectDetailSummary {
        try database.reader.read { db in
            guard let project = try SpecialProject.fetchOne(db, key: projectID.uuidString) else {
                throw SpecialProjectError.projectNotFound
            }
            let stages = try ProjectStage
                .filter(Column("project_id") == projectID.uuidString)
                .order(Column("sort_order").asc)
                .fetchAll(db)
            let expenses = try ProjectExpense
                .filter(Column("project_id") == projectID.uuidString)
                .order(Column("occurred_at_ms").desc, Column("created_at").desc)
                .fetchAll(db)

            let totalSpent = expenses.reduce(Int64(0)) { $0 + $1.amountMinor }
            var perPersonDec = Decimal(totalSpent) / Decimal(max(1, project.participantCount))
            var roundedPP = Decimal()
            NSDecimalRound(&roundedPP, &perPersonDec, 0, .plain)
            let perPerson = NSDecimalNumber(decimal: roundedPP).int64Value

            let breakdowns = stages.map { st in
                let stExps = expenses.filter { $0.stageID == st.id }
                let spent = stExps.reduce(Int64(0)) { $0 + $1.amountMinor }
                let ratio: Decimal = totalSpent > 0 ? Decimal(spent) / Decimal(totalSpent) : 0
                let over = st.budgetMinor > 0 && spent > st.budgetMinor
                return ProjectStageBreakdown(
                    stage: st,
                    spentMinor: spent,
                    expenseCount: stExps.count,
                    shareRatio: ratio,
                    isOverBudget: over
                )
            }

            let util: Decimal = project.totalBudgetMinor > 0
                ? Decimal(totalSpent) / Decimal(project.totalBudgetMinor)
                : 0
            return ProjectDetailSummary(
                project: project,
                stages: breakdowns,
                expenses: expenses,
                totalSpentMinor: totalSpent,
                perPersonMinor: perPerson,
                remainingBudgetMinor: project.totalBudgetMinor - totalSpent,
                budgetUtilizationRatio: util
            )
        }
    }

    @discardableResult
    public func addExpense(
        projectID: UUID,
        stageID: UUID?,
        title: String,
        amountMinor: Int64,
        originalAmountMinor: Int64? = nil,
        originalCurrencyCode: String? = nil,
        paidByName: String? = nil,
        occurredAtMs: Int64? = nil,
        note: String? = nil
    ) throws -> ProjectExpense {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, amountMinor > 0 else {
            throw SpecialProjectError.invalidInput("项目消费名称与金额必须有效。")
        }
        let nowMs = currentTimestampMs()
        let exp = ProjectExpense(
            projectID: projectID,
            stageID: stageID,
            title: clean,
            amountMinor: amountMinor,
            originalAmountMinor: originalAmountMinor,
            originalCurrencyCode: originalCurrencyCode,
            paidByName: paidByName?.trimmingCharacters(in: .whitespacesAndNewlines),
            occurredAtMs: occurredAtMs ?? nowMs,
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: nowMs
        )
        try database.writer.write { db in
            try exp.insert(db)
        }
        return exp
    }

    public func toggleCompleted(projectID: UUID, isCompleted: Bool) throws {
        let nowMs = currentTimestampMs()
        try database.writer.write { db in
            guard var project = try SpecialProject.fetchOne(db, key: projectID.uuidString) else {
                throw SpecialProjectError.projectNotFound
            }
            project.isCompleted = isCompleted
            project.endDateMs = isCompleted ? nowMs : nil
            project.updatedAt = nowMs
            try project.update(db)
        }
    }

    public func deleteExpense(id: UUID) throws {
        try database.writer.write { db in
            _ = try ProjectExpense.deleteOne(db, key: id.uuidString)
        }
    }

    public func deleteProject(id: UUID) throws {
        try database.writer.write { db in
            _ = try SpecialProject.deleteOne(db, key: id.uuidString)
        }
    }
}
