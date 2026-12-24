import Foundation
import GRDB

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

public struct SyncCursor: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable {
    public static let databaseTableName = "sync_cursors"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var ledgerID: UUID
    public var adapterID: String
    public var cursor: String?
    public var updatedAt: Int64

    public init(ledgerID: UUID, adapterID: String, cursor: String?, updatedAt: Int64) {
        self.ledgerID = ledgerID
        self.adapterID = adapterID
        self.cursor = cursor
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case ledgerID = "ledger_id"
        case adapterID = "adapter_id"
        case cursor
        case updatedAt = "updated_at"
    }
}

public struct SyncConflict: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "sync_conflicts"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var entityType: String
    public var entityID: UUID
    public var winningUpdatedAt: Int64
    public var winningUpdatedBy: UUID
    public var discardedPayloadJSON: String
    public var resolved: Bool
    public var createdAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        entityType: String,
        entityID: UUID,
        winningUpdatedAt: Int64,
        winningUpdatedBy: UUID,
        discardedPayloadJSON: String,
        resolved: Bool = false,
        createdAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.entityType = entityType
        self.entityID = entityID
        self.winningUpdatedAt = winningUpdatedAt
        self.winningUpdatedBy = winningUpdatedBy
        self.discardedPayloadJSON = discardedPayloadJSON
        self.resolved = resolved
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case entityType = "entity_type"
        case entityID = "entity_id"
        case winningUpdatedAt = "winning_updated_at"
        case winningUpdatedBy = "winning_updated_by"
        case discardedPayloadJSON = "discarded_payload_json"
        case resolved
        case createdAt = "created_at"
    }
}

public struct SyncCycleSummary: Sendable, Equatable {
    public let pushedCount: Int
    public let pulledCount: Int
    public let appliedCount: Int
    public let skippedCount: Int
    public let conflictCount: Int
    public let newCursor: String?
    public let syncedAt: Int64

    public init(
        pushedCount: Int,
        pulledCount: Int,
        appliedCount: Int,
        skippedCount: Int,
        conflictCount: Int,
        newCursor: String?,
        syncedAt: Int64
    ) {
        self.pushedCount = pushedCount
        self.pulledCount = pulledCount
        self.appliedCount = appliedCount
        self.skippedCount = skippedCount
        self.conflictCount = conflictCount
        self.newCursor = newCursor
        self.syncedAt = syncedAt
    }
}

public enum SyncConflictResolutionChoice: String, Sendable, Equatable, CaseIterable {
    case keepCurrentWinner
    case restoreDiscardedSnapshot
}

public enum SyncEngineError: Error, Sendable, Equatable {
    case conflictNotFound(UUID)
    case conflictAlreadyResolved(UUID)
    case invalidPayload(entityType: String, entityID: UUID)
    case crossLedgerMismatch(expected: UUID, actual: UUID)
    case unsupportedEntityType(String)
}

public protocol SyncEngineProtocol: Sendable {
    func sync(ledgerID: UUID, adapter: any SyncAdapter) async throws -> SyncCycleSummary
    func pendingOutboxCount(ledgerID: UUID) throws -> Int
    func listConflicts(ledgerID: UUID, includeResolved: Bool) throws -> [SyncConflict]
    func resolveConflict(id: UUID, choice: SyncConflictResolutionChoice, actorID: UUID) throws
    func lastCursor(ledgerID: UUID, adapterID: String) throws -> SyncCursor?
}
