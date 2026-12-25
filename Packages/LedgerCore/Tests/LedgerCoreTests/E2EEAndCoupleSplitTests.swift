import Foundation
import Testing
@testable import LedgerCore

private final class M2SecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var key: String?
    init(_ key: String? = nil) { self.key = key }
    func saveAPIKey(_ key: String) throws { lock.withLock { self.key = key } }
    func loadAPIKey() throws -> String? { lock.withLock { key } }
    func deleteAPIKey() throws { lock.withLock { key = nil } }
}

private final class M2RelayTransport: HTTPTransport, @unchecked Sendable {
    private let relay = InMemorySyncRelay()
    private let lock = NSLock()
    private var rawBodies: [String] = []

    var capturedBodyStrings: [String] {
        lock.withLock { rawBodies }
    }

    private struct PushWire: Decodable {
        let ledger_id: String
        let device_id: String
        let changes: [OutboxChange]
    }
    private struct PushReply: Encodable {
        let acknowledged_change_ids: [UUID]
        let new_cursor: String?
    }
    private struct PullWire: Decodable {
        let ledger_id: String
        let device_id: String
        let since_cursor: String?
    }
    private struct PullReply: Encodable {
        let remote_changes: [OutboxChange]
        let next_cursor: String?
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let body = request.httpBody ?? Data()
        if let str = String(data: body, encoding: .utf8) {
            lock.withLock { rawBodies.append(str) }
        }
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        if url.path.hasSuffix("/v1/sync/push") {
            let d = try JSONDecoder().decode(PushWire.self, from: body)
            let r = await relay.push(ledgerID: UUID(uuidString: d.ledger_id)!, fromDeviceID: d.device_id, changes: d.changes)
            return (try JSONEncoder().encode(PushReply(acknowledged_change_ids: r.acknowledgedChangeIDs, new_cursor: r.newCursor)), resp)
        }
        let d = try JSONDecoder().decode(PullWire.self, from: body)
        let r = await relay.pull(ledgerID: UUID(uuidString: d.ledger_id)!, forDeviceID: d.device_id, since: d.since_cursor)
        return (try JSONEncoder().encode(PullReply(remote_changes: r.remoteChanges, next_cursor: r.nextCursor)), resp)
    }
}

