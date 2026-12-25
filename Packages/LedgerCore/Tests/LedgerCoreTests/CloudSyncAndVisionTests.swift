import Foundation
import Testing
@testable import LedgerCore

private final class TestSyncSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var key: String?
    private(set) var loadCount = 0

    init(key: String? = nil) {
        self.key = key
    }

    func saveAPIKey(_ key: String) throws {
        lock.withLock { self.key = key }
    }

    func loadAPIKey() throws -> String? {
        lock.withLock {
            loadCount += 1
            return key
        }
    }

    func deleteAPIKey() throws {
        lock.withLock { key = nil }
    }
}

private final class TestHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var captured: [URLRequest] = []
    private let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    var requests: [URLRequest] {
        lock.withLock { captured }
    }

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { captured.append(request) }
        return try await handler(request)
    }

    static func jsonResponse(_ object: Any, statusCode: Int = 200, url: URL) throws -> (Data, HTTPURLResponse) {
        let data = try JSONSerialization.data(withJSONObject: object)
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (data, response)
    }
}

/// Bridges HTTP POST /v1/sync/push, /v1/sync/pull, and GET /health directly onto InMemorySyncRelay
/// so dual-device SyncEngine integration tests exercise full HTTPSyncAdapter serialization & auth.
private final class RelayBackedHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let relay = InMemorySyncRelay()
    private let expectedToken: String
    private let lock = NSLock()
    private var capturedRequests: [URLRequest] = []

    var requests: [URLRequest] {
        lock.withLock { capturedRequests }
    }

    init(expectedToken: String) {
        self.expectedToken = expectedToken
    }

    private struct PushWire: Decodable {
        let room_code: String
        let ledger_id: String
        let device_id: String
        let changes: [OutboxChange]
    }

    private struct PushReply: Encodable {
        let acknowledged_change_ids: [UUID]
        let new_cursor: String?
    }

    private struct PullWire: Decodable {
        let room_code: String
        let ledger_id: String
        let device_id: String
        let since_cursor: String?
    }

    private struct PullReply: Encodable {
        let remote_changes: [OutboxChange]
        let next_cursor: String?
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { capturedRequests.append(request) }
        let url = request.url!

        if request.httpMethod == "GET" && url.path.hasSuffix("/health") {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data("{\"status\":\"ok\"}".utf8), response)
        }

        let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard auth == "Bearer \(expectedToken)" else {
            let response = HTTPURLResponse(url: url, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data("{\"error\":\"unauthorized\"}".utf8), response)
        }

        let body = request.httpBody ?? Data()
        if url.path.hasSuffix("/v1/sync/push") {
            let decoded = try JSONDecoder().decode(PushWire.self, from: body)
            let ledgerUUID = UUID(uuidString: decoded.ledger_id)!
            let result = await relay.push(ledgerID: ledgerUUID, fromDeviceID: decoded.device_id, changes: decoded.changes)
            let data = try JSONEncoder().encode(
                PushReply(acknowledged_change_ids: result.acknowledgedChangeIDs, new_cursor: result.newCursor)
            )
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (data, response)
        }

        if url.path.hasSuffix("/v1/sync/pull") {
            let decoded = try JSONDecoder().decode(PullWire.self, from: body)
            let ledgerUUID = UUID(uuidString: decoded.ledger_id)!
            let result = await relay.pull(ledgerID: ledgerUUID, forDeviceID: decoded.device_id, since: decoded.since_cursor)
            let data = try JSONEncoder().encode(
                PullReply(remote_changes: result.remoteChanges, next_cursor: result.nextCursor)
            )
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (data, response)
        }

        let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (Data(), response)
    }
}

