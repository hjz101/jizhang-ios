import Foundation
import GRDB

public enum TransactionKind: String, Codable, Sendable, CaseIterable {
    case expense
    case income
    case transfer
    case refund
    case reimbursementSettlement = "reimbursement_settlement"
    case salaryCredit = "salary_credit"
    case balanceAdjustment = "balance_adjustment"
}

public enum AdjustmentSubtype: String, Codable, Sendable, CaseIterable {
    case calibration
    case valuationChange = "valuation_change"
}

public enum ReimbursementStatus: String, Codable, Sendable, CaseIterable {
    case none
    case pending
    case partial
    case settled
    case writtenOff = "written_off"
}

public enum SalaryComponent: String, Codable, Sendable, CaseIterable {
    case netPay = "net_pay"
    case housingFund = "housing_fund"
}

public struct Transaction: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "transactions"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var kind: TransactionKind
    public var amountMinor: Int64
    public var signedDeltaMinor: Int64?
    public var adjustmentSubtype: AdjustmentSubtype?
    public var feeMinor: Int64
    public var currencyCode: String
    public var originalAmountMinor: Int64?
    public var originalCurrencyCode: String?
    public var occurredAt: Int64
    public var accountID: UUID
    public var counterpartyAccountID: UUID?
    public var categoryID: UUID?
    public var merchant: String?
    public var note: String?
    public var spendIntent: SpendIntent?
    public var tagsJSON: String?
    public var parentTransactionID: UUID?
    public var parentSplitID: UUID?
    public var refundReimbursableOffsetMinor: Int64
    public var reimbursableMinor: Int64
    public var reimbursedMinor: Int64
    public var writtenOffMinor: Int64
    public var writtenOffAt: Int64?
    public var reimbursementStatus: ReimbursementStatus?
    public var salaryRecordID: UUID?
    public var salaryComponent: SalaryComponent?
    public var importBatchID: UUID?
    public var externalSource: String?
    public var externalTxID: String?
    public var dedupFingerprint: String?
    public var isSplit: Bool
    public var createdBy: UUID
    public var updatedBy: UUID
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var syncVersion: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        kind: TransactionKind,
        amountMinor: Int64 = 0,
        signedDeltaMinor: Int64? = nil,
        adjustmentSubtype: AdjustmentSubtype? = nil,
        feeMinor: Int64 = 0,
        currencyCode: String = "CNY",
        originalAmountMinor: Int64? = nil,
        originalCurrencyCode: String? = nil,
        occurredAt: Int64,
        accountID: UUID,
        counterpartyAccountID: UUID? = nil,
        categoryID: UUID? = nil,
        merchant: String? = nil,
        note: String? = nil,
        spendIntent: SpendIntent? = nil,
        tagsJSON: String? = nil,
        parentTransactionID: UUID? = nil,
        parentSplitID: UUID? = nil,
        refundReimbursableOffsetMinor: Int64 = 0,
        reimbursableMinor: Int64 = 0,
        reimbursedMinor: Int64 = 0,
        writtenOffMinor: Int64 = 0,
        writtenOffAt: Int64? = nil,
        reimbursementStatus: ReimbursementStatus? = nil,
        salaryRecordID: UUID? = nil,
        salaryComponent: SalaryComponent? = nil,
        importBatchID: UUID? = nil,
        externalSource: String? = nil,
        externalTxID: String? = nil,
        dedupFingerprint: String? = nil,
        isSplit: Bool = false,
        createdBy: UUID,
        updatedBy: UUID,
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64? = nil,
        syncVersion: Int64 = 0
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.kind = kind
        self.amountMinor = amountMinor
        self.signedDeltaMinor = signedDeltaMinor
        self.adjustmentSubtype = adjustmentSubtype
        self.feeMinor = feeMinor
        self.currencyCode = currencyCode
        self.originalAmountMinor = originalAmountMinor
        self.originalCurrencyCode = originalCurrencyCode
        self.occurredAt = occurredAt
        self.accountID = accountID
        self.counterpartyAccountID = counterpartyAccountID
        self.categoryID = categoryID
        self.merchant = merchant
        self.note = note
        self.spendIntent = spendIntent
        self.tagsJSON = tagsJSON
        self.parentTransactionID = parentTransactionID
        self.parentSplitID = parentSplitID
        self.refundReimbursableOffsetMinor = refundReimbursableOffsetMinor
        self.reimbursableMinor = reimbursableMinor
        self.reimbursedMinor = reimbursedMinor
        self.writtenOffMinor = writtenOffMinor
        self.writtenOffAt = writtenOffAt
        self.reimbursementStatus = reimbursementStatus
        self.salaryRecordID = salaryRecordID
        self.salaryComponent = salaryComponent
        self.importBatchID = importBatchID
        self.externalSource = externalSource
        self.externalTxID = externalTxID
        self.dedupFingerprint = dedupFingerprint
        self.isSplit = isSplit
        self.createdBy = createdBy
        self.updatedBy = updatedBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.syncVersion = syncVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case kind
        case amountMinor = "amount_minor"
        case signedDeltaMinor = "signed_delta_minor"
        case adjustmentSubtype = "adjustment_subtype"
        case feeMinor = "fee_minor"
        case currencyCode = "currency_code"
        case originalAmountMinor = "original_amount_minor"
        case originalCurrencyCode = "original_currency_code"
        case occurredAt = "occurred_at"
        case accountID = "account_id"
        case counterpartyAccountID = "counterparty_account_id"
        case categoryID = "category_id"
        case merchant
        case note
        case spendIntent = "spend_intent"
        case tagsJSON = "tags_json"
        case parentTransactionID = "parent_transaction_id"
        case parentSplitID = "parent_split_id"
        case refundReimbursableOffsetMinor = "refund_reimbursable_offset_minor"
        case reimbursableMinor = "reimbursable_minor"
        case reimbursedMinor = "reimbursed_minor"
        case writtenOffMinor = "written_off_minor"
        case writtenOffAt = "written_off_at"
        case reimbursementStatus = "reimbursement_status"
        case salaryRecordID = "salary_record_id"
        case salaryComponent = "salary_component"
        case importBatchID = "import_batch_id"
        case externalSource = "external_source"
        case externalTxID = "external_tx_id"
        case dedupFingerprint = "dedup_fingerprint"
        case isSplit = "is_split"
        case createdBy = "created_by"
        case updatedBy = "updated_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case syncVersion = "sync_version"
    }
}