@Suite("E2EE Zero-Knowledge Sync & Couple Split Center Tests")
struct E2EEAndCoupleSplitTests {
    @Test("SyncPayloadCrypto encrypts with unique nonces and rejects wrong passphrase or room code")
    func cryptoRoundTripAndAuthTag() throws {
        let plain = #"{"merchant":"山姆会员店","amount_minor":29900}"#
        let enc1 = try SyncPayloadCrypto.encrypt(plain, passphrase: "our-secret-passphrase", roomCode: "COUPLE-42")
        let enc2 = try SyncPayloadCrypto.encrypt(plain, passphrase: "our-secret-passphrase", roomCode: "COUPLE-42")
        #expect(enc1.hasPrefix(SyncPayloadCrypto.prefix))
        #expect(enc1 != enc2) // Unique random 12-byte nonce per encryption
        #expect(!enc1.contains("山姆"))

        let dec = try SyncPayloadCrypto.decrypt(enc1, passphrase: "our-secret-passphrase", roomCode: "COUPLE-42")
        #expect(dec == plain)

        #expect(throws: HTTPSyncError.e2eeDecryptionFailed) {
            _ = try SyncPayloadCrypto.decrypt(enc1, passphrase: "wrong-passphrase", roomCode: "COUPLE-42")
        }
        #expect(throws: HTTPSyncError.e2eeDecryptionFailed) {
            _ = try SyncPayloadCrypto.decrypt(enc1, passphrase: "our-secret-passphrase", roomCode: "OTHER-ROOM")
        }
    }

    @Test("Dual-device E2EE HTTPSyncAdapter keeps relay 100% blind to plaintext and blocks wrong-key pull")
    func dualDeviceZeroKnowledgeRoundTrip() async throws {
        let dbA = try DatabaseManager.inMemory()
        let dbB = try DatabaseManager.inMemory()
        let dbC = try DatabaseManager.inMemory()
        let syncA = SyncEngine(database: dbA)
        let syncB = SyncEngine(database: dbB)
        let syncC = SyncEngine(database: dbC)

        let transport = M2RelayTransport()
        let tokenStore = M2SecretStore("relay-bearer-token")
        let e2eeGood = M2SecretStore("love-2026-secret-key")
        let e2eeWrong = M2SecretStore("attacker-wrong-key")

        let cfgA = CloudSyncConfiguration(isEnabled: true, baseURL: "https://sync.test", roomCode: "COUPLE-99", deviceID: "dev-a", isE2EEEnabled: true)
        let cfgB = CloudSyncConfiguration(isEnabled: true, baseURL: "https://sync.test", roomCode: "COUPLE-99", deviceID: "dev-b", isE2EEEnabled: true)
        let cfgC = CloudSyncConfiguration(isEnabled: true, baseURL: "https://sync.test", roomCode: "COUPLE-99", deviceID: "dev-c", isE2EEEnabled: true)

        let adapterA = HTTPSyncAdapter(configuration: cfgA, secretStore: tokenStore, e2eeSecretStore: e2eeGood, httpTransport: transport)
        let adapterB = HTTPSyncAdapter(configuration: cfgB, secretStore: tokenStore, e2eeSecretStore: e2eeGood, httpTransport: transport)
        let adapterC = HTTPSyncAdapter(configuration: cfgC, secretStore: tokenStore, e2eeSecretStore: e2eeWrong, httpTransport: transport)

        let userA = UUID()
        let ledgerRepoA = LedgerRepository(database: dbA)
        let accRepoA = AccountRepository(database: dbA)
        let txRepoA = TransactionRepository(database: dbA)
        let txRepoB = TransactionRepository(database: dbB)

        let shared = try ledgerRepoA.createLedger(name: "秘密情侣账本", kind: .sharedReserved, currencyCode: "CNY", ownerID: userA)
        let card = try accRepoA.createAccount(CreateAccountInput(ledgerID: shared.id, name: "联名卡", type: .debitCard, initialBalanceMinor: 500_000, actorID: userA))
        let expense = try txRepoA.createExpense(
            CreateExpenseInput(
                ledgerID: shared.id,
                accountID: card.id,
                amountMinor: 52_000,
                occurredAtMs: 1_760_000_000_000,
                merchant: "秘密纪念日餐厅",
                note: "绝密备注",
                actorID: userA
            )
        ).transaction

        let push = try await syncA.sync(ledgerID: shared.id, adapter: adapterA)
        #expect(push.pushedCount > 0)

        // Verify ZERO plaintext leaked to relay server wire bodies
        let allWire = transport.capturedBodyStrings.joined(separator: "\n")
        #expect(allWire.contains("E2EE:v1:"))
        #expect(!allWire.contains("秘密纪念日餐厅"))
        #expect(!allWire.contains("绝密备注"))
        #expect(!allWire.contains("秘密情侣账本"))

        // Device B with matching passphrase decrypts cleanly
        let pullB = try await syncB.sync(ledgerID: shared.id, adapter: adapterB)
        #expect(pullB.appliedCount == push.pushedCount)
        let syncedTx = try txRepoB.fetchLedgerTransactions(ledgerID: shared.id, fromMs: nil, toMs: nil)
            .first(where: { $0.transaction.id == expense.id })?.transaction
        #expect(syncedTx?.merchant == "秘密纪念日餐厅")
        #expect(syncedTx?.amountMinor == 52_000)

        // Device C with wrong passphrase fails cleanly with e2eeDecryptionFailed
        await #expect(throws: HTTPSyncError.e2eeDecryptionFailed) {
            _ = try await syncC.sync(ledgerID: shared.id, adapter: adapterC)
        }
    }

    @Test("CoupleSplitRepository calculates AA, ratio splits, net balance, and atomic settlement")
    func coupleSplitBalanceAndSettlement() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let repo = CoupleSplitRepository(database: db)

        // 1. I paid 1000.00 CNY rent, split 60% me (600) / 40% partner (400) -> partner owes me +400
        _ = try repo.addEntry(
            ledgerID: boot.ledgerID,
            title: "房租",
            amountMinor: 100_000,
            paidBy: .me,
            splitRule: .ratioCustom,
            myShareBps: 6000
        )

        // 2. Partner paid 300.00 CNY dinner, split 50/50 (150 each) -> I owe partner -150
        _ = try repo.addEntry(
            ledgerID: boot.ledgerID,
            title: "周末大餐",
            amountMinor: 30_000,
            paidBy: .partner,
            splitRule: .equal5050
        )

        // 3. I paid 50.00 CNY coffee fully for partner -> partner owes me +50
        _ = try repo.addEntry(
            ledgerID: boot.ledgerID,
            title: "帮买咖啡",
            amountMinor: 5_000,
            paidBy: .me,
            splitRule: .fullForPartner
        )

        // Net: +400 - 150 + 50 = +300.00 CNY (30_000 fen) partner owes me
        let summary = try repo.balanceSummary(ledgerID: boot.ledgerID)
        #expect(summary.unsettledCount == 3)
        #expect(summary.totalUnsettledMinor == 135_000)
        #expect(summary.myPaidMinor == 105_000)
        #expect(summary.partnerPaidMinor == 30_000)
        #expect(summary.myShouldBearMinor == 75_000)
        #expect(summary.partnerShouldBearMinor == 60_000)
        #expect(summary.netPartnerOwesMeMinor == 30_000)

        let settlement = try #require(try repo.settleAllUnsettled(ledgerID: boot.ledgerID, note: "12月结清"))
        #expect(settlement.fromParty == .partner)
        #expect(settlement.toParty == .me)
        #expect(settlement.amountMinor == 30_000)
        #expect(settlement.settledEntryCount == 3)

        let after = try repo.balanceSummary(ledgerID: boot.ledgerID)
        #expect(after.unsettledCount == 0)
        #expect(after.netPartnerOwesMeMinor == 0)
    }
}
