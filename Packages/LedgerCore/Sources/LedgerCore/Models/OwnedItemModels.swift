import Foundation
import GRDB

public enum OwnedItemCategory: String, Codable, Sendable, CaseIterable {
    case electronics
    case appliance
    case clothing
    case fitness
    case transport
    case membership
    case hobby
    case other

    public var displayName: String {
        switch self {
        case .electronics: "数码电子"
        case .appliance: "家居家电"
        case .clothing: "服饰鞋包"
        case .fitness: "运动健身"
        case .transport: "出行装备"
        case .membership: "年卡 / 会员"
        case .hobby: "兴趣收藏"
        case .other: "其他物品"
        }
    }

    public var systemImage: String {
        switch self {
        case .electronics: "laptopcomputer"
        case .appliance: "washer.fill"
        case .clothing: "tshirt.fill"
        case .fitness: "figure.run"
        case .transport: "bicycle"
        case .membership: "creditcard.and.123"
        case .hobby: "camera.fill"
        case .other: "shippingbox.fill"
        }
    }
}

public enum OwnedItemBillingMode: String, Codable, Sendable, CaseIterable {
    case byDay = "by_day"
    case byUse = "by_use"

    public var displayName: String {
        switch self {
        case .byDay: "按天摊销"
        case .byUse: "按次打卡"
        }
    }
}

public enum OwnedItemStatus: String, Codable, Sendable, CaseIterable {
    case active
    case idle
    case retired
    case sold

    public var displayName: String {
        switch self {
        case .active: "服役中"
        case .idle: "吃灰闲置"
        case .retired: "已退役"
        case .sold: "已二手出掉"
        }
    }
}

public struct OwnedItem: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "owned_items"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var title: String
    public var category: OwnedItemCategory
    public var purchasePriceMinor: Int64
    public var currencyCode: String
    public var purchaseDateMs: Int64
    public var billingMode: OwnedItemBillingMode
    public var useCount: Int
    public var targetUnitCostMinor: Int64?
    public var warrantyEndMs: Int64?
    public var status: OwnedItemStatus
    public var soldPriceMinor: Int64?
    public var soldAtMs: Int64?
    public var linkedTransactionID: UUID?
    public var lastUsedAtMs: Int64
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        title: String,
        category: OwnedItemCategory,
        purchasePriceMinor: Int64,
        currencyCode: String = "CNY",
        purchaseDateMs: Int64,
        billingMode: OwnedItemBillingMode = .byDay,
        useCount: Int = 1,
        targetUnitCostMinor: Int64? = nil,
        warrantyEndMs: Int64? = nil,
        status: OwnedItemStatus = .active,
        soldPriceMinor: Int64? = nil,
        soldAtMs: Int64? = nil,
        linkedTransactionID: UUID? = nil,
        lastUsedAtMs: Int64? = nil,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.title = title
        self.category = category
        self.purchasePriceMinor = purchasePriceMinor
        self.currencyCode = currencyCode
        self.purchaseDateMs = purchaseDateMs
        self.billingMode = billingMode
        self.useCount = max(0, useCount)
        self.targetUnitCostMinor = targetUnitCostMinor
        self.warrantyEndMs = warrantyEndMs
        self.status = status
        self.soldPriceMinor = soldPriceMinor
        self.soldAtMs = soldAtMs
        self.linkedTransactionID = linkedTransactionID
        self.lastUsedAtMs = lastUsedAtMs ?? purchaseDateMs
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case title
        case category
        case purchasePriceMinor = "purchase_price_minor"
        case currencyCode = "currency_code"
        case purchaseDateMs = "purchase_date_ms"
        case billingMode = "billing_mode"
        case useCount = "use_count"
        case targetUnitCostMinor = "target_unit_cost_minor"
        case warrantyEndMs = "warranty_end_ms"
        case status
        case soldPriceMinor = "sold_price_minor"
        case soldAtMs = "sold_at_ms"
        case linkedTransactionID = "linked_transaction_id"
        case lastUsedAtMs = "last_used_at_ms"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct OwnedItemMetrics: Sendable, Equatable, Identifiable {
    public var id: UUID { item.id }
    public let item: OwnedItem
    public let daysOwned: Int
    public let netCostMinor: Int64
    public let unitCostMinor: Int64
    public let daysSinceLastUse: Int
    public let isDusty: Bool
    public let warrantyDaysRemaining: Int?
    public let hasHitTargetCost: Bool

    public init(
        item: OwnedItem,
        daysOwned: Int,
        netCostMinor: Int64,
        unitCostMinor: Int64,
        daysSinceLastUse: Int,
        isDusty: Bool,
        warrantyDaysRemaining: Int?,
        hasHitTargetCost: Bool
    ) {
        self.item = item
        self.daysOwned = daysOwned
        self.netCostMinor = netCostMinor
        self.unitCostMinor = unitCostMinor
        self.daysSinceLastUse = daysSinceLastUse
        self.isDusty = isDusty
        self.warrantyDaysRemaining = warrantyDaysRemaining
        self.hasHitTargetCost = hasHitTargetCost
    }
}

public struct OwnedItemsSummary: Sendable, Equatable {
    public let items: [OwnedItemMetrics]
    public let activeCount: Int
    public let totalPurchaseMinor: Int64
    public let totalNetCostMinor: Int64
    public let totalDailyCostMinor: Int64
    public let dustyCount: Int
    public let expiringWarrantyCount: Int

    public init(
        items: [OwnedItemMetrics],
        activeCount: Int,
        totalPurchaseMinor: Int64,
        totalNetCostMinor: Int64,
        totalDailyCostMinor: Int64,
        dustyCount: Int,
        expiringWarrantyCount: Int
    ) {
        self.items = items
        self.activeCount = activeCount
        self.totalPurchaseMinor = totalPurchaseMinor
        self.totalNetCostMinor = totalNetCostMinor
        self.totalDailyCostMinor = totalDailyCostMinor
        self.dustyCount = dustyCount
        self.expiringWarrantyCount = expiringWarrantyCount
    }
}
