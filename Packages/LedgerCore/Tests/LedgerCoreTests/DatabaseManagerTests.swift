import Foundation
import GRDB
import Testing
@testable import LedgerCore

@Test func moneyParsesAndFormatsExactMinorUnits() throws {
    #expect(try Money.parseMinorUnits("12.34") == 1234)
    #expect(try Money.parseMinorUnits("0.01") == 1)
    #expect(try Money.parseMinorUnits("100") == 10000)
    #expect(try Money.parseMinorUnits("-5.00") == -500)
    #expect(try Money.parseMinorUnits("92233720368547758.07") == Int64.max)
    #expect(try Money.parseMinorUnits("-92233720368547758.08") == Int64.min)
    #expect(Money.format(1234) == "¥12.34")
    #expect(Money.format(-500) == "-¥5.00")
    #expect(Money.format(1234, showSign: true) == "+¥12.34")
    #expect(Money.format(0, showSign: true) == "¥0.00")
    #expect(Money.format(Int64.min) == "-¥92233720368547758.08")
    #expect(throws: MoneyError.self) { _ = try Money.parseMinorUnits("12.345") }
    #expect(throws: MoneyError.self) { _ = try Money.parseMinorUnits("12.34abc") }
    #expect(throws: MoneyError.self) { _ = try Money.parseMinorUnits("NaN") }
    #expect(throws: MoneyError.self) { _ = try Money.parseMinorUnits("92233720368547758.08") }
}

@Test func databaseCreatesAllSixteenTablesAndSeedsPersonalLedger() throws {
    let db = try DatabaseManager.inMemory()
    let userID = UUID()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: userID)
    let ctx2 = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    #expect(ctx == ctx2)
    #expect(ctx.userID == userID)

    let tables = try db.reader.read { db in
        try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
    }
    for expected in [
        "ledgers", "ledger_members", "accounts", "categories", "transactions",
        "transaction_splits", "reimbursement_links", "salary_profiles", "salary_records",
        "budgets", "recurring_rules", "import_batches", "merchant_category_rules",
        "sync_outbox", "sync_cursors", "sync_conflicts"
    ] {
        #expect(tables.contains(expected))
    }
    #expect(ctx.ledgerID != UUID(uuidString: "00000000-0000-0000-0000-000000000000"))

    let counts = try db.reader.read { db in
        (
            ledgers: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ledgers") ?? 0,
            members: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ledger_members") ?? 0,
            receivables: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM accounts WHERE account_type = 'receivable'") ?? 0,
            categories: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM categories") ?? 0,
            txColumns: try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('transactions')"),
            splitColumns: try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('transaction_splits')"),
            accountColumns: try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('accounts')")
        )
    }
    #expect(counts.ledgers == 1)
    #expect(counts.members == 1)
    #expect(counts.receivables == 1)
    #expect(counts.categories == 13)
    #expect(counts.txColumns.contains("salary_component"))
    #expect(counts.txColumns.contains("signed_delta_minor"))
    #expect(counts.txColumns.contains("adjustment_subtype"))
    #expect(counts.txColumns.contains("parent_split_id"))
    #expect(counts.txColumns.contains("refund_reimbursable_offset_minor"))
    #expect(counts.txColumns.contains("written_off_minor"))
    #expect(counts.txColumns.contains("written_off_at"))
    #expect(counts.splitColumns.contains("reimbursable_minor"))
    #expect(counts.accountColumns.contains("repayment_day_value"))
    #expect(counts.accountColumns.contains("repayment_rule_type"))
}

@Test func preMigrationSnapshotCreatedBeforePendingMigrations() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dbURL = dir.appendingPathComponent("ledger.sqlite")
    let backupDir = dir.appendingPathComponent("Backups")
    // Create pre-existing non-empty SQLite file with user_version = 0 so migration triggers snapshot
    _ = try DatabaseQueue(path: dbURL.path)
    _ = try DatabaseManager(path: dbURL.path, backupsDirectory: backupDir)
    let snapshots = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
    #expect(snapshots.count == 1)
    #expect(snapshots[0].lastPathComponent.hasPrefix("pre-migration-"))

    // Reopening an already-migrated DB must not create another snapshot.
    _ = try DatabaseManager(path: dbURL.path, backupsDirectory: backupDir)
    let snapshotsAfterReopen = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
    #expect(snapshotsAfterReopen.count == 1)
}

