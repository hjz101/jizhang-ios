import Foundation

public struct HealthDimensionScore: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let score: Int // 0...100
    public let metricText: String
    public let advice: String

    public init(id: String, title: String, score: Int, metricText: String, advice: String) {
        self.id = id
        self.title = title
        self.score = min(max(score, 0), 100)
        self.metricText = metricText
        self.advice = advice
    }
}

public struct FinancialHealthReport: Sendable, Equatable {
    public let overallScore: Int // 0...100
    public let grade: String // S / A / B / C / D
    public let summaryHeadline: String
    public let dimensions: [HealthDimensionScore]
    public let liquidAssetsMinor: Int64
    public let monthlyIncomeMinor: Int64
    public let monthlyExpenseMinor: Int64
    public let monthlyFixedOutflowMinor: Int64
    public let emergencyMonths: Decimal

    public init(
        overallScore: Int,
        grade: String,
        summaryHeadline: String,
        dimensions: [HealthDimensionScore],
        liquidAssetsMinor: Int64,
        monthlyIncomeMinor: Int64,
        monthlyExpenseMinor: Int64,
        monthlyFixedOutflowMinor: Int64,
        emergencyMonths: Decimal
    ) {
        self.overallScore = overallScore
        self.grade = grade
        self.summaryHeadline = summaryHeadline
        self.dimensions = dimensions
        self.liquidAssetsMinor = liquidAssetsMinor
        self.monthlyIncomeMinor = monthlyIncomeMinor
        self.monthlyExpenseMinor = monthlyExpenseMinor
        self.monthlyFixedOutflowMinor = monthlyFixedOutflowMinor
        self.emergencyMonths = emergencyMonths
    }
}

public struct StressTestInput: Sendable, Equatable {
    public var liquidAssetsMinor: Int64
    public var monthlyIncomeMinor: Int64
    public var monthlyFixedOutflowMinor: Int64
    public var monthlyDiscretionaryMinor: Int64
    public var unemploymentMonths: Int
    public var incomeDropPercent: Int
    public var emergencyShockMinor: Int64
    public var cutDiscretionaryPercent: Int

    public init(
        liquidAssetsMinor: Int64,
        monthlyIncomeMinor: Int64,
        monthlyFixedOutflowMinor: Int64,
        monthlyDiscretionaryMinor: Int64,
        unemploymentMonths: Int = 6,
        incomeDropPercent: Int = 100,
        emergencyShockMinor: Int64 = 0,
        cutDiscretionaryPercent: Int = 40
    ) {
        self.liquidAssetsMinor = liquidAssetsMinor
        self.monthlyIncomeMinor = max(0, monthlyIncomeMinor)
        self.monthlyFixedOutflowMinor = max(0, monthlyFixedOutflowMinor)
        self.monthlyDiscretionaryMinor = max(0, monthlyDiscretionaryMinor)
        self.unemploymentMonths = min(max(unemploymentMonths, 1), 24)
        self.incomeDropPercent = min(max(incomeDropPercent, 0), 100)
        self.emergencyShockMinor = max(0, emergencyShockMinor)
        self.cutDiscretionaryPercent = min(max(cutDiscretionaryPercent, 0), 90)
    }
}

public struct StressTestResult: Sendable, Equatable {
    public let crisisMonthlyIncomeMinor: Int64
    public let crisisMonthlyExpenseMinor: Int64
    public let crisisMonthlyBurnMinor: Int64
    public let postShockLiquidMinor: Int64
    public let survivalDays: Int
    public let endingBalanceAfterCrisisMinor: Int64
    public let isSurvivable: Bool
    public let verdict: String

    public init(
        crisisMonthlyIncomeMinor: Int64,
        crisisMonthlyExpenseMinor: Int64,
        crisisMonthlyBurnMinor: Int64,
        postShockLiquidMinor: Int64,
        survivalDays: Int,
        endingBalanceAfterCrisisMinor: Int64,
        isSurvivable: Bool,
        verdict: String
    ) {
        self.crisisMonthlyIncomeMinor = crisisMonthlyIncomeMinor
        self.crisisMonthlyExpenseMinor = crisisMonthlyExpenseMinor
        self.crisisMonthlyBurnMinor = crisisMonthlyBurnMinor
        self.postShockLiquidMinor = postShockLiquidMinor
        self.survivalDays = survivalDays
        self.endingBalanceAfterCrisisMinor = endingBalanceAfterCrisisMinor
        self.isSurvivable = isSurvivable
        self.verdict = verdict
    }
}

/// 6-dimension personal financial health checkup & unemployment/emergency shock stress test engine.
public struct FinancialHealthEngine: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    public func evaluateHealth(ledgerID: UUID, referenceDate: Date = Date()) throws -> FinancialHealthReport {
        let wealthRepo = WealthRepository(database: database)
        let insights = InsightsService(database: database)
        let installmentRepo = InstallmentPlanRepository(database: database)

        let panorama = try wealthRepo.wealthPanorama(ledgerID: ledgerID)
        let installmentSummary = (try? installmentRepo.summary(ledgerID: ledgerID))
        let liquidAssets = max(0, panorama.cashAccountsMinor + panorama.investmentMarketMinor - panorama.creditDebtMinor)

