import Foundation

public enum InboxSource: String, Codable, Sendable, CaseIterable {
    case applePay = "apple_pay"
    case bankSMS = "bank_sms"
    case screenshotOCR = "screenshot_ocr"
    case naturalLanguage = "natural_language"
    case shortcut
}

public enum PendingInboxStatus: String, Codable, Sendable, CaseIterable {
    case pending
    case confirmed
    case dismissed
}

public struct ParsedAutomationDraft: Sendable, Equatable {
    public let source: InboxSource
    public let kind: TransactionKind
    public let amountMinor: Int64
    public let occurredAtMs: Int64
    public let merchant: String?
    public let accountHint: String?
    public let cardLast4: String?
    public let note: String?
    public let confidence: Int
    public let rawText: String

    public init(
        source: InboxSource,
        kind: TransactionKind,
        amountMinor: Int64,
        occurredAtMs: Int64,
        merchant: String? = nil,
        accountHint: String? = nil,
        cardLast4: String? = nil,
        note: String? = nil,
        confidence: Int,
        rawText: String
    ) {
        self.source = source
        self.kind = kind
        self.amountMinor = amountMinor
        self.occurredAtMs = occurredAtMs
        self.merchant = merchant
        self.accountHint = accountHint
        self.cardLast4 = cardLast4
        self.note = note
        self.confidence = confidence
        self.rawText = rawText
    }
}

public enum BankSMSParser {
    private static let otpKeywords = [
        "验证码", "动态密码", "校验码", "安全码", "激活码", "随机码"
    ]
    private static let ccbMarkers = [
        "[建设银行]", "【建设银行】", "中国建设银行", "建设银行", "建行", "龙卡", "95533"
    ]
    private static let genericBanks: [(name: String, markers: [String])] = [
        ("招商银行", ["招商银行", "招行", "95555"]),
        ("工商银行", ["工商银行", "工行", "95588"]),
        ("农业银行", ["农业银行", "农行", "95599"]),
        ("中国银行", ["中国银行", "中行", "95566"]),
        ("交通银行", ["交通银行", "交行", "95559"]),
        ("平安银行", ["平安银行", "95511"]),
        ("中信银行", ["中信银行", "95558"]),
        ("浦发银行", ["浦发银行", "95528"]),
        ("兴业银行", ["兴业银行", "95561"]),
        ("民生银行", ["民生银行", "95568"]),
        ("光大银行", ["光大银行", "95595"]),
        ("广发银行", ["广发银行", "95508"]),
        ("邮储银行", ["邮储银行", "中国邮政储蓄银行", "95580"]),
        ("华夏银行", ["华夏银行", "95577"]),
        ("上海银行", ["上海银行", "95594"]),
        ("北京银行", ["北京银行", "95526"]),
        ("宁波银行", ["宁波银行", "95574"]),
        ("微众银行", ["微众银行", "95384"]),
        ("网商银行", ["网商银行", "95188"]),
        ("支付宝", ["支付宝", "花呗"]),
        ("微信支付", ["微信支付", "财付通"])
    ]
    private static let promoPrefixes = ["满", "最高", "可享", "预计", "拟", "应"]
    private static let excludedParenTokens = [
        "余额", "额度", "人民币", "RMB", "CNY", "手续费", "建设银行", "建行", "已入账", "已扣款", "仅供参考", "银行"
    ]

