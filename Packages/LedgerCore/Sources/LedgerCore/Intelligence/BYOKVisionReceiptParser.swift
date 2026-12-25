import Foundation

public struct ParsedReceiptSplitLine: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var itemName: String
    public var amountMinor: Int64
    public var categoryHint: String?
    public var matchedCategoryID: UUID?

    public init(
        id: UUID = UUID(),
        itemName: String,
        amountMinor: Int64,
        categoryHint: String? = nil,
        matchedCategoryID: UUID? = nil
    ) {
        self.id = id
        self.itemName = itemName
        self.amountMinor = amountMinor
        self.categoryHint = categoryHint
        self.matchedCategoryID = matchedCategoryID
    }
}

public struct ParsedVisionReceipt: Sendable, Equatable {
    public let merchant: String?
    public let totalAmountMinor: Int64
    public let occurredAtMs: Int64
    public let note: String?
    public let splits: [ParsedReceiptSplitLine]

    public init(
        merchant: String?,
        totalAmountMinor: Int64,
        occurredAtMs: Int64,
        note: String? = nil,
        splits: [ParsedReceiptSplitLine]
    ) {
        self.merchant = merchant
        self.totalAmountMinor = totalAmountMinor
        self.occurredAtMs = occurredAtMs
        self.note = note
        self.splits = splits
    }
}

/// Opt-in BYOK multimodal vision parser for long supermarket receipts & complex bills with auto-splitting.
/// Hard privacy gate: NEVER accesses Keychain or network while `configuration.isEnabled == false`.
public struct BYOKVisionReceiptParser: Sendable {
    private static let requestTimeoutSeconds: TimeInterval = 30

    private static let systemPrompt = """
    你是严谨的中国小票与支付截图记账解析助手。只输出一个 JSON 对象，不要输出任何额外解释或 Markdown。
    字段规范：
    {
      "merchant": "商户名称（字符串，未知传 null）",
      "total_amount": "实际支付总金额（十进制数字字符串，如 86.50，忽略原价和优惠额）",
      "occurred_at": "YYYY-MM-DD HH:mm（未知传 null）",
      "note": "简短备注（可选）",
      "items": [
        { "name": "商品名或分组名", "amount": "该项分摊实付金额如 32.50", "category": "餐饮/交通/购物/日用/住房/医疗/娱乐/其他" }
      ]
    }
    要求：如果小票包含多个品类（如食品与日用品），按商品或品类拆入 items，且 items 金额之和必须等于 total_amount。
    """

    private struct VisionChatRequest: Encodable {
        struct ContentPart: Encodable {
            struct ImageURL: Encodable {
                let url: String
            }
            let type: String
            let text: String?
            let imageURL: ImageURL?

            enum CodingKeys: String, CodingKey {
                case type
                case text
                case imageURL = "image_url"
            }
        }

        struct Message: Encodable {
            let role: String
            let content: [ContentPart]
        }

