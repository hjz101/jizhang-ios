import Foundation
#if canImport(Security)
import Security
#endif

public enum ParsingTier: String, Codable, Sendable, Equatable {
    case tier1Rules
    case tier2OnDevice
    case tier2BYOK
}

public struct ParsedEntryDraft: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: TransactionKind
    public var amountMinor: Int64
    public var merchant: String
    public var categoryHint: String?
    public var matchedCategoryID: UUID?
    public var matchedAccountID: UUID?
    public var matchedSpendIntent: SpendIntent?
    public var note: String?
    public var occurredAtMs: Int64
    public var confidence: Int
    public var tierUsed: ParsingTier

    public init(
        id: UUID = UUID(),
        kind: TransactionKind,
        amountMinor: Int64,
        merchant: String,
        categoryHint: String? = nil,
        matchedCategoryID: UUID? = nil,
        matchedAccountID: UUID? = nil,
        matchedSpendIntent: SpendIntent? = nil,
        note: String? = nil,
        occurredAtMs: Int64,
        confidence: Int,
        tierUsed: ParsingTier
    ) {
        self.id = id
        self.kind = kind
        self.amountMinor = amountMinor
        self.merchant = merchant
        self.categoryHint = categoryHint
        self.matchedCategoryID = matchedCategoryID
        self.matchedAccountID = matchedAccountID
        self.matchedSpendIntent = matchedSpendIntent
        self.note = note
        self.occurredAtMs = occurredAtMs
        self.confidence = confidence
        self.tierUsed = tierUsed
    }
}

/// Non-secret BYOK configuration. API keys are intentionally excluded and stored in `SecretStore`.
public struct BYOKConfiguration: Codable, Sendable, Equatable {
    public static let defaultBaseURL = "https://api.openai.com/v1"
    public static let defaultModel = "gpt-4o-mini"
    public static let defaultValue = BYOKConfiguration()

    public var isEnabled: Bool
    public var baseURL: String
    public var model: String

    public init(
        isEnabled: Bool = false,
        baseURL: String = Self.defaultBaseURL,
        model: String = Self.defaultModel
    ) {
        self.isEnabled = isEnabled
        self.baseURL = baseURL
        self.model = model
    }
}

public enum SecretStoreError: Error, Sendable, Equatable {
    case keychainFailure(OSStatus)
    case invalidUTF8
    case unsupportedPlatform
}

public protocol SecretStore: Sendable {
    func saveAPIKey(_ key: String) throws
    func loadAPIKey() throws -> String?
    func deleteAPIKey() throws
}

public struct KeychainSecretStore: SecretStore {
    public static let defaultService = "com.local.jizhang.byok"
    public static let defaultAccount = "api_key"

    private let service: String
    private let account: String

    public init(
        service: String = Self.defaultService,
        account: String = Self.defaultAccount
    ) {
        self.service = service
        self.account = account
    }

    public func saveAPIKey(_ key: String) throws {
        #if canImport(Security)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try deleteAPIKey()
            return
        }

        let data = Data(trimmed.utf8)
        let query = baseQuery()
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw SecretStoreError.keychainFailure(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SecretStoreError.keychainFailure(addStatus)
        }
        #else
        throw SecretStoreError.unsupportedPlatform
        #endif
    }

    public func loadAPIKey() throws -> String? {
        #if canImport(Security)
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.keychainFailure(status)
        }
        guard let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.invalidUTF8
        }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
        #else
        throw SecretStoreError.unsupportedPlatform
        #endif
    }

    public func deleteAPIKey() throws {
        #if canImport(Security)
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.keychainFailure(status)
        }
        #else
        throw SecretStoreError.unsupportedPlatform
        #endif
    }

    #if canImport(Security)
    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
    #endif
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPTransport: HTTPTransport {
    private static let defaultSession = makeDefaultSession()

    let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.defaultSession
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, httpResponse)
    }

    static func makeDefaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 20
        configuration.httpShouldSetCookies = false
        return URLSession(
            configuration: configuration,
            delegate: NoRedirectDelegate(),
            delegateQueue: nil
        )
    }

    final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            // Never follow redirects so Authorization headers cannot leak to HTTP or disallowed hosts.
            completionHandler(nil)
        }
    }
}

// MARK: - Internal Shared Parsing Helpers

enum SmartParsingCalendar {
    static func shanghai() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar
    }

    static func timestampMs(referenceDate: Date, dayOffset: Int) -> Int64 {
        let calendar = shanghai()
        let date = calendar.date(byAdding: .day, value: dayOffset, to: referenceDate) ?? referenceDate
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}

