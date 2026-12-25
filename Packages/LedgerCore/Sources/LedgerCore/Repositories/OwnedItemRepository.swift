import Foundation
import GRDB

public enum OwnedItemError: Error, LocalizedError, Sendable, Equatable {
    case invalidInput(String)
    case itemNotFound

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let msg): msg
        case .itemNotFound: "未找到对应物品记录。"
        }
    }
}

/// Strictly local-only lifecycle & cost-per-day/use repository.
public struct OwnedItemRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    @discardableResult
    public func createItem(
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
        linkedTransactionID: UUID? = nil,
        note: String? = nil
    ) throws -> OwnedItem {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw OwnedItemError.invalidInput("物品名称不能为空。")
        }
        guard purchasePriceMinor > 0 else {
            throw OwnedItemError.invalidInput("购入价格必须大于 0。")
        }
        let nowMs = currentTimestampMs()
        let item = OwnedItem(
            ledgerID: ledgerID,
            title: cleanTitle,
            category: category,
            purchasePriceMinor: purchasePriceMinor,
            currencyCode: currencyCode,
            purchaseDateMs: purchaseDateMs,
            billingMode: billingMode,
            useCount: max(billingMode == .byUse ? 1 : 0, useCount),
            targetUnitCostMinor: targetUnitCostMinor,
            warrantyEndMs: warrantyEndMs,
            linkedTransactionID: linkedTransactionID,
            lastUsedAtMs: max(purchaseDateMs, nowMs),
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: nowMs,
            updatedAt: nowMs
        )
        try database.writer.write { db in
            try item.insert(db)
        }
        return item
    }

    public func listItems(ledgerID: UUID, includeInactive: Bool = true) throws -> [OwnedItem] {
        try database.reader.read { db in
            var req = OwnedItem.filter(Column("ledger_id") == ledgerID.uuidString)
            if !includeInactive {
                req = req.filter(Column("status") == OwnedItemStatus.active.rawValue)
            }
            return try req.order(Column("purchase_date_ms").desc, Column("created_at").desc).fetchAll(db)
        }
    }

    @discardableResult
    public func logUsage(itemID: UUID, delta: Int = 1, atMs: Int64? = nil) throws -> OwnedItem {
        let nowMs = atMs ?? currentTimestampMs()
        return try database.writer.write { db in
            guard var item = try OwnedItem.fetchOne(db, key: itemID.uuidString) else {
                throw OwnedItemError.itemNotFound
            }
            item.useCount = max(0, item.useCount + delta)
            item.lastUsedAtMs = nowMs
            if item.status == .idle {
                item.status = .active
            }
            item.updatedAt = nowMs
            try item.update(db)
            return item
        }
    }

    @discardableResult
    public func updateStatus(
        itemID: UUID,
        status: OwnedItemStatus,
        soldPriceMinor: Int64? = nil,
        soldAtMs: Int64? = nil
    ) throws -> OwnedItem {
        let nowMs = currentTimestampMs()
        return try database.writer.write { db in
            guard var item = try OwnedItem.fetchOne(db, key: itemID.uuidString) else {
                throw OwnedItemError.itemNotFound
            }
            item.status = status
            if status == .sold {
                let resolvedSold = max(0, soldPriceMinor ?? 0)
                item.soldPriceMinor = resolvedSold
                item.soldAtMs = soldAtMs ?? nowMs
            }
            item.updatedAt = nowMs
            try item.update(db)
            return item
        }
    }

    public func deleteItem(id: UUID) throws {
        try database.writer.write { db in
            _ = try OwnedItem.deleteOne(db, key: id.uuidString)
        }
    }

    public func summary(ledgerID: UUID, referenceMs: Int64? = nil) throws -> OwnedItemsSummary {
        let nowMs = referenceMs ?? currentTimestampMs()
        let items = try listItems(ledgerID: ledgerID, includeInactive: true)
        var metricsList: [OwnedItemMetrics] = []
        var activeCount = 0
        var totalPurchase: Int64 = 0
        var totalNet: Int64 = 0
        var totalDaily: Int64 = 0
        var dustyCount = 0
        var expiringWarrantyCount = 0

        for item in items {
            let m = Self.computeMetrics(for: item, referenceMs: nowMs)
            metricsList.append(m)
            totalPurchase += item.purchasePriceMinor
            totalNet += m.netCostMinor
            if item.status == .active {
                activeCount += 1
                totalDaily += m.unitCostMinor
            }
            if m.isDusty { dustyCount += 1 }
            if let days = m.warrantyDaysRemaining, (0...30).contains(days) {
                expiringWarrantyCount += 1
            }
        }

        return OwnedItemsSummary(
            items: metricsList,
            activeCount: activeCount,
            totalPurchaseMinor: totalPurchase,
            totalNetCostMinor: totalNet,
            totalDailyCostMinor: totalDaily,
            dustyCount: dustyCount,
            expiringWarrantyCount: expiringWarrantyCount
        )
    }

    public static func computeMetrics(for item: OwnedItem, referenceMs: Int64) -> OwnedItemMetrics {
        let endMs = (item.status == .sold ? item.soldAtMs : nil) ?? referenceMs
        let elapsedMs = max(0, endMs - item.purchaseDateMs)
        let daysOwned = max(1, Int(elapsedMs / 86_400_000) + 1)
        let netCost = max(0, item.purchasePriceMinor - (item.soldPriceMinor ?? 0))

        let denominator: Int = item.billingMode == .byUse ? max(1, item.useCount) : daysOwned
        var unitDec = Decimal(netCost) / Decimal(denominator)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &unitDec, 0, .plain)
        let unitCost = NSDecimalNumber(decimal: rounded).int64Value

        let daysSinceUse = max(0, Int(max(0, referenceMs - item.lastUsedAtMs) / 86_400_000))
        let isDusty = item.status == .idle || (item.status == .active && item.billingMode == .byUse && daysSinceUse >= 30)

        let warrantyDays: Int? = item.warrantyEndMs.map { end in
            Int((end - referenceMs) / 86_400_000)
        }
        let hitTarget: Bool = {
            guard let target = item.targetUnitCostMinor, target > 0 else { return false }
            return unitCost <= target
        }()

        return OwnedItemMetrics(
            item: item,
            daysOwned: daysOwned,
            netCostMinor: netCost,
            unitCostMinor: unitCost,
            daysSinceLastUse: daysSinceUse,
            isDusty: isDusty,
            warrantyDaysRemaining: warrantyDays,
            hasHitTargetCost: hitTarget
        )
    }
}
