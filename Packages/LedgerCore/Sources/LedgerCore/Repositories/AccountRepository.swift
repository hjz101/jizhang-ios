import Foundation
import GRDB

public enum AccountRepositoryError: Error, Sendable, Equatable {
    case invalidName
    case invalidCurrencyCode
    case invalidBillingCycle
    case invalidCreditLimit
    case cannotCreateSystemReceivableAccount
    case cannotModifyReceivableAccount
    case cannotAdjustReceivableAccount
    case ledgerNotFound(UUID)
    case accountNotFound(UUID)
    case crossLedgerAccountReference(accountID: UUID, expectedLedgerID: UUID)
    case balanceOverflow
}

public struct AccountRepository: Sendable {
    private let database: DatabaseManager

    /// Shared event-sourced posting CTE (spec §5.2–§5.3).
    /// Expects named parameters `:ledgerID` (String) and `:asOfMs` (Int64?).
    static let accountBalanceDeltasCTE = """
        WITH ledger_deltas AS (
            SELECT t.account_id AS account_id,
                   CASE t.kind
                       WHEN 'expense' THEN -t.amount_minor
                       WHEN 'income' THEN t.amount_minor
                       WHEN 'salary_credit' THEN t.amount_minor
                       WHEN 'refund' THEN t.amount_minor
                       WHEN 'transfer' THEN -(t.amount_minor + t.fee_minor)
                       WHEN 'reimbursement_settlement' THEN t.amount_minor
                       WHEN 'balance_adjustment' THEN COALESCE(t.signed_delta_minor, 0)
                       ELSE 0
                   END AS delta_minor
            FROM transactions t
            WHERE t.ledger_id = :ledgerID
              AND t.deleted_at IS NULL
              AND (:asOfMs IS NULL OR t.occurred_at <= :asOfMs)

            UNION ALL

            SELECT t.counterparty_account_id AS account_id,
                   t.amount_minor AS delta_minor
            FROM transactions t
            WHERE t.ledger_id = :ledgerID
              AND t.deleted_at IS NULL
              AND t.kind = 'transfer'
              AND t.counterparty_account_id IS NOT NULL
              AND (:asOfMs IS NULL OR t.occurred_at <= :asOfMs)

            UNION ALL

            SELECT r.id AS account_id,
                   CASE t.kind
                       WHEN 'expense' THEN t.reimbursable_minor
                       WHEN 'refund' THEN -t.refund_reimbursable_offset_minor
                       WHEN 'reimbursement_settlement' THEN -t.amount_minor
                       ELSE 0
                   END AS delta_minor
            FROM transactions t
            JOIN accounts r
              ON r.ledger_id = t.ledger_id
             AND r.account_type = 'receivable'
             AND r.deleted_at IS NULL
            WHERE t.ledger_id = :ledgerID
              AND t.deleted_at IS NULL
              AND t.kind IN ('expense', 'refund', 'reimbursement_settlement')
              AND (:asOfMs IS NULL OR t.occurred_at <= :asOfMs)

            UNION ALL

            SELECT r.id AS account_id,
                   -t.written_off_minor AS delta_minor
            FROM transactions t
            JOIN accounts r
              ON r.ledger_id = t.ledger_id
             AND r.account_type = 'receivable'
             AND r.deleted_at IS NULL
            WHERE t.ledger_id = :ledgerID
              AND t.deleted_at IS NULL
              AND t.kind = 'expense'
              AND t.written_off_minor > 0
              AND t.written_off_at IS NOT NULL
              AND (:asOfMs IS NULL OR t.written_off_at <= :asOfMs)
        ),
        account_delta_totals AS (
            SELECT account_id, SUM(delta_minor) AS delta_minor
            FROM ledger_deltas
            GROUP BY account_id
        )
        """

    public init(database: DatabaseManager) {
        self.database = database
    }

    public func createAccount(_ input: CreateAccountInput) throws -> Account {
        let trimmedName = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw AccountRepositoryError.invalidName
        }
        guard input.type != .receivable else {
            throw AccountRepositoryError.cannotCreateSystemReceivableAccount
        }
        guard let normalizedCurrency = normalizeCurrencyCode(input.currencyCode) else {
            throw AccountRepositoryError.invalidCurrencyCode
        }
        try Self.validateBillingCycle(
            accountType: input.type,
            creditLimitMinor: input.creditLimitMinor,
            statementDay: input.statementDay,
            repaymentRuleType: input.repaymentRuleType,
            repaymentDayValue: input.repaymentDayValue
        )