public struct TransactionSplit: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "transaction_splits"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var transactionID: UUID
    public var categoryID: UUID
    public var amountMinor: Int64
    public var reimbursableMinor: Int64
    public var note: String?
    public var createdBy: UUID
    public var updatedBy: UUID
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var syncVersion: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        transactionID: UUID,
        categoryID: UUID,
        amountMinor: Int64,
        reimbursableMinor: Int64 = 0,
        note: String? = nil,
        createdBy: UUID,
        updatedBy: UUID,
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64? = nil,
        syncVersion: Int64 = 0
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.transactionID = transactionID
        self.categoryID = categoryID
        self.amountMinor = amountMinor
        self.reimbursableMinor = reimbursableMinor
        self.note = note
        self.createdBy = createdBy
        self.updatedBy = updatedBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.syncVersion = syncVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case transactionID = "transaction_id"
        case categoryID = "category_id"
        case amountMinor = "amount_minor"
        case reimbursableMinor = "reimbursable_minor"
        case note
        case createdBy = "created_by"
        case updatedBy = "updated_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case syncVersion = "sync_version"
    }
}

public struct ReimbursementLink: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "reimbursement_links"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var settlementTransactionID: UUID
    public var expenseTransactionID: UUID
    public var settledMinor: Int64
    public var createdBy: UUID
    public var updatedBy: UUID
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var syncVersion: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        settlementTransactionID: UUID,
        expenseTransactionID: UUID,
        settledMinor: Int64,
        createdBy: UUID,
        updatedBy: UUID,
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64? = nil,
        syncVersion: Int64 = 0
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.settlementTransactionID = settlementTransactionID
        self.expenseTransactionID = expenseTransactionID
        self.settledMinor = settledMinor
        self.createdBy = createdBy
        self.updatedBy = updatedBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.syncVersion = syncVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case settlementTransactionID = "settlement_transaction_id"
        case expenseTransactionID = "expense_transaction_id"
        case settledMinor = "settled_minor"
        case createdBy = "created_by"
        case updatedBy = "updated_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case syncVersion = "sync_version"
    }
}

public struct TransactionDetail: Sendable, Equatable, Identifiable {
    public var id: UUID { transaction.id }
    public let transaction: Transaction
    public let splits: [TransactionSplit]
    public let refunds: [Transaction]
    public let reimbursementLinks: [ReimbursementLink]

    public var totalRefundedMinor: Int64 {
        refunds.reduce(0) { $0 + $1.amountMinor }
    }

