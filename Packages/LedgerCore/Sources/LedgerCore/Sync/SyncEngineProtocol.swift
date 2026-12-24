import Foundation

public struct OutboxChange: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var ledgerID: UUID
    public var entityType: SyncableEntityType
    public var entityID: UUID
    public var operation: SyncOperation
    public var payloadJSON: String
    public var createdAt: Int64
    public var attemptCount: Int
    public var lastError: String?
    public var syncedAt: Int64?

    public init(
        id: UUID,
        ledgerID: UUID,
        entityType: SyncableEntityType,
        entityID: UUID,
        operation: SyncOperation,
        payloadJSON: String,
        createdAt: Int64,
        attemptCount: Int = 0,
        lastError: String? = nil,
        syncedAt: Int64? = nil
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.entityType = entityType
        self.entityID = entityID
        self.operation = operation
        self.payloadJSON = payloadJSON
        self.createdAt = createdAt
        self.attemptCount = attemptCount
        self.lastError = lastError
        self.syncedAt = syncedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case entityType = "entity_type"
        case entityID = "entity_id"
        case operation
        case payloadJSON = "payload_json"
        case createdAt = "created_at"
        case attemptCount = "attempt_count"
        case lastError = "last_error"
        case syncedAt = "synced_at"
    }
}

public struct SyncPushResult: Sendable, Equatable {
    public let acknowledgedChangeIDs: [UUID]
    public let newCursor: String?

    public init(acknowledgedChangeIDs: [UUID] = [], newCursor: String? = nil) {
        self.acknowledgedChangeIDs = acknowledgedChangeIDs
        self.newCursor = newCursor
    }
}

public struct SyncPullResult: Sendable, Equatable {
    public let remoteChanges: [OutboxChange]
    public let nextCursor: String?

    public init(remoteChanges: [OutboxChange] = [], nextCursor: String? = nil) {
        self.remoteChanges = remoteChanges
        self.nextCursor = nextCursor
    }
}

public protocol SyncAdapter: Sendable {
    var adapterID: String { get }
    func push(ledgerID: UUID, changes: [OutboxChange]) async throws -> SyncPushResult
    func pull(ledgerID: UUID, since cursor: String?) async throws -> SyncPullResult
}

/// Zero-network default adapter used during local-only single-user phases.
public struct LocalOnlySyncAdapter: SyncAdapter {
    public let adapterID: String = "local_only"

    public init() {}

    public func push(ledgerID: UUID, changes: [OutboxChange]) async throws -> SyncPushResult {
        SyncPushResult(acknowledgedChangeIDs: [], newCursor: nil)
    }

    public func pull(ledgerID: UUID, since cursor: String?) async throws -> SyncPullResult {
        SyncPullResult(remoteChanges: [], nextCursor: nil)
    }
}
