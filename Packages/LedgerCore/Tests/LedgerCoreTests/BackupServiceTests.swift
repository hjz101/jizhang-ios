import CryptoKit
import Foundation
import GRDB
import Testing
@testable import LedgerCore

@Test func snapshotVerifyAndRestoreRoundTripPreservesAllData() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let liveDBURL = dir.appendingPathComponent("live.sqlite")
    let backupsDir = dir.appendingPathComponent("Backups")
    let restoreSafetyDir = dir.appendingPathComponent("RestoreSafety")

    var db = try DatabaseManager(path: liveDBURL.path, backupsDirectory: nil)
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let accountRepo = AccountRepository(database: db)
    let ledgerRepo = LedgerRepository(database: db)
    let txRepo = TransactionRepository(database: db)
    let salaryRepo = SalaryRepository(database: db)
    let budgetRepo = BudgetRepository(database: db)
    let workRepo = WorkLogRepository(database: db)

    let checking = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "招商银行储蓄卡",
            type: .debitCard,
            initialBalanceMinor: 100_000,
            actorID: ctx.userID
        )
    )
    let housingFund = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "公积金",
            type: .housingFund,
            initialBalanceMinor: 50_000,
            actorID: ctx.userID
        )
    )
    let expenseCategories = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense)
    let food = try #require(expenseCategories.first { $0.name == "餐饮" })
    let transport = try #require(expenseCategories.first { $0.name == "交通" })

    let nowMs: Int64 = 1_766_534_400_000
    _ = try txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: ctx.ledgerID,
            accountID: checking.id,
            amountMinor: 10_000,
            reimbursableMinor: 4_000,
            splits: [
                SplitInput(categoryID: food.id, amountMinor: 6_000, reimbursableMinor: 0, note: "午餐"),
                SplitInput(categoryID: transport.id, amountMinor: 4_000, reimbursableMinor: 4_000, note: "打车")
            ],
            occurredAtMs: nowMs,
            merchant: "测试商户",
            note: "拆分报销",
            actorID: ctx.userID
        )
    )
    _ = try salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: ctx.ledgerID,
            yearMonth: "2026-12",
            payDateMs: nowMs + 1_000,
            salaryAccountID: checking.id,
            housingFundAccountID: housingFund.id,
            baseSalaryMinor: 2_000_000,
            taxMinor: 100_000,
            socialSecurityMinor: 150_000,
            housingFundPersonalMinor: 200_000,
            housingFundCompanyMinor: 200_000,
            actorID: ctx.userID
        )
    )
    try budgetRepo.upsertBudget(
        Budget(
            ledgerID: ctx.ledgerID,
            categoryID: food.id,
            period: .monthly,
            yearMonth: "2026-12",
            limitMinor: 300_000,
            createdBy: ctx.userID,
            updatedBy: ctx.userID,
            createdAt: nowMs,
            updatedAt: nowMs
        ),
        actorID: ctx.userID
    )
    try db.writer.write { rawDB in
        try rawDB.execute(
            sql: """
            INSERT INTO recurring_rules (
                id, ledger_id, title, kind, frequency, interval_count, next_due_at, anchor_day,
                amount_minor, currency_code, account_id, category_id, auto_post, is_active,
                created_by, updated_by, created_at, updated_at, sync_version
            ) VALUES (?, ?, '房租', 'expense', 'monthly', 1, ?, 31, 500000, 'CNY', ?, ?, 0, 1, ?, ?, ?, ?, 0)
            """,
            arguments: [
                UUID().uuidString, ctx.ledgerID.uuidString, nowMs + 86_400_000,
                checking.id.uuidString, food.id.uuidString, ctx.userID.uuidString, ctx.userID.uuidString,
                nowMs, nowMs
            ]
        )
    }

    let workProfile = try workRepo.createProfile(
        CreateWorkProfileInput(
            ledgerID: ctx.ledgerID,
            name: "研发主业",
            payMode: .monthly,
            monthlySalaryMinor: 1_740_000,
            defaultOvertimeMultiplierBps: 150,
            defaultAccountID: checking.id
        )
    )
    let workLog = try workRepo.upsertLog(
        UpsertWorkLogInput(
            profileID: workProfile.id,
            workDate: "2026-12-24",
            regularMinutes: 480,
            overtimeMinutes: 60,
            note: "发版值班"
        )
    )

    let originalBalances = try accountRepo.listAccountBalances(ledgerID: ctx.ledgerID)
    let originalTxCount = try db.reader.read { rawDB in
        try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM transactions WHERE deleted_at IS NULL") ?? 0
    }
    let originalSalaryCount = try salaryRepo.listSalaryRecords(ledgerID: ctx.ledgerID).count

    let bundleURL = try BackupService.createSnapshot(
        db: db,
        destinationFolder: backupsDir,
        filenamePrefix: "jizhang"
    )
    #expect(bundleURL.pathExtension == "jizhangbackup")
    #expect(FileManager.default.fileExists(atPath: bundleURL.appendingPathComponent("database.sqlite").path))
    #expect(FileManager.default.fileExists(atPath: bundleURL.appendingPathComponent("export.json").path))
    #expect(FileManager.default.fileExists(atPath: bundleURL.appendingPathComponent("manifest.json").path))

    let verified = try BackupService.verifyBackup(at: bundleURL)
    #expect(verified.formatVersion == BackupManifest.currentFormatVersion)
    #expect(verified.ledgerCount == 1)
    #expect(verified.transactionCount == originalTxCount)
    #expect(verified.sqliteSHA256.count == 64)
    #expect(verified.jsonSHA256.count == 64)

    let snapshotJSON = try Data(contentsOf: bundleURL.appendingPathComponent("export.json"))
    let snapshotPayload = try JSONDecoder().decode(SnapshotExportPayload.self, from: snapshotJSON)
    #expect(snapshotPayload.ledgers.count == 1)
    #expect(snapshotPayload.recurringRules.count == 1)
    #expect(snapshotPayload.recurringRules[0].anchorDay == 31)
    #expect(snapshotPayload.salaryRecords.count == 1)
    #expect(snapshotPayload.budgets.count == 1)
    #expect(snapshotPayload.transactionSplits.count == 2)
    #expect(snapshotPayload.workProfiles == [workProfile])
    #expect(snapshotPayload.workLogs == [workLog])

    // Pre-v5 JSON export without work_profiles / work_logs still decodes cleanly.
    var legacySnapshotDict = try #require(
        JSONSerialization.jsonObject(with: snapshotJSON) as? [String: Any]
    )
    legacySnapshotDict.removeValue(forKey: "work_profiles")
    legacySnapshotDict.removeValue(forKey: "work_logs")
    let legacySnapshotData = try JSONSerialization.data(withJSONObject: legacySnapshotDict)
    let decodedLegacySnapshot = try JSONDecoder().decode(SnapshotExportPayload.self, from: legacySnapshotData)
    #expect(decodedLegacySnapshot.workProfiles == nil)
    #expect(decodedLegacySnapshot.workLogs == nil)

    // Pre-v4 JSON exports without anchor_day still decode cleanly.
    var legacyRuleJSON = try #require(
        try JSONEncoder().encode(snapshotPayload.recurringRules[0]) as Data?
    )
    var legacyRuleDict = try #require(
        JSONSerialization.jsonObject(with: legacyRuleJSON) as? [String: Any]
    )
    legacyRuleDict.removeValue(forKey: "anchor_day")
    legacyRuleJSON = try JSONSerialization.data(withJSONObject: legacyRuleDict)
    let decodedLegacyRule = try JSONDecoder().decode(RecurringRuleSnapshot.self, from: legacyRuleJSON)
    #expect(decodedLegacyRule.anchorDay == nil)

    // Mutate live DB after snapshot so restore proves rollback to exact snapshot state.
    _ = try txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: ctx.ledgerID,
            accountID: checking.id,
            categoryID: food.id,
            amountMinor: 55_555,
            occurredAtMs: nowMs + 2_000,
            note: "快照后新增",
            actorID: ctx.userID
        )
    )
    let mutatedTxCount = try db.reader.read { rawDB in
        try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM transactions WHERE deleted_at IS NULL") ?? 0
    }
    #expect(mutatedTxCount == originalTxCount + 1)

    // Close active writer before replacing live DB file.
    try db.writer.close()

    let restoredManifest = try BackupService.restoreBackup(
        from: bundleURL,
        to: liveDBURL,
        backupsDirectory: restoreSafetyDir
    )
    #expect(restoredManifest == verified)

    // Safety copy of mutated pre-restore DB must exist and contain mutated row count.
    let safetyFiles = try FileManager.default.contentsOfDirectory(
        at: restoreSafetyDir,
        includingPropertiesForKeys: nil
    )
    #expect(safetyFiles.count == 1)
    #expect(safetyFiles[0].lastPathComponent.hasPrefix("pre-restore-"))
    let safetyQueue = try DatabaseQueue(path: safetyFiles[0].path)
    let safetyTxCount = try safetyQueue.read { rawDB in
        try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM transactions WHERE deleted_at IS NULL") ?? 0
    }
    try safetyQueue.close()
    #expect(safetyTxCount == mutatedTxCount)

    // Reopen live DB and assert exact original state.
    db = try DatabaseManager(path: liveDBURL.path, backupsDirectory: nil)
    let restoredAccountRepo = AccountRepository(database: db)
    let restoredSalaryRepo = SalaryRepository(database: db)
    let restoredBalances = try restoredAccountRepo.listAccountBalances(ledgerID: ctx.ledgerID)
    let restoredTxCount = try db.reader.read { rawDB in
        try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM transactions WHERE deleted_at IS NULL") ?? 0
    }
    let restoredSalaryCount = try restoredSalaryRepo.listSalaryRecords(ledgerID: ctx.ledgerID).count
    let restoredWorkRepo = WorkLogRepository(database: db)
    let restoredWorkProfiles = try restoredWorkRepo.listProfiles(ledgerID: ctx.ledgerID)
    let restoredWorkLogs = try restoredWorkRepo.listLogs(profileID: workProfile.id)
    #expect(restoredBalances == originalBalances)
    #expect(restoredTxCount == originalTxCount)
    #expect(restoredSalaryCount == originalSalaryCount)
    #expect(restoredWorkProfiles == [workProfile])
    #expect(restoredWorkLogs == [workLog])
}