    public var totalRefundReimbursableOffsetMinor: Int64 {
        refunds.reduce(0) { $0 + $1.refundReimbursableOffsetMinor }
    }

    public var netPaidMinor: Int64 {
        transaction.amountMinor - totalRefundedMinor
    }

    public var pendingReimbursableMinor: Int64 {
        guard transaction.kind == .expense else { return 0 }
        let remaining = transaction.reimbursableMinor
            - transaction.reimbursedMinor
            - transaction.writtenOffMinor
            - totalRefundReimbursableOffsetMinor
        return max(0, remaining)
    }

    public init(
        transaction: Transaction,
        splits: [TransactionSplit] = [],
        refunds: [Transaction] = [],
        reimbursementLinks: [ReimbursementLink] = []
    ) {
        self.transaction = transaction
        self.splits = splits
        self.refunds = refunds
        self.reimbursementLinks = reimbursementLinks
    }
}

public struct PendingReimbursementItem: Sendable, Equatable, Identifiable {
    public var id: UUID { expense.id }
    public let expense: Transaction
    public let refundReimbursableOffsetMinor: Int64
    public let pendingMinor: Int64

    public init(expense: Transaction, refundReimbursableOffsetMinor: Int64, pendingMinor: Int64) {
        self.expense = expense
        self.refundReimbursableOffsetMinor = refundReimbursableOffsetMinor
        self.pendingMinor = pendingMinor
    }
}

public enum TransactionValidationError: Error, Sendable, Equatable {
    case invalidAmount
    case invalidSplitConfiguration
    case splitSumMismatch(expected: Int64, actual: Int64)
    case splitReimbursableSumMismatch(expected: Int64, actual: Int64)
    case reimbursableExceedsAmount(amountMinor: Int64, reimbursableMinor: Int64)
    case invalidTransferAccounts
    case receivableAccountNotAllowed(accountID: UUID)
    case ledgerNotFound(UUID)
    case accountNotFound(UUID)
    case categoryNotFound(UUID)
    case categoryDirectionMismatch(categoryID: UUID, expected: CategoryDirection)
    case transactionNotFound(UUID)
    case crossLedgerReference(expectedLedgerID: UUID, entityID: UUID)
    case invalidRefundTarget(UUID)
    case overRefundRequiresConfirmation(
        parentTransactionID: UUID,
        existingRefundMinor: Int64,
        requestedMinor: Int64,
        limitMinor: Int64
    )
    case invalidReimbursableOffset(requestedMinor: Int64, maxAllowedMinor: Int64)
    case emptyReimbursementAllocations
    case duplicateReimbursementExpense(UUID)
    case invalidReimbursementTarget(UUID)
    case reimbursementExceedsPending(expenseID: UUID, requestedMinor: Int64, pendingMinor: Int64)
    case invalidWriteOffTimestamp(writtenOffAtMs: Int64, expenseOccurredAtMs: Int64)
    case invalidWriteOffAmount(requestedMinor: Int64, pendingMinor: Int64)
    case cannotDeleteReferencedExpense(UUID)
    case unsupportedEditKind(TransactionKind)
    case cannotModifyAmountsOnReferencedExpense(UUID)
    case cannotModifySettledWorkIncome(UUID)
}

public struct SplitInput: Sendable, Equatable {
    public let categoryID: UUID
    public let amountMinor: Int64
    public let reimbursableMinor: Int64
    public let note: String?

    public init(
        categoryID: UUID,
        amountMinor: Int64,
        reimbursableMinor: Int64 = 0,
        note: String? = nil
    ) {
        self.categoryID = categoryID
        self.amountMinor = amountMinor
        self.reimbursableMinor = reimbursableMinor
        self.note = note
    }
}

public struct CreateExpenseInput: Sendable, Equatable {
    public let ledgerID: UUID
    public let accountID: UUID
    public let categoryID: UUID?
    public let amountMinor: Int64
    public let reimbursableMinor: Int64
    public let splits: [SplitInput]
    public let occurredAtMs: Int64
    public let merchant: String?
    public let note: String?
    public let spendIntent: SpendIntent?
    public let originalAmountMinor: Int64?
    public let originalCurrencyCode: String?
    public let tagsJSON: String?
    public let actorID: UUID

