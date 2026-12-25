import Foundation
import GRDB

public enum SplitParty: String, Codable, Sendable, CaseIterable {
    case me
    case partner

    public var displayName: String {
        switch self {
        case .me: "我"
        case .partner: "伴侣"
        }
    }
}

public enum CoupleSplitRule: String, Codable, Sendable, CaseIterable {
    case equal5050 = "equal_50_50"
    case ratioCustom = "ratio_custom"
    case fullForPartner = "full_for_partner"
    case fullForMe = "full_for_me"

    public var displayName: String {
        switch self {
        case .equal5050: "AA 均摊 (50/50)"
        case .ratioCustom: "按自定义比例"
        case .fullForPartner: "全额替伴侣垫付"
        case .fullForMe: "伴侣全额替我垫付"
        }
    }

    public var defaultMyShareBps: Int {
        switch self {
        case .equal5050: 5000
        case .ratioCustom: 5000
        case .fullForPartner: 0
        case .fullForMe: 10000
        }
    }
}

public struct SharedSplitEntry: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "shared_split_entries"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var title: String
    public var amountMinor: Int64
    public var currencyCode: String
    public var paidBy: SplitParty
    public var splitRule: CoupleSplitRule
    public var myShareBps: Int
    public var linkedTransactionID: UUID?
    public var isSettled: Bool
    public var settledAt: Int64?
    public var occurredAt: Int64
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    /// Exact my-share amount in minor units (fen) using Decimal .plain rounding.
    public var myShareMinor: Int64 {
        var dec = Decimal(amountMinor) * Decimal(myShareBps) / Decimal(10_000)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &dec, 0, .plain)
        return min(amountMinor, max(0, NSDecimalNumber(decimal: rounded).int64Value))
    }

    public var partnerShareMinor: Int64 {
        amountMinor - myShareMinor
    }

    /// Positive means partner owes me; negative means I owe partner.
    public var partnerOwesMeDeltaMinor: Int64 {
        switch paidBy {
        case .me: partnerShareMinor
        case .partner: -myShareMinor
        }
    }

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        title: String,
        amountMinor: Int64,
        currencyCode: String = "CNY",
        paidBy: SplitParty,
        splitRule: CoupleSplitRule,
        myShareBps: Int,
        linkedTransactionID: UUID? = nil,
        isSettled: Bool = false,
        settledAt: Int64? = nil,
        occurredAt: Int64,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.title = title
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.paidBy = paidBy
        self.splitRule = splitRule
        self.myShareBps = min(max(myShareBps, 0), 10_000)
        self.linkedTransactionID = linkedTransactionID
        self.isSettled = isSettled
        self.settledAt = settledAt
        self.occurredAt = occurredAt
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case title
        case amountMinor = "amount_minor"
        case currencyCode = "currency_code"
        case paidBy = "paid_by"
        case splitRule = "split_rule"
        case myShareBps = "my_share_bps"
        case linkedTransactionID = "linked_transaction_id"
        case isSettled = "is_settled"
        case settledAt = "settled_at"
        case occurredAt = "occurred_at"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct SharedSettlementRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "shared_settlement_records"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var fromParty: SplitParty
    public var toParty: SplitParty
    public var amountMinor: Int64
    public var currencyCode: String
    public var settledEntryCount: Int
    public var note: String?
    public var settledAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        fromParty: SplitParty,
        toParty: SplitParty,
        amountMinor: Int64,
        currencyCode: String = "CNY",
        settledEntryCount: Int,
        note: String? = nil,
        settledAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.fromParty = fromParty
        self.toParty = toParty
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.settledEntryCount = settledEntryCount
        self.note = note
        self.settledAt = settledAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case fromParty = "from_party"
        case toParty = "to_party"
        case amountMinor = "amount_minor"
        case currencyCode = "currency_code"
        case settledEntryCount = "settled_entry_count"
        case note
        case settledAt = "settled_at"
    }
}

public struct CoupleBalanceSummary: Sendable, Equatable {
    /// Positive = 伴侣应转给我；Negative = 我应转给伴侣；0 = 两清
    public let netPartnerOwesMeMinor: Int64
    public let totalUnsettledMinor: Int64
    public let myPaidMinor: Int64
    public let partnerPaidMinor: Int64
    public let myShouldBearMinor: Int64
    public let partnerShouldBearMinor: Int64
    public let unsettledCount: Int

    public init(
        netPartnerOwesMeMinor: Int64,
        totalUnsettledMinor: Int64,
        myPaidMinor: Int64,
        partnerPaidMinor: Int64,
        myShouldBearMinor: Int64,
        partnerShouldBearMinor: Int64,
        unsettledCount: Int
    ) {
        self.netPartnerOwesMeMinor = netPartnerOwesMeMinor
        self.totalUnsettledMinor = totalUnsettledMinor
        self.myPaidMinor = myPaidMinor
        self.partnerPaidMinor = partnerPaidMinor
        self.myShouldBearMinor = myShouldBearMinor
        self.partnerShouldBearMinor = partnerShouldBearMinor
        self.unsettledCount = unsettledCount
    }
}
