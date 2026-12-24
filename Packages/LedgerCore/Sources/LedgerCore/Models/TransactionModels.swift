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
    public var occurredAt: Int64
    public var accountID: UUID
    public var counterpartyAccountID: UUID?
    public var categoryID: UUID?
    public var merchant: String?
    public var note: String?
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
        occurredAt: Int64,
        accountID: UUID,
        counterpartyAccountID: UUID? = nil,
        categoryID: UUID? = nil,
        merchant: String? = nil,
        note: String? = nil,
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
        self.occurredAt = occurredAt
        self.accountID = accountID
        self.counterpartyAccountID = counterpartyAccountID
        self.categoryID = categoryID
        self.merchant = merchant
        self.note = note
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
        case occurredAt = "occurred_at"
        case accountID = "account_id"
        case counterpartyAccountID = "counterparty_account_id"
        case categoryID = "category_id"
        case merchant
        case note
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
