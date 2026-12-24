import Foundation
import CoreXLSX
import PDFKit
import SwiftCSV

public enum BillSource: String, Codable, Sendable, CaseIterable {
    case wechat
    case alipay
    case ccbDebit = "ccb_debit"
    case ccbCredit = "ccb_credit"
    case genericBank = "generic_bank"
}

public enum BillDirection: String, Codable, Sendable {
    case expense
    case income
    case neutral
}

public struct RawBillRecord: Sendable, Equatable {
    public let externalTxID: String?
    public let occurredAtMs: Int64
    public let direction: BillDirection
    public let amountMinor: Int64
    public let counterparty: String
    public let itemDescription: String
    public let paymentMethod: String?
    public let rawCategory: String?
    public let rawStatus: String?
    public let isRefundHint: Bool
    public let rawLineSummary: String

    public init(
        externalTxID: String? = nil,
        occurredAtMs: Int64,
        direction: BillDirection,
        amountMinor: Int64,
        counterparty: String,
        itemDescription: String,
        paymentMethod: String? = nil,
        rawCategory: String? = nil,
        rawStatus: String? = nil,
        isRefundHint: Bool = false,
        rawLineSummary: String
    ) {
        self.externalTxID = externalTxID
        self.occurredAtMs = occurredAtMs
        self.direction = direction
        self.amountMinor = amountMinor
        self.counterparty = counterparty
        self.itemDescription = itemDescription
        self.paymentMethod = paymentMethod
        self.rawCategory = rawCategory
        self.rawStatus = rawStatus
        self.isRefundHint = isRefundHint
        self.rawLineSummary = rawLineSummary
    }
}

public struct BillParseResult: Sendable, Equatable {
    public let source: BillSource
    public let records: [RawBillRecord]
    public let skippedRowCount: Int
    public let periodStartMs: Int64?
    public let periodEndMs: Int64?

    public init(
        source: BillSource,
        records: [RawBillRecord],
        skippedRowCount: Int,
        periodStartMs: Int64?,
        periodEndMs: Int64?
    ) {
        self.source = source
        self.records = records
        self.skippedRowCount = skippedRowCount
        self.periodStartMs = periodStartMs
        self.periodEndMs = periodEndMs
    }
}

public enum BillParserError: Error, Sendable, Equatable {
    case unsupportedFormat(String)
    case headerNotFound
    case invalidMapping(String)
    case parseFailure(String)
    case templateNotFound(UUID)
}

public enum BillAutoDetector {
    /// Inspects file headers/content and dispatches to a built-in parser when recognized.
    /// Returns `nil` when the file requires generic column mapping.
    public static func detectAndParse(fileURL: URL) throws -> BillParseResult? {
        let ext = fileURL.pathExtension.lowercased()
        switch ext {
        case "pdf":
            let text = try BillParsingSupport.extractPDFText(from: fileURL)
            let isCCB = text.contains("建设银行") || text.contains("建行") || text.uppercased().contains("CCB")
            guard isCCB else { return nil }
            return try CCBBillParser.parsePDFText(text)
        case "csv", "xlsx":
            let rows = try BillParsingSupport.readTabularRows(from: fileURL)
            let scanLimit = min(rows.count, 40)
            let preamble = rows.prefix(scanLimit)
                .map { $0.map(BillParsingSupport.normalizeCell).joined(separator: " ") }
                .joined(separator: "\n")

            if WeChatBillParser.matches(rows: rows, preamble: preamble) {
                return try WeChatBillParser.parseRows(rows)
            }
            if AlipayBillParser.matches(rows: rows, preamble: preamble) {
                return try AlipayBillParser.parseRows(rows)
            }
            if CCBBillParser.matches(rows: rows, preamble: preamble) {
                return try CCBBillParser.parseRows(rows)
            }
            return nil
        default:
            throw BillParserError.unsupportedFormat(ext)
        }
    }
}

struct ParsedAmount: Sendable, Equatable {
    let minorUnits: Int64
    let isNegative: Bool
    let isPositiveExplicit: Bool
}

