import Foundation

public enum CCBBillParser {
    private static let summaryPrefixes = ["合计", "总计", "小计", "共"]
    private static let pdfSkipKeywords = ["期末余额", "期初余额", "上期余额", "本期应还", "账户余额", "合计", "小计"]
    private static let debitExpenseCandidates = ["支出", "支出金额", "借方发生额", "借方发生额(元)", "借方发生额（元）", "借方"]
    private static let debitIncomeCandidates = ["收入", "收入金额", "贷方发生额", "贷方发生额(元)", "贷方发生额（元）", "贷方"]
    private static let debitSingleAmountCandidates = ["发生额", "交易金额", "金额(元)", "金额（元）", "金额"]
    private static let creditAmountCandidates = ["交易金额", "入账金额", "金额(元)", "金额（元）", "金额"]

    public static func parse(fileURL: URL) throws -> BillParseResult {
        let ext = fileURL.pathExtension.lowercased()
        switch ext {
        case "pdf":
            let text = try BillParsingSupport.extractPDFText(from: fileURL)
            return try parsePDFText(text)
        case "csv", "xlsx":
            let rows = try BillParsingSupport.readTabularRows(from: fileURL, allowedExtensions: ["csv", "xlsx"])
            return try parseRows(rows)
        default:
            throw BillParserError.unsupportedFormat(ext)
        }
    }

    public static func parsePDFText(_ text: String) throws -> BillParseResult {
        let lines = text.components(separatedBy: .newlines)
        let headerWindow = lines
            .map(BillParsingSupport.normalizeCell)
            .filter { !$0.isEmpty }
            .prefix(15)
            .joined(separator: "\n")
        let hasDebitHeader = headerWindow.contains("活期")
            || headerWindow.contains("储蓄")
            || headerWindow.contains("借记卡")
            || headerWindow.contains("账户余额")
        let hasCreditHeader = headerWindow.contains("信用卡")
            || headerWindow.contains("账单日")
            || headerWindow.contains("还款日")
            || headerWindow.contains("本期应还款")
            || headerWindow.contains("信用额度")
        let source: BillSource = (!hasDebitHeader && hasCreditHeader) ? .ccbCredit : .ccbDebit

        let dateParser = BillDateParser()
        var records: [RawBillRecord] = []
        var skipped = 0

        for rawLine in lines {
            let line = BillParsingSupport.normalizeCell(rawLine)
            if line.isEmpty {
                continue
            }
            if pdfSkipKeywords.contains(where: { line.contains($0) }) {
                skipped += 1
                continue
            }
            guard let parsed = parsePDFLine(line, source: source, dateParser: dateParser) else {
                skipped += 1
                continue
            }
            records.append(parsed)
        }

        return BillParsingSupport.makeResult(source: source, records: records, skippedRowCount: skipped)
    }

    static func matches(rows: [[String]], preamble: String) -> Bool {
        if findCreditHeaderRowIndex(in: rows) != nil {
            return true
        }
        if findDebitHeaderRowIndex(in: rows) != nil {
            return preamble.contains("建设银行")
                || preamble.contains("建行")
                || preamble.uppercased().contains("CCB")
        }
        return false
    }

    static func parseRows(_ rows: [[String]]) throws -> BillParseResult {
        if let creditHeaderIndex = findCreditHeaderRowIndex(in: rows) {
            return try parseCreditRows(rows, headerIndex: creditHeaderIndex)
        }
        if let debitHeaderIndex = findDebitHeaderRowIndex(in: rows) {
            return try parseDebitRows(rows, headerIndex: debitHeaderIndex)
        }
        throw BillParserError.headerNotFound
    }

