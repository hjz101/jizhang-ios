import Foundation
import GRDB

public struct PendingInboxItem: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "pending_inbox_items"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var source: InboxSource
    public var kind: TransactionKind
    public var amountMinor: Int64
    public var currencyCode: String
    public var occurredAt: Int64
    public var accountID: UUID?
    public var counterpartyAccountID: UUID?
    public var categoryID: UUID?
    public var merchant: String?
    public var note: String?
    public var rawText: String
    public var confidence: Int
    public var status: PendingInboxStatus
    public var confirmedTransactionID: UUID?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        source: InboxSource,
        kind: TransactionKind,
        amountMinor: Int64,
        currencyCode: String = "CNY",
        occurredAt: Int64,
        accountID: UUID? = nil,
        counterpartyAccountID: UUID? = nil,
        categoryID: UUID? = nil,
        merchant: String? = nil,
        note: String? = nil,
        rawText: String,
        confidence: Int = 50,
        status: PendingInboxStatus = .pending,
        confirmedTransactionID: UUID? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.source = source
        self.kind = kind
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.occurredAt = occurredAt
        self.accountID = accountID
        self.counterpartyAccountID = counterpartyAccountID
        self.categoryID = categoryID
        self.merchant = merchant
        self.note = note
        self.rawText = rawText
        self.confidence = confidence
        self.status = status
        self.confirmedTransactionID = confirmedTransactionID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case source
        case kind
        case amountMinor = "amount_minor"
        case currencyCode = "currency_code"
        case occurredAt = "occurred_at"
        case accountID = "account_id"
        case counterpartyAccountID = "counterparty_account_id"
        case categoryID = "category_id"
        case merchant
        case note
        case rawText = "raw_text"
        case confidence
        case status
        case confirmedTransactionID = "confirmed_transaction_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public enum PendingInboxRepositoryError: Error, Sendable, Equatable {
    case invalidAmount
    case unsupportedDraftKind(TransactionKind)
    case ledgerNotFound(UUID)
    case itemNotFound(UUID)
    case itemNotPending(id: UUID, status: PendingInboxStatus)
    case accountNotFound(UUID)
    case categoryNotFound(UUID)
    case crossLedgerReference(expectedLedgerID: UUID, entityID: UUID)
    case receivableAccountNotAllowed(UUID)
    case missingCounterpartyAccount
    case missingRefundParent
}

/// Device-local automation inbox. Rows are intentionally never written to `sync_outbox`;
/// only confirmed `Transaction` rows sync via `TransactionRepository`.
public struct PendingInboxRepository: Sendable {
    private static let allowedKinds: Set<TransactionKind> = [.expense, .income, .transfer, .refund]

    private let database: DatabaseManager
    private let transactionRepository: TransactionRepository

    public init(database: DatabaseManager) {
        self.database = database
        self.transactionRepository = TransactionRepository(database: database)
    }

    @discardableResult
    public func enqueue(
        ledgerID: UUID,
        draft: ParsedAutomationDraft,
        matchedAccountID: UUID? = nil,
        matchedCategoryID: UUID? = nil,
        counterpartyAccountID: UUID? = nil
    ) throws -> PendingInboxItem {
        guard draft.amountMinor > 0 else {
            throw PendingInboxRepositoryError.invalidAmount
        }
        guard Self.allowedKinds.contains(draft.kind) else {
            throw PendingInboxRepositoryError.unsupportedDraftKind(draft.kind)
        }

        return try database.writer.write { db in
            try Self.ensureLedgerExists(in: db, ledgerID: ledgerID)

            var currencyCode = "CNY"
            if let matchedAccountID {
                let account = try Self.ensureActiveRegularAccount(in: db, ledgerID: ledgerID, accountID: matchedAccountID)
                currencyCode = account.currencyCode
            }
            if let counterpartyAccountID {
                _ = try Self.ensureActiveRegularAccount(in: db, ledgerID: ledgerID, accountID: counterpartyAccountID)
            }
            if let matchedCategoryID {
                try Self.ensureActiveCategory(in: db, ledgerID: ledgerID, categoryID: matchedCategoryID)
            }

            let nowMs = currentTimestampMs()
            let item = PendingInboxItem(
                ledgerID: ledgerID,
                source: draft.source,
                kind: draft.kind,
                amountMinor: draft.amountMinor,
                currencyCode: currencyCode,
                occurredAt: draft.occurredAtMs,
                accountID: matchedAccountID,
                counterpartyAccountID: counterpartyAccountID,
                categoryID: matchedCategoryID,
                merchant: draft.merchant,
                note: draft.note,
                rawText: draft.rawText,
                confidence: min(100, max(0, draft.confidence)),
                status: .pending,
                confirmedTransactionID: nil,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try item.insert(db)
            return item
        }
    }

    public func listPending(ledgerID: UUID) throws -> [PendingInboxItem] {
        try database.reader.read { db in
            try PendingInboxItem
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("status") == PendingInboxStatus.pending.rawValue
                )
                .order(Column("occurred_at").desc, Column("created_at").desc, Column("id").asc)
                .fetchAll(db)
        }
    }

