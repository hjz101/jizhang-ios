import Foundation
import GRDB

public struct GenericColumnMapping: Codable, Sendable, Equatable {
    public var headerRowIndex: Int
    public var dateColumn: String
    public var timeColumn: String?
    public var amountColumn: String?
    public var expenseAmountColumn: String?
    public var incomeAmountColumn: String?
    public var directionColumn: String?
    public var expenseKeywords: [String]
    public var incomeKeywords: [String]
    public var counterpartyColumn: String?
    public var descriptionColumn: String?
    public var externalTxIDColumn: String?
    public var paymentMethodColumn: String?

    public init(
        headerRowIndex: Int = 0,
        dateColumn: String,
        timeColumn: String? = nil,
        amountColumn: String? = nil,
        expenseAmountColumn: String? = nil,
        incomeAmountColumn: String? = nil,
        directionColumn: String? = nil,
        expenseKeywords: [String] = ["支出", "借", "消费", "转出", "扣款"],
        incomeKeywords: [String] = ["收入", "贷", "存入", "转入", "入账"],
        counterpartyColumn: String? = nil,
        descriptionColumn: String? = nil,
        externalTxIDColumn: String? = nil,
        paymentMethodColumn: String? = nil
    ) {
        self.headerRowIndex = headerRowIndex
        self.dateColumn = dateColumn
        self.timeColumn = timeColumn
        self.amountColumn = amountColumn
        self.expenseAmountColumn = expenseAmountColumn
        self.incomeAmountColumn = incomeAmountColumn
        self.directionColumn = directionColumn
        self.expenseKeywords = expenseKeywords
        self.incomeKeywords = incomeKeywords
        self.counterpartyColumn = counterpartyColumn
        self.descriptionColumn = descriptionColumn
        self.externalTxIDColumn = externalTxIDColumn
        self.paymentMethodColumn = paymentMethodColumn
    }
}

public struct InspectedTable: Sendable, Equatable {
    public let headerRowIndex: Int
    public let headers: [String]
    public let sampleRows: [[String]]

    public init(headerRowIndex: Int, headers: [String], sampleRows: [[String]]) {
        self.headerRowIndex = headerRowIndex
        self.headers = headers
        self.sampleRows = sampleRows
    }
}

public enum GenericCSVXLSXParser {
    private static let headerHints = [
        "日期", "时间", "金额", "支出", "收入", "摘要", "描述", "备注", "对方",
        "date", "amount", "description"
    ]

    public static func inspectTable(fileURL: URL) throws -> InspectedTable {
        let rows = try BillParsingSupport.readTabularRows(from: fileURL, allowedExtensions: ["csv", "xlsx"])
        guard let headerIndex = detectHeaderRowIndex(in: rows) else {
            throw BillParserError.headerNotFound
        }
        let headers = rows[headerIndex].map(BillParsingSupport.normalizeCell)
        let sampleRows = rows.dropFirst(headerIndex + 1)
            .filter { !BillParsingSupport.isRowBlank($0) }
            .prefix(5)
            .map { $0.map(BillParsingSupport.normalizeCell) }
        return InspectedTable(
            headerRowIndex: headerIndex,
            headers: headers,
            sampleRows: Array(sampleRows)
        )
    }

    public static func inspectHeaders(fileURL: URL) throws -> (headers: [String], sampleRows: [[String]]) {
        let table = try inspectTable(fileURL: fileURL)
        return (headers: table.headers, sampleRows: table.sampleRows)
    }