@Suite("Cloud Sync & BYOK Vision Receipt Tests")
struct CloudSyncAndVisionTests {
    @Test("HTTPSyncAdapter makes zero network or Keychain calls when disabled")
    func syncDisabledZeroTouch() async {
        let store = TestSyncSecretStore(key: "secret-token")
        let transport = TestHTTPTransport { req in
            try TestHTTPTransport.jsonResponse(["ok": true], url: req.url!)
        }
        let adapter = HTTPSyncAdapter(
            configuration: CloudSyncConfiguration(
                isEnabled: false,
                baseURL: "https://sync.example.workers.dev",
                roomCode: "COUPLE-01",
                deviceID: "dev-a"
            ),
            secretStore: store,
            httpTransport: transport
        )

        await #expect(throws: HTTPSyncError.disabled) {
            _ = try await adapter.pull(ledgerID: UUID(), since: nil)
        }
        #expect(transport.requests.isEmpty)
        #expect(store.loadCount == 0)
    }

    @Test("HTTPSyncAdapter rejects non-HTTPS public URLs and missing tokens")
    func syncValidatesURLAndToken() async {
        let store = TestSyncSecretStore(key: nil)
        let transport = TestHTTPTransport { req in
            try TestHTTPTransport.jsonResponse(["ok": true], url: req.url!)
        }

        let insecureAdapter = HTTPSyncAdapter(
            configuration: CloudSyncConfiguration(
                isEnabled: true,
                baseURL: "http://public-sync.example.com",
                roomCode: "ROOM-1",
                deviceID: "dev-a"
            ),
            secretStore: store,
            httpTransport: transport
        )
        await #expect(throws: HTTPSyncError.invalidEndpointURL) {
            _ = try await insecureAdapter.pull(ledgerID: UUID(), since: nil)
        }

        let missingTokenAdapter = HTTPSyncAdapter(
            configuration: CloudSyncConfiguration(
                isEnabled: true,
                baseURL: "https://sync.example.workers.dev",
                roomCode: "ROOM-1",
                deviceID: "dev-a"
            ),
            secretStore: store,
            httpTransport: transport
        )
        await #expect(throws: HTTPSyncError.missingAuthToken) {
            _ = try await missingTokenAdapter.pull(ledgerID: UUID(), since: nil)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("HTTPSyncAdapter dual-device SyncEngine round-trip syncs shared ledger & expenses")
    func syncDualDeviceRoundTrip() async throws {
        let dbA = try DatabaseManager.inMemory()
        let dbB = try DatabaseManager.inMemory()
        let syncA = SyncEngine(database: dbA)
        let syncB = SyncEngine(database: dbB)

        let transport = RelayBackedHTTPTransport(expectedToken: "top-secret-token")
        let storeA = TestSyncSecretStore(key: "top-secret-token")
        let storeB = TestSyncSecretStore(key: "top-secret-token")

        let configA = CloudSyncConfiguration(
            isEnabled: true,
            baseURL: "https://sync.example.workers.dev/",
            roomCode: "COUPLE-8888",
            deviceID: "iphone-a"
        )
        let configB = CloudSyncConfiguration(
            isEnabled: true,
            baseURL: "https://sync.example.workers.dev",
            roomCode: "COUPLE-8888",
            deviceID: "iphone-b"
        )

        let adapterA = HTTPSyncAdapter(configuration: configA, secretStore: storeA, httpTransport: transport)
        let adapterB = HTTPSyncAdapter(configuration: configB, secretStore: storeB, httpTransport: transport)

        let health = try await adapterA.healthCheck()
        #expect(health.contains("ok"))

        let userA = UUID()
        let ledgerRepoA = LedgerRepository(database: dbA)
        let accountRepoA = AccountRepository(database: dbA)
        let txRepoA = TransactionRepository(database: dbA)
        let txRepoB = TransactionRepository(database: dbB)

        let sharedLedger = try ledgerRepoA.createLedger(
            name: "情侣共享账本",
            kind: .sharedReserved,
            currencyCode: "CNY",
            ownerID: userA
        )
        let foodCat = try ledgerRepoA.listCategories(ledgerID: sharedLedger.id, direction: .expense).first
        let card = try accountRepoA.createAccount(
            CreateAccountInput(
                ledgerID: sharedLedger.id,
                name: "共同生活卡",
                type: .debitCard,
                initialBalanceMinor: 100_000,
                actorID: userA
            )
        )
        let expense = try txRepoA.createExpense(
            CreateExpenseInput(
                ledgerID: sharedLedger.id,
                accountID: card.id,
                categoryID: foodCat?.id,
                amountMinor: 12_800,
                occurredAtMs: 1_760_000_000_000,
                merchant: "海底捞",
                note: "周末火锅",
                actorID: userA
            )
        ).transaction

        let pushSummary = try await syncA.sync(ledgerID: sharedLedger.id, adapter: adapterA)
        #expect(pushSummary.pushedCount > 0)
        #expect(try syncA.pendingOutboxCount(ledgerID: sharedLedger.id) == 0)

        let pullSummary = try await syncB.sync(ledgerID: sharedLedger.id, adapter: adapterB)
        #expect(pullSummary.appliedCount == pushSummary.pushedCount)
        #expect(try syncB.pendingOutboxCount(ledgerID: sharedLedger.id) == 0)

        let syncedTx = try txRepoB.fetchLedgerTransactions(ledgerID: sharedLedger.id, fromMs: nil, toMs: nil)
            .first(where: { $0.transaction.id == expense.id })?.transaction
        #expect(syncedTx?.amountMinor == 12_800)
        #expect(syncedTx?.merchant == "海底捞")

        let pushReq = try #require(transport.requests.first { $0.url?.path.hasSuffix("/v1/sync/push") == true })
        #expect(pushReq.value(forHTTPHeaderField: "Authorization") == "Bearer top-secret-token")
        #expect(pushReq.value(forHTTPHeaderField: "X-Room-Code") == "COUPLE-8888")
        #expect(pushReq.value(forHTTPHeaderField: "X-Device-ID") == "iphone-a")
    }

    @Test("CloudSyncConfiguration never serializes secrets")
    func cloudSyncConfigContainsNoSecrets() throws {
        let cfg = CloudSyncConfiguration(
            isEnabled: true,
            baseURL: "https://relay.example.com",
            roomCode: "ROOM-1",
            deviceID: "dev-1",
            sharedLedgerID: UUID().uuidString
        )
        let encoded = try JSONEncoder().encode(cfg)
        let text = String(data: encoded, encoding: .utf8) ?? ""
        #expect(!text.contains("token"))
        #expect(!text.contains("secret"))
        let decoded = try JSONDecoder().decode(CloudSyncConfiguration.self, from: encoded)
        #expect(decoded == cfg)
    }

    @Test("BYOKVisionReceiptParser makes zero Keychain or network calls when disabled")
    func visionDisabledZeroTouch() async {
        let store = TestSyncSecretStore(key: "sk-live-secret")
        let transport = TestHTTPTransport { req in
            try TestHTTPTransport.jsonResponse(["choices": []], url: req.url!)
        }
        let parser = BYOKVisionReceiptParser(
            configuration: BYOKConfiguration(
                isEnabled: false,
                baseURL: "https://api.openai.com/v1",
                model: "gpt-4o-mini"
            ),
            secretStore: store,
            httpTransport: transport
        )

        let result = await parser.parseReceipt(jpegData: Data([0xFF, 0xD8, 0xFF]))
        #expect(result == nil)
        #expect(transport.requests.isEmpty)
        #expect(store.loadCount == 0)
    }

    @Test("BYOKVisionReceiptParser decodes multi-item receipt, reconciles discount drift, and matches categories")
    func visionDecodesAndReconcilesSplits() async throws {
        let ledgerID = UUID()
        let actorID = UUID()
        let foodCat = LedgerCore.Category(
            ledgerID: ledgerID,
            name: "餐饮",
            icon: "fork.knife",
            colorToken: "orange",
            direction: .expense,
            sortOrder: 0,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        )
        let dailyCat = LedgerCore.Category(
            ledgerID: ledgerID,
            name: "日用",
            icon: "cart",
            colorToken: "blue",
            direction: .expense,
            sortOrder: 1,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        )

        let fencedJSON = """
        ```json
        {
          "merchant": "山姆会员商店",
          "total_amount": "90.00",
          "occurred_at": "2026-12-25 18:30",
          "note": "满100减10优惠",
          "items": [
            { "name": "烤鸡与瑞士卷", "amount": "60.00", "category": "餐饮" },
            { "name": "抽纸与洗衣液", "amount": "40.00", "category": "日用" }
          ]
        }
        ```
        """

        let transport = TestHTTPTransport { req in
            let reply: [String: Any] = [
                "choices": [
                    ["message": ["role": "assistant", "content": fencedJSON]]
                ]
            ]
            return try TestHTTPTransport.jsonResponse(reply, url: req.url!)
        }
        let store = TestSyncSecretStore(key: "sk-vision-key")
        let parser = BYOKVisionReceiptParser(
            configuration: BYOKConfiguration(
                isEnabled: true,
                baseURL: "https://api.openai.com/v1",
                model: "gpt-4o-mini"
            ),
            secretStore: store,
            httpTransport: transport
        )

        let parsed = try #require(
            await parser.parseReceipt(
                jpegData: Data([0xFF, 0xD8, 0xFF, 0xE0]),
                availableCategories: [foodCat, dailyCat]
            )
        )

        #expect(parsed.merchant == "山姆会员商店")
        #expect(parsed.totalAmountMinor == 9_000)
        #expect(parsed.splits.count == 2)
        // 60/100 * 90 = 54.00 (5400), 40/100 * 90 = 36.00 (3600)
        #expect(parsed.splits[0].amountMinor == 5_400)
        #expect(parsed.splits[1].amountMinor == 3_600)
        #expect(parsed.splits.reduce(Int64(0)) { $0 + $1.amountMinor } == 9_000)
        #expect(parsed.splits[0].matchedCategoryID == foodCat.id)
        #expect(parsed.splits[1].matchedCategoryID == dailyCat.id)

        let sentReq = try #require(transport.requests.first)
        #expect(sentReq.value(forHTTPHeaderField: "Authorization") == "Bearer sk-vision-key")
        let bodyString = String(data: sentReq.httpBody ?? Data(), encoding: .utf8) ?? ""
        #expect(bodyString.contains("data:image/jpeg;base64,"))
    }
}
