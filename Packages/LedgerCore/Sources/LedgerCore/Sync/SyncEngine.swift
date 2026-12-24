import Foundation
import GRDB

private protocol SyncableRecord: Codable, FetchableRecord, PersistableRecord {
    var id: UUID { get }
    var syncLedgerID: UUID { get }
    var updatedBy: UUID { get set }
    var updatedAt: Int64 { get set }
    var deletedAt: Int64? { get set }
    var syncVersion: Int64 { get set }
}

extension Ledger: SyncableRecord {
    fileprivate var syncLedgerID: UUID { id }
}
extension LedgerMember: SyncableRecord {
    fileprivate var syncLedgerID: UUID { ledgerID }
}
extension Account: SyncableRecord {
    fileprivate var syncLedgerID: UUID { ledgerID }
}
extension Category: SyncableRecord {
    fileprivate var syncLedgerID: UUID { ledgerID }
}
extension Budget: SyncableRecord {
    fileprivate var syncLedgerID: UUID { ledgerID }
}
extension RecurringRule: SyncableRecord {
    fileprivate var syncLedgerID: UUID { ledgerID }
}
extension Transaction: SyncableRecord {
    fileprivate var syncLedgerID: UUID { ledgerID }
}
extension TransactionSplit: SyncableRecord {
    fileprivate var syncLedgerID: UUID { ledgerID }
}
extension ReimbursementLink: SyncableRecord {
    fileprivate var syncLedgerID: UUID { ledgerID }
}

public struct SyncEngine: SyncEngineProtocol, Sendable {
    private let database: DatabaseManager

    private struct EntityKey: Hashable {
        let entityType: SyncableEntityType
        let entityID: UUID
    }

    private enum DecodedEntity {
        case ledger(Ledger)
        case ledgerMember(LedgerMember)
        case account(Account)
        case category(Category)
        case budget(Budget)
        case recurringRule(RecurringRule)
        case transaction(Transaction)
        case transactionSplit(TransactionSplit)
        case reimbursementLink(ReimbursementLink)

        var entityID: UUID {
            switch self {
            case .ledger(let r): r.id
            case .ledgerMember(let r): r.id
            case .account(let r): r.id
            case .category(let r): r.id
            case .budget(let r): r.id
            case .recurringRule(let r): r.id
            case .transaction(let r): r.id
            case .transactionSplit(let r): r.id
            case .reimbursementLink(let r): r.id
            }
        }

        var ledgerID: UUID {
            switch self {
            case .ledger(let r): r.id
            case .ledgerMember(let r): r.ledgerID
            case .account(let r): r.ledgerID
            case .category(let r): r.ledgerID
            case .budget(let r): r.ledgerID
            case .recurringRule(let r): r.ledgerID
            case .transaction(let r): r.ledgerID
            case .transactionSplit(let r): r.ledgerID
            case .reimbursementLink(let r): r.ledgerID
            }
        }

        var updatedAt: Int64 {
            switch self {
            case .ledger(let r): r.updatedAt
            case .ledgerMember(let r): r.updatedAt
            case .account(let r): r.updatedAt
            case .category(let r): r.updatedAt
            case .budget(let r): r.updatedAt
            case .recurringRule(let r): r.updatedAt
            case .transaction(let r): r.updatedAt
            case .transactionSplit(let r): r.updatedAt
            case .reimbursementLink(let r): r.updatedAt
            }
        }

        var syncVersion: Int64 {
            switch self {
            case .ledger(let r): r.syncVersion
            case .ledgerMember(let r): r.syncVersion
            case .account(let r): r.syncVersion
            case .category(let r): r.syncVersion
            case .budget(let r): r.syncVersion
            case .recurringRule(let r): r.syncVersion
            case .transaction(let r): r.syncVersion
            case .transactionSplit(let r): r.syncVersion
            case .reimbursementLink(let r): r.syncVersion
            }
        }

        var phaseOrder: Int {
            switch self {
            case .ledger: 0
            case .ledgerMember: 1
            case .account: 2
            case .category: 3
            case .budget: 4
            case .recurringRule: 5
            case .transaction(let tx): tx.parentSplitID == nil ? 6 : 8
            case .transactionSplit: 7
            case .reimbursementLink: 9
            }
        }
    }

