import Foundation
import Testing
@testable import LedgerCore

@Suite("v4.0 Gift Ledger & Financial Health Stress Test Suite")
struct GiftAndHealthTests {
    @Test("GiftLedgerRepository tracks bidirectional gifts, pending reciprocation, and auspicious suggestions")
    func giftLedgerReciprocationAndBalances() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let repo = GiftLedgerRepository(database: db)

        // Friend Zhang gave me 600 CNY at my wedding
        _ = try repo.addRecord(
            ledgerID: boot.ledgerID,
            contactName: "张伟",
            relation: .friend,
            direction: .received,
            eventType: .wedding,
            amountMinor: 60_000
        )
        // Colleague Li: I gave 500 CNY
        _ = try repo.addRecord(
            ledgerID: boot.ledgerID,
            contactName: "李明",
            relation: .colleague,
            direction: .given,
            eventType: .baby,
            amountMinor: 50_000
        )

        let ov = try repo.overview(ledgerID: boot.ledgerID)
        #expect(ov.totalReceivedMinor == 60_000)
        #expect(ov.totalGivenMinor == 50_000)
        #expect(ov.netBalanceMinor == 10_000)
        #expect(ov.pendingReciprocateContacts.count == 1)
        #expect(ov.pendingReciprocateContacts[0].contact.name == "张伟")
        // Received 600 -> next auspicious tier = 800 CNY (80_000 fen)
        #expect(ov.pendingReciprocateContacts[0].suggestedReturnMinor == 80_000)
    }

    @Test("FinancialHealthEngine computes 6-dimension health score and accurate unemployment stress test runway")
    func healthCheckAndStressTest() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accRepo = AccountRepository(database: db)
        let engine = FinancialHealthEngine(database: db)

        _ = try accRepo.createAccount(
            CreateAccountInput(ledgerID: boot.ledgerID, name: "储蓄卡", type: .debitCard, initialBalanceMinor: 10_000_000, actorID: boot.userID)
        )
        let report = try engine.evaluateHealth(ledgerID: boot.ledgerID)
        #expect(report.dimensions.count == 6)
        #expect(report.overallScore >= 50 && report.overallScore <= 100)
        #expect(report.liquidAssetsMinor == 10_000_000)

        // Stress test: 100,000 CNY liquid, 20,000 shock -> 80,000 left;
        // 0 income (100% drop), 5,000 fixed + 5,000 discretionary cut 40% (3,000) = 8,000/mo burn -> 10 months = 300 days survival!
        let stress = FinancialHealthEngine.runStressTest(
            StressTestInput(
                liquidAssetsMinor: 10_000_000,
                monthlyIncomeMinor: 1_500_000,
                monthlyFixedOutflowMinor: 500_000,
                monthlyDiscretionaryMinor: 500_000,
                unemploymentMonths: 6,
                incomeDropPercent: 100,
                emergencyShockMinor: 2_000_000,
                cutDiscretionaryPercent: 40
            )
        )
        #expect(stress.postShockLiquidMinor == 8_000_000)
        #expect(stress.crisisMonthlyBurnMinor == 800_000)
        #expect(stress.survivalDays == 300)
        #expect(stress.isSurvivable == true)
        #expect(stress.endingBalanceAfterCrisisMinor == 3_200_000)
    }
}
