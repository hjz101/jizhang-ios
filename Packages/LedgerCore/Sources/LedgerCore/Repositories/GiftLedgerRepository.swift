import Foundation
import GRDB

public enum GiftLedgerError: Error, LocalizedError, Sendable, Equatable {
    case invalidInput(String)

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let msg): msg
        }
    }
}

/// Strictly local-only Chinese gift & social reciprocation ledger repository.
public struct GiftLedgerRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    @discardableResult
    public func addRecord(
        ledgerID: UUID,
        contactName: String,
        relation: GiftRelation,
        direction: GiftDirection,
        eventType: GiftEventType,
        amountMinor: Int64,
        currencyCode: String = "CNY",
        occurredAtMs: Int64? = nil,
        note: String? = nil
    ) throws -> (contact: GiftContact, record: GiftRecord) {
        let cleanName = contactName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            throw GiftLedgerError.invalidInput("往来对象姓名不能为空。")
        }
        guard amountMinor > 0 else {
            throw GiftLedgerError.invalidInput("礼金金额必须大于 0。")
        }
        let nowMs = currentTimestampMs()

        return try database.writer.write { db in
            let contact: GiftContact
            if var existing = try GiftContact
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("name") == cleanName)
                .fetchOne(db) {
                existing.relation = relation
                existing.updatedAt = nowMs
                try existing.update(db)
                contact = existing
            } else {
                let created = GiftContact(
                    ledgerID: ledgerID,
                    name: cleanName,
                    relation: relation,
                    createdAt: nowMs,
                    updatedAt: nowMs
                )
                try created.insert(db)
                contact = created
            }

            let record = GiftRecord(
                ledgerID: ledgerID,
                contactID: contact.id,
                direction: direction,
                eventType: eventType,
                amountMinor: amountMinor,
                currencyCode: currencyCode,
                occurredAtMs: occurredAtMs ?? nowMs,
                note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
                createdAt: nowMs
            )
            try record.insert(db)
            return (contact, record)
        }
    }

    public func deleteRecord(id: UUID) throws {
        try database.writer.write { db in
            _ = try GiftRecord.deleteOne(db, key: id.uuidString)
        }
    }

    public func deleteContact(id: UUID) throws {
        try database.writer.write { db in
            _ = try GiftContact.deleteOne(db, key: id.uuidString)
        }
    }

    public func overview(ledgerID: UUID) throws -> GiftLedgerOverview {
        try database.reader.read { db in
            let contacts = try GiftContact
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .order(Column("updated_at").desc)
                .fetchAll(db)
            let records = try GiftRecord
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .order(Column("occurred_at_ms").desc, Column("created_at").desc)
                .fetchAll(db)

            let recordsByContact = Dictionary(grouping: records, by: \.contactID)
            var totalGiven: Int64 = 0
            var totalReceived: Int64 = 0

            let summaries: [GiftContactSummary] = contacts.map { c in
                let list = recordsByContact[c.id] ?? []
                let given = list.filter { $0.direction == .given }.reduce(Int64(0)) { $0 + $1.amountMinor }
                let received = list.filter { $0.direction == .received }.reduce(Int64(0)) { $0 + $1.amountMinor }
                totalGiven += given
                totalReceived += received

                let (suggested, reason) = Self.suggestReciprocation(relation: c.relation, records: list)
                return GiftContactSummary(
                    contact: c,
                    totalGivenMinor: given,
                    totalReceivedMinor: received,
                    netReceivedMinusGivenMinor: received - given,
                    recordCount: list.count,
                    lastOccurredAtMs: list.first?.occurredAtMs,
                    suggestedReturnMinor: suggested,
                    suggestionReason: reason,
                    records: list
                )
            }
            .sorted { ($0.lastOccurredAtMs ?? 0) > ($1.lastOccurredAtMs ?? 0) }

            let pending = summaries.filter { $0.netReceivedMinusGivenMinor > 0 }
                .sorted { $0.netReceivedMinusGivenMinor > $1.netReceivedMinusGivenMinor }

            return GiftLedgerOverview(
                totalGivenMinor: totalGiven,
                totalReceivedMinor: totalReceived,
                netBalanceMinor: totalReceived - totalGiven,
                contacts: summaries,
                pendingReciprocateContacts: pending
            )
        }
    }

    /// Computes a socially appropriate Chinese auspicious reciprocation amount in minor units (fen).
    public static func suggestReciprocation(relation: GiftRelation, records: [GiftRecord]) -> (Int64, String) {
        let auspiciousTiers: [Int64] = [20_000, 30_000, 50_000, 60_000, 80_000, 100_000, 120_000, 160_000, 200_000, 300_000, 500_000]
        if let lastReceived = records.first(where: { $0.direction == .received }) {
            let base = lastReceived.amountMinor
            // Standard Chinese etiquette: return equal or slightly higher auspicious tier (avoid 400).
            if let nextTier = auspiciousTiers.first(where: { $0 >= base }) {
                let bumped = (nextTier == base && base < 100_000)
                    ? (auspiciousTiers.first(where: { $0 > base }) ?? base)
                    : nextTier
                let reason = bumped > base
                    ? "对方曾随 \(Money.format(base, currencyCode: "CNY"))，按礼尚往来小幅加档至吉利数"
                    : "按对方上次随礼 \(Money.format(base, currencyCode: "CNY")) 对等回礼"
                return (bumped, reason)
            }
            return (base, "按对方上次随礼金额对等回礼")
        }

        let defaultByRelation: Int64 = {
            switch relation {
            case .relative, .elder: 100_000
            case .friend, .classmate: 60_000
            case .colleague: 50_000
            case .other: 50_000
            }
        }()
        return (defaultByRelation, "暂无历史收礼记录，按「\(relation.displayName)」常见礼金档位参考")
    }
}