@Test func brandNewDatabaseSkipsSnapshotAndPendingMigrationPrunesBeyondFive() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let freshURL = dir.appendingPathComponent("fresh.sqlite")
    let freshBackups = dir.appendingPathComponent("FreshBackups")
    let freshDB = try DatabaseManager(path: freshURL.path, backupsDirectory: freshBackups)
    #expect(!FileManager.default.fileExists(atPath: freshBackups.path))

    // Online backupSQLite produces a readable copy containing seeded rows.
    let ctx = try freshDB.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let copyURL = dir.appendingPathComponent("copy.sqlite")
    try freshDB.backupSQLite(to: copyURL)
    let copyQueue = try DatabaseQueue(path: copyURL.path)
    let ledgerCount = try copyQueue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ledgers WHERE id = ?", arguments: [ctx.ledgerID.uuidString])
    }
    #expect(ledgerCount == 1)

    // Pre-populate 5 older snapshots and ensure a pending migration keeps only the 5 newest.
    let legacyURL = dir.appendingPathComponent("legacy.sqlite")
    let pruneBackups = dir.appendingPathComponent("PruneBackups")
    try FileManager.default.createDirectory(at: pruneBackups, withIntermediateDirectories: true)
    let oldestURL = pruneBackups.appendingPathComponent("pre-migration-20200101T000000000Z-OLD0.sqlite")
    let baseDate = Date(timeIntervalSince1970: 1_577_836_800)
    for i in 0..<5 {
        let name = i == 0 ? oldestURL.lastPathComponent : "pre-migration-2020010\(i + 1)T000000000Z-SEED\(i).sqlite"
        let fileURL = pruneBackups.appendingPathComponent(name)
        FileManager.default.createFile(atPath: fileURL.path, contents: Data("x".utf8))
        try FileManager.default.setAttributes(
            [.modificationDate: baseDate.addingTimeInterval(TimeInterval(i * 60))],
            ofItemAtPath: fileURL.path
        )
    }

    let legacyQueue = try DatabaseQueue(path: legacyURL.path)
    try legacyQueue.write { db in
        try db.execute(sql: "CREATE TABLE legacy_note (id INTEGER PRIMARY KEY, body TEXT)")
        try db.execute(sql: "INSERT INTO legacy_note (body) VALUES ('keep-me')")
    }
    try legacyQueue.close()

    _ = try DatabaseManager(path: legacyURL.path, backupsDirectory: pruneBackups)
    let remaining = try FileManager.default.contentsOfDirectory(at: pruneBackups, includingPropertiesForKeys: nil)
    #expect(remaining.count == 5)
    #expect(!FileManager.default.fileExists(atPath: oldestURL.path))

    let newestSnapshot = remaining.max { $0.lastPathComponent < $1.lastPathComponent }!
    let snapQueue = try DatabaseQueue(path: newestSnapshot.path)
    let preserved = try snapQueue.read { db in
        try String.fetchOne(db, sql: "SELECT body FROM legacy_note LIMIT 1")
    }
    #expect(preserved == "keep-me")
}

@Test func outboxWriterRejectsPrivateEntityTypesAndRecordsAllowlistedOnes() throws {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let txID = UUID()

    try db.writer.write { db in
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: txID,
            ledgerID: ctx.ledgerID,
            operation: .insert,
            payloadJSON: "{\"id\":\"\(txID.uuidString)\"}",
            nowMs: 1_700_000_000_000
        )
    }

    let recorded = try db.reader.read { db in
        try String.fetchAll(db, sql: "SELECT entity_type FROM sync_outbox WHERE entity_id = ?", arguments: [txID.uuidString])
    }
    #expect(recorded == ["transaction"])

    // Defense-in-depth SQLite CHECK rejects private entity types even if raw SQL is executed.
    #expect(throws: DatabaseError.self) {
        try db.writer.write { db in
            try db.execute(
                sql: """
                INSERT INTO sync_outbox (id, ledger_id, entity_type, entity_id, operation, payload_json, created_at)
                VALUES (?, ?, 'salary_record', ?, 'insert', '{}', 1)
                """,
                arguments: [UUID().uuidString, ctx.ledgerID.uuidString, UUID().uuidString]
            )
        }
    }
}