@Test func restoreRejectsTamperedOrMissingFilesWithoutTouchingLiveDB() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let liveDBURL = dir.appendingPathComponent("live.sqlite")
    let backupsDir = dir.appendingPathComponent("Backups")
    let safetyDir = dir.appendingPathComponent("Safety")

    var db = try DatabaseManager(path: liveDBURL.path, backupsDirectory: nil)
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let accountRepo = AccountRepository(database: db)
    let txRepo = TransactionRepository(database: db)
    let cash = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "现金",
            type: .cash,
            initialBalanceMinor: 50_000,
            actorID: ctx.userID
        )
    )
    let validBundle = try BackupService.createSnapshot(db: db, destinationFolder: backupsDir)

    // Add a live marker transaction that must survive every rejected restore.
    _ = try txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: ctx.ledgerID,
            accountID: cash.id,
            amountMinor: 1_234,
            occurredAtMs: 1_766_534_400_000,
            note: "live-marker",
            actorID: ctx.userID
        )
    )
    try db.writer.close()

    func cloneBundle(named name: String) throws -> URL {
        let dest = dir.appendingPathComponent("\(name).jizhangbackup")
        try FileManager.default.copyItem(at: validBundle, to: dest)
        return dest
    }

    func rewriteManifest(in bundle: URL, mutate: (inout BackupManifest) -> Void) throws {
        let manifestURL = bundle.appendingPathComponent("manifest.json")
        var manifest = try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: manifestURL))
        mutate(&manifest)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
    }

    func sha256Hex(of url: URL) throws -> String {
        let digest = SHA256.hash(data: try Data(contentsOf: url))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // 1. Flip 1 byte in database.sqlite -> checksumMismatch.
    let flippedSQLite = try cloneBundle(named: "flipped-sqlite")
    let sqliteURL = flippedSQLite.appendingPathComponent("database.sqlite")
    var sqliteBytes = try Data(contentsOf: sqliteURL)
    sqliteBytes[sqliteBytes.count - 1] ^= 0xFF
    try sqliteBytes.write(to: sqliteURL)
    #expect(throws: BackupError.checksumMismatch) {
        _ = try BackupService.restoreBackup(from: flippedSQLite, to: liveDBURL, backupsDirectory: safetyDir)
    }

    // 2. Flip 1 byte in export.json -> checksumMismatch.
    let flippedJSON = try cloneBundle(named: "flipped-json")
    let jsonURL = flippedJSON.appendingPathComponent("export.json")
    var jsonBytes = try Data(contentsOf: jsonURL)
    jsonBytes[0] ^= 0x01
    try jsonBytes.write(to: jsonURL)
    #expect(throws: BackupError.checksumMismatch) {
        _ = try BackupService.restoreBackup(from: flippedJSON, to: liveDBURL, backupsDirectory: safetyDir)
    }

    // 3. Delete database.sqlite -> missingPayload.
    let missingSQLite = try cloneBundle(named: "missing-sqlite")
    try FileManager.default.removeItem(at: missingSQLite.appendingPathComponent("database.sqlite"))
    #expect(throws: BackupError.missingPayload) {
        _ = try BackupService.restoreBackup(from: missingSQLite, to: liveDBURL, backupsDirectory: safetyDir)
    }

    // 4. Delete manifest.json -> missingPayload.
    let missingManifest = try cloneBundle(named: "missing-manifest")
    try FileManager.default.removeItem(at: missingManifest.appendingPathComponent("manifest.json"))
    #expect(throws: BackupError.missingPayload) {
        _ = try BackupService.restoreBackup(from: missingManifest, to: liveDBURL, backupsDirectory: safetyDir)
    }

    // 5. Corrupt SQLite bytes with matching SHA-256 -> corruptSQLite.
    let corruptSQLite = try cloneBundle(named: "corrupt-sqlite")
    let corruptFile = corruptSQLite.appendingPathComponent("database.sqlite")
    try Data("not a valid sqlite database".utf8).write(to: corruptFile)
    let corruptDigest = try sha256Hex(of: corruptFile)
    try rewriteManifest(in: corruptSQLite) { manifest in
        manifest = BackupManifest(
            formatVersion: manifest.formatVersion,
            createdAtMs: manifest.createdAtMs,
            appSchemaVersion: manifest.appSchemaVersion,
            ledgerCount: manifest.ledgerCount,
            transactionCount: manifest.transactionCount,
            sqliteSHA256: corruptDigest,
            jsonSHA256: manifest.jsonSHA256
        )
    }
    #expect(throws: BackupError.corruptSQLite) {
        _ = try BackupService.restoreBackup(from: corruptSQLite, to: liveDBURL, backupsDirectory: safetyDir)
    }

    // 6. Valid SQLite missing core tables with matching SHA-256 -> corruptSQLite.
    let emptySchemaBundle = try cloneBundle(named: "empty-schema")
    let emptySchemaFile = emptySchemaBundle.appendingPathComponent("database.sqlite")
    try FileManager.default.removeItem(at: emptySchemaFile)
    let emptyQueue = try DatabaseQueue(path: emptySchemaFile.path)
    try emptyQueue.write { rawDB in
        try rawDB.execute(sql: "CREATE TABLE unrelated (id INTEGER PRIMARY KEY)")
    }
    try emptyQueue.close()
    let emptyDigest = try sha256Hex(of: emptySchemaFile)
    try rewriteManifest(in: emptySchemaBundle) { manifest in
        manifest = BackupManifest(
            formatVersion: manifest.formatVersion,
            createdAtMs: manifest.createdAtMs,
            appSchemaVersion: manifest.appSchemaVersion,
            ledgerCount: manifest.ledgerCount,
            transactionCount: manifest.transactionCount,
            sqliteSHA256: emptyDigest,
            jsonSHA256: manifest.jsonSHA256
        )
    }
    #expect(throws: BackupError.corruptSQLite) {
        _ = try BackupService.restoreBackup(from: emptySchemaBundle, to: liveDBURL, backupsDirectory: safetyDir)
    }

    // 7. Incompatible format version -> incompatibleFormatVersion.
    let futureVersion = try cloneBundle(named: "future-version")
    try rewriteManifest(in: futureVersion) { manifest in
        manifest = BackupManifest(
            formatVersion: 99,
            createdAtMs: manifest.createdAtMs,
            appSchemaVersion: manifest.appSchemaVersion,
            ledgerCount: manifest.ledgerCount,
            transactionCount: manifest.transactionCount,
            sqliteSHA256: manifest.sqliteSHA256,
            jsonSHA256: manifest.jsonSHA256
        )
    }
    #expect(throws: BackupError.incompatibleFormatVersion) {
        _ = try BackupService.restoreBackup(from: futureVersion, to: liveDBURL, backupsDirectory: safetyDir)
    }

    // 8. Invalid manifest JSON -> invalidManifest.
    let badManifest = try cloneBundle(named: "bad-manifest")
    try Data("{not-json".utf8).write(to: badManifest.appendingPathComponent("manifest.json"))
    #expect(throws: BackupError.invalidManifest) {
        _ = try BackupService.restoreBackup(from: badManifest, to: liveDBURL, backupsDirectory: safetyDir)
    }

    // Safety directory must not even have been created, and live DB marker must be intact.
    #expect(!FileManager.default.fileExists(atPath: safetyDir.path))
    db = try DatabaseManager(path: liveDBURL.path, backupsDirectory: nil)
    let markerNotes = try db.reader.read { rawDB in
        try String.fetchAll(rawDB, sql: "SELECT note FROM transactions WHERE note = 'live-marker' AND deleted_at IS NULL")
    }
    #expect(markerNotes == ["live-marker"])
}

