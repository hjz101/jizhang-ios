import Foundation
import Testing
@testable import LedgerCore

private final class MockSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storedKey: String?
    private(set) var loadCount: Int = 0

    init(initialKey: String? = nil) {
        self.storedKey = initialKey
    }

    func saveAPIKey(_ key: String) throws {
        lock.withLock {
            storedKey = key
        }
    }

    func loadAPIKey() throws -> String? {
        lock.withLock {
            loadCount += 1
            return storedKey
        }
    }

    func deleteAPIKey() throws {
        lock.withLock {
            storedKey = nil
        }
    }
}

private final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    var requestCount: Int {
        lock.withLock { requests.count }
    }

    var recordedRequests: [URLRequest] {
        lock.withLock { requests }
    }

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    static func jsonResponse(
        statusCode: Int = 200,
        body: String,
        url: URL = URL(string: "https://api.openai.com/v1/chat/completions")!
    ) -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (Data(body.utf8), response)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock {
            requests.append(request)
        }
        return try await handler(request)
    }
}

private func makeShanghaiDate(
    year: Int,
    month: Int,
    day: Int,
    hour: Int = 12,
    minute: Int = 0
) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return calendar.date(
        from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
    )!
}

private func shanghaiDayComponents(_ timestampMs: Int64) -> DateComponents {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let date = Date(timeIntervalSince1970: Double(timestampMs) / 1000.0)
    return calendar.dateComponents([.year, .month, .day], from: date)
}

private func openAIEnvelope(content: String) throws -> String {
    let payload: [String: Any] = [
        "choices": [
            [
                "message": [
                    "role": "assistant",
                    "content": content
                ]
            ]
        ]
    ]
    let data = try JSONSerialization.data(withJSONObject: payload, options: [])
    return String(decoding: data, as: UTF8.self)
}

private struct SmartTestEnv {
    let db: DatabaseManager
    let ctx: BootstrapContext
    let ledgerRepo: LedgerRepository
    let ruleRepo: MerchantRuleRepository
    let categories: [LedgerCore.Category]

    func category(direction: CategoryDirection, name: String) -> LedgerCore.Category {
        categories.first { $0.direction == direction && $0.name == name }!
    }
}

private func makeSmartTestEnv() throws -> SmartTestEnv {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let ledgerRepo = LedgerRepository(database: db)
    let ruleRepo = MerchantRuleRepository(database: db)
    let categories = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID)
    return SmartTestEnv(
        db: db,
        ctx: ctx,
        ledgerRepo: ledgerRepo,
        ruleRepo: ruleRepo,
        categories: categories
    )
}

@Test func tier1SplitsMultiEntryChineseUtteranceWithZeroNetwork() async throws {
    let env = try makeSmartTestEnv()
    let secretStore = MockSecretStore(initialKey: "sk-should-not-be-used")
    let mockHTTP = MockHTTPTransport { _ in
        MockHTTPTransport.jsonResponse(body: "{}")
    }
    let coordinator = SmartEntryCoordinator(
        database: env.db,
        merchantRuleRepository: env.ruleRepo,
        ledgerRepository: env.ledgerRepo,
        secretStore: secretStore,
        httpTransport: mockHTTP,
        useOnDeviceAI: { false },
        byokConfig: { BYOKConfiguration(isEnabled: true) }
    )

    let ref = makeShanghaiDate(year: 2026, month: 12, day: 24, hour: 15, minute: 30)
    let drafts = await coordinator.parseNaturalLanguage(
        "今天早饭15元，买奶茶22.5，打车38",
        ledgerID: env.ctx.ledgerID,
        referenceDate: ref
    )

    #expect(mockHTTP.requestCount == 0)
    #expect(drafts.count == 3)

    #expect(drafts[0].kind == .expense)
    #expect(drafts[0].amountMinor == 1_500)
    #expect(drafts[0].categoryHint == "餐饮")
    #expect(drafts[0].matchedCategoryID == env.category(direction: .expense, name: "餐饮").id)
    #expect(drafts[0].tierUsed == .tier1Rules)
    #expect(shanghaiDayComponents(drafts[0].occurredAtMs).day == 24)

    #expect(drafts[1].kind == .expense)
    #expect(drafts[1].amountMinor == 2_250)
    #expect(drafts[1].categoryHint == "餐饮")
    #expect(drafts[1].matchedCategoryID == env.category(direction: .expense, name: "餐饮").id)
    #expect(drafts[1].tierUsed == .tier1Rules)

    #expect(drafts[2].kind == .expense)
    #expect(drafts[2].amountMinor == 3_800)
    #expect(drafts[2].categoryHint == "交通")
    #expect(drafts[2].matchedCategoryID == env.category(direction: .expense, name: "交通").id)
    #expect(drafts[2].tierUsed == .tier1Rules)
}

