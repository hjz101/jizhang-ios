import Foundation
import Testing
@testable import LedgerCore

@Suite("v5.0 Life Admin Suite (Insurance, Membership ROI, Price Book & Mood Wrapped)")
struct LifeAdminSuiteTests {
    @Test("Insurance vault computes member 4-pillar gap matrix & 30d renewals")
    func insuranceMatrixAndRenewals() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let repo = LifeAdminRepository(database: db)
        let nowMs: Int64 = 1_760_000_000_000

        _ = try repo.addPolicy(
            ledgerID: boot.ledgerID,
            policyName: "好医保·长期医疗",
            insurer: "人保健康",
            insuredPerson: "本人",
            coverageType: .medical,
            annualPremiumMinor: 45_000,
            coverageAmountMinor: 400_000_000,
            deductibleMinor: 1_000_000,
            policyNumber: "POL-888",
            claimPhone: "95518",
            renewalDateMs: nowMs + 10 * 86_400_000
        )
        _ = try repo.addPolicy(
            ledgerID: boot.ledgerID,
            policyName: "小蜜蜂意外险",
            insurer: "太平洋",
            insuredPerson: "本人",
            coverageType: .accident,
            annualPremiumMinor: 29_600,
            coverageAmountMinor: 100_000_000,
            renewalDateMs: nowMs + 200 * 86_400_000
        )

        let ov = try repo.insuranceOverview(ledgerID: boot.ledgerID, referenceMs: nowMs)
        #expect(ov.policies.count == 2)
        #expect(ov.totalAnnualPremiumMinor == 74_600)
        #expect(ov.upcomingRenewals30d.count == 1)
        let selfRow = try #require(ov.memberMatrix.first { $0.insuredPerson == "本人" })
        #expect(selfRow.missingCorePillars == [.criticalIllness, .life])
    }

    @Test("LifeAdminRecord tracks membership ROI and Price Book computes exact unit price & historical low")
    func membershipROIAndPriceBook() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let repo = LifeAdminRepository(database: db)
        let nowMs: Int64 = 1_760_000_000_000

        let vip = try repo.addAdminRecord(
            ledgerID: boot.ledgerID,
            title: "山姆卓越会员",
            recordKind: .membership,
            annualFeeMinor: 68_000,
            recoveredValueMinor: 20_000,
            expiryDateMs: nowMs + 60 * 86_400_000
        )
        _ = try repo.recordMembershipSaving(recordID: vip.id, savedMinor: 60_000) // total 800 vs 680 -> 118%
        let metrics = try repo.listAdminMetrics(ledgerID: boot.ledgerID, referenceMs: nowMs)
        #expect(metrics.first?.roiPercent == 118)
        #expect(metrics.first?.roiVerdict.contains("超值回本") == true)

        // Price Book: Laundry detergent 2kg for ¥30 (¥15/kg) vs 2.5kg for ¥30 (¥12/kg historical low!)
        let first = try repo.upsertPriceEntry(
            ledgerID: boot.ledgerID,
            itemName: "蓝月亮洗衣液",
            standardUnit: "kg",
            storeName: "盒马",
            paidMinor: 3_000,
            packQuantityMicros: 2 * WealthScale.microsPerUnit,
            addedPacksToStock: 1,
            avgDaysPerPack: 30
        )
        _ = try repo.upsertPriceEntry(
            ledgerID: boot.ledgerID,
            itemName: "蓝月亮洗衣液",
            standardUnit: "kg",
            storeName: "京东自营",
            paidMinor: 3_000,
            packQuantityMicros: 25_000, // 2.5 kg
            addedPacksToStock: 2,
            avgDaysPerPack: 30
        )
        _ = try repo.openOnePack(itemID: first.item.id) // stock 1+2-1 = 2 packs -> 60 days

        let summaries = try repo.listPriceBookSummaries(ledgerID: boot.ledgerID)
        let itemSum = try #require(summaries.first)
        #expect(itemSum.historicalLowUnitMinor == 1_200) // ¥12.00/kg
        #expect(itemSum.historicalLowStore == "京东自营")
        #expect(itemSum.item.stockRemainingCount == 2)
        #expect(itemSum.predictedDaysUntilOut == 60)
    }

    @Test("Mood diary correlation detects emotional overspending and Wrapped generates yearly story")
    func moodCorrelationAndWrapped() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)
        let repo = LifeAdminRepository(database: db)

        let card = try accRepo.createAccount(
            CreateAccountInput(ledgerID: boot.ledgerID, name: "借记卡", type: .debitCard, initialBalanceMinor: 500_000, actorID: boot.userID)
        )

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let stressDate = cal.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 14))!
        let happyDate = cal.date(from: DateComponents(year: 2026, month: 6, day: 11, hour: 14))!

        _ = try txRepo.createExpense(
            CreateExpenseInput(ledgerID: boot.ledgerID, accountID: card.id, amountMinor: 50_000, occurredAtMs: Int64(stressDate.timeIntervalSince1970 * 1000), merchant: "解压购物", actorID: boot.userID)
        )
        _ = try txRepo.createExpense(
            CreateExpenseInput(ledgerID: boot.ledgerID, accountID: card.id, amountMinor: 5_000, occurredAtMs: Int64(happyDate.timeIntervalSince1970 * 1000), merchant: "食堂", actorID: boot.userID)
        )

        _ = try repo.upsertMoodDiary(ledgerID: boot.ledgerID, diaryDate: "2026-06-10", mood: .anxious, headline: "加班压力大怒买一波")
        _ = try repo.upsertMoodDiary(ledgerID: boot.ledgerID, diaryDate: "2026-06-11", mood: .happy, headline: "准点下班很开心")

        let corr = try repo.moodSpendCorrelation(ledgerID: boot.ledgerID)
        #expect(corr.stressAvgSpendMinor == 50_000)
        #expect(corr.positiveAvgSpendMinor == 5_000)
        #expect(corr.insightMessage.contains("情绪补偿型消费"))

        let wrapped = try repo.generateWrappedReport(ledgerID: boot.ledgerID, year: 2026)
        #expect(wrapped.totalExpenseMinor == 55_000)
        #expect(wrapped.transactionCount == 2)
        #expect(!wrapped.personaTitle.isEmpty)
    }
}