@Test func rotateSnapshotsKeepsNewestTenOnly() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let unrelatedFile = dir.appendingPathComponent("keep-me.txt")
    try Data("untouched".utf8).write(to: unrelatedFile)

    let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
    var createdNames: [String] = []
    for index in 1...12 {
        let day = String(format: "%02d", index)
        let name = "jizhang-202612\(day)T000000000Z-S\(day).jizhangbackup"
        let bundleURL = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: bundleURL.appendingPathComponent("manifest.json"))
        try FileManager.default.setAttributes(
            [.modificationDate: baseDate.addingTimeInterval(TimeInterval(index * 60))],
            ofItemAtPath: bundleURL.path
        )
        createdNames.append(name)
    }

    try BackupService.rotateSnapshots(in: dir, keepNewest: 10)

    let remaining = try FileManager.default.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
    )
    let remainingBundles = remaining
        .filter { $0.pathExtension == "jizhangbackup" }
        .map(\.lastPathComponent)
        .sorted()
    #expect(remainingBundles == Array(createdNames.dropFirst(2)))
    #expect(FileManager.default.fileExists(atPath: unrelatedFile.path))
}

@Test func csvAndJsonExportProduceValidUTF8WithChineseHeaders() throws {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let accountRepo = AccountRepository(database: db)
    let ledgerRepo = LedgerRepository(database: db)
    let txRepo = TransactionRepository(database: db)
    let salaryRepo = SalaryRepository(database: db)
    let budgetRepo = BudgetRepository(database: db)

    let card = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "工资卡",
            type: .debitCard,
            initialBalanceMinor: 100_000,
            actorID: ctx.userID
        )
    )
    let wallet = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "支付宝",
            type: .digitalWallet,
            initialBalanceMinor: 0,
            actorID: ctx.userID
        )
    )
    let expenseCategories = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense)
    let food = try #require(expenseCategories.first { $0.name == "餐饮" })
    let transport = try #require(expenseCategories.first { $0.name == "交通" })

    let ts: Int64 = 1_766_534_400_000
    _ = try txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: ctx.ledgerID,
            accountID: card.id,
            categoryID: food.id,
            amountMinor: 1_234,
            occurredAtMs: ts,
            merchant: "=SUM(A1:A2)",
            note: "午饭, \"加蛋\"\n换行",
            actorID: ctx.userID
        )
    )
    let reimbExpense = try txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: ctx.ledgerID,
            accountID: card.id,
            amountMinor: 10_000,
            reimbursableMinor: 8_000,
            splits: [
                SplitInput(categoryID: food.id, amountMinor: 4_000, reimbursableMinor: 2_000),
                SplitInput(categoryID: transport.id, amountMinor: 6_000, reimbursableMinor: 6_000)
            ],
            occurredAtMs: ts + 1_000,
            merchant: "差旅",
            actorID: ctx.userID
        )
    )
    _ = try txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: reimbExpense.id,
            parentSplitID: reimbExpense.splits[1].id,
            accountID: card.id,
            amountMinor: 1_000,
            reimbursableOffsetMinor: 1_000,
            occurredAtMs: ts + 2_000,
            actorID: ctx.userID
        )
    )
    _ = try txRepo.settleReimbursements(
        SettleReimbursementsInput(
            ledgerID: ctx.ledgerID,
            accountID: card.id,
            allocations: [ReimbursementAllocationInput(expenseID: reimbExpense.id, settledMinor: 2_500)],
            occurredAtMs: ts + 3_000,
            actorID: ctx.userID
        )
    )
    _ = try txRepo.createTransfer(
        CreateTransferInput(
            ledgerID: ctx.ledgerID,
            fromAccountID: card.id,
            toAccountID: wallet.id,
            amountMinor: 5_000,
            feeMinor: 50,
            occurredAtMs: ts + 4_000,
            actorID: ctx.userID
        )
    )
    _ = try accountRepo.recordBalanceAdjustment(
        ledgerID: ctx.ledgerID,
        accountID: wallet.id,
        targetBalanceMinor: 4_500,
        subtype: .calibration,
        occurredAtMs: ts + 5_000,
        note: "校准",
        actorID: ctx.userID
    )
    try budgetRepo.upsertBudget(
        Budget(
            ledgerID: ctx.ledgerID,
            categoryID: nil,
            period: .monthly,
            yearMonth: "2026-12",
            limitMinor: 500_000,
            createdBy: ctx.userID,
            updatedBy: ctx.userID,
            createdAt: ts,
            updatedAt: ts
        ),
        actorID: ctx.userID
    )
    _ = try salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: ctx.ledgerID,
            yearMonth: "2026-12",
            payDateMs: ts + 6_000,
            salaryAccountID: card.id,
            baseSalaryMinor: 1_000_000,
            actorID: ctx.userID
        )
    )

    let csvData = try BackupService.exportCSV(db: db, ledgerID: ctx.ledgerID)
    #expect(Array(csvData.prefix(3)) == [0xEF, 0xBB, 0xBF])

    let csvText = try #require(String(data: csvData.dropFirst(3), encoding: .utf8))
    let expectedHeader = "日期,类型,分类,金额,手续费,账户,对方账户,商户,备注,待报销,已报销,已核销放弃"
    #expect(csvText.hasPrefix(expectedHeader))
    #expect(csvText.contains(",支出,餐饮,12.34,0.00,工资卡,,'=SUM(A1:A2),\"午饭, \"\"加蛋\"\"\n换行\",0.00,0.00,0.00"))
    // Pending reimbursable = 80.00 - 10.00 (refund offset) - 25.00 (settled) = 45.00
    #expect(csvText.contains("餐饮 / 交通,100.00,0.00,工资卡,,差旅,,45.00,25.00,0.00"))
    #expect(csvText.contains(",转账,,50.00,0.50,工资卡,支付宝,"))
    #expect(csvText.contains(",余额调整,,-5.00,0.00,支付宝,,"))

    let jsonData = try BackupService.exportJSON(db: db, ledgerID: ctx.ledgerID)
    let decoded = try JSONDecoder().decode(LedgerExportPayload.self, from: jsonData)
    #expect(decoded.ledger.id == ctx.ledgerID)
    #expect(decoded.accounts.count == 3)
    #expect(decoded.transactions.contains { $0.amountMinor == 1_234 })
    #expect(decoded.splits.count == 2)
    #expect(decoded.reimbursementLinks.count == 1)
    #expect(decoded.budgets.count == 1)
    #expect(decoded.salaryRecords?.count == 1)

    // Non-personal ledger must omit salary_records from JSON export.
    let sharedLedger = try ledgerRepo.createLedger(
        name: "情侣账本",
        kind: .sharedReserved,
        ownerID: ctx.userID
    )
    let sharedJSON = try BackupService.exportJSON(db: db, ledgerID: sharedLedger.id)
    let sharedText = try #require(String(data: sharedJSON, encoding: .utf8))
    #expect(!sharedText.contains("salary_records"))
    let sharedDecoded = try JSONDecoder().decode(LedgerExportPayload.self, from: sharedJSON)
    #expect(sharedDecoded.salaryRecords == nil)
}