    public static func parse(fileURL: URL, mapping: GenericColumnMapping) throws -> BillParseResult {
        let rows = try BillParsingSupport.readTabularRows(from: fileURL, allowedExtensions: ["csv", "xlsx"])
        guard rows.indices.contains(mapping.headerRowIndex) else {
            throw BillParserError.invalidMapping("Header row index \(mapping.headerRowIndex) is out of range")
        }
        let header = rows[mapping.headerRowIndex].map(BillParsingSupport.normalizeCell)

        let dateName = BillParsingSupport.normalizeCell(mapping.dateColumn)
        guard let dateCol = header.firstIndex(of: dateName) else {
            throw BillParserError.invalidMapping("Missing date column '\(dateName)'")
        }

        func resolveOptionalColumn(_ name: String?) throws -> Int? {
            guard let name else { return nil }
            let normalized = BillParsingSupport.normalizeCell(name)
            guard !normalized.isEmpty else { return nil }
            guard let idx = header.firstIndex(of: normalized) else {
                throw BillParserError.invalidMapping("Missing column '\(normalized)'")
            }
            return idx
        }

        let timeCol = try resolveOptionalColumn(mapping.timeColumn)
        let amountCol = try resolveOptionalColumn(mapping.amountColumn)
        let expenseCol = try resolveOptionalColumn(mapping.expenseAmountColumn)
        let incomeCol = try resolveOptionalColumn(mapping.incomeAmountColumn)
        guard amountCol != nil || expenseCol != nil || incomeCol != nil else {
            throw BillParserError.invalidMapping("Mapping must specify an amount column or expense/income columns")
        }

        let directionCol = try resolveOptionalColumn(mapping.directionColumn)
        let counterpartyCol = try resolveOptionalColumn(mapping.counterpartyColumn)
        let descriptionCol = try resolveOptionalColumn(mapping.descriptionColumn)
        let txIDCol = try resolveOptionalColumn(mapping.externalTxIDColumn)
        let paymentCol = try resolveOptionalColumn(mapping.paymentMethodColumn)

        let dateParser = BillDateParser()
        var records: [RawBillRecord] = []
        var skipped = 0

        for row in rows.dropFirst(mapping.headerRowIndex + 1) {
            if BillParsingSupport.isRowBlank(row) {
                continue
            }

            let dateValue = BillParsingSupport.cellValue(in: row, at: dateCol)
            let timeValue = BillParsingSupport.cellValue(in: row, at: timeCol)
            let combinedTimestamp = timeValue.isEmpty ? dateValue : "\(dateValue) \(timeValue)"
            guard let occurredAtMs = dateParser.parseTimestampMs(combinedTimestamp) else {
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
            } else if let parsed = BillParsingSupport.parseAmount(BillParsingSupport.cellValue(in: row, at: amountCol)) {
                let dirText = BillParsingSupport.cellValue(in: row, at: directionCol)
                if !dirText.isEmpty {
                    if mapping.expenseKeywords.contains(where: { dirText.contains($0) }) {
                        direction = .expense
                    } else if mapping.incomeKeywords.contains(where: { dirText.contains($0) }) {
                        direction = .income
                    } else {
                        direction = .neutral
                    }
                } else {
                    direction = parsed.isNegative ? .expense : .income
                }
                amountMinor = parsed.minorUnits
            } else {
                skipped += 1
                continue
            }

            let counterparty = BillParsingSupport.cellValue(in: row, at: counterpartyCol)
            let description = BillParsingSupport.cellValue(in: row, at: descriptionCol)
            let externalTxID = txIDCol.flatMap { BillParsingSupport.normalizeExternalTxID(BillParsingSupport.cellValue(in: row, at: $0)) }
            let paymentMethod = BillParsingSupport.optionalString(BillParsingSupport.cellValue(in: row, at: paymentCol))
            let isRefundHint = counterparty.contains("退款") || counterparty.contains("退货")
                || description.contains("退款") || description.contains("退货")

            records.append(RawBillRecord(
                externalTxID: externalTxID,
                occurredAtMs: occurredAtMs,
                direction: direction,
                amountMinor: amountMinor,
                counterparty: counterparty,
                itemDescription: description,
                paymentMethod: paymentMethod,
                isRefundHint: isRefundHint,
                rawLineSummary: BillParsingSupport.buildSummary(row)
            ))
        }

        return BillParsingSupport.makeResult(source: .genericBank, records: records, skippedRowCount: skipped)
    }

