import Foundation

/// 100% offline Tier 1 parser for concise Chinese multi-entry bookkeeping utterances.
public enum RuleBasedNaturalLanguageParser {
    private static let conjunctions = ["顺便", "然后", "还有", "以及", "并且", "另外"]

    private static let relativeDateTokens: [(token: String, dayOffset: Int)] = [
        ("大前天", -3),
        ("前天", -2),
        ("昨天", -1),
        ("昨日", -1),
        ("今天", 0),
        ("今日", 0)
    ]

    private static let leadingActionVerbs = [
        "买了", "吃了", "喝了", "充了", "花了", "付了", "收到", "收了",
        "买", "吃", "喝", "充", "花", "付", "收"
    ]

    private static let trailingFillers = [
        "支付了", "花费", "花了", "付了", "支付", "付款", "一共", "总计", "合计"
    ]

    private static let complexMarkers = [
        "一半", "平摊", "AA", "aa", "每人", "各付", "帮他", "帮她", "垫了", "垫付", "报销", "减去", "打折", "满减"
    ]

    // Checked before income rules so e.g. "发红包" stays expense "人情" instead of matching "红包".
    private static let explicitExpenseRules: [(category: String, keywords: [String])] = [
        ("人情", ["发红包", "给红包", "送红包", "随份子", "份子钱", "随礼", "礼金", "请客", "送礼", "孝敬", "人情"])
    ]

    private static let refundKeywords = ["退款", "退货", "退票"]

    private static let incomeRules: [(category: String, keywords: [String])] = [
        ("工资", ["工资", "薪水", "发薪", "月薪", "兼职", "劳务费", "报酬", "稿费"]),
        ("奖金", ["收红包", "收到红包", "抢红包", "红包", "奖金", "年终奖", "提成", "分红", "返现", "补贴", "津贴", "中奖", "转账收", "收款"]),
        ("其他", ["理财收益", "利息收入", "闲鱼卖出", "二手卖出", "报销到账"])
    ]

    private static let expenseRules: [(category: String, keywords: [String])] = [
        ("餐饮", ["早饭", "早餐", "午饭", "午餐", "晚饭", "晚餐", "夜宵", "宵夜", "吃饭", "聚餐", "奶茶", "咖啡", "瑞幸", "星巴克", "餐饮", "外卖", "美团", "饿了么", "水果", "零食", "饮料", "火锅", "烧烤", "拉面", "面条", "快餐", "面包", "甜品", "买菜"]),
        ("交通", ["打车", "滴滴", "高德", "曹操", "地铁", "公交", "高铁", "动车", "火车", "机票", "飞机", "加油", "油费", "停车", "过路费", "高速", "骑车", "单车", "哈啰", "青桔", "出租", "交通"]),
        ("住房", ["话费", "流量", "宽带", "水费", "电费", "燃气", "水电", "房租", "租金", "物业", "取暖", "供暖", "装修", "家具"]),
        ("购物", ["衣服", "裤子", "鞋子", "包包", "外套", "网购", "淘宝", "京东", "拼多多", "护肤", "化妆品", "口红", "数码", "手机", "耳机", "键盘", "书", "礼物"]),
        ("日用", ["日用", "超市", "便利店", "全家", "罗森", "纸巾", "洗衣液", "洗发水", "牙膏", "生活用品", "理发", "剪头发"]),
        ("医疗", ["看病", "挂号", "医院", "买药", "药店", "体检", "牙科", "医疗", "医保"]),
        ("娱乐", ["电影", "看电影", "演唱会", "游戏", "充值", "会员", "ktv", "KTV", "剧本杀", "旅游", "酒店", "门票", "健身", "娱乐"]),
        ("手续费", ["手续费", "年费", "利息", "违约金", "罚款"])
    ]

    private static let entryRegex = try! NSRegularExpression(
        pattern: #"(.+?)\s*(?:(¥|￥|RMB|CNY|rmb|cny)\s*(\d+(?:\.\d+)?)|(?<![A-Za-z0-9\-\.])(\d+(?:\.\d+)?))\s*(块钱|块|元|圆|RMB|CNY|rmb|cny)?(?=$|\s)"#
    )

    public static func parse(_ text: String, referenceDate: Date = Date()) -> [ParsedEntryDraft] {
        var normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return []
        }

        for conjunction in conjunctions {
            normalized = normalized.replacingOccurrences(of: conjunction, with: "\n")
        }

