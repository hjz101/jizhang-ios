import Foundation
import Testing
@testable import LedgerCore

@Suite("M1 Owned Items Lifecycle & Cost-Per-Day/Use Tests")
struct OwnedItemsTests {
    @Test("OwnedItemRepository computes daily cost, per-use cost, dusty warning, target hit, and resale net cost")
    func lifecycleMetricsAndResale() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let repo = OwnedItemRepository(database: db)

        let dayMs: Int64 = 86_400_000
        let nowMs: Int64 = 1_760_000_000_000

        // Item 1: Laptop bought 99 days ago (100 days owned) for 10,000 CNY, target 120 CNY/day -> 100 CNY/day (target hit!)
        let laptop = try repo.createItem(
            ledgerID: boot.ledgerID,
            title: "MacBook Pro",
            category: .electronics,
            purchasePriceMinor: 1_000_000,
            purchaseDateMs: nowMs - 99 * dayMs,
            billingMode: .byDay,
            targetUnitCostMinor: 12_000,
            warrantyEndMs: nowMs + 15 * dayMs
        )

        // Item 2: Coffee machine by-use, bought for 3,000 CNY, used 10 times -> 300 CNY/use
        let coffee = try repo.createItem(
            ledgerID: boot.ledgerID,
            title: "咖啡机",
            category: .appliance,
            purchasePriceMinor: 300_000,
            purchaseDateMs: nowMs - 50 * dayMs,
            billingMode: .byUse,
            useCount: 1
        )
        _ = try repo.logUsage(itemID: coffee.id, delta: 9, atMs: nowMs - 40 * dayMs) // 40 days unused -> dusty!

        let summary = try repo.summary(ledgerID: boot.ledgerID, referenceMs: nowMs)
        #expect(summary.activeCount == 2)
        #expect(summary.expiringWarrantyCount == 1)
        #expect(summary.dustyCount == 1)

        let laptopM = try #require(summary.items.first { $0.item.id == laptop.id })
        #expect(laptopM.daysOwned == 100)
        #expect(laptopM.unitCostMinor == 10_000) // ¥100.00/day
        #expect(laptopM.hasHitTargetCost == true)

        let coffeeM = try #require(summary.items.first { $0.item.id == coffee.id })
        #expect(coffeeM.unitCostMinor == 30_000) // ¥300.00/use
        #expect(coffeeM.isDusty == true)

        // Sell laptop for 6,000 CNY -> net cost drops to 4,000 CNY, 100 days -> ¥40/day
        let sold = try repo.updateStatus(itemID: laptop.id, status: .sold, soldPriceMinor: 600_000, soldAtMs: nowMs)
        let soldM = OwnedItemRepository.computeMetrics(for: sold, referenceMs: nowMs)
        #expect(soldM.netCostMinor == 400_000)
        #expect(soldM.unitCostMinor == 4_000)
    }
}
