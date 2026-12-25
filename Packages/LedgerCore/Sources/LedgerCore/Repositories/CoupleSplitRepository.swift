import Foundation
import GRDB

public enum CoupleSplitError: Error, LocalizedError, Sendable, Equatable {
    case invalidInput(String)
    case nothingToSettle

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let msg): msg
        case .nothingToSettle: "当前没有待平账的分摊记录。"
        }
    }
}

public struct CoupleSplitRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    @discardableResult
    public func addEntry(
        ledgerID: UUID,
        title: String,
        amountMinor: Int64,
        currencyCode: String = "CNY",
        paidBy: SplitParty,
        splitRule: CoupleSplitRule,
        myShareBps: Int? = nil,
        linkedTransactionID: UUID? = nil,
        occurredAtMs: Int64? = nil,
        note: String? = nil
    ) throws -> SharedSplitEntry {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw CoupleSplitError.invalidInput("分摊事由不能为空。")
        }
        guard amountMinor > 0 else {
            throw CoupleSplitError.invalidInput("分摊金额必须大于 0。")
        }
        let resolvedBps = min(max(myShareBps ?? splitRule.defaultMyShareBps, 0), 10_000)
        let nowMs = currentTimestampMs()
        let entry = SharedSplitEntry(
            ledgerID: ledgerID,
            title: cleanTitle,
            amountMinor: amountMinor,
            currencyCode: currencyCode,
            paidBy: paidBy,
            splitRule: splitRule,
            myShareBps: resolvedBps,
            linkedTransactionID: linkedTransactionID,
            occurredAt: occurredAtMs ?? nowMs,
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: nowMs,
            updatedAt: nowMs
        )
        try database.writer.write { db in
            try entry.insert(db)
        }
        return entry
    }

    public func listEntries(ledgerID: UUID, includeSettled: Bool = false) throws -> [SharedSplitEntry] {
        try database.reader.read { db in
            var req = SharedSplitEntry.filter(Column("ledger_id") == ledgerID.uuidString)
            if !includeSettled {
                req = req.filter(Column("is_settled") == false)
            }
            return try req.order(Column("occurred_at").desc, Column("created_at").desc).fetchAll(db)
        }
    }

    public func listSettlements(ledgerID: UUID, limit: Int = 30) throws -> [SharedSettlementRecord] {
        try database.reader.read { db in
            try SharedSettlementRecord
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .order(Column("settled_at").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    public func balanceSummary(ledgerID: UUID) throws -> CoupleBalanceSummary {
        let unsettled = try listEntries(ledgerID: ledgerID, includeSettled: false)
        var total: Int64 = 0
        var myPaid: Int64 = 0
        var partnerPaid: Int64 = 0
        var myBear: Int64 = 0
        var partnerBear: Int64 = 0
        var netPartnerOwesMe: Int64 = 0

        for e in unsettled {
            total += e.amountMinor
            if e.paidBy == .me {
                myPaid += e.amountMinor
            } else {
                partnerPaid += e.amountMinor
            }
            myBear += e.myShareMinor
            partnerBear += e.partnerShareMinor
            netPartnerOwesMe += e.partnerOwesMeDeltaMinor
        }

        return CoupleBalanceSummary(
            netPartnerOwesMeMinor: netPartnerOwesMe,
            totalUnsettledMinor: total,
            myPaidMinor: myPaid,
            partnerPaidMinor: partnerPaid,
            myShouldBearMinor: myBear,
            partnerShouldBearMinor: partnerBear,
            unsettledCount: unsettled.count
        )
    }

    @discardableResult
    public func settleAllUnsettled(
        ledgerID: UUID,
        currencyCode: String = "CNY",
        note: String? = nil
    ) throws -> SharedSettlementRecord? {
        let nowMs = currentTimestampMs()
        return try database.writer.write { db in
            let unsettled = try SharedSplitEntry
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("is_settled") == false)
                .fetchAll(db)
            guard !unsettled.isEmpty else {
                throw CoupleSplitError.nothingToSettle
            }

            let net = unsettled.reduce(Int64(0)) { $0 + $1.partnerOwesMeDeltaMinor }
            for var entry in unsettled {
                entry.isSettled = true
                entry.settledAt = nowMs
                entry.updatedAt = nowMs
                try entry.update(db)
            }

            guard net != 0 else {
                return nil
            }
            let fromParty: SplitParty = net > 0 ? .partner : .me
            let toParty: SplitParty = net > 0 ? .me : .partner
            let record = SharedSettlementRecord(
                ledgerID: ledgerID,
                fromParty: fromParty,
                toParty: toParty,
                amountMinor: abs(net),
                currencyCode: currencyCode,
                settledEntryCount: unsettled.count,
                note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
                settledAt: nowMs
            )
            try record.insert(db)
            return record
        }
    }

    public func deleteEntry(id: UUID) throws {
        try database.writer.write { db in
            _ = try SharedSplitEntry.deleteOne(db, key: id.uuidString)
        }
    }
}
