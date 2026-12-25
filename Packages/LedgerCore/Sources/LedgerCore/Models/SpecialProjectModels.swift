import Foundation
import GRDB

public enum ProjectTemplateKind: String, Codable, Sendable, CaseIterable {
    case travel
    case renovation
    case wedding
    case pet
    case moving
    case custom

    public var displayName: String {
        switch self {
        case .travel: "旅行专项"
        case .renovation: "装修专项"
        case .wedding: "婚礼筹备"
        case .pet: "养宠专项"
        case .moving: "租房 / 搬家"
        case .custom: "自定义项目"
        }
    }

    public var systemImage: String {
        switch self {
        case .travel: "airplane.circle.fill"
        case .renovation: "hammer.circle.fill"
        case .wedding: "heart.circle.fill"
        case .pet: "pawprint.circle.fill"
        case .moving: "truck.box.fill"
        case .custom: "folder.circle.fill"
        }
    }

    public var defaultStageNames: [String] {
        switch self {
        case .travel: ["机票交通", "酒店住宿", "餐饮美食", "门票玩乐", "购物伴手礼"]
        case .renovation: ["设计拆改", "水电隐蔽", "泥瓦木油", "定制柜/门窗", "软装家具", "全屋家电"]
        case .wedding: ["婚宴酒席", "婚庆摄影", "婚纱钻戒", "喜糖伴手礼", "蜜月筹备"]
        case .pet: ["主粮零食", "医疗体检", "玩具日用", "洗护寄养"]
        case .moving: ["押金中介", "搬家物流", "添置家具", "保洁日用"]
        case .custom: ["筹备阶段", "核心支出", "收尾杂项"]
        }
    }
}

public struct SpecialProject: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "special_projects"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var title: String
    public var templateKind: ProjectTemplateKind
    public var totalBudgetMinor: Int64
    public var participantCount: Int
    public var currencyCode: String
    public var startDateMs: Int64
    public var endDateMs: Int64?
    public var isCompleted: Bool
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        title: String,
        templateKind: ProjectTemplateKind,
        totalBudgetMinor: Int64,
        participantCount: Int = 1,
        currencyCode: String = "CNY",
        startDateMs: Int64,
        endDateMs: Int64? = nil,
        isCompleted: Bool = false,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.title = title
        self.templateKind = templateKind
        self.totalBudgetMinor = max(0, totalBudgetMinor)
        self.participantCount = max(1, participantCount)
        self.currencyCode = currencyCode
        self.startDateMs = startDateMs
        self.endDateMs = endDateMs
        self.isCompleted = isCompleted
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case title
        case templateKind = "template_kind"
        case totalBudgetMinor = "total_budget_minor"
        case participantCount = "participant_count"
        case currencyCode = "currency_code"
        case startDateMs = "start_date_ms"
        case endDateMs = "end_date_ms"
        case isCompleted = "is_completed"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct ProjectStage: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "project_stages"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var projectID: UUID
    public var name: String
    public var budgetMinor: Int64
    public var sortOrder: Int

    public init(
        id: UUID = UUID(),
        projectID: UUID,
        name: String,
        budgetMinor: Int64 = 0,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.projectID = projectID
        self.name = name
        self.budgetMinor = max(0, budgetMinor)
        self.sortOrder = sortOrder
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case projectID = "project_id"
        case name
        case budgetMinor = "budget_minor"
        case sortOrder = "sort_order"
    }
}

public struct ProjectExpense: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "project_expenses"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var projectID: UUID
    public var stageID: UUID?
    public var title: String
    public var amountMinor: Int64
    public var originalAmountMinor: Int64?
    public var originalCurrencyCode: String?
    public var paidByName: String?
    public var occurredAtMs: Int64
    public var note: String?
    public var createdAt: Int64

    public init(
        id: UUID = UUID(),
        projectID: UUID,
        stageID: UUID? = nil,
        title: String,
        amountMinor: Int64,
        originalAmountMinor: Int64? = nil,
        originalCurrencyCode: String? = nil,
        paidByName: String? = nil,
        occurredAtMs: Int64,
        note: String? = nil,
        createdAt: Int64
    ) {
        self.id = id
        self.projectID = projectID
        self.stageID = stageID
        self.title = title
        self.amountMinor = amountMinor
        self.originalAmountMinor = originalAmountMinor
        self.originalCurrencyCode = originalCurrencyCode
        self.paidByName = paidByName
        self.occurredAtMs = occurredAtMs
        self.note = note
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case projectID = "project_id"
        case stageID = "stage_id"
        case title
        case amountMinor = "amount_minor"
        case originalAmountMinor = "original_amount_minor"
        case originalCurrencyCode = "original_currency_code"
        case paidByName = "paid_by_name"
        case occurredAtMs = "occurred_at_ms"
        case note
        case createdAt = "created_at"
    }
}

public struct ProjectStageBreakdown: Sendable, Equatable, Identifiable {
    public var id: UUID { stage.id }
    public let stage: ProjectStage
    public let spentMinor: Int64
    public let expenseCount: Int
    public let shareRatio: Decimal
    public let isOverBudget: Bool

    public init(stage: ProjectStage, spentMinor: Int64, expenseCount: Int, shareRatio: Decimal, isOverBudget: Bool) {
        self.stage = stage
        self.spentMinor = spentMinor
        self.expenseCount = expenseCount
        self.shareRatio = shareRatio
        self.isOverBudget = isOverBudget
    }
}

public struct ProjectDetailSummary: Sendable, Equatable, Identifiable {
    public var id: UUID { project.id }
    public let project: SpecialProject
    public let stages: [ProjectStageBreakdown]
    public let expenses: [ProjectExpense]
    public let totalSpentMinor: Int64
    public let perPersonMinor: Int64
    public let remainingBudgetMinor: Int64
    public let budgetUtilizationRatio: Decimal

    public init(
        project: SpecialProject,
        stages: [ProjectStageBreakdown],
        expenses: [ProjectExpense],
        totalSpentMinor: Int64,
        perPersonMinor: Int64,
        remainingBudgetMinor: Int64,
        budgetUtilizationRatio: Decimal
    ) {
        self.project = project
        self.stages = stages
        self.expenses = expenses
        self.totalSpentMinor = totalSpentMinor
        self.perPersonMinor = perPersonMinor
        self.remainingBudgetMinor = remainingBudgetMinor
        self.budgetUtilizationRatio = budgetUtilizationRatio
    }
}
