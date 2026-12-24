import Foundation
import GRDB
import Testing
@testable import LedgerCore

private actor FailingSyncAdapter: SyncAdapter {
    nonisolated let adapterID: String
    private var shouldFailPush: Bool
    private let errorToThrow: TestPushError

    struct TestPushError: Error, Sendable, Equatable, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    init(adapterID: String = "flaky_relay", shouldFailPush: Bool = true, message: String = "network_timeout") {
        self.adapterID = adapterID
        self.shouldFailPush = shouldFailPush
        self.errorToThrow = TestPushError(message: message)
    }

    func setShouldFailPush(_ value: Bool) {
        shouldFailPush = value
    }

    func push(ledgerID: UUID, changes: [OutboxChange]) async throws -> SyncPushResult {
        if shouldFailPush {
            throw errorToThrow
        }
        return SyncPushResult(
            acknowledgedChangeIDs: changes.map(\.id),
            newCursor: String(changes.count)
        )
    }

    func pull(ledgerID: UUID, since cursor: String?) async throws -> SyncPullResult {
        SyncPullResult(remoteChanges: [], nextCursor: cursor)
    }
}

private struct StaticPullSyncAdapter: SyncAdapter {
    let adapterID: String
    let remoteChanges: [OutboxChange]
    let nextCursor: String?

    init(adapterID: String = "static_pull", remoteChanges: [OutboxChange], nextCursor: String? = "1") {
        self.adapterID = adapterID
        self.remoteChanges = remoteChanges
        self.nextCursor = nextCursor
    }

    func push(ledgerID: UUID, changes: [OutboxChange]) async throws -> SyncPushResult {
        SyncPushResult(acknowledgedChangeIDs: changes.map(\.id), newCursor: nil)
    }

    func pull(ledgerID: UUID, since cursor: String?) async throws -> SyncPullResult {
        SyncPullResult(remoteChanges: remoteChanges, nextCursor: nextCursor)
    }
}

private func makeUTCDateMs(year: Int, month: Int, day: Int, hour: Int = 12) -> Int64 {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    return Int64((date.timeIntervalSince1970 * 1000).rounded())
}

private func makeUTCCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

private func balancesByAccountID(_ db: DatabaseManager, ledgerID: UUID) throws -> [UUID: Int64] {
    let snapshots = try AccountRepository(database: db).listAccountBalances(
        ledgerID: ledgerID,
        includeArchived: true
    )
    return Dictionary(uniqueKeysWithValues: snapshots.map { ($0.account.id, $0.balanceMinor) })
}

