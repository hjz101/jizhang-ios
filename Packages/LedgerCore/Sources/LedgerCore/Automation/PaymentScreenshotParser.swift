import Foundation

public enum PaymentScreenshotParser {
    private static let ignoreAmountKeywords = [
        "余额", "可用余额", "剩余", "当前余额", "账户余额", "零钱余额", "额度", "可用额度", "剩余额度",
        "优惠", "立减", "折扣", "红包", "满减", "减免", "抵扣", "券", "补贴", "返现", "积分",
        "单号", "订单号", "账单号", "流水号", "商户单号", "交易单号", "参考号", "编号",
        "原价", "商品金额", "订单金额", "手续费", "服务费", "运费"
    ]
    private static let unpaidStatusKeywords = [
        "待支付", "待付款", "未支付", "等待付款", "已取消", "交易关闭", "支付失败", "付款失败"
    ]
    private static let statusHeaders = [
        "支付成功", "付款成功", "交易成功", "转账成功", "充值成功",
        "退款成功", "已退款", "已支付", "已完成", "收款成功", "已收款", "账单详情", "退款详情", "已付款"
    ]
    private static let explicitPlatformMarkers = [
        "微信支付", "微信零钱", "支付宝", "余额宝", "花呗", "美团支付", "美团月付", "美团外卖",
        "京东支付", "京东白条", "拼多多", "抖音支付", "饿了么", "滴滴出行", "淘宝", "盒马", "山姆", "Apple Pay"
    ]
    private static let methodLabels = [
        "支付方式", "付款方式", "扣款方式", "付款账户", "支付账户", "退款去向", "入账账户"
    ]
    private static let merchantLabels = ["商户名称", "商户", "收款方", "交易对象"]
    private static let uiNoiseLines: Set<String> = [
        "完成", "关闭", "返回", "确定", "我知道了", "查看详情", "交易时间", "支付时间",
        "付款时间", "创建时间", "商品", "备注", "商家订单", "当前状态", "更多",
        "微信支付", "支付宝", "美团支付", "京东支付", "Apple Pay", "账单详情", "退款详情"
    ]