    private static func findCreditHeaderRowIndex(in rows: [[String]]) -> Int? {
        for (index, row) in rows.enumerated() {
            let normalized = row.map(BillParsingSupport.normalizeCell)
            let hasDates = normalized.contains("交易日") && normalized.contains("记账日")
            let hasDesc = normalized.contains("交易描述") || normalized.contains("交易摘要")
            let hasAmount = BillParsingSupport.columnIndex(in: normalized, candidates: creditAmountCandidates) != nil
            if hasDates && hasDesc && hasAmount {
                return index
            }
        }
        return nil
    }

    private static func findDebitHeaderRowIndex(in rows: [[String]]) -> Int? {
        for (index, row) in rows.enumerated() {
            let normalized = row.map(BillParsingSupport.normalizeCell)
            let hasDate = normalized.contains("交易日期") || normalized.contains("交易时间")
            let hasSplit = BillParsingSupport.columnIndex(in: normalized, candidates: debitExpenseCandidates) != nil
                || BillParsingSupport.columnIndex(in: normalized, candidates: debitIncomeCandidates) != nil
            let hasSingle = BillParsingSupport.columnIndex(in: normalized, candidates: debitSingleAmountCandidates) != nil
            if hasDate && (hasSplit || hasSingle) {
                return index
            }
        }
        return nil
    }

    private static func parseDebitRows(_ rows: [[String]], headerIndex: Int) throws -> BillParseResult {
        let header = rows[headerIndex].map(BillParsingSupport.normalizeCell)
        let dateCol = BillParsingSupport.columnIndex(in: header, candidates: ["交易日期"])
        let timeCol = BillParsingSupport.columnIndex(in: header, candidates: ["交易时间"])
        let expenseCol = BillParsingSupport.columnIndex(in: header, candidates: debitExpenseCandidates)
        let incomeCol = BillParsingSupport.columnIndex(in: header, candidates: debitIncomeCandidates)
        let singleAmountCol = (expenseCol == nil && incomeCol == nil)
            ? BillParsingSupport.columnIndex(in: header, candidates: debitSingleAmountCandidates)
            : nil
        let directionCol = BillParsingSupport.columnIndex(in: header, candidates: ["借/贷", "借贷标志", "收支标志", "收/支"])
        let counterpartyCol = BillParsingSupport.columnIndex(in: header, candidates: ["对方户名", "交易地点", "对方账户"])
        let descCol = BillParsingSupport.columnIndex(in: header, candidates: ["摘要", "交易摘要", "交易描述", "备注"])
        let txIDCol = BillParsingSupport.columnIndex(in: header, candidates: ["流水号", "交易流水号", "凭证号"])

        guard dateCol != nil || timeCol != nil else {
            throw BillParserError.headerNotFound
        }

        let dateParser = BillDateParser()
        var records: [RawBillRecord] = []
        var skipped = 0

        for row in rows.dropFirst(headerIndex + 1) {
            if BillParsingSupport.isRowBlank(row) {
                continue
            }
            let firstCell = row.first.map(BillParsingSupport.normalizeCell) ?? ""
            if summaryPrefixes.contains(where: { firstCell.hasPrefix($0) }) {
                skipped += 1
                continue
            }

            let timestampText = combineDateAndTime(
                date: BillParsingSupport.cellValue(in: row, at: dateCol),
                time: BillParsingSupport.cellValue(in: row, at: timeCol)
            )
            guard let occurredAtMs = dateParser.parseTimestampMs(timestampText) else {
                skipped += 1
                continue
            }

            let direction: BillDirection
            let amountMinor: Int64
            if expenseCol != nil || incomeCol != nil {
                let expense = BillParsingSupport.parseAmount(BillParsingSupport.cellValue(in: row, at: expenseCol))
                let income = BillParsingSupport.parseAmount(BillParsingSupport.cellValue(in: row, at: incomeCol))
                if let expense, expense.minorUnits > 0 {
                    direction = .expense
                    amountMinor = expense.minorUnits
                } else if let income, income.minorUnits > 0 {
                    direction = .income
                    amountMinor = income.minorUnits
                } else {
                    skipped += 1
                    continue
                }
            } else if let parsed = BillParsingSupport.parseAmount(BillParsingSupport.cellValue(in: row, at: singleAmountCol)) {
                let dirFlag = BillParsingSupport.cellValue(in: row, at: directionCol)
                if dirFlag.contains("不计收支") || dirFlag == "/" {
                    direction = .neutral
                } else if dirFlag.contains("借") || dirFlag.contains("支") {
                    direction = .expense
                } else if dirFlag.contains("贷") || dirFlag.contains("收") {
                    direction = .income
                } else if directionCol != nil && dirFlag.isEmpty && !parsed.isNegative && !parsed.isPositiveExplicit {
                    direction = .neutral
                } else {
                    direction = parsed.isNegative ? .expense : .income
                }
                amountMinor = parsed.minorUnits
            } else {
                skipped += 1
                continue
            }

            let counterparty = BillParsingSupport.cellValue(in: row, at: counterpartyCol)
            let description = BillParsingSupport.cellValue(in: row, at: descCol)
            let externalTxID = txIDCol.flatMap { BillParsingSupport.normalizeExternalTxID(BillParsingSupport.cellValue(in: row, at: $0)) }

            records.append(RawBillRecord(
                externalTxID: externalTxID,
                occurredAtMs: occurredAtMs,
                direction: direction,
                amountMinor: amountMinor,
                counterparty: counterparty,
                itemDescription: description,
                isRefundHint: isRefundText(description) || isRefundText(counterparty),
                rawLineSummary: BillParsingSupport.buildSummary(row)
            ))
        }

        return BillParsingSupport.makeResult(source: .ccbDebit, records: records, skippedRowCount: skipped)
    }