struct BillDateParser {
    private let calendar: Calendar
    private let excelEpoch: Date
    private let formatters: [DateFormatter]

    init() {
        let timeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
        self.excelEpoch = calendar.date(
            from: DateComponents(year: 1899, month: 12, day: 30, hour: 0, minute: 0, second: 0)
        )!
        let locale = Locale(identifier: "en_US_POSIX")
        let formats = [
            "yyyy-MM-dd HH:mm:ss.SSS",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy/MM/dd HH:mm:ss",
            "yyyy/MM/dd HH:mm",
            "yyyyMMdd HH:mm:ss",
            "yyyyMMdd HH:mm",
            "yyyyMMddHHmmss",
            "yyyy-MM-dd",
            "yyyy/MM/dd",
            "yyyyMMdd"
        ]
        self.formatters = formats.map { format in
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.isLenient = false
            formatter.dateFormat = format
            return formatter
        }
    }

    func parseTimestampMs(_ raw: String) -> Int64? {
        let normalized = BillParsingSupport.normalizeCell(raw)
        guard !normalized.isEmpty else { return nil }
        for formatter in formatters {
            if let date = formatter.date(from: normalized) {
                return Int64((date.timeIntervalSince1970 * 1000).rounded())
            }
        }
        return parseExcelSerialDateMs(normalized)
    }

    private func parseExcelSerialDateMs(_ text: String) -> Int64? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2,
              !parts[0].isEmpty,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ch in ch.isASCII && ch.isNumber } }) else {
            return nil
        }
        guard var serial = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
              serial >= 25_000,
              serial <= 80_000 else {
            return nil
        }
        var wholeDays = Decimal()
        NSDecimalRound(&wholeDays, &serial, 0, .down)
        let fraction = serial - wholeDays
        var secondsDecimal = fraction * 86_400
        var roundedSeconds = Decimal()
        NSDecimalRound(&roundedSeconds, &secondsDecimal, 0, .plain)

        let daysInt = NSDecimalNumber(decimal: wholeDays).intValue
        let secondsInt = NSDecimalNumber(decimal: roundedSeconds).intValue
        guard let dayDate = calendar.date(byAdding: .day, value: daysInt, to: excelEpoch),
              let fullDate = calendar.date(byAdding: .second, value: secondsInt, to: dayDate) else {
            return nil
        }
        return Int64((fullDate.timeIntervalSince1970 * 1000).rounded())
    }
}

enum BillParsingSupport {
    private static let trimCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{00A0}\u{3000}\u{200B}"))

    static func readTabularRows(from fileURL: URL, allowedExtensions: Set<String> = ["csv", "xlsx"]) throws -> [[String]] {
        let ext = fileURL.pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else {
            throw BillParserError.unsupportedFormat(ext)
        }
        switch ext {
        case "csv":
            let data: Data
            do {
                data = try Data(contentsOf: fileURL)
            } catch {
                throw BillParserError.parseFailure(error.localizedDescription)
            }
            let decoded = try ArchiveAndEncodingHelper.decodeText(from: data)
            return try parseCSVRows(text: decoded.text)
        case "xlsx":
            return try readXLSXRows(from: fileURL)
        default:
            throw BillParserError.unsupportedFormat(ext)
        }
    }

    static func extractPDFText(from fileURL: URL) throws -> String {
        guard let document = PDFDocument(url: fileURL) else {
            throw BillParserError.parseFailure("Failed to open PDF document")
        }
        var pages: [String] = []
        pages.reserveCapacity(document.pageCount)
        for index in 0..<document.pageCount {
            if let pageText = document.page(at: index)?.string {
                pages.append(pageText)
            }
        }
        return pages.joined(separator: "\n")
    }

