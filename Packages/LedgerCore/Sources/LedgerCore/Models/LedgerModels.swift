import Foundation
import GRDB

public enum LedgerKind: String, Codable, Sendable, CaseIterable {
    case personal
    case sharedReserved = "shared_reserved"
}

public enum LedgerMemberRole: String, Codable, Sendable, CaseIterable {
    case owner
    case editor
    case viewer
}

public enum CategoryDirection: String, Codable, Sendable, CaseIterable {
    case expense
    case income
}

public struct Ledger: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "ledgers"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var name: String
    public var icon: String
    public var currencyCode: String
    public var kind: LedgerKind
    public var ownerID: UUID
    public var createdBy: UUID
    public var updatedBy: UUID
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var syncVersion: Int64

    public init(
        id: UUID = UUID(),
        name: String,
        icon: String,
        currencyCode: String = "CNY",
        kind: LedgerKind,
        ownerID: UUID,
        createdBy: UUID,
        updatedBy: UUID,
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64? = nil,
        syncVersion: Int64 = 0
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.currencyCode = currencyCode
        self.kind = kind
        self.ownerID = ownerID
        self.createdBy = createdBy
        self.updatedBy = updatedBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.syncVersion = syncVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case icon
        case currencyCode = "currency_code"
        case kind
        case ownerID = "owner_id"
        case createdBy = "created_by"
        case updatedBy = "updated_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case syncVersion = "sync_version"
    }
}

public struct LedgerMember: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "ledger_members"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var memberID: UUID
    public var displayName: String
    public var role: LedgerMemberRole
    public var joinedAt: Int64
    public var createdBy: UUID
    public var updatedBy: UUID
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var syncVersion: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        memberID: UUID,
        displayName: String,
        role: LedgerMemberRole,
        joinedAt: Int64,
        createdBy: UUID,
        updatedBy: UUID,
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64? = nil,
        syncVersion: Int64 = 0
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.memberID = memberID
        self.displayName = displayName
        self.role = role
        self.joinedAt = joinedAt
        self.createdBy = createdBy
        self.updatedBy = updatedBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.syncVersion = syncVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case memberID = "member_id"
        case displayName = "display_name"
        case role
        case joinedAt = "joined_at"
        case createdBy = "created_by"
        case updatedBy = "updated_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case syncVersion = "sync_version"
    }
}

public struct Category: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "categories"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var parentID: UUID?
    public var name: String
    public var icon: String
    public var colorToken: String
    public var direction: CategoryDirection
    public var sortOrder: Int
    public var isSystem: Bool
    public var createdBy: UUID
    public var updatedBy: UUID
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var syncVersion: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        parentID: UUID? = nil,
        name: String,
        icon: String,
        colorToken: String,
        direction: CategoryDirection,
        sortOrder: Int = 0,
        isSystem: Bool = false,
        createdBy: UUID,
        updatedBy: UUID,
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64? = nil,
        syncVersion: Int64 = 0
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.parentID = parentID
        self.name = name
        self.icon = icon
        self.colorToken = colorToken
        self.direction = direction
        self.sortOrder = sortOrder
        self.isSystem = isSystem
        self.createdBy = createdBy
        self.updatedBy = updatedBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.syncVersion = syncVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case parentID = "parent_id"
        case name
        case icon
        case colorToken = "color_token"
        case direction
        case sortOrder = "sort_order"
        case isSystem = "is_system"
        case createdBy = "created_by"
        case updatedBy = "updated_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case syncVersion = "sync_version"
    }
}