@Test func tier1ParsesRelativeDatesAndIncomeAndConjunctions() {
    let ref = makeShanghaiDate(year: 2026, month: 12, day: 24, hour: 10, minute: 0)

    let incomeDrafts = RuleBasedNaturalLanguageParser.parse("昨天收红包200", referenceDate: ref)
    #expect(incomeDrafts.count == 1)
    #expect(incomeDrafts[0].kind == .income)
    #expect(incomeDrafts[0].amountMinor == 20_000)
    #expect(incomeDrafts[0].categoryHint == "奖金")
    #expect(incomeDrafts[0].tierUsed == .tier1Rules)
    #expect(shanghaiDayComponents(incomeDrafts[0].occurredAtMs).day == 23)

    let sentRedPacket = RuleBasedNaturalLanguageParser.parse("发红包200", referenceDate: ref)
    #expect(sentRedPacket.count == 1)
    #expect(sentRedPacket[0].kind == .expense)
    #expect(sentRedPacket[0].amountMinor == 20_000)
    #expect(sentRedPacket[0].categoryHint == "人情")

    let multiDrafts = RuleBasedNaturalLanguageParser.parse("前天充话费50 顺便买了水果32.8", referenceDate: ref)
    #expect(multiDrafts.count == 2)
    #expect(multiDrafts[0].kind == .expense)
    #expect(multiDrafts[0].amountMinor == 5_000)
    #expect(multiDrafts[0].categoryHint == "住房")
    #expect(shanghaiDayComponents(multiDrafts[0].occurredAtMs).day == 22)
    #expect(multiDrafts[1].kind == .expense)
    #expect(multiDrafts[1].amountMinor == 3_280)
    #expect(multiDrafts[1].categoryHint == "餐饮")
    #expect(shanghaiDayComponents(multiDrafts[1].occurredAtMs).day == 22)

    // Rejects >2 fractional digits and zero amounts
    #expect(RuleBasedNaturalLanguageParser.parse("早饭15.123元", referenceDate: ref).isEmpty)
    #expect(RuleBasedNaturalLanguageParser.parse("早饭0元", referenceDate: ref).isEmpty)
}

@Test func coordinatorPrefersMerchantRuleAndRespectsDirection() async throws {
    let env = try makeSmartTestEnv()
    let entertainment = env.category(direction: .expense, name: "娱乐")
    let socialGift = env.category(direction: .expense, name: "人情")
    let bonus = env.category(direction: .income, name: "奖金")

    try env.ruleRepo.upsertRule(
        ledgerID: env.ctx.ledgerID,
        pattern: "奶茶",
        matchType: .contains,
        targetCategoryID: entertainment.id
    )
    try env.ruleRepo.upsertRule(
        ledgerID: env.ctx.ledgerID,
        pattern: "红包",
        matchType: .contains,
        targetCategoryID: socialGift.id
    )

    let mockHTTP = MockHTTPTransport { _ in MockHTTPTransport.jsonResponse(body: "{}") }
    let coordinator = SmartEntryCoordinator(
        database: env.db,
        merchantRuleRepository: env.ruleRepo,
        ledgerRepository: env.ledgerRepo,
        secretStore: MockSecretStore(),
        httpTransport: mockHTTP
    )

    let ref = makeShanghaiDate(year: 2026, month: 12, day: 24)
    let drafts = await coordinator.parseNaturalLanguage(
        "买奶茶22.5，昨天收红包200",
        ledgerID: env.ctx.ledgerID,
        referenceDate: ref
    )

    #expect(drafts.count == 2)
    #expect(drafts[0].matchedCategoryID == entertainment.id)
    // Expense rule for "红包" must not override income draft "收红包"
    #expect(drafts[1].kind == .income)
    #expect(drafts[1].matchedCategoryID == bonus.id)
}