        let cal = Calendar(identifier: .gregorian)
        var sumIncome: Int64 = 0
        var sumExpense: Int64 = 0
        var monthsWithData = 0
        for offset in 0..<3 {
            if let d = cal.date(byAdding: .month, value: -offset, to: referenceDate) {
                let c = cal.dateComponents([.year, .month], from: d)
                if let y = c.year, let m = c.month,
                   let s = try? insights.monthlySummary(ledgerID: ledgerID, year: y, month: m, refundMode: .byOccurrenceMonth) {
                    if s.disposableIncomeMinor > 0 || s.netExpenseMinor > 0 {
                        sumIncome += s.disposableIncomeMinor
                        sumExpense += s.netExpenseMinor
                        monthsWithData += 1
                    }
                }
            }
        }
        let avgIncome = monthsWithData > 0 ? sumIncome / Int64(monthsWithData) : 0
        let avgExpense = monthsWithData > 0 ? sumExpense / Int64(monthsWithData) : 0
        let lockedDebtMonthly = panorama.monthlyLoanPaymentMinor + (installmentSummary?.monthlyLockedOutflowMinor ?? 0)
        let totalMonthlyOut = max(1, avgExpense + panorama.monthlyLoanPaymentMinor)

        // 1. Emergency Fund Runway (Target >= 6 months)
        let emergencyMonths: Decimal = Decimal(liquidAssets) / Decimal(totalMonthlyOut)
        let emergencyScore = min(100, Int(NSDecimalNumber(decimal: (emergencyMonths / Decimal(6)) * Decimal(100)).doubleValue.rounded()))
        let emergencyMonthsStr = String(format: "%.1f 个月", NSDecimalNumber(decimal: emergencyMonths).doubleValue)

        // 2. Savings Rate (Target >= 30%)
        let savingsRate: Double = avgIncome > 0 ? max(0, Double(avgIncome - avgExpense) / Double(avgIncome)) : 0
        let savingsScore = min(100, Int(((savingsRate / 0.30) * 100.0).rounded()))

        // 3. Debt-to-Income Ratio (DTI <= 20% = 100, >= 60% = 0)
        let dti: Double = avgIncome > 0 ? Double(lockedDebtMonthly) / Double(avgIncome) : (lockedDebtMonthly > 0 ? 0.5 : 0.0)
        let dtiScore: Int = {
            if dti <= 0.20 { return 100 }
            if dti >= 0.60 { return 10 }
            return Int((100.0 - ((dti - 0.20) / 0.40) * 90.0).rounded())
        }()

        // 4. Impulse Discipline (recent 30d impulse share <= 10% = 100)
        let recent30Ms = currentTimestampMs() - 30 * 86_400_000
        let (impulse30, total30) = try database.reader.read { db -> (Int64, Int64) in
            let imp = try Int64.fetchOne(
                db,
                sql: "SELECT COALESCE(SUM(amount_minor), 0) FROM transactions WHERE ledger_id = ? AND kind = 'expense' AND spend_intent = 'impulse' AND occurred_at >= ? AND deleted_at IS NULL",
                arguments: [ledgerID.uuidString, recent30Ms]
            ) ?? 0
            let tot = try Int64.fetchOne(
                db,
                sql: "SELECT COALESCE(SUM(amount_minor), 0) FROM transactions WHERE ledger_id = ? AND kind = 'expense' AND occurred_at >= ? AND deleted_at IS NULL",
                arguments: [ledgerID.uuidString, recent30Ms]
            ) ?? 0
            return (imp, tot)
        }
        let impulseShare: Double = total30 > 0 ? Double(impulse30) / Double(total30) : 0
        let disciplineScore = max(15, min(100, Int((100.0 - max(0, impulseShare - 0.05) * 200.0).rounded())))

        // 5. Asset Diversification (having both liquid cash and investments boosts score)
        let diversificationScore: Int = {
            if panorama.totalAssetsMinor <= 0 { return 40 }
            let invShare = Double(panorama.investmentMarketMinor) / Double(panorama.totalAssetsMinor)
            if invShare >= 0.20 && invShare <= 0.75 { return 95 }
            if invShare > 0 { return 78 }
            return 60
        }()

        // 6. Net Worth Solvency (Assets vs Liabilities)
        let solvencyScore: Int = {
            if panorama.totalLiabilitiesMinor == 0 { return 100 }
            let ratio = Double(panorama.totalAssetsMinor) / Double(max(1, panorama.totalLiabilitiesMinor))
            return min(100, max(15, Int((ratio * 50.0).rounded())))
        }()