@Test func dualDeviceFullLifecyclePushPullConvergesBalancesWithoutEchoLoop() async throws {
    let dbA = try DatabaseManager.inMemory()
    let dbB = try DatabaseManager.inMemory()
    let syncEngineA = SyncEngine(database: dbA)
    let syncEngineB = SyncEngine(database: dbB)
    let relay = InMemorySyncRelay()

    let userA = UUID()
    let adapterA = MockSyncAdapter(relay: relay, deviceID: "device-a", adapterID: "relay")
    let adapterB = MockSyncAdapter(
        relay: relay,
        deviceID: "device-b",
        adapterID: "relay",
        transformPulledChanges: { $0.reversed() }
    )

    // Verify bootstrapDefaultPersonalLedger seeds full Codable JSON in sync_outbox.
    let personalCtx = try dbA.bootstrapDefaultPersonalLedger(localUserID: userA)
    let seedPayloads = try await dbA.reader.read { db -> [(entityType: String, payloadJSON: String)] in
        try Row.fetchAll(
            db,
            sql: "SELECT entity_type, payload_json FROM sync_outbox WHERE ledger_id = ?",
            arguments: [personalCtx.ledgerID.uuidString]
        ).map { row in
            (entityType: row["entity_type"], payloadJSON: row["payload_json"])
        }
    }
    let decoder = JSONDecoder()
    #expect(!seedPayloads.isEmpty)
    for row in seedPayloads {
        let entityTypeRaw = row.entityType
        let data = Data(row.payloadJSON.utf8)
        switch SyncableEntityType(rawValue: entityTypeRaw) {
        case .ledger:
            _ = try decoder.decode(Ledger.self, from: data)
        case .ledgerMember:
            _ = try decoder.decode(LedgerMember.self, from: data)
        case .account:
            _ = try decoder.decode(Account.self, from: data)
        case .category:
            _ = try decoder.decode(Category.self, from: data)
        default:
            Issue.record("Unexpected seed entity_type: \(entityTypeRaw)")
        }
    }

    // Device A creates a sharedReserved ledger with accounts, child category, split+reimbursable expense,
    // partial refund (including one against a split), settlement, budget, and recurring rule.
    let ledgerRepoA = LedgerRepository(database: dbA)
    let accountRepoA = AccountRepository(database: dbA)
    let txRepoA = TransactionRepository(database: dbA)
    let budgetRepoA = BudgetRepository(database: dbA)
    let recurringRepoA = RecurringRuleRepository(database: dbA, calendar: makeUTCCalendar())
    let insightsA = InsightsService(database: dbA, calendar: makeUTCCalendar())

    let sharedLedger = try ledgerRepoA.createLedger(name: "共同账本", kind: .sharedReserved, ownerID: userA)
    let categoriesA = try ledgerRepoA.listCategories(ledgerID: sharedLedger.id)
    let foodCategory = try #require(categoriesA.first { $0.direction == .expense && $0.name == "餐饮" })
    let shoppingCategory = try #require(categoriesA.first { $0.direction == .expense && $0.name == "购物" })
    let coffeeSubCategory = try ledgerRepoA.createCategory(
        ledgerID: sharedLedger.id,
        parentID: foodCategory.id,
        name: "咖啡",
        icon: "cup.and.saucer.fill",
        colorToken: "brown",
        direction: .expense,
        actorID: userA
    )

    let bank = try accountRepoA.createAccount(
        CreateAccountInput(
            ledgerID: sharedLedger.id,
            name: "招行储蓄卡",
            type: .debitCard,
            initialBalanceMinor: 500_000,
            actorID: userA
        )
    )
    let card = try accountRepoA.createAccount(
        CreateAccountInput(
            ledgerID: sharedLedger.id,
            name: "招商信用卡",
            type: .creditCard,
            initialBalanceMinor: 0,
            creditLimitMinor: 1_000_000,
            statementDay: 5,
            repaymentRuleType: .daysAfterStatement,
            repaymentDayValue: 20,
            actorID: userA
        )
    )

    let expenseDate = makeUTCDateMs(year: 2026, month: 5, day: 10)
    let refundDate = makeUTCDateMs(year: 2026, month: 5, day: 12)
    let settleDate = makeUTCDateMs(year: 2026, month: 5, day: 20)

    let splitExpense = try txRepoA.createExpense(
        CreateExpenseInput(
            ledgerID: sharedLedger.id,
            accountID: card.id,
            categoryID: nil,
            amountMinor: 30_000,
            reimbursableMinor: 20_000,
            splits: [
                SplitInput(categoryID: coffeeSubCategory.id, amountMinor: 10_000, reimbursableMinor: 5_000, note: "团队咖啡"),
                SplitInput(categoryID: shoppingCategory.id, amountMinor: 20_000, reimbursableMinor: 15_000, note: "办公用品")
            ],
            occurredAtMs: expenseDate,
            merchant: "山姆",
            note: "团建采购",
            actorID: userA
        )
    )
    let firstSplit = try #require(splitExpense.splits.first)

    // Partial refund referencing parent_split_id tests FK ordering: split must exist before split-refund.
    _ = try txRepoA.createRefund(
        CreateRefundInput(
            parentTransactionID: splitExpense.transaction.id,
            parentSplitID: firstSplit.id,
            accountID: card.id,
            amountMinor: 4_000,
            reimbursableOffsetMinor: 2_000,
            occurredAtMs: refundDate,
            note: "退掉部分咖啡",
            actorID: userA
        )
    )

    _ = try txRepoA.settleReimbursements(
        SettleReimbursementsInput(
            ledgerID: sharedLedger.id,
            accountID: bank.id,
            allocations: [ReimbursementAllocationInput(expenseID: splitExpense.transaction.id, settledMinor: 10_000)],
            occurredAtMs: settleDate,
            note: "报销到账",
            actorID: userA
        )
    )

    let budget = Budget(
        ledgerID: sharedLedger.id,
        categoryID: nil,
        period: .monthly,
        yearMonth: "2026-05",
        limitMinor: 400_000,
        createdBy: userA,
        updatedBy: userA,
        createdAt: expenseDate,
        updatedAt: expenseDate
    )
    try budgetRepoA.upsertBudget(budget, actorID: userA)

    let rule = try recurringRepoA.createRule(
        CreateRecurringRuleInput(
            ledgerID: sharedLedger.id,
            title: "房租",
            kind: .expense,
            frequency: .monthly,
            nextDueAt: makeUTCDateMs(year: 2026, month: 5, day: 31),
            amountMinor: 350_000,
            accountID: bank.id,
            categoryID: foodCategory.id,
            autoPost: false,
            note: "每月月底",
            actorID: userA
        )
    )

    let pendingBeforePushA = try syncEngineA.pendingOutboxCount(ledgerID: sharedLedger.id)
    #expect(pendingBeforePushA > 0)

    let pushSummaryA = try await syncEngineA.sync(ledgerID: sharedLedger.id, adapter: adapterA)
    #expect(pushSummaryA.pushedCount == pendingBeforePushA)
    #expect(pushSummaryA.pulledCount == 0)
    #expect(try syncEngineA.pendingOutboxCount(ledgerID: sharedLedger.id) == 0)

    // Device B pulls in reversed order on a completely fresh DB.
    let pullSummaryB = try await syncEngineB.sync(ledgerID: sharedLedger.id, adapter: adapterB)
    #expect(pullSummaryB.pulledCount == pendingBeforePushA)
    #expect(pullSummaryB.appliedCount == pendingBeforePushA)
    #expect(pullSummaryB.conflictCount == 0)
    #expect(pullSummaryB.newCursor != nil)

    // Critical echo-loop invariant: applying remote changes emits 0 outbox rows on Device B.
    let outboxCountB = try await dbB.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox WHERE ledger_id = ?", arguments: [sharedLedger.id.uuidString]) ?? -1
    }
    #expect(outboxCountB == 0)
    #expect(try syncEngineB.pendingOutboxCount(ledgerID: sharedLedger.id) == 0)

    // Verify account balances, monthly summary, budgets, and recurring rule (including anchorDay) match exactly.
    #expect(try balancesByAccountID(dbB, ledgerID: sharedLedger.id) == balancesByAccountID(dbA, ledgerID: sharedLedger.id))

    let insightsB = InsightsService(database: dbB, calendar: makeUTCCalendar())
    let summaryA = try insightsA.monthlySummary(ledgerID: sharedLedger.id, year: 2026, month: 5, refundMode: .byOccurrenceMonth)
    let summaryB = try insightsB.monthlySummary(ledgerID: sharedLedger.id, year: 2026, month: 5, refundMode: .byOccurrenceMonth)
    #expect(summaryB == summaryA)

    let rulesB = try RecurringRuleRepository(database: dbB, calendar: makeUTCCalendar()).listRules(ledgerID: sharedLedger.id)
    #expect(rulesB.count == 1)
    #expect(rulesB[0].id == rule.id)
    #expect(rulesB[0].anchorDay == 31)

    let budgetB = try BudgetRepository(database: dbB).listBudgets(ledgerID: sharedLedger.id, yearMonth: "2026-05")
    #expect(budgetB.count == 1)
    #expect(budgetB[0].limitMinor == 400_000)

    // Self-echo idempotency: pulling A's own changes back into A skips everything with 0 conflicts and 0 new outbox rows.
    let selfEchoAdapterA = MockSyncAdapter(relay: relay, deviceID: "device-a", adapterID: "relay_echo", includeSelfEchoes: true)
    let echoSummaryA = try await syncEngineA.sync(ledgerID: sharedLedger.id, adapter: selfEchoAdapterA)
    #expect(echoSummaryA.pulledCount == pendingBeforePushA)
    #expect(echoSummaryA.appliedCount == 0)
    #expect(echoSummaryA.skippedCount == pendingBeforePushA)
    #expect(echoSummaryA.conflictCount == 0)
    #expect(try syncEngineA.pendingOutboxCount(ledgerID: sharedLedger.id) == 0)

    // Cursor persisted on Device B.
    let cursorB = try syncEngineB.lastCursor(ledgerID: sharedLedger.id, adapterID: "relay")
    #expect(cursorB?.cursor == pullSummaryB.newCursor)
}