        return try database.writer.write { db in
            let ledgerExists = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM ledgers WHERE id = ? AND deleted_at IS NULL)",
                arguments: [input.ledgerID.uuidString]
            ) ?? false
            guard ledgerExists else {
                throw AccountRepositoryError.ledgerNotFound(input.ledgerID)
            }

            let nowMs = currentTimestampMs()
            let account = Account(
                ledgerID: input.ledgerID,
                name: trimmedName,
                type: input.type,
                currencyCode: normalizedCurrency,
                initialBalanceMinor: input.initialBalanceMinor,
                includeInNetWorth: input.includeInNetWorth,
                creditLimitMinor: input.creditLimitMinor,
                statementDay: input.statementDay,
                repaymentRuleType: input.repaymentRuleType,
                repaymentDayValue: input.repaymentDayValue,
                icon: input.icon,
                colorToken: input.colorToken,
                isSystem: false,
                isArchived: false,
                sortOrder: input.sortOrder,
                createdBy: input.actorID,
                updatedBy: input.actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try account.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .account,
                entityID: account.id,
                ledgerID: input.ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(account),
                nowMs: nowMs
            )
            return account
        }
    }

    public func updateAccount(_ input: UpdateAccountInput) throws -> Account {
        let trimmedName = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw AccountRepositoryError.invalidName
        }

        return try database.writer.write { db in
            guard var account = try Account
                .filter(Column("id") == input.accountID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw AccountRepositoryError.accountNotFound(input.accountID)
            }
            guard account.type != .receivable else {
                throw AccountRepositoryError.cannotModifyReceivableAccount
            }
            try Self.validateBillingCycle(
                accountType: account.type,
                creditLimitMinor: input.creditLimitMinor,
                statementDay: input.statementDay,
                repaymentRuleType: input.repaymentRuleType,
                repaymentDayValue: input.repaymentDayValue
            )

            let nowMs = currentTimestampMs()
            account.name = trimmedName
            account.icon = input.icon
            account.colorToken = input.colorToken
            account.includeInNetWorth = input.includeInNetWorth
            account.creditLimitMinor = input.creditLimitMinor
            account.statementDay = input.statementDay
            account.repaymentRuleType = input.repaymentRuleType
            account.repaymentDayValue = input.repaymentDayValue
            account.updatedBy = input.actorID
            account.updatedAt = nowMs
            account.syncVersion += 1
            try account.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .account,
                entityID: account.id,
                ledgerID: account.ledgerID,
                operation: .update,
                payloadJSON: encodeSyncPayload(account),
                nowMs: nowMs
            )
            return account
        }
    }

    public func setAccountArchived(id: UUID, isArchived: Bool, actorID: UUID) throws -> Account {
        try database.writer.write { db in
            guard var account = try Account
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw AccountRepositoryError.accountNotFound(id)
            }
            guard account.type != .receivable else {
                throw AccountRepositoryError.cannotModifyReceivableAccount
            }

            let nowMs = currentTimestampMs()
            account.isArchived = isArchived
            account.updatedBy = actorID
            account.updatedAt = nowMs
            account.syncVersion += 1
            try account.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .account,
                entityID: account.id,
                ledgerID: account.ledgerID,
                operation: .update,
                payloadJSON: encodeSyncPayload(account),
                nowMs: nowMs
            )
            return account
        }
    }

    private static func validateBillingCycle(
        accountType: AccountType,
        creditLimitMinor: Int64?,
        statementDay: Int?,
        repaymentRuleType: RepaymentRuleType?,
        repaymentDayValue: Int?
    ) throws {
        if let creditLimitMinor, creditLimitMinor < 0 {
            throw AccountRepositoryError.invalidCreditLimit
        }
        let hasBillingFields = creditLimitMinor != nil
            || statementDay != nil
            || repaymentRuleType != nil
            || repaymentDayValue != nil
        if accountType != .creditCard {
            guard !hasBillingFields else {
                throw AccountRepositoryError.invalidBillingCycle
            }
            return
        }
        if let statementDay, !(1...28).contains(statementDay) {
            throw AccountRepositoryError.invalidBillingCycle
        }
        if let repaymentDay = repaymentDayValue {
            let valid = switch repaymentRuleType {
            case .fixedDay: (1...28).contains(repaymentDay)
            case .daysAfterStatement, nil: repaymentDay >= 1
            }
            guard valid else {
                throw AccountRepositoryError.invalidBillingCycle
            }
        }
    }

    public static func balanceMinor(in db: Database, accountID: UUID, asOfMs: Int64? = nil) throws -> Int64 {
        guard let ledgerIDString = try String.fetchOne(
            db,
            sql: "SELECT ledger_id FROM accounts WHERE id = ? AND deleted_at IS NULL",
            arguments: [accountID.uuidString]
        ) else {
            throw AccountRepositoryError.accountNotFound(accountID)
        }

        let sql = """
            \(accountBalanceDeltasCTE)
            SELECT a.initial_balance_minor + COALESCE(d.delta_minor, 0) AS balance_minor
            FROM accounts a
            LEFT JOIN account_delta_totals d ON d.account_id = a.id
            WHERE a.id = :accountID
              AND a.deleted_at IS NULL
            """
        guard let balance = try Int64.fetchOne(
            db,
            sql: sql,
            arguments: [
                "ledgerID": ledgerIDString,
                "asOfMs": asOfMs,
                "accountID": accountID.uuidString
            ]
        ) else {
            throw AccountRepositoryError.accountNotFound(accountID)
        }
        return balance
    }

    public static func listAccountBalances(
        in db: Database,
        ledgerID: UUID,
        asOfMs: Int64? = nil,
        includeArchived: Bool = false
    ) throws -> [AccountBalanceSnapshot] {
        let sql = """
            \(accountBalanceDeltasCTE)
            SELECT a.*, a.initial_balance_minor + COALESCE(d.delta_minor, 0) AS balance_minor
            FROM accounts a
            LEFT JOIN account_delta_totals d ON d.account_id = a.id
            WHERE a.ledger_id = :ledgerID
              AND a.deleted_at IS NULL
              AND (:includeArchived = 1 OR a.is_archived = 0)
            ORDER BY a.sort_order ASC, a.created_at ASC, a.id ASC
            """
        let rows = try Row.fetchAll(
            db,
            sql: sql,
            arguments: [
                "ledgerID": ledgerID.uuidString,
                "asOfMs": asOfMs,
                "includeArchived": includeArchived ? 1 : 0
            ]
        )
        return try rows.map { row in
            AccountBalanceSnapshot(
                account: try Account(row: row),
                balanceMinor: row["balance_minor"]
            )
        }
    }

    public func listAccountBalances(
        ledgerID: UUID,
        asOfMs: Int64? = nil,
        includeArchived: Bool = false
    ) throws -> [AccountBalanceSnapshot] {
        try database.reader.read { db in
            try Self.listAccountBalances(
                in: db,
                ledgerID: ledgerID,
                asOfMs: asOfMs,
                includeArchived: includeArchived
            )
        }
    }

    public func netWorth(ledgerID: UUID, asOfMs: Int64? = nil) throws -> NetWorthSummary {
        // Include archived accounts so archiving a non-zero account does not silently drop its balance.
        let snapshots = try listAccountBalances(ledgerID: ledgerID, asOfMs: asOfMs, includeArchived: true)
        var totalAssetsMinor: Int64 = 0
        var totalLiabilitiesMinor: Int64 = 0
        var netWorthMinor: Int64 = 0
        var pendingReceivableMinor: Int64 = 0

        for snapshot in snapshots {
            if snapshot.account.type == .receivable {
                pendingReceivableMinor += snapshot.balanceMinor
            }
            guard snapshot.account.includeInNetWorth else { continue }
            netWorthMinor += snapshot.balanceMinor
            if snapshot.balanceMinor >= 0 {
                totalAssetsMinor += snapshot.balanceMinor
            } else {
                totalLiabilitiesMinor += -snapshot.balanceMinor
            }
        }

        return NetWorthSummary(
            totalAssetsMinor: totalAssetsMinor,
            totalLiabilitiesMinor: totalLiabilitiesMinor,
            netWorthMinor: netWorthMinor,
            pendingReceivableMinor: pendingReceivableMinor
        )
    }

    /// Computes delta against balance as of `occurredAtMs`, appends a `balance_adjustment`
    /// transaction and outbox entry atomically, and returns `signedDeltaMinor`.
    public func recordBalanceAdjustment(
        ledgerID: UUID,
        accountID: UUID,
        targetBalanceMinor: Int64,
        subtype: AdjustmentSubtype,
        occurredAtMs: Int64,
        note: String?,
        actorID: UUID
    ) throws -> Int64 {
        try database.writer.write { db in
            guard let account = try Account
                .filter(Column("id") == accountID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw AccountRepositoryError.accountNotFound(accountID)
            }
            guard account.ledgerID == ledgerID else {
                throw AccountRepositoryError.crossLedgerAccountReference(
                    accountID: accountID,
                    expectedLedgerID: ledgerID
                )
            }
            guard account.type != .receivable else {
                throw AccountRepositoryError.cannotAdjustReceivableAccount
            }

            let currentBalance = try Self.balanceMinor(in: db, accountID: accountID, asOfMs: occurredAtMs)
            let (signedDelta, overflow) = targetBalanceMinor.subtractingReportingOverflow(currentBalance)
            guard !overflow, signedDelta != Int64.min else {
                throw AccountRepositoryError.balanceOverflow
            }

            let nowMs = currentTimestampMs()
            let adjustment = Transaction(
                ledgerID: ledgerID,
                kind: .balanceAdjustment,
                amountMinor: Int64(signedDelta.magnitude),
                signedDeltaMinor: signedDelta,
                adjustmentSubtype: subtype,
                feeMinor: 0,
                currencyCode: account.currencyCode,
                occurredAt: occurredAtMs,
                accountID: accountID,
                note: note,
                createdBy: actorID,
                updatedBy: actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try adjustment.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .transaction,
                entityID: adjustment.id,
                ledgerID: ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(adjustment),
                nowMs: nowMs
            )
            return signedDelta
        }
    }
}