    static func parseCSVRows(text: String) throws -> [[String]] {
        let normalizedText = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !normalizedText.trimmingCharacters(in: trimCharacters).isEmpty else {
            return []
        }
        do {
            let csv = try EnumeratedCSV(string: normalizedText, delimiter: .comma, loadColumns: false)
            return [csv.header] + csv.rows
        } catch {
            // Real-world Alipay/bank exports sometimes put unescaped quotes in preamble metadata lines.
            let lines = normalizedText.components(separatedBy: "\n")
            if let headerLineIndex = lines.firstIndex(where: { line in
                line.contains(",") && (
                    line.contains("交易时间") || line.contains("交易日期") || line.contains("交易日")
                )
            }) {
                let sliced = lines[headerLineIndex...].joined(separator: "\n")
                do {
                    let csv = try EnumeratedCSV(string: sliced, delimiter: .comma, loadColumns: false)
                    let preambleRows = lines[0..<headerLineIndex].map { [$0] }
                    return preambleRows + [csv.header] + csv.rows
                } catch let retryError {
                    throw BillParserError.parseFailure(retryError.localizedDescription)
                }
            }
            throw BillParserError.parseFailure(error.localizedDescription)
        }
    }

    static func readXLSXRows(from fileURL: URL) throws -> [[String]] {
        guard let file = XLSXFile(filepath: fileURL.path) else {
            throw BillParserError.parseFailure("Failed to open XLSX archive")
        }
        do {
            let worksheetPath: String
            if let workbook = try file.parseWorkbooks().first,
               let firstPath = try file.parseWorksheetPathsAndNames(workbook: workbook).first?.path {
                worksheetPath = firstPath
            } else if let firstPath = try file.parseWorksheetPaths().first {
                worksheetPath = firstPath
            } else {
                return []
            }

            let sharedStrings = try file.parseSharedStrings()
            let worksheet = try file.parseWorksheet(at: worksheetPath)
            guard let originColumn = ColumnReference("A") else {
                return []
            }

            let rawRows = (worksheet.data?.rows ?? []).sorted { $0.reference < $1.reference }
            var result: [[String]] = []
            result.reserveCapacity(rawRows.count)

            for rawRow in rawRows {
                var rowValues: [String] = []
                for cell in rawRow.cells {
                    let colIndex = originColumn.distance(to: cell.reference.column)
                    guard colIndex >= 0 else { continue }
                    if colIndex >= rowValues.count {
                        rowValues.append(contentsOf: repeatElement("", count: colIndex - rowValues.count + 1))
                    }
                    rowValues[colIndex] = resolveCellText(cell, sharedStrings: sharedStrings)
                }
                result.append(rowValues)
            }
            return result
        } catch let error as BillParserError {
            throw error
        } catch {
            throw BillParserError.parseFailure(error.localizedDescription)
        }
    }

    private static func resolveCellText(_ cell: Cell, sharedStrings: SharedStrings?) -> String {
        if cell.type == .sharedString {
            guard let rawIndex = cell.value,
                  let index = Int(rawIndex),
                  let items = sharedStrings?.items,
                  items.indices.contains(index) else {
                return ""
            }
            let item = items[index]
            if let text = item.text {
                return text
            }
            return item.richText.compactMap(\.text).joined()
        }
        if cell.type == .inlineStr || cell.inlineString != nil {
            return cell.inlineString?.text ?? ""
        }
        return cell.value ?? ""
    }

    static func normalizeCell(_ raw: String) -> String {
        raw.trimmingCharacters(in: trimCharacters)
    }

    static func normalizeExternalTxID(_ raw: String) -> String? {
        var value = normalizeCell(raw)
        while value.hasPrefix("'") || value.hasPrefix("`") {
            value.removeFirst()
            value = normalizeCell(value)
        }
        if value.isEmpty || value == "/" || value == "-" {
            return nil
        }
        return value
    }

    static func optionalString(_ raw: String) -> String? {
        let value = normalizeCell(raw)
        if value.isEmpty || value == "/" {
            return nil
        }
        return value
    }

    static func isRowBlank(_ row: [String]) -> Bool {
        row.allSatisfy { normalizeCell($0).isEmpty }
    }

    static func cellValue(in row: [String], at index: Int?) -> String {
        guard let index, row.indices.contains(index) else { return "" }
        return normalizeCell(row[index])
    }

