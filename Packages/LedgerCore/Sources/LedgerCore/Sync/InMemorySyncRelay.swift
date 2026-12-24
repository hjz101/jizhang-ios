import Foundation

public actor InMemorySyncRelay {
    private struct RelayEntry {
        let sequence: Int64
        let originDeviceID: String
        let change: OutboxChange
    }

    private var logsByLedger: [UUID: [RelayEntry]] = [:]
    private var seenChangeIDsByLedger: [UUID: Set<UUID>] = [:]
    private var nextSequenceByLedger: [UUID: Int64] = [:]

    public init() {}

    public func push(
        ledgerID: UUID,
        fromDeviceID: String,
        changes: [OutboxChange]
    ) -> SyncPushResult {
        var entries = logsByLedger[ledgerID] ?? []
        var seen = seenChangeIDsByLedger[ledgerID] ?? []
        var nextSeq = nextSequenceByLedger[ledgerID] ?? 1
        var acknowledged: [UUID] = []
        acknowledged.reserveCapacity(changes.count)

        for change in changes where change.ledgerID == ledgerID {
            acknowledged.append(change.id)
            guard !seen.contains(change.id) else { continue }
            seen.insert(change.id)
            entries.append(RelayEntry(sequence: nextSeq, originDeviceID: fromDeviceID, change: change))
            nextSeq += 1
        }

        logsByLedger[ledgerID] = entries
        seenChangeIDsByLedger[ledgerID] = seen
        nextSequenceByLedger[ledgerID] = nextSeq

        let latestCursor = entries.last.map { String($0.sequence) }
        return SyncPushResult(acknowledgedChangeIDs: acknowledged, newCursor: latestCursor)
    }

    public func pull(
        ledgerID: UUID,
        forDeviceID: String,
        since cursor: String?,
        includeSelfEchoes: Bool = false
    ) -> SyncPullResult {
        let sinceSequence = cursor.flatMap(Int64.init) ?? 0
        let entries = logsByLedger[ledgerID] ?? []
        let unseen = entries.filter { $0.sequence > sinceSequence }
        let delivered = unseen
            .filter { includeSelfEchoes || $0.originDeviceID != forDeviceID }
            .map(\.change)
        let nextCursor = unseen.last.map { String($0.sequence) } ?? cursor
        return SyncPullResult(remoteChanges: delivered, nextCursor: nextCursor)
    }
}

public struct MockSyncAdapter: SyncAdapter {
    public let relay: InMemorySyncRelay
    public let deviceID: String
    public let adapterID: String
    public let includeSelfEchoes: Bool
    private let transformPulledChanges: (@Sendable ([OutboxChange]) -> [OutboxChange])?

    public init(
        relay: InMemorySyncRelay,
        deviceID: String,
        adapterID: String = "in_memory_relay",
        includeSelfEchoes: Bool = false,
        transformPulledChanges: (@Sendable ([OutboxChange]) -> [OutboxChange])? = nil
    ) {
        self.relay = relay
        self.deviceID = deviceID
        self.adapterID = adapterID
        self.includeSelfEchoes = includeSelfEchoes
        self.transformPulledChanges = transformPulledChanges
    }

    public func push(ledgerID: UUID, changes: [OutboxChange]) async throws -> SyncPushResult {
        await relay.push(ledgerID: ledgerID, fromDeviceID: deviceID, changes: changes)
    }

    public func pull(ledgerID: UUID, since cursor: String?) async throws -> SyncPullResult {
        let result = await relay.pull(
            ledgerID: ledgerID,
            forDeviceID: deviceID,
            since: cursor,
            includeSelfEchoes: includeSelfEchoes
        )
        guard let transformPulledChanges else { return result }
        return SyncPullResult(
            remoteChanges: transformPulledChanges(result.remoteChanges),
            nextCursor: result.nextCursor
        )
    }
}