        let dimensions: [HealthDimensionScore] = [
            .init(
                id: "emergency",
                title: "应急安全垫",
                score: emergencyScore,
                metricText: emergencyMonthsStr,
                advice: emergencyScore >= 85 ? "流动资金充足，抗风险能力优秀。" : "建议逐步攒足 6 个月刚性开销作为应急备用金。"
            ),
            .init(
                id: "savings",
                title: "储蓄转化率",
                score: savingsScore,
                metricText: "\(Int((savingsRate * 100).rounded()))%",
                advice: savingsScore >= 80 ? "储蓄节奏非常健康。" : "尝试将发薪日先储蓄 20%~30%，剩余再安排日常消费。"
            ),
            .init(
                id: "dti",
                title: "负债收入比",
                score: dtiScore,
                metricText: "\(Int((dti * 100).rounded()))%",
                advice: dtiScore >= 80 ? "月供与分期负担处于安全区间。" : "固定月供/分期占比较高，暂缓新增大额分期。"
            ),
            .init(
                id: "discipline",
                title: "消费清醒度",
                score: disciplineScore,
                metricText: "冲动占比 \(Int((impulseShare * 100).rounded()))%",
                advice: disciplineScore >= 85 ? "冲动消费控制极佳。" : "大额非刚需建议优先丢进 72 小时冷静期。"
            ),
            .init(
                id: "diversification",
                title: "资产多元化",
                score: diversificationScore,
                metricText: panorama.investmentMarketMinor > 0 ? "现金 + 投资配置" : "纯现金资产",
                advice: diversificationScore >= 80 ? "流动性与增值资产配比均衡。" : "可留足应急金后适度配置稳健理财/宽基定投。"
            ),
            .init(
                id: "solvency",
                title: "资产偿付力",
                score: solvencyScore,
                metricText: panorama.netWorthMinor >= 0 ? "净资产为正" : "负债高于资产",
                advice: solvencyScore >= 80 ? "资产负债结构稳健。" : "优先降低高息负债或提前还本减压。"
            )
        ]

        let overall = Int((
            Double(emergencyScore) * 0.25 +
            Double(savingsScore) * 0.20 +
            Double(dtiScore) * 0.20 +
            Double(disciplineScore) * 0.15 +
            Double(diversificationScore) * 0.10 +
            Double(solvencyScore) * 0.10
        ).rounded())

        let (grade, headline): (String, String) = {
            switch overall {
            case 88...100: ("S", "财务堡垒级 · 现金流与抗风险能力双优")
            case 75..<88: ("A", "健康稳健 · 保持当前储蓄与消费节奏")
            case 60..<75: ("B", "平稳可控 · 补强应急垫与冲动防线即可跃升")
            case 45..<60: ("C", "轻度承压 · 建议压缩弹性消费并警惕分期负债")
            default: ("D", "预警状态 · 立即建立刚性止血计划与应急储备")
            }
        }()

        return FinancialHealthReport(
            overallScore: overall,
            grade: grade,
            summaryHeadline: headline,
            dimensions: dimensions,
            liquidAssetsMinor: liquidAssets,
            monthlyIncomeMinor: avgIncome,
            monthlyExpenseMinor: avgExpense,
            monthlyFixedOutflowMinor: lockedDebtMonthly,
            emergencyMonths: emergencyMonths
        )
    }

    public static func runStressTest(_ input: StressTestInput) -> StressTestResult {
        let keptIncomeRatio = Decimal(100 - input.incomeDropPercent) / Decimal(100)
        let keptDiscRatio = Decimal(100 - input.cutDiscretionaryPercent) / Decimal(100)

        let crisisIncome = roundFen(Decimal(input.monthlyIncomeMinor) * keptIncomeRatio)
        let crisisDisc = roundFen(Decimal(input.monthlyDiscretionaryMinor) * keptDiscRatio)
        let crisisExpense = input.monthlyFixedOutflowMinor + crisisDisc
        let monthlyBurn = max(0, crisisExpense - crisisIncome)

        let postShock = input.liquidAssetsMinor - input.emergencyShockMinor
        let ending = postShock + (crisisIncome - crisisExpense) * Int64(input.unemploymentMonths)

        let survivalDays: Int
        if postShock <= 0 {
            survivalDays = 0
        } else if monthlyBurn == 0 {
            survivalDays = 9999
        } else {
            let daysDec = (Decimal(postShock) / Decimal(monthlyBurn)) * Decimal(30)
            survivalDays = min(9999, max(0, NSDecimalNumber(decimal: daysDec).intValue))
        }

        let survivable = ending >= 0
        let verdict: String
        if survivable {
            verdict = "安全通过压力测试！即便遭遇 \(input.unemploymentMonths) 个月极端冲击，期末仍结余 \(Money.format(ending, currencyCode: "CNY"))。"
        } else {
            verdict = "抗压不足：极端情境下预计可撑 \(survivalDays) 天，存在 \(Money.format(abs(ending), currencyCode: "CNY")) 资金缺口，建议提前补厚应急垫。"
        }

        return StressTestResult(
            crisisMonthlyIncomeMinor: crisisIncome,
            crisisMonthlyExpenseMinor: crisisExpense,
            crisisMonthlyBurnMinor: monthlyBurn,
            postShockLiquidMinor: postShock,
            survivalDays: survivalDays,
            endingBalanceAfterCrisisMinor: ending,
            isSurvivable: survivable,
            verdict: verdict
        )
    }

    private static func roundFen(_ value: Decimal) -> Int64 {
        var mutable = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &mutable, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }
}