    public func pendingCount(ledgerID: UUID) throws -> Int {
        try database.reader.read { db in
            try PendingInboxItem
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("status") == PendingInboxStatus.pending.rawValue
                )
                .fetchCount(db)
        }
    }

    @discardableResult
    public func confirmItem(
        id: UUID,
        accountID: UUID,
        categoryID: UUID?,
        counterpartyAccountID: UUID? = nil,
        refundParentID: UUID? = nil,
        overrideKind: TransactionKind? = nil,
        amountMinor: Int64? = nil,
        merchant: String? = nil,
        note: String? = nil,
        spendIntent: SpendIntent? = nil,
        occurredAtMs: Int64? = nil,
        actorID: UUID
    ) throws -> TransactionDetail {
        try database.writer.write { db in
            guard var item = try PendingInboxItem
                .filter(Column("id") == id.uuidString)
                .fetchOne(db) else {
                throw PendingInboxRepositoryError.itemNotFound(id)
            }
            guard item.status == .pending else {
                throw PendingInboxRepositoryError.itemNotPending(id: id, status: item.status)
            }

            let targetKind = overrideKind ?? item.kind
            let resolvedAmount = amountMinor ?? item.amountMinor
            let resolvedMerchant: String?
            if let merchant {
                let trimmed = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
                resolvedMerchant = trimmed.isEmpty ? nil : trimmed
            } else {
                resolvedMerchant = item.merchant
            }
            let resolvedNote: String?
            if let note {
                let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
                resolvedNote = trimmed.isEmpty ? nil : trimmed
            } else {
                resolvedNote = item.note
            }
            let resolvedOccurredAt = occurredAtMs ?? item.occurredAt

            let detail: TransactionDetail
            switch targetKind {
            case .expense:
                detail = try transactionRepository.createExpense(
                    in: db,
                    CreateExpenseInput(
                        ledgerID: item.ledgerID,
                        accountID: accountID,
                        categoryID: categoryID,
                        amountMinor: resolvedAmount,
                        occurredAtMs: resolvedOccurredAt,
                        merchant: resolvedMerchant,
                        note: resolvedNote,
                        spendIntent: spendIntent,
                        actorID: actorID
                    )
                )
            case .income:
                let tx = try transactionRepository.createIncome(
                    in: db,
                    CreateIncomeInput(
                        ledgerID: item.ledgerID,
                        accountID: accountID,
                        categoryID: categoryID,
                        amountMinor: resolvedAmount,
                        occurredAtMs: resolvedOccurredAt,
                        merchant: resolvedMerchant,
                        note: resolvedNote,
                        actorID: actorID
                    )
                )
                detail = TransactionDetail(transaction: tx)
            case .transfer:
                guard let resolvedCounterparty = counterpartyAccountID ?? item.counterpartyAccountID else {
                    throw PendingInboxRepositoryError.missingCounterpartyAccount
                }
                let tx = try transactionRepository.createTransfer(
                    in: db,
                    CreateTransferInput(
                        ledgerID: item.ledgerID,
                        fromAccountID: accountID,
                        toAccountID: resolvedCounterparty,
                        amountMinor: resolvedAmount,
                        occurredAtMs: resolvedOccurredAt,
                        note: resolvedNote,
                        actorID: actorID
                    )
                )
                detail = TransactionDetail(transaction: tx)
            case .refund:
                guard let refundParentID else {
                    throw PendingInboxRepositoryError.missingRefundParent
                }
                if let parent = try Transaction
                    .filter(Column("id") == refundParentID.uuidString)
                    .fetchOne(db),
                   parent.ledgerID != item.ledgerID {
                    throw PendingInboxRepositoryError.crossLedgerReference(
                        expectedLedgerID: item.ledgerID,
                        entityID: refundParentID
                    )
                }
                let tx = try transactionRepository.createRefund(
                    in: db,
                    CreateRefundInput(
                        parentTransactionID: refundParentID,
                        accountID: accountID,
                        amountMinor: resolvedAmount,
                        occurredAtMs: resolvedOccurredAt,
                        note: resolvedNote,
                        actorID: actorID
                    )
                )
                detail = TransactionDetail(transaction: tx)
            case .reimbursementSettlement, .salaryCredit, .balanceAdjustment:
                throw PendingInboxRepositoryError.unsupportedDraftKind(targetKind)
            }

            item.kind = detail.transaction.kind
            item.amountMinor = detail.transaction.amountMinor
            item.currencyCode = detail.transaction.currencyCode
            item.occurredAt = detail.transaction.occurredAt
            item.accountID = detail.transaction.accountID
            item.counterpartyAccountID = detail.transaction.counterpartyAccountID
            item.categoryID = detail.transaction.categoryID
            item.merchant = resolvedMerchant
            item.note = resolvedNote
            item.status = .confirmed
            item.confirmedTransactionID = detail.transaction.id
            item.updatedAt = currentTimestampMs()
            try item.update(db)

            return detail
        }
    }

    public func dismissItem(id: UUID) throws {
        try database.writer.write { db in
            guard var item = try PendingInboxItem
                .filter(Column("id") == id.uuidString)
                .fetchOne(db) else {
                throw PendingInboxRepositoryError.itemNotFound(id)
            }
            guard item.status == .pending else {
                throw PendingInboxRepositoryError.itemNotPending(id: id, status: item.status)
            }
            item.status = .dismissed
            item.updatedAt = currentTimestampMs()
            try item.update(db)
        }
    }

    // MARK: - Helpers

    private static func ensureLedgerExists(in db: Database, ledgerID: UUID) throws {
        let exists = try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM ledgers WHERE id = ? AND deleted_at IS NULL)",
            arguments: [ledgerID.uuidString]
        ) ?? false
        guard exists else {
            throw PendingInboxRepositoryError.ledgerNotFound(ledgerID)
        }
    }

    private static func ensureActiveRegularAccount(
        in db: Database,
        ledgerID: UUID,
        accountID: UUID
    ) throws -> Account {
        guard let account = try Account
            .filter(
                Column("id") == accountID.uuidString
                    && Column("deleted_at") == nil
                    && Column("is_archived") == 0
            )
            .fetchOne(db) else {
            throw PendingInboxRepositoryError.accountNotFound(accountID)
        }
        guard account.ledgerID == ledgerID else {
            throw PendingInboxRepositoryError.crossLedgerReference(
                expectedLedgerID: ledgerID,
                entityID: accountID
            )
        }
        guard account.type != .receivable else {
            throw PendingInboxRepositoryError.receivableAccountNotAllowed(accountID)
        }
        return account
    }

    private static func ensureActiveCategory(
        in db: Database,
        ledgerID: UUID,
        categoryID: UUID
    ) throws {
        guard let category = try LedgerCore.Category
            .filter(Column("id") == categoryID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw PendingInboxRepositoryError.categoryNotFound(categoryID)
        }
        guard category.ledgerID == ledgerID else {
            throw PendingInboxRepositoryError.crossLedgerReference(
                expectedLedgerID: ledgerID,
                entityID: categoryID
            )
        }
    }
}