    private struct PreparedChange {
        let change: OutboxChange
        let entity: DecodedEntity
    }

    private struct ApplyResult {
        let applied: Int
        let skipped: Int
        let conflicts: Int
    }

    public init(database: DatabaseManager) {
        self.database = database
    }

    public func sync(ledgerID: UUID, adapter: any SyncAdapter) async throws -> SyncCycleSummary {
        let pending = try fetchPendingOutbox(ledgerID: ledgerID)
        var pushedCount = 0
        var pushedEntityKeys = Set<EntityKey>()

        if !pending.isEmpty {
            let batchIDs = Set(pending.map(\.id))
            let sanitizedPending = pending.map(Self.sanitizeForOutboundPush)
            let pushResult: SyncPushResult
            do {
                pushResult = try await adapter.push(ledgerID: ledgerID, changes: sanitizedPending)
            } catch {
                let message = String(describing: error)
                try recordPushFailure(ids: pending.map(\.id), errorMessage: message)
                throw error
            }

            let ackIDSet = Set(pushResult.acknowledgedChangeIDs.filter { batchIDs.contains($0) })
            if !ackIDSet.isEmpty {
                let ackNowMs = currentTimestampMs()
                try markOutboxSynced(ids: Array(ackIDSet), syncedAt: ackNowMs)
                pushedCount = ackIDSet.count
                for change in pending where ackIDSet.contains(change.id) {
                    pushedEntityKeys.insert(EntityKey(entityType: change.entityType, entityID: change.entityID))
                }
            }
        }

        let existingCursor = try lastCursor(ledgerID: ledgerID, adapterID: adapter.adapterID)
        let pullResult = try await adapter.pull(ledgerID: ledgerID, since: existingCursor?.cursor)

        let finalPushedCount = pushedCount
        let finalPushedEntityKeys = pushedEntityKeys
        let syncedAt = currentTimestampMs()
        let summary = try await database.writer.write { db -> SyncCycleSummary in
            let prepared = try prepareAndSort(
                changes: pullResult.remoteChanges,
                expectedLedgerID: ledgerID
            )

            var appliedCount = 0
            var skippedCount = 0
            var conflictCount = 0

            for item in prepared {
                let result = try applyPreparedChange(
                    item,
                    ledgerID: ledgerID,
                    pushedEntityKeys: finalPushedEntityKeys,
                    nowMs: syncedAt,
                    in: db
                )
                appliedCount += result.applied
                skippedCount += result.skipped
                conflictCount += result.conflicts
            }

            let effectiveCursor = pullResult.nextCursor ?? existingCursor?.cursor
            let ledgerExists = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM ledgers WHERE id = ?)",
                arguments: [ledgerID.uuidString]
            ) ?? false
            let persistedCursor: String?
            if ledgerExists {
                let cursorRecord = SyncCursor(
                    ledgerID: ledgerID,
                    adapterID: adapter.adapterID,
                    cursor: effectiveCursor,
                    updatedAt: syncedAt
                )
                try cursorRecord.save(db)
                persistedCursor = effectiveCursor
            } else {
                persistedCursor = nil
            }

