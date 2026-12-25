import Foundation
import GRDB
import Testing
import ZipArchive
@testable import LedgerCore

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("jizhang-archive-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in data {
        crc ^= UInt32(byte)
        for _ in 0..<8 {
            if (crc & 1) != 0 {
                crc = (crc >> 1) ^ 0xEDB8_8320
            } else {
                crc >>= 1
            }
        }
    }
    return ~crc
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}

/// Builds a minimal valid uncompressed (STORE) ZIP archive for testing crafted entry names and attributes.
private func makeRawStoreZip(
    entries: [(name: String, content: Data, externalAttributes: UInt32)]
) -> Data {
    var archive = Data()
    var centralDirectory = Data()

    for entry in entries {
        let nameData = Data(entry.name.utf8)
        let checksum = crc32(entry.content)
        let size = UInt32(entry.content.count)
        let localHeaderOffset = UInt32(archive.count)

        // Local file header
        archive.appendLE(UInt32(0x0403_4B50))
        archive.appendLE(UInt16(20)) // version needed
        archive.appendLE(UInt16(0x0800)) // UTF-8 filename flag
        archive.appendLE(UInt16(0)) // compression method: STORE
        archive.appendLE(UInt16(0)) // mod time
        archive.appendLE(UInt16(0)) // mod date
        archive.appendLE(checksum)
        archive.appendLE(size) // compressed size
        archive.appendLE(size) // uncompressed size
        archive.appendLE(UInt16(nameData.count))
        archive.appendLE(UInt16(0)) // extra field length
        archive.append(nameData)
        archive.append(entry.content)

        // Central directory header
        centralDirectory.appendLE(UInt32(0x0201_4B50))
        centralDirectory.appendLE(UInt16(0x031E)) // version made by: Unix
        centralDirectory.appendLE(UInt16(20)) // version needed
        centralDirectory.appendLE(UInt16(0x0800)) // UTF-8 filename flag
        centralDirectory.appendLE(UInt16(0)) // compression method: STORE
        centralDirectory.appendLE(UInt16(0)) // mod time
        centralDirectory.appendLE(UInt16(0)) // mod date
        centralDirectory.appendLE(checksum)
        centralDirectory.appendLE(size)
        centralDirectory.appendLE(size)
        centralDirectory.appendLE(UInt16(nameData.count))
        centralDirectory.appendLE(UInt16(0)) // extra length
        centralDirectory.appendLE(UInt16(0)) // comment length
        centralDirectory.appendLE(UInt16(0)) // disk number start
        centralDirectory.appendLE(UInt16(0)) // internal attributes
        centralDirectory.appendLE(entry.externalAttributes)
        centralDirectory.appendLE(localHeaderOffset)
        centralDirectory.append(nameData)
    }

    let cdOffset = UInt32(archive.count)
    archive.append(centralDirectory)
    let cdSize = UInt32(centralDirectory.count)

    // End of central directory
    archive.appendLE(UInt32(0x0605_4B50))
    archive.appendLE(UInt16(0)) // disk number
    archive.appendLE(UInt16(0)) // disk with CD
    archive.appendLE(UInt16(entries.count))
    archive.appendLE(UInt16(entries.count))
    archive.appendLE(cdSize)
    archive.appendLE(cdOffset)
    archive.appendLE(UInt16(0)) // comment length

    return archive
}