@Test func externalTransactionUniquePartialIndexAllowsReimportAfterSoftDelete() throws {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let now: Int64 = 1_700_000_000_000

    try db.writer.write { db in
        let id1 = UUID().uuidString
        try db.execute(
            sql: """
            INSERT INTO transactions (
                id, ledger_id, kind, amount_minor, occurred_at, account_id,
                external_source, external_tx_id,
                created_by, updated_by, created_at, updated_at
            ) VALUES (?, ?, 'expense', 1000, ?, ?, 'wechat', 'wx-123', ?, ?, ?, ?)
            """,
            arguments: [id1, ctx.ledgerID.uuidString, now, ctx.receivableAccountID.uuidString, ctx.userID.uuidString, ctx.userID.uuidString, now, now]
        )
        // Duplicate active external tx must fail.
        do {
            try db.execute(
                sql: """
                INSERT INTO transactions (
                    id, ledger_id, kind, amount_minor, occurred_at, account_id,
                    external_source, external_tx_id,
                    created_by, updated_by, created_at, updated_at
                ) VALUES (?, ?, 'expense', 1000, ?, ?, 'wechat', 'wx-123', ?, ?, ?, ?)
                """,
                arguments: [UUID().uuidString, ctx.ledgerID.uuidString, now, ctx.receivableAccountID.uuidString, ctx.userID.uuidString, ctx.userID.uuidString, now, now]
            )
            Issue.record("Expected unique constraint violation for duplicate active external_tx_id")
        } catch let error as DatabaseError {
            #expect(error.resultCode == .SQLITE_CONSTRAINT)
        }

        // Soft-deleting original allows inserting same external key again.
        try db.execute(sql: "UPDATE transactions SET deleted_at = ? WHERE id = ?", arguments: [now, id1])
        try db.execute(
            sql: """
            INSERT INTO transactions (
                id, ledger_id, kind, amount_minor, occurred_at, account_id,
                external_source, external_tx_id,
                created_by, updated_by, created_at, updated_at
            ) VALUES (?, ?, 'expense', 1000, ?, ?, 'wechat', 'wx-123', ?, ?, ?, ?)
            """,
            arguments: [UUID().uuidString, ctx.ledgerID.uuidString, now, ctx.receivableAccountID.uuidString, ctx.userID.uuidString, ctx.userID.uuidString, now, now]
        )
    }
}

