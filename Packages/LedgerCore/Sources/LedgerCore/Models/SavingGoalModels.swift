import Foundation
import GRDB

public struct SavingGoal: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "saving_goals"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var title: String
    public var targetMinor: Int64
    public var savedMinor: Int64
    public var currencyCode: String
    public var icon: String
    public var colorToken: String
    public var deadlineAt: Int64?
    public var isArchived: Bool
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        title: String,
        targetMinor: Int64,
        savedMinor: Int64 = 0,
        currencyCode: String = "CNY",
        icon: String = "banknote.fill",
        colorToken: String = "teal",
        deadlineAt: Int64? = nil,
        isArchived: Bool = false,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.title = title
        self.targetMinor = targetMinor
        self.savedMinor = savedMinor
        self.currencyCode = currencyCode
        self.icon = icon
        self.colorToken = colorToken
        self.deadlineAt = deadlineAt
        self.isArchived = isArchived
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var remainingMinor: Int64 {
        max(0, targetMinor - savedMinor)
    }

    public var isCompleted: Bool {
        savedMinor >= targetMinor
    }

    public var progressRatio: Decimal {
        guard targetMinor > 0 else { return 0 }
        return min(Decimal(1), max(Decimal(0), Decimal(savedMinor) / Decimal(targetMinor)))
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case title
        case targetMinor = "target_minor"
        case savedMinor = "saved_minor"
        case currencyCode = "currency_code"
        case icon
        case colorToken = "color_token"
        case deadlineAt = "deadline_at"
        case isArchived = "is_archived"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct SavingGoalContribution: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "saving_goal_contributions"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var goalID: UUID
    public var amountMinor: Int64
    public var sourceWishlistItemID: UUID?
    public var note: String?
    public var createdAt: Int64

    public init(
        id: UUID = UUID(),
        goalID: UUID,
        amountMinor: Int64,
        sourceWishlistItemID: UUID? = nil,
        note: String? = nil,
        createdAt: Int64
    ) {
        self.id = id
        self.goalID = goalID
        self.amountMinor = amountMinor
        self.sourceWishlistItemID = sourceWishlistItemID
        self.note = note
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case goalID = "goal_id"
        case amountMinor = "amount_minor"
        case sourceWishlistItemID = "source_wishlist_item_id"
        case note
        case createdAt = "created_at"
    }
}

public struct SavingGoalsSummary: Sendable, Equatable {
    public let activeCount: Int
    public let completedCount: Int
    public let totalTargetMinor: Int64
    public let totalSavedMinor: Int64

    public init(
        activeCount: Int,
        completedCount: Int,
        totalTargetMinor: Int64,
        totalSavedMinor: Int64
    ) {
        self.activeCount = activeCount
        self.completedCount = completedCount
        self.totalTargetMinor = totalTargetMinor
        self.totalSavedMinor = totalSavedMinor
    }

    public var totalRemainingMinor: Int64 {
        max(0, totalTargetMinor - totalSavedMinor)
    }

    public var overallProgressRatio: Decimal {
        guard totalTargetMinor > 0 else { return 0 }
        return min(Decimal(1), max(Decimal(0), Decimal(totalSavedMinor) / Decimal(totalTargetMinor)))
    }
}

public enum SavingGoalRepositoryError: Error, Sendable, Equatable {
    case invalidTitle
    case invalidAmount
    case goalNotFound(UUID)
    case insufficientSavedBalance(available: Int64, requested: Int64)
}