@Test func v2ToV3MigrationCreatesPhase2TablesAndPreMigrationSnapshot() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let dbURL = dir.appendingPathComponent("v2.sqlite")
    let backupDir = dir.appendingPathComponent("Backups")

    var config = Configuration()
    config.foreignKeysEnabled = true
    let v2Pool = try DatabasePool(path: dbURL.path, configuration: config)
    try DatabaseManager.makeMigrator().migrate(v2Pool, upTo: "v2_external_unique_per_ledger")
    try v2Pool.close()

    let upgraded = try DatabaseManager(path: dbURL.path, backupsDirectory: backupDir)
    let snapshots = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
    #expect(snapshots.count == 1)
    #expect(snapshots[0].lastPathComponent.hasPrefix("pre-migration-"))

    let snapQueue = try DatabaseQueue(path: snapshots[0].path)
    let snapMigrations = try snapQueue.read { db in
        try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier")
    }
    #expect(snapMigrations == ["v1_initial_schema", "v2_external_unique_per_ledger"])

    let upgradedInfo = try upgraded.reader.read { db in
        (
            migrations: try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier"),
            tables: try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'"),
            indexes: try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
        )
    }
    #expect(upgradedInfo.migrations == [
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
    #expect(upgradedInfo.tables.contains("investment_holdings"))
    #expect(upgradedInfo.tables.contains("investment_trades"))
    #expect(upgradedInfo.tables.contains("loan_mortgages"))
    #expect(upgradedInfo.tables.contains("net_worth_snapshots"))
    #expect(upgradedInfo.tables.contains("installment_plans"))
    #expect(upgradedInfo.tables.contains("saving_goals"))
    #expect(upgradedInfo.tables.contains("saving_goal_contributions"))
    #expect(upgradedInfo.tables.contains("transaction_attachments"))
    #expect(upgradedInfo.tables.contains("exchange_rates"))
    #expect(upgradedInfo.tables.contains("cooling_wishlist_items"))
    #expect(upgradedInfo.tables.contains("spend_reflections"))
    #expect(upgradedInfo.indexes.contains("idx_spend_reflections_tx_unique"))
    #expect(upgradedInfo.tables.contains("pending_inbox_items"))
    #expect(upgradedInfo.tables.contains("bank_mapping_templates"))
    #expect(upgradedInfo.indexes.contains("idx_pending_inbox_ledger_status"))

    let ctx = try upgraded.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let now: Int64 = 1_700_000_000_000

    // Valid inserts succeed and invalid CHECK values are rejected.
    try upgraded.writer.write { db in
        try db.execute(
            sql: """
            INSERT INTO pending_inbox_items (
                id, ledger_id, source, kind, amount_minor, currency_code, occurred_at,
                raw_text, confidence, status, created_at, updated_at
            ) VALUES (?, ?, 'apple_pay', 'expense', 2500, 'CNY', ?, '瑞幸咖啡 ¥25.00', 80, 'pending', ?, ?)
            """,
            arguments: [UUID().uuidString, ctx.ledgerID.uuidString, now, now, now]
        )
        try db.execute(
            sql: """
            INSERT INTO bank_mapping_templates (
                id, name, file_format, mapping_json, created_at, updated_at
            ) VALUES (?, '招商银行 CSV', 'csv', '{"date":"交易日期"}', ?, ?)
            """,
            arguments: [UUID().uuidString, now, now]
        )
    }

    #expect(throws: DatabaseError.self) {
        try upgraded.writer.write { db in
            try db.execute(
                sql: """
                INSERT INTO pending_inbox_items (
                    id, ledger_id, source, kind, amount_minor, occurred_at, raw_text, created_at, updated_at
                ) VALUES (?, ?, 'unknown_source', 'expense', 100, ?, 'raw', ?, ?)
                """,
                arguments: [UUID().uuidString, ctx.ledgerID.uuidString, now, now, now]
            )
        }
    }

    #expect(throws: DatabaseError.self) {
        try upgraded.writer.write { db in
            try db.execute(
                sql: """
                INSERT INTO pending_inbox_items (
                    id, ledger_id, source, kind, amount_minor, occurred_at, raw_text, created_at, updated_at
                ) VALUES (?, ?, 'bank_sms', 'expense', 0, ?, 'raw', ?, ?)
                """,
                arguments: [UUID().uuidString, ctx.ledgerID.uuidString, now, now, now]
            )
        }
    }

    #expect(throws: DatabaseError.self) {
        try upgraded.writer.write { db in
            try db.execute(
                sql: """
                INSERT INTO bank_mapping_templates (
                    id, name, file_format, mapping_json, created_at, updated_at
                ) VALUES (?, 'Bad', 'pdf', '{}', ?, ?)
                """,
                arguments: [UUID().uuidString, now, now]
            )
        }
    }

    // Confirm local-only tables remain excluded from sync_outbox.
    for privateType in ["pending_inbox_item", "bank_mapping_template", "work_profile", "work_log"] {
        #expect(throws: DatabaseError.self) {
            try upgraded.writer.write { db in
                try db.execute(
                    sql: """
                    INSERT INTO sync_outbox (id, ledger_id, entity_type, entity_id, operation, payload_json, created_at)
                    VALUES (?, ?, ?, ?, 'insert', '{}', 1)
                    """,
                    arguments: [UUID().uuidString, ctx.ledgerID.uuidString, privateType, UUID().uuidString]
                )
            }
        }
    }

    // Reopening at v3 must not create another snapshot.
    _ = try DatabaseManager(path: dbURL.path, backupsDirectory: backupDir)
    let snapshotsAfterReopen = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
    #expect(snapshotsAfterReopen.count == 1)
}