        let chunks = normalized
            .components(separatedBy: CharacterSet(charactersIn: "，,、；;。\n\r"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var drafts: [ParsedEntryDraft] = []
        var activeDateOffset = 0

        for chunk in chunks {
            var workingChunk = chunk
            if let (offset, strippedChunk) = extractLeadingRelativeDate(from: workingChunk) {
                activeDateOffset = offset
                workingChunk = strippedChunk
            }
            guard !workingChunk.isEmpty else {
                continue
            }

            let fullRange = NSRange(workingChunk.startIndex..<workingChunk.endIndex, in: workingChunk)
            let matches = entryRegex.matches(in: workingChunk, options: [], range: fullRange)
            guard !matches.isEmpty else {
                if let (offset, _) = extractRelativeDate(from: workingChunk) {
                    activeDateOffset = offset
                }
                continue
            }

            for match in matches {
                guard let rawLabel = captureGroup(1, in: match, text: workingChunk) else {
                    continue
                }
                let prefixCurrency = captureGroup(2, in: match, text: workingChunk)
                guard let amountString = captureGroup(3, in: match, text: workingChunk)
                    ?? captureGroup(4, in: match, text: workingChunk) else {
                    continue
                }

                let hasCurrencyUnit = prefixCurrency != nil || captureGroup(5, in: match, text: workingChunk) != nil

                var workingLabel = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                if let (offset, stripped) = extractRelativeDate(from: workingLabel) {
                    activeDateOffset = offset
                    workingLabel = stripped
                }

                workingLabel = stripTrailingFillers(workingLabel)
                guard !workingLabel.isEmpty else {
                    continue
                }

                guard let amountMinor = try? Money.parseMinorUnits(amountString),
                      amountMinor > 0 else {
                    continue
                }

                let classification = classify(workingLabel)
                let merchant = stripLeadingActionVerb(workingLabel)
                let confidence: Int
                if classification.categoryHint != nil {
                    confidence = 90
                } else if hasCurrencyUnit {
                    confidence = 85
                } else {
                    confidence = 70
                }

                let occurredAtMs = SmartParsingCalendar.timestampMs(
                    referenceDate: referenceDate,
                    dayOffset: activeDateOffset
                )

                drafts.append(
                    ParsedEntryDraft(
                        kind: classification.kind,
                        amountMinor: amountMinor,
                        merchant: merchant,
                        categoryHint: classification.categoryHint,
                        matchedCategoryID: nil,
                        note: nil,
                        occurredAtMs: occurredAtMs,
                        confidence: confidence,
                        tierUsed: .tier1Rules
                    )
                )
            }
        }

        return drafts
    }

    static func looksComplexOrAmbiguous(_ text: String, parsedCount: Int? = nil) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if complexMarkers.contains(where: { trimmed.contains($0) }) {
            return true
        }
        if trimmed.count > 80 && (parsedCount ?? 0) < 2 {
            return true
        }
        return false
    }

    private static func extractLeadingRelativeDate(from chunk: String) -> (Int, String)? {
        for (token, offset) in relativeDateTokens {
            if chunk.hasPrefix(token) {
                let cleaned = String(chunk.dropFirst(token.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (offset, cleaned)
            }
        }
        return nil
    }

    private static func extractRelativeDate(from label: String) -> (Int, String)? {
        for (token, offset) in relativeDateTokens {
            if let range = label.range(of: token) {
                var copy = label
                copy.removeSubrange(range)
                let cleaned = copy.trimmingCharacters(in: .whitespacesAndNewlines)
                return (offset, cleaned)
            }
        }
        return nil
    }

    private static func stripTrailingFillers(_ label: String) -> String {
        var result = label.trimmingCharacters(in: .whitespacesAndNewlines)
        for filler in trailingFillers {
            if result.hasSuffix(filler) {
                let candidate = String(result.dropLast(filler.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty {
                    result = candidate
                    break
                }
            }
        }
        return result
    }

    private static func stripLeadingActionVerb(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        for verb in leadingActionVerbs {
            if trimmed.hasPrefix(verb) {
                let remainder = String(trimmed.dropFirst(verb.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // Keep 2-character verbs like "买菜" or "买药" intact instead of shortening to "菜"/"药".
                if remainder.count >= 2 {
                    return remainder
                }
            }
        }
        return trimmed
    }

    private static func classify(_ label: String) -> (kind: TransactionKind, categoryHint: String?) {
        for rule in explicitExpenseRules {
            if rule.keywords.contains(where: { label.contains($0) }) {
                return (.expense, rule.category)
            }
        }
        if refundKeywords.contains(where: { label.contains($0) }) {
            return (.refund, "其他")
        }
        for rule in incomeRules {
            if rule.keywords.contains(where: { label.contains($0) }) {
                return (.income, rule.category)
            }
        }
        for rule in expenseRules {
            if rule.keywords.contains(where: { label.contains($0) }) {
                return (.expense, rule.category)
            }
        }
        return (.expense, nil)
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