@Test func byokDisabledByDefaultMakesZeroHTTPCalls() async throws {
    let defaultConfig = BYOKConfiguration()
    #expect(defaultConfig.isEnabled == false)
    #expect(defaultConfig.baseURL == "https://api.openai.com/v1")
    #expect(defaultConfig.model == "gpt-4o-mini")

    let secretStore = MockSecretStore(initialKey: "sk-present-but-disabled")
    let mockHTTP = MockHTTPTransport { _ in
        MockHTTPTransport.jsonResponse(body: "{}")
    }

    let parser = BYOKLLMParser(
        configuration: defaultConfig,
        secretStore: secretStore,
        httpTransport: mockHTTP
    )
    let directResult = await parser.parse("完全无法规则解析的复杂一句话")
    #expect(directResult == nil)
    #expect(mockHTTP.requestCount == 0)
    #expect(secretStore.loadCount == 0)

    let env = try makeSmartTestEnv()
    let coordinator = SmartEntryCoordinator(
        database: env.db,
        merchantRuleRepository: env.ruleRepo,
        ledgerRepository: env.ledgerRepo,
        secretStore: secretStore,
        httpTransport: mockHTTP,
        useOnDeviceAI: { false },
        byokConfig: { BYOKConfiguration(isEnabled: false) }
    )
    let coordResult = await coordinator.parseNaturalLanguage(
        "完全无法规则解析的复杂一句话",
        ledgerID: env.ctx.ledgerID
    )
    #expect(coordResult.isEmpty)
    #expect(mockHTTP.requestCount == 0)
    #expect(secretStore.loadCount == 0)
}

@Test func byokConfigurationEncodingContainsZeroSecretFields() throws {
    let config = BYOKConfiguration(
        isEnabled: true,
        baseURL: "https://api.openai.com/v1",
        model: "gpt-4o-mini"
    )
    let data = try JSONEncoder().encode(config)
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(object.keys) == Set(["isEnabled", "baseURL", "model"]))

    let raw = String(decoding: data, as: UTF8.self).lowercased()
    #expect(!raw.contains("apikey"))
    #expect(!raw.contains("api_key"))
    #expect(!raw.contains("secret"))
    #expect(!raw.contains("token"))
    #expect(!raw.contains("bearer"))
}

@Test func byokEnabledParsesMarkdownFencedJSONWithExactMinorUnitsAndBearerHeader() async throws {
    let ref = makeShanghaiDate(year: 2026, month: 12, day: 24, hour: 9, minute: 0)
    let llmJSON = """
    ```json
    [
      {"kind":"expense","amount":"15.00","merchant":"包子铺","category":"餐饮","note":"早餐","days_ago":0},
      {"kind":"expense","amount":19.99,"merchant":"瑞幸咖啡","category":"餐饮","note":"拿铁","days_ago":1},
      {"kind":"expense","amount":0.1,"merchant":"塑料袋","category":"日用","days_ago":0},
      {"kind":"expense","amount":19.999,"merchant":"非法精度","category":"其他","days_ago":0}
    ]
    ```
    """
    let envelope = try openAIEnvelope(content: llmJSON)

    let secretStore = MockSecretStore(initialKey: "sk-test-secret-123")
    let mockHTTP = MockHTTPTransport { _ in
        MockHTTPTransport.jsonResponse(body: envelope)
    }
    let parser = BYOKLLMParser(
        configuration: BYOKConfiguration(
            isEnabled: true,
            baseURL: "https://api.openai.com/v1/",
            model: "gpt-4o-mini"
        ),
        secretStore: secretStore,
        httpTransport: mockHTTP
    )

    let drafts = try #require(await parser.parse("早餐包子15 昨天瑞幸19.99", referenceDate: ref))
    #expect(mockHTTP.requestCount == 1)

    let request = mockHTTP.recordedRequests[0]
    #expect(request.httpMethod == "POST")
    #expect(request.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
    #expect(request.timeoutInterval == 15)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-secret-123")

    // Item with 3 decimal digits (19.999) is dropped by Money.parseMinorUnits
    #expect(drafts.count == 3)
    #expect(drafts[0].amountMinor == 1_500)
    #expect(drafts[0].merchant == "包子铺")
    #expect(drafts[0].categoryHint == "餐饮")
    #expect(drafts[0].tierUsed == .tier2BYOK)
    #expect(shanghaiDayComponents(drafts[0].occurredAtMs).day == 24)

    #expect(drafts[1].amountMinor == 1_999)
    #expect(drafts[1].merchant == "瑞幸咖啡")
    #expect(shanghaiDayComponents(drafts[1].occurredAtMs).day == 23)

    #expect(drafts[2].amountMinor == 10)
    #expect(drafts[2].merchant == "塑料袋")
}