@Test func passwordProtectedZipHandlingAndZeroTempFileLeak() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let sourceCSV = dir.appendingPathComponent("wechat_bill.csv")
    let payload = Data("交易时间,商品说明,金额\n2026-01-01 12:00:00,咖啡,18.00\n".utf8)
    try payload.write(to: sourceCSV)

    let zipURL = dir.appendingPathComponent("bill.zip")
    let created = SSZipArchive.createZipFile(
        atPath: zipURL.path,
        withFilesAtPaths: [sourceCSV.path],
        withPassword: "correct-password"
    )
    #expect(created)

    let destDir = dir.appendingPathComponent("dest", isDirectory: true)
    try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

    // nil password must fail immediately with .passwordRequired and leak zero files.
    #expect(throws: ArchiveError.passwordRequired) {
        _ = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
            from: zipURL,
            password: nil,
            into: destDir
        )
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: destDir.path).isEmpty)

    // Empty password must also fail with .passwordRequired.
    #expect(throws: ArchiveError.passwordRequired) {
        _ = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
            from: zipURL,
            password: "",
            into: destDir
        )
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: destDir.path).isEmpty)

    // Wrong password must fail with .invalidZipPassword and leak zero temp files.
    #expect(throws: ArchiveError.invalidZipPassword) {
        _ = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
            from: zipURL,
            password: "wrong-password",
            into: destDir
        )
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: destDir.path).isEmpty)

    // Correct password extracts supported CSV cleanly with zero leftover staging directories.
    let extracted = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
        from: zipURL,
        password: "correct-password",
        into: destDir
    )
    #expect(extracted.count == 1)
    #expect(extracted[0].lastPathComponent == "wechat_bill.csv")
    #expect(try Data(contentsOf: extracted[0]) == payload)
    let destEntries = try FileManager.default.contentsOfDirectory(atPath: destDir.path)
    #expect(destEntries == ["wechat_bill.csv"])
}

@Test func unsafeArchivePathsAreRejectedBeforeExtraction() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let destDir = dir.appendingPathComponent("sandbox", isDirectory: true)
    try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

    let cases: [(label: String, name: String, attrs: UInt32)] = [
        ("traversal", "../evil.csv", 0),
        ("nested_traversal", "sub/../../evil.csv", 0),
        ("absolute", "/evil.csv", 0),
        ("backslash", "sub\\..\\evil.csv", 0),
        ("symlink", "link.csv", UInt32(0o120777) << 16)
    ]

    for testCase in cases {
        let zipURL = dir.appendingPathComponent("\(testCase.label).zip")
        let zipData = makeRawStoreZip(entries: [
            (name: testCase.name, content: Data("pwned".utf8), externalAttributes: testCase.attrs)
        ])
        try zipData.write(to: zipURL)

        #expect(throws: ArchiveError.unsafeArchivePath) {
            _ = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
                from: zipURL,
                password: nil,
                into: destDir
            )
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("evil.csv").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: destDir.path).isEmpty)
    }
}

