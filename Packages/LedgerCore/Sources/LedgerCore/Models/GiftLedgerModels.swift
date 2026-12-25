import Foundation
import GRDB

public enum GiftRelation: String, Codable, Sendable, CaseIterable {
    case relative
    case friend
    case colleague
    case classmate
    case elder
    case other

    public var displayName: String {
        switch self {
        case .relative: "亲戚"
        case .friend: "好友"
        case .colleague: "同事"
        case .classmate: "同学"
        case .elder: "长辈"
        case .other: "其他"
        }
    }
}

public enum GiftDirection: String, Codable, Sendable, CaseIterable {
    case given
    case received

    public var displayName: String {
        switch self {
        case .given: "随出"
        case .received: "收到"
        }
    }
}

public enum GiftEventType: String, Codable, Sendable, CaseIterable {
    case wedding
    case baby
    case housewarming
    case springFestival = "spring_festival"
    case birthday
    case funeral
    case other

    public var displayName: String {
        switch self {
        case .wedding: "婚礼份子"
        case .baby: "满月 / 百日"
        case .housewarming: "乔迁新居"
        case .springFestival: "过年压岁"
        case .birthday: "生日贺礼"
        case .funeral: "白事帛金"
        case .other: "其他往来"
        }
    }
}

public struct GiftContact: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "gift_contacts"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var name: String
    public var relation: GiftRelation
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        name: String,
        relation: GiftRelation = .friend,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.name = name
        self.relation = relation
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case name
        case relation
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct GiftRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "gift_records"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var contactID: UUID
    public var direction: GiftDirection
    public var eventType: GiftEventType
    public var amountMinor: Int64
    public var currencyCode: String
    public var occurredAtMs: Int64
    public var note: String?
    public var createdAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        contactID: UUID,
        direction: GiftDirection,
        eventType: GiftEventType,
        amountMinor: Int64,
        currencyCode: String = "CNY",
        occurredAtMs: Int64,
        note: String? = nil,
        createdAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.contactID = contactID
        self.direction = direction
        self.eventType = eventType
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.occurredAtMs = occurredAtMs
        self.note = note
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case contactID = "contact_id"
        case direction
        case eventType = "event_type"
        case amountMinor = "amount_minor"
        case currencyCode = "currency_code"
        case occurredAtMs = "occurred_at_ms"
        case note
        case createdAt = "created_at"
    }
}

public struct GiftContactSummary: Sendable, Equatable, Identifiable {
    public var id: UUID { contact.id }
    public let contact: GiftContact
    public let totalGivenMinor: Int64
    public let totalReceivedMinor: Int64
    /// Positive = I received more than given (should reciprocate); Negative = I gave more.
    public let netReceivedMinusGivenMinor: Int64
    public let recordCount: Int
    public let lastOccurredAtMs: Int64?
    public let suggestedReturnMinor: Int64
    public let suggestionReason: String
    public let records: [GiftRecord]

    public init(
        contact: GiftContact,
        totalGivenMinor: Int64,
        totalReceivedMinor: Int64,
        netReceivedMinusGivenMinor: Int64,
        recordCount: Int,
        lastOccurredAtMs: Int64?,
        suggestedReturnMinor: Int64,
        suggestionReason: String,
        records: [GiftRecord]
    ) {
        self.contact = contact
        self.totalGivenMinor = totalGivenMinor
        self.totalReceivedMinor = totalReceivedMinor
        self.netReceivedMinusGivenMinor = netReceivedMinusGivenMinor
        self.recordCount = recordCount
        self.lastOccurredAtMs = lastOccurredAtMs
        self.suggestedReturnMinor = suggestedReturnMinor
        self.suggestionReason = suggestionReason
        self.records = records
    }
}

public struct GiftLedgerOverview: Sendable, Equatable {
    public let totalGivenMinor: Int64
    public let totalReceivedMinor: Int64
    public let netBalanceMinor: Int64
    public let contacts: [GiftContactSummary]
    public let pendingReciprocateContacts: [GiftContactSummary]

    public init(
        totalGivenMinor: Int64,
        totalReceivedMinor: Int64,
        netBalanceMinor: Int64,
        contacts: [GiftContactSummary],
        pendingReciprocateContacts: [GiftContactSummary]
    ) {
        self.totalGivenMinor = totalGivenMinor
        self.totalReceivedMinor = totalReceivedMinor
        self.netBalanceMinor = netBalanceMinor
        self.contacts = contacts
        self.pendingReciprocateContacts = pendingReciprocateContacts
    }
}
