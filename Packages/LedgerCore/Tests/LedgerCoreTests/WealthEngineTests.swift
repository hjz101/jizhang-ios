import Foundation
import Testing
@testable import LedgerCore

@Suite("Wealth Engine (Investments, Mortgages & Net Worth Snapshots)")
struct WealthEngineTests {
    @Test("Holdings track weighted average cost across Buy, DCA, Sell, and Dividend with zero sync_outbox leakage")
    func holdingsWeightedAvgAndPnL() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let repo = WealthRepository(database: db)
        let sync = SyncEngine(database: db)
        let baselineOutbox = try sync.pendingOutboxCount(ledgerID: boot.ledgerID)

        // Create ETF holding: 1000 units @ 4.0000 CNY = 4000.00 CNY (400_000 fen)
        let holding = try repo.createHolding(
            ledgerID: boot.ledgerID,
            symbol: "510300",
            name: "沪深300 ETF",
            assetClass: .etf,
            initialUnitsMicros: 1000 * WealthScale.microsPerUnit,
            initialAvgCostMicros: 4 * WealthScale.microsPerUnit
        )

        // DCA buy: 1000 units @ 3.0000 CNY -> avg cost should become 3.5000 CNY (35_000 micros)
        let afterDCA = try repo.recordTrade(
            holdingID: holding.id,
            tradeType: .dca,
            unitsMicros: 1000 * WealthScale.microsPerUnit,
            priceMicros: 3 * WealthScale.microsPerUnit
        ).holding
        #expect(afterDCA.unitsMicros == 2000 * WealthScale.microsPerUnit)
        #expect(afterDCA.avgCostMicros == 35_000)

        // Partial sell: 500 units @ 4.5000 CNY -> proceeds 2250.00, cost 1750.00 -> realized +500.00 (50_000 fen)
        let afterSell = try repo.recordTrade(
            holdingID: holding.id,
            tradeType: .sell,
            unitsMicros: 500 * WealthScale.microsPerUnit,
            priceMicros: 45_000
        ).holding
        #expect(afterSell.unitsMicros == 1500 * WealthScale.microsPerUnit)
        #expect(afterSell.realizedPnLMinor == 50_000)

        // Dividend: +120.00 CNY (12_000 fen)
        let afterDiv = try repo.recordTrade(
            holdingID: holding.id,
            tradeType: .dividend,
            unitsMicros: 0,
            priceMicros: 0,
            totalAmountMinor: 12_000
        ).holding
        #expect(afterDiv.totalDividendsMinor == 12_000)
        #expect(afterDiv.realizedPnLMinor == 62_000)

        // Update market price to 5.0000 -> remaining 1500 units = 7500.00 CNY (750_000 fen), cost = 525_000 fen -> unrealized +225_000 fen
        _ = try repo.updateLatestPrice(holdingID: holding.id, latestPriceMicros: 50_000)
        let summary = try repo.portfolioSummary(ledgerID: boot.ledgerID)
        #expect(summary.totalMarketValueMinor == 750_000)
        #expect(summary.totalCostBasisMinor == 525_000)
        #expect(summary.totalUnrealizedPnLMinor == 225_000)
        #expect(summary.totalRealizedPnLMinor == 62_000)
        #expect(summary.allocationByClass.first?.label == "ETF")