        let model: String
        let temperature: Double
        let messages: [Message]
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }
            let message: Message
        }
        let choices: [Choice]
    }

    private struct DecodedReceiptJSON: Decodable {
        struct ItemJSON: Decodable {
            let name: String?
            let amount: FlexibleDecimalString?
            let category: String?
        }

        let merchant: String?
        let totalAmount: FlexibleDecimalString?
        let occurredAt: String?
        let note: String?
        let items: [ItemJSON]?

        enum CodingKeys: String, CodingKey {
            case merchant
            case totalAmount = "total_amount"
            case occurredAt = "occurred_at"
            case note
            case items
        }
    }

    private struct FlexibleDecimalString: Decodable {
        let stringValue: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let str = try? container.decode(String.self) {
                stringValue = str
            } else if let dec = try? container.decode(Decimal.self) {
                stringValue = NSDecimalNumber(decimal: dec).stringValue
            } else if let intVal = try? container.decode(Int64.self) {
                stringValue = String(intVal)
            } else {
                stringValue = ""
            }
        }
    }

    private let configuration: BYOKConfiguration
    private let secretStore: any SecretStore
    private let httpTransport: any HTTPTransport

    public init(
        configuration: BYOKConfiguration,
        secretStore: any SecretStore,
        httpTransport: any HTTPTransport
    ) {
        self.configuration = configuration
        self.secretStore = secretStore
        self.httpTransport = httpTransport
    }

    public func parseReceipt(
        jpegData: Data,
        availableCategories: [LedgerCore.Category] = [],
        referenceDate: Date = Date()
    ) async -> ParsedVisionReceipt? {
        guard configuration.isEnabled, !jpegData.isEmpty else {
            return nil
        }
        guard let endpointURL = BYOKLLMParser.buildCompletionsURL(from: configuration.baseURL),
              BYOKLLMParser.isAllowedEndpointURL(endpointURL) else {
            return nil
        }
        let apiKey = ((try? secretStore.loadAPIKey()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isLocal = endpointURL.scheme?.lowercased() == "http"
        if apiKey.isEmpty && !isLocal {
            return nil
        }
        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return nil }

        let dataURL = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        let payload = VisionChatRequest(
            model: model,
            temperature: 0,
            messages: [
                .init(role: "system", content: [.init(type: "text", text: Self.systemPrompt, imageURL: nil)]),
                .init(role: "user", content: [
                    .init(type: "text", text: "请解析这张小票或支付截图，提取商户、实付总金额，并按商品品类拆出 items。只返回 JSON。", imageURL: nil),
                    .init(type: "image_url", text: nil, imageURL: .init(url: dataURL))
                ])
            ]
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let body = try? encoder.encode(payload) else { return nil }
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.requestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body

        do {
            let (data, response) = try await httpTransport.send(request)
            guard (200...299).contains(response.statusCode) else { return nil }
            let chat = try JSONDecoder().decode(ChatResponse.self, from: data)
            guard let content = chat.choices.first?.message.content else { return nil }
            return Self.decodeContent(content, availableCategories: availableCategories, referenceDate: referenceDate)
        } catch {
            return nil
        }
    }

    public static func decodeContent(
        _ rawContent: String,
        availableCategories: [LedgerCore.Category],
        referenceDate: Date = Date()
    ) -> ParsedVisionReceipt? {
        let cleaned = stripMarkdownFences(rawContent)
        guard let data = cleaned.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(DecodedReceiptJSON.self, from: data) else {
            return nil
        }

        let expenseCategories = availableCategories.filter { $0.direction == .expense }
        var parsedSplits: [ParsedReceiptSplitLine] = []
        for item in decoded.items ?? [] {
            guard let rawAmt = item.amount?.stringValue,
                  let minor = try? Money.parseMinorUnits(rawAmt.replacingOccurrences(of: ",", with: "")),
                  minor > 0 else {
                continue
            }
            let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hint = item.category?.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchedCatID = matchCategory(hint: hint, in: expenseCategories)
            parsedSplits.append(
                ParsedReceiptSplitLine(
                    itemName: (name?.isEmpty == false ? name! : (hint ?? "消费项")),
                    amountMinor: minor,
                    categoryHint: hint,
                    matchedCategoryID: matchedCatID
                )
            )
        }

        let explicitTotal: Int64? = decoded.totalAmount.flatMap { raw in
            let cleanedTotal = raw.stringValue
                .replacingOccurrences(of: ",", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return try? Money.parseMinorUnits(cleanedTotal)
        }

        let totalMinor: Int64
        if let explicitTotal, explicitTotal > 0 {
            totalMinor = explicitTotal
        } else {
            let sum = parsedSplits.reduce(Int64(0)) { $0 + $1.amountMinor }
            guard sum > 0 else { return nil }
            totalMinor = sum
        }

        // Reconcile split sum to match actual paid total if discount/rounding caused minor drift.
        if parsedSplits.count > Int(totalMinor) {
            parsedSplits = []
        } else if !parsedSplits.isEmpty {
            let splitSum = parsedSplits.reduce(Int64(0)) { $0 + $1.amountMinor }
            if splitSum != totalMinor && splitSum > 0 {
                let ratio = Decimal(totalMinor) / Decimal(splitSum)
                var adjustedSum: Int64 = 0
                for idx in parsedSplits.indices {
                    if idx == parsedSplits.count - 1 {
                        parsedSplits[idx].amountMinor = totalMinor - adjustedSum
                    } else {
                        let remainingAfterThis = Int64(parsedSplits.count - 1 - idx)
                        let maxAllowed = totalMinor - adjustedSum - remainingAfterThis
                        var scaled = Decimal(parsedSplits[idx].amountMinor) * ratio
                        var rounded = Decimal()
                        NSDecimalRound(&rounded, &scaled, 0, .plain)
                        let rawVal = NSDecimalNumber(decimal: rounded).int64Value
                        let val = min(max(1, rawVal), maxAllowed)
                        parsedSplits[idx].amountMinor = val
                        adjustedSum += val
                    }
                }
            }
        }

        let occurredMs = parseOccurredAtMs(decoded.occurredAt, fallback: referenceDate)
        let merchant = decoded.merchant?.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = decoded.note?.trimmingCharacters(in: .whitespacesAndNewlines)

        return ParsedVisionReceipt(
            merchant: (merchant?.isEmpty == false) ? merchant : nil,
            totalAmountMinor: totalMinor,
            occurredAtMs: occurredMs,
            note: (note?.isEmpty == false) ? note : nil,
            splits: parsedSplits
        )
    }

    private static func stripMarkdownFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            }
            if let lastFence = text.range(of: "```", options: .backwards) {
                text = String(text[..<lastFence.lowerBound])
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matchCategory(hint: String?, in categories: [LedgerCore.Category]) -> UUID? {
        guard let hint, !hint.isEmpty else { return categories.first?.id }
        if let exact = categories.first(where: { $0.name.caseInsensitiveCompare(hint) == .orderedSame }) {
            return exact.id
        }
        if let partial = categories.first(where: { $0.name.contains(hint) || hint.contains($0.name) }) {
            return partial.id
        }
        return categories.first?.id
    }

    private static func parseOccurredAtMs(_ raw: String?, fallback: Date) -> Int64 {
        let fallbackMs = Int64((fallback.timeIntervalSince1970 * 1000).rounded())
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return fallbackMs
        }
        let fmts = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy/MM/dd HH:mm", "yyyy-MM-dd"]
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        for fmt in fmts {
            df.dateFormat = fmt
            if let date = df.date(from: raw) {
                return Int64((date.timeIntervalSince1970 * 1000).rounded())
            }
        }
        return fallbackMs
    }
}
