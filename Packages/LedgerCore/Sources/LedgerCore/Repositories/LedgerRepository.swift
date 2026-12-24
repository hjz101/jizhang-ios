import Foundation
import GRDB

public enum LedgerRepositoryError: Error, Sendable, Equatable {
    case invalidName
    case invalidCurrencyCode
    case ledgerNotFound(UUID)
    case categoryNotFound(UUID)
    case crossLedgerCategoryReference(categoryID: UUID, expectedLedgerID: UUID)
    case categoryDirectionMismatch(categoryID: UUID, expected: CategoryDirection)
    case invalidCategoryHierarchy
    case cannotDeleteSystemCategory
    case cannotDeleteCategoryWithChildren
}

public struct LedgerRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    public func listLedgers() throws -> [Ledger] {
        try database.reader.read { db in
            try Ledger
                .filter(Column("deleted_at") == nil)
                .order(Column("created_at").asc, Column("id").asc)
                .fetchAll(db)
        }
    }

    /// Creates a ledger with its owner member row, isolated system receivable account,
    /// and default Chinese categories atomically.
    public func createLedger(
        name: String,
        kind: LedgerKind,
        currencyCode: String = "CNY",
        ownerID: UUID
    ) throws -> Ledger {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw LedgerRepositoryError.invalidName
        }
        guard let normalizedCurrency = normalizeCurrencyCode(currencyCode) else {
            throw LedgerRepositoryError.invalidCurrencyCode
        }

        return try database.writer.write { db in
            let nowMs = currentTimestampMs()
            let ledger = Ledger(
                name: trimmedName,
                icon: kind == .personal ? "book.closed.fill" : "person.2.fill",
                currencyCode: normalizedCurrency,
                kind: kind,
                ownerID: ownerID,
                createdBy: ownerID,
                updatedBy: ownerID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try ledger.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .ledger,
                entityID: ledger.id,
                ledgerID: ledger.id,
                operation: .insert,
                payloadJSON: encodeSyncPayload(ledger),
                nowMs: nowMs
            )

            let member = LedgerMember(
                ledgerID: ledger.id,
                memberID: ownerID,
                displayName: "我",
                role: .owner,
                joinedAt: nowMs,
                createdBy: ownerID,
                updatedBy: ownerID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try member.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .ledgerMember,
                entityID: member.id,
                ledgerID: ledger.id,
                operation: .insert,
                payloadJSON: encodeSyncPayload(member),
                nowMs: nowMs
            )

            let receivable = Account(
                ledgerID: ledger.id,
                name: "待报销/应收",
                type: .receivable,
                currencyCode: normalizedCurrency,
                initialBalanceMinor: 0,
                includeInNetWorth: true,
                icon: "arrow.trianglehead.2.clockwise.rotate.90",
                isSystem: true,
                isArchived: false,
                sortOrder: 999,
                createdBy: ownerID,
                updatedBy: ownerID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try receivable.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .account,
                entityID: receivable.id,
                ledgerID: ledger.id,
                operation: .insert,
                payloadJSON: encodeSyncPayload(receivable),
                nowMs: nowMs
            )

            try DatabaseManager.seedDefaultCategories(
                in: db,
                ledgerID: ledger.id,
                actorID: ownerID,
                nowMs: nowMs
            )

            return ledger
        }
    }

    public func listCategories(
        ledgerID: UUID,
        direction: CategoryDirection? = nil,
        includeDeleted: Bool = false
    ) throws -> [Category] {
        try database.reader.read { db in
            var request = Category.filter(Column("ledger_id") == ledgerID.uuidString)
            if !includeDeleted {
                request = request.filter(Column("deleted_at") == nil)
            }
            if let direction {
                request = request.filter(Column("direction") == direction.rawValue)
            }
            return try request
                .order(Column("sort_order").asc, Column("id").asc)
                .fetchAll(db)
        }
    }

    public func renameLedger(id: UUID, name: String, actorID: UUID) throws -> Ledger {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw LedgerRepositoryError.invalidName
        }

        return try database.writer.write { db in
            guard var ledger = try Ledger
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw LedgerRepositoryError.ledgerNotFound(id)
            }
            let nowMs = currentTimestampMs()
            ledger.name = trimmedName
            ledger.updatedBy = actorID
            ledger.updatedAt = nowMs
            ledger.syncVersion += 1
            try ledger.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .ledger,
                entityID: ledger.id,
                ledgerID: ledger.id,
                operation: .update,
                payloadJSON: encodeSyncPayload(ledger),
                nowMs: nowMs
            )
            return ledger
        }
    }

    public func createCategory(
        ledgerID: UUID,
        parentID: UUID?,
        name: String,
        icon: String,
        colorToken: String,
        direction: CategoryDirection,
        actorID: UUID
    ) throws -> LedgerCore.Category {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw LedgerRepositoryError.invalidName
        }

        return try database.writer.write { db in
            let ledgerExists = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM ledgers WHERE id = ? AND deleted_at IS NULL)",
                arguments: [ledgerID.uuidString]
            ) ?? false
            guard ledgerExists else {
                throw LedgerRepositoryError.ledgerNotFound(ledgerID)
            }

            if let parentID {
                try validateParentCategory(
                    in: db,
                    parentID: parentID,
                    ledgerID: ledgerID,
                    direction: direction,
                    excludingCategoryID: nil
                )
            }

            let maxSort = try Int.fetchOne(
                db,
                sql: """
                SELECT MAX(sort_order) FROM categories
                WHERE ledger_id = ? AND direction = ? AND deleted_at IS NULL
                """,
                arguments: [ledgerID.uuidString, direction.rawValue]
            )
            let nowMs = currentTimestampMs()
            let category = LedgerCore.Category(
                ledgerID: ledgerID,
                parentID: parentID,
                name: trimmedName,
                icon: icon,
                colorToken: colorToken,
                direction: direction,
                sortOrder: (maxSort ?? -1) + 1,
                isSystem: false,
                createdBy: actorID,
                updatedBy: actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try category.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .category,
                entityID: category.id,
                ledgerID: ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(category),
                nowMs: nowMs
            )
            return category
        }
    }

    public func updateCategory(
        id: UUID,
        name: String,
        icon: String,
        colorToken: String,
        parentID: UUID?,
        actorID: UUID
    ) throws -> LedgerCore.Category {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw LedgerRepositoryError.invalidName
        }

        return try database.writer.write { db in
            guard var category = try LedgerCore.Category
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw LedgerRepositoryError.categoryNotFound(id)
            }

            if let parentID {
                try validateParentCategory(
                    in: db,
                    parentID: parentID,
                    ledgerID: category.ledgerID,
                    direction: category.direction,
                    excludingCategoryID: category.id
                )
                let activeChildCount = try LedgerCore.Category
                    .filter(Column("parent_id") == category.id.uuidString && Column("deleted_at") == nil)
                    .fetchCount(db)
                guard activeChildCount == 0 else {
                    throw LedgerRepositoryError.invalidCategoryHierarchy
                }
            }

            let nowMs = currentTimestampMs()
            category.name = trimmedName
            category.icon = icon
            category.colorToken = colorToken
            category.parentID = parentID
            category.updatedBy = actorID
            category.updatedAt = nowMs
            category.syncVersion += 1
            try category.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .category,
                entityID: category.id,
                ledgerID: category.ledgerID,
                operation: .update,
                payloadJSON: encodeSyncPayload(category),
                nowMs: nowMs
            )
            return category
        }
    }

    public func softDeleteCategory(id: UUID, actorID: UUID) throws {
        try database.writer.write { db in
            guard var category = try LedgerCore.Category
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw LedgerRepositoryError.categoryNotFound(id)
            }
            guard !category.isSystem else {
                throw LedgerRepositoryError.cannotDeleteSystemCategory
            }
            let activeChildCount = try LedgerCore.Category
                .filter(Column("parent_id") == category.id.uuidString && Column("deleted_at") == nil)
                .fetchCount(db)
            guard activeChildCount == 0 else {
                throw LedgerRepositoryError.cannotDeleteCategoryWithChildren
            }

            let nowMs = currentTimestampMs()
            category.deletedAt = nowMs
            category.updatedBy = actorID
            category.updatedAt = nowMs
            category.syncVersion += 1
            try category.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .category,
                entityID: category.id,
                ledgerID: category.ledgerID,
                operation: .delete,
                payloadJSON: encodeSyncPayload(category),
                nowMs: nowMs
            )
        }
    }

    private func validateParentCategory(
        in db: Database,
        parentID: UUID,
        ledgerID: UUID,
        direction: CategoryDirection,
        excludingCategoryID: UUID?
    ) throws {
        if parentID == excludingCategoryID {
            throw LedgerRepositoryError.invalidCategoryHierarchy
        }
        guard let parent = try LedgerCore.Category
            .filter(Column("id") == parentID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw LedgerRepositoryError.categoryNotFound(parentID)
        }
        guard parent.ledgerID == ledgerID else {
            throw LedgerRepositoryError.crossLedgerCategoryReference(
                categoryID: parentID,
                expectedLedgerID: ledgerID
            )
        }
        guard parent.direction == direction else {
            throw LedgerRepositoryError.categoryDirectionMismatch(
                categoryID: parentID,
                expected: direction
            )
        }
        // Spec §6.3 caps category depth at 2 levels.
        guard parent.parentID == nil else {
            throw LedgerRepositoryError.invalidCategoryHierarchy
        }
    }
}

func currentTimestampMs() -> Int64 {
    Int64((Date().timeIntervalSince1970 * 1000).rounded())
}

func normalizeCurrencyCode(_ raw: String) -> String? {
    let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard normalized.count == 3, normalized.allSatisfy({ $0.isASCII && $0.isLetter }) else {
        return nil
    }
    return normalized
}

func encodeSyncPayload<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(value)
    return String(decoding: data, as: UTF8.self)
}
