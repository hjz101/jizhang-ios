import Foundation
import GRDB

public struct BootstrapContext: Sendable, Equatable {
    public let ledgerID: UUID
    public let userID: UUID
    public let receivableAccountID: UUID

    public init(ledgerID: UUID, userID: UUID, receivableAccountID: UUID) {
        self.ledgerID = ledgerID
        self.userID = userID
        self.receivableAccountID = receivableAccountID
    }
}

public enum DatabaseManagerError: Error, Sendable, Equatable {
    case missingReceivableAccount(ledgerID: UUID)
    case invalidStoredUUID(String)
}

public final class DatabaseManager: Sendable {
    public let writer: any DatabaseWriter
    public let databaseURL: URL?

    public var reader: any DatabaseReader { writer }

    private static let maxPreMigrationSnapshots = 5
    private static let preMigrationPrefix = "pre-migration-"

    private init(writer: any DatabaseWriter, databaseURL: URL? = nil) {
        self.writer = writer
        self.databaseURL = databaseURL
    }

    public init(path: String, backupsDirectory: URL?) throws {
        let dbURL = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: dbURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let existedBefore = FileManager.default.fileExists(atPath: path)

        var config = Configuration()
        config.foreignKeysEnabled = true
        config.busyMode = .timeout(5.0)
        let pool = try DatabasePool(path: path, configuration: config)
        let migrator = Self.makeMigrator()

        // Check existence rather than pre-open file size: SQLite leaves a freshly created
        // rollback-mode DB at 0 bytes until its first write or WAL switch.
        if existedBefore, let backupsDirectory {
            let hasCompleted = try pool.read { db in
                try migrator.hasCompletedMigrations(db)
            }
            if !hasCompleted {
                try Self.createPreMigrationSnapshot(from: pool, in: backupsDirectory)
            }
        }

        try migrator.migrate(pool)
        self.writer = pool
        self.databaseURL = dbURL
    }

    public static func inMemory() throws -> DatabaseManager {
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.busyMode = .timeout(5.0)
        let queue = try DatabaseQueue(configuration: config)
        try makeMigrator().migrate(queue)
        return DatabaseManager(writer: queue)
    }

    /// Creates a consistent online SQLite backup (safe in WAL mode) at `destinationURL`.
    public func backupSQLite(to destinationURL: URL) throws {
        try Self.backup(writer, to: destinationURL)
    }

    /// Idempotently creates the default personal ledger, owner member, receivable account,
    /// and built-in Chinese categories. Returns the existing personal ledger context if present.
    public func bootstrapDefaultPersonalLedger(localUserID: UUID) throws -> BootstrapContext {
        try writer.write { db in
            if let existing = try Row.fetchOne(
                db,
                sql: """
                SELECT id, owner_id FROM ledgers
                WHERE kind = 'personal' AND deleted_at IS NULL
                ORDER BY created_at ASC
                LIMIT 1
                """
            ) {
                let ledgerIDStr: String = existing["id"]
                let ownerIDStr: String = existing["owner_id"]
                guard let ledgerID = UUID(uuidString: ledgerIDStr) else {
                    throw DatabaseManagerError.invalidStoredUUID(ledgerIDStr)
                }
                guard let ownerID = UUID(uuidString: ownerIDStr) else {
                    throw DatabaseManagerError.invalidStoredUUID(ownerIDStr)
                }
                guard let receivableStr = try String.fetchOne(
                    db,
                    sql: """
                    SELECT id FROM accounts
                    WHERE ledger_id = ? AND account_type = 'receivable' AND deleted_at IS NULL
                    LIMIT 1
                    """,
                    arguments: [ledgerIDStr]
                ) else {
                    throw DatabaseManagerError.missingReceivableAccount(ledgerID: ledgerID)
                }
                guard let receivableID = UUID(uuidString: receivableStr) else {
                    throw DatabaseManagerError.invalidStoredUUID(receivableStr)
                }
                return BootstrapContext(
                    ledgerID: ledgerID,
                    userID: ownerID,
                    receivableAccountID: receivableID
                )
            }

            let nowMs = currentTimestampMs()
            let ledger = Ledger(
                name: "个人账本",
                icon: "book.closed.fill",
                currencyCode: "CNY",
                kind: .personal,
                ownerID: localUserID,
                createdBy: localUserID,
                updatedBy: localUserID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try ledger.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .ledger,
                entityID: ledger.id,
                ledgerID: ledger.id,
                operation: .insert,
                payloadJSON: encodeSyncPayload(ledger),
                nowMs: nowMs
            )

            let member = LedgerMember(
                ledgerID: ledger.id,
                memberID: localUserID,
                displayName: "我",
                role: .owner,
                joinedAt: nowMs,
                createdBy: localUserID,
                updatedBy: localUserID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try member.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .ledgerMember,
                entityID: member.id,
                ledgerID: ledger.id,
                operation: .insert,
                payloadJSON: encodeSyncPayload(member),
                nowMs: nowMs
            )

            let receivable = Account(
                ledgerID: ledger.id,
                name: "待报销/应收",
                type: .receivable,
                currencyCode: "CNY",
                initialBalanceMinor: 0,
                includeInNetWorth: true,
                icon: "arrow.trianglehead.2.clockwise.rotate.90",
                isSystem: true,
                isArchived: false,
                sortOrder: 999,
                createdBy: localUserID,
                updatedBy: localUserID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try receivable.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .account,
                entityID: receivable.id,
                ledgerID: ledger.id,
                operation: .insert,
                payloadJSON: encodeSyncPayload(receivable),
                nowMs: nowMs
            )

            try Self.seedDefaultCategories(
                in: db,
                ledgerID: ledger.id,
                actorID: localUserID,
                nowMs: nowMs
            )

            return BootstrapContext(
                ledgerID: ledger.id,
                userID: localUserID,
                receivableAccountID: receivable.id
            )
        }
    }

    // MARK: - Snapshots & Backup

    private static func createPreMigrationSnapshot(
        from writer: any DatabaseWriter,
        in backupsDirectory: URL
    ) throws {
        try FileManager.default.createDirectory(
            at: backupsDirectory,
            withIntermediateDirectories: true
        )
        let timestamp = snapshotTimestampString(Date())
        let shortID = String(UUID().uuidString.prefix(8))
        let snapshotURL = backupsDirectory.appendingPathComponent(
            "\(preMigrationPrefix)\(timestamp)-\(shortID).sqlite"
        )
        try backup(writer, to: snapshotURL)
        try prunePreMigrationSnapshots(in: backupsDirectory, keepNewest: maxPreMigrationSnapshots)
    }