@Test func backupSQLiteOverwritesWALDestinationWithoutLeavingStaleSidecars() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    // Create source WAL database with seeded ledger.
    let sourceURL = dir.appendingPathComponent("source.sqlite")
    let sourceDB = try DatabaseManager(path: sourceURL.path, backupsDirectory: nil)
    let sourceCtx = try sourceDB.bootstrapDefaultPersonalLedger(localUserID: UUID())

    // Create an existing WAL destination database with different data, then simulate
    // stale -wal / -shm sidecars left beside the file on disk (e.g. from an unclean close).
    let destURL = dir.appendingPathComponent("dest.sqlite")
    let walPath = destURL.path + "-wal"
    let shmPath = destURL.path + "-shm"
    let staleData = Data("stale-wal-bytes".utf8)

    do {
        let oldDB = try DatabaseManager(path: destURL.path, backupsDirectory: nil)
        _ = try oldDB.bootstrapDefaultPersonalLedger(localUserID: UUID())
        // Capture real WAL/SHM bytes before closing so they emulate crash-leftover sidecars.
        let oldPool = oldDB.writer as? DatabasePool
        try oldPool?.write { db in
            try db.execute(sql: "UPDATE ledgers SET name = 'stale-old-ledger'")
        }
        if FileManager.default.fileExists(atPath: walPath),
           FileManager.default.fileExists(atPath: shmPath) {
            let walBytes = try Data(contentsOf: URL(fileURLWithPath: walPath))
            let shmBytes = try Data(contentsOf: URL(fileURLWithPath: shmPath))
            try oldDB.writer.close()
            try walBytes.write(to: URL(fileURLWithPath: walPath))
            try shmBytes.write(to: URL(fileURLWithPath: shmPath))
        } else {
            try oldDB.writer.close()
            FileManager.default.createFile(atPath: walPath, contents: staleData)
            FileManager.default.createFile(atPath: shmPath, contents: staleData)
        }
    }

    #expect(FileManager.default.fileExists(atPath: walPath))
    #expect(FileManager.default.fileExists(atPath: shmPath))

    try sourceDB.backupSQLite(to: destURL)

    #expect(!FileManager.default.fileExists(atPath: walPath))
    #expect(!FileManager.default.fileExists(atPath: shmPath))

    let reopened = try DatabaseQueue(path: destURL.path)
    let result = try reopened.read { db in
        (
            integrity: try String.fetchOne(db, sql: "PRAGMA integrity_check"),
            ledgerIDs: try String.fetchAll(db, sql: "SELECT id FROM ledgers"),
            ledgerNames: try String.fetchAll(db, sql: "SELECT name FROM ledgers")
        )
    }
    #expect(result.integrity == "ok")
    #expect(result.ledgerIDs == [sourceCtx.ledgerID.uuidString])
    #expect(result.ledgerNames == ["个人账本"])
}

@Test func externalTransactionUniqueIndexIsScopedPerLedger() throws {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let ledgerRepo = LedgerRepository(database: db)
    let otherLedger = try ledgerRepo.createLedger(
        name: "备用账本",
        kind: .sharedReserved,
        ownerID: ctx.userID
    )
    let otherReceivableID = try db.reader.read { db in
        try String.fetchOne(
            db,
            sql: "SELECT id FROM accounts WHERE ledger_id = ? AND account_type = 'receivable'",
            arguments: [otherLedger.id.uuidString]
        )!
    }
    let now: Int64 = 1_700_000_000_000

    try db.writer.write { db in
        // Same (external_source, external_tx_id) is allowed in two different ledgers.
        try db.execute(
            sql: """
            INSERT INTO transactions (
                id, ledger_id, kind, amount_minor, occurred_at, account_id,
                external_source, external_tx_id,
                created_by, updated_by, created_at, updated_at
            ) VALUES (?, ?, 'expense', 1000, ?, ?, 'alipay', 'ali-999', ?, ?, ?, ?)
            """,
            arguments: [UUID().uuidString, ctx.ledgerID.uuidString, now, ctx.receivableAccountID.uuidString, ctx.userID.uuidString, ctx.userID.uuidString, now, now]
        )
        try db.execute(
            sql: """
            INSERT INTO transactions (
                id, ledger_id, kind, amount_minor, occurred_at, account_id,
                external_source, external_tx_id,
                created_by, updated_by, created_at, updated_at
            ) VALUES (?, ?, 'expense', 2000, ?, ?, 'alipay', 'ali-999', ?, ?, ?, ?)
            """,
            arguments: [UUID().uuidString, otherLedger.id.uuidString, now, otherReceivableID, ctx.userID.uuidString, ctx.userID.uuidString, now, now]
        )

        // Duplicate active external tx in the SAME ledger must still fail.
        do {
            try db.execute(
                sql: """
                INSERT INTO transactions (
                    id, ledger_id, kind, amount_minor, occurred_at, account_id,
                    external_source, external_tx_id,
                    created_by, updated_by, created_at, updated_at
                ) VALUES (?, ?, 'expense', 3000, ?, ?, 'alipay', 'ali-999', ?, ?, ?, ?)
                """,
                arguments: [UUID().uuidString, ctx.ledgerID.uuidString, now, ctx.receivableAccountID.uuidString, ctx.userID.uuidString, ctx.userID.uuidString, now, now]
            )
            Issue.record("Expected unique constraint violation within same ledger")
        } catch let error as DatabaseError {
            #expect(error.resultCode == .SQLITE_CONSTRAINT)
        }
    }
}