@Test func archiveExtractionFiltersSupportedExtensionsAndRejectsEmptyArchives() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let mixedZip = dir.appendingPathComponent("mixed.zip")
    let mixedData = makeRawStoreZip(entries: [
        (name: "a.csv", content: Data("csv".utf8), externalAttributes: 0),
        (name: "nested/b.XLSX", content: Data("xlsx".utf8), externalAttributes: 0),
        (name: "c.pdf", content: Data("pdf".utf8), externalAttributes: 0),
        (name: "__MACOSX/._a.csv", content: Data("meta".utf8), externalAttributes: 0),
        (name: "._hidden.csv", content: Data("meta".utf8), externalAttributes: 0),
        (name: "readme.txt", content: Data("ignore".utf8), externalAttributes: 0)
    ])
    try mixedData.write(to: mixedZip)

    let destDir = dir.appendingPathComponent("filtered", isDirectory: true)
    let urls = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
        from: mixedZip,
        password: nil,
        into: destDir
    )
    #expect(urls.map(\.lastPathComponent) == ["a.csv", "c.pdf", "b.XLSX"])

    let emptyZip = dir.appendingPathComponent("unsupported.zip")
    let emptyData = makeRawStoreZip(entries: [
        (name: "__MACOSX/._foo.csv", content: Data("meta".utf8), externalAttributes: 0),
        (name: "readme.txt", content: Data("ignore".utf8), externalAttributes: 0)
    ])
    try emptyData.write(to: emptyZip)

    let emptyDest = dir.appendingPathComponent("empty", isDirectory: true)
    #expect(throws: ArchiveError.emptyArchive) {
        _ = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
            from: emptyZip,
            password: nil,
            into: emptyDest
        )
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: emptyDest.path).isEmpty)
}

@Test func decodeTextHandlesGB18030UTF8BOMUTF8UTF16AndRejectsBinary() throws {
    let chineseCSV = "交易时间,商品说明,金额"

    // GB18030
    let gbEncoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )
    let gbData = try #require(chineseCSV.data(using: gbEncoding))
    let gbResult = try ArchiveAndEncodingHelper.decodeText(from: gbData)
    #expect(gbResult.text == chineseCSV)
    #expect(gbResult.encodingName == "GB18030")

    // UTF-8 BOM (leading U+FEFF must be stripped)
    let utf8Data = Data(chineseCSV.utf8)
    let bomData = Data([0xEF, 0xBB, 0xBF]) + utf8Data
    let bomResult = try ArchiveAndEncodingHelper.decodeText(from: bomData)
    #expect(bomResult.text == chineseCSV)
    #expect(!bomResult.text.hasPrefix("\u{FEFF}"))
    #expect(bomResult.encodingName == "UTF-8-BOM")

    // Plain UTF-8
    let plainResult = try ArchiveAndEncodingHelper.decodeText(from: utf8Data)
    #expect(plainResult.text == chineseCSV)
    #expect(plainResult.encodingName == "UTF-8")

    // UTF-16 LE with BOM
    let utf16LEData = Data([0xFF, 0xFE]) + Data(chineseCSV.data(using: .utf16LittleEndian)!)
    let utf16LEResult = try ArchiveAndEncodingHelper.decodeText(from: utf16LEData)
    #expect(utf16LEResult.text == chineseCSV)
    #expect(!utf16LEResult.text.hasPrefix("\u{FEFF}"))
    #expect(utf16LEResult.encodingName == "UTF-16")

    // UTF-16 BE with BOM
    let utf16BEData = Data([0xFE, 0xFF]) + Data(chineseCSV.data(using: .utf16BigEndian)!)
    let utf16BEResult = try ArchiveAndEncodingHelper.decodeText(from: utf16BEData)
    #expect(utf16BEResult.text == chineseCSV)
    #expect(!utf16BEResult.text.hasPrefix("\u{FEFF}"))
    #expect(utf16BEResult.encodingName == "UTF-16")

    // Empty and binary garbage rejected
    #expect(throws: ArchiveError.unsupportedEncoding) {
        _ = try ArchiveAndEncodingHelper.decodeText(from: Data())
    }
    #expect(throws: ArchiveError.unsupportedEncoding) {
        _ = try ArchiveAndEncodingHelper.decodeText(from: Data([0x00, 0x01, 0xFF, 0xFE]))
    }
}