enum SmartEntryPrompt {
    static let systemInstructions = """
    You extract personal bookkeeping entries from Chinese natural language.
    Return ONLY a JSON array (no prose) of objects matching this schema:
    [{"kind":"expense|income","amount":"15.00","merchant":"...","category":"...","note":"...","days_ago":0}]
    Rules:
    - "amount" must be a positive decimal string with at most 2 fractional digits.
    - "kind" must be "expense", "income", "refund", or "transfer".
    - "days_ago" is a non-negative integer relative to today (0=today, 1=yesterday, 2=day before yesterday).
    - Use concise Chinese category names such as 餐饮, 交通, 购物, 日用, 住房, 医疗, 娱乐, 人情, 手续费, 工资, 奖金, 其他.
    """
}

enum SmartEntryJSONDecoder {
    private struct RawEntry: Decodable {
        let kind: String
        let amountString: String?
        let merchant: String?
        let category: String?
        let note: String?
        let daysAgo: Int?

        private enum CodingKeys: String, CodingKey {
            case kind
            case amount
            case merchant
            case category
            case note
            case daysAgo = "days_ago"
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.kind = try container.decode(String.self, forKey: .kind)

            if let str = try? container.decode(String.self, forKey: .amount) {
                self.amountString = str
            } else if let decimal = try? container.decode(Decimal.self, forKey: .amount) {
                self.amountString = Self.exactDecimalString(decimal)
            } else {
                self.amountString = nil
            }

            self.merchant = try container.decodeIfPresent(String.self, forKey: .merchant)
            self.category = try container.decodeIfPresent(String.self, forKey: .category)
            self.note = try container.decodeIfPresent(String.self, forKey: .note)
            self.daysAgo = try container.decodeIfPresent(Int.self, forKey: .daysAgo)
        }

        private static func exactDecimalString(_ decimal: Decimal) -> String {
            var value = decimal
            return NSDecimalString(&value, Locale(identifier: "en_US_POSIX"))
        }
    }

    static func decode(
        _ rawContent: String,
        referenceDate: Date,
        tier: ParsingTier,
        defaultConfidence: Int
    ) -> [ParsedEntryDraft]? {
        let cleaned = stripMarkdownCodeFences(rawContent)
        guard !cleaned.isEmpty, let data = cleaned.data(using: .utf8) else {
            return nil
        }

        guard let entries = try? JSONDecoder().decode([RawEntry].self, from: data) else {
            return nil
        }

        var drafts: [ParsedEntryDraft] = []
        drafts.reserveCapacity(entries.count)

        for entry in entries {
            guard let kind = parseKind(entry.kind),
                  let rawAmount = entry.amountString,
                  let amountMinor = parsePositiveMinorUnits(rawAmount) else {
                continue
            }

            let categoryHint = trimmedNonEmpty(entry.category)
            let merchant = trimmedNonEmpty(entry.merchant) ?? categoryHint ?? "记账"
            let note = trimmedNonEmpty(entry.note)
            let daysAgo = max(0, min(entry.daysAgo ?? 0, 3_650))
            let occurredAtMs = SmartParsingCalendar.timestampMs(
                referenceDate: referenceDate,
                dayOffset: -daysAgo
            )

            drafts.append(
                ParsedEntryDraft(
                    kind: kind,
                    amountMinor: amountMinor,
                    merchant: merchant,
                    categoryHint: categoryHint,
                    matchedCategoryID: nil,
                    note: note,
                    occurredAtMs: occurredAtMs,
                    confidence: defaultConfidence,
                    tierUsed: tier
                )
            )
        }

        return drafts.isEmpty ? nil : drafts
    }

    static func stripMarkdownCodeFences(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```") else {
            return text
        }
        if let firstNewline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstNewline)...])
        } else {
            return ""
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("```") {
            text = String(text.dropLast(3))
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseKind(_ raw: String) -> TransactionKind? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "expense": return .expense
        case "income": return .income
        case "refund": return .refund
        case "transfer": return .transfer
        default: return nil
        }
    }

    private static func parsePositiveMinorUnits(_ raw: String) -> Int64? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["¥", "￥", "$"] {
            if cleaned.hasPrefix(prefix) {
                cleaned = String(cleaned.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard let minor = try? Money.parseMinorUnits(cleaned), minor > 0 else {
            return nil
        }
        return minor
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
