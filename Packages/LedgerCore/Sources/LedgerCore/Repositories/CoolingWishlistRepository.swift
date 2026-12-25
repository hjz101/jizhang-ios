import Foundation
import GRDB

public struct CoolingWishlistRepository: Sendable {
    private let database: DatabaseManager
    private let transactionRepository: TransactionRepository

    public init(database: DatabaseManager) {
        self.database = database
        self.transactionRepository = TransactionRepository(database: database)
    }

    @discardableResult
    public func addItem(
        ledgerID: UUID,
        title: String,
        amountMinor: Int64,
        currencyCode: String = "CNY",
        categoryID: UUID? = nil,
        note: String? = nil,
        coolingHours: Int = 72,
        nowMs: Int64? = nil
    ) throws -> CoolingWishlistItem {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw CoolingWishlistError.emptyTitle
        }
        guard amountMinor > 0 else {
            throw CoolingWishlistError.invalidAmount
        }
        let clampedHours = min(max(coolingHours, 1), 720)
        let resolvedNow = nowMs ?? currentTimestampMs()
        let unlockAt = resolvedNow + Int64(clampedHours) * 60 * 60 * 1000
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = (trimmedNote?.isEmpty == false) ? trimmedNote : nil

        return try database.writer.write { db in
            let item = CoolingWishlistItem(
                ledgerID: ledgerID,
                title: trimmedTitle,
                amountMinor: amountMinor,
                currencyCode: currencyCode,
                categoryID: categoryID,
                note: cleanNote,
                coolingHours: clampedHours,
                unlockAt: unlockAt,
                status: .cooling,
                convertedTransactionID: nil,
                resolvedAt: nil,
                createdAt: resolvedNow,
                updatedAt: resolvedNow
            )
            try item.insert(db)
            return item
        }
    }

    public func listItems(
        ledgerID: UUID,
        status: CoolingWishlistStatus? = nil
    ) throws -> [CoolingWishlistItem] {
        try database.reader.read { db in
            var query = CoolingWishlistItem.filter(Column("ledger_id") == ledgerID.uuidString)
            if let status {
                query = query.filter(Column("status") == status.rawValue)
            }
            return try query
                .order(Column("unlock_at").asc, Column("created_at").desc)
                .fetchAll(db)
        }
    }

    @discardableResult
    public func markAvoided(id: UUID, nowMs: Int64? = nil) throws -> CoolingWishlistItem {
        let resolvedNow = nowMs ?? currentTimestampMs()
        return try database.writer.write { db in
            guard var item = try CoolingWishlistItem
                .filter(Column("id") == id.uuidString)
                .fetchOne(db) else {
                throw CoolingWishlistError.itemNotFound(id)
            }
            guard item.status == .cooling else {
                throw CoolingWishlistError.itemAlreadyResolved(id)
            }
            item.status = .avoided
            item.resolvedAt = resolvedNow
            item.updatedAt = resolvedNow
            try item.update(db)
            return item
        }
    }

    /// Atomically creates a real expense transaction (which emits `.transaction` outbox)
    /// and marks the local wishlist item `.purchased` (which stays local-only).
    @discardableResult
    public func convertToExpense(
        id: UUID,
        accountID: UUID,
        categoryID: UUID? = nil,
        spendIntent: SpendIntent? = .joy,
        actorID: UUID,
        occurredAtMs: Int64? = nil
    ) throws -> (item: CoolingWishlistItem, transaction: TransactionDetail) {
        let resolvedNow = occurredAtMs ?? currentTimestampMs()
        return try database.writer.write { db in
            guard var item = try CoolingWishlistItem
                .filter(Column("id") == id.uuidString)
                .fetchOne(db) else {
                throw CoolingWishlistError.itemNotFound(id)
            }
            guard item.status == .cooling else {
                throw CoolingWishlistError.itemAlreadyResolved(id)
            }

            let detail = try transactionRepository.createExpense(
                in: db,
                CreateExpenseInput(
                    ledgerID: item.ledgerID,
                    accountID: accountID,
                    categoryID: categoryID ?? item.categoryID,
                    amountMinor: item.amountMinor,
                    occurredAtMs: resolvedNow,
                    merchant: item.title,
                    note: item.note ?? "来自 72h 冷静心愿单",
                    spendIntent: spendIntent,
                    actorID: actorID
                )
            )

            item.status = .purchased
            item.convertedTransactionID = detail.id
            item.resolvedAt = resolvedNow
            item.updatedAt = resolvedNow
            try item.update(db)
            return (item, detail)
        }
    }

    public func deleteItem(id: UUID) throws {
        try database.writer.write { db in
            _ = try CoolingWishlistItem
                .filter(Column("id") == id.uuidString)
                .deleteAll(db)
        }
    }

    public func summary(
        ledgerID: UUID,
        asOfMs: Int64? = nil
    ) throws -> CoolingWishlistSummary {
        let resolvedNow = asOfMs ?? currentTimestampMs()
        return try database.reader.read { db in
            let items = try CoolingWishlistItem
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .fetchAll(db)

            var coolingCount = 0
            var readyCount = 0
            var avoidedCount = 0
            var avoidedTotalMinor: Int64 = 0
            var purchasedCount = 0

            for item in items {
                switch item.status {
                case .cooling:
                    coolingCount += 1
                    if item.unlockAt <= resolvedNow {
                        readyCount += 1
                    }
                case .avoided:
                    avoidedCount += 1
                    avoidedTotalMinor += item.amountMinor
                case .purchased:
                    purchasedCount += 1
                }
            }

            return CoolingWishlistSummary(
                coolingCount: coolingCount,
                readyCount: readyCount,
                avoidedCount: avoidedCount,
                avoidedTotalMinor: avoidedTotalMinor,
                purchasedCount: purchasedCount
            )
        }
    }
}
