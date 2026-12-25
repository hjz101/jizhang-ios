import Foundation

public struct CashflowSimulationInput: Sendable, Equatable {
    public var startingNetLiquidMinor: Int64
    public var baselineMonthlyIncomeMinor: Int64
    public var baselineMonthlyExpenseMinor: Int64
    public var monthlyIncomeDeltaMinor: Int64
    public var monthlyExpenseCutMinor: Int64
    public var annualYieldBps: Int
    public var horizonMonths: Int
    public var oneTimePurchaseMinor: Int64
    public var oneTimePurchaseMonth: Int
    public var savingsTargetMinor: Int64

    public init(
        startingNetLiquidMinor: Int64,
        baselineMonthlyIncomeMinor: Int64,
        baselineMonthlyExpenseMinor: Int64,
        monthlyIncomeDeltaMinor: Int64 = 0,
        monthlyExpenseCutMinor: Int64 = 0,
        annualYieldBps: Int = 250,
        horizonMonths: Int = 24,
        oneTimePurchaseMinor: Int64 = 0,
        oneTimePurchaseMonth: Int = 6,
        savingsTargetMinor: Int64 = 0
    ) {
        self.startingNetLiquidMinor = startingNetLiquidMinor
        self.baselineMonthlyIncomeMinor = max(0, baselineMonthlyIncomeMinor)
        self.baselineMonthlyExpenseMinor = max(0, baselineMonthlyExpenseMinor)
        self.monthlyIncomeDeltaMinor = monthlyIncomeDeltaMinor
        self.monthlyExpenseCutMinor = max(0, monthlyExpenseCutMinor)
        self.annualYieldBps = min(max(annualYieldBps, 0), 3000)
        self.horizonMonths = min(max(horizonMonths, 1), 120)
        self.oneTimePurchaseMinor = max(0, oneTimePurchaseMinor)
        self.oneTimePurchaseMonth = max(1, oneTimePurchaseMonth)
        self.savingsTargetMinor = max(0, savingsTargetMinor)
    }
}

public struct CashflowMonthPoint: Sendable, Equatable, Identifiable {
    public var id: Int { monthIndex }
    public let monthIndex: Int
    public let yearMonth: String
    public let baselineBalanceMinor: Int64
    public let scenarioBalanceMinor: Int64
    public let monthlyNetCashflowMinor: Int64

    public init(
        monthIndex: Int,
        yearMonth: String,
        baselineBalanceMinor: Int64,
        scenarioBalanceMinor: Int64,
        monthlyNetCashflowMinor: Int64
    ) {
        self.monthIndex = monthIndex
        self.yearMonth = yearMonth
        self.baselineBalanceMinor = baselineBalanceMinor
        self.scenarioBalanceMinor = scenarioBalanceMinor
        self.monthlyNetCashflowMinor = monthlyNetCashflowMinor
    }
}

public struct CashflowSimulationReport: Sendable, Equatable {
    public let points: [CashflowMonthPoint]
    public let baselineEndingMinor: Int64
    public let scenarioEndingMinor: Int64
    public let netGainVsBaselineMinor: Int64
    public let lowestScenarioBalanceMinor: Int64
    public let firstNegativeMonth: Int?
    public let targetReachedMonth: Int?

    public init(
        points: [CashflowMonthPoint],
        baselineEndingMinor: Int64,
        scenarioEndingMinor: Int64,
        netGainVsBaselineMinor: Int64,
        lowestScenarioBalanceMinor: Int64,
        firstNegativeMonth: Int?,
        targetReachedMonth: Int?
    ) {
        self.points = points
        self.baselineEndingMinor = baselineEndingMinor
        self.scenarioEndingMinor = scenarioEndingMinor
        self.netGainVsBaselineMinor = netGainVsBaselineMinor
        self.lowestScenarioBalanceMinor = lowestScenarioBalanceMinor
        self.firstNegativeMonth = firstNegativeMonth
        self.targetReachedMonth = targetReachedMonth
    }
}

/// 100% offline exact-Decimal future 12~60 month cashflow & wealth runway simulator.
public struct CashflowSimulatorService: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    public func baselineInput(ledgerID: UUID, horizonMonths: Int = 24, referenceDate: Date = Date()) throws -> CashflowSimulationInput {
        let wealthRepo = WealthRepository(database: database)
        let insights = InsightsService(database: database)
        let panorama = try wealthRepo.wealthPanorama(ledgerID: ledgerID)
        let startingLiquid = panorama.cashAccountsMinor + panorama.investmentMarketMinor - panorama.creditDebtMinor