    static func columnIndex(in normalizedHeader: [String], candidates: [String]) -> Int? {
        for candidate in candidates {
            if let idx = normalizedHeader.firstIndex(of: candidate) {
                return idx
            }
        }
        return nil
    }

    static func hasAnyAmountHeader(in normalizedHeader: [String]) -> Bool {
        normalizedHeader.contains("金额(元)")
            || normalizedHeader.contains("金额（元）")
            || normalizedHeader.contains("金额")
    }

    /// Parses a monetary cell into exact non-negative Int64 minor units plus original sign flags.
    static func parseAmount(_ raw: String) -> ParsedAmount? {
        var value = normalizeCell(raw)
        guard !value.isEmpty, value != "/", value != "-", value != "--" else {
            return nil
        }

        var isNegative = false
        var isPositiveExplicit = false

        func consumeSign() {
            value = normalizeCell(value)
            if value.hasPrefix("-") || value.hasPrefix("−") {
                isNegative = true
                value.removeFirst()
            } else if value.hasPrefix("+") {
                isPositiveExplicit = true
                value.removeFirst()
            }
        }

        func stripCurrencyTokens() {
            let prefixes = ["RMB", "CNY", "¥", "￥"]
            var changed = true
            while changed {
                changed = false
                value = normalizeCell(value)
                let upper = value.uppercased()
                for prefix in prefixes where upper.hasPrefix(prefix) {
                    value.removeFirst(prefix.count)
                    changed = true
                    break
                }
            }
            changed = true
            while changed {
                changed = false
                value = normalizeCell(value)
                let upper = value.uppercased()
                for suffix in prefixes where upper.hasSuffix(suffix) {
                    value.removeLast(suffix.count)
                    changed = true
                    break
                }
            }
        }

        consumeSign()
        stripCurrencyTokens()
        if !isNegative && !isPositiveExplicit {
            consumeSign()
        }
        value = normalizeCell(value)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")

        guard !value.isEmpty,
              !value.hasPrefix("-"),
              !value.hasPrefix("+") else {
            return nil
        }

        let normalizedMoney = normalizeExcelNumericNoise(value) ?? value
        guard let minorUnits = try? Money.parseMinorUnits(normalizedMoney),
              minorUnits >= 0 else {
            return nil
        }
        return ParsedAmount(
            minorUnits: minorUnits,
            isNegative: isNegative,
            isPositiveExplicit: isPositiveExplicit
        )
    }

    private static let floatNoiseTolerance = Decimal(string: "0.0000001", locale: Locale(identifier: "en_US_POSIX"))!

    /// Rounds Excel `t="n"` IEEE-754 artifacts (e.g. `18.500000000000004`) to 2 decimal places
    /// without silently truncating genuine sub-cent values such as `18.123`.
    private static func normalizeExcelNumericNoise(_ value: String) -> String? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty,
              parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
              parts[1].count > 2,
              parts[1].allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        guard var original = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")),
              !original.isNaN else {
            return nil
        }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &original, 2, .plain)
        let diff = original >= rounded ? (original - rounded) : (rounded - original)
        guard diff <= floatNoiseTolerance else {
            return nil
        }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSDecimalNumber(decimal: rounded))
    }

    static func makeResult(
        source: BillSource,
        records: [RawBillRecord],
        skippedRowCount: Int
    ) -> BillParseResult {
        var minMs: Int64?
        var maxMs: Int64?
        for record in records {
            if let currentMin = minMs {
                if record.occurredAtMs < currentMin { minMs = record.occurredAtMs }
            } else {
                minMs = record.occurredAtMs
            }
            if let currentMax = maxMs {
                if record.occurredAtMs > currentMax { maxMs = record.occurredAtMs }
            } else {
                maxMs = record.occurredAtMs
            }
        }
        return BillParseResult(
            source: source,
            records: records,
            skippedRowCount: skippedRowCount,
            periodStartMs: minMs,
            periodEndMs: maxMs
        )
    }

    static func buildSummary(_ row: [String]) -> String {
        row.map(normalizeCell)
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
    }
}
