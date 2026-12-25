import CryptoKit
import Foundation
import GRDB

public struct BackupManifest: Codable, Sendable, Equatable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public let createdAtMs: Int64
    public let appSchemaVersion: String
    public let ledgerCount: Int
    public let transactionCount: Int
    public let sqliteSHA256: String
    public let jsonSHA256: String

    public init(
        formatVersion: Int,
        createdAtMs: Int64,
        appSchemaVersion: String,
        ledgerCount: Int,
        transactionCount: Int,
        sqliteSHA256: String,
        jsonSHA256: String
    ) {
        self.formatVersion = formatVersion
        self.createdAtMs = createdAtMs
        self.appSchemaVersion = appSchemaVersion
        self.ledgerCount = ledgerCount
        self.transactionCount = transactionCount
        self.sqliteSHA256 = sqliteSHA256
        self.jsonSHA256 = jsonSHA256
    }
}

public enum BackupError: Error, LocalizedError, Equatable, Sendable {
    case missingPayload
    case invalidManifest
    case checksumMismatch
    case corruptSQLite
    case incompatibleFormatVersion
    case ioFailure(String)

    public var errorDescription: String? {
        switch self {
        case .missingPayload:
            "备份包缺少必要文件。"
        case .invalidManifest:
            "备份清单损坏或格式无效。"
        case .checksumMismatch:
            "备份校验失败（文件可能已篡改或损坏）。"
        case .corruptSQLite:
            "备份数据库完整性检查未通过。"
        case .incompatibleFormatVersion:
            "备份格式版本不兼容。"
        case .ioFailure(let message):
            "文件读写失败：\(message)"
        }
    }
}

public struct RecurringRuleSnapshot: Codable, FetchableRecord, TableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "recurring_rules"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var title: String
    public var kind: String
    public var frequency: String
    public var intervalCount: Int
    public var nextDueAt: Int64
    public var anchorDay: Int?
    public var amountMinor: Int64
    public var currencyCode: String
    public var accountID: UUID
    public var counterpartyAccountID: UUID?
    public var categoryID: UUID?
    public var autoPost: Bool
    public var isActive: Bool
    public var note: String?
    public var createdBy: UUID
    public var updatedBy: UUID
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var syncVersion: Int64

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case title
        case kind
        case frequency
        case intervalCount = "interval_count"
        case nextDueAt = "next_due_at"
        case anchorDay = "anchor_day"
        case amountMinor = "amount_minor"
        case currencyCode = "currency_code"
        case accountID = "account_id"
        case counterpartyAccountID = "counterparty_account_id"
        case categoryID = "category_id"
        case autoPost = "auto_post"
        case isActive = "is_active"
        case note
        case createdBy = "created_by"
        case updatedBy = "updated_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case syncVersion = "sync_version"
    }
}

public struct SnapshotExportPayload: Codable, Sendable, Equatable {
    public let ledgers: [Ledger]
    public let members: [LedgerMember]
    public let accounts: [Account]
    public let categories: [Category]
    public let transactions: [Transaction]
    public let transactionSplits: [TransactionSplit]
    public let reimbursementLinks: [ReimbursementLink]
    public let salaryProfiles: [SalaryProfile]
    public let salaryRecords: [SalaryRecord]
    public let budgets: [Budget]
    public let recurringRules: [RecurringRuleSnapshot]
    public let workProfiles: [WorkProfile]?
    public let workLogs: [WorkLog]?
    public let spendReflections: [SpendReflection]?
    public let coolingWishlistItems: [CoolingWishlistItem]?
    public let savingGoals: [SavingGoal]?
    public let savingGoalContributions: [SavingGoalContribution]?
    public let transactionAttachments: [TransactionAttachment]?
    public let exchangeRates: [ExchangeRate]?
    public let installmentPlans: [InstallmentPlan]?

    private enum CodingKeys: String, CodingKey {
        case ledgers
        case members = "ledger_members"
        case accounts
        case categories
        case transactions
        case transactionSplits = "transaction_splits"
        case reimbursementLinks = "reimbursement_links"
        case salaryProfiles = "salary_profiles"
        case salaryRecords = "salary_records"
        case budgets
        case recurringRules = "recurring_rules"
        case workProfiles = "work_profiles"
        case workLogs = "work_logs"
        case spendReflections = "spend_reflections"
        case coolingWishlistItems = "cooling_wishlist_items"
        case savingGoals = "saving_goals"
        case savingGoalContributions = "saving_goal_contributions"
        case transactionAttachments = "transaction_attachments"
        case exchangeRates = "exchange_rates"
        case installmentPlans = "installment_plans"
    }
}

