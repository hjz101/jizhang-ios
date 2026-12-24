import CryptoKit
import Foundation
import GRDB

public enum ImportDuplicateStatus: String, Codable, Sendable {
    case unique
    case exactDuplicate
    case suspectedDuplicate
}

public enum ImportSuggestedAction: String, Codable, Sendable {
    case expense
    case income
    case transfer
    case refund
    case skip
}

public struct ImportPreviewRow: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let raw: RawBillRecord
    public let duplicateStatus: ImportDuplicateStatus
    public let suggestedAction: ImportSuggestedAction
    public let suggestedCategoryID: UUID?
    public let suggestedAccountID: UUID?
    public let suggestedCounterpartyAccountID: UUID?
    public let suggestedRefundParentID: UUID?
    public let shouldImport: Bool

    public init(
        id: UUID = UUID(),
        raw: RawBillRecord,
        duplicateStatus: ImportDuplicateStatus,
        suggestedAction: ImportSuggestedAction,
        suggestedCategoryID: UUID? = nil,
        suggestedAccountID: UUID? = nil,
        suggestedCounterpartyAccountID: UUID? = nil,
        suggestedRefundParentID: UUID? = nil,
        shouldImport: Bool
    ) {
        self.id = id
        self.raw = raw
        self.duplicateStatus = duplicateStatus
        self.suggestedAction = suggestedAction
        self.suggestedCategoryID = suggestedCategoryID
        self.suggestedAccountID = suggestedAccountID
        self.suggestedCounterpartyAccountID = suggestedCounterpartyAccountID
        self.suggestedRefundParentID = suggestedRefundParentID
        self.shouldImport = shouldImport
    }
}

public struct ImportPreview: Sendable, Equatable {
    public let source: BillSource
    public let fileName: String
    public let periodStartMs: Int64?
    public let periodEndMs: Int64?
    public let rows: [ImportPreviewRow]
    public let exactDuplicateCount: Int
    public let suspectedDuplicateCount: Int

    public init(
        source: BillSource,
        fileName: String,
        periodStartMs: Int64?,
        periodEndMs: Int64?,
        rows: [ImportPreviewRow],
        exactDuplicateCount: Int,
        suspectedDuplicateCount: Int
    ) {
        self.source = source
        self.fileName = fileName
        self.periodStartMs = periodStartMs
        self.periodEndMs = periodEndMs
        self.rows = rows
        self.exactDuplicateCount = exactDuplicateCount
        self.suspectedDuplicateCount = suspectedDuplicateCount
    }
}

public struct ImportRowDecision: Sendable, Equatable {
    public let rowID: UUID
    public let shouldImport: Bool
    public let action: ImportSuggestedAction
    public let accountID: UUID?
    public let counterpartyAccountID: UUID?
    public let categoryID: UUID?
    public let refundParentID: UUID?
    public let note: String?

    public init(
        rowID: UUID,
        shouldImport: Bool,
        action: ImportSuggestedAction,
        accountID: UUID? = nil,
        counterpartyAccountID: UUID? = nil,
        categoryID: UUID? = nil,
        refundParentID: UUID? = nil,
        note: String? = nil
    ) {
        self.rowID = rowID
        self.shouldImport = shouldImport
        self.action = action
        self.accountID = accountID
        self.counterpartyAccountID = counterpartyAccountID
        self.categoryID = categoryID
        self.refundParentID = refundParentID
        self.note = note
    }
}

public struct ImportBatch: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "import_batches"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var sourcePlatform: String
    public var fileName: String
    public var periodStartMs: Int64?
    public var periodEndMs: Int64?
    public var importedCount: Int
    public var skippedDuplicateCount: Int
    public var status: String
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        sourcePlatform: String,
        fileName: String,
        periodStartMs: Int64? = nil,
        periodEndMs: Int64? = nil,
        importedCount: Int = 0,
        skippedDuplicateCount: Int = 0,
        status: String = "completed",
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.sourcePlatform = sourcePlatform
        self.fileName = fileName
        self.periodStartMs = periodStartMs
        self.periodEndMs = periodEndMs
        self.importedCount = importedCount
        self.skippedDuplicateCount = skippedDuplicateCount
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case sourcePlatform = "source_platform"
        case fileName = "file_name"
        case periodStartMs = "period_start_ms"
        case periodEndMs = "period_end_ms"
        case importedCount = "imported_count"
        case skippedDuplicateCount = "skipped_duplicate_count"
        case status
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct ImportCommitResult: Sendable, Equatable {
    public let batch: ImportBatch
    public let importedCount: Int
    public let skippedCount: Int

    public init(batch: ImportBatch, importedCount: Int, skippedCount: Int) {
        self.batch = batch
        self.importedCount = importedCount
        self.skippedCount = skippedCount
    }
}

public struct ImportRevertResult: Sendable, Equatable {
    public let batch: ImportBatch
    public let revertedTransactionCount: Int
    public let skippedReferencedCount: Int

    public init(batch: ImportBatch, revertedTransactionCount: Int, skippedReferencedCount: Int) {
        self.batch = batch
        self.revertedTransactionCount = revertedTransactionCount
        self.skippedReferencedCount = skippedReferencedCount
    }
}

public enum ImportPipelineError: Error, Sendable, Equatable {
    case ledgerNotFound(UUID)
    case batchNotFound(UUID)
    case batchAlreadyReverted(UUID)
    case invalidAccount(UUID)
    case invalidTransferAccounts
    case invalidCategory(UUID)
    case invalidRefundParent(UUID)
    case overRefundNotAllowed(
        parentTransactionID: UUID,
        existingRefundMinor: Int64,
        requestedMinor: Int64,
        limitMinor: Int64
    )
    case missingAccountForRow(UUID)
}

/// Idempotent bill import pipeline. `import_batches` and `merchant_category_rules` stay strictly
/// device-local and are never written to `sync_outbox`; only committed/reverted transactions sync.
public struct ImportPipeline: Sendable {
    private static let fuzzyWindowMs: Int64 = 300_000
    private static let refundLookbackMs: Int64 = 60 * 86_400 * 1_000