    private static let standaloneAmountRegex = try! NSRegularExpression(
        pattern: #"^([+\-−])?\s*(人民币|RMB|CNY|¥|￥)?\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)\s*(元)?$"#,
        options: [.caseInsensitive]
    )
    private static let labeledAmountRegex = try! NSRegularExpression(
        pattern: #"(实付金额|实付款|实际支付|实付|支付金额|付款金额|消费金额|扣款金额|退款金额|收款金额|合计实付|应付金额)\s*[：:]?\s*([+\-−])?\s*(人民币|RMB|CNY|¥|￥)?\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)(?!\d|\.\d)\s*(元)?"#,
        options: [.caseInsensitive]
    )
    private static let splitPaidLabels: Set<String> = [
        "实付金额", "实付款", "实际支付", "实付", "支付金额", "付款金额", "合计实付"
    ]
    private static let embeddedCurrencyRegex = try! NSRegularExpression(
        pattern: #"([+\-−])?\s*(¥|￥|RMB|CNY)\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)(?!\d|\.\d)"#,
        options: [.caseInsensitive]
    )
    private static let bareLongDigitsRegex = try! NSRegularExpression(pattern: #"\d{8,}"#)
    private static let cardLast4Patterns = [
        try! NSRegularExpression(pattern: #"尾号\s*(\d{4})"#),
        try! NSRegularExpression(pattern: #"[（(]\s*(\d{4})\s*[)）]"#)
    ]
    private static let timestampRegex = try! NSRegularExpression(
        pattern: #"(\d{4})[-/年](\d{1,2})[-/月](\d{1,2})日?(?:\s+(\d{1,2}):(\d{1,2})(?::(\d{1,2}))?)?"#
    )

    private struct AmountCandidate {
        let lineIndex: Int
        let minorUnits: Int64
        let isPositiveExplicit: Bool
        let score: Int
    }

    public static func parse(lines: [String], capturedAt: Date = Date()) -> ParsedAutomationDraft? {
        let normalized = lines
            .map(BillParsingSupport.normalizeCell)
            .filter { !$0.isEmpty }
        guard !normalized.isEmpty else { return nil }

        let rawText = normalized.joined(separator: "\n")
        // Reject unpaid / cancelled / failed order screens so accidental screenshots never double-book.
        let hasUnpaidMarker = unpaidStatusKeywords.contains(where: { rawText.contains($0) })
        let hasSuccessHeader = statusHeaders.contains(where: { rawText.contains($0) })
        if hasUnpaidMarker && !hasSuccessHeader {
            return nil
        }

        let hasStatusHeader = normalized.contains { line in
            statusHeaders.contains(where: { line.contains($0) })
        }
        let hasPlatformHint = explicitPlatformMarkers.contains(where: { rawText.localizedCaseInsensitiveContains($0) })
            || (hasStatusHeader && (rawText.contains("支付方式") || rawText.contains("付款方式") || rawText.contains("交易单号") || rawText.contains("账单号")))

        guard let amount = extractPrimaryAmount(from: normalized) else {
            return nil
        }

        let kind = classifyKind(lines: normalized, isPositiveExplicit: amount.isPositiveExplicit)
        let accountHint = extractAccountHint(from: normalized)
        let cardLast4 = accountHint.flatMap(extractCardLast4(from:))
        let merchant = extractMerchant(from: normalized, amountLineIndex: amount.lineIndex)
        let occurredAtMs = extractTimestampMs(from: normalized, capturedAt: capturedAt)

        var confidence = amount.score >= 85 ? 30 : 20
        if hasPlatformHint { confidence += 25 }
        if hasStatusHeader { confidence += 20 }
        if merchant != nil { confidence += 10 }
        if accountHint != nil || cardLast4 != nil { confidence += 10 }

        return ParsedAutomationDraft(
            source: .screenshotOCR,
            kind: kind,
            amountMinor: amount.minorUnits,
            occurredAtMs: occurredAtMs,
            merchant: merchant,
            accountHint: accountHint,
            cardLast4: cardLast4,
            note: nil,
            confidence: min(100, confidence),
            rawText: rawText
        )
    }

    private static func isIgnoredAmountLine(_ line: String) -> Bool {
        if ignoreAmountKeywords.contains(where: { line.contains($0) }) {
            return true
        }
        if methodLabels.contains(where: { line.hasPrefix($0) }) {
            return true
        }
        let fullRange = NSRange(line.startIndex..<line.endIndex, in: line)
        if bareLongDigitsRegex.firstMatch(in: line, options: [], range: fullRange) != nil {
            return true
        }
        return false
    }

    private static func extractPrimaryAmount(from lines: [String]) -> AmountCandidate? {
        var best: AmountCandidate?

        func consider(_ candidate: AmountCandidate) {
            if let current = best {
                if candidate.score > current.score {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }

        for (index, line) in lines.enumerated() {
            let trimmedLabel = line.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":：")))
            if splitPaidLabels.contains(trimmedLabel), index + 1 < lines.count {
                let nextLine = lines[index + 1]
                let nextRange = NSRange(nextLine.startIndex..<nextLine.endIndex, in: nextLine)
                if let match = standaloneAmountRegex.firstMatch(in: nextLine, options: [], range: nextRange),
                   let rawNumber = captureGroup(3, in: match, text: nextLine),
                   let minor = parsePositiveMinor(rawNumber) {
                    let sign = captureGroup(1, in: match, text: nextLine)
                    consider(AmountCandidate(
                        lineIndex: index + 1,
                        minorUnits: minor,
                        isPositiveExplicit: sign == "+",
                        score: 122
                    ))
                    continue
                }
            }

            if isIgnoredAmountLine(line) || line.contains("%") {
                continue
            }
            let fullRange = NSRange(line.startIndex..<line.endIndex, in: line)

            if let match = standaloneAmountRegex.firstMatch(in: line, options: [], range: fullRange),
               let rawNumber = captureGroup(3, in: match, text: line) {
                let sign = captureGroup(1, in: match, text: line)
                let hasCurrency = captureGroup(2, in: match, text: line) != nil || captureGroup(4, in: match, text: line) != nil
                let hasDecimal = rawNumber.contains(".")
                guard hasCurrency || hasDecimal else { continue }
                guard let minor = parsePositiveMinor(rawNumber) else { continue }
                var score = hasCurrency ? 100 : 85
                if hasDecimal { score += 10 }
                if sign != nil { score += 5 }
                consider(AmountCandidate(
                    lineIndex: index,
                    minorUnits: minor,
                    isPositiveExplicit: sign == "+",
                    score: score
                ))
                continue
            }

            if let match = labeledAmountRegex.firstMatch(in: line, options: [], range: fullRange),
               let label = captureGroup(1, in: match, text: line),
               let rawNumber = captureGroup(4, in: match, text: line) {
                let sign = captureGroup(2, in: match, text: line)
                let hasCurrency = captureGroup(3, in: match, text: line) != nil || captureGroup(5, in: match, text: line) != nil
                guard hasCurrency || rawNumber.contains(".") else { continue }
                guard let minor = parsePositiveMinor(rawNumber) else { continue }
                let score = (label.contains("实付") || label == "实际支付") ? 120 : 95
                consider(AmountCandidate(
                    lineIndex: index,
                    minorUnits: minor,
                    isPositiveExplicit: sign == "+",
                    score: score
                ))
                continue
            }

            if let match = embeddedCurrencyRegex.firstMatch(in: line, options: [], range: fullRange),
               let rawNumber = captureGroup(3, in: match, text: line),
               let minor = parsePositiveMinor(rawNumber) {
                let sign = captureGroup(1, in: match, text: line)
                consider(AmountCandidate(
                    lineIndex: index,
                    minorUnits: minor,
                    isPositiveExplicit: sign == "+",
                    score: 60
                ))
            }
        }

        return best
    }

    private static func classifyKind(lines: [String], isPositiveExplicit: Bool) -> TransactionKind {
        let joined = lines.joined(separator: "\n")
        if joined.contains("退款成功")
            || joined.contains("已退款")
            || joined.contains("退款详情")
            || joined.contains("交易退款") {
            return .refund
        }
        if joined.contains("收款成功")
            || joined.contains("已收款")
            || joined.contains("收款到账")
            || isPositiveExplicit {
            return .income
        }
        return .expense
    }

    private static let nonMethodLineKeywords = [
        "优惠", "立减", "折扣", "红包", "满减", "减免", "抵扣", "券", "补贴", "返现", "积分",
        "单号", "订单号", "账单号", "流水号", "商户单号", "交易单号", "参考号", "编号"
    ]
    private static let paymentMethodMarkers = [
        "余额宝", "零钱通", "零钱", "花呗", "白条", "银行", "卡", "微信", "支付宝"
    ]

    private static func extractAccountHint(from lines: [String]) -> String? {
        for (index, line) in lines.enumerated() {
            guard let label = methodLabels.first(where: { line.hasPrefix($0) }) else {
                continue
            }
            let suffix = line.dropFirst(label.count)
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":：")))
            if !suffix.isEmpty && suffix != "/" {
                return suffix
            }
            if index + 1 < lines.count {
                let nextLine = lines[index + 1]
                if isValidAccountHintLine(nextLine) {
                    return nextLine
                }
            }
        }
        return nil
    }

    private static func isValidAccountHintLine(_ line: String) -> Bool {
        guard !line.isEmpty,
              line != "/",
              !methodLabels.contains(where: { line.hasPrefix($0) }),
              !isStandaloneAmount(line),
              !nonMethodLineKeywords.contains(where: { line.contains($0) }) else {
            return false
        }
        let fullRange = NSRange(line.startIndex..<line.endIndex, in: line)
        if bareLongDigitsRegex.firstMatch(in: line, options: [], range: fullRange) != nil {
            return false
        }
        if line.contains("余额") || line.contains("额度") || line.contains("剩余") {
            let hasAmountCue = line.contains("¥")
                || line.contains("￥")
                || line.rangeOfCharacter(from: .decimalDigits) != nil
                || line.range(of: "RMB", options: .caseInsensitive) != nil
                || line.range(of: "CNY", options: .caseInsensitive) != nil
            guard !hasAmountCue,
                  paymentMethodMarkers.contains(where: { line.contains($0) }) else {
                return false
            }
        }
        return true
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

    private static func extractMerchant(from lines: [String], amountLineIndex: Int) -> String? {
        for line in lines where !isIgnoredAmountLine(line) {
            for label in merchantLabels where line.hasPrefix(label) {
                let remainder = line.dropFirst(label.count)
                guard let first = remainder.first, first == ":" || first == "：" || first.isWhitespace else {
                    continue
                }
                let suffix = remainder
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":：")))
                if !suffix.isEmpty && suffix != "/" {
                    return suffix
                }
            }
        }

        // Receipts typically place merchant directly between status header and primary amount.
        for candidate in lines[..<amountLineIndex].reversed() {
            if isMerchantCandidate(candidate) {
                return candidate
            }
        }
        return nil
    }

    private static let uiNoisePrefixes = [
        "交易时间", "支付时间", "付款时间", "创建时间", "商家订单", "当前状态", "商品", "备注"
    ]

    private static func isMerchantCandidate(_ line: String) -> Bool {
        if uiNoiseLines.contains(line) { return false }
        if uiNoisePrefixes.contains(where: { line.hasPrefix($0) }) { return false }
        if statusHeaders.contains(where: { line == $0 || line.contains($0) }) { return false }
        if methodLabels.contains(where: { line.hasPrefix($0) }) { return false }
        if isIgnoredAmountLine(line) { return false }
        if isStandaloneAmount(line) { return false }
        if line.contains(":") && line.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ":") }) { return false }
        if line.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "-" || $0 == "/" || $0 == " " || $0 == ".") }) {
            return false
        }
        return true
    }

    private static func isStandaloneAmount(_ line: String) -> Bool {
        let fullRange = NSRange(line.startIndex..<line.endIndex, in: line)
        return standaloneAmountRegex.firstMatch(in: line, options: [], range: fullRange) != nil
    }

    private static func extractTimestampMs(from lines: [String], capturedAt: Date) -> Int64 {
        let fallbackMs = Int64((capturedAt.timeIntervalSince1970 * 1000).rounded())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!

        for line in lines {
            let fullRange = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = timestampRegex.firstMatch(in: line, options: [], range: fullRange),
                  let year = captureGroup(1, in: match, text: line).flatMap(Int.init),
                  let month = captureGroup(2, in: match, text: line).flatMap(Int.init),
                  let day = captureGroup(3, in: match, text: line).flatMap(Int.init),
                  (1...12).contains(month), (1...31).contains(day) else {
                continue
            }
            let hour = captureGroup(4, in: match, text: line).flatMap(Int.init) ?? 0
            let minute = captureGroup(5, in: match, text: line).flatMap(Int.init) ?? 0
            let second = captureGroup(6, in: match, text: line).flatMap(Int.init) ?? 0
            guard (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else {
                continue
            }
            let comps = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
            if let date = calendar.date(from: comps) {
                let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
                if roundTrip.year == year, roundTrip.month == month, roundTrip.day == day {
                    return Int64((date.timeIntervalSince1970 * 1000).rounded())
                }
            }
        }
        return fallbackMs
    }

    private static func parsePositiveMinor(_ rawNumber: String) -> Int64? {
        let sanitized = rawNumber
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
        guard let minor = try? Money.parseMinorUnits(sanitized), minor > 0 else {
            return nil
        }
        return minor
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