public struct LedgerExportPayload: Codable, Sendable, Equatable {
    public let ledger: Ledger
    public let accounts: [Account]
    public let categories: [Category]
    public let transactions: [Transaction]
    public let splits: [TransactionSplit]
    public let reimbursementLinks: [ReimbursementLink]
    public let budgets: [Budget]
    public let salaryRecords: [SalaryRecord]?

    private enum CodingKeys: String, CodingKey {
        case ledger
        case accounts
        case categories
        case transactions
        case splits = "transaction_splits"
        case reimbursementLinks = "reimbursement_links"
        case budgets
        case salaryRecords = "salary_records"
    }
}

public enum BackupService {
    private static let bundleExtension = "jizhangbackup"
    private static let sqliteFileName = "database.sqlite"
    private static let jsonFileName = "export.json"
    private static let manifestFileName = "manifest.json"
    private static let attachmentsFolderName = "Attachments"
    private static let preRestorePrefix = "pre-restore-"
    private static let hashChunkSize = 64 * 1024
    private static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]
    private static let csvHeader = "日期,类型,分类,金额,手续费,账户,对方账户,商户,备注,待报销,已报销,已核销放弃,消费意图,复盘结论"
    private static let coreTables = ["ledgers", "transactions"]

    public static func createSnapshot(
        db: DatabaseManager,
        destinationFolder: URL,
        filenamePrefix: String = "jizhang"
    ) throws -> URL {
        let fm = FileManager.default
        let safePrefix = sanitizeFilenamePrefix(filenamePrefix)
        let stagingURL = destinationFolder.appendingPathComponent(".staging-\(UUID().uuidString).tmp", isDirectory: true)
        defer {
            if fm.fileExists(atPath: stagingURL.path) {
                try? fm.removeItem(at: stagingURL)
            }
        }

        do {
            try fm.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
            try fm.createDirectory(at: stagingURL, withIntermediateDirectories: true)

            let sqliteURL = stagingURL.appendingPathComponent(sqliteFileName)
            let jsonURL = stagingURL.appendingPathComponent(jsonFileName)
            let manifestURL = stagingURL.appendingPathComponent(manifestFileName)

            try db.backupSQLite(to: sqliteURL)

            // Read export payload, schema version, and counts from the frozen snapshot file
            // so database.sqlite, export.json, and manifest.json never skew under concurrent writes.
            var snapshotReadConfig = Configuration()
            snapshotReadConfig.readonly = true
            let snapshotQueue = try DatabaseQueue(path: sqliteURL.path, configuration: snapshotReadConfig)
            defer { try? snapshotQueue.close() }

            let (payload, schemaVersion, ledgerCount, transactionCount) = try snapshotQueue.read { rawDB in
                let payload = try SnapshotExportPayload(
                    ledgers: Ledger.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    members: LedgerMember.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    accounts: Account.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    categories: Category.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    transactions: Transaction.order(Column("occurred_at").asc, Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    transactionSplits: TransactionSplit.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    reimbursementLinks: ReimbursementLink.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    salaryProfiles: SalaryProfile.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    salaryRecords: SalaryRecord.order(Column("year_month").asc, Column("id").asc).fetchAll(rawDB),
                    budgets: Budget.order(Column("year_month").asc, Column("id").asc).fetchAll(rawDB),
                    recurringRules: RecurringRuleSnapshot.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    workProfiles: WorkProfile.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    workLogs: WorkLog.order(Column("work_date").asc, Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    spendReflections: SpendReflection.order(Column("due_at").asc, Column("id").asc).fetchAll(rawDB),
                    coolingWishlistItems: CoolingWishlistItem.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    savingGoals: SavingGoal.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    savingGoalContributions: SavingGoalContribution.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    transactionAttachments: TransactionAttachment.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB),
                    exchangeRates: ExchangeRate.order(Column("currency_code").asc).fetchAll(rawDB),
                    installmentPlans: InstallmentPlan.order(Column("created_at").asc, Column("id").asc).fetchAll(rawDB)
                )
                let schemaVersion = try fetchAppSchemaVersion(in: rawDB)
                let ledgerCount = try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM ledgers WHERE deleted_at IS NULL") ?? 0
                let transactionCount = try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM transactions WHERE deleted_at IS NULL") ?? 0
                return (payload, schemaVersion, ledgerCount, transactionCount)
            }
            try snapshotQueue.close()

            let jsonData = try prettySortedJSONData(for: payload)
            try jsonData.write(to: jsonURL, options: .atomic)

            let sqliteSHA256 = try sha256Hex(of: sqliteURL)
            let jsonSHA256 = try sha256Hex(of: jsonURL)
            let manifest = BackupManifest(
                formatVersion: BackupManifest.currentFormatVersion,
                createdAtMs: currentTimestampMs(),
                appSchemaVersion: schemaVersion,
                ledgerCount: ledgerCount,
                transactionCount: transactionCount,
                sqliteSHA256: sqliteSHA256,
                jsonSHA256: jsonSHA256
            )
            try prettySortedJSONData(for: manifest).write(to: manifestURL, options: .atomic)

            // Bundle local transaction attachments alongside SQLite when present.
            if let liveAttachmentsDir = db.databaseURL?.deletingLastPathComponent().appendingPathComponent(attachmentsFolderName, isDirectory: true),
               fm.fileExists(atPath: liveAttachmentsDir.path) {
                let bundledAttachmentsDir = stagingURL.appendingPathComponent(attachmentsFolderName, isDirectory: true)
                try fm.copyItem(at: liveAttachmentsDir, to: bundledAttachmentsDir)
            }

            let timestamp = timestampString(Date())
            let shortID = String(UUID().uuidString.prefix(8))
            let bundleURL = destinationFolder.appendingPathComponent(
                "\(safePrefix)-\(timestamp)-\(shortID).\(bundleExtension)",
                isDirectory: true
            )
            // Rename staging directory inside destinationFolder so callers never observe a partial bundle.
            try fm.moveItem(at: stagingURL, to: bundleURL)
            return bundleURL
        } catch let error as BackupError {
            throw error
        } catch {
            throw BackupError.ioFailure(error.localizedDescription)
        }
    }

    public static func verifyBackup(at bundleURL: URL) throws -> BackupManifest {
        let fm = FileManager.default
        let (manifest, sqliteURL, jsonURL) = try loadAndValidateManifest(at: bundleURL, fileManager: fm)

        let tempURL = fm.temporaryDirectory.appendingPathComponent(".verify-\(UUID().uuidString).sqlite")
        defer {
            try? fm.removeItem(at: tempURL)
            try? DatabaseManager.removeSQLiteSidecars(for: tempURL, fileManager: fm)
        }

        do {
            try fm.copyItem(at: sqliteURL, to: tempURL)
        } catch {
            throw BackupError.ioFailure(error.localizedDescription)
        }

        try verifyChecksumsAndSQLite(
            manifest: manifest,
            stagedSQLiteURL: tempURL,
            jsonURL: jsonURL
        )
        return manifest
    }

    /// Stages the candidate SQLite once, verifies manifest/SHA-256/integrity against that exact staged file,
    /// then swaps it into `liveDatabaseURL`. Callers must close any active `DatabaseManager` first.
    public static func restoreBackup(
        from bundleURL: URL,
        to liveDatabaseURL: URL,
        backupsDirectory: URL
    ) throws -> BackupManifest {
        let fm = FileManager.default
        let (manifest, sourceSQLiteURL, jsonURL) = try loadAndValidateManifest(at: bundleURL, fileManager: fm)
        let liveParentDir = liveDatabaseURL.deletingLastPathComponent()

        let tempCandidateURL = liveParentDir.appendingPathComponent(".restore-\(UUID().uuidString).tmp.sqlite")
        defer {
            try? fm.removeItem(at: tempCandidateURL)
            try? DatabaseManager.removeSQLiteSidecars(for: tempCandidateURL, fileManager: fm)
        }

        do {
            try fm.createDirectory(at: liveParentDir, withIntermediateDirectories: true)
            try fm.copyItem(at: sourceSQLiteURL, to: tempCandidateURL)
        } catch {
            throw BackupError.ioFailure(error.localizedDescription)
        }

        // Verify the exact staged file we are about to swap in to eliminate verify-then-recopy TOCTOU.
        try verifyChecksumsAndSQLite(
            manifest: manifest,
            stagedSQLiteURL: tempCandidateURL,
            jsonURL: jsonURL
        )

        do {
            if fm.fileExists(atPath: liveDatabaseURL.path) {
                try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
                let timestamp = timestampString(Date())
                let shortID = String(UUID().uuidString.prefix(8))
                let safetyURL = backupsDirectory.appendingPathComponent(
                    "\(preRestorePrefix)\(timestamp)-\(shortID).sqlite"
                )
                let rawSafetyURL = backupsDirectory.appendingPathComponent(
                    "\(preRestorePrefix)corrupt-\(timestamp)-\(shortID).sqlite"
                )
                // Capture raw bytes + sidecars BEFORE opening SQLite, because SQLite truncates
                // corrupt -wal files and creates -shm on open/close.
                try copyRawSQLiteWithSidecars(from: liveDatabaseURL, to: rawSafetyURL, fileManager: fm)
                do {
                    let sourceQueue = try DatabaseQueue(path: liveDatabaseURL.path)
                    defer { try? sourceQueue.close() }
                    try DatabaseManager.backup(sourceQueue, to: safetyURL)
                    try sourceQueue.close()
                    try fm.removeItem(at: rawSafetyURL)
                    try DatabaseManager.removeSQLiteSidecars(for: rawSafetyURL, fileManager: fm)
                } catch {
                    try? fm.removeItem(at: safetyURL)
                    try? DatabaseManager.removeSQLiteSidecars(for: safetyURL, fileManager: fm)
                }
            }

            if fm.fileExists(atPath: liveDatabaseURL.path) {
                _ = try fm.replaceItemAt(liveDatabaseURL, withItemAt: tempCandidateURL)
            } else {
                try fm.moveItem(at: tempCandidateURL, to: liveDatabaseURL)
            }
            // Clear stale sidecars from the replaced live DB so reopening never replays old WAL frames.
            try DatabaseManager.removeSQLiteSidecars(for: liveDatabaseURL, fileManager: fm)

            // Restore bundled transaction attachments when present in the backup package.
            let bundledAttachmentsDir = bundleURL.appendingPathComponent(attachmentsFolderName, isDirectory: true)
            let liveAttachmentsDir = liveParentDir.appendingPathComponent(attachmentsFolderName, isDirectory: true)
            if fm.fileExists(atPath: bundledAttachmentsDir.path) {
                if fm.fileExists(atPath: liveAttachmentsDir.path) {
                    try fm.removeItem(at: liveAttachmentsDir)
                }
                try fm.copyItem(at: bundledAttachmentsDir, to: liveAttachmentsDir)
            }
            return manifest
        } catch let error as BackupError {
            throw error
        } catch {
            throw BackupError.ioFailure(error.localizedDescription)
        }
    }

    public static func rotateSnapshots(in folder: URL, keepNewest: Int = 10) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return }

        let limit = max(0, keepNewest)
        do {
            let urls = try fm.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ).filter { $0.pathExtension == bundleExtension }

            guard urls.count > limit else { return }

            let sorted = urls.sorted { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                return lhs.lastPathComponent > rhs.lastPathComponent
            }

            for oldURL in sorted.dropFirst(limit) {
                try fm.removeItem(at: oldURL)
            }
        } catch {
            throw BackupError.ioFailure(error.localizedDescription)
        }
    }

    public static func exportCSV(
        db: DatabaseManager,
        ledgerID: UUID,
        fromMs: Int64? = nil,
        toMs: Int64? = nil
    ) throws -> Data {
        let (transactions, accountNames, categoryNames, splitsByTxID, refundOffsetsByTxID, verdictByTxID) = try db.reader.read { rawDB in
            let ledgerIDString = ledgerID.uuidString
            var txQuery = Transaction
                .filter(Column("ledger_id") == ledgerIDString && Column("deleted_at") == nil)
            if let fromMs {
                txQuery = txQuery.filter(Column("occurred_at") >= fromMs)
            }
            if let toMs {
                txQuery = txQuery.filter(Column("occurred_at") <= toMs)
            }
            let transactions = try txQuery
                .order(Column("occurred_at").asc, Column("created_at").asc, Column("id").asc)
                .fetchAll(rawDB)

            let accounts = try Account
                .filter(Column("ledger_id") == ledgerIDString)
                .fetchAll(rawDB)
            let accountNames = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) })

            let categories = try Category
                .filter(Column("ledger_id") == ledgerIDString)
                .fetchAll(rawDB)
            let categoryNames = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })

            let splits = try TransactionSplit
                .filter(Column("ledger_id") == ledgerIDString && Column("deleted_at") == nil)
                .order(Column("created_at").asc, Column.rowID.asc)
                .fetchAll(rawDB)
            let splitsByTxID = Dictionary(grouping: splits, by: \.transactionID)

            let offsetRows = try Row.fetchAll(
                rawDB,
                sql: """
                SELECT parent_transaction_id, SUM(refund_reimbursable_offset_minor) AS offset_minor
                FROM transactions
                WHERE ledger_id = ?
                  AND kind = 'refund'
                  AND parent_transaction_id IS NOT NULL
                  AND deleted_at IS NULL
                GROUP BY parent_transaction_id
                """,
                arguments: [ledgerIDString]
            )
            var refundOffsetsByTxID: [UUID: Int64] = [:]
            for row in offsetRows {
                guard let idString: String = row["parent_transaction_id"],
                      let parentID = UUID(uuidString: idString) else { continue }
                refundOffsetsByTxID[parentID] = row["offset_minor"] ?? 0
            }

            let reflections = try SpendReflection
                .filter(Column("ledger_id") == ledgerIDString && Column("verdict") != nil)
                .fetchAll(rawDB)
            var verdictByTxID: [UUID: ReflectionVerdict] = [:]
            for reflection in reflections {
                if let verdict = reflection.verdict {
                    verdictByTxID[reflection.transactionID] = verdict
                }
            }

            return (transactions, accountNames, categoryNames, splitsByTxID, refundOffsetsByTxID, verdictByTxID)
        }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = .current
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = [csvHeader]
        lines.reserveCapacity(transactions.count + 1)

        for tx in transactions {
            let dateText = dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(tx.occurredAt) / 1000))
            let typeText = localizedKind(tx.kind)
            let categoryText: String
            if let txSplits = splitsByTxID[tx.id], !txSplits.isEmpty {
                categoryText = txSplits.compactMap { categoryNames[$0.categoryID] }.joined(separator: " / ")
            } else {
                categoryText = tx.categoryID.flatMap { categoryNames[$0] } ?? ""
            }
            let amountMinor = tx.kind == .balanceAdjustment ? (tx.signedDeltaMinor ?? 0) : tx.amountMinor
            let accountText = accountNames[tx.accountID] ?? ""
            let counterpartyText = tx.counterpartyAccountID.flatMap { accountNames[$0] } ?? ""
            let pendingMinor: Int64
            if tx.kind == .expense {
                let offset = refundOffsetsByTxID[tx.id] ?? 0
                pendingMinor = max(0, tx.reimbursableMinor - tx.reimbursedMinor - tx.writtenOffMinor - offset)
            } else {
                pendingMinor = 0
            }

            let fields = [
                escapeCSVField(dateText, neutralizeFormula: false),
                escapeCSVField(typeText, neutralizeFormula: false),
                escapeCSVField(categoryText, neutralizeFormula: true),
                formatPlainDecimal(amountMinor),
                formatPlainDecimal(tx.feeMinor),
                escapeCSVField(accountText, neutralizeFormula: true),
                escapeCSVField(counterpartyText, neutralizeFormula: true),
                escapeCSVField(tx.merchant ?? "", neutralizeFormula: true),
                escapeCSVField(tx.note ?? "", neutralizeFormula: true),
                formatPlainDecimal(pendingMinor),
                formatPlainDecimal(tx.reimbursedMinor),
                formatPlainDecimal(tx.writtenOffMinor),
                escapeCSVField(tx.spendIntent?.displayName ?? "", neutralizeFormula: false),
                escapeCSVField(verdictByTxID[tx.id]?.displayName ?? "", neutralizeFormula: false)
            ]
            lines.append(fields.joined(separator: ","))
        }

        var data = Data(utf8BOM)
        data.append(Data(lines.joined(separator: "\r\n").utf8))
        return data
    }

    public static func exportJSON(db: DatabaseManager, ledgerID: UUID) throws -> Data {
        let payload = try db.reader.read { rawDB -> LedgerExportPayload in
            let ledgerIDString = ledgerID.uuidString
            guard let ledger = try Ledger
                .filter(Column("id") == ledgerIDString && Column("deleted_at") == nil)
                .fetchOne(rawDB) else {
                throw BackupError.ioFailure("Ledger not found: \(ledgerIDString)")
            }

            let salaryRecords: [SalaryRecord]?
            if ledger.kind == .personal {
                salaryRecords = try SalaryRecord
                    .filter(Column("ledger_id") == ledgerIDString && Column("deleted_at") == nil)
                    .order(Column("year_month").asc, Column("id").asc)
                    .fetchAll(rawDB)
            } else {
                salaryRecords = nil
            }

            return try LedgerExportPayload(
                ledger: ledger,
                accounts: Account
                    .filter(Column("ledger_id") == ledgerIDString && Column("deleted_at") == nil)
                    .order(Column("sort_order").asc, Column("created_at").asc, Column("id").asc)
                    .fetchAll(rawDB),
                categories: Category
                    .filter(Column("ledger_id") == ledgerIDString && Column("deleted_at") == nil)
                    .order(Column("direction").asc, Column("sort_order").asc, Column("id").asc)
                    .fetchAll(rawDB),
                transactions: Transaction
                    .filter(Column("ledger_id") == ledgerIDString && Column("deleted_at") == nil)
                    .order(Column("occurred_at").asc, Column("created_at").asc, Column("id").asc)
                    .fetchAll(rawDB),
                splits: TransactionSplit
                    .filter(Column("ledger_id") == ledgerIDString && Column("deleted_at") == nil)
                    .order(Column("created_at").asc, Column("id").asc)
                    .fetchAll(rawDB),
                reimbursementLinks: ReimbursementLink
                    .filter(Column("ledger_id") == ledgerIDString && Column("deleted_at") == nil)
                    .order(Column("created_at").asc, Column("id").asc)
                    .fetchAll(rawDB),
                budgets: Budget
                    .filter(Column("ledger_id") == ledgerIDString && Column("deleted_at") == nil)
                    .order(Column("year_month").asc, Column("id").asc)
                    .fetchAll(rawDB),
                salaryRecords: salaryRecords
            )
        }

        do {
            return try prettySortedJSONData(for: payload)
        } catch {
            throw BackupError.ioFailure(error.localizedDescription)
        }
    }

    // MARK: - Helpers

    private static func loadAndValidateManifest(
        at bundleURL: URL,
        fileManager: FileManager
    ) throws -> (manifest: BackupManifest, sqliteURL: URL, jsonURL: URL) {
        var isBundleDir: ObjCBool = false
        guard fileManager.fileExists(atPath: bundleURL.path, isDirectory: &isBundleDir), isBundleDir.boolValue else {
            throw BackupError.missingPayload
        }

        let manifestURL = bundleURL.appendingPathComponent(manifestFileName)
        let sqliteURL = bundleURL.appendingPathComponent(sqliteFileName)
        let jsonURL = bundleURL.appendingPathComponent(jsonFileName)
        guard isRegularFile(at: manifestURL, fileManager: fileManager),
              isRegularFile(at: sqliteURL, fileManager: fileManager),
              isRegularFile(at: jsonURL, fileManager: fileManager) else {
            throw BackupError.missingPayload
        }

        let manifestData: Data
        do {
            manifestData = try Data(contentsOf: manifestURL)
        } catch {
            throw BackupError.ioFailure(error.localizedDescription)
        }

        let manifest: BackupManifest
        do {
            manifest = try JSONDecoder().decode(BackupManifest.self, from: manifestData)
        } catch {
            throw BackupError.invalidManifest
        }

        guard manifest.formatVersion == BackupManifest.currentFormatVersion else {
            throw BackupError.incompatibleFormatVersion
        }
        return (manifest, sqliteURL, jsonURL)
    }

    private static func verifyChecksumsAndSQLite(
        manifest: BackupManifest,
        stagedSQLiteURL: URL,
        jsonURL: URL
    ) throws {
        let actualSQLiteSHA256: String
        let actualJSONSHA256: String
        do {
            actualSQLiteSHA256 = try sha256Hex(of: stagedSQLiteURL)
            actualJSONSHA256 = try sha256Hex(of: jsonURL)
        } catch {
            throw BackupError.ioFailure(error.localizedDescription)
        }
        guard actualSQLiteSHA256 == manifest.sqliteSHA256,
              actualJSONSHA256 == manifest.jsonSHA256 else {
            throw BackupError.checksumMismatch
        }

        var config = Configuration()
        config.readonly = true
        do {
            let queue = try DatabaseQueue(path: stagedSQLiteURL.path, configuration: config)
            defer { try? queue.close() }

            let (integrityResults, tables) = try queue.read { db in
                let integrity = try String.fetchAll(db, sql: "PRAGMA integrity_check")
                let tables = Set(try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'"))
                return (integrity, tables)
            }
            guard integrityResults == ["ok"],
                  coreTables.allSatisfy({ tables.contains($0) }) else {
                throw BackupError.corruptSQLite
            }
            try queue.close()
        } catch let error as BackupError {
            throw error
        } catch {
            throw BackupError.corruptSQLite
        }
    }

    private static func copyRawSQLiteWithSidecars(
        from sourceURL: URL,
        to destinationURL: URL,
        fileManager: FileManager
    ) throws {
        try fileManager.copyItem(at: sourceURL, to: destinationURL)
        for suffix in ["-wal", "-shm", "-journal"] {
            let sidecarSourcePath = sourceURL.path + suffix
            guard fileManager.fileExists(atPath: sidecarSourcePath) else { continue }
            let sidecarDestURL = URL(fileURLWithPath: destinationURL.path + suffix)
            try fileManager.copyItem(at: URL(fileURLWithPath: sidecarSourcePath), to: sidecarDestURL)
        }
    }

    private static func fetchAppSchemaVersion(in db: Database) throws -> String {
        let hasMigrationsTable = try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'grdb_migrations')"
        ) ?? false
        guard hasMigrationsTable else { return "unknown" }
        return try String.fetchOne(
            db,
            sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid DESC LIMIT 1"
        ) ?? "unknown"
    }

    private static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: hashChunkSize), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func prettySortedJSONData<T: Encodable>(for value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    private static func isRegularFile(at url: URL, fileManager: FileManager) -> Bool {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let fileType = attrs[.type] as? FileAttributeType else {
            return false
        }
        return fileType == .typeRegular
    }

    private static func sanitizeFilenamePrefix(_ prefix: String) -> String {
        let cleaned = prefix
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return cleaned.isEmpty ? "jizhang" : cleaned
    }

    private static func timestampString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
        return formatter.string(from: date)
    }

    private static func localizedKind(_ kind: TransactionKind) -> String {
        switch kind {
        case .expense: "支出"
        case .income: "收入"
        case .transfer: "转账"
        case .refund: "退款"
        case .reimbursementSettlement: "报销到账"
        case .salaryCredit: "工资入账"
        case .balanceAdjustment: "余额调整"
        }
    }

    private static func formatPlainDecimal(_ minorUnits: Int64) -> String {
        let sign = minorUnits < 0 ? "-" : ""
        let magnitude = minorUnits.magnitude
        let major = magnitude / 100
        let minor = magnitude % 100
        let paddedMinor = minor < 10 ? "0\(minor)" : "\(minor)"
        return "\(sign)\(major).\(paddedMinor)"
    }

    private static func escapeCSVField(_ value: String, neutralizeFormula: Bool) -> String {
        var sanitized = value
        if neutralizeFormula, let first = sanitized.unicodeScalars.first {
            let formulaPrefixes: Set<UnicodeScalar> = ["=", "+", "-", "@", "\t", "\r"]
            if formulaPrefixes.contains(first) {
                sanitized = "'" + sanitized
            }
        }
        if sanitized.contains(",") || sanitized.contains("\"") || sanitized.contains("\n") || sanitized.contains("\r") {
            let doubled = sanitized.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(doubled)\""
        }
        return sanitized
    }
}