@Test func localOnlySyncAdapterReturnsEmptyResults() async throws {
    let adapter: any SyncAdapter = LocalOnlySyncAdapter()
    #expect(adapter.adapterID == "local_only")

    let ledgerID = UUID()
    let sampleChange = OutboxChange(
        id: UUID(),
        ledgerID: ledgerID,
        entityType: .transaction,
        entityID: UUID(),
        operation: .insert,
        payloadJSON: "{\"id\":\"1\"}",
        createdAt: 1_766_534_400_000,
        attemptCount: 0,
        lastError: nil,
        syncedAt: nil
    )

    let roundTripped = try JSONDecoder().decode(
        OutboxChange.self,
        from: JSONEncoder().encode(sampleChange)
    )
    #expect(roundTripped == sampleChange)

    let pushResult = try await adapter.push(ledgerID: ledgerID, changes: [sampleChange])
    #expect(pushResult == SyncPushResult(acknowledgedChangeIDs: [], newCursor: nil))

    let pullResult = try await adapter.pull(ledgerID: ledgerID, since: "cursor-1")
    #expect(pullResult == SyncPullResult(remoteChanges: [], nextCursor: nil))
}

@Test func restoreRecoversOverCorruptLiveDBAndPreservesForensicCopy() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let liveDBURL = dir.appendingPathComponent("live.sqlite")
    let backupsDir = dir.appendingPathComponent("Backups")
    let safetyDir = dir.appendingPathComponent("Safety")

    var db = try DatabaseManager(path: liveDBURL.path, backupsDirectory: nil)
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let accountRepo = AccountRepository(database: db)
    let cash = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "应急现金",
            type: .cash,
            initialBalanceMinor: 88_800,
            actorID: ctx.userID
        )
    )
    let validBundle = try BackupService.createSnapshot(db: db, destinationFolder: backupsDir)
    try db.writer.close()

    // Overwrite live DB with garbage bytes and attach a stale WAL sidecar to simulate severe corruption.
    let garbageBytes = Data((0..<256).map { UInt8(($0 * 37) & 0xFF) })
    let staleWALBytes = Data("corrupt-wal-forensics".utf8)
    try garbageBytes.write(to: liveDBURL, options: .atomic)
    let liveWALURL = URL(fileURLWithPath: liveDBURL.path + "-wal")
    try staleWALBytes.write(to: liveWALURL, options: .atomic)

    let restoredManifest = try BackupService.restoreBackup(
        from: validBundle,
        to: liveDBURL,
        backupsDirectory: safetyDir
    )
    #expect(restoredManifest.ledgerCount == 1)
    #expect(!FileManager.default.fileExists(atPath: liveWALURL.path))

    let safetyFiles = try FileManager.default.contentsOfDirectory(
        at: safetyDir,
        includingPropertiesForKeys: nil
    )
    let rawSQLiteSafety = try #require(
        safetyFiles.first { $0.lastPathComponent.hasPrefix("pre-restore-corrupt-") && $0.pathExtension == "sqlite" }
    )
    let rawWALSafety = URL(fileURLWithPath: rawSQLiteSafety.path + "-wal")
    #expect(try Data(contentsOf: rawSQLiteSafety) == garbageBytes)
    #expect(try Data(contentsOf: rawWALSafety) == staleWALBytes)

    db = try DatabaseManager(path: liveDBURL.path, backupsDirectory: nil)
    let restoredBalances = try AccountRepository(database: db).listAccountBalances(ledgerID: ctx.ledgerID)
    let restoredCash = try #require(restoredBalances.first { $0.account.id == cash.id })
    #expect(restoredCash.balanceMinor == 88_800)
}