@Test func zipCryptoArchivePasswordValidationAndSizeCapEnforcement() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    // (a) ZipCrypto (AES: false) encrypted archive with wrong & right password.
    let cryptoZipURL = dir.appendingPathComponent("zipcrypto.zip")
    let payload = Data("交易时间,商品说明,金额\n2026-01-02 09:30:00,早餐,12.50\n".utf8)
    let writer = SSZipArchive(path: cryptoZipURL.path)
    #expect(writer.open())
    #expect(writer.write(payload, filename: "alipay.csv", compressionLevel: -1, password: "pw", aes: false))
    #expect(writer.close())

    let destDir = dir.appendingPathComponent("crypto-dest", isDirectory: true)
    try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
    #expect(throws: ArchiveError.invalidZipPassword) {
        _ = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
            from: cryptoZipURL,
            password: "wrong",
            into: destDir
        )
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: destDir.path).isEmpty)

    let extracted = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
        from: cryptoZipURL,
        password: "pw",
        into: destDir
    )
    #expect(extracted.map(\.lastPathComponent) == ["alipay.csv"])
    #expect(try Data(contentsOf: extracted[0]) == payload)

    // (b) Exceeding maxExtractedBytes throws .ioFailure with zero leaked files.
    let bombZipURL = dir.appendingPathComponent("large.zip")
    let largePayload = Data(repeating: 0x41, count: 2048)
    try makeRawStoreZip(entries: [
        (name: "bill.csv", content: largePayload, externalAttributes: 0)
    ]).write(to: bombZipURL)

    let capDest = dir.appendingPathComponent("cap-dest", isDirectory: true)
    #expect(throws: ArchiveError.ioFailure("Archive exceeds maximum allowed uncompressed size")) {
        _ = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
            from: bombZipURL,
            password: nil,
            into: capDest,
            maxExtractedBytes: 1024
        )
    }
    #expect(!FileManager.default.fileExists(atPath: capDest.path))

    // (c) Forged central directory size (declares 10 bytes, actually contains 2048) is still rejected post-extract.
    var forgedData = try Data(contentsOf: bombZipURL)
    let cdSignature = Data([0x50, 0x4B, 0x01, 0x02])
    let cdRange = try #require(forgedData.range(of: cdSignature))
    let forgedSize = UInt32(10).littleEndian
    Swift.withUnsafeBytes(of: forgedSize) { bytes in
        for i in 0..<4 {
            forgedData[cdRange.lowerBound + 24 + i] = bytes[i]
        }
    }
    let forgedZipURL = dir.appendingPathComponent("forged.zip")
    try forgedData.write(to: forgedZipURL)
    try FileManager.default.createDirectory(at: capDest, withIntermediateDirectories: true)

    #expect(throws: ArchiveError.ioFailure("Archive exceeds maximum allowed uncompressed size")) {
        _ = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
            from: forgedZipURL,
            password: nil,
            into: capDest,
            maxExtractedBytes: 1024
        )
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: capDest.path).isEmpty)
}