        // Verify strictly local-only (no sync_outbox rows added)
        #expect(try sync.pendingOutboxCount(ledgerID: boot.ledgerID) == baselineOutbox)
    }

    @Test("LoanAmortizationEngine computes equal-installment & equal-principal schedules and prepayment savings")
    func loanSchedulesAndPrepaymentSimulation() {
        // 1,000,000 CNY (100_000_000 fen), 3.60% (360 bps), 360 months (30 years)
        let equalInst = LoanAmortizationEngine.generateSchedule(
            principalMinor: 100_000_000,
            annualRateBps: 360,
            totalMonths: 360,
            method: .equalInstallment
        )
        #expect(equalInst.count == 360)
        #expect(equalInst.last?.endingBalanceMinor == 0)
        // Standard 100万 3.6% 30年 等额本息月供 ≈ ¥4546.45
        let firstMonthly = equalInst.first?.paymentMinor ?? 0
        #expect(firstMonthly >= 454_500 && firstMonthly <= 454_800)

        let equalPrin = LoanAmortizationEngine.generateSchedule(
            principalMinor: 100_000_000,
            annualRateBps: 360,
            totalMonths: 360,
            method: .equalPrincipal
        )
        #expect(equalPrin.count == 360)
        #expect(equalPrin.last?.endingBalanceMinor == 0)
        // First month interest = 100万 * 0.3% = 3000元, principal ≈ 2777.78元 -> total ≈ 5777.78元
        #expect((equalPrin.first?.paymentMinor ?? 0) > (equalPrin.last?.paymentMinor ?? 0))

        // Simulate 200,000 CNY extra prepayment: shortenTerm MUST save significantly more interest than reduceMonthlyPayment
        let simShorten = LoanAmortizationEngine.simulatePrepayment(
            remainingPrincipalMinor: 100_000_000,
            annualRateBps: 360,
            remainingMonths: 360,
            method: .equalInstallment,
            extraPrepaymentMinor: 20_000_000,
            strategy: .shortenTerm
        )
        let simReduce = LoanAmortizationEngine.simulatePrepayment(
            remainingPrincipalMinor: 100_000_000,
            annualRateBps: 360,
            remainingMonths: 360,
            method: .equalInstallment,
            extraPrepaymentMinor: 20_000_000,
            strategy: .reduceMonthlyPayment
        )
        #expect(simShorten.monthsSaved > 80)
        #expect(simReduce.monthsSaved == 0)
        #expect(simReduce.newMonthlyPaymentMinor < simReduce.oldMonthlyPaymentMinor)
        #expect(simShorten.savedInterestMinor > simReduce.savedInterestMinor)
    }

    @Test("WealthRepository integrates accounts, investments, and loans into panorama & daily snapshots")
    func panoramaAndDailySnapshots() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accountRepo = AccountRepository(database: db)
        let wealthRepo = WealthRepository(database: db)

        _ = try accountRepo.createAccount(
            CreateAccountInput(
                ledgerID: boot.ledgerID,
                name: "工资卡",
                type: .debitCard,
                initialBalanceMinor: 5_000_000, // 50,000 CNY
                actorID: boot.userID
            )
        )
        _ = try wealthRepo.createHolding(
            ledgerID: boot.ledgerID,
            symbol: "AU9999",
            name: "积存金",
            assetClass: .gold,
            initialUnitsMicros: 100 * WealthScale.microsPerUnit,
            initialAvgCostMicros: 600 * WealthScale.microsPerUnit // 60,000 CNY
        )
        let loan = try wealthRepo.createLoan(
            ledgerID: boot.ledgerID,
            title: "新能源车贷",
            loanType: .autoLoan,
            repaymentMethod: .equalInstallment,
            principalMinor: 10_000_000, // 100,000 CNY
            annualRateBps: 300,
            totalMonths: 36,
            startYearMonth: "2026-01"
        )

        let panorama = try wealthRepo.wealthPanorama(ledgerID: boot.ledgerID)
        #expect(panorama.cashAccountsMinor == 5_000_000)
        #expect(panorama.investmentMarketMinor == 6_000_000)
        #expect(panorama.loanLiabilityMinor == 10_000_000)
        #expect(panorama.netWorthMinor == 1_000_000) // 50k + 60k - 100k = 10k

        // Record monthly payment & verify remaining principal decreases
        let paid = try wealthRepo.recordMonthlyPayment(loanID: loan.id)
        #expect(paid.loan.paidMonths == 1)
        #expect(paid.loan.remainingPrincipalMinor < 10_000_000)

        // Upsert daily snapshot twice on same date -> single row updated in place
        let snap1 = try wealthRepo.recordOrUpdateDailySnapshot(ledgerID: boot.ledgerID, snapshotDate: "2026-12-24")
        let snap2 = try wealthRepo.recordOrUpdateDailySnapshot(ledgerID: boot.ledgerID, snapshotDate: "2026-12-25")
        let snap2Updated = try wealthRepo.recordOrUpdateDailySnapshot(ledgerID: boot.ledgerID, snapshotDate: "2026-12-25")
        #expect(snap1.snapshotDate == "2026-12-24")
        #expect(snap2.id == snap2Updated.id)
        let list = try wealthRepo.listSnapshots(ledgerID: boot.ledgerID)
        #expect(list.count == 2)
    }
}