    public init(
        ledgerID: UUID,
        accountID: UUID,
        categoryID: UUID? = nil,
        amountMinor: Int64,
        reimbursableMinor: Int64 = 0,
        splits: [SplitInput] = [],
        occurredAtMs: Int64,
        merchant: String? = nil,
        note: String? = nil,
        spendIntent: SpendIntent? = nil,
        originalAmountMinor: Int64? = nil,
        originalCurrencyCode: String? = nil,
        tagsJSON: String? = nil,
        actorID: UUID
    ) {
        self.ledgerID = ledgerID
        self.accountID = accountID
        self.categoryID = categoryID
        self.amountMinor = amountMinor
        self.reimbursableMinor = reimbursableMinor
        self.splits = splits
        self.occurredAtMs = occurredAtMs
        self.merchant = merchant
        self.note = note
        self.spendIntent = spendIntent
        self.originalAmountMinor = originalAmountMinor
        self.originalCurrencyCode = originalCurrencyCode
        self.tagsJSON = tagsJSON
        self.actorID = actorID
    }
}

public struct CreateIncomeInput: Sendable, Equatable {
    public let ledgerID: UUID
    public let accountID: UUID
    public let categoryID: UUID?
    public let amountMinor: Int64
    public let occurredAtMs: Int64
    public let merchant: String?
    public let note: String?
    public let originalAmountMinor: Int64?
    public let originalCurrencyCode: String?
    public let tagsJSON: String?
    public let actorID: UUID

    public init(
        ledgerID: UUID,
        accountID: UUID,
        categoryID: UUID? = nil,
        amountMinor: Int64,
        occurredAtMs: Int64,
        merchant: String? = nil,
        note: String? = nil,
        originalAmountMinor: Int64? = nil,
        originalCurrencyCode: String? = nil,
        tagsJSON: String? = nil,
        actorID: UUID
    ) {
        self.ledgerID = ledgerID
        self.accountID = accountID
        self.categoryID = categoryID
        self.amountMinor = amountMinor
        self.occurredAtMs = occurredAtMs
        self.merchant = merchant
        self.note = note
        self.originalAmountMinor = originalAmountMinor
        self.originalCurrencyCode = originalCurrencyCode
        self.tagsJSON = tagsJSON
        self.actorID = actorID
    }
}

public struct CreateTransferInput: Sendable, Equatable {
    public let ledgerID: UUID
    public let fromAccountID: UUID
    public let toAccountID: UUID
    public let amountMinor: Int64
    public let feeMinor: Int64
    public let occurredAtMs: Int64
    public let note: String?
    public let actorID: UUID

    public init(
        ledgerID: UUID,
        fromAccountID: UUID,
        toAccountID: UUID,
        amountMinor: Int64,
        feeMinor: Int64 = 0,
        occurredAtMs: Int64,
        note: String? = nil,
        actorID: UUID
    ) {
        self.ledgerID = ledgerID
        self.fromAccountID = fromAccountID
        self.toAccountID = toAccountID
        self.amountMinor = amountMinor
        self.feeMinor = feeMinor
        self.occurredAtMs = occurredAtMs
        self.note = note
        self.actorID = actorID
    }
}

public struct CreateRefundInput: Sendable, Equatable {
    public let parentTransactionID: UUID
    public let parentSplitID: UUID?
    public let accountID: UUID
    public let amountMinor: Int64
    public let reimbursableOffsetMinor: Int64?
    public let allowOverRefund: Bool
    public let occurredAtMs: Int64
    public let note: String?
    public let actorID: UUID

    public init(
        parentTransactionID: UUID,
        parentSplitID: UUID? = nil,
        accountID: UUID,
        amountMinor: Int64,
        reimbursableOffsetMinor: Int64? = nil,
        allowOverRefund: Bool = false,
        occurredAtMs: Int64,
        note: String? = nil,
        actorID: UUID
    ) {
        self.parentTransactionID = parentTransactionID
        self.parentSplitID = parentSplitID
        self.accountID = accountID
        self.amountMinor = amountMinor
        self.reimbursableOffsetMinor = reimbursableOffsetMinor
        self.allowOverRefund = allowOverRefund
        self.occurredAtMs = occurredAtMs
        self.note = note
        self.actorID = actorID
    }
}

public struct ReimbursementAllocationInput: Sendable, Equatable {
    public let expenseID: UUID
    public let settledMinor: Int64

    public init(expenseID: UUID, settledMinor: Int64) {
        self.expenseID = expenseID
        self.settledMinor = settledMinor
    }
}

public struct SettleReimbursementsInput: Sendable, Equatable {
    public let ledgerID: UUID
    public let accountID: UUID
    public let allocations: [ReimbursementAllocationInput]
    public let occurredAtMs: Int64
    public let note: String?
    public let actorID: UUID

