import Foundation
import Testing
@testable import LedgerCore

@Suite("Safe SQL Analytics Sandbox & Cashflow Simulator Tests")
struct AnalystAndCashflowTests {
    @Test("SafeSQLAnalyticsEngine blocks all non-read-only SQL injection and DDL/DML attempts")
    func sqlSandboxBlocksUnsafeQueries() {
        let unsafeQueries = [
            "DELETE FROM transactions",
            "DROP TABLE ledgers",
            "SELECT * FROM transactions; DROP TABLE accounts",
            "PRAGMA table_info(transactions)",
            "UPDATE transactions SET amount_minor = 1",
            "SELECT * FROM transactions -- comment bypass",
            "WITH x AS (SELECT 1) INSERT INTO accounts VALUES (1)",
            "ATTACH DATABASE '/tmp/pwn.db' AS pwn"
        ]
        for query in unsafeQueries {
            #expect(throws: SQLSandboxError.self) {
                _ = try SafeSQLAnalyticsEngine.validateReadOnlySQL(query)
            }
        }

        let safe = try? SafeSQLAnalyticsEngine.validateReadOnlySQL("  SELECT merchant, SUM(amount_minor) FROM transactions WHERE deleted_at IS NULL GROUP BY merchant;  ")
        #expect(safe != nil)
    }

    @Test("SafeSQLAnalyticsEngine executes presets and extracts chart points accurately")
    func sqlPresetsReturnStructuredDataAndChartPoints() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)
        let card = try accRepo.createAccount(
            CreateAccountInput(ledgerID: boot.ledgerID, name: "借记卡", type: .debitCard, initialBalanceMinor: 200_000, actorID: boot.userID)
        )
        _ = try txRepo.createExpense(
            CreateExpenseInput(ledgerID: boot.ledgerID, accountID: card.id, amountMinor: 60_000, occurredAtMs: 1_760_000_000_000, merchant: "山姆", actorID: boot.userID)
        )
        _ = try txRepo.createExpense(
            CreateExpenseInput(ledgerID: boot.ledgerID, accountID: card.id, amountMinor: 25_000, occurredAtMs: 1_760_100_000_000, merchant: "星巴克", actorID: boot.userID)
        )

        let engine = SafeSQLAnalyticsEngine(database: db)
        let res = try engine.runPreset(.topMerchants, ledgerID: boot.ledgerID)
        #expect(res.rows.count == 2)
        #expect(res.rows[0][0] == "山姆")
        #expect(res.chartType == .bar)
        #expect(res.chartPoints.count == 2)
        #expect(res.chartPoints[0].value == 600.0)
    }

    @Test("CashflowSimulatorService projects baseline vs what-if scenario, detects shortfall and target month")
    func cashflowSimulationAccuracy() {
        let input = CashflowSimulationInput(
            startingNetLiquidMinor: 10_000_000,     // 100,000 CNY
            baselineMonthlyIncomeMinor: 1_500_000,  // 15,000 CNY
            baselineMonthlyExpenseMinor: 1_000_000, // 10,000 CNY (baseline saves 5,000/mo)
            monthlyIncomeDeltaMinor: 300_000,       // +3,000/mo raise
            monthlyExpenseCutMinor: 200_000,        // -2,000/mo expense cut (scenario saves 10,000/mo)
            annualYieldBps: 0,                      // 0% yield for exact hand-check
            horizonMonths: 12,
            oneTimePurchaseMinor: 2_000_000,        // 20,000 CNY purchase at month 3
            oneTimePurchaseMonth: 3,
            savingsTargetMinor: 15_000_000          // 150,000 CNY target
        )
        let report = CashflowSimulatorService.simulate(input)
        #expect(report.points.count == 12)
        // Baseline: 100k + 12 * 5k = 160k (16_000_000)
        #expect(report.baselineEndingMinor == 16_000_000)
        // Scenario: 100k + 12 * 10k - 20k = 200k (20_000_000)
        #expect(report.scenarioEndingMinor == 20_000_000)
        #expect(report.netGainVsBaselineMinor == 4_000_000)
        #expect(report.firstNegativeMonth == nil)
        // Month 1: 110k, M2: 120k, M3: 110k (-20k), M4: 120k, M5: 130k, M6: 140k, M7: 150k -> targetReachedMonth == 7
        #expect(report.targetReachedMonth == 7)
    }
}