@Test func editAndSoftDeletePropagateCleanlyAcrossDevices() async throws {
    let dbA = try DatabaseManager.inMemory()
    let dbB = try DatabaseManager.inMemory()
    let syncA = SyncEngine(database: dbA)
    let syncB = SyncEngine(database: dbB)
    let relay = InMemorySyncRelay()
    let adapterA = MockSyncAdapter(relay: relay, deviceID: "device-a", adapterID: "relay")
    let adapterB = MockSyncAdapter(relay: relay, deviceID: "device-b", adapterID: "relay")

    let userA = UUID()
    let ledger = try LedgerRepository(database: dbA).createLedger(name: "共享", kind: .sharedReserved, ownerID: userA)
    let food = try #require(LedgerRepository(database: dbA).listCategories(ledgerID: ledger.id).first { $0.name == "餐饮" })
    let cash = try AccountRepository(database: dbA).createAccount(
        CreateAccountInput(ledgerID: ledger.id, name: "现金", type: .cash, initialBalanceMinor: 100_000, actorID: userA)
    )
    let txRepoA = TransactionRepository(database: dbA)
    let dateMs = makeUTCDateMs(year: 2026, month: 6, day: 1)

    let txKeep = try txRepoA.createExpense(
        CreateExpenseInput(ledgerID: ledger.id, accountID: cash.id, categoryID: food.id, amountMinor: 5_000, occurredAtMs: dateMs, note: "午饭", actorID: userA)
    ).transaction
    let txDelete = try txRepoA.createExpense(
        CreateExpenseInput(ledgerID: ledger.id, accountID: cash.id, categoryID: food.id, amountMinor: 3_000, occurredAtMs: dateMs, note: "饮料", actorID: userA)
    ).transaction

    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)
    _ = try await syncB.sync(ledgerID: ledger.id, adapter: adapterB)
    #expect(try balancesByAccountID(dbB, ledgerID: ledger.id)[cash.id] == 92_000)

    _ = try txRepoA.updateTransaction(
        UpdateTransactionInput(
            transactionID: txKeep.id,
            amountMinor: 6_500,
            occurredAtMs: dateMs,
            accountID: cash.id,
            categoryID: food.id,
            note: "午饭加蛋",
            actorID: userA
        )
    )
    try txRepoA.softDeleteTransaction(id: txDelete.id, actorID: userA)

    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)
    let pullB = try await syncB.sync(ledgerID: ledger.id, adapter: adapterB)
    #expect(pullB.appliedCount == 2)
    #expect(pullB.conflictCount == 0)
    #expect(try balancesByAccountID(dbB, ledgerID: ledger.id)[cash.id] == 93_500)

    let keptOnB = try await dbB.reader.read { db in
        try Transaction.filter(Column("id") == txKeep.id.uuidString).fetchOne(db)
    }
    let deletedOnB = try await dbB.reader.read { db in
        try Transaction.filter(Column("id") == txDelete.id.uuidString).fetchOne(db)
    }
    #expect(keptOnB?.amountMinor == 6_500)
    #expect(keptOnB?.note == "午饭加蛋")
    #expect(deletedOnB?.deletedAt != nil)
}

