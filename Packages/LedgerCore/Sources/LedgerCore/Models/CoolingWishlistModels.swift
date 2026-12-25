import Foundation
import GRDB

public enum CoolingWishlistStatus: String, Codable, Sendable, CaseIterable {
    case cooling
    case avoided
    case purchased
}

/// Strictly device-local private table (`cooling_wishlist_items`); NEVER written to `sync_outbox`.
public struct CoolingWishlistItem: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "cooling_wishlist_items"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var title: String
    public var amountMinor: Int64
    public var currencyCode: String
    public var categoryID: UUID?
    public var note: String?
    public var coolingHours: Int
    public var unlockAt: Int64
    public var status: CoolingWishlistStatus
    public var convertedTransactionID: UUID?
    public var resolvedAt: Int64?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        title: String,
        amountMinor: Int64,
        currencyCode: String = "CNY",
        categoryID: UUID? = nil,
        note: String? = nil,
        coolingHours: Int = 72,
        unlockAt: Int64,
        status: CoolingWishlistStatus = .cooling,
        convertedTransactionID: UUID? = nil,
        resolvedAt: Int64? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.title = title
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.categoryID = categoryID
        self.note = note
        self.coolingHours = coolingHours
        self.unlockAt = unlockAt
        self.status = status
        self.convertedTransactionID = convertedTransactionID
        self.resolvedAt = resolvedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case title
        case amountMinor = "amount_minor"
        case currencyCode = "currency_code"
        case categoryID = "category_id"
        case note
        case coolingHours = "cooling_hours"
        case unlockAt = "unlock_at"
        case status
        case convertedTransactionID = "converted_transaction_id"
        case resolvedAt = "resolved_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct CoolingWishlistSummary: Sendable, Equatable {
    public let coolingCount: Int
    public let readyCount: Int
    public let avoidedCount: Int
    public let avoidedTotalMinor: Int64
    public let purchasedCount: Int

    public init(
        coolingCount: Int = 0,
        readyCount: Int = 0,
        avoidedCount: Int = 0,
        avoidedTotalMinor: Int64 = 0,
        purchasedCount: Int = 0
    ) {
        self.coolingCount = coolingCount
        self.readyCount = readyCount
        self.avoidedCount = avoidedCount
        self.avoidedTotalMinor = avoidedTotalMinor
        self.purchasedCount = purchasedCount
    }
}

public enum CoolingWishlistError: Error, LocalizedError, Sendable, Equatable {
    case emptyTitle
    case invalidAmount
    case itemNotFound(UUID)
    case itemAlreadyResolved(UUID)

    public var errorDescription: String? {
        switch self {
        case .emptyTitle: "请输入想买的商品或事项名称。"
        case .invalidAmount: "预估金额必须大于 0。"
        case .itemNotFound: "心愿记录不存在。"
        case .itemAlreadyResolved: "该心愿已完成处理。"
        }
    }
}