@Test func byokValidatesEndpointSchemeAndKeyRequirements() async throws {
    let validEnvelope = try openAIEnvelope(
        content: #"[{"kind":"expense","amount":"25.00","merchant":"咖啡","category":"餐饮","days_ago":0}]"#
    )

    // Public plain HTTP rejected
    let httpMock = MockHTTPTransport { _ in MockHTTPTransport.jsonResponse(body: validEnvelope) }
    let publicHTTPParser = BYOKLLMParser(
        configuration: BYOKConfiguration(isEnabled: true, baseURL: "http://api.example.com/v1", model: "x"),
        secretStore: MockSecretStore(initialKey: "sk-123"),
        httpTransport: httpMock
    )
    #expect(await publicHTTPParser.parse("咖啡25") == nil)
    #expect(httpMock.requestCount == 0)

    // Spoofed localhost / private IP / octal-ambiguous / bare .local hostnames rejected
    for badURL in [
        "http://localhost.evil.com/v1",
        "http://10.evil.com/v1",
        "http://192.168.1.999/v1",
        "http://010.0.0.1/v1",
        "http://192.168.01.1/v1",
        "http://172.016.0.1/v1",
        "http://.local/v1"
    ] {
        let badParser = BYOKLLMParser(
            configuration: BYOKConfiguration(isEnabled: true, baseURL: badURL, model: "llama3"),
            secretStore: MockSecretStore(initialKey: "sk-123"),
            httpTransport: httpMock
        )
        #expect(await badParser.parse("咖啡25") == nil)
    }
    #expect(httpMock.requestCount == 0)

    // HTTPS with missing key makes 0 HTTP calls
    let noKeyHTTPS = BYOKLLMParser(
        configuration: BYOKConfiguration(isEnabled: true, baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini"),
        secretStore: MockSecretStore(initialKey: nil),
        httpTransport: httpMock
    )
    #expect(await noKeyHTTPS.parse("咖啡25") == nil)
    #expect(httpMock.requestCount == 0)

    // Loopback and private LAN Ollama work without API key and send no Authorization header
    let localMock = MockHTTPTransport { request in
        MockHTTPTransport.jsonResponse(body: validEnvelope, url: request.url!)
    }
    for localURL in ["http://127.0.0.1:11434/v1", "http://192.168.1.50:11434/v1"] {
        let localParser = BYOKLLMParser(
            configuration: BYOKConfiguration(isEnabled: true, baseURL: localURL, model: "qwen2.5"),
            secretStore: MockSecretStore(initialKey: nil),
            httpTransport: localMock
        )
        let localDrafts = try #require(await localParser.parse("咖啡25"))
        #expect(localDrafts.count == 1)
        #expect(localDrafts[0].amountMinor == 2_500)
    }
    #expect(localMock.requestCount == 2)
    #expect(localMock.recordedRequests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
}

@Test func byokFailuresDegradeGracefullyToTier1() async throws {
    let env = try makeSmartTestEnv()
    let secretStore = MockSecretStore(initialKey: "sk-test-key")
    let ref = makeShanghaiDate(year: 2026, month: 12, day: 24)

    let failureTransports: [MockHTTPTransport] = [
        MockHTTPTransport { _ in
            MockHTTPTransport.jsonResponse(
                statusCode: 200,
                body: try openAIEnvelope(content: "not valid json at all {{{")
            )
        },
        MockHTTPTransport { _ in
            MockHTTPTransport.jsonResponse(statusCode: 500, body: #"{"error":"server error"}"#)
        },
        MockHTTPTransport { _ in
            throw URLError(.timedOut)
        },
        MockHTTPTransport { _ in
            MockHTTPTransport.jsonResponse(
                statusCode: 200,
                body: try openAIEnvelope(content: #"[{"unknown":"shape"}]"#)
            )
        }
    ]

    for transport in failureTransports {
        let coordinator = SmartEntryCoordinator(
            database: env.db,
            merchantRuleRepository: env.ruleRepo,
            ledgerRepository: env.ledgerRepo,
            secretStore: secretStore,
            httpTransport: transport,
            useOnDeviceAI: { false },
            byokConfig: { BYOKConfiguration(isEnabled: true) }
        )

        let drafts = await coordinator.parseNaturalLanguage(
            "早饭15元，打车38",
            ledgerID: env.ctx.ledgerID,
            referenceDate: ref,
            preferCloudBYOK: true
        )
        #expect(transport.requestCount == 1)
        #expect(drafts.count == 2)
        #expect(drafts[0].amountMinor == 1_500)
        #expect(drafts[0].tierUsed == .tier1Rules)
        #expect(drafts[1].amountMinor == 3_800)
        #expect(drafts[1].tierUsed == .tier1Rules)
    }
}

@Test func coordinatorUpgradesComplexUtteranceToBYOKWhenEnabled() async throws {
    let env = try makeSmartTestEnv()
    let envelope = try openAIEnvelope(
        content: #"[{"kind":"expense","amount":"90.00","merchant":"老王AA聚餐","category":"餐饮","days_ago":1}]"#
    )
    let mockHTTP = MockHTTPTransport { _ in MockHTTPTransport.jsonResponse(body: envelope) }
    let coordinator = SmartEntryCoordinator(
        database: env.db,
        merchantRuleRepository: env.ruleRepo,
        ledgerRepository: env.ledgerRepo,
        secretStore: MockSecretStore(initialKey: "sk-test-key"),
        httpTransport: mockHTTP,
        useOnDeviceAI: { false },
        byokConfig: { BYOKConfiguration(isEnabled: true) }
    )

    let ref = makeShanghaiDate(year: 2026, month: 12, day: 24)
    let drafts = await coordinator.parseNaturalLanguage(
        "昨天和老王AA聚餐他垫了180我先转他一半",
        ledgerID: env.ctx.ledgerID,
        referenceDate: ref
    )

    #expect(mockHTTP.requestCount == 1)
    #expect(drafts.count == 1)
    #expect(drafts[0].amountMinor == 9_000)
    #expect(drafts[0].tierUsed == .tier2BYOK)
    #expect(drafts[0].matchedCategoryID == env.category(direction: .expense, name: "餐饮").id)
}

@Test func foundationModelsParserHandlesEmptyAndAvailabilitySafely() async {
    _ = FoundationModelsParser.isHardwareAvailable
    let parser = FoundationModelsParser()
    let result = await parser.parse("   ")
    #expect(result == nil)
}

@Test func tier1PreservesChineseNounsAndDigitsInsideProductNames() {
    let ref = makeShanghaiDate(year: 2026, month: 12, day: 24, hour: 10, minute: 0)

    let flower = RuleBasedNaturalLanguageParser.parse("鲜花50", referenceDate: ref)
    #expect(flower.count == 1)
    #expect(flower[0].merchant == "鲜花")
    #expect(flower[0].amountMinor == 5_000)

    let tofu = RuleBasedNaturalLanguageParser.parse("豆花10", referenceDate: ref)
    #expect(tofu.count == 1)
    #expect(tofu[0].merchant == "豆花")
    #expect(tofu[0].amountMinor == 1_000)

    let downPayment = RuleBasedNaturalLanguageParser.parse("首付10000", referenceDate: ref)
    #expect(downPayment.count == 1)
    #expect(downPayment[0].merchant == "首付")
    #expect(downPayment[0].amountMinor == 1_000_000)

    let sevenEleven = RuleBasedNaturalLanguageParser.parse("昨天7-11买水5元", referenceDate: ref)
    #expect(sevenEleven.count == 1)
    #expect(sevenEleven[0].merchant == "7-11买水")
    #expect(sevenEleven[0].amountMinor == 500)
    #expect(shanghaiDayComponents(sevenEleven[0].occurredAtMs).day == 23)

    let iPhone = RuleBasedNaturalLanguageParser.parse("昨天买iPhone16花了5999", referenceDate: ref)
    #expect(iPhone.count == 1)
    #expect(iPhone[0].merchant == "iPhone16")
    #expect(iPhone[0].amountMinor == 599_900)
    #expect(shanghaiDayComponents(iPhone[0].occurredAtMs).day == 23)

    let iPhoneSpaced = RuleBasedNaturalLanguageParser.parse("昨天买iPhone16 5999元", referenceDate: ref)
    #expect(iPhoneSpaced.count == 1)
    #expect(iPhoneSpaced[0].merchant == "iPhone16")
    #expect(iPhoneSpaced[0].amountMinor == 599_900)
    #expect(shanghaiDayComponents(iPhoneSpaced[0].occurredAtMs).day == 23)
}

@Test func urlSessionTransportBlocksRedirectsAndSetsResourceTimeout() {
    let transport = URLSessionHTTPTransport()
    #expect(transport.session !== URLSession.shared)
    #expect(transport.session.configuration.timeoutIntervalForResource == 20)
    #expect(transport.session.configuration.httpShouldSetCookies == false)

    let delegate = URLSessionHTTPTransport.NoRedirectDelegate()
    let redirectResponse = HTTPURLResponse(
        url: URL(string: "https://api.openai.com/v1/chat/completions")!,
        statusCode: 302,
        httpVersion: "HTTP/1.1",
        headerFields: ["Location": "http://evil.example.com/steal"]
    )!
    let dummyTask = transport.session.dataTask(with: URL(string: "https://api.openai.com/v1/chat/completions")!)
    let redirectedRequest = URLRequest(url: URL(string: "http://evil.example.com/steal")!)

    var capturedRequest: URLRequest? = redirectedRequest
    delegate.urlSession(
        transport.session,
        task: dummyTask,
        willPerformHTTPRedirection: redirectResponse,
        newRequest: redirectedRequest
    ) { result in
        capturedRequest = result
    }
    #expect(capturedRequest == nil)
}

@Test func byokBuildCompletionsURLPreservesQueryAndRejectsInvalidFragmentsOrHosts() {
    let built = BYOKLLMParser.buildCompletionsURL(from: "https://api.example.com/v1?api-version=2025")
    #expect(built?.absoluteString == "https://api.example.com/v1/chat/completions?api-version=2025")
    #expect(BYOKLLMParser.isAllowedEndpointString("https://api.example.com/v1?api-version=2025"))

    let trailingSlash = BYOKLLMParser.buildCompletionsURL(from: "https://api.example.com/v1/?api-version=2025")
    #expect(trailingSlash?.absoluteString == "https://api.example.com/v1/chat/completions?api-version=2025")

    #expect(BYOKLLMParser.buildCompletionsURL(from: "https://api.example.com/v1?api-version=2025#frag") == nil)
    #expect(!BYOKLLMParser.isAllowedEndpointString("https://api.example.com/v1?api-version=2025#frag"))
    #expect(!BYOKLLMParser.isAllowedEndpointString("https://user:pass@api.example.com/v1"))
    #expect(!BYOKLLMParser.isAllowedEndpointString("http://api.example.com/v1"))
    #expect(!BYOKLLMParser.isAllowedEndpointString("https:///v1"))
    #expect(BYOKLLMParser.isAllowedEndpointString("http://127.0.0.1:11434/v1"))
}