    private static func detectHeaderRowIndex(in rows: [[String]]) -> Int? {
        let limit = min(rows.count, 30)
        for index in 0..<limit {
            let normalized = rows[index].map(BillParsingSupport.normalizeCell)
            let nonEmptyCount = normalized.filter { !$0.isEmpty }.count
            guard nonEmptyCount >= 3 else { continue }
            let lowerCells = normalized.map { $0.lowercased() }
            if lowerCells.contains(where: { cell in headerHints.contains(where: { cell.contains($0) }) }) {
                return index
            }
        }
        return rows.firstIndex { row in
            row.map(BillParsingSupport.normalizeCell).filter { !$0.isEmpty }.count >= 2
        } ?? rows.firstIndex { !BillParsingSupport.isRowBlank($0) }
    }
}

public struct BankMappingTemplate: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
    public let fileFormat: String
    public let mapping: GenericColumnMapping
    public let createdAt: Int64
    public let updatedAt: Int64

    public init(
        id: UUID,
        name: String,
        fileFormat: String,
        mapping: GenericColumnMapping,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.name = name
        self.fileFormat = fileFormat
        self.mapping = mapping
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct ColumnMappingTemplateRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    /// Saves or updates a local-only column mapping template in `bank_mapping_templates` (never writes to `sync_outbox`).
    @discardableResult
    public func saveTemplate(
        id: UUID = UUID(),
        name: String,
        fileFormat: String,
        mapping: GenericColumnMapping
    ) throws -> BankMappingTemplate {
        let trimmedName = BillParsingSupport.normalizeCell(name)
        guard !trimmedName.isEmpty else {
            throw BillParserError.invalidMapping("Template name must not be empty")
        }
        let normalizedFormat = fileFormat.lowercased()
        guard normalizedFormat == "csv" || normalizedFormat == "xlsx" else {
            throw BillParserError.unsupportedFormat(fileFormat)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let mappingJSON = String(decoding: try encoder.encode(mapping), as: UTF8.self)
        let idString = id.uuidString
        let nowMs = currentTimestampMs()

        return try database.writer.write { db in
            let existingCreatedAt = try Int64.fetchOne(
                db,
                sql: "SELECT created_at FROM bank_mapping_templates WHERE id = ?",
                arguments: [idString]
            )
            let createdAt = existingCreatedAt ?? nowMs
            try db.execute(
                sql: """
                INSERT INTO bank_mapping_templates (id, name, file_format, mapping_json, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    file_format = excluded.file_format,
                    mapping_json = excluded.mapping_json,
                    updated_at = excluded.updated_at
                """,
                arguments: [idString, trimmedName, normalizedFormat, mappingJSON, createdAt, nowMs]
            )
            return BankMappingTemplate(
                id: id,
                name: trimmedName,
                fileFormat: normalizedFormat,
                mapping: mapping,
                createdAt: createdAt,
                updatedAt: nowMs
            )
        }
    }

    public func listTemplates() throws -> [BankMappingTemplate] {
        let decoder = JSONDecoder()
        return try database.reader.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, name, file_format, mapping_json, created_at, updated_at
                FROM bank_mapping_templates
                ORDER BY updated_at DESC, name ASC
                """
            )
            return try rows.map { row in
                let idString: String = row["id"]
                guard let id = UUID(uuidString: idString) else {
                    throw DatabaseManagerError.invalidStoredUUID(idString)
                }
                let mappingJSON: String = row["mapping_json"]
                let mapping = try decoder.decode(GenericColumnMapping.self, from: Data(mappingJSON.utf8))
                return BankMappingTemplate(
                    id: id,
                    name: row["name"],
                    fileFormat: row["file_format"],
                    mapping: mapping,
                    createdAt: row["created_at"],
                    updatedAt: row["updated_at"]
                )
            }
        }
    }

    public func deleteTemplate(id: UUID) throws {
        try database.writer.write { db in
            try db.execute(
                sql: "DELETE FROM bank_mapping_templates WHERE id = ?",
                arguments: [id.uuidString]
            )
            if db.changesCount == 0 {
                throw BillParserError.templateNotFound(id)
            }
        }
    }
}
