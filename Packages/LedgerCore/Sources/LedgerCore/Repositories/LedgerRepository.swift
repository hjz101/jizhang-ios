import Foundation
import GRDB

public enum LedgerRepositoryError: Error, Sendable, Equatable {
    case invalidName
    case invalidCurrencyCode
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

    public func listCategories(ledgerID: UUID, direction: CategoryDirection? = nil) throws -> [Category] {
        try database.reader.read { db in
            var request = Category
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
            if let direction {
                request = request.filter(Column("direction") == direction.rawValue)
            }
            return try request
                .order(Column("sort_order").asc, Column("id").asc)
                .fetchAll(db)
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
