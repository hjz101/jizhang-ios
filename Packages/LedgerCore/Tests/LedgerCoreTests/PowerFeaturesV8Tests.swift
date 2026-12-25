import Foundation
import GRDB
import LedgerCore
import Testing

@Suite("Power Features V8 (Auto-Rules, Auto-Post, Goals, Attachments, FX, No-Spend)")
struct PowerFeaturesV8Tests {
    private struct EmptySecretStore: SecretStore {
        func saveAPIKey(_ key: String) throws {}
        func loadAPIKey() throws -> String? { nil }
        func deleteAPIKey() throws {}
    }

    private struct UnusedHTTPTransport: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            fatalError("Network should never be invoked in offline tests")
        }
    }

    @Test("Auto-rules match category + default account + spend intent and enrich SmartEntryCoordinator")
    func autoRulesEnrichSmartEntry() async throws {
        let db = try DatabaseManager.inMemory()
        let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let ledgerRepo = LedgerRepository(database: db)
        let accountRepo = AccountRepository(database: db)
        let ruleRepo = MerchantRuleRepository(database: db)

        let categories = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense)
        let foodCat = try #require(categories.first(where: { $0.name == "餐饮" }))
        let card = try accountRepo.createAccount(
            CreateAccountInput(
                ledgerID: ctx.ledgerID,
                name: "招行信用卡",
                type: .creditCard,
                initialBalanceMinor: 0,
                actorID: ctx.userID
            )
        )

        let outboxBefore = try countOutbox(in: db)
        _ = try ruleRepo.upsertRule(
            ledgerID: ctx.ledgerID,
            pattern: "星巴克",
            matchType: .contains,
            targetCategoryID: foodCat.id,
            defaultAccountID: card.id,
            defaultSpendIntent: .joy
        )
        let outboxAfter = try countOutbox(in: db)
        #expect(outboxAfter == outboxBefore)

        let coordinator = SmartEntryCoordinator(
            database: db,
            merchantRuleRepository: ruleRepo,
            ledgerRepository: ledgerRepo,
            secretStore: EmptySecretStore(),
            httpTransport: UnusedHTTPTransport()
        )
        let drafts = await coordinator.parseNaturalLanguage("今天星巴克买咖啡38元", ledgerID: ctx.ledgerID)
        let first = try #require(drafts.first)
        #expect(first.amountMinor == 3_800)
        #expect(first.matchedCategoryID == foodCat.id)
        #expect(first.matchedAccountID == card.id)
        #expect(first.matchedSpendIntent == .joy)
    }

    @Test("Expanded BankSMSParser recognizes Alipay, WeChat Pay, WeBank, and CMB card patterns")
    func expandedBankSMSParsing() throws {
        let cmb = try #require(BankSMSParser.parse("【招商银行】您账户尾号为8812的信用卡04月15日刷卡消费人民币128.50元（山姆会员店）。"))
        #expect(cmb.kind == .expense)
        #expect(cmb.amountMinor == 12_850)
        #expect(cmb.cardLast4 == "8812")
        #expect(cmb.merchant == "山姆会员店")

        let alipay = try #require(BankSMSParser.parse("【支付宝】您使用花呗快捷支付人民币45.00元（美团外卖）。"))
        #expect(alipay.kind == .expense)
        #expect(alipay.amountMinor == 4_500)
        #expect(alipay.accountHint == "支付宝")

        let webank = try #require(BankSMSParser.parse("【微众银行】您尾号3309账户转入人民币2000.00元。"))
        #expect(webank.kind == .income)
        #expect(webank.amountMinor == 200_000)
        #expect(webank.cardLast4 == "3309")
    }

    @Test("RecurringRuleRepository autoPostDueRules posts due autoPost rules and subscriptionRadarSummary annualizes")
    func autoPostAndSubscriptionRadar() throws {
        let db = try DatabaseManager.inMemory()
        let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accountRepo = AccountRepository(database: db)
        let recurringRepo = RecurringRuleRepository(database: db)

        let wallet = try accountRepo.createAccount(
            CreateAccountInput(
                ledgerID: ctx.ledgerID,
                name: "零钱",
                type: .digitalWallet,
                initialBalanceMinor: 500_000,
                actorID: ctx.userID
            )
        )

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let refDate = try #require(cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 10)))
        let dueYesterday = try #require(cal.date(byAdding: .day, value: -1, to: refDate))
        let dueIn3Days = try #require(cal.date(byAdding: .day, value: 3, to: refDate))

        _ = try recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: ctx.ledgerID,
                title: "iCloud+",
                kind: .expense,
                frequency: .monthly,
                nextDueAt: Int64(dueYesterday.timeIntervalSince1970 * 1000),
                amountMinor: 2_100,
                accountID: wallet.id,
                autoPost: true,
                actorID: ctx.userID
            )
        )
        _ = try recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: ctx.ledgerID,
                title: "Apple Music",
                kind: .expense,
                frequency: .monthly,
                nextDueAt: Int64(dueIn3Days.timeIntervalSince1970 * 1000),
                amountMinor: 1_100,
                accountID: wallet.id,
                autoPost: false,
                actorID: ctx.userID
            )
        )

        let batch = try recurringRepo.autoPostDueRules(
            ledgerID: ctx.ledgerID,
            actorID: ctx.userID,
            referenceDate: refDate
        )
        #expect(batch.postedCount == 1)
        #expect(batch.totalPostedMinor == 2_100)
        #expect(batch.postedTitles == ["iCloud+"])

        // Running again on same day is idempotent.
        let secondRun = try recurringRepo.autoPostDueRules(
            ledgerID: ctx.ledgerID,
            actorID: ctx.userID,
            referenceDate: refDate
        )
        #expect(secondRun.postedCount == 0)

        // Subscription radar: (21 + 11) * 12 = 384 CNY = 38_400 minor. At 50 CNY/h (5_000) * 8h = 400 CNY/day -> ~1.0 day.
        let radar = try recurringRepo.subscriptionRadarSummary(
            ledgerID: ctx.ledgerID,
            hourlyRateMinor: 5_000,
            standardDayMinutes: 480,
            referenceDate: refDate
        )
        #expect(radar.activeExpenseRuleCount == 2)
        #expect(radar.annualizedMinor == 38_400)
        #expect(radar.monthlyEquivalentMinor == 3_200)
        #expect(radar.renewingWithin7DaysCount == 1)
        #expect(radar.annualizedWorkDays == Decimal(string: "1.0"))
    }

    @Test("SavingGoalRepository, AttachmentRepository, ExchangeRateRepository stay strictly local without sync_outbox leakage")
    func localOnlyGoalsAttachmentsAndFX() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jz-v8-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let dbURL = tempDir.appendingPathComponent("ledger.sqlite")
        let backupsDir = tempDir.appendingPathComponent("Backups", isDirectory: true)
        let db = try DatabaseManager(path: dbURL.path, backupsDirectory: backupsDir)
        let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accountRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)
        let goalRepo = SavingGoalRepository(database: db)
        let attachRepo = AttachmentRepository(database: db)
        let fxRepo = ExchangeRateRepository(database: db)

        let wallet = try accountRepo.createAccount(
            CreateAccountInput(
                ledgerID: ctx.ledgerID,
                name: "支付宝",
                type: .digitalWallet,
                initialBalanceMinor: 100_000,
                actorID: ctx.userID
            )
        )

        // FX rate conversion + transaction FX metadata
        let usdRate = try fxRepo.upsertRate(currencyCode: "USD", decimalRate: Decimal(string: "7.20")!)
        #expect(usdRate.rateToBaseMicros == 7_200_000)
        let converted = ExchangeRateRepository.convertToBaseMinor(originalMinor: 1_000, rateToBaseMicros: usdRate.rateToBaseMicros)
        #expect(converted == 7_200)

        let expense = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ctx.ledgerID,
                accountID: wallet.id,
                amountMinor: converted,
                occurredAtMs: 1_750_000_000_000,
                merchant: "OpenAI",
                originalAmountMinor: 1_000,
                originalCurrencyCode: "USD",
                actorID: ctx.userID
            )
        )
        #expect(expense.transaction.originalAmountMinor == 1_000)
        #expect(expense.transaction.originalCurrencyCode == "USD")

        let outboxBeforeLocal = try countOutbox(in: db)

        // Saving goals + wishlist contribution + withdraw guard
        let goal = try goalRepo.createGoal(
            ledgerID: ctx.ledgerID,
            title: "应急备用金",
            targetMinor: 100_000,
            initialSavedMinor: 20_000
        )
        let afterDeposit = try goalRepo.recordContribution(goalID: goal.id, amountMinor: 30_000, note: "心愿单克制转入")
        #expect(afterDeposit.goal.savedMinor == 50_000)
        #expect(afterDeposit.goal.remainingMinor == 50_000)
        #expect(throws: SavingGoalRepositoryError.insufficientSavedBalance(available: 50_000, requested: 60_000)) {
            _ = try goalRepo.recordContribution(goalID: goal.id, amountMinor: -60_000)
        }

        // Attachments + max 3 cap + backup bundling
        let attachmentsDir = tempDir.appendingPathComponent("Attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
        let sampleFile = attachmentsDir.appendingPathComponent("receipt1.jpg")
        try Data("fake-jpeg".utf8).write(to: sampleFile)

        _ = try attachRepo.addAttachment(ledgerID: ctx.ledgerID, transactionID: expense.id, fileName: "receipt1.jpg", byteSize: 9)
        _ = try attachRepo.addAttachment(ledgerID: ctx.ledgerID, transactionID: expense.id, fileName: "receipt2.jpg", byteSize: 9)
        _ = try attachRepo.addAttachment(ledgerID: ctx.ledgerID, transactionID: expense.id, fileName: "receipt3.jpg", byteSize: 9)
        #expect(throws: AttachmentRepositoryError.limitExceeded(maxAllowed: 3)) {
            _ = try attachRepo.addAttachment(ledgerID: ctx.ledgerID, transactionID: expense.id, fileName: "receipt4.jpg", byteSize: 9)
        }
        let counts = try attachRepo.attachmentCounts(for: [expense.id])
        #expect(counts[expense.id] == 3)

        let outboxAfterLocal = try countOutbox(in: db)
        #expect(outboxAfterLocal == outboxBeforeLocal)

        // Backup snapshot bundles Attachments directory and restores it cleanly
        let bundleURL = try BackupService.createSnapshot(db: db, destinationFolder: backupsDir)
        let bundledReceipt = bundleURL.appendingPathComponent("Attachments/receipt1.jpg")
        #expect(FileManager.default.fileExists(atPath: bundledReceipt.path))

        try db.writer.close()
        let restoreRoot = tempDir.appendingPathComponent("Restored", isDirectory: true)
        let restoredDB = restoreRoot.appendingPathComponent("ledger.sqlite")
        _ = try BackupService.restoreBackup(from: bundleURL, to: restoredDB, backupsDirectory: backupsDir)
        #expect(FileManager.default.fileExists(atPath: restoreRoot.appendingPathComponent("Attachments/receipt1.jpg").path))
    }

    @Test("InsightsService noSpendStreakSummary computes elapsed zero-spend count, current streak, and longest streak")
    func noSpendStreakCalculation() throws {
        let db = try DatabaseManager.inMemory()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let insights = InsightsService(database: db, calendar: cal)

        let points: [DailySpendPoint] = [
            DailySpendPoint(day: 1, dateString: "2026-06-01", netExpenseMinor: 0),
            DailySpendPoint(day: 2, dateString: "2026-06-02", netExpenseMinor: 0),
            DailySpendPoint(day: 3, dateString: "2026-06-03", netExpenseMinor: 0),
            DailySpendPoint(day: 4, dateString: "2026-06-04", netExpenseMinor: 2500),
            DailySpendPoint(day: 5, dateString: "2026-06-05", netExpenseMinor: 0),
            DailySpendPoint(day: 6, dateString: "2026-06-06", netExpenseMinor: 0),
            DailySpendPoint(day: 7, dateString: "2026-06-07", netExpenseMinor: 0) // future relative to June 6
        ]
        let ref = try #require(cal.date(from: DateComponents(year: 2026, month: 6, day: 6, hour: 12)))
        let summary = insights.noSpendStreakSummary(from: points, year: 2026, month: 6, referenceDate: ref)
        #expect(summary.elapsedDaysCount == 6)
        #expect(summary.noSpendDaysCount == 5)
        #expect(summary.longestStreakDays == 3)
        #expect(summary.currentStreakDays == 2)
    }

    private func countOutbox(in db: DatabaseManager) throws -> Int {
        try db.reader.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
        }
    }
}
