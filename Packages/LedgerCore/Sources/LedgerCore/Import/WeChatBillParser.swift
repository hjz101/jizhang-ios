import Foundation

public enum WeChatBillParser {
    private static let amountCandidates = ["金额(元)", "金额（元）", "金额"]
    private static let skipStatusKeywords = ["支付失败", "已关闭", "未支付", "交易关闭", "失败"]

    public static func parse(fileURL: URL) throws -> BillParseResult {
        let rows = try BillParsingSupport.readTabularRows(from: fileURL, allowedExtensions: ["csv", "xlsx"])
        return try parseRows(rows)
    }

    static func matches(rows: [[String]], preamble: String) -> Bool {
        guard let headerIndex = findHeaderRowIndex(in: rows) else { return false }
        let header = rows[headerIndex].map(BillParsingSupport.normalizeCell)
        if preamble.contains("微信支付") {
            return true
        }
        if header.contains("交易单号") && !header.contains("交易订单号") {
            return true
        }
        return header.contains("当前状态") && header.contains("支付方式")
    }

    static func parseRows(_ rows: [[String]]) throws -> BillParseResult {
        guard let headerIndex = findHeaderRowIndex(in: rows) else {
            throw BillParserError.headerNotFound
        }
        let header = rows[headerIndex].map(BillParsingSupport.normalizeCell)
        guard let timeCol = BillParsingSupport.columnIndex(in: header, candidates: ["交易时间"]),
              let amountCol = BillParsingSupport.columnIndex(in: header, candidates: amountCandidates) else {
            throw BillParserError.headerNotFound
        }

        let directionCol = BillParsingSupport.columnIndex(in: header, candidates: ["收/支"])
        let counterpartyCol = BillParsingSupport.columnIndex(in: header, candidates: ["交易对方"])
        let itemCol = BillParsingSupport.columnIndex(in: header, candidates: ["商品", "商品说明"])
        let paymentCol = BillParsingSupport.columnIndex(in: header, candidates: ["支付方式"])
        let categoryCol = BillParsingSupport.columnIndex(in: header, candidates: ["交易类型"])
        let statusCol = BillParsingSupport.columnIndex(in: header, candidates: ["当前状态", "交易状态"])
        let txIDCol = BillParsingSupport.columnIndex(in: header, candidates: ["交易单号"])

        let dateParser = BillDateParser()
        var records: [RawBillRecord] = []
        var skipped = 0

        for row in rows.dropFirst(headerIndex + 1) {
            if BillParsingSupport.isRowBlank(row) {
                continue
            }

            let rawTime = BillParsingSupport.cellValue(in: row, at: timeCol)
            guard let occurredAtMs = dateParser.parseTimestampMs(rawTime) else {
                skipped += 1
                continue
            }

            let rawStatus = BillParsingSupport.optionalString(BillParsingSupport.cellValue(in: row, at: statusCol))
            if let status = rawStatus, skipStatusKeywords.contains(where: { status.contains($0) }) {
                skipped += 1
                continue
            }

            let rawAmount = BillParsingSupport.cellValue(in: row, at: amountCol)
            guard let parsedAmount = BillParsingSupport.parseAmount(rawAmount) else {
                skipped += 1
                continue
            }

            let rawDirection = BillParsingSupport.cellValue(in: row, at: directionCol)
            let direction: BillDirection
            switch rawDirection {
            case "支出":
                direction = .expense
            case "收入":
                direction = .income
            case "/", "", "不计收支":
                direction = .neutral
            default:
                direction = parsedAmount.isNegative ? .expense : .neutral
            }

            let rawCategory = BillParsingSupport.optionalString(BillParsingSupport.cellValue(in: row, at: categoryCol))
            let counterparty = BillParsingSupport.cellValue(in: row, at: counterpartyCol)
            let itemDescription = BillParsingSupport.cellValue(in: row, at: itemCol)
            let paymentMethod = BillParsingSupport.optionalString(BillParsingSupport.cellValue(in: row, at: paymentCol))
            let externalTxID = txIDCol.flatMap { BillParsingSupport.normalizeExternalTxID(BillParsingSupport.cellValue(in: row, at: $0)) }
            let isRefundHint = containsRefundKeyword(rawStatus) || containsRefundKeyword(rawCategory)

            records.append(RawBillRecord(
                externalTxID: externalTxID,
                occurredAtMs: occurredAtMs,
                direction: direction,
                amountMinor: parsedAmount.minorUnits,
                counterparty: counterparty,
                itemDescription: itemDescription,
                paymentMethod: paymentMethod,
                rawCategory: rawCategory,
                rawStatus: rawStatus,
                isRefundHint: isRefundHint,
                rawLineSummary: BillParsingSupport.buildSummary(row)
            ))
        }

        return BillParsingSupport.makeResult(source: .wechat, records: records, skippedRowCount: skipped)
    }

    private static func findHeaderRowIndex(in rows: [[String]]) -> Int? {
        for (index, row) in rows.enumerated() {
            let normalized = row.map(BillParsingSupport.normalizeCell)
            if normalized.contains("交易时间") && BillParsingSupport.hasAnyAmountHeader(in: normalized) {
                return index
            }
        }
        return nil
    }

    private static func containsRefundKeyword(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.contains("退款") || text.contains("退货")
    }
}
