import Foundation
import GRDB
import LedgerCore
import Testing

@Suite("Power Features V9 (Tags, Installments, Habit Diagnostics, Batch Ops)")
struct PowerFeaturesV9Tests {
    @Test("TagCodec, tag search filter, distinctTags, and InsightsService.tagBreakdown")
    func tagsEndToEnd() throws {
        let db = try DatabaseManager.inMemory()
        let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accountRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)
        let insights = InsightsService(database: db)

        let wallet = try accountRepo.createAccount(
            CreateAccountInput(
                ledgerID: ctx.ledgerID,
                name: "微信零钱",
                type: .digitalWallet,
                initialBalanceMinor: 500_000,
                actorID: ctx.userID
            )
        )

        let tags1 = TagCodec.encode(["#日本游", "日本游", "  美食  "])
        #expect(TagCodec.decode(tags1) == ["日本游", "美食"])

        _ = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ctx.ledgerID,
                accountID: wallet.id,
                amountMinor: 120_000,
                occurredAtMs: 1_750_000_000_000,
                merchant: "东京酒店",
                tagsJSON: tags1,
                actorID: ctx.userID
            )
        )
        _ = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ctx.ledgerID,
                accountID: wallet.id,
                amountMinor: 35_000,
                occurredAtMs: 1_750_010_000_000,
                merchant: "一兰拉面",
                tagsJSON: TagCodec.encode(["日本游"]),
                actorID: ctx.userID
            )
        )

        let tags = try txRepo.distinctTags(ledgerID: ctx.ledgerID)
        #expect(tags == ["日本游", "美食"])

        let filtered = try txRepo.searchTransactions(
            ledgerID: ctx.ledgerID,
            filter: TransactionSearchFilter(tag: "#美食")
        )
        #expect(filtered.count == 1)
        #expect(filtered.first?.transaction.merchant == "东京酒店")

        let breakdown = try insights.tagBreakdown(ledgerID: ctx.ledgerID)
        #expect(breakdown.first?.tag == "日本游")
        #expect(breakdown.first?.totalNetMinor == 155_000)
        #expect(breakdown.first?.count == 2)
    }

    @Test("InstallmentPlanRepository tracks monthly locked cashflow, records period payments, and stays local-only")
    func installmentsLifecycle() throws {
        let db = try DatabaseManager.inMemory()
        let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accountRepo = AccountRepository(database: db)
        let repo = InstallmentPlanRepository(database: db)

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
        let phonePlan = try repo.createPlan(
            ledgerID: ctx.ledgerID,
            title: "iPhone 18 Pro 12期免息",
            kind: .installment,
            totalPrincipalMinor: 960_000,
            totalPeriods: 12,
            paidPeriods: 2,
            perPeriodMinor: 80_000,
            feePerPeriodMinor: 0,
            accountID: card.id,
            dueDay: 10,
            startYearMonth: "2026-10"
        )
        let lentPlan = try repo.createPlan(
            ledgerID: ctx.ledgerID,
            title: "借给好友装修款",
            kind: .lent,
            totalPrincipalMinor: 500_000,
            totalPeriods: 5,
            paidPeriods: 1,
            perPeriodMinor: 100_000,
            dueDay: 15,
            startYearMonth: "2026-11"
        )
        // Local plan creation must NOT emit sync_outbox rows.
        #expect(try countOutbox(in: db) == outboxBefore)

        let summary = try repo.summary(ledgerID: ctx.ledgerID)
        #expect(summary.activePlanCount == 2)
        #expect(summary.monthlyLockedOutflowMinor == 80_000)
        #expect(summary.totalRemainingDebtMinor == 800_000)
        #expect(summary.totalRemainingLentMinor == 400_000)

        let paid = try repo.recordNextPeriodPayment(
            planID: phonePlan.id,
            accountID: card.id,
            actorID: ctx.userID,
            alsoCreateTransaction: true
        )
        #expect(paid.plan.paidPeriods == 3)
        #expect(paid.transaction?.kind == .expense)
        #expect(paid.transaction?.amountMinor == 80_000)

        let lentPaid = try repo.recordNextPeriodPayment(
            planID: lentPlan.id,
            accountID: nil,
            actorID: ctx.userID,
            alsoCreateTransaction: false
        )
        #expect(lentPaid.plan.paidPeriods == 2)
        #expect(lentPaid.transaction == nil)
    }

    @Test("InsightsService.habitDiagnostics computes Top Merchants, Latte Factor, Weekday/Weekend, and Late-Night stats")
    func habitDiagnosticsAccuracy() throws {
        let db = try DatabaseManager.inMemory()
        let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accountRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let insights = InsightsService(database: db, calendar: cal)

        let wallet = try accountRepo.createAccount(
            CreateAccountInput(
                ledgerID: ctx.ledgerID,
                name: "支付宝",
                type: .digitalWallet,
                initialBalanceMinor: 500_000,
                actorID: ctx.userID
            )
        )

        // 2026-06-08 is Monday 09:00 -> weekday, latte factor (¥18)
        let monMorning = try #require(cal.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 9, minute: 0)))
        // 2026-06-08 Monday 23:15 -> weekday, late night, latte factor (¥25)
        let monLate = try #require(cal.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 23, minute: 15)))
        // 2026-06-13 Saturday 14:00 -> weekend, non-latte (¥200)
        let satAfternoon = try #require(cal.date(from: DateComponents(year: 2026, month: 6, day: 13, hour: 14, minute: 0)))

        _ = try txRepo.createExpense(CreateExpenseInput(ledgerID: ctx.ledgerID, accountID: wallet.id, amountMinor: 1_800, occurredAtMs: Int64(monMorning.timeIntervalSince1970 * 1000), merchant: "瑞幸咖啡", actorID: ctx.userID))
        _ = try txRepo.createExpense(CreateExpenseInput(ledgerID: ctx.ledgerID, accountID: wallet.id, amountMinor: 2_500, occurredAtMs: Int64(monLate.timeIntervalSince1970 * 1000), merchant: "瑞幸咖啡", actorID: ctx.userID))
        _ = try txRepo.createExpense(CreateExpenseInput(ledgerID: ctx.ledgerID, accountID: wallet.id, amountMinor: 20_000, occurredAtMs: Int64(satAfternoon.timeIntervalSince1970 * 1000), merchant: "山姆会员店", actorID: ctx.userID))

        let diag = try insights.habitDiagnostics(ledgerID: ctx.ledgerID, year: 2026, month: 6)
        #expect(diag.totalNetExpenseMinor == 24_300)
        #expect(diag.topMerchants.count == 2)
        #expect(diag.topMerchants[0].merchant == "山姆会员店")
        #expect(diag.topMerchants[1].merchant == "瑞幸咖啡")
        #expect(diag.topMerchants[1].count == 2)
        #expect(diag.latteFactorCount == 2)
        #expect(diag.latteFactorTotalMinor == 4_300)
        #expect(diag.weekdaySpendMinor == 4_300)
        #expect(diag.weekendSpendMinor == 20_000)
        #expect(diag.lateNightCount == 1)
        #expect(diag.lateNightSpendMinor == 2_500)
    }

    @Test("TransactionRepository.batchUpdate and batchSoftDelete work atomically and skip referenced expenses")
    func batchOperations() throws {
        let db = try DatabaseManager.inMemory()
        let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let ledgerRepo = LedgerRepository(database: db)
        let accountRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)

        let wallet = try accountRepo.createAccount(
            CreateAccountInput(
                ledgerID: ctx.ledgerID,
                name: "现金",
                type: .cash,
                initialBalanceMinor: 100_000,
                actorID: ctx.userID
            )
        )
        let foodCat = try #require(try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense).first(where: { $0.name == "餐饮" }))

        let e1 = try txRepo.createExpense(CreateExpenseInput(ledgerID: ctx.ledgerID, accountID: wallet.id, amountMinor: 5_000, occurredAtMs: 1_750_000_000_000, merchant: "A", actorID: ctx.userID))
        let e2 = try txRepo.createExpense(CreateExpenseInput(ledgerID: ctx.ledgerID, accountID: wallet.id, amountMinor: 6_000, occurredAtMs: 1_750_000_001_000, merchant: "B", actorID: ctx.userID))
        // Add refund to e2 so it becomes referenced and protected from soft delete.
        _ = try txRepo.createRefund(CreateRefundInput(parentTransactionID: e2.id, accountID: wallet.id, amountMinor: 1_000, occurredAtMs: 1_750_000_002_000, actorID: ctx.userID))

        let updated = try txRepo.batchUpdate(
            transactionIDs: [e1.id, e2.id],
            ledgerID: ctx.ledgerID,
            categoryID: foodCat.id,
            spendIntent: .essential,
            appendTag: "#出差",
            actorID: ctx.userID
        )
        #expect(updated == 2)

        let tagged = try txRepo.searchTransactions(ledgerID: ctx.ledgerID, filter: TransactionSearchFilter(tag: "出差"))
        #expect(tagged.count == 2)
        #expect(tagged.allSatisfy { $0.transaction.categoryID == foodCat.id && $0.transaction.spendIntent == .essential })

        let delResult = try txRepo.batchSoftDelete(transactionIDs: [e1.id, e2.id], actorID: ctx.userID)
        #expect(delResult.deletedCount == 1)
        #expect(delResult.skippedCount == 1)
    }

    @Test("PaymentScreenshotParser rejects unpaid orders and parses split-line actual paid amount on Meituan/PDD")
    func hardenedScreenshotParser() throws {
        // Unpaid order screen must be rejected
        let unpaid = PaymentScreenshotParser.parse(lines: ["待支付", "美团外卖", "实付款", "¥36.50"])
        #expect(unpaid == nil)

        // Split-line 实付款 beats higher 原价 / 商品金额
        let paid = try #require(PaymentScreenshotParser.parse(lines: [
            "支付成功",
            "美团外卖",
            "商品金额 ¥48.00",
            "满减优惠 -¥12.00",
            "实付款",
            "¥36.00",
            "支付方式",
            "微信零钱"
        ]))
        #expect(paid.kind == .expense)
        #expect(paid.amountMinor == 3_600)
        #expect(paid.confidence >= 80)
    }

    private func countOutbox(in db: DatabaseManager) throws -> Int {
        try db.reader.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
        }
    }
}