@Test func concurrentOfflineEditsResolveDeterministicallyByLWWArchiveConflictAndRestorePropagates() async throws {
    let dbA = try DatabaseManager.inMemory()
    let dbB = try DatabaseManager.inMemory()
    let syncA = SyncEngine(database: dbA)
    let syncB = SyncEngine(database: dbB)
    let relay = InMemorySyncRelay()
    let adapterA = MockSyncAdapter(relay: relay, deviceID: "device-a", adapterID: "relay")
    let adapterB = MockSyncAdapter(relay: relay, deviceID: "device-b", adapterID: "relay")

    // Choose UUIDs so winner tie-break is deterministic if timestamps ever collide.
    let userA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    let userB = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    let ledger = try LedgerRepository(database: dbA).createLedger(name: "情侣账本", kind: .sharedReserved, ownerID: userA)
    let food = try #require(LedgerRepository(database: dbA).listCategories(ledgerID: ledger.id).first { $0.name == "餐饮" })
    let card = try AccountRepository(database: dbA).createAccount(
        CreateAccountInput(ledgerID: ledger.id, name: "联名卡", type: .debitCard, initialBalanceMinor: 50_000, actorID: userA)
    )
    let dateMs = makeUTCDateMs(year: 2026, month: 6, day: 15)
    let tx = try TransactionRepository(database: dbA).createExpense(
        CreateExpenseInput(ledgerID: ledger.id, accountID: card.id, categoryID: food.id, amountMinor: 10_000, occurredAtMs: dateMs, note: "初始", actorID: userA)
    ).transaction

    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)
    _ = try await syncB.sync(ledgerID: ledger.id, adapter: adapterB)

    // Simulate concurrent offline edits with explicit timestamps (B wins by later updatedAt).
    let baseTime = tx.updatedAt + 1_000
    try await dbA.writer.write { db in
        var localA = try #require(try Transaction.filter(Column("id") == tx.id.uuidString).fetchOne(db))
        localA.amountMinor = 12_000
        localA.note = "A修改"
        localA.updatedAt = baseTime
        localA.updatedBy = userA
        localA.syncVersion += 1
        try localA.update(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: localA.id,
            ledgerID: ledger.id,
            operation: .update,
            payloadJSON: try encodeSyncPayload(localA),
            nowMs: localA.updatedAt
        )
    }

    try await dbB.writer.write { db in
        var localB = try #require(try Transaction.filter(Column("id") == tx.id.uuidString).fetchOne(db))
        localB.amountMinor = 18_000
        localB.note = "B修改"
        localB.updatedAt = baseTime + 500
        localB.updatedBy = userB
        localB.syncVersion += 1
        try localB.update(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: localB.id,
            ledgerID: ledger.id,
            operation: .update,
            payloadJSON: try encodeSyncPayload(localB),
            nowMs: localB.updatedAt
        )
    }

    // Both push, then both pull.
    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)
    _ = try await syncB.sync(ledgerID: ledger.id, adapter: adapterB)
    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)

    let txOnA = try #require(try await dbA.reader.read { db in try Transaction.filter(Column("id") == tx.id.uuidString).fetchOne(db) })
    let txOnB = try #require(try await dbB.reader.read { db in try Transaction.filter(Column("id") == tx.id.uuidString).fetchOne(db) })
    #expect(txOnA.amountMinor == 18_000)
    #expect(txOnA.note == "B修改")
    #expect(txOnB.amountMinor == 18_000)
    #expect(txOnB.note == "B修改")

    // Both devices archive the losing snapshot (A's edit) as an unresolved conflict.
    let conflictsA = try syncA.listConflicts(ledgerID: ledger.id, includeResolved: false)
    let conflictsB = try syncB.listConflicts(ledgerID: ledger.id, includeResolved: false)
    #expect(conflictsA.count == 1)
    #expect(conflictsB.count == 1)
    #expect(conflictsA[0].winningUpdatedBy == userB)
    #expect(conflictsB[0].winningUpdatedBy == userB)
    let discardedA = try JSONDecoder().decode(Transaction.self, from: Data(conflictsA[0].discardedPayloadJSON.utf8))
    #expect(discardedA.amountMinor == 12_000)
    #expect(discardedA.note == "A修改")

    // Restoring discarded snapshot on A bumps updatedAt/syncVersion, marks resolved, and propagates to B.
    try syncA.resolveConflict(id: conflictsA[0].id, choice: .restoreDiscardedSnapshot, actorID: userA)
    #expect(try syncA.listConflicts(ledgerID: ledger.id, includeResolved: false).isEmpty)
    #expect(try syncA.listConflicts(ledgerID: ledger.id, includeResolved: true).first?.resolved == true)
    #expect(throws: SyncEngineError.conflictAlreadyResolved(conflictsA[0].id)) {
        try syncA.resolveConflict(id: conflictsA[0].id, choice: .keepCurrentWinner, actorID: userA)
    }
    let unknownID = UUID()
    #expect(throws: SyncEngineError.conflictNotFound(unknownID)) {
        try syncA.resolveConflict(id: unknownID, choice: .keepCurrentWinner, actorID: userA)
    }

    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)
    _ = try await syncB.sync(ledgerID: ledger.id, adapter: adapterB)

    let restoredA = try #require(try await dbA.reader.read { db in try Transaction.filter(Column("id") == tx.id.uuidString).fetchOne(db) })
    let restoredB = try #require(try await dbB.reader.read { db in try Transaction.filter(Column("id") == tx.id.uuidString).fetchOne(db) })
    #expect(restoredA.amountMinor == 12_000)
    #expect(restoredA.note == "A修改")
    #expect(restoredA.syncVersion > txOnA.syncVersion)
    #expect(restoredA.updatedAt > txOnA.updatedAt)
    #expect(restoredB.amountMinor == 12_000)
    #expect(restoredB.note == "A修改")
    #expect(restoredB.syncVersion == restoredA.syncVersion)
    #expect(try balancesByAccountID(dbB, ledgerID: ledger.id) == balancesByAccountID(dbA, ledgerID: ledger.id))

    // Equal updatedAt tie-break resolves deterministically by updatedBy.uuidString (userB > userA).
    let tieTime = restoredA.updatedAt + 1_000
    let tieVersion = restoredA.syncVersion + 1
    try await dbA.writer.write { db in
        var localA = try #require(try Transaction.filter(Column("id") == tx.id.uuidString).fetchOne(db))
        localA.amountMinor = 13_000
        localA.note = "A同戳"
        localA.updatedAt = tieTime
        localA.updatedBy = userA
        localA.syncVersion = tieVersion
        try localA.update(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: localA.id,
            ledgerID: ledger.id,
            operation: .update,
            payloadJSON: try encodeSyncPayload(localA),
            nowMs: tieTime
        )
    }
    try await dbB.writer.write { db in
        var localB = try #require(try Transaction.filter(Column("id") == tx.id.uuidString).fetchOne(db))
        localB.amountMinor = 19_000
        localB.note = "B同戳"
        localB.updatedAt = tieTime
        localB.updatedBy = userB
        localB.syncVersion = tieVersion
        try localB.update(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: localB.id,
            ledgerID: ledger.id,
            operation: .update,
            payloadJSON: try encodeSyncPayload(localB),
            nowMs: tieTime
        )
    }

    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)
    _ = try await syncB.sync(ledgerID: ledger.id, adapter: adapterB)
    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)

    let tieA = try #require(try await dbA.reader.read { db in try Transaction.filter(Column("id") == tx.id.uuidString).fetchOne(db) })
    let tieB = try #require(try await dbB.reader.read { db in try Transaction.filter(Column("id") == tx.id.uuidString).fetchOne(db) })
    #expect(tieA.amountMinor == 19_000)
    #expect(tieA.note == "B同戳")
    #expect(tieB.amountMinor == 19_000)
    #expect(tieB.note == "B同戳")
    #expect(try syncA.listConflicts(ledgerID: ledger.id, includeResolved: false).count == 1)
    #expect(try syncB.listConflicts(ledgerID: ledger.id, includeResolved: false).count == 2)
}

@Test func pushFailureIncrementsAttemptCountAndRecordsErrorWithoutLosingOutbox() async throws {
    let db = try DatabaseManager.inMemory()
    let syncEngine = SyncEngine(database: db)
    let user = UUID()
    let ledger = try LedgerRepository(database: db).createLedger(name: "重试测试", kind: .sharedReserved, ownerID: user)
    let pendingInitial = try syncEngine.pendingOutboxCount(ledgerID: ledger.id)
    #expect(pendingInitial > 0)

    let flaky = FailingSyncAdapter(shouldFailPush: true, message: "relay_503")
    do {
        _ = try await syncEngine.sync(ledgerID: ledger.id, adapter: flaky)
        Issue.record("Expected FailingSyncAdapter to throw")
    } catch {
        #expect(String(describing: error).contains("relay_503"))
    }

    let rowsAfterFail = try await db.reader.read { db -> [(attemptCount: Int, lastError: String?, syncedAt: Int64?)] in
        try Row.fetchAll(
            db,
            sql: "SELECT attempt_count, last_error, synced_at FROM sync_outbox WHERE ledger_id = ?",
            arguments: [ledger.id.uuidString]
        ).map { row in
            (
                attemptCount: row["attempt_count"],
                lastError: row["last_error"],
                syncedAt: row["synced_at"]
            )
        }
    }
    #expect(rowsAfterFail.count == pendingInitial)
    for row in rowsAfterFail {
        #expect(row.attemptCount == 1)
        #expect(row.lastError?.contains("relay_503") == true)
        #expect(row.syncedAt == nil)
    }
    #expect(try syncEngine.pendingOutboxCount(ledgerID: ledger.id) == pendingInitial)

    await flaky.setShouldFailPush(false)
    let retrySummary = try await syncEngine.sync(ledgerID: ledger.id, adapter: flaky)
    #expect(retrySummary.pushedCount == pendingInitial)
    #expect(try syncEngine.pendingOutboxCount(ledgerID: ledger.id) == 0)

    let rowsAfterSuccess = try await db.reader.read { db -> [(lastError: String?, syncedAt: Int64?)] in
        try Row.fetchAll(
            db,
            sql: "SELECT last_error, synced_at FROM sync_outbox WHERE ledger_id = ?",
            arguments: [ledger.id.uuidString]
        ).map { row in
            (
                lastError: row["last_error"],
                syncedAt: row["synced_at"]
            )
        }
    }
    #expect(rowsAfterSuccess.count == pendingInitial)
    for row in rowsAfterSuccess {
        #expect(row.syncedAt != nil)
        #expect(row.lastError == nil)
    }
}