    public init(
        ledgerID: UUID,
        accountID: UUID,
        allocations: [ReimbursementAllocationInput],
        occurredAtMs: Int64,
        note: String? = nil,
        actorID: UUID
    ) {
        self.ledgerID = ledgerID
        self.accountID = accountID
        self.allocations = allocations
        self.occurredAtMs = occurredAtMs
        self.note = note
        self.actorID = actorID
    }
}

public enum TagCodec {
    public static let maxTagsPerTransaction = 8

    public static func normalize(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(24))
    }

    public static func encode(_ tags: [String]) -> String? {
        var seen: Set<String> = []
        var normalized: [String] = []
        for raw in tags {
            guard let tag = normalize(raw) else { continue }
            let key = tag.lowercased()
            if seen.insert(key).inserted {
                normalized.append(tag)
                if normalized.count >= maxTagsPerTransaction { break }
            }
        }
        guard !normalized.isEmpty,
              let data = try? JSONEncoder().encode(normalized),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json
    }

    public static func decode(_ tagsJSON: String?) -> [String] {
        guard let tagsJSON, !tagsJSON.isEmpty,
              let data = tagsJSON.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return decoded
    }
}

public extension Transaction {
    var decodedTags: [String] {
        TagCodec.decode(tagsJSON)
    }
}

public struct UpdateTransactionInput: Sendable, Equatable {
    public let transactionID: UUID
    public let amountMinor: Int64
    public let feeMinor: Int64
    public let occurredAtMs: Int64
    public let accountID: UUID
    public let counterpartyAccountID: UUID?
    public let categoryID: UUID?
    public let merchant: String?
    public let note: String?
    public let spendIntent: SpendIntent?
    public let tagsJSON: String?
    public let originalAmountMinor: Int64?
    public let originalCurrencyCode: String?
    public let reimbursableMinor: Int64
    public let splits: [SplitInput]
    public let allowOverRefund: Bool
    public let actorID: UUID

    public init(
        transactionID: UUID,
        amountMinor: Int64,
        feeMinor: Int64 = 0,
        occurredAtMs: Int64,
        accountID: UUID,
        counterpartyAccountID: UUID? = nil,
        categoryID: UUID? = nil,
        merchant: String? = nil,
        note: String? = nil,
        spendIntent: SpendIntent? = nil,
        tagsJSON: String? = nil,
        originalAmountMinor: Int64? = nil,
        originalCurrencyCode: String? = nil,
        reimbursableMinor: Int64 = 0,
        splits: [SplitInput] = [],
        allowOverRefund: Bool = false,
        actorID: UUID
    ) {
        self.transactionID = transactionID
        self.amountMinor = amountMinor
        self.feeMinor = feeMinor
        self.occurredAtMs = occurredAtMs
        self.accountID = accountID
        self.counterpartyAccountID = counterpartyAccountID
        self.categoryID = categoryID
        self.merchant = merchant
        self.note = note
        self.spendIntent = spendIntent
        self.tagsJSON = tagsJSON
        self.originalAmountMinor = originalAmountMinor
        self.originalCurrencyCode = originalCurrencyCode
        self.reimbursableMinor = reimbursableMinor
        self.splits = splits
        self.allowOverRefund = allowOverRefund
        self.actorID = actorID
    }
}

public struct BatchDeleteResult: Sendable, Equatable {
    public let deletedCount: Int
    public let skippedCount: Int

    public init(deletedCount: Int, skippedCount: Int) {
        self.deletedCount = deletedCount
        self.skippedCount = skippedCount
    }
}

public struct TransactionSearchFilter: Sendable, Equatable {
    public let query: String?
    public let kind: TransactionKind?
    public let spendIntent: SpendIntent?
    public let tag: String?
    public let categoryID: UUID?
    public let accountID: UUID?
    public let fromMs: Int64?
    public let toMs: Int64?
    public let limit: Int

    public init(
        query: String? = nil,
        kind: TransactionKind? = nil,
        spendIntent: SpendIntent? = nil,
        tag: String? = nil,
        categoryID: UUID? = nil,
        accountID: UUID? = nil,
        fromMs: Int64? = nil,
        toMs: Int64? = nil,
        limit: Int = 200
    ) {
        self.query = query
        self.kind = kind
        self.spendIntent = spendIntent
        self.tag = tag
        self.categoryID = categoryID
        self.accountID = accountID
        self.fromMs = fromMs
        self.toMs = toMs
        self.limit = limit
    }
}