        let cal = Calendar(identifier: .gregorian)
        var totalIncome: Int64 = 0
        var totalExpense: Int64 = 0
        var countedMonths = 0

        for offset in 0..<3 {
            if let date = cal.date(byAdding: .month, value: -offset, to: referenceDate) {
                let comps = cal.dateComponents([.year, .month], from: date)
                if let y = comps.year, let m = comps.month,
                   let summary = try? insights.monthlySummary(ledgerID: ledgerID, year: y, month: m, refundMode: .byOccurrenceMonth) {
                    if summary.disposableIncomeMinor > 0 || summary.netExpenseMinor > 0 {
                        totalIncome += summary.disposableIncomeMinor
                        totalExpense += summary.netExpenseMinor
                        countedMonths += 1
                    }
                }
            }
        }

        let avgIncome: Int64 = countedMonths > 0 ? (totalIncome / Int64(countedMonths)) : 1_000_000
        let avgExpense: Int64 = countedMonths > 0 ? (totalExpense / Int64(countedMonths)) : 500_000
        let monthlyLoan = panorama.monthlyLoanPaymentMinor

        return CashflowSimulationInput(
            startingNetLiquidMinor: startingLiquid,
            baselineMonthlyIncomeMinor: avgIncome,
            baselineMonthlyExpenseMinor: avgExpense + monthlyLoan,
            horizonMonths: horizonMonths
        )
    }

    public static func simulate(
        _ input: CashflowSimulationInput,
        startDate: Date = Date()
    ) -> CashflowSimulationReport {
        let cal = Calendar(identifier: .gregorian)
        let monthlyYield = Decimal(input.annualYieldBps) / Decimal(10_000) / Decimal(12)

        let baselineNetFlow = input.baselineMonthlyIncomeMinor - input.baselineMonthlyExpenseMinor
        let scenarioIncome = max(0, input.baselineMonthlyIncomeMinor + input.monthlyIncomeDeltaMinor)
        let scenarioExpense = max(0, input.baselineMonthlyExpenseMinor - input.monthlyExpenseCutMinor)
        let scenarioBaseNetFlow = scenarioIncome - scenarioExpense

        var baselineBal = input.startingNetLiquidMinor
        var scenarioBal = input.startingNetLiquidMinor
        var lowestScenario = scenarioBal
        var firstNegative: Int?
        var targetReached: Int? = (input.savingsTargetMinor > 0 && scenarioBal >= input.savingsTargetMinor) ? 0 : nil

        var points: [CashflowMonthPoint] = []
        points.reserveCapacity(input.horizonMonths)

        for m in 1...input.horizonMonths {
            let monthDate = cal.date(byAdding: .month, value: m, to: startDate) ?? startDate
            let comps = cal.dateComponents([.year, .month], from: monthDate)
            let ym = String(format: "%04d-%02d", comps.year ?? 2026, comps.month ?? 1)

            // Apply yield only on positive balances.
            let baseYield = baselineBal > 0 ? roundFen(Decimal(baselineBal) * monthlyYield) : 0
            let scenYield = scenarioBal > 0 ? roundFen(Decimal(scenarioBal) * monthlyYield) : 0

            let oneTime = (input.oneTimePurchaseMinor > 0 && m == input.oneTimePurchaseMonth)
                ? input.oneTimePurchaseMinor
                : 0

            let monthFlow = scenarioBaseNetFlow + scenYield - oneTime
            baselineBal += baselineNetFlow + baseYield
            scenarioBal += monthFlow

            if scenarioBal < lowestScenario {
                lowestScenario = scenarioBal
            }
            if firstNegative == nil && scenarioBal < 0 {
                firstNegative = m
            }
            if targetReached == nil && input.savingsTargetMinor > 0 && scenarioBal >= input.savingsTargetMinor {
                targetReached = m
            }

            points.append(
                CashflowMonthPoint(
                    monthIndex: m,
                    yearMonth: ym,
                    baselineBalanceMinor: baselineBal,
                    scenarioBalanceMinor: scenarioBal,
                    monthlyNetCashflowMinor: monthFlow
                )
            )
        }

        return CashflowSimulationReport(
            points: points,
            baselineEndingMinor: baselineBal,
            scenarioEndingMinor: scenarioBal,
            netGainVsBaselineMinor: scenarioBal - baselineBal,
            lowestScenarioBalanceMinor: lowestScenario,
            firstNegativeMonth: firstNegative,
            targetReachedMonth: targetReached
        )
    }

    private static func roundFen(_ value: Decimal) -> Int64 {
        var mutable = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &mutable, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }
}