            return SyncCycleSummary(
                pushedCount: finalPushedCount,
                pulledCount: pullResult.remoteChanges.count,
                appliedCount: appliedCount,
                skippedCount: skippedCount,
                conflictCount: conflictCount,
                newCursor: persistedCursor,
                syncedAt: syncedAt
            )
        }

        return summary
    }

    public func pendingOutboxCount(ledgerID: UUID) throws -> Int {
        try database.reader.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM sync_outbox WHERE ledger_id = ? AND synced_at IS NULL",
                arguments: [ledgerID.uuidString]
            ) ?? 0
        }
    }

    public func listConflicts(ledgerID: UUID, includeResolved: Bool) throws -> [SyncConflict] {
        try database.reader.read { db in
            var request = SyncConflict.filter(Column("ledger_id") == ledgerID.uuidString)
            if !includeResolved {
                request = request.filter(Column("resolved") == false)
            }
            return try request
                .order(Column("created_at").asc, Column("id").asc)
                .fetchAll(db)
        }
    }

    public func resolveConflict(id: UUID, choice: SyncConflictResolutionChoice, actorID: UUID) throws {
        try database.writer.write { db in
            guard var conflict = try SyncConflict
                .filter(Column("id") == id.uuidString)
                .fetchOne(db) else {
                throw SyncEngineError.conflictNotFound(id)
            }
            guard !conflict.resolved else {
                throw SyncEngineError.conflictAlreadyResolved(id)
            }

            if choice == .restoreDiscardedSnapshot {
                guard let entityType = SyncableEntityType(rawValue: conflict.entityType) else {
                    throw SyncEngineError.unsupportedEntityType(conflict.entityType)
                }
                try restoreSnapshot(entityType: entityType, conflict: conflict, actorID: actorID, in: db)
            }

            conflict.resolved = true
            try conflict.update(db)
        }
    }

    public func lastCursor(ledgerID: UUID, adapterID: String) throws -> SyncCursor? {
        try database.reader.read { db in
            try SyncCursor
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("adapter_id") == adapterID)
                .fetchOne(db)
        }
    }

    // MARK: - Outbox Helpers

    private func fetchPendingOutbox(ledgerID: UUID) throws -> [OutboxChange] {
        try database.reader.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, ledger_id, entity_type, entity_id, operation,
                       payload_json, created_at, attempt_count, last_error, synced_at
                FROM sync_outbox
                WHERE ledger_id = ? AND synced_at IS NULL
                ORDER BY created_at ASC, rowid ASC
                """,
                arguments: [ledgerID.uuidString]
            )
            return try rows.map { row in
                let entityTypeRaw: String = row["entity_type"]
                guard let entityType = SyncableEntityType(rawValue: entityTypeRaw) else {
                    throw SyncEngineError.unsupportedEntityType(entityTypeRaw)
                }
                let idString: String = row["id"]
                let ledgerIDString: String = row["ledger_id"]
                let entityIDString: String = row["entity_id"]
                let operationRaw: String = row["operation"]
                guard let id = UUID(uuidString: idString),
                      let rowLedgerID = UUID(uuidString: ledgerIDString),
                      let entityID = UUID(uuidString: entityIDString),
                      let operation = SyncOperation(rawValue: operationRaw) else {
                    throw SyncEngineError.invalidPayload(
                        entityType: entityTypeRaw,
                        entityID: UUID(uuidString: entityIDString) ?? UUID()
                    )
                }
                return OutboxChange(
                    id: id,
                    ledgerID: rowLedgerID,
                    entityType: entityType,
                    entityID: entityID,
                    operation: operation,
                    payloadJSON: row["payload_json"],
                    createdAt: row["created_at"],
                    attemptCount: row["attempt_count"],
                    lastError: row["last_error"],
                    syncedAt: row["synced_at"]
                )
            }
        }
    }

    private func recordPushFailure(ids: [UUID], errorMessage: String) throws {
        try database.writer.write { db in
            for id in ids {
                try db.execute(
                    sql: """
                    UPDATE sync_outbox
                    SET attempt_count = attempt_count + 1,
                        last_error = ?
                    WHERE id = ? AND synced_at IS NULL
                    """,
                    arguments: [errorMessage, id.uuidString]
                )
            }
        }
    }

    private func markOutboxSynced(ids: [UUID], syncedAt: Int64) throws {
        try database.writer.write { db in
            for id in ids {
                try db.execute(
                    sql: "UPDATE sync_outbox SET synced_at = ?, last_error = NULL WHERE id = ? AND synced_at IS NULL",
                    arguments: [syncedAt, id.uuidString]
                )
            }
        }
    }

    private static func sanitizeForOutboundPush(_ change: OutboxChange) -> OutboxChange {
        guard change.entityType == .transaction,
              var tx = try? JSONDecoder().decode(Transaction.self, from: Data(change.payloadJSON.utf8)),
              tx.salaryRecordID != nil || tx.importBatchID != nil else {
            return change
        }
        // Private local-only FKs (`salary_record_id`, `import_batch_id`) must never leave the device.
        tx.salaryRecordID = nil
        tx.importBatchID = nil
        guard let sanitizedJSON = try? encodeSyncPayload(tx) else {
            return change
        }
        return OutboxChange(
            id: change.id,
            ledgerID: change.ledgerID,
            entityType: change.entityType,
            entityID: change.entityID,
            operation: change.operation,
            payloadJSON: sanitizedJSON,
            createdAt: change.createdAt
        )
    }

    // MARK: - Decode & Topological Sort

    private func prepareAndSort(
        changes: [OutboxChange],
        expectedLedgerID: UUID
    ) throws -> [PreparedChange] {
        let decoder = JSONDecoder()
        var prepared: [PreparedChange] = []
        prepared.reserveCapacity(changes.count)

        for change in changes {
            guard change.ledgerID == expectedLedgerID else {
                throw SyncEngineError.crossLedgerMismatch(expected: expectedLedgerID, actual: change.ledgerID)
            }

            let entity = try decodeEntity(change: change, decoder: decoder)
            guard entity.ledgerID == expectedLedgerID else {
                throw SyncEngineError.crossLedgerMismatch(expected: expectedLedgerID, actual: entity.ledgerID)
            }
            guard entity.entityID == change.entityID else {
                throw SyncEngineError.invalidPayload(entityType: change.entityType.rawValue, entityID: change.entityID)
            }
            prepared.append(PreparedChange(change: change, entity: entity))
        }

        var byPhase: [Int: [PreparedChange]] = [:]
        for item in prepared {
            byPhase[item.entity.phaseOrder, default: []].append(item)
        }

        var ordered: [PreparedChange] = []
        ordered.reserveCapacity(prepared.count)
        for phase in 0...9 {
            guard let items = byPhase[phase], !items.isEmpty else { continue }
            switch phase {
            case 3:
                ordered.append(contentsOf: Self.topologicalSort(items) { item in
                    guard case .category(let category) = item.entity else { return nil }
                    return category.parentID
                })
            case 6, 8:
                ordered.append(contentsOf: Self.topologicalSort(items) { item in
                    guard case .transaction(let tx) = item.entity else { return nil }
                    return tx.parentTransactionID
                })
            default:
                ordered.append(contentsOf: items.sorted(by: Self.comparePrepared))
            }
        }
        return ordered
    }

    private func decodeEntity(change: OutboxChange, decoder: JSONDecoder) throws -> DecodedEntity {
        let data = Data(change.payloadJSON.utf8)
        do {
            switch change.entityType {
            case .ledger:
                return .ledger(try decoder.decode(Ledger.self, from: data))
            case .ledgerMember:
                return .ledgerMember(try decoder.decode(LedgerMember.self, from: data))
            case .account:
                return .account(try decoder.decode(Account.self, from: data))
            case .category:
                return .category(try decoder.decode(Category.self, from: data))
            case .budget:
                return .budget(try decoder.decode(Budget.self, from: data))
            case .recurringRule:
                return .recurringRule(try decoder.decode(RecurringRule.self, from: data))
            case .transaction:
                return .transaction(try decoder.decode(Transaction.self, from: data))
            case .transactionSplit:
                return .transactionSplit(try decoder.decode(TransactionSplit.self, from: data))
            case .reimbursementLink:
                return .reimbursementLink(try decoder.decode(ReimbursementLink.self, from: data))
            }
        } catch {
            throw SyncEngineError.invalidPayload(entityType: change.entityType.rawValue, entityID: change.entityID)
        }
    }

    private static func comparePrepared(_ lhs: PreparedChange, _ rhs: PreparedChange) -> Bool {
        if lhs.entity.updatedAt != rhs.entity.updatedAt {
            return lhs.entity.updatedAt < rhs.entity.updatedAt
        }
        if lhs.entity.syncVersion != rhs.entity.syncVersion {
            return lhs.entity.syncVersion < rhs.entity.syncVersion
        }
        if lhs.change.createdAt != rhs.change.createdAt {
            return lhs.change.createdAt < rhs.change.createdAt
        }
        return lhs.change.id.uuidString < rhs.change.id.uuidString
    }

    private static func topologicalSort(
        _ items: [PreparedChange],
        parentID: (PreparedChange) -> UUID?
    ) -> [PreparedChange] {
        let sortedItems = items.sorted(by: comparePrepared)
        let presentIDs = Set(sortedItems.map(\.entity.entityID))
        var remaining = sortedItems
        var emittedIDs = Set<UUID>()
        var result: [PreparedChange] = []
        result.reserveCapacity(sortedItems.count)

        while !remaining.isEmpty {
            var nextRemaining: [PreparedChange] = []
            var progressed = false
            for item in remaining {
                if let parent = parentID(item), presentIDs.contains(parent), !emittedIDs.contains(parent) {
                    nextRemaining.append(item)
                } else {
                    result.append(item)
                    emittedIDs.insert(item.entity.entityID)
                    progressed = true
                }
            }
            if !progressed {
                // Defensive break for malformed cycles; SQLite FK checks remain enforced on apply.
                result.append(contentsOf: nextRemaining)
                break
            }
            remaining = nextRemaining
        }
        return result
    }

    // MARK: - Remote Apply & Conflict Archiving

    private func applyPreparedChange(
        _ item: PreparedChange,
        ledgerID: UUID,
        pushedEntityKeys: Set<EntityKey>,
        nowMs: Int64,
        in db: Database
    ) throws -> ApplyResult {
        if try Self.isLocalOutboxChange(id: item.change.id, ledgerID: ledgerID, in: db) {
            return ApplyResult(applied: 0, skipped: 1, conflicts: 0)
        }

        try Self.validateForeignKeys(item.entity, expectedLedgerID: ledgerID, in: db)

        switch item.entity {
        case .ledger(let remote):
            return try applyRecord(remote, change: item.change, ledgerID: ledgerID, pushedEntityKeys: pushedEntityKeys, nowMs: nowMs, in: db)
        case .ledgerMember(let remote):
            return try applyRecord(remote, change: item.change, ledgerID: ledgerID, pushedEntityKeys: pushedEntityKeys, nowMs: nowMs, in: db)
        case .account(let remote):
            return try applyRecord(remote, change: item.change, ledgerID: ledgerID, pushedEntityKeys: pushedEntityKeys, nowMs: nowMs, in: db)
        case .category(let remote):
            return try applyRecord(remote, change: item.change, ledgerID: ledgerID, pushedEntityKeys: pushedEntityKeys, nowMs: nowMs, in: db)
        case .budget(let remote):
            return try applyRecord(remote, change: item.change, ledgerID: ledgerID, pushedEntityKeys: pushedEntityKeys, nowMs: nowMs, in: db)
        case .recurringRule(let remote):
            return try applyRecord(remote, change: item.change, ledgerID: ledgerID, pushedEntityKeys: pushedEntityKeys, nowMs: nowMs, in: db)
        case .transaction(var remote):
            // Local-only tables (`salary_records`, `import_batches`) never replicate across devices.
            remote.salaryRecordID = nil
            remote.importBatchID = nil
            return try applyRecord(
                remote,
                change: item.change,
                ledgerID: ledgerID,
                pushedEntityKeys: pushedEntityKeys,
                nowMs: nowMs,
                in: db,
                mergingLocalOnlyFields: { incoming, local in
                    var merged = incoming
                    merged.salaryRecordID = local.salaryRecordID
                    merged.importBatchID = local.importBatchID
                    return merged
                }
            )
        case .transactionSplit(let remote):
            return try applyRecord(remote, change: item.change, ledgerID: ledgerID, pushedEntityKeys: pushedEntityKeys, nowMs: nowMs, in: db)
        case .reimbursementLink(let remote):
            return try applyRecord(remote, change: item.change, ledgerID: ledgerID, pushedEntityKeys: pushedEntityKeys, nowMs: nowMs, in: db)
        }
    }

    private func applyRecord<T: SyncableRecord>(
        _ remote: T,
        change: OutboxChange,
        ledgerID: UUID,
        pushedEntityKeys: Set<EntityKey>,
        nowMs: Int64,
        in db: Database,
        mergingLocalOnlyFields: ((T, T) -> T)? = nil
    ) throws -> ApplyResult {
        guard let local = try T.filter(Column("id") == remote.id.uuidString).fetchOne(db) else {
            try remote.insert(db)
            return ApplyResult(applied: 1, skipped: 0, conflicts: 0)
        }

        if local.syncLedgerID != ledgerID {
            throw SyncEngineError.crossLedgerMismatch(expected: ledgerID, actual: local.syncLedgerID)
        }

        if remote.updatedAt == local.updatedAt
            && remote.updatedBy == local.updatedBy
            && remote.deletedAt == local.deletedAt
            && remote.syncVersion == local.syncVersion {
            return ApplyResult(applied: 0, skipped: 1, conflicts: 0)
        }

        let remoteTuple = (remote.updatedAt, remote.updatedBy.uuidString, remote.syncVersion)
        let localTuple = (local.updatedAt, local.updatedBy.uuidString, local.syncVersion)
        let remoteWins = remoteTuple > localTuple
            || (remoteTuple == localTuple && (remote.deletedAt ?? -1) > (local.deletedAt ?? -1))

        if remoteWins {
            let entityKey = EntityKey(entityType: change.entityType, entityID: remote.id)
            let hasUnsyncedLocal = try Self.hasUnsyncedOutbox(
                in: db,
                ledgerID: ledgerID,
                entityType: change.entityType,
                entityID: remote.id
            )
            let isConcurrent = hasUnsyncedLocal
                || (local.updatedBy != remote.updatedBy
                    && (pushedEntityKeys.contains(entityKey) || remote.syncVersion <= local.syncVersion))

            if isConcurrent {
                let conflict = SyncConflict(
                    ledgerID: ledgerID,
                    entityType: change.entityType.rawValue,
                    entityID: remote.id,
                    winningUpdatedAt: remote.updatedAt,
                    winningUpdatedBy: remote.updatedBy,
                    discardedPayloadJSON: try encodeSyncPayload(local),
                    resolved: false,
                    createdAt: nowMs
                )
                try conflict.insert(db)
            }

            let recordToSave = mergingLocalOnlyFields?(remote, local) ?? remote
            try recordToSave.update(db)
            return ApplyResult(applied: 1, skipped: 0, conflicts: isConcurrent ? 1 : 0)
        } else {
            let conflict = SyncConflict(
                ledgerID: ledgerID,
                entityType: change.entityType.rawValue,
                entityID: remote.id,
                winningUpdatedAt: local.updatedAt,
                winningUpdatedBy: local.updatedBy,
                discardedPayloadJSON: try encodeSyncPayload(remote),
                resolved: false,
                createdAt: nowMs
            )
            try conflict.insert(db)
            return ApplyResult(applied: 0, skipped: 1, conflicts: 1)
        }
    }

    private static func validateForeignKeys(
        _ entity: DecodedEntity,
        expectedLedgerID: UUID,
        in db: Database
    ) throws {
        switch entity {
        case .ledger, .ledgerMember, .account:
            break
        case .category(let category):
            try validateSameLedger(table: "categories", id: category.parentID, expectedLedgerID: expectedLedgerID, in: db)
        case .budget(let budget):
            try validateSameLedger(table: "categories", id: budget.categoryID, expectedLedgerID: expectedLedgerID, in: db)
        case .recurringRule(let rule):
            try validateSameLedger(table: "accounts", id: rule.accountID, expectedLedgerID: expectedLedgerID, in: db)
            try validateSameLedger(table: "accounts", id: rule.counterpartyAccountID, expectedLedgerID: expectedLedgerID, in: db)
            try validateSameLedger(table: "categories", id: rule.categoryID, expectedLedgerID: expectedLedgerID, in: db)
        case .transaction(let tx):
            try validateSameLedger(table: "accounts", id: tx.accountID, expectedLedgerID: expectedLedgerID, in: db)
            try validateSameLedger(table: "accounts", id: tx.counterpartyAccountID, expectedLedgerID: expectedLedgerID, in: db)
            try validateSameLedger(table: "categories", id: tx.categoryID, expectedLedgerID: expectedLedgerID, in: db)
            try validateSameLedger(table: "transactions", id: tx.parentTransactionID, expectedLedgerID: expectedLedgerID, in: db)
            try validateSameLedger(table: "transaction_splits", id: tx.parentSplitID, expectedLedgerID: expectedLedgerID, in: db)
        case .transactionSplit(let split):
            try validateSameLedger(table: "transactions", id: split.transactionID, expectedLedgerID: expectedLedgerID, in: db)
            try validateSameLedger(table: "categories", id: split.categoryID, expectedLedgerID: expectedLedgerID, in: db)
        case .reimbursementLink(let link):
            try validateSameLedger(table: "transactions", id: link.settlementTransactionID, expectedLedgerID: expectedLedgerID, in: db)
            try validateSameLedger(table: "transactions", id: link.expenseTransactionID, expectedLedgerID: expectedLedgerID, in: db)
        }
    }

    private static func validateSameLedger(
        table: String,
        id: UUID?,
        expectedLedgerID: UUID,
        in db: Database
    ) throws {
        guard let id else { return }
        guard let actualLedgerIDString = try String.fetchOne(
            db,
            sql: "SELECT ledger_id FROM \(table) WHERE id = ?",
            arguments: [id.uuidString]
        ) else {
            return
        }
        guard let actualLedgerID = UUID(uuidString: actualLedgerIDString) else {
            throw SyncEngineError.invalidPayload(entityType: table, entityID: id)
        }
        guard actualLedgerID == expectedLedgerID else {
            throw SyncEngineError.crossLedgerMismatch(expected: expectedLedgerID, actual: actualLedgerID)
        }
    }

    private static func isLocalOutboxChange(
        id: UUID,
        ledgerID: UUID,
        in db: Database
    ) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
            SELECT EXISTS(
                SELECT 1 FROM sync_outbox
                WHERE id = ? AND ledger_id = ?
            )
            """,
            arguments: [id.uuidString, ledgerID.uuidString]
        ) ?? false
    }

    private static func hasUnsyncedOutbox(
        in db: Database,
        ledgerID: UUID,
        entityType: SyncableEntityType,
        entityID: UUID
    ) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
            SELECT EXISTS(
                SELECT 1 FROM sync_outbox
                WHERE ledger_id = ? AND entity_type = ? AND entity_id = ? AND synced_at IS NULL
            )
            """,
            arguments: [ledgerID.uuidString, entityType.rawValue, entityID.uuidString]
        ) ?? false
    }

    // MARK: - Conflict Restoration

    private func restoreSnapshot(
        entityType: SyncableEntityType,
        conflict: SyncConflict,
        actorID: UUID,
        in db: Database
    ) throws {
        switch entityType {
        case .ledger:
            try restoreRecord(Ledger.self, entityType: entityType, conflict: conflict, actorID: actorID, in: db)
        case .ledgerMember:
            try restoreRecord(LedgerMember.self, entityType: entityType, conflict: conflict, actorID: actorID, in: db)
        case .account:
            try restoreRecord(Account.self, entityType: entityType, conflict: conflict, actorID: actorID, in: db)
        case .category:
            try restoreRecord(Category.self, entityType: entityType, conflict: conflict, actorID: actorID, in: db)
        case .budget:
            try restoreRecord(Budget.self, entityType: entityType, conflict: conflict, actorID: actorID, in: db)
        case .recurringRule:
            try restoreRecord(RecurringRule.self, entityType: entityType, conflict: conflict, actorID: actorID, in: db)
        case .transaction:
            try restoreTransactionSnapshot(conflict: conflict, actorID: actorID, in: db)
        case .transactionSplit:
            try restoreRecord(TransactionSplit.self, entityType: entityType, conflict: conflict, actorID: actorID, in: db)
        case .reimbursementLink:
            try restoreRecord(ReimbursementLink.self, entityType: entityType, conflict: conflict, actorID: actorID, in: db)
        }
    }

    private func restoreTransactionSnapshot(
        conflict: SyncConflict,
        actorID: UUID,
        in db: Database
    ) throws {
        var tx: Transaction
        do {
            tx = try JSONDecoder().decode(Transaction.self, from: Data(conflict.discardedPayloadJSON.utf8))
        } catch {
            throw SyncEngineError.invalidPayload(entityType: conflict.entityType, entityID: conflict.entityID)
        }
        guard tx.ledgerID == conflict.ledgerID else {
            throw SyncEngineError.crossLedgerMismatch(expected: conflict.ledgerID, actual: tx.ledgerID)
        }
        guard tx.id == conflict.entityID else {
            throw SyncEngineError.invalidPayload(entityType: conflict.entityType, entityID: conflict.entityID)
        }

        let existing = try Transaction.filter(Column("id") == tx.id.uuidString).fetchOne(db)
        if let existing {
            tx.salaryRecordID = existing.salaryRecordID
            tx.importBatchID = existing.importBatchID
        } else {
            if let salaryRecordID = tx.salaryRecordID {
                let exists = try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM salary_records WHERE id = ?)",
                    arguments: [salaryRecordID.uuidString]
                ) ?? false
                if !exists { tx.salaryRecordID = nil }
            }
            if let importBatchID = tx.importBatchID {
                let exists = try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM import_batches WHERE id = ?)",
                    arguments: [importBatchID.uuidString]
                ) ?? false
                if !exists { tx.importBatchID = nil }
            }
        }

        try persistRestored(
            tx,
            entityType: .transaction,
            conflict: conflict,
            actorID: actorID,
            in: db,
            sanitizingForOutbox: { restored in
                var outbound = restored
                outbound.salaryRecordID = nil
                outbound.importBatchID = nil
                return outbound
            }
        )
    }

    private func restoreRecord<T: SyncableRecord>(
        _ type: T.Type,
        entityType: SyncableEntityType,
        conflict: SyncConflict,
        actorID: UUID,
        in db: Database
    ) throws {
        let decoded: T
        do {
            decoded = try JSONDecoder().decode(T.self, from: Data(conflict.discardedPayloadJSON.utf8))
        } catch {
            throw SyncEngineError.invalidPayload(entityType: conflict.entityType, entityID: conflict.entityID)
        }
        guard decoded.syncLedgerID == conflict.ledgerID else {
            throw SyncEngineError.crossLedgerMismatch(expected: conflict.ledgerID, actual: decoded.syncLedgerID)
        }
        guard decoded.id == conflict.entityID else {
            throw SyncEngineError.invalidPayload(entityType: conflict.entityType, entityID: conflict.entityID)
        }
        try persistRestored(decoded, entityType: entityType, conflict: conflict, actorID: actorID, in: db)
    }

    private func persistRestored<T: SyncableRecord>(
        _ record: T,
        entityType: SyncableEntityType,
        conflict: SyncConflict,
        actorID: UUID,
        in db: Database,
        sanitizingForOutbox: ((T) -> T)? = nil
    ) throws {
        let existing = try T.filter(Column("id") == record.id.uuidString).fetchOne(db)
        let nowMs = max(currentTimestampMs(), max(existing?.updatedAt ?? 0, conflict.winningUpdatedAt) + 1)

        var restored = record
        restored.updatedAt = nowMs
        restored.updatedBy = actorID
        restored.syncVersion = max(existing?.syncVersion ?? 0, record.syncVersion) + 1

        if existing != nil {
            try restored.update(db)
        } else {
            try restored.insert(db)
        }

        let outbound = sanitizingForOutbox?(restored) ?? restored
        try SyncOutboxWriter.record(
            db,
            entityType: entityType,
            entityID: restored.id,
            ledgerID: restored.syncLedgerID,
            operation: .update,
            payloadJSON: encodeSyncPayload(outbound),
            nowMs: nowMs
        )
    }
}