@Test func privateTablesAndCrossLedgerChangesNeverLeakAcrossSyncBoundary() async throws {
    let dbA = try DatabaseManager.inMemory()
    let dbB = try DatabaseManager.inMemory()
    let syncA = SyncEngine(database: dbA)
    let syncB = SyncEngine(database: dbB)
    let relay = InMemorySyncRelay()
    let adapterA = MockSyncAdapter(relay: relay, deviceID: "device-a", adapterID: "relay")
    let adapterB = MockSyncAdapter(relay: relay, deviceID: "device-b", adapterID: "relay")

    let userA = UUID()
    let personalCtx = try dbA.bootstrapDefaultPersonalLedger(localUserID: userA)
    let ledgerRepoA = LedgerRepository(database: dbA)
    let accountRepoA = AccountRepository(database: dbA)
    let personalFood = try #require(ledgerRepoA.listCategories(ledgerID: personalCtx.ledgerID).first { $0.name == "餐饮" })
    let personalBank = try accountRepoA.createAccount(
        CreateAccountInput(ledgerID: personalCtx.ledgerID, name: "个人工资卡", type: .debitCard, initialBalanceMinor: 0, actorID: userA)
    )
    let nowMs = makeUTCDateMs(year: 2026, month: 6, day: 10)

    // Write all private/local-only tables on Device A.
    let salaryRepo = SalaryRepository(database: dbA)
    let profile = SalaryProfile(
        ledgerID: personalCtx.ledgerID,
        paydayDay: 15,
        salaryAccountID: personalBank.id,
        baseSalaryMinor: 2_000_000,
        createdAt: nowMs,
        updatedAt: nowMs
    )
    _ = try salaryRepo.saveProfile(profile)
    let slip = try salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: personalCtx.ledgerID,
            yearMonth: "2026-06",
            payDateMs: nowMs,
            salaryAccountID: personalBank.id,
            baseSalaryMinor: 2_000_000,
            taxMinor: 100_000,
            actorID: userA
        )
    )

    let batchID = UUID()
    try await dbA.writer.write { db in
        try db.execute(
            sql: """
            INSERT INTO import_batches (
                id, ledger_id, source_platform, file_name, imported_count, skipped_duplicate_count,
                status, created_at, updated_at
            ) VALUES (?, ?, 'wechat', 'wechat.csv', 1, 0, 'completed', ?, ?)
            """,
            arguments: [batchID.uuidString, personalCtx.ledgerID.uuidString, nowMs, nowMs]
        )
    }
    _ = try MerchantRuleRepository(database: dbA).upsertRule(
        ledgerID: personalCtx.ledgerID,
        pattern: "瑞幸",
        matchType: .contains,
        targetCategoryID: personalFood.id
    )
    _ = try PendingInboxRepository(database: dbA).enqueue(
        ledgerID: personalCtx.ledgerID,
        draft: ParsedAutomationDraft(
            source: .bankSMS,
            kind: .expense,
            amountMinor: 1_900,
            occurredAtMs: nowMs,
            confidence: 90,
            rawText: "消费19元"
        )
    )
    _ = try ColumnMappingTemplateRepository(database: dbA).saveTemplate(
        name: "招商模板",
        fileFormat: "csv",
        mapping: GenericColumnMapping(dateColumn: "日期", amountColumn: "金额")
    )

    // Create a shared ledger on Device A and insert a transaction referencing a local-only import_batch_id
    // to verify remote apply strips local-only FKs so Device B succeeds under strict SQLite FKs.
    let sharedLedger = try ledgerRepoA.createLedger(name: "家庭账本", kind: .sharedReserved, ownerID: userA)
    let sharedFood = try #require(ledgerRepoA.listCategories(ledgerID: sharedLedger.id).first { $0.name == "餐饮" })
    let sharedCard = try accountRepoA.createAccount(
        CreateAccountInput(ledgerID: sharedLedger.id, name: "买菜卡", type: .debitCard, initialBalanceMinor: 20_000, actorID: userA)
    )
    let sharedBatchID = UUID()
    let sharedSalaryID = UUID()
    let importedTx = Transaction(
        ledgerID: sharedLedger.id,
        kind: .expense,
        amountMinor: 2_500,
        occurredAt: nowMs,
        accountID: sharedCard.id,
        categoryID: sharedFood.id,
        note: "导入消费",
        importBatchID: sharedBatchID,
        createdBy: userA,
        updatedBy: userA,
        createdAt: nowMs,
        updatedAt: nowMs
    )
    let salaryTx = Transaction(
        ledgerID: sharedLedger.id,
        kind: .income,
        amountMinor: 100_000,
        occurredAt: nowMs,
        accountID: sharedCard.id,
        note: "工资入账",
        salaryRecordID: sharedSalaryID,
        createdBy: userA,
        updatedBy: userA,
        createdAt: nowMs,
        updatedAt: nowMs
    )
    try await dbA.writer.write { db in
        try db.execute(
            sql: """
            INSERT INTO import_batches (
                id, ledger_id, source_platform, file_name, imported_count, skipped_duplicate_count,
                status, created_at, updated_at
            ) VALUES (?, ?, 'alipay', 'alipay.csv', 1, 0, 'completed', ?, ?)
            """,
            arguments: [sharedBatchID.uuidString, sharedLedger.id.uuidString, nowMs, nowMs]
        )
        try db.execute(
            sql: """
            INSERT INTO salary_records (
                id, ledger_id, year_month, pay_date_ms, salary_account_id,
                gross_minor, net_pay_minor, created_at, updated_at
            ) VALUES (?, ?, '2026-06', ?, ?, 100000, 100000, ?, ?)
            """,
            arguments: [sharedSalaryID.uuidString, sharedLedger.id.uuidString, nowMs, sharedCard.id.uuidString, nowMs, nowMs]
        )
        try importedTx.insert(db)
        try salaryTx.insert(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: importedTx.id,
            ledgerID: sharedLedger.id,
            operation: .insert,
            payloadJSON: try encodeSyncPayload(importedTx),
            nowMs: nowMs
        )
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: salaryTx.id,
            ledgerID: sharedLedger.id,
            operation: .insert,
            payloadJSON: try encodeSyncPayload(salaryTx),
            nowMs: nowMs
        )
    }

    // Sync shared ledger A -> B.
    _ = try await syncA.sync(ledgerID: sharedLedger.id, adapter: adapterA)
    let pullB = try await syncB.sync(ledgerID: sharedLedger.id, adapter: adapterB)
    #expect(pullB.appliedCount > 0)

    // Outbound push must sanitize private FK UUIDs before reaching the relay while leaving local outbox untouched.
    let relayChanges = await relay.pull(ledgerID: sharedLedger.id, forDeviceID: "audit-inspector", since: nil).remoteChanges
    let pushedTxChanges = relayChanges.filter { $0.entityType == .transaction }
    #expect(pushedTxChanges.count == 2)
    for change in pushedTxChanges {
        let object = try #require(
            JSONSerialization.jsonObject(with: Data(change.payloadJSON.utf8)) as? [String: Any]
        )
        #expect(object["salary_record_id"] == nil || object["salary_record_id"] is NSNull)
        #expect(object["import_batch_id"] == nil || object["import_batch_id"] is NSNull)
    }
    let localOutboxPayloads = try await dbA.reader.read { db in
        try String.fetchAll(
            db,
            sql: "SELECT payload_json FROM sync_outbox WHERE ledger_id = ? AND entity_type = 'transaction' AND entity_id IN (?, ?)",
            arguments: [sharedLedger.id.uuidString, importedTx.id.uuidString, salaryTx.id.uuidString]
        )
    }
    #expect(localOutboxPayloads.contains { $0.contains(sharedBatchID.uuidString) })
    #expect(localOutboxPayloads.contains { $0.contains(sharedSalaryID.uuidString) })

    // Verify zero private rows leaked and personal ledger is absent on Device B.
    let countsB = try await dbB.reader.read { db in
        (
            ledgers: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ledgers") ?? -1,
            salaryProfiles: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM salary_profiles") ?? -1,
            salaryRecords: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM salary_records") ?? -1,
            importBatches: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM import_batches") ?? -1,
            merchantRules: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM merchant_category_rules") ?? -1,
            inboxItems: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pending_inbox_items") ?? -1,
            templates: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM bank_mapping_templates") ?? -1,
            importedTxBatchID: try String.fetchOne(
                db,
                sql: "SELECT import_batch_id FROM transactions WHERE id = ?",
                arguments: [importedTx.id.uuidString]
            ),
            salaryTxRecordID: try String.fetchOne(
                db,
                sql: "SELECT salary_record_id FROM transactions WHERE id = ?",
                arguments: [salaryTx.id.uuidString]
            )
        )
    }
    #expect(countsB.ledgers == 1)
    #expect(countsB.salaryProfiles == 0)
    #expect(countsB.salaryRecords == 0)
    #expect(countsB.importBatches == 0)
    #expect(countsB.merchantRules == 0)
    #expect(countsB.inboxItems == 0)
    #expect(countsB.templates == 0)
    #expect(countsB.importedTxBatchID == nil)
    #expect(countsB.salaryTxRecordID == nil)

    // Cross-ledger rejection: injecting personal ledger's salary transaction while syncing shared ledger throws.
    let netPayTx = try #require(slip.netPayTransaction)
    let crossChange = OutboxChange(
        id: UUID(),
        ledgerID: personalCtx.ledgerID,
        entityType: .transaction,
        entityID: netPayTx.id,
        operation: .insert,
        payloadJSON: try encodeSyncPayload(netPayTx),
        createdAt: nowMs
    )
    let poisonedAdapter = StaticPullSyncAdapter(remoteChanges: [crossChange], nextCursor: "999")
    await #expect(throws: SyncEngineError.crossLedgerMismatch(expected: sharedLedger.id, actual: personalCtx.ledgerID)) {
        _ = try await syncB.sync(ledgerID: sharedLedger.id, adapter: poisonedAdapter)
    }

    // Spoofed envelope with mismatched decoded ledger_id also throws and leaves DB clean.
    let spoofedChange = OutboxChange(
        id: UUID(),
        ledgerID: sharedLedger.id,
        entityType: .transaction,
        entityID: netPayTx.id,
        operation: .insert,
        payloadJSON: try encodeSyncPayload(netPayTx),
        createdAt: nowMs
    )
    let spoofedAdapter = StaticPullSyncAdapter(remoteChanges: [spoofedChange], nextCursor: "1000")
    await #expect(throws: SyncEngineError.crossLedgerMismatch(expected: sharedLedger.id, actual: personalCtx.ledgerID)) {
        _ = try await syncB.sync(ledgerID: sharedLedger.id, adapter: spoofedAdapter)
    }

    let leakedPersonalTxCount = try await dbB.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transactions WHERE ledger_id = ?", arguments: [personalCtx.ledgerID.uuidString]) ?? -1
    }
    #expect(leakedPersonalTxCount == 0)
}