    private static let transferKeywords = [
        "零钱提现", "零钱充值", "余额宝", "零钱通",
        "信用卡还款", "自动还款", "花呗还款", "白条还款",
        "跨行转出", "内部转账", "银行卡转"
    ]
    private static let neutralTransferKeywords = ["转入", "转出", "充值", "提现", "还款", "转账"]
    private static let refundKeywords = ["退款", "退货"]

    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    public func preparePreview(
        ledgerID: UUID,
        parseResult: BillParseResult,
        defaultAccountID: UUID?,
        fileName: String? = nil
    ) throws -> ImportPreview {
        let resolvedFileName = fileName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalFileName = (resolvedFileName?.isEmpty == false)
            ? resolvedFileName!
            : "\(parseResult.source.rawValue)-import"

        return try database.reader.read { db in
            try Self.ensureLedgerExists(in: db, ledgerID: ledgerID)

            let accounts = try Account
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("deleted_at") == nil
                        && Column("is_archived") == 0
                        && Column("account_type") != AccountType.receivable.rawValue
                )
                .order(Column("sort_order").asc, Column("created_at").asc, Column("id").asc)
                .fetchAll(db)
            let activeAccountIDs = Set(accounts.map(\.id))
            let validDefaultAccountID = defaultAccountID.flatMap { activeAccountIDs.contains($0) ? $0 : nil }

            if let defaultAccountID, validDefaultAccountID == nil {
                throw ImportPipelineError.invalidAccount(defaultAccountID)
            }

            let categories = try LedgerCore.Category
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
                .fetchAll(db)
            let activeCategoryIDs = Set(categories.map(\.id))
            let expenseCategoryIDs = Set(categories.filter { $0.direction == .expense }.map(\.id))
            let incomeCategoryIDs = Set(categories.filter { $0.direction == .income }.map(\.id))
            let rules = try MerchantRuleRepository.fetchOrderedRules(in: db, ledgerID: ledgerID)

            let existingExternalIDs = Set(
                try String.fetchAll(
                    db,
                    sql: """
                    SELECT external_tx_id FROM transactions
                    WHERE ledger_id = ?
                      AND external_source = ?
                      AND external_tx_id IS NOT NULL
                      AND deleted_at IS NULL
                    """,
                    arguments: [ledgerID.uuidString, parseResult.source.rawValue]
                )
            )

            let timestamps = parseResult.records.map(\.occurredAtMs)
            let fuzzyCandidates: [Transaction]
            if let minTs = timestamps.min(), let maxTs = timestamps.max() {
                let lower = minTs > Int64.min + Self.fuzzyWindowMs ? minTs - Self.fuzzyWindowMs : Int64.min
                let upper = maxTs < Int64.max - Self.fuzzyWindowMs ? maxTs + Self.fuzzyWindowMs : Int64.max
                fuzzyCandidates = try Transaction
                    .filter(
                        Column("ledger_id") == ledgerID.uuidString
                            && Column("deleted_at") == nil
                            && Column("occurred_at") >= lower
                            && Column("occurred_at") <= upper
                    )
                    .fetchAll(db)
            } else {
                fuzzyCandidates = []
            }

            let refundExpenses: [Transaction]
            var refundedByExpenseID: [UUID: Int64]
            if let minTs = timestamps.min(), let maxTs = timestamps.max() {
                let lower = minTs > Int64.min + Self.refundLookbackMs ? minTs - Self.refundLookbackMs : Int64.min
                refundExpenses = try Transaction
                    .filter(
                        Column("ledger_id") == ledgerID.uuidString
                            && Column("kind") == TransactionKind.expense.rawValue
                            && Column("deleted_at") == nil
                            && Column("occurred_at") >= lower
                            && Column("occurred_at") <= maxTs
                    )
                    .fetchAll(db)
                let refundRows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT parent_transaction_id, COALESCE(SUM(amount_minor), 0) AS total_refunded
                    FROM transactions
                    WHERE ledger_id = ?
                      AND kind = 'refund'
                      AND deleted_at IS NULL
                      AND parent_transaction_id IS NOT NULL
                    GROUP BY parent_transaction_id
                    """,
                    arguments: [ledgerID.uuidString]
                )
                var totals: [UUID: Int64] = [:]
                for row in refundRows {
                    if let parentStr: String = row["parent_transaction_id"],
                       let parentID = UUID(uuidString: parentStr) {
                        let sum: Int64 = row["total_refunded"]
                        totals[parentID] = sum
                    }
                }
                refundedByExpenseID = totals
            } else {
                refundExpenses = []
                refundedByExpenseID = [:]
            }

            var seenExternalIDs = Set<String>()
            var previewRows: [ImportPreviewRow] = []
            previewRows.reserveCapacity(parseResult.records.count)
            var exactDuplicateCount = 0
            var suspectedDuplicateCount = 0

            for record in parseResult.records {
                if record.amountMinor <= 0 {
                    previewRows.append(
                        ImportPreviewRow(
                            raw: record,
                            duplicateStatus: .unique,
                            suggestedAction: .skip,
                            suggestedAccountID: validDefaultAccountID,
                            shouldImport: false
                        )
                    )
                    continue
                }

                let isRefundCandidate = Self.isRefundCandidate(record)
                let isTransferCandidate = !isRefundCandidate && Self.isTransferCandidate(record)

                var suggestedAction: ImportSuggestedAction
                var suggestedCategoryID: UUID?
                var suggestedAccountID: UUID?
                var suggestedCounterpartyAccountID: UUID?
                var suggestedRefundParentID: UUID?

                if isRefundCandidate {
                    suggestedAction = .refund
                } else if isTransferCandidate {
                    suggestedAction = .transfer
                } else {
                    switch record.direction {
                    case .expense:
                        suggestedAction = .expense
                    case .income:
                        suggestedAction = .income
                    case .neutral:
                        suggestedAction = .transfer
                    }
                }

                if isRefundCandidate {
                    if let parent = Self.bestRefundParent(
                        for: record,
                        expenses: refundExpenses,
                        refundedByExpenseID: refundedByExpenseID
                    ) {
                        suggestedAction = .refund
                        suggestedRefundParentID = parent.id
                        suggestedCategoryID = parent.categoryID
                    } else {
                        suggestedAction = .income
                    }
                }

                var duplicateStatus: ImportDuplicateStatus = .unique
                if let extID = record.externalTxID,
                   existingExternalIDs.contains(extID) || seenExternalIDs.contains(extID) {
                    duplicateStatus = .exactDuplicate
                    exactDuplicateCount += 1
                } else {
                    if let extID = record.externalTxID {
                        seenExternalIDs.insert(extID)
                    }
                    if Self.hasFuzzyDuplicate(
                        for: record,
                        suggestedAction: suggestedAction,
                        candidates: fuzzyCandidates
                    ) {
                        duplicateStatus = .suspectedDuplicate
                        suspectedDuplicateCount += 1
                    }
                }

                // Reserve only non-duplicate refunds so one batch cannot over-allocate a parent expense.
                if suggestedAction == .refund,
                   let parentID = suggestedRefundParentID,
                   duplicateStatus == .unique {
                    let (nextTotal, overflow) = (refundedByExpenseID[parentID] ?? 0)
                        .addingReportingOverflow(record.amountMinor)
                    refundedByExpenseID[parentID] = overflow ? Int64.max : nextTotal
                }

                var ruleDefaultAccountID: UUID?
                if suggestedAction == .expense || suggestedAction == .income {
                    let allowedIDs = suggestedAction == .expense ? expenseCategoryIDs : incomeCategoryIDs
                    if let match = MerchantRuleRepository.match(
                        rules: rules,
                        activeCategoryIDs: activeCategoryIDs,
                        activeAccountIDs: activeAccountIDs,
                        merchant: record.counterparty,
                        itemDescription: record.itemDescription,
                        allowedCategoryIDs: allowedIDs
                    ) {
                        suggestedCategoryID = match.categoryID
                        ruleDefaultAccountID = match.defaultAccountID
                    }
                }

                if suggestedAction == .transfer {
                    let matched = Self.matchTransferAccounts(
                        raw: record,
                        source: parseResult.source,
                        defaultAccountID: validDefaultAccountID,
                        accounts: accounts
                    )
                    suggestedAccountID = matched.from
                    suggestedCounterpartyAccountID = matched.to
                } else {
                    suggestedAccountID = ruleDefaultAccountID
                        ?? Self.matchAccount(hint: record.paymentMethod, in: accounts)?.id
                        ?? validDefaultAccountID
                }

                previewRows.append(
                    ImportPreviewRow(
                        raw: record,
                        duplicateStatus: duplicateStatus,
                        suggestedAction: suggestedAction,
                        suggestedCategoryID: suggestedCategoryID,
                        suggestedAccountID: suggestedAccountID,
                        suggestedCounterpartyAccountID: suggestedCounterpartyAccountID,
                        suggestedRefundParentID: suggestedRefundParentID,
                        shouldImport: duplicateStatus == .unique
                    )
                )
            }

            return ImportPreview(
                source: parseResult.source,
                fileName: finalFileName,
                periodStartMs: parseResult.periodStartMs,
                periodEndMs: parseResult.periodEndMs,
                rows: previewRows,
                exactDuplicateCount: exactDuplicateCount,
                suspectedDuplicateCount: suspectedDuplicateCount
            )
        }
    }

    public func commitImport(
        ledgerID: UUID,
        preview: ImportPreview,
        decisions: [ImportRowDecision],
        actorID: UUID
    ) throws -> ImportCommitResult {
        try database.writer.write { db in
            try Self.ensureLedgerExists(in: db, ledgerID: ledgerID)
            let nowMs = currentTimestampMs()

            var decisionsByRowID: [UUID: ImportRowDecision] = [:]
            decisionsByRowID.reserveCapacity(decisions.count)
            for decision in decisions {
                decisionsByRowID[decision.rowID] = decision
            }

            var activeExternalIDs = Set(
                try String.fetchAll(
                    db,
                    sql: """
                    SELECT external_tx_id FROM transactions
                    WHERE ledger_id = ?
                      AND external_source = ?
                      AND external_tx_id IS NOT NULL
                      AND deleted_at IS NULL
                    """,
                    arguments: [ledgerID.uuidString, preview.source.rawValue]
                )
            )

            let activeAccounts = try Account
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("deleted_at") == nil
                        && Column("is_archived") == 0
                        && Column("account_type") != AccountType.receivable.rawValue
                )
                .fetchAll(db)
            let activeAccountIDs = Set(activeAccounts.map(\.id))

            let activeCategories = try LedgerCore.Category
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
                .fetchAll(db)
            let categoriesByID = Dictionary(uniqueKeysWithValues: activeCategories.map { ($0.id, $0) })
            let activeCategoryIDs = Set(categoriesByID.keys)
            let rules = try MerchantRuleRepository.fetchOrderedRules(in: db, ledgerID: ledgerID)

            var batch = ImportBatch(
                ledgerID: ledgerID,
                sourcePlatform: preview.source.rawValue,
                fileName: preview.fileName,
                periodStartMs: preview.periodStartMs,
                periodEndMs: preview.periodEndMs,
                importedCount: 0,
                skippedDuplicateCount: 0,
                status: "completed",
                createdAt: nowMs,
                updatedAt: nowMs
            )
            // Device-local table: intentionally no sync_outbox row for import_batches.
            try batch.insert(db)

            // Process non-refund rows first so intra-batch refund parent links resolve cleanly.
            let orderedRows = preview.rows.sorted { lhs, rhs in
                let lAction = decisionsByRowID[lhs.id]?.action ?? lhs.suggestedAction
                let rAction = decisionsByRowID[rhs.id]?.action ?? rhs.suggestedAction
                let lIsRefund = (lAction == .refund)
                let rIsRefund = (rAction == .refund)
                return !lIsRefund && rIsRefund
            }

            var insertedTxIDByRowID: [UUID: UUID] = [:]
            var importedCount = 0
            var skippedCount = 0
            var skippedDuplicateCount = 0

            for row in orderedRows {
                let decision = decisionsByRowID[row.id]
                let shouldImport = decision?.shouldImport ?? row.shouldImport
                let action = decision?.action ?? row.suggestedAction

                if !shouldImport || action == .skip || row.raw.amountMinor <= 0 {
                    skippedCount += 1
                    if row.duplicateStatus == .exactDuplicate || row.duplicateStatus == .suspectedDuplicate {
                        skippedDuplicateCount += 1
                    }
                    continue
                }

                // Never violate idx_transactions_external_unique even if a caller forces shouldImport on an exact duplicate.
                if let extID = row.raw.externalTxID, activeExternalIDs.contains(extID) {
                    skippedCount += 1
                    skippedDuplicateCount += 1
                    continue
                }

                guard let accountID = decision?.accountID ?? row.suggestedAccountID else {
                    throw ImportPipelineError.missingAccountForRow(row.id)
                }
                guard activeAccountIDs.contains(accountID) else {
                    throw ImportPipelineError.invalidAccount(accountID)
                }

                let merchant = Self.resolvedMerchant(for: row.raw)
                let fingerprint = Self.computeDedupFingerprint(
                    occurredAtMs: row.raw.occurredAtMs,
                    amountMinor: row.raw.amountMinor,
                    direction: row.raw.direction,
                    merchant: merchant ?? ""
                )
                let note = Self.resolvedNote(decisionNote: decision?.note, raw: row.raw, merchant: merchant)
                let currencyCode = activeAccounts.first(where: { $0.id == accountID })?.currencyCode ?? "CNY"

                switch action {
                case .expense:
                    let categoryID = decision != nil ? decision?.categoryID : row.suggestedCategoryID
                    if let categoryID {
                        guard let category = categoriesByID[categoryID], category.direction == .expense else {
                            throw ImportPipelineError.invalidCategory(categoryID)
                        }
                    }
                    let tx = Transaction(
                        ledgerID: ledgerID,
                        kind: .expense,
                        amountMinor: row.raw.amountMinor,
                        currencyCode: currencyCode,
                        occurredAt: row.raw.occurredAtMs,
                        accountID: accountID,
                        categoryID: categoryID,
                        merchant: merchant,
                        note: note,
                        reimbursementStatus: ReimbursementStatus.none,
                        importBatchID: batch.id,
                        externalSource: preview.source.rawValue,
                        externalTxID: row.raw.externalTxID,
                        dedupFingerprint: fingerprint,
                        createdBy: actorID,
                        updatedBy: actorID,
                        createdAt: nowMs,
                        updatedAt: nowMs
                    )
                    try tx.insert(db)
                    try SyncOutboxWriter.record(
                        db,
                        entityType: .transaction,
                        entityID: tx.id,
                        ledgerID: ledgerID,
                        operation: .insert,
                        payloadJSON: encodeSyncPayload(tx),
                        nowMs: nowMs
                    )
                    insertedTxIDByRowID[row.id] = tx.id
                    try Self.recordCategoryRuleFeedback(
                        in: db,
                        ledgerID: ledgerID,
                        merchant: merchant,
                        raw: row.raw,
                        chosenCategoryID: categoryID,
                        suggestedCategoryID: row.suggestedCategoryID,
                        expectedDirection: .expense,
                        categoriesByID: categoriesByID,
                        activeCategoryIDs: activeCategoryIDs,
                        activeAccountIDs: activeAccountIDs,
                        rules: rules,
                        nowMs: nowMs
                    )

                case .income:
                    let categoryID = decision != nil ? decision?.categoryID : row.suggestedCategoryID
                    if let categoryID {
                        guard let category = categoriesByID[categoryID], category.direction == .income else {
                            throw ImportPipelineError.invalidCategory(categoryID)
                        }
                    }
                    let tx = Transaction(
                        ledgerID: ledgerID,
                        kind: .income,
                        amountMinor: row.raw.amountMinor,
                        currencyCode: currencyCode,
                        occurredAt: row.raw.occurredAtMs,
                        accountID: accountID,
                        categoryID: categoryID,
                        merchant: merchant,
                        note: note,
                        importBatchID: batch.id,
                        externalSource: preview.source.rawValue,
                        externalTxID: row.raw.externalTxID,
                        dedupFingerprint: fingerprint,
                        createdBy: actorID,
                        updatedBy: actorID,
                        createdAt: nowMs,
                        updatedAt: nowMs
                    )
                    try tx.insert(db)
                    try SyncOutboxWriter.record(
                        db,
                        entityType: .transaction,
                        entityID: tx.id,
                        ledgerID: ledgerID,
                        operation: .insert,
                        payloadJSON: encodeSyncPayload(tx),
                        nowMs: nowMs
                    )
                    insertedTxIDByRowID[row.id] = tx.id
                    try Self.recordCategoryRuleFeedback(
                        in: db,
                        ledgerID: ledgerID,
                        merchant: merchant,
                        raw: row.raw,
                        chosenCategoryID: categoryID,
                        suggestedCategoryID: row.suggestedCategoryID,
                        expectedDirection: .income,
                        categoriesByID: categoriesByID,
                        activeCategoryIDs: activeCategoryIDs,
                        activeAccountIDs: activeAccountIDs,
                        rules: rules,
                        nowMs: nowMs
                    )

                case .transfer:
                    guard let counterpartyID = decision?.counterpartyAccountID ?? row.suggestedCounterpartyAccountID,
                          counterpartyID != accountID,
                          activeAccountIDs.contains(counterpartyID) else {
                        throw ImportPipelineError.invalidTransferAccounts
                    }
                    let tx = Transaction(
                        ledgerID: ledgerID,
                        kind: .transfer,
                        amountMinor: row.raw.amountMinor,
                        currencyCode: currencyCode,
                        occurredAt: row.raw.occurredAtMs,
                        accountID: accountID,
                        counterpartyAccountID: counterpartyID,
                        merchant: merchant,
                        note: note,
                        importBatchID: batch.id,
                        externalSource: preview.source.rawValue,
                        externalTxID: row.raw.externalTxID,
                        dedupFingerprint: fingerprint,
                        createdBy: actorID,
                        updatedBy: actorID,
                        createdAt: nowMs,
                        updatedAt: nowMs
                    )
                    try tx.insert(db)
                    try SyncOutboxWriter.record(
                        db,
                        entityType: .transaction,
                        entityID: tx.id,
                        ledgerID: ledgerID,
                        operation: .insert,
                        payloadJSON: encodeSyncPayload(tx),
                        nowMs: nowMs
                    )
                    insertedTxIDByRowID[row.id] = tx.id

                case .refund:
                    let rawParentID = decision != nil ? decision?.refundParentID : row.suggestedRefundParentID
                    if let rawParentID {
                        let resolvedParentID = insertedTxIDByRowID[rawParentID] ?? rawParentID
                        guard var parent = try Transaction
                            .filter(Column("id") == resolvedParentID.uuidString && Column("deleted_at") == nil)
                            .fetchOne(db),
                              parent.ledgerID == ledgerID,
                              parent.kind == .expense else {
                            throw ImportPipelineError.invalidRefundParent(rawParentID)
                        }

                        let existingTotals = try Self.sumActiveRefunds(in: db, parentTransactionID: parent.id)
                        let (newTotalRefunded, refundOverflow) = existingTotals.amountMinor
                            .addingReportingOverflow(row.raw.amountMinor)
                        guard !refundOverflow, newTotalRefunded <= parent.amountMinor else {
                            throw ImportPipelineError.overRefundNotAllowed(
                                parentTransactionID: parent.id,
                                existingRefundMinor: existingTotals.amountMinor,
                                requestedMinor: row.raw.amountMinor,
                                limitMinor: parent.amountMinor
                            )
                        }
                        let parentPending = max(
                            0,
                            parent.reimbursableMinor
                                - parent.reimbursedMinor
                                - parent.writtenOffMinor
                                - existingTotals.reimbursableOffsetMinor
                        )
                        let offsetMinor = min(row.raw.amountMinor, parentPending)

                        let refund = Transaction(
                            ledgerID: ledgerID,
                            kind: .refund,
                            amountMinor: row.raw.amountMinor,
                            currencyCode: currencyCode,
                            occurredAt: row.raw.occurredAtMs,
                            accountID: accountID,
                            categoryID: parent.categoryID,
                            merchant: merchant,
                            note: note,
                            parentTransactionID: parent.id,
                            refundReimbursableOffsetMinor: offsetMinor,
                            importBatchID: batch.id,
                            externalSource: preview.source.rawValue,
                            externalTxID: row.raw.externalTxID,
                            dedupFingerprint: fingerprint,
                            createdBy: actorID,
                            updatedBy: actorID,
                            createdAt: nowMs,
                            updatedAt: nowMs
                        )
                        try refund.insert(db)
                        try SyncOutboxWriter.record(
                            db,
                            entityType: .transaction,
                            entityID: refund.id,
                            ledgerID: ledgerID,
                            operation: .insert,
                            payloadJSON: encodeSyncPayload(refund),
                            nowMs: nowMs
                        )
                        insertedTxIDByRowID[row.id] = refund.id

                        let updatedStatus = Self.computeReimbursementStatus(
                            reimbursable: parent.reimbursableMinor,
                            reimbursed: parent.reimbursedMinor,
                            writtenOff: parent.writtenOffMinor,
                            refundOffset: existingTotals.reimbursableOffsetMinor + offsetMinor
                        )
                        if parent.reimbursementStatus != updatedStatus {
                            parent.reimbursementStatus = updatedStatus
                            parent.updatedBy = actorID
                            parent.updatedAt = nowMs
                            parent.syncVersion += 1
                            try parent.update(db)
                            try SyncOutboxWriter.record(
                                db,
                                entityType: .transaction,
                                entityID: parent.id,
                                ledgerID: ledgerID,
                                operation: .update,
                                payloadJSON: encodeSyncPayload(parent),
                                nowMs: nowMs
                            )
                        }
                    } else {
                        // Unlinked refund falls back cleanly to income; drop any expense category inherited from a cleared parent.
                        let rawCategoryID = decision?.categoryID
                        let fallbackCategoryID = rawCategoryID.flatMap { id -> UUID? in
                            guard let cat = categoriesByID[id], cat.direction == .income else { return nil }
                            return id
                        }
                        let tx = Transaction(
                            ledgerID: ledgerID,
                            kind: .income,
                            amountMinor: row.raw.amountMinor,
                            currencyCode: currencyCode,
                            occurredAt: row.raw.occurredAtMs,
                            accountID: accountID,
                            categoryID: fallbackCategoryID,
                            merchant: merchant,
                            note: note,
                            importBatchID: batch.id,
                            externalSource: preview.source.rawValue,
                            externalTxID: row.raw.externalTxID,
                            dedupFingerprint: fingerprint,
                            createdBy: actorID,
                            updatedBy: actorID,
                            createdAt: nowMs,
                            updatedAt: nowMs
                        )
                        try tx.insert(db)
                        try SyncOutboxWriter.record(
                            db,
                            entityType: .transaction,
                            entityID: tx.id,
                            ledgerID: ledgerID,
                            operation: .insert,
                            payloadJSON: encodeSyncPayload(tx),
                            nowMs: nowMs
                        )
                        insertedTxIDByRowID[row.id] = tx.id
                    }

                case .skip:
                    continue
                }

                if let extID = row.raw.externalTxID {
                    activeExternalIDs.insert(extID)
                }
                importedCount += 1
            }

            batch.importedCount = importedCount
            batch.skippedDuplicateCount = skippedDuplicateCount
            batch.updatedAt = nowMs
            try batch.update(db)

            return ImportCommitResult(
                batch: batch,
                importedCount: importedCount,
                skippedCount: skippedCount
            )
        }
    }

    public func listBatches(ledgerID: UUID) throws -> [ImportBatch] {
        try database.reader.read { db in
            try ImportBatch
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .order(Column("created_at").desc, Column("id").asc)
                .fetchAll(db)
        }
    }

    public func revertBatch(batchID: UUID, actorID: UUID) throws -> ImportRevertResult {
        try database.writer.write { db in
            guard var batch = try ImportBatch
                .filter(Column("id") == batchID.uuidString)
                .fetchOne(db) else {
                throw ImportPipelineError.batchNotFound(batchID)
            }
            guard batch.status != "reverted" else {
                throw ImportPipelineError.batchAlreadyReverted(batchID)
            }

            let nowMs = currentTimestampMs()
            let batchTransactions = try Transaction
                .filter(Column("import_batch_id") == batchID.uuidString && Column("deleted_at") == nil)
                .fetchAll(db)

            let refunds = batchTransactions.filter { $0.kind == .refund }
            let others = batchTransactions.filter { $0.kind != .refund }
            var revertedCount = 0
            var skippedReferencedCount = 0

            // Soft-delete imported refunds first so same-batch parent expenses can revert cleanly afterward.
            for var refund in refunds {
                refund.deletedAt = nowMs
                refund.updatedBy = actorID
                refund.updatedAt = nowMs
                refund.syncVersion += 1
                try refund.update(db)
                try SyncOutboxWriter.record(
                    db,
                    entityType: .transaction,
                    entityID: refund.id,
                    ledgerID: refund.ledgerID,
                    operation: .delete,
                    payloadJSON: encodeSyncPayload(refund),
                    nowMs: nowMs
                )
                revertedCount += 1

                if let parentID = refund.parentTransactionID,
                   var parent = try Transaction
                    .filter(Column("id") == parentID.uuidString && Column("deleted_at") == nil)
                    .fetchOne(db) {
                    let remaining = try Self.sumActiveRefunds(in: db, parentTransactionID: parent.id)
                    let updatedStatus = Self.computeReimbursementStatus(
                        reimbursable: parent.reimbursableMinor,
                        reimbursed: parent.reimbursedMinor,
                        writtenOff: parent.writtenOffMinor,
                        refundOffset: remaining.reimbursableOffsetMinor
                    )
                    if parent.reimbursementStatus != updatedStatus {
                        parent.reimbursementStatus = updatedStatus
                        parent.updatedBy = actorID
                        parent.updatedAt = nowMs
                        parent.syncVersion += 1
                        try parent.update(db)
                        try SyncOutboxWriter.record(
                            db,
                            entityType: .transaction,
                            entityID: parent.id,
                            ledgerID: parent.ledgerID,
                            operation: .update,
                            payloadJSON: encodeSyncPayload(parent),
                            nowMs: nowMs
                        )
                    }
                }
            }

            for staleTx in others {
                // Re-fetch so parent status/syncVersion updated by the refunds loop above is preserved.
                guard var tx = try Transaction
                    .filter(Column("id") == staleTx.id.uuidString && Column("deleted_at") == nil)
                    .fetchOne(db) else {
                    continue
                }
                if tx.kind == .expense {
                    let activeRefundCount = try Transaction
                        .filter(
                            Column("parent_transaction_id") == tx.id.uuidString
                                && Column("kind") == TransactionKind.refund.rawValue
                                && Column("deleted_at") == nil
                        )
                        .fetchCount(db)
                    let activeLinkCount = try ReimbursementLink
                        .filter(
                            Column("expense_transaction_id") == tx.id.uuidString
                                && Column("deleted_at") == nil
                        )
                        .fetchCount(db)
                    if activeRefundCount > 0 || activeLinkCount > 0 {
                        skippedReferencedCount += 1
                        continue
                    }

                    let activeSplits = try TransactionSplit
                        .filter(Column("transaction_id") == tx.id.uuidString && Column("deleted_at") == nil)
                        .fetchAll(db)
                    for var split in activeSplits {
                        split.deletedAt = nowMs
                        split.updatedBy = actorID
                        split.updatedAt = nowMs
                        split.syncVersion += 1
                        try split.update(db)
                        try SyncOutboxWriter.record(
                            db,
                            entityType: .transactionSplit,
                            entityID: split.id,
                            ledgerID: split.ledgerID,
                            operation: .delete,
                            payloadJSON: encodeSyncPayload(split),
                            nowMs: nowMs
                        )
                    }
                }

                tx.deletedAt = nowMs
                tx.updatedBy = actorID
                tx.updatedAt = nowMs
                tx.syncVersion += 1
                try tx.update(db)
                try SyncOutboxWriter.record(
                    db,
                    entityType: .transaction,
                    entityID: tx.id,
                    ledgerID: tx.ledgerID,
                    operation: .delete,
                    payloadJSON: encodeSyncPayload(tx),
                    nowMs: nowMs
                )
                revertedCount += 1
            }

            batch.status = "reverted"
            batch.updatedAt = nowMs
            // Device-local table: intentionally no sync_outbox row for import_batches.
            try batch.update(db)

            return ImportRevertResult(
                batch: batch,
                revertedTransactionCount: revertedCount,
                skippedReferencedCount: skippedReferencedCount
            )
        }
    }

    // MARK: - Helpers

    static func computeDedupFingerprint(
        occurredAtMs: Int64,
        amountMinor: Int64,
        direction: BillDirection,
        merchant: String
    ) -> String {
        let normalized = normalizeMerchant(merchant)
        let input = "\(occurredAtMs / 60_000)|\(amountMinor)|\(direction.rawValue)|\(normalized)"
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func normalizeMerchant(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func stripRefundNoise(_ raw: String) -> String {
        var value = normalizeMerchant(raw)
        for suffix in ["（退款）", "(退款)", "-退款", "退款", "退货"] {
            if value.hasSuffix(suffix) {
                value.removeLast(suffix.count)
                value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return value
    }

    private static func resolvedMerchant(for raw: RawBillRecord) -> String? {
        let counterparty = raw.counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
        if !counterparty.isEmpty { return counterparty }
        let item = raw.itemDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return item.isEmpty ? nil : item
    }

    private static func resolvedNote(decisionNote: String?, raw: RawBillRecord, merchant: String?) -> String? {
        if let decisionNote {
            let trimmed = decisionNote.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let item = raw.itemDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.isEmpty, item != merchant else { return nil }
        return item
    }

    private static func isRefundCandidate(_ raw: RawBillRecord) -> Bool {
        // Original expense rows (e.g. "已全额退款" status or "退货运费险" items) must remain expenses.
        guard raw.direction != .expense else { return false }
        if raw.isRefundHint { return true }
        if raw.rawStatus.map({ containsAny($0, keywords: refundKeywords) }) == true {
            return true
        }
        return containsAny(raw.counterparty, keywords: refundKeywords)
            || containsAny(raw.itemDescription, keywords: refundKeywords)
    }

    private static func isTransferCandidate(_ raw: RawBillRecord) -> Bool {
        let text = "\(raw.counterparty) \(raw.itemDescription) \(raw.rawCategory ?? "")"
        if raw.direction == .income && (text.contains("收益") || text.contains("利息")) {
            return false
        }
        if containsAny(text, keywords: transferKeywords) {
            return true
        }
        return raw.direction == .neutral && containsAny(text, keywords: neutralTransferKeywords)
    }

    private static func containsAny(_ text: String, keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }

    private static func hasFuzzyDuplicate(
        for record: RawBillRecord,
        suggestedAction: ImportSuggestedAction,
        candidates: [Transaction]
    ) -> Bool {
        for tx in candidates {
            guard tx.amountMinor == record.amountMinor else { continue }
            let diff = tx.occurredAt >= record.occurredAtMs
                ? tx.occurredAt - record.occurredAtMs
                : record.occurredAtMs - tx.occurredAt
            guard diff <= fuzzyWindowMs else { continue }

            let compatible: Bool
            if suggestedAction == .refund {
                compatible = (tx.kind == .refund)
            } else if suggestedAction == .transfer || record.direction == .neutral {
                compatible = (tx.kind == .transfer)
            } else if suggestedAction == .income {
                compatible = (tx.kind == .income || tx.kind == .salaryCredit)
            } else if suggestedAction == .expense {
                compatible = (tx.kind == .expense)
            } else {
                compatible = false
            }
            if compatible { return true }
        }
        return false
    }

    private static func bestRefundParent(
        for record: RawBillRecord,
        expenses: [Transaction],
        refundedByExpenseID: [UUID: Int64]
    ) -> Transaction? {
        let rawMerchant = stripRefundNoise(resolvedMerchant(for: record) ?? "")
        let lowerBound = record.occurredAtMs > Int64.min + refundLookbackMs
            ? record.occurredAtMs - refundLookbackMs
            : Int64.min

        var best: (tx: Transaction, rank: Int, timeDelta: Int64)?
        for expense in expenses {
            guard expense.occurredAt >= lowerBound, expense.occurredAt <= record.occurredAtMs else {
                continue
            }
            let alreadyRefunded = refundedByExpenseID[expense.id] ?? 0
            let remaining = expense.amountMinor - alreadyRefunded
            guard remaining >= record.amountMinor else { continue }

            let expMerchant = normalizeMerchant(expense.merchant ?? "")
            let rank: Int
            if !rawMerchant.isEmpty && !expMerchant.isEmpty {
                if expMerchant == rawMerchant {
                    rank = 2
                } else if expMerchant.contains(rawMerchant) || rawMerchant.contains(expMerchant) {
                    rank = 1
                } else {
                    continue
                }
            } else {
                // Without merchant info on both sides, only link an exact remaining-amount match.
                guard remaining == record.amountMinor else { continue }
                rank = 0
            }

            let delta = record.occurredAtMs - expense.occurredAt
            if let current = best {
                if rank > current.rank
                    || (rank == current.rank && delta < current.timeDelta)
                    || (rank == current.rank && delta == current.timeDelta && expense.id.uuidString < current.tx.id.uuidString) {
                    best = (expense, rank, delta)
                }
            } else {
                best = (expense, rank, delta)
            }
        }
        return best?.tx
    }

    private static func matchTransferAccounts(
        raw: RawBillRecord,
        source: BillSource,
        defaultAccountID: UUID?,
        accounts: [Account]
    ) -> (from: UUID?, to: UUID?) {
        let text = "\(raw.counterparty) \(raw.itemDescription) \(raw.rawCategory ?? "")"
        let defaultAccount = defaultAccountID.flatMap { id in accounts.first { $0.id == id } }
        let paymentAccount = matchAccount(hint: raw.paymentMethod, in: accounts)
        let counterpartyHintAccount = matchAccount(hint: raw.counterparty, in: accounts)
            ?? matchAccount(hint: raw.itemDescription, in: accounts)

        let fromAccount: Account?
        let toAccount: Account?

        if text.contains("还款") {
            toAccount = matchAccount(hint: text, types: [.creditCard], in: accounts)
                ?? accounts.first { $0.type == .creditCard }
            fromAccount = paymentAccount
                ?? defaultAccount.flatMap { $0.id == toAccount?.id ? nil : $0 }
                ?? accounts.first { $0.id != toAccount?.id && ($0.type == .debitCard || $0.type == .digitalWallet) }
        } else if text.contains("零钱提现") {
            fromAccount = paymentAccount
                ?? matchAccount(hint: "零钱", in: accounts)
                ?? defaultAccount
            toAccount = matchAccount(hint: raw.counterparty, excludingID: fromAccount?.id, in: accounts)
                ?? accounts.first { $0.id != fromAccount?.id && $0.type == .debitCard }
        } else if text.contains("零钱充值") {
            fromAccount = paymentAccount
                ?? accounts.first { $0.type == .debitCard }
                ?? defaultAccount
            toAccount = matchAccount(hint: "零钱", excludingID: fromAccount?.id, in: accounts)
        } else if text.contains("余额宝") || text.contains("零钱通") {
            let fundHint = text.contains("余额宝") ? "余额宝" : "零钱通"
            if text.contains("转出") || text.contains("提现") {
                fromAccount = matchAccount(hint: fundHint, in: accounts) ?? paymentAccount ?? defaultAccount
                toAccount = matchAccount(hint: raw.paymentMethod, excludingID: fromAccount?.id, in: accounts)
                    ?? matchAccount(hint: raw.counterparty, excludingID: fromAccount?.id, in: accounts)
            } else {
                fromAccount = paymentAccount
                    ?? matchAccount(hint: source == .alipay ? "支付宝" : "微信", in: accounts)
                    ?? defaultAccount
                toAccount = matchAccount(hint: fundHint, excludingID: fromAccount?.id, in: accounts)
            }
        } else {
            fromAccount = paymentAccount ?? defaultAccount
            toAccount = counterpartyHintAccount.flatMap { $0.id == fromAccount?.id ? nil : $0 }
        }

        let fromID = fromAccount?.id
        let toID = toAccount.flatMap { $0.id == fromID ? nil : $0.id }
        return (fromID, toID)
    }

    private static func matchAccount(
        hint: String?,
        types: Set<AccountType>? = nil,
        excludingID: UUID? = nil,
        in accounts: [Account]
    ) -> Account? {
        guard let rawHint = hint?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHint.isEmpty else {
            return nil
        }
        let lowerHint = rawHint.lowercased()
        let pool = accounts.filter { account in
            if let excludingID, account.id == excludingID { return false }
            if let types, !types.contains(account.type) { return false }
            return true
        }
        guard !pool.isEmpty else { return nil }

        // 1. Exact case-insensitive match
        if let exact = pool.first(where: { $0.name.lowercased() == lowerHint }) {
            return exact
        }
        // 2. Hint contains account name (prefer longest match so "零钱通" beats "零钱"; never match "零钱" to "零钱通").
        if let contained = pool
            .filter({ account in
                let name = account.name.lowercased()
                guard !name.isEmpty, lowerHint.contains(name) else { return false }
                if lowerHint.contains("零钱通") && name.contains("零钱") && !name.contains("零钱通") {
                    return false
                }
                return true
            })
            .max(by: { $0.name.count < $1.name.count }) {
            return contained
        }
        func allowsFundWalletMatch(_ accountNameLowercased: String) -> Bool {
            if accountNameLowercased.contains("零钱通") && !lowerHint.contains("零钱通") {
                return false
            }
            if accountNameLowercased.contains("余额宝") && !lowerHint.contains("余额宝") {
                return false
            }
            return true
        }

        // 3. Account name contains hint (never reverse-match base hints to distinct fund wallets).
        if lowerHint.count >= 2,
           let reverse = pool.first(where: { account in
               let name = account.name.lowercased()
               return name.contains(lowerHint) && allowsFundWalletMatch(name)
           }) {
            return reverse
        }
        // 4. Common Chinese bank / wallet aliases (distinct funds never alias base wallets).
        let aliasGroups: [([String], [String], AccountType?, Bool)] = [
            (["零钱通"], ["零钱通"], nil, true),
            (["余额宝"], ["余额宝"], nil, true),
            (["花呗"], ["花呗"], nil, true),
            (["微信", "零钱"], ["微信", "零钱"], nil, true),
            (["支付宝"], ["支付宝"], nil, true),
            (["建设银行", "建行"], ["建设", "建行"], nil, false),
            (["招商银行", "招行"], ["招商", "招行"], nil, false),
            (["工商银行", "工行"], ["工商", "工行"], nil, false),
            (["农业银行", "农行"], ["农业", "农行"], nil, false),
            (["中国银行", "中行"], ["中国银行", "中行"], nil, false),
            (["信用卡"], [], .creditCard, false),
            (["储蓄卡", "借记卡", "银行卡"], [], .debitCard, false)
        ]
        for (triggers, nameTokens, fallbackType, stopOnMiss) in aliasGroups
        where triggers.contains(where: { rawHint.contains($0) }) {
            for token in nameTokens {
                if let match = pool.first(where: {
                    $0.name.contains(token) && allowsFundWalletMatch($0.name.lowercased())
                }) {
                    return match
                }
            }
            if let fallbackType, let match = pool.first(where: { $0.type == fallbackType }) {
                return match
            }
            if stopOnMiss {
                return nil
            }
        }
        return nil
    }

    private static func recordCategoryRuleFeedback(
        in db: Database,
        ledgerID: UUID,
        merchant: String?,
        raw: RawBillRecord,
        chosenCategoryID: UUID?,
        suggestedCategoryID: UUID?,
        expectedDirection: CategoryDirection,
        categoriesByID: [UUID: LedgerCore.Category],
        activeCategoryIDs: Set<UUID>,
        activeAccountIDs: Set<UUID>,
        rules: [MerchantCategoryRule],
        nowMs: Int64
    ) throws {
        guard let merchant, !merchant.isEmpty, let chosenCategoryID else { return }
        if chosenCategoryID != suggestedCategoryID {
            try MerchantRuleRepository.learnRule(
                in: db,
                ledgerID: ledgerID,
                merchant: merchant,
                categoryID: chosenCategoryID,
                defaultAccountID: nil,
                nowMs: nowMs
            )
            return
        }
        let allowedIDs = Set(categoriesByID.values.filter { $0.direction == expectedDirection }.map(\.id))
        if let matched = MerchantRuleRepository.match(
            rules: rules,
            activeCategoryIDs: activeCategoryIDs,
            activeAccountIDs: activeAccountIDs,
            merchant: raw.counterparty,
            itemDescription: raw.itemDescription,
            allowedCategoryIDs: allowedIDs
        ) {
            try db.execute(
                sql: """
                UPDATE merchant_category_rules
                SET hit_count = hit_count + 1, updated_at = ?
                WHERE id = ? AND deleted_at IS NULL
                """,
                arguments: [nowMs, matched.rule.id.uuidString]
            )
        }
    }

    private static func ensureLedgerExists(in db: Database, ledgerID: UUID) throws {
        let exists = try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM ledgers WHERE id = ? AND deleted_at IS NULL)",
            arguments: [ledgerID.uuidString]
        ) ?? false
        guard exists else {
            throw ImportPipelineError.ledgerNotFound(ledgerID)
        }
    }

    private struct RefundTotals {
        let amountMinor: Int64
        let reimbursableOffsetMinor: Int64
    }

    private static func sumActiveRefunds(in db: Database, parentTransactionID: UUID) throws -> RefundTotals {
        let row = try Row.fetchOne(
            db,
            sql: """
            SELECT COALESCE(SUM(amount_minor), 0) AS amount_total,
                   COALESCE(SUM(refund_reimbursable_offset_minor), 0) AS offset_total
            FROM transactions
            WHERE parent_transaction_id = ?
              AND kind = 'refund'
              AND deleted_at IS NULL
            """,
            arguments: [parentTransactionID.uuidString]
        )
        return RefundTotals(
            amountMinor: row?["amount_total"] ?? 0,
            reimbursableOffsetMinor: row?["offset_total"] ?? 0
        )
    }

    private static func computeReimbursementStatus(
        reimbursable: Int64,
        reimbursed: Int64,
        writtenOff: Int64,
        refundOffset: Int64
    ) -> ReimbursementStatus {
        guard reimbursable > 0 else { return .none }
        let settledTotal = reimbursed + writtenOff + refundOffset
        if settledTotal < reimbursable {
            return (reimbursed > 0 || writtenOff > 0) ? .partial : .pending
        }
        return writtenOff > 0 ? .writtenOff : .settled
    }
}