    private static func parseCreditRows(_ rows: [[String]], headerIndex: Int) throws -> BillParseResult {
        let header = rows[headerIndex].map(BillParsingSupport.normalizeCell)
        guard let dateCol = BillParsingSupport.columnIndex(in: header, candidates: ["交易日"]),
              let descCol = BillParsingSupport.columnIndex(in: header, candidates: ["交易描述", "交易摘要"]),
              let amountCol = BillParsingSupport.columnIndex(in: header, candidates: creditAmountCandidates) else {
            throw BillParserError.headerNotFound
        }
        let counterpartyCol = BillParsingSupport.columnIndex(in: header, candidates: ["交易对方", "商户名称"])

        let dateParser = BillDateParser()
        var records: [RawBillRecord] = []
        var skipped = 0

        for row in rows.dropFirst(headerIndex + 1) {
            if BillParsingSupport.isRowBlank(row) {
                continue
            }
            let firstCell = row.first.map(BillParsingSupport.normalizeCell) ?? ""
            if summaryPrefixes.contains(where: { firstCell.hasPrefix($0) }) {
                skipped += 1
                continue
            }

            guard let occurredAtMs = dateParser.parseTimestampMs(BillParsingSupport.cellValue(in: row, at: dateCol)) else {
                skipped += 1
                continue
            }
            guard let parsedAmount = BillParsingSupport.parseAmount(BillParsingSupport.cellValue(in: row, at: amountCol)) else {
                skipped += 1
                continue
            }

            let description = BillParsingSupport.cellValue(in: row, at: descCol)
            let counterparty = counterpartyCol.map { BillParsingSupport.cellValue(in: row, at: $0) } ?? ""
            let isRefund = isRefundText(description) || isRefundText(counterparty)
            let isRepayment = isRepaymentText(description) || isRepaymentText(counterparty)
            let direction: BillDirection = (parsedAmount.isPositiveExplicit || isRefund || isRepayment)
                ? .income
                : .expense

            records.append(RawBillRecord(
                occurredAtMs: occurredAtMs,
                direction: direction,
                amountMinor: parsedAmount.minorUnits,
                counterparty: counterparty,
                itemDescription: description,
                isRefundHint: isRefund,
                rawLineSummary: BillParsingSupport.buildSummary(row)
            ))
        }

        return BillParsingSupport.makeResult(source: .ccbCredit, records: records, skippedRowCount: skipped)
    }