@Test func verifyBackupRejectsSymlinkedSQLitePayload() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let liveDBURL = dir.appendingPathComponent("live.sqlite")
    let backupsDir = dir.appendingPathComponent("Backups")
    let outsideSQLiteURL = dir.appendingPathComponent("outside.sqlite")

    let db = try DatabaseManager(path: liveDBURL.path, backupsDirectory: nil)
    _ = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let validBundle = try BackupService.createSnapshot(db: db, destinationFolder: backupsDir)
    try db.writer.close()

    let symlinkBundle = dir.appendingPathComponent("symlinked.jizhangbackup")
    try FileManager.default.copyItem(at: validBundle, to: symlinkBundle)
    let bundledSQLiteURL = symlinkBundle.appendingPathComponent("database.sqlite")
    try FileManager.default.moveItem(at: bundledSQLiteURL, to: outsideSQLiteURL)
    try FileManager.default.createSymbolicLink(at: bundledSQLiteURL, withDestinationURL: outsideSQLiteURL)

    #expect(throws: BackupError.missingPayload) {
        _ = try BackupService.verifyBackup(at: symlinkBundle)
    }
    #expect(throws: BackupError.missingPayload) {
        _ = try BackupService.restoreBackup(
            from: symlinkBundle,
            to: liveDBURL,
            backupsDirectory: dir.appendingPathComponent("Safety")
        )
    }
}