    // Ordered longest-first so refund clauses like "退货/退款入账" match before "入账".
    private static let actionAmountRegex = try! NSRegularExpression(
        pattern: #"(退货/退款入账|退款入账|退货入账|消费退款|消费退货|退款|退货|刷卡消费|银联消费|快捷支付|网上支付|支付宝扣款|财付通扣款|转账支出|消费支出|消费|支出|扣款|转出|取款|支取|付款|支付|工资收入|代发工资|存入工资|转账收入|收入|存入|入账|转入|代发)(?:\s*(?:金额)?[为:：]?)?\s*(人民币|RMB|CNY|¥|￥)?\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)(?!\d|\.\d)\s*(元)?"#,
        options: [.caseInsensitive]
    )
    private static let cardLast4Patterns = [
        try! NSRegularExpression(pattern: #"尾号(?:为)?\s*(\d{4})"#),
        try! NSRegularExpression(pattern: #"(?:账户|卡号)(?:尾号)?\s*\*?(\d{4})"#),
        try! NSRegularExpression(pattern: #"(\d{4})卡"#)
    ]
    private static let explicitMerchantRegex = try! NSRegularExpression(
        pattern: #"(?:商户(?:名称)?|对方户名|交易地点)[：:]\s*([^，,。；;、\]】()（）\n]+)"#
    )
    private static let parenMerchantRegex = try! NSRegularExpression(
        pattern: #"[（(]([^）)\n]{1,40})[）)]"#
    )
    private static let dateTimeRegex = try! NSRegularExpression(
        pattern: #"(?:(\d{4})年)?(\d{1,2})月(\d{1,2})日(?:\s*(\d{1,2})[时:](\d{1,2})分?)?"#
    )

    public static func parse(_ smsText: String, receivedAt: Date = Date()) -> ParsedAutomationDraft? {
        let trimmed = smsText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !otpKeywords.contains(where: { trimmed.contains($0) }) else { return nil }

        let bankMatch: (name: String, isCCB: Bool)
        if ccbMarkers.contains(where: { trimmed.contains($0) }) {
            bankMatch = ("建设银行", true)
        } else if let generic = genericBanks.first(where: { bank in
            bank.markers.contains(where: { trimmed.contains($0) })
        }) {
            bankMatch = (generic.name, false)
        } else {
            return nil
        }

        guard let actionMatch = extractTransactionClause(from: trimmed) else {
            return nil
        }

        let cardLast4 = extractCardLast4(from: trimmed)
        let merchant = extractMerchant(from: trimmed, after: actionMatch.range)
        let occurredAtMs = extractOccurredAtMs(from: trimmed, receivedAt: receivedAt)
        let accountHint = buildAccountHint(bankName: bankMatch.name, in: trimmed)

        var confidence = bankMatch.isCCB ? 86 : 75
        if cardLast4 != nil { confidence += 3 }
        if merchant != nil { confidence += 3 }

        return ParsedAutomationDraft(
            source: .bankSMS,
            kind: actionMatch.kind,
            amountMinor: actionMatch.amountMinor,
            occurredAtMs: occurredAtMs,
            merchant: merchant,
            accountHint: accountHint,
            cardLast4: cardLast4,
            note: nil,
            confidence: min(100, confidence),
            rawText: trimmed
        )
    }

    private struct ActionMatch {
        let kind: TransactionKind
        let amountMinor: Int64
        let range: NSRange
    }

    private static func extractTransactionClause(from text: String) -> ActionMatch? {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in actionAmountRegex.matches(in: text, options: [], range: fullRange) {
            guard let action = captureGroup(1, in: match, text: text),
                  let rawAmount = captureGroup(3, in: match, text: text) else {
                continue
            }
            let hasCurrencyPrefix = captureGroup(2, in: match, text: text) != nil
            let hasCurrencySuffix = captureGroup(4, in: match, text: text) != nil
            guard hasCurrencyPrefix || hasCurrencySuffix || rawAmount.contains(".") else {
                continue
            }
            if let matchRange = Range(match.range, in: text) {
                let prefixWindow = text[..<matchRange.lowerBound].suffix(4)
                if promoPrefixes.contains(where: { prefixWindow.hasSuffix($0) }) {
                    continue
                }
            }

            let sanitized = rawAmount
                .replacingOccurrences(of: ",", with: "")
                .replacingOccurrences(of: "，", with: "")
            guard let minor = try? Money.parseMinorUnits(sanitized), minor > 0 else {
                continue
            }

            return ActionMatch(
                kind: classifyDirection(action: action),
                amountMinor: minor,
                range: match.range
            )
        }
        return nil
    }

    private static func classifyDirection(action: String) -> TransactionKind {
        if action.contains("退货") || action.contains("退款") {
            return .refund
        }
        if action.contains("工资")
            || action.contains("收入")
            || action.contains("存入")
            || action.contains("入账")
            || action.contains("转入")
            || action.contains("代发") {
            return .income
        }
        return .expense
    }

    private static func extractCardLast4(from text: String) -> String? {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for regex in cardLast4Patterns {
            if let match = regex.firstMatch(in: text, options: [], range: fullRange),
               let digits = captureGroup(1, in: match, text: text) {
                return digits
            }
        }
        return nil
    }

    private static func extractMerchant(from text: String, after actionRange: NSRange) -> String? {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        if let match = explicitMerchantRegex.firstMatch(in: text, options: [], range: fullRange),
           let raw = captureGroup(1, in: match, text: text) {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return cleaned
            }
        }

        let tailStart = actionRange.location + actionRange.length
        guard tailStart < fullRange.length else { return nil }
        let tailRange = NSRange(location: tailStart, length: fullRange.length - tailStart)
        for match in parenMerchantRegex.matches(in: text, options: [], range: tailRange) {
            guard let raw = captureGroup(1, in: match, text: text) else { continue }
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty,
                  !excludedParenTokens.contains(where: { cleaned.localizedCaseInsensitiveContains($0) }) else {
                continue
            }
            return cleaned
        }
        return nil
    }

    private static func extractOccurredAtMs(from text: String, receivedAt: Date) -> Int64 {
        let fallbackMs = Int64((receivedAt.timeIntervalSince1970 * 1000).rounded())
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = dateTimeRegex.firstMatch(in: text, options: [], range: fullRange),
              let monthStr = captureGroup(2, in: match, text: text),
              let dayStr = captureGroup(3, in: match, text: text),
              let month = Int(monthStr), (1...12).contains(month),
              let day = Int(dayStr), (1...31).contains(day) else {
            return fallbackMs
        }

        let hour = captureGroup(4, in: match, text: text).flatMap(Int.init) ?? 0
        let minute = captureGroup(5, in: match, text: text).flatMap(Int.init) ?? 0
        guard (0...23).contains(hour), (0...59).contains(minute) else {
            return fallbackMs
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
        let receivedComponents = calendar.dateComponents([.year, .month, .day], from: receivedAt)
        guard let receivedYear = receivedComponents.year,
              let receivedMonth = receivedComponents.month,
              let receivedDay = receivedComponents.day else {
            return fallbackMs
        }

        let year: Int
        if let explicitYear = captureGroup(1, in: match, text: text).flatMap(Int.init) {
            year = explicitYear
        } else if month > receivedMonth || (month == receivedMonth && day > receivedDay + 1) {
            year = receivedYear - 1
        } else {
            year = receivedYear
        }

        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0)
        guard let date = calendar.date(from: components) else {
            return fallbackMs
        }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
        guard roundTrip.year == year, roundTrip.month == month, roundTrip.day == day else {
            return fallbackMs
        }
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private static func buildAccountHint(bankName: String, in text: String) -> String {
        if text.contains("信用卡") || text.contains("贷记卡") {
            return "\(bankName)信用卡"
        }
        if text.contains("储蓄卡") || text.contains("借记卡") || text.contains("活期") {
            return "\(bankName)储蓄卡"
        }
        return bankName
    }

    private static func captureGroup(_ index: Int, in match: NSTextCheckingResult, text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }
}