    private static func parsePDFLine(
        _ line: String,
        source: BillSource,
        dateParser: BillDateParser
    ) -> RawBillRecord? {
        let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count >= 3 else { return nil }

        let dateToken = tokens[0]
        var cursor = 1
        let occurredAtMs: Int64
        if cursor < tokens.count,
           isTimeToken(tokens[cursor]),
           let withTime = dateParser.parseTimestampMs("\(dateToken) \(tokens[cursor])") {
            occurredAtMs = withTime
            cursor += 1
        } else if let dateOnly = dateParser.parseTimestampMs(dateToken) {
            occurredAtMs = dateOnly
        } else {
            return nil
        }

        // Skip optional posting date (记账日) on credit card PDF lines.
        if cursor < tokens.count - 2, isDateToken(tokens[cursor]) {
            cursor += 1
        }

        guard let lastAmount = parseStrictPDFMoneyToken(tokens[tokens.count - 1]) else {
            return nil
        }

        // When two trailing money columns exist (e.g. transaction amount + account balance),
        // always take the transaction amount and discard the trailing balance column.
        let amountTokenIndex: Int
        let parsedAmount: ParsedAmount
        if tokens.count - 2 >= cursor,
           let secondToLastAmount = parseStrictPDFMoneyToken(tokens[tokens.count - 2]) {
            amountTokenIndex = tokens.count - 2
            parsedAmount = secondToLastAmount
        } else {
            amountTokenIndex = tokens.count - 1
            parsedAmount = lastAmount
        }

        guard amountTokenIndex > cursor else { return nil }
        let description = tokens[cursor..<amountTokenIndex].joined(separator: " ")
        guard !description.isEmpty else { return nil }

        let isRefund = isRefundText(description)
        let isRepayment = isRepaymentText(description)
        let direction: BillDirection
        if source == .ccbCredit {
            direction = (parsedAmount.isPositiveExplicit || isRefund || isRepayment) ? .income : .expense
        } else {
            direction = parsedAmount.isNegative ? .expense : .income
        }

        return RawBillRecord(
            occurredAtMs: occurredAtMs,
            direction: direction,
            amountMinor: parsedAmount.minorUnits,
            counterparty: "",
            itemDescription: description,
            isRefundHint: isRefund,
            rawLineSummary: line
        )
    }

    private static func combineDateAndTime(date: String, time: String) -> String {
        if date.isEmpty { return time }
        if time.isEmpty { return date }
        return "\(date) \(time)"
    }

    private static func isDateToken(_ token: String) -> Bool {
        if token.count == 8, token.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return true
        }
        guard token.count == 10 else { return false }
        let chars = Array(token)
        let sep = chars[4]
        guard (sep == "-" || sep == "/"), chars[7] == sep else { return false }
        return [0, 1, 2, 3, 5, 6, 8, 9].allSatisfy { chars[$0].isASCII && chars[$0].isNumber }
    }

    private static func isTimeToken(_ token: String) -> Bool {
        let parts = token.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return false }
        return parts.allSatisfy { $0.count == 2 && $0.allSatisfy { ch in ch.isASCII && ch.isNumber } }
    }

    private static func parseStrictPDFMoneyToken(_ token: String) -> ParsedAmount? {
        guard token.contains("."),
              let fracPart = token.split(separator: ".").last,
              fracPart.count == 2 else {
            return nil
        }
        return BillParsingSupport.parseAmount(token)
    }

    private static func isRefundText(_ text: String) -> Bool {
        text.contains("退款") || text.contains("退货") || text.contains("冲正")
    }

    private static func isRepaymentText(_ text: String) -> Bool {
        guard text.contains("还款") else { return false }
        return !text.contains("手续费")
            && !text.contains("利息")
            && !text.contains("违约金")
    }
}