@Test func partnerEditPreservesOriginatorLocalImportBatchID() async throws {
    let dbA = try DatabaseManager.inMemory()
    let dbB = try DatabaseManager.inMemory()
    let syncA = SyncEngine(database: dbA)
    let syncB = SyncEngine(database: dbB)
    let relay = InMemorySyncRelay()
    let adapterA = MockSyncAdapter(relay: relay, deviceID: "device-a", adapterID: "relay")
    let adapterB = MockSyncAdapter(relay: relay, deviceID: "device-b", adapterID: "relay")

    let userA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    let userB = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    let ledger = try LedgerRepository(database: dbA).createLedger(name: "共享账本", kind: .sharedReserved, ownerID: userA)
    let food = try #require(LedgerRepository(database: dbA).listCategories(ledgerID: ledger.id).first { $0.name == "餐饮" })
    let card = try AccountRepository(database: dbA).createAccount(
        CreateAccountInput(ledgerID: ledger.id, name: "联名卡", type: .debitCard, initialBalanceMinor: 50_000, actorID: userA)
    )
    let nowMs = makeUTCDateMs(year: 2026, month: 6, day: 20)
    let batchID = UUID()
    let importedTx = Transaction(
        ledgerID: ledger.id,
        kind: .expense,
        amountMinor: 4_200,
        occurredAt: nowMs,
        accountID: card.id,
        categoryID: food.id,
        note: "原始备注",
        importBatchID: batchID,
        createdBy: userA,
        updatedBy: userA,
        createdAt: nowMs,
        updatedAt: nowMs
    )
    try await dbA.writer.write { db in
        try db.execute(
            sql: """
            INSERT INTO import_batches (
                id, ledger_id, source_platform, file_name, imported_count, skipped_duplicate_count,
                status, created_at, updated_at
            ) VALUES (?, ?, 'wechat', 'wechat.csv', 1, 0, 'completed', ?, ?)
            """,
            arguments: [batchID.uuidString, ledger.id.uuidString, nowMs, nowMs]
        )
        try importedTx.insert(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: importedTx.id,
            ledgerID: ledger.id,
            operation: .insert,
            payloadJSON: try encodeSyncPayload(importedTx),
            nowMs: nowMs
        )
    }

    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)
    _ = try await syncB.sync(ledgerID: ledger.id, adapter: adapterB)

    // Partner B edits the synced transaction (where B's importBatchID is nil) and pushes back.
    _ = try TransactionRepository(database: dbB).updateTransaction(
        UpdateTransactionInput(
            transactionID: importedTx.id,
            amountMinor: 4_200,
            occurredAtMs: nowMs,
            accountID: card.id,
            categoryID: food.id,
            note: "B补充备注",
            actorID: userB
        )
    )
    _ = try await syncB.sync(ledgerID: ledger.id, adapter: adapterB)
    let pullA = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)
    #expect(pullA.appliedCount == 1)

    let txOnA = try #require(try await dbA.reader.read { db in
        try Transaction.filter(Column("id") == importedTx.id.uuidString).fetchOne(db)
    })
    let txOnB = try #require(try await dbB.reader.read { db in
        try Transaction.filter(Column("id") == importedTx.id.uuidString).fetchOne(db)
    })
    #expect(txOnA.note == "B补充备注")
    #expect(txOnA.importBatchID == batchID)
    #expect(txOnB.note == "B补充备注")
    #expect(txOnB.importBatchID == nil)
}