    static func backup(_ writer: any DatabaseWriter, to destinationURL: URL) throws {
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempURL = parentDir.appendingPathComponent(".\(UUID().uuidString).tmp.sqlite")
        defer {
            try? fm.removeItem(at: tempURL)
            try? removeSQLiteSidecars(for: tempURL, fileManager: fm)
        }

        let destQueue = try DatabaseQueue(path: tempURL.path)
        try writer.backup(to: destQueue)
        // Clear WAL header flag copied from DatabasePool so standalone backups open cleanly with readonly=true and no -shm sidecar.
        try destQueue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA journal_mode = DELETE")
        }
        try destQueue.close()

        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: destinationURL)
        }
        // Clear any stale WAL/SHM/journal sidecars from a previously opened DB at destinationURL.
        try removeSQLiteSidecars(for: destinationURL, fileManager: fm)
    }

    static func removeSQLiteSidecars(for databaseURL: URL, fileManager: FileManager) throws {
        for suffix in ["-wal", "-shm", "-journal"] {
            let sidecarPath = databaseURL.path + suffix
            guard fileManager.fileExists(atPath: sidecarPath) else { continue }
            try fileManager.removeItem(atPath: sidecarPath)
        }
    }

    private static func prunePreMigrationSnapshots(in directory: URL, keepNewest: Int) throws {
        let fm = FileManager.default
        let urls = try fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ).filter { url in
            let name = url.lastPathComponent
            return name.hasPrefix(preMigrationPrefix) && name.hasSuffix(".sqlite")
        }

        guard urls.count > keepNewest else { return }

        let sorted = urls.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.lastPathComponent > rhs.lastPathComponent
        }

        for oldURL in sorted.dropFirst(keepNewest) {
            try fm.removeItem(at: oldURL)
        }
    }

    private static func snapshotTimestampString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
        return formatter.string(from: date)
    }

    // MARK: - Default Category Seeds

    private struct CategorySeed: Sendable {
        let name: String
        let icon: String
        let colorToken: String
        let direction: CategoryDirection
    }

    static func seedDefaultCategories(
        in db: Database,
        ledgerID: UUID,
        actorID: UUID,
        nowMs: Int64
    ) throws {
        for (index, seed) in defaultCategories.enumerated() {
            let category = Category(
                ledgerID: ledgerID,
                parentID: nil,
                name: seed.name,
                icon: seed.icon,
                colorToken: seed.colorToken,
                direction: seed.direction,
                sortOrder: index,
                isSystem: true,
                createdBy: actorID,
                updatedBy: actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try category.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .category,
                entityID: category.id,
                ledgerID: ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(category),
                nowMs: nowMs
            )
        }
    }

    private static let defaultCategories: [CategorySeed] = [
        .init(name: "餐饮", icon: "fork.knife", colorToken: "orange", direction: .expense),
        .init(name: "交通", icon: "car.fill", colorToken: "blue", direction: .expense),
        .init(name: "购物", icon: "bag.fill", colorToken: "pink", direction: .expense),
        .init(name: "日用", icon: "cart.fill", colorToken: "teal", direction: .expense),
        .init(name: "住房", icon: "house.fill", colorToken: "indigo", direction: .expense),
        .init(name: "医疗", icon: "cross.case.fill", colorToken: "red", direction: .expense),
        .init(name: "娱乐", icon: "gamecontroller.fill", colorToken: "purple", direction: .expense),
        .init(name: "人情", icon: "gift.fill", colorToken: "rose", direction: .expense),
        .init(name: "手续费", icon: "percent", colorToken: "gray", direction: .expense),
        .init(name: "其他", icon: "ellipsis.circle.fill", colorToken: "slate", direction: .expense),
        .init(name: "工资", icon: "banknote.fill", colorToken: "green", direction: .income),
        .init(name: "奖金", icon: "star.fill", colorToken: "yellow", direction: .income),
        .init(name: "其他", icon: "ellipsis.circle.fill", colorToken: "slate", direction: .income)
    ]

    // MARK: - Schema Migrations

    static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_initial_schema") { db in
            try db.execute(sql: """
                CREATE TABLE ledgers (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    icon TEXT NOT NULL,
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    kind TEXT NOT NULL CHECK (kind IN ('personal', 'shared_reserved')),
                    owner_id TEXT NOT NULL,
                    created_by TEXT NOT NULL,
                    updated_by TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL,
                    sync_version INTEGER NOT NULL DEFAULT 0
                );

                CREATE TABLE ledger_members (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    member_id TEXT NOT NULL,
                    display_name TEXT NOT NULL,
                    role TEXT NOT NULL CHECK (role IN ('owner', 'editor', 'viewer')),
                    joined_at INTEGER NOT NULL,
                    created_by TEXT NOT NULL,
                    updated_by TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL,
                    sync_version INTEGER NOT NULL DEFAULT 0
                );

                CREATE UNIQUE INDEX idx_ledger_members_unique_active
                    ON ledger_members(ledger_id, member_id)
                    WHERE deleted_at IS NULL;

                CREATE TABLE accounts (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    name TEXT NOT NULL,
                    account_type TEXT NOT NULL CHECK (account_type IN (
                        'cash', 'debit_card', 'digital_wallet', 'credit_card',
                        'housing_fund', 'receivable', 'investment_manual'
                    )),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    initial_balance_minor INTEGER NOT NULL DEFAULT 0,
                    include_in_net_worth INTEGER NOT NULL DEFAULT 1 CHECK (include_in_net_worth IN (0, 1)),
                    credit_limit_minor INTEGER NULL,
                    statement_day INTEGER NULL CHECK (statement_day IS NULL OR (statement_day BETWEEN 1 AND 28)),
                    repayment_rule_type TEXT NULL CHECK (
                        repayment_rule_type IS NULL
                        OR repayment_rule_type IN ('fixed_day', 'days_after_statement')
                    ),
                    repayment_day_value INTEGER NULL CHECK (
                        repayment_day_value IS NULL
                        OR (repayment_rule_type = 'fixed_day' AND repayment_day_value BETWEEN 1 AND 28)
                        OR (repayment_rule_type = 'days_after_statement' AND repayment_day_value >= 1)
                        OR (repayment_rule_type IS NULL AND repayment_day_value >= 1)
                    ),
                    icon TEXT NOT NULL DEFAULT 'creditcard',
                    color_token TEXT NULL,
                    is_system INTEGER NOT NULL DEFAULT 0 CHECK (is_system IN (0, 1)),
                    is_archived INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0, 1)),
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    created_by TEXT NOT NULL,
                    updated_by TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL,
                    sync_version INTEGER NOT NULL DEFAULT 0
                );

                CREATE UNIQUE INDEX idx_accounts_receivable_per_ledger
                    ON accounts(ledger_id, account_type)
                    WHERE account_type = 'receivable' AND deleted_at IS NULL;

                CREATE INDEX idx_accounts_ledger_sort
                    ON accounts(ledger_id, sort_order)
                    WHERE deleted_at IS NULL;

                CREATE TABLE categories (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    parent_id TEXT NULL REFERENCES categories(id),
                    name TEXT NOT NULL,
                    icon TEXT NOT NULL,
                    color_token TEXT NOT NULL,
                    direction TEXT NOT NULL CHECK (direction IN ('expense', 'income')),
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    is_system INTEGER NOT NULL DEFAULT 0 CHECK (is_system IN (0, 1)),
                    created_by TEXT NOT NULL,
                    updated_by TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL,
                    sync_version INTEGER NOT NULL DEFAULT 0
                );

                CREATE INDEX idx_categories_ledger_direction
                    ON categories(ledger_id, direction, sort_order)
                    WHERE deleted_at IS NULL;

                CREATE TABLE transactions (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    kind TEXT NOT NULL CHECK (kind IN (
                        'expense', 'income', 'transfer', 'refund',
                        'reimbursement_settlement', 'salary_credit', 'balance_adjustment'
                    )),
                    amount_minor INTEGER NOT NULL DEFAULT 0 CHECK (amount_minor >= 0),
                    signed_delta_minor INTEGER NULL,
                    adjustment_subtype TEXT NULL CHECK (
                        adjustment_subtype IS NULL
                        OR adjustment_subtype IN ('calibration', 'valuation_change')
                    ),
                    fee_minor INTEGER NOT NULL DEFAULT 0 CHECK (fee_minor >= 0),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    occurred_at INTEGER NOT NULL,
                    account_id TEXT NOT NULL REFERENCES accounts(id),
                    counterparty_account_id TEXT NULL REFERENCES accounts(id),
                    category_id TEXT NULL REFERENCES categories(id),
                    merchant TEXT NULL,
                    note TEXT NULL,
                    tags_json TEXT NULL,
                    parent_transaction_id TEXT NULL REFERENCES transactions(id),
                    parent_split_id TEXT NULL REFERENCES transaction_splits(id),
                    refund_reimbursable_offset_minor INTEGER NOT NULL DEFAULT 0 CHECK (refund_reimbursable_offset_minor >= 0),
                    reimbursable_minor INTEGER NOT NULL DEFAULT 0 CHECK (reimbursable_minor >= 0),
                    reimbursed_minor INTEGER NOT NULL DEFAULT 0 CHECK (reimbursed_minor >= 0),
                    written_off_minor INTEGER NOT NULL DEFAULT 0 CHECK (written_off_minor >= 0),
                    written_off_at INTEGER NULL,
                    reimbursement_status TEXT NULL CHECK (
                        reimbursement_status IS NULL
                        OR reimbursement_status IN ('none', 'pending', 'partial', 'settled', 'written_off')
                    ),
                    salary_record_id TEXT NULL REFERENCES salary_records(id),
                    salary_component TEXT NULL CHECK (
                        salary_component IS NULL
                        OR salary_component IN ('net_pay', 'housing_fund')
                    ),
                    import_batch_id TEXT NULL REFERENCES import_batches(id),
                    external_source TEXT NULL,
                    external_tx_id TEXT NULL,
                    dedup_fingerprint TEXT NULL,
                    is_split INTEGER NOT NULL DEFAULT 0 CHECK (is_split IN (0, 1)),
                    created_by TEXT NOT NULL,
                    updated_by TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL,
                    sync_version INTEGER NOT NULL DEFAULT 0
                );

                CREATE UNIQUE INDEX idx_transactions_external_unique
                    ON transactions(external_source, external_tx_id)
                    WHERE external_source IS NOT NULL
                      AND external_tx_id IS NOT NULL
                      AND deleted_at IS NULL;

                CREATE INDEX idx_transactions_ledger_occurred
                    ON transactions(ledger_id, occurred_at)
                    WHERE deleted_at IS NULL;

                CREATE INDEX idx_transactions_account_occurred
                    ON transactions(account_id, occurred_at)
                    WHERE deleted_at IS NULL;

                CREATE INDEX idx_transactions_parent
                    ON transactions(parent_transaction_id)
                    WHERE parent_transaction_id IS NOT NULL AND deleted_at IS NULL;

                CREATE INDEX idx_transactions_salary_record
                    ON transactions(salary_record_id)
                    WHERE salary_record_id IS NOT NULL;

                CREATE TABLE transaction_splits (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    transaction_id TEXT NOT NULL REFERENCES transactions(id),
                    category_id TEXT NOT NULL REFERENCES categories(id),
                    amount_minor INTEGER NOT NULL CHECK (amount_minor >= 0),
                    reimbursable_minor INTEGER NOT NULL DEFAULT 0 CHECK (reimbursable_minor >= 0),
                    note TEXT NULL,
                    created_by TEXT NOT NULL,
                    updated_by TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL,
                    sync_version INTEGER NOT NULL DEFAULT 0
                );

                CREATE INDEX idx_transaction_splits_tx
                    ON transaction_splits(transaction_id)
                    WHERE deleted_at IS NULL;

                CREATE TABLE reimbursement_links (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    settlement_transaction_id TEXT NOT NULL REFERENCES transactions(id),
                    expense_transaction_id TEXT NOT NULL REFERENCES transactions(id),
                    settled_minor INTEGER NOT NULL CHECK (settled_minor > 0),
                    created_by TEXT NOT NULL,
                    updated_by TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL,
                    sync_version INTEGER NOT NULL DEFAULT 0
                );

                CREATE INDEX idx_reimbursement_links_expense
                    ON reimbursement_links(expense_transaction_id)
                    WHERE deleted_at IS NULL;

                CREATE INDEX idx_reimbursement_links_settlement
                    ON reimbursement_links(settlement_transaction_id)
                    WHERE deleted_at IS NULL;

                CREATE TABLE salary_profiles (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    payday_day INTEGER NOT NULL CHECK (payday_day BETWEEN 1 AND 28),
                    salary_account_id TEXT NOT NULL REFERENCES accounts(id),
                    housing_fund_account_id TEXT NULL REFERENCES accounts(id),
                    base_salary_minor INTEGER NOT NULL DEFAULT 0 CHECK (base_salary_minor >= 0),
                    fixed_allowance_minor INTEGER NOT NULL DEFAULT 0 CHECK (fixed_allowance_minor >= 0),
                    pension_personal_minor INTEGER NOT NULL DEFAULT 0 CHECK (pension_personal_minor >= 0),
                    medical_personal_minor INTEGER NOT NULL DEFAULT 0 CHECK (medical_personal_minor >= 0),
                    unemployment_personal_minor INTEGER NOT NULL DEFAULT 0 CHECK (unemployment_personal_minor >= 0),
                    other_social_security_minor INTEGER NOT NULL DEFAULT 0 CHECK (other_social_security_minor >= 0),
                    housing_fund_personal_minor INTEGER NOT NULL DEFAULT 0 CHECK (housing_fund_personal_minor >= 0),
                    housing_fund_company_minor INTEGER NOT NULL DEFAULT 0 CHECK (housing_fund_company_minor >= 0),
                    estimated_tax_minor INTEGER NOT NULL DEFAULT 0 CHECK (estimated_tax_minor >= 0),
                    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL
                );

                CREATE TABLE salary_records (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    profile_id TEXT NULL REFERENCES salary_profiles(id),
                    year_month TEXT NOT NULL,
                    pay_date_ms INTEGER NOT NULL,
                    salary_account_id TEXT NOT NULL REFERENCES accounts(id),
                    housing_fund_account_id TEXT NULL REFERENCES accounts(id),
                    base_salary_minor INTEGER NOT NULL DEFAULT 0 CHECK (base_salary_minor >= 0),
                    bonus_minor INTEGER NOT NULL DEFAULT 0 CHECK (bonus_minor >= 0),
                    allowance_minor INTEGER NOT NULL DEFAULT 0 CHECK (allowance_minor >= 0),
                    gross_minor INTEGER NOT NULL CHECK (gross_minor >= 0),
                    tax_minor INTEGER NOT NULL DEFAULT 0 CHECK (tax_minor >= 0),
                    social_security_minor INTEGER NOT NULL DEFAULT 0 CHECK (social_security_minor >= 0),
                    social_security_json TEXT NULL,
                    housing_fund_personal_minor INTEGER NOT NULL DEFAULT 0 CHECK (housing_fund_personal_minor >= 0),
                    housing_fund_company_minor INTEGER NOT NULL DEFAULT 0 CHECK (housing_fund_company_minor >= 0),
                    other_deduction_minor INTEGER NOT NULL DEFAULT 0 CHECK (other_deduction_minor >= 0),
                    net_pay_minor INTEGER NOT NULL CHECK (net_pay_minor >= 0),
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL
                );

                CREATE UNIQUE INDEX idx_salary_records_ledger_month_active
                    ON salary_records(ledger_id, year_month)
                    WHERE deleted_at IS NULL;

                CREATE TABLE budgets (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    category_id TEXT NULL REFERENCES categories(id),
                    period TEXT NOT NULL CHECK (period IN ('monthly', 'yearly')),
                    year_month TEXT NOT NULL,
                    limit_minor INTEGER NOT NULL CHECK (limit_minor >= 0),
                    created_by TEXT NOT NULL,
                    updated_by TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL,
                    sync_version INTEGER NOT NULL DEFAULT 0
                );

                CREATE UNIQUE INDEX idx_budgets_total_unique_active
                    ON budgets(ledger_id, period, year_month)
                    WHERE category_id IS NULL AND deleted_at IS NULL;

                CREATE UNIQUE INDEX idx_budgets_category_unique_active
                    ON budgets(ledger_id, category_id, period, year_month)
                    WHERE category_id IS NOT NULL AND deleted_at IS NULL;

                CREATE TABLE recurring_rules (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    title TEXT NOT NULL,
                    kind TEXT NOT NULL CHECK (kind IN ('expense', 'income', 'transfer', 'salary_credit')),
                    frequency TEXT NOT NULL CHECK (frequency IN ('daily', 'weekly', 'monthly', 'yearly')),
                    interval_count INTEGER NOT NULL DEFAULT 1 CHECK (interval_count >= 1),
                    next_due_at INTEGER NOT NULL,
                    amount_minor INTEGER NOT NULL CHECK (amount_minor >= 0),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    account_id TEXT NOT NULL REFERENCES accounts(id),
                    counterparty_account_id TEXT NULL REFERENCES accounts(id),
                    category_id TEXT NULL REFERENCES categories(id),
                    auto_post INTEGER NOT NULL DEFAULT 0 CHECK (auto_post IN (0, 1)),
                    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
                    note TEXT NULL,
                    created_by TEXT NOT NULL,
                    updated_by TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL,
                    sync_version INTEGER NOT NULL DEFAULT 0
                );

                CREATE TABLE import_batches (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    source_platform TEXT NOT NULL,
                    file_name TEXT NOT NULL,
                    period_start_ms INTEGER NULL,
                    period_end_ms INTEGER NULL,
                    imported_count INTEGER NOT NULL DEFAULT 0,
                    skipped_duplicate_count INTEGER NOT NULL DEFAULT 0,
                    status TEXT NOT NULL CHECK (status IN ('completed', 'reverted', 'failed')),
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE TABLE merchant_category_rules (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    pattern TEXT NOT NULL,
                    match_type TEXT NOT NULL CHECK (match_type IN ('contains', 'regex', 'exact')),
                    target_category_id TEXT NOT NULL REFERENCES categories(id),
                    default_account_id TEXT NULL REFERENCES accounts(id),
                    hit_count INTEGER NOT NULL DEFAULT 0,
                    manual_weight INTEGER NOT NULL DEFAULT 1,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL
                );

                CREATE TABLE sync_outbox (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    entity_type TEXT NOT NULL CHECK (entity_type IN (
                        'ledger', 'ledger_member', 'account', 'category',
                        'transaction', 'transaction_split', 'reimbursement_link',
                        'budget', 'recurring_rule'
                    )),
                    entity_id TEXT NOT NULL,
                    operation TEXT NOT NULL CHECK (operation IN ('insert', 'update', 'delete', 'upsert')),
                    payload_json TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    attempt_count INTEGER NOT NULL DEFAULT 0,
                    last_error TEXT NULL,
                    synced_at INTEGER NULL
                );

                CREATE INDEX idx_sync_outbox_pending
                    ON sync_outbox(ledger_id, synced_at, created_at);

                CREATE TABLE sync_cursors (
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    adapter_id TEXT NOT NULL,
                    cursor TEXT NULL,
                    updated_at INTEGER NOT NULL,
                    PRIMARY KEY (ledger_id, adapter_id)
                );

                CREATE TABLE sync_conflicts (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    entity_type TEXT NOT NULL,
                    entity_id TEXT NOT NULL,
                    winning_updated_at INTEGER NOT NULL,
                    winning_updated_by TEXT NOT NULL,
                    discarded_payload_json TEXT NOT NULL,
                    resolved INTEGER NOT NULL DEFAULT 0 CHECK (resolved IN (0, 1)),
                    created_at INTEGER NOT NULL
                );
                """)
        }

        migrator.registerMigration("v2_external_unique_per_ledger") { db in
            try db.execute(sql: """
                DROP INDEX IF EXISTS idx_transactions_external_unique;
                CREATE UNIQUE INDEX idx_transactions_external_unique
                    ON transactions(ledger_id, external_source, external_tx_id)
                    WHERE external_source IS NOT NULL
                      AND external_tx_id IS NOT NULL
                      AND deleted_at IS NULL;
                """)
        }

        // Local-only Phase 2 tables; intentionally excluded from SyncableEntityType / sync_outbox.
        migrator.registerMigration("v3_phase2_inbox_and_column_templates") { db in
            try db.execute(sql: """
                CREATE TABLE pending_inbox_items (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    source TEXT NOT NULL CHECK (source IN (
                        'apple_pay', 'bank_sms', 'screenshot_ocr', 'natural_language', 'shortcut'
                    )),
                    kind TEXT NOT NULL CHECK (kind IN ('expense', 'income', 'transfer', 'refund')),
                    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    occurred_at INTEGER NOT NULL,
                    account_id TEXT NULL REFERENCES accounts(id),
                    counterparty_account_id TEXT NULL REFERENCES accounts(id),
                    category_id TEXT NULL REFERENCES categories(id),
                    merchant TEXT NULL,
                    note TEXT NULL,
                    raw_text TEXT NOT NULL,
                    confidence INTEGER NOT NULL DEFAULT 50 CHECK (confidence BETWEEN 0 AND 100),
                    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'dismissed')),
                    confirmed_transaction_id TEXT NULL REFERENCES transactions(id),
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE INDEX idx_pending_inbox_ledger_status
                    ON pending_inbox_items(ledger_id, status, created_at);

                CREATE TABLE bank_mapping_templates (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    file_format TEXT NOT NULL CHECK (file_format IN ('csv', 'xlsx')),
                    mapping_json TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                """)
        }

        migrator.registerMigration("v4_recurring_anchor_day") { db in
            try db.execute(sql: """
                ALTER TABLE recurring_rules
                ADD COLUMN anchor_day INTEGER NULL
                CHECK (anchor_day IS NULL OR anchor_day BETWEEN 1 AND 31);
                """)
        }

        // Local-only Phase 4 tables; intentionally excluded from SyncableEntityType / sync_outbox.
        migrator.registerMigration("v5_work_hours_ledger") { db in
            try db.execute(sql: """
                CREATE TABLE work_profiles (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    name TEXT NOT NULL,
                    pay_mode TEXT NOT NULL CHECK (pay_mode IN ('monthly', 'hourly')),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    monthly_salary_minor INTEGER NULL CHECK (monthly_salary_minor IS NULL OR monthly_salary_minor > 0),
                    standard_monthly_minutes INTEGER NOT NULL DEFAULT 10440 CHECK (standard_monthly_minutes > 0),
                    hourly_rate_minor INTEGER NULL CHECK (hourly_rate_minor IS NULL OR hourly_rate_minor > 0),
                    default_regular_minutes INTEGER NOT NULL DEFAULT 480 CHECK (default_regular_minutes > 0 AND default_regular_minutes <= 1440),
                    default_overtime_multiplier_bps INTEGER NOT NULL DEFAULT 0 CHECK (default_overtime_multiplier_bps IN (0, 100, 150, 200, 300)),
                    default_account_id TEXT NULL REFERENCES accounts(id),
                    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL,
                    CHECK (
                        (pay_mode = 'monthly' AND monthly_salary_minor IS NOT NULL)
                        OR (pay_mode = 'hourly' AND hourly_rate_minor IS NOT NULL)
                    )
                );

                CREATE INDEX idx_work_profiles_ledger_active_sort
                    ON work_profiles(ledger_id, is_active, sort_order, created_at, id);

                CREATE TABLE work_logs (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    profile_id TEXT NOT NULL REFERENCES work_profiles(id),
                    work_date TEXT NOT NULL,
                    is_rest_day INTEGER NOT NULL DEFAULT 0 CHECK (is_rest_day IN (0, 1)),
                    regular_minutes INTEGER NOT NULL DEFAULT 0 CHECK (regular_minutes >= 0 AND regular_minutes <= 1440),
                    overtime_minutes INTEGER NOT NULL DEFAULT 0 CHECK (overtime_minutes >= 0 AND overtime_minutes <= 1440),
                    overtime_multiplier_bps INTEGER NOT NULL DEFAULT 0 CHECK (overtime_multiplier_bps IN (0, 100, 150, 200, 300)),
                    computed_earned_minor INTEGER NOT NULL DEFAULT 0 CHECK (computed_earned_minor >= 0),
                    settled_transaction_id TEXT NULL REFERENCES transactions(id),
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER NULL,
                    CHECK (regular_minutes + overtime_minutes <= 1440),
                    CHECK (is_rest_day = 0 OR (regular_minutes = 0 AND overtime_minutes = 0))
                );

                CREATE UNIQUE INDEX idx_work_logs_profile_date_active
                    ON work_logs(profile_id, work_date)
                    WHERE deleted_at IS NULL;

                CREATE INDEX idx_work_logs_ledger_date
                    ON work_logs(ledger_id, work_date);

                CREATE INDEX idx_work_logs_settled_tx
                    ON work_logs(settled_transaction_id)
                    WHERE settled_transaction_id IS NOT NULL;
                """)
        }

        // Phase 5 (Cut 2): optional spend_intent on transactions + strictly local-only spend_reflections table.
        migrator.registerMigration("v6_intent_tags_and_regret_reviews") { db in
            try db.execute(sql: """
                ALTER TABLE transactions
                ADD COLUMN spend_intent TEXT NULL
                CHECK (
                    spend_intent IS NULL
                    OR spend_intent IN ('essential', 'joy', 'impulse', 'social')
                );

                CREATE TABLE spend_reflections (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    transaction_id TEXT NOT NULL REFERENCES transactions(id),
                    verdict TEXT NULL CHECK (
                        verdict IS NULL
                        OR verdict IN ('worth_it', 'neutral', 'regret')
                    ),
                    due_at INTEGER NOT NULL,
                    reviewed_at INTEGER NULL,
                    is_dismissed INTEGER NOT NULL DEFAULT 0 CHECK (is_dismissed IN (0, 1)),
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE UNIQUE INDEX idx_spend_reflections_tx_unique
                    ON spend_reflections(transaction_id);

                CREATE INDEX idx_spend_reflections_ledger_due
                    ON spend_reflections(ledger_id, verdict, is_dismissed, due_at);
                """)
        }

        // Phase 6: Strictly local-only 72h cooling wishlist; NEVER written to sync_outbox.
        migrator.registerMigration("v7_cooling_wishlist") { db in
            try db.execute(sql: """
                CREATE TABLE cooling_wishlist_items (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    title TEXT NOT NULL,
                    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    category_id TEXT NULL REFERENCES categories(id),
                    note TEXT NULL,
                    cooling_hours INTEGER NOT NULL DEFAULT 72 CHECK (cooling_hours >= 1 AND cooling_hours <= 720),
                    unlock_at INTEGER NOT NULL,
                    status TEXT NOT NULL DEFAULT 'cooling' CHECK (status IN ('cooling', 'avoided', 'purchased')),
                    converted_transaction_id TEXT NULL REFERENCES transactions(id),
                    resolved_at INTEGER NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE INDEX idx_cooling_wishlist_ledger_status
                    ON cooling_wishlist_items(ledger_id, status, unlock_at);
                """)
        }

        // Phase 7: Auto-rules spend_intent, original FX columns on transactions, and strictly local-only
        // saving_goals, saving_goal_contributions, transaction_attachments, exchange_rates tables.
        migrator.registerMigration("v8_power_features") { db in
            try db.execute(sql: """
                ALTER TABLE merchant_category_rules
                ADD COLUMN default_spend_intent TEXT NULL
                CHECK (
                    default_spend_intent IS NULL
                    OR default_spend_intent IN ('essential', 'joy', 'impulse', 'social')
                );

                ALTER TABLE transactions
                ADD COLUMN original_amount_minor INTEGER NULL
                CHECK (original_amount_minor IS NULL OR original_amount_minor > 0);

                ALTER TABLE transactions
                ADD COLUMN original_currency_code TEXT NULL;

                CREATE TABLE saving_goals (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    title TEXT NOT NULL,
                    target_minor INTEGER NOT NULL CHECK (target_minor > 0),
                    saved_minor INTEGER NOT NULL DEFAULT 0 CHECK (saved_minor >= 0),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    icon TEXT NOT NULL DEFAULT 'banknote.fill',
                    color_token TEXT NOT NULL DEFAULT 'teal',
                    deadline_at INTEGER NULL,
                    is_archived INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0, 1)),
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE INDEX idx_saving_goals_ledger_archived
                    ON saving_goals(ledger_id, is_archived, created_at);

                CREATE TABLE saving_goal_contributions (
                    id TEXT PRIMARY KEY,
                    goal_id TEXT NOT NULL REFERENCES saving_goals(id) ON DELETE CASCADE,
                    amount_minor INTEGER NOT NULL CHECK (amount_minor != 0),
                    source_wishlist_item_id TEXT NULL REFERENCES cooling_wishlist_items(id),
                    note TEXT NULL,
                    created_at INTEGER NOT NULL
                );

                CREATE INDEX idx_saving_goal_contributions_goal
                    ON saving_goal_contributions(goal_id, created_at);

                CREATE TABLE transaction_attachments (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    transaction_id TEXT NOT NULL REFERENCES transactions(id),
                    file_name TEXT NOT NULL,
                    mime_type TEXT NOT NULL DEFAULT 'image/jpeg',
                    byte_size INTEGER NOT NULL DEFAULT 0 CHECK (byte_size >= 0),
                    created_at INTEGER NOT NULL
                );

                CREATE INDEX idx_transaction_attachments_tx
                    ON transaction_attachments(transaction_id, created_at);

                CREATE TABLE exchange_rates (
                    currency_code TEXT PRIMARY KEY,
                    rate_to_base_micros INTEGER NOT NULL CHECK (rate_to_base_micros > 0),
                    updated_at INTEGER NOT NULL
                );
                """)
        }

        // Phase 8: Strictly local-only installment & loan tracker; NEVER written to sync_outbox.
        migrator.registerMigration("v9_installments") { db in
            try db.execute(sql: """
                CREATE TABLE installment_plans (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    title TEXT NOT NULL,
                    kind TEXT NOT NULL CHECK (kind IN ('installment', 'loan', 'borrowed', 'lent')),
                    total_principal_minor INTEGER NOT NULL CHECK (total_principal_minor > 0),
                    total_periods INTEGER NOT NULL CHECK (total_periods >= 1 AND total_periods <= 600),
                    paid_periods INTEGER NOT NULL DEFAULT 0 CHECK (paid_periods >= 0),
                    per_period_minor INTEGER NOT NULL CHECK (per_period_minor > 0),
                    fee_per_period_minor INTEGER NOT NULL DEFAULT 0 CHECK (fee_per_period_minor >= 0),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    account_id TEXT NULL REFERENCES accounts(id),
                    category_id TEXT NULL REFERENCES categories(id),
                    due_day INTEGER NOT NULL DEFAULT 15 CHECK (due_day BETWEEN 1 AND 28),
                    start_year_month TEXT NOT NULL,
                    is_archived INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0, 1)),
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    CHECK (paid_periods <= total_periods)
                );

                CREATE INDEX idx_installment_plans_ledger_archived
                    ON installment_plans(ledger_id, is_archived, created_at);
                """)
        }

        // Phase 9 (v2.0 M1): Strictly local-only wealth panorama (holdings, trades, mortgages, daily net-worth snapshots).
        migrator.registerMigration("v10_wealth_engine") { db in
            try db.execute(sql: """
                CREATE TABLE investment_holdings (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    symbol TEXT NOT NULL,
                    name TEXT NOT NULL,
                    asset_class TEXT NOT NULL CHECK (asset_class IN ('stock', 'etf', 'fund', 'gold', 'bond', 'deposit', 'other')),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    units_micros INTEGER NOT NULL DEFAULT 0 CHECK (units_micros >= 0),
                    avg_cost_micros INTEGER NOT NULL DEFAULT 0 CHECK (avg_cost_micros >= 0),
                    latest_price_micros INTEGER NOT NULL DEFAULT 0 CHECK (latest_price_micros >= 0),
                    realized_pnl_minor INTEGER NOT NULL DEFAULT 0,
                    total_dividends_minor INTEGER NOT NULL DEFAULT 0,
                    note TEXT NULL,
                    is_archived INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0, 1)),
                    price_updated_at INTEGER NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE INDEX idx_investment_holdings_ledger_archived
                    ON investment_holdings(ledger_id, is_archived, created_at);

                CREATE TABLE investment_trades (
                    id TEXT PRIMARY KEY,
                    holding_id TEXT NOT NULL REFERENCES investment_holdings(id) ON DELETE CASCADE,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    trade_type TEXT NOT NULL CHECK (trade_type IN ('buy', 'sell', 'dividend', 'dca')),
                    units_micros INTEGER NOT NULL DEFAULT 0 CHECK (units_micros >= 0),
                    price_micros INTEGER NOT NULL DEFAULT 0 CHECK (price_micros >= 0),
                    total_amount_minor INTEGER NOT NULL CHECK (total_amount_minor > 0),
                    fee_minor INTEGER NOT NULL DEFAULT 0 CHECK (fee_minor >= 0),
                    occurred_at INTEGER NOT NULL,
                    note TEXT NULL,
                    created_at INTEGER NOT NULL
                );

                CREATE INDEX idx_investment_trades_holding_time
                    ON investment_trades(holding_id, occurred_at DESC);

                CREATE TABLE loan_mortgages (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    title TEXT NOT NULL,
                    loan_type TEXT NOT NULL CHECK (loan_type IN ('mortgage_commercial', 'mortgage_provident', 'auto_loan', 'consumer_loan')),
                    repayment_method TEXT NOT NULL CHECK (repayment_method IN ('equal_installment', 'equal_principal')),
                    principal_minor INTEGER NOT NULL CHECK (principal_minor > 0),
                    remaining_principal_minor INTEGER NOT NULL CHECK (remaining_principal_minor >= 0),
                    annual_rate_bps INTEGER NOT NULL CHECK (annual_rate_bps >= 0 AND annual_rate_bps <= 5000),
                    total_months INTEGER NOT NULL CHECK (total_months >= 1 AND total_months <= 600),
                    paid_months INTEGER NOT NULL DEFAULT 0 CHECK (paid_months >= 0),
                    payment_day INTEGER NOT NULL DEFAULT 15 CHECK (payment_day BETWEEN 1 AND 28),
                    start_year_month TEXT NOT NULL,
                    linked_account_id TEXT NULL REFERENCES accounts(id),
                    is_archived INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0, 1)),
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    CHECK (paid_months <= total_months)
                );

                CREATE INDEX idx_loan_mortgages_ledger_archived
                    ON loan_mortgages(ledger_id, is_archived, created_at);

                CREATE TABLE net_worth_snapshots (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    snapshot_date TEXT NOT NULL,
                    cash_accounts_minor INTEGER NOT NULL DEFAULT 0,
                    investment_market_minor INTEGER NOT NULL DEFAULT 0,
                    receivables_minor INTEGER NOT NULL DEFAULT 0,
                    credit_debt_minor INTEGER NOT NULL DEFAULT 0,
                    loan_liability_minor INTEGER NOT NULL DEFAULT 0,
                    net_worth_minor INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL,
                    UNIQUE(ledger_id, snapshot_date)
                );

                CREATE INDEX idx_net_worth_snapshots_ledger_date
                    ON net_worth_snapshots(ledger_id, snapshot_date ASC);
                """)
        }

        // Phase 10 (v2.0 M2): Couple / roommate shared split ledger & settlement history.
        migrator.registerMigration("v11_couple_splits") { db in
            try db.execute(sql: """
                CREATE TABLE shared_split_entries (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    title TEXT NOT NULL,
                    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    paid_by TEXT NOT NULL CHECK (paid_by IN ('me', 'partner')),
                    split_rule TEXT NOT NULL CHECK (split_rule IN ('equal_50_50', 'ratio_custom', 'full_for_partner', 'full_for_me')),
                    my_share_bps INTEGER NOT NULL DEFAULT 5000 CHECK (my_share_bps BETWEEN 0 AND 10000),
                    linked_transaction_id TEXT NULL REFERENCES transactions(id),
                    is_settled INTEGER NOT NULL DEFAULT 0 CHECK (is_settled IN (0, 1)),
                    settled_at INTEGER NULL,
                    occurred_at INTEGER NOT NULL,
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE INDEX idx_shared_split_entries_ledger_settled
                    ON shared_split_entries(ledger_id, is_settled, occurred_at DESC);

                CREATE TABLE shared_settlement_records (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    from_party TEXT NOT NULL CHECK (from_party IN ('me', 'partner')),
                    to_party TEXT NOT NULL CHECK (to_party IN ('me', 'partner')),
                    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    settled_entry_count INTEGER NOT NULL DEFAULT 0,
                    note TEXT NULL,
                    settled_at INTEGER NOT NULL
                );

                CREATE INDEX idx_shared_settlement_records_ledger_time
                    ON shared_settlement_records(ledger_id, settled_at DESC);
                """)
        }

        // Phase 11 (v3.0): Owned items lifecycle, geo columns on transactions, special event projects, and gamification island.
        migrator.registerMigration("v12_lifestyle_super_suite") { db in
            try db.execute(sql: """
                CREATE TABLE owned_items (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    title TEXT NOT NULL,
                    category TEXT NOT NULL CHECK (category IN ('electronics', 'appliance', 'clothing', 'fitness', 'transport', 'membership', 'hobby', 'other')),
                    purchase_price_minor INTEGER NOT NULL CHECK (purchase_price_minor > 0),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    purchase_date_ms INTEGER NOT NULL,
                    billing_mode TEXT NOT NULL DEFAULT 'by_day' CHECK (billing_mode IN ('by_day', 'by_use')),
                    use_count INTEGER NOT NULL DEFAULT 1 CHECK (use_count >= 0),
                    target_unit_cost_minor INTEGER NULL CHECK (target_unit_cost_minor IS NULL OR target_unit_cost_minor > 0),
                    warranty_end_ms INTEGER NULL,
                    status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'idle', 'retired', 'sold')),
                    sold_price_minor INTEGER NULL CHECK (sold_price_minor IS NULL OR sold_price_minor >= 0),
                    sold_at_ms INTEGER NULL,
                    linked_transaction_id TEXT NULL REFERENCES transactions(id),
                    last_used_at_ms INTEGER NOT NULL,
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE INDEX idx_owned_items_ledger_status
                    ON owned_items(ledger_id, status, purchase_date_ms DESC);

                ALTER TABLE transactions ADD COLUMN latitude REAL NULL;
                ALTER TABLE transactions ADD COLUMN longitude REAL NULL;
                ALTER TABLE transactions ADD COLUMN place_name TEXT NULL;
                ALTER TABLE transactions ADD COLUMN district_name TEXT NULL;

                CREATE INDEX idx_transactions_ledger_geo
                    ON transactions(ledger_id, latitude, longitude)
                    WHERE latitude IS NOT NULL AND longitude IS NOT NULL AND deleted_at IS NULL;

                CREATE TABLE special_projects (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    title TEXT NOT NULL,
                    template_kind TEXT NOT NULL CHECK (template_kind IN ('travel', 'renovation', 'wedding', 'pet', 'moving', 'custom')),
                    total_budget_minor INTEGER NOT NULL DEFAULT 0 CHECK (total_budget_minor >= 0),
                    participant_count INTEGER NOT NULL DEFAULT 1 CHECK (participant_count >= 1),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    start_date_ms INTEGER NOT NULL,
                    end_date_ms INTEGER NULL,
                    is_completed INTEGER NOT NULL DEFAULT 0 CHECK (is_completed IN (0, 1)),
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE INDEX idx_special_projects_ledger
                    ON special_projects(ledger_id, is_completed, created_at DESC);

                CREATE TABLE project_stages (
                    id TEXT PRIMARY KEY,
                    project_id TEXT NOT NULL REFERENCES special_projects(id) ON DELETE CASCADE,
                    name TEXT NOT NULL,
                    budget_minor INTEGER NOT NULL DEFAULT 0 CHECK (budget_minor >= 0),
                    sort_order INTEGER NOT NULL DEFAULT 0
                );

                CREATE INDEX idx_project_stages_project
                    ON project_stages(project_id, sort_order ASC);

                CREATE TABLE project_expenses (
                    id TEXT PRIMARY KEY,
                    project_id TEXT NOT NULL REFERENCES special_projects(id) ON DELETE CASCADE,
                    stage_id TEXT NULL REFERENCES project_stages(id) ON DELETE SET NULL,
                    title TEXT NOT NULL,
                    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),
                    original_amount_minor INTEGER NULL,
                    original_currency_code TEXT NULL,
                    paid_by_name TEXT NULL,
                    occurred_at_ms INTEGER NOT NULL,
                    note TEXT NULL,
                    created_at INTEGER NOT NULL
                );

                CREATE INDEX idx_project_expenses_project
                    ON project_expenses(project_id, occurred_at_ms DESC);

                CREATE TABLE gamification_profiles (
                    ledger_id TEXT PRIMARY KEY REFERENCES ledgers(id),
                    bonus_xp INTEGER NOT NULL DEFAULT 0 CHECK (bonus_xp >= 0),
                    coins_spent INTEGER NOT NULL DEFAULT 0 CHECK (coins_spent >= 0),
                    unlocked_items_json TEXT NOT NULL DEFAULT '[]',
                    pet_name TEXT NOT NULL DEFAULT '玻玻',
                    updated_at INTEGER NOT NULL
                );

                CREATE TABLE finance_challenges (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    code TEXT NOT NULL,
                    title TEXT NOT NULL,
                    description TEXT NOT NULL,
                    reward_xp INTEGER NOT NULL DEFAULT 100,
                    reward_coins INTEGER NOT NULL DEFAULT 50,
                    target_value INTEGER NOT NULL DEFAULT 7,
                    start_date_ms INTEGER NOT NULL,
                    duration_days INTEGER NOT NULL DEFAULT 7,
                    status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'completed', 'claimed')),
                    created_at INTEGER NOT NULL
                );

                CREATE INDEX idx_finance_challenges_ledger
                    ON finance_challenges(ledger_id, status, created_at DESC);
                """)
        }

        // Phase 12 (v4.0): Chinese gift & social reciprocation ledger (strictly local-only).
        migrator.registerMigration("v13_gift_ledger") { db in
            try db.execute(sql: """
                CREATE TABLE gift_contacts (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    name TEXT NOT NULL,
                    relation TEXT NOT NULL CHECK (relation IN ('relative', 'friend', 'colleague', 'classmate', 'elder', 'other')),
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE INDEX idx_gift_contacts_ledger_name
                    ON gift_contacts(ledger_id, name);

                CREATE TABLE gift_records (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    contact_id TEXT NOT NULL REFERENCES gift_contacts(id) ON DELETE CASCADE,
                    direction TEXT NOT NULL CHECK (direction IN ('given', 'received')),
                    event_type TEXT NOT NULL CHECK (event_type IN ('wedding', 'baby', 'housewarming', 'spring_festival', 'birthday', 'funeral', 'other')),
                    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),
                    currency_code TEXT NOT NULL DEFAULT 'CNY',
                    occurred_at_ms INTEGER NOT NULL,
                    note TEXT NULL,
                    created_at INTEGER NOT NULL
                );

                CREATE INDEX idx_gift_records_ledger_time
                    ON gift_records(ledger_id, occurred_at_ms DESC);

                CREATE INDEX idx_gift_records_contact_time
                    ON gift_records(contact_id, occurred_at_ms DESC);
                """)
        }

        // Phase 13 (v5.0): Insurance vault, membership/contract/document radar, price book pantry, and mood-spend diary.
        migrator.registerMigration("v14_life_admin_suite") { db in
            try db.execute(sql: """
                CREATE TABLE insurance_policies (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    policy_name TEXT NOT NULL,
                    insurer TEXT NOT NULL,
                    insured_person TEXT NOT NULL DEFAULT '本人',
                    coverage_type TEXT NOT NULL CHECK (coverage_type IN ('medical', 'critical_illness', 'accident', 'life', 'auto', 'property', 'pet')),
                    annual_premium_minor INTEGER NOT NULL DEFAULT 0 CHECK (annual_premium_minor >= 0),
                    coverage_amount_minor INTEGER NOT NULL DEFAULT 0 CHECK (coverage_amount_minor >= 0),
                    deductible_minor INTEGER NOT NULL DEFAULT 0 CHECK (deductible_minor >= 0),
                    policy_number TEXT NULL,
                    claim_phone TEXT NULL,
                    renewal_date_ms INTEGER NOT NULL,
                    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE INDEX idx_insurance_policies_ledger_active
                    ON insurance_policies(ledger_id, is_active, renewal_date_ms ASC);

                CREATE TABLE life_admin_records (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    title TEXT NOT NULL,
                    record_kind TEXT NOT NULL CHECK (record_kind IN ('membership', 'contract', 'document')),
                    annual_fee_minor INTEGER NOT NULL DEFAULT 0 CHECK (annual_fee_minor >= 0),
                    recovered_value_minor INTEGER NOT NULL DEFAULT 0 CHECK (recovered_value_minor >= 0),
                    usage_count INTEGER NOT NULL DEFAULT 0 CHECK (usage_count >= 0),
                    expiry_date_ms INTEGER NOT NULL,
                    auto_renew INTEGER NOT NULL DEFAULT 0 CHECK (auto_renew IN (0, 1)),
                    remind_days_before INTEGER NOT NULL DEFAULT 14 CHECK (remind_days_before >= 0),
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE INDEX idx_life_admin_records_ledger_expiry
                    ON life_admin_records(ledger_id, expiry_date_ms ASC);

                CREATE TABLE price_book_items (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    name TEXT NOT NULL,
                    category TEXT NOT NULL DEFAULT '日用',
                    standard_unit TEXT NOT NULL DEFAULT 'kg',
                    stock_remaining_count INTEGER NOT NULL DEFAULT 0 CHECK (stock_remaining_count >= 0),
                    avg_days_per_pack INTEGER NOT NULL DEFAULT 30 CHECK (avg_days_per_pack >= 1),
                    last_opened_at_ms INTEGER NULL,
                    note TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                CREATE INDEX idx_price_book_items_ledger
                    ON price_book_items(ledger_id, updated_at DESC);

                CREATE TABLE price_book_entries (
                    id TEXT PRIMARY KEY,
                    item_id TEXT NOT NULL REFERENCES price_book_items(id) ON DELETE CASCADE,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    store_name TEXT NOT NULL,
                    paid_minor INTEGER NOT NULL CHECK (paid_minor > 0),
                    pack_quantity_micros INTEGER NOT NULL CHECK (pack_quantity_micros > 0),
                    unit_price_minor INTEGER NOT NULL CHECK (unit_price_minor >= 0),
                    occurred_at_ms INTEGER NOT NULL,
                    note TEXT NULL,
                    created_at INTEGER NOT NULL
                );

                CREATE INDEX idx_price_book_entries_item
                    ON price_book_entries(item_id, occurred_at_ms DESC);

                CREATE TABLE spend_mood_diaries (
                    id TEXT PRIMARY KEY,
                    ledger_id TEXT NOT NULL REFERENCES ledgers(id),
                    diary_date TEXT NOT NULL,
                    mood TEXT NOT NULL CHECK (mood IN ('happy', 'calm', 'tired', 'anxious', 'celebrate', 'down')),
                    headline TEXT NOT NULL,
                    content TEXT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    UNIQUE(ledger_id, diary_date)
                );

                CREATE INDEX idx_spend_mood_diaries_ledger_date
                    ON spend_mood_diaries(ledger_id, diary_date DESC);
                """)
        }

        return migrator
    }
}