@Test func upgradingV1DatabaseToV2CreatesPreMigrationSnapshotAndRebuildsIndex() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let dbURL = dir.appendingPathComponent("v1.sqlite")
    let backupDir = dir.appendingPathComponent("Backups")

    var config = Configuration()
    config.foreignKeysEnabled = true
    let v1Pool = try DatabasePool(path: dbURL.path, configuration: config)
    try DatabaseManager.makeMigrator().migrate(v1Pool, upTo: "v1_initial_schema")
    try v1Pool.close()

    let upgraded = try DatabaseManager(path: dbURL.path, backupsDirectory: backupDir)
    let snapshots = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
    #expect(snapshots.count == 1)
    #expect(snapshots[0].lastPathComponent.hasPrefix("pre-migration-"))

    let snapQueue = try DatabaseQueue(path: snapshots[0].path)
    let snapMigrations = try snapQueue.read { db in
        try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier")
    }
    #expect(snapMigrations == ["v1_initial_schema"])

    let upgradedMigrations = try upgraded.reader.read { db in
        try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier")
    }
    #expect(upgradedMigrations == [
        "v10_wealth_engine",
        "v11_couple_splits",
        "v12_lifestyle_super_suite",
        "v13_gift_ledger",
        "v14_life_admin_suite",
        "v1_initial_schema",
        "v2_external_unique_per_ledger",
        "v3_phase2_inbox_and_column_templates",
        "v4_recurring_anchor_day",
        "v5_work_hours_ledger",
        "v6_intent_tags_and_regret_reviews",
        "v7_cooling_wishlist",
        "v8_power_features",
        "v9_installments"
    ])
    let txColumns = try upgraded.reader.read { db in
        try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('transactions')")
    }
    #expect(txColumns.contains("spend_intent"))
    #expect(txColumns.contains("original_amount_minor"))
    #expect(txColumns.contains("original_currency_code"))
    let recurringColumns = try upgraded.reader.read { db in
        try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('recurring_rules')")
    }
    #expect(recurringColumns.contains("anchor_day"))
    let upgradedTablesAndIndexes = try upgraded.reader.read { db in
        (
            tables: try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'"),
            indexes: try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
        )
    }
    #expect(upgradedTablesAndIndexes.tables.contains("work_profiles"))
    #expect(upgradedTablesAndIndexes.tables.contains("work_logs"))
    #expect(upgradedTablesAndIndexes.indexes.contains("idx_work_logs_profile_date_active"))

    let indexSQL = try upgraded.reader.read { db in
        try String.fetchOne(
            db,
            sql: "SELECT sql FROM sqlite_master WHERE type = 'index' AND name = 'idx_transactions_external_unique'"
        )
    }
    #expect(indexSQL?.contains("ledger_id") == true)

    // Reopening at the latest schema version must not create another snapshot.
    _ = try DatabaseManager(path: dbURL.path, backupsDirectory: backupDir)
    let snapshotsAfterReopen = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
    #expect(snapshotsAfterReopen.count == 1)
}

@Test func databaseConfiguresFiveSecondBusyTimeout() throws {
    let memDB = try DatabaseManager.inMemory()
    let memTimeout = try memDB.reader.read { db in
        try Int.fetchOne(db, sql: "PRAGMA busy_timeout")
    }
    #expect(memTimeout == 5_000)

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let fileDB = try DatabaseManager(path: dir.appendingPathComponent("ledger.sqlite").path, backupsDirectory: nil)
    let fileTimeout = try fileDB.writer.write { db in
        try Int.fetchOne(db, sql: "PRAGMA busy_timeout")
    }
    #expect(fileTimeout == 5_000)
}