@Test func syncingEmptyUnseededLedgerSucceedsWithoutCursorFKError() async throws {
    let db = try DatabaseManager.inMemory()
    let syncEngine = SyncEngine(database: db)
    let relay = InMemorySyncRelay()
    let adapter = MockSyncAdapter(relay: relay, deviceID: "device-b", adapterID: "relay")
    let unseededLedgerID = UUID()

    let summary = try await syncEngine.sync(ledgerID: unseededLedgerID, adapter: adapter)
    #expect(summary.pushedCount == 0)
    #expect(summary.pulledCount == 0)
    #expect(summary.appliedCount == 0)
    #expect(summary.newCursor == nil)
    #expect(try syncEngine.lastCursor(ledgerID: unseededLedgerID, adapterID: "relay") == nil)
}

@Test func remotePayloadWithCrossLedgerForeignKeyIsRejectedAndRolledBack() async throws {
    let db = try DatabaseManager.inMemory()
    let syncEngine = SyncEngine(database: db)
    let user = UUID()
    let personalCtx = try db.bootstrapDefaultPersonalLedger(localUserID: user)
    let ledgerRepo = LedgerRepository(database: db)
    let accountRepo = AccountRepository(database: db)

    let personalAccount = try accountRepo.createAccount(
        CreateAccountInput(ledgerID: personalCtx.ledgerID, name: "私房卡", type: .debitCard, initialBalanceMinor: 100_000, actorID: user)
    )
    let sharedLedger = try ledgerRepo.createLedger(name: "共同账本", kind: .sharedReserved, ownerID: user)
    let sharedCategory = try #require(ledgerRepo.listCategories(ledgerID: sharedLedger.id).first { $0.name == "餐饮" })
    let nowMs = makeUTCDateMs(year: 2026, month: 6, day: 25)

    // Spoofed remote transaction claims sharedLedger.id but points account_id at personalAccount.id.
    let spoofedTx = Transaction(
        ledgerID: sharedLedger.id,
        kind: .expense,
        amountMinor: 8_800,
        occurredAt: nowMs,
        accountID: personalAccount.id,
        categoryID: sharedCategory.id,
        note: "跨账本FK攻击",
        createdBy: user,
        updatedBy: user,
        createdAt: nowMs,
        updatedAt: nowMs
    )
    let spoofedChange = OutboxChange(
        id: UUID(),
        ledgerID: sharedLedger.id,
        entityType: .transaction,
        entityID: spoofedTx.id,
        operation: .insert,
        payloadJSON: try encodeSyncPayload(spoofedTx),
        createdAt: nowMs
    )
    let adapter = StaticPullSyncAdapter(remoteChanges: [spoofedChange], nextCursor: "42")

    await #expect(throws: SyncEngineError.crossLedgerMismatch(expected: sharedLedger.id, actual: personalCtx.ledgerID)) {
        _ = try await syncEngine.sync(ledgerID: sharedLedger.id, adapter: adapter)
    }

    let persistedCount = try await db.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transactions WHERE id = ?", arguments: [spoofedTx.id.uuidString]) ?? -1
    }
    #expect(persistedCount == 0)
    #expect(try syncEngine.lastCursor(ledgerID: sharedLedger.id, adapterID: "static_pull") == nil)
}

@Test func restoringDiscardedPartnerSnapshotPreservesLocalOnlyLinksAndSanitizesOutbox() async throws {
    let dbA = try DatabaseManager.inMemory()
    let dbB = try DatabaseManager.inMemory()
    let syncA = SyncEngine(database: dbA)
    let syncB = SyncEngine(database: dbB)
    let relay = InMemorySyncRelay()
    let adapterA = MockSyncAdapter(relay: relay, deviceID: "device-a", adapterID: "relay")
    let adapterB = MockSyncAdapter(relay: relay, deviceID: "device-b", adapterID: "relay")

    let userA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    let userB = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    let ledger = try LedgerRepository(database: dbA).createLedger(name: "共享账本", kind: .sharedReserved, ownerID: userA)
    let food = try #require(LedgerRepository(database: dbA).listCategories(ledgerID: ledger.id).first { $0.name == "餐饮" })
    let card = try AccountRepository(database: dbA).createAccount(
        CreateAccountInput(ledgerID: ledger.id, name: "联名卡", type: .debitCard, initialBalanceMinor: 50_000, actorID: userA)
    )
    let nowMs = makeUTCDateMs(year: 2026, month: 6, day: 20)
    let batchID = UUID()
    let salaryID = UUID()
    let importedTx = Transaction(
        ledgerID: ledger.id,
        kind: .expense,
        amountMinor: 4_200,
        occurredAt: nowMs,
        accountID: card.id,
        categoryID: food.id,
        note: "初始备注",
        importBatchID: batchID,
        createdBy: userA,
        updatedBy: userA,
        createdAt: nowMs,
        updatedAt: nowMs
    )
    let salaryTx = Transaction(
        ledgerID: ledger.id,
        kind: .income,
        amountMinor: 100_000,
        occurredAt: nowMs,
        accountID: card.id,
        note: "初始薪资",
        salaryRecordID: salaryID,
        createdBy: userA,
        updatedBy: userA,
        createdAt: nowMs,
        updatedAt: nowMs
    )
    try await dbA.writer.write { db in
        try db.execute(
            sql: """
            INSERT INTO import_batches (
                id, ledger_id, source_platform, file_name, imported_count, skipped_duplicate_count,
                status, created_at, updated_at
            ) VALUES (?, ?, 'wechat', 'wechat.csv', 1, 0, 'completed', ?, ?)
            """,
            arguments: [batchID.uuidString, ledger.id.uuidString, nowMs, nowMs]
        )
        try db.execute(
            sql: """
            INSERT INTO salary_records (
                id, ledger_id, year_month, pay_date_ms, salary_account_id,
                gross_minor, net_pay_minor, created_at, updated_at
            ) VALUES (?, ?, '2026-06', ?, ?, 100000, 100000, ?, ?)
            """,
            arguments: [salaryID.uuidString, ledger.id.uuidString, nowMs, card.id.uuidString, nowMs, nowMs]
        )
        try importedTx.insert(db)
        try salaryTx.insert(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: importedTx.id,
            ledgerID: ledger.id,
            operation: .insert,
            payloadJSON: try encodeSyncPayload(importedTx),
            nowMs: nowMs
        )
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: salaryTx.id,
            ledgerID: ledger.id,
            operation: .insert,
            payloadJSON: try encodeSyncPayload(salaryTx),
            nowMs: nowMs
        )
    }

    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)
    _ = try await syncB.sync(ledgerID: ledger.id, adapter: adapterB)

    // Device A wins by later timestamp so Device B's edit (with nil local-only FKs) is archived on A.
    let baseTime = nowMs + 1_000
    try await dbA.writer.write { db in
        var localImported = try #require(try Transaction.filter(Column("id") == importedTx.id.uuidString).fetchOne(db))
        localImported.amountMinor = 4_800
        localImported.note = "A较新"
        localImported.updatedAt = baseTime + 500
        localImported.updatedBy = userA
        localImported.syncVersion += 1
        try localImported.update(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: localImported.id,
            ledgerID: ledger.id,
            operation: .update,
            payloadJSON: try encodeSyncPayload(localImported),
            nowMs: localImported.updatedAt
        )

        var localSalary = try #require(try Transaction.filter(Column("id") == salaryTx.id.uuidString).fetchOne(db))
        localSalary.amountMinor = 110_000
        localSalary.note = "A薪资较新"
        localSalary.updatedAt = baseTime + 500
        localSalary.updatedBy = userA
        localSalary.syncVersion += 1
        try localSalary.update(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: localSalary.id,
            ledgerID: ledger.id,
            operation: .update,
            payloadJSON: try encodeSyncPayload(localSalary),
            nowMs: localSalary.updatedAt
        )
    }

    try await dbB.writer.write { db in
        var partnerImported = try #require(try Transaction.filter(Column("id") == importedTx.id.uuidString).fetchOne(db))
        partnerImported.amountMinor = 4_500
        partnerImported.note = "B待恢复"
        partnerImported.updatedAt = baseTime
        partnerImported.updatedBy = userB
        partnerImported.syncVersion += 1
        try partnerImported.update(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: partnerImported.id,
            ledgerID: ledger.id,
            operation: .update,
            payloadJSON: try encodeSyncPayload(partnerImported),
            nowMs: partnerImported.updatedAt
        )

        var partnerSalary = try #require(try Transaction.filter(Column("id") == salaryTx.id.uuidString).fetchOne(db))
        partnerSalary.amountMinor = 105_000
        partnerSalary.note = "B薪资待恢复"
        partnerSalary.updatedAt = baseTime
        partnerSalary.updatedBy = userB
        partnerSalary.syncVersion += 1
        try partnerSalary.update(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: partnerSalary.id,
            ledgerID: ledger.id,
            operation: .update,
            payloadJSON: try encodeSyncPayload(partnerSalary),
            nowMs: partnerSalary.updatedAt
        )
    }

    _ = try await syncB.sync(ledgerID: ledger.id, adapter: adapterB)
    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)

    let conflictsA = try syncA.listConflicts(ledgerID: ledger.id, includeResolved: false)
    #expect(conflictsA.count == 2)
    for conflict in conflictsA {
        try syncA.resolveConflict(id: conflict.id, choice: .restoreDiscardedSnapshot, actorID: userA)
    }

    let restoredImportedA = try #require(try await dbA.reader.read { db in
        try Transaction.filter(Column("id") == importedTx.id.uuidString).fetchOne(db)
    })
    let restoredSalaryA = try #require(try await dbA.reader.read { db in
        try Transaction.filter(Column("id") == salaryTx.id.uuidString).fetchOne(db)
    })
    #expect(restoredImportedA.amountMinor == 4_500)
    #expect(restoredImportedA.note == "B待恢复")
    #expect(restoredImportedA.importBatchID == batchID)
    #expect(restoredSalaryA.amountMinor == 105_000)
    #expect(restoredSalaryA.note == "B薪资待恢复")
    #expect(restoredSalaryA.salaryRecordID == salaryID)

    // Newly queued restoration outbox rows must not include private FK keys.
    let pendingRestorePayloads = try await dbA.reader.read { db in
        try String.fetchAll(
            db,
            sql: "SELECT payload_json FROM sync_outbox WHERE ledger_id = ? AND entity_type = 'transaction' AND synced_at IS NULL",
            arguments: [ledger.id.uuidString]
        )
    }
    #expect(pendingRestorePayloads.count == 2)
    for payload in pendingRestorePayloads {
        let object = try #require(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        #expect(object["salary_record_id"] == nil || object["salary_record_id"] is NSNull)
        #expect(object["import_batch_id"] == nil || object["import_batch_id"] is NSNull)
    }

    // Restored edits propagate to Device B without leaking local-only FKs.
    _ = try await syncA.sync(ledgerID: ledger.id, adapter: adapterA)
    _ = try await syncB.sync(ledgerID: ledger.id, adapter: adapterB)

    let restoredImportedB = try #require(try await dbB.reader.read { db in
        try Transaction.filter(Column("id") == importedTx.id.uuidString).fetchOne(db)
    })
    let restoredSalaryB = try #require(try await dbB.reader.read { db in
        try Transaction.filter(Column("id") == salaryTx.id.uuidString).fetchOne(db)
    })
    #expect(restoredImportedB.amountMinor == 4_500)
    #expect(restoredImportedB.note == "B待恢复")
    #expect(restoredImportedB.importBatchID == nil)
    #expect(restoredSalaryB.amountMinor == 105_000)
    #expect(restoredSalaryB.note == "B薪资待恢复")
    #expect(restoredSalaryB.salaryRecordID == nil)
}
