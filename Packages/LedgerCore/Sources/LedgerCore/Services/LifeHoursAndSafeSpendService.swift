import Foundation
import GRDB

public enum LifeHoursFormatter {
    /// Converts a monetary minor-unit amount into integer work minutes using exact Decimal plain rounding.
    public static func minutes(forAmountMinor amountMinor: Int64, hourlyRateMinor: Int64) -> Int64? {
        guard hourlyRateMinor > 0 else { return nil }
        if amountMinor == 0 { return 0 }
        var raw = (Decimal(amountMinor) * Decimal(60)) / Decimal(hourlyRateMinor)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &raw, 0, .plain)
        let number = NSDecimalNumber(decimal: rounded)
        guard number != .notANumber else { return nil }
        return number.int64Value
    }

    /// Formats integer minutes as human-readable Chinese work time:
    /// `< 60m` -> `"24 分钟"`, `< dailyStandardMinutes` -> `"3.2 小时"`, `>= dailyStandardMinutes` -> `"1.5 天班"`.
    public static func format(minutes: Int64, dailyStandardMinutes: Int = 480) -> String {
        let negative = minutes < 0
        let absMinutes: Int64 = minutes == Int64.min ? Int64.max : abs(minutes)
        let prefix = negative ? "-" : ""
        let dayMinutes = Int64(max(dailyStandardMinutes, 60))

        if absMinutes < 60 {
            return "\(prefix)\(absMinutes) 分钟"
        }
        if absMinutes < dayMinutes {
            let hoursText = formatOneDecimal(numerator: absMinutes, denominator: 60)
            return "\(prefix)\(hoursText) 小时"
        }
        let daysText = formatOneDecimal(numerator: absMinutes, denominator: dayMinutes)
        return "\(prefix)\(daysText) 天班"
    }

    /// Compact form for transaction rows and badges (`"24分"` / `"3.2h"` / `"1.5天班"`).
    public static func formatCompact(minutes: Int64, dailyStandardMinutes: Int = 480) -> String {
        let negative = minutes < 0
        let absMinutes: Int64 = minutes == Int64.min ? Int64.max : abs(minutes)
        let prefix = negative ? "-" : ""
        let dayMinutes = Int64(max(dailyStandardMinutes, 60))

        if absMinutes < 60 {
            return "\(prefix)\(absMinutes)分钟"
        }
        if absMinutes < dayMinutes {
            let hoursText = formatOneDecimal(numerator: absMinutes, denominator: 60)
            return "\(prefix)\(hoursText)小时"
        }
        let daysText = formatOneDecimal(numerator: absMinutes, denominator: dayMinutes)
        return "\(prefix)\(daysText)天班"
    }

    public static func compactLabel(
        amountMinor: Int64,
        hourlyRateMinor: Int64,
        dailyStandardMinutes: Int = 480
    ) -> String? {
        guard let mins = minutes(forAmountMinor: amountMinor, hourlyRateMinor: hourlyRateMinor) else {
            return nil
        }
        return formatCompact(minutes: mins, dailyStandardMinutes: dailyStandardMinutes)
    }

    private static func formatOneDecimal(numerator: Int64, denominator: Int64) -> String {
        var raw = Decimal(numerator) / Decimal(denominator)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &raw, 1, .plain)
        let rawString = NSDecimalNumber(decimal: rounded).stringValue
        if rawString.hasSuffix(".0") {
            return String(rawString.dropLast(2))
        }
        return rawString
    }
}

public struct LifeHoursReferenceRate: Sendable, Equatable {
    public let hourlyRateMinor: Int64
    public let dailyStandardMinutes: Int
    public let sourceLabel: String
    public let currencyCode: String
    public let totalLoggedMinutesThisMonth: Int
    public let estimatedMonthlyIncomeMinor: Int64
    public let primaryProfileID: UUID?
    public let primaryProfileName: String?

    public init(
        hourlyRateMinor: Int64,
        dailyStandardMinutes: Int,
        sourceLabel: String,
        currencyCode: String,
        totalLoggedMinutesThisMonth: Int,
        estimatedMonthlyIncomeMinor: Int64,
        primaryProfileID: UUID?,
        primaryProfileName: String?
    ) {
        self.hourlyRateMinor = hourlyRateMinor
        self.dailyStandardMinutes = dailyStandardMinutes
        self.sourceLabel = sourceLabel
        self.currencyCode = currencyCode
        self.totalLoggedMinutesThisMonth = totalLoggedMinutesThisMonth
        self.estimatedMonthlyIncomeMinor = estimatedMonthlyIncomeMinor
        self.primaryProfileID = primaryProfileID
        self.primaryProfileName = primaryProfileName
    }
}

public enum SafeToSpendStatus: String, Sendable, Equatable {
    case comfortable
    case tight
    case overspent
    case unconfigured
}

public struct SafeToSpendSummary: Sendable, Equatable {
    public let year: Int
    public let month: Int
    public let currencyCode: String
    public let monthlyIncomeBaseMinor: Int64
    public let incomeBaseSource: String
    public let upcomingFixedBillsMinor: Int64
    public let savingsTargetMinor: Int64
    public let spentNetMinor: Int64
    public let remainingDiscretionaryMinor: Int64
    public let daysRemainingIncludingToday: Int
    public let dailyBudgetFromStartOfTodayMinor: Int64
    public let todaySpentMinor: Int64
    public let todayRemainingMinor: Int64
    public let status: SafeToSpendStatus
    public let breakevenTargetMinor: Int64
    public let earnedSoFarMinor: Int64
    public let isBreakevenReached: Bool
    public let breakevenProgressRatio: Decimal?
    public let estimatedBreakevenDay: Int?
    public let savedLifeMinutesThisMonth: Int64?

    public init(
        year: Int,
        month: Int,
        currencyCode: String,
        monthlyIncomeBaseMinor: Int64,
        incomeBaseSource: String,
        upcomingFixedBillsMinor: Int64,
        savingsTargetMinor: Int64,
        spentNetMinor: Int64,
        remainingDiscretionaryMinor: Int64,
        daysRemainingIncludingToday: Int,
        dailyBudgetFromStartOfTodayMinor: Int64,
        todaySpentMinor: Int64,
        todayRemainingMinor: Int64,
        status: SafeToSpendStatus,
        breakevenTargetMinor: Int64,
        earnedSoFarMinor: Int64,
        isBreakevenReached: Bool,
        breakevenProgressRatio: Decimal?,
        estimatedBreakevenDay: Int?,
        savedLifeMinutesThisMonth: Int64?
    ) {
        self.year = year
        self.month = month
        self.currencyCode = currencyCode
        self.monthlyIncomeBaseMinor = monthlyIncomeBaseMinor
        self.incomeBaseSource = incomeBaseSource
        self.upcomingFixedBillsMinor = upcomingFixedBillsMinor
        self.savingsTargetMinor = savingsTargetMinor
        self.spentNetMinor = spentNetMinor
        self.remainingDiscretionaryMinor = remainingDiscretionaryMinor
        self.daysRemainingIncludingToday = daysRemainingIncludingToday
        self.dailyBudgetFromStartOfTodayMinor = dailyBudgetFromStartOfTodayMinor
        self.todaySpentMinor = todaySpentMinor
        self.todayRemainingMinor = todayRemainingMinor
        self.status = status
        self.breakevenTargetMinor = breakevenTargetMinor
        self.earnedSoFarMinor = earnedSoFarMinor
        self.isBreakevenReached = isBreakevenReached
        self.breakevenProgressRatio = breakevenProgressRatio
        self.estimatedBreakevenDay = estimatedBreakevenDay
        self.savedLifeMinutesThisMonth = savedLifeMinutesThisMonth
    }
}

public struct WorkHoursAllocationItem: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let categoryID: UUID?
    public let amountMinor: Int64
    public let lifeMinutes: Int64
    public let shareRatio: Decimal
    public let isSavings: Bool
    public let icon: String?
    public let colorToken: String?

    public init(
        id: String,
        title: String,
        categoryID: UUID? = nil,
        amountMinor: Int64,
        lifeMinutes: Int64,
        shareRatio: Decimal,
        isSavings: Bool,
        icon: String? = nil,
        colorToken: String? = nil
    ) {
        self.id = id
        self.title = title
        self.categoryID = categoryID
        self.amountMinor = amountMinor
        self.lifeMinutes = lifeMinutes
        self.shareRatio = shareRatio
        self.isSavings = isSavings
        self.icon = icon
        self.colorToken = colorToken
    }
}

public struct WorkHoursAllocationSummary: Sendable, Equatable {
    public let totalReferenceMinutes: Int64
    public let totalSpentLifeMinutes: Int64
    public let savedLifeMinutes: Int64
    public let hourlyRateMinor: Int64
    public let dailyStandardMinutes: Int
    public let isEstimatedBaseline: Bool
    public let items: [WorkHoursAllocationItem]

    public init(
        totalReferenceMinutes: Int64,
        totalSpentLifeMinutes: Int64,
        savedLifeMinutes: Int64,
        hourlyRateMinor: Int64,
        dailyStandardMinutes: Int,
        isEstimatedBaseline: Bool,
        items: [WorkHoursAllocationItem]
    ) {
        self.totalReferenceMinutes = totalReferenceMinutes
        self.totalSpentLifeMinutes = totalSpentLifeMinutes
        self.savedLifeMinutes = savedLifeMinutes
        self.hourlyRateMinor = hourlyRateMinor
        self.dailyStandardMinutes = dailyStandardMinutes
        self.isEstimatedBaseline = isEstimatedBaseline
        self.items = items
    }
}

public struct CockpitDashboardSummary: Sendable, Equatable {
    public let lifeRate: LifeHoursReferenceRate?
    public let safeToSpend: SafeToSpendSummary
    public let workAllocation: WorkHoursAllocationSummary?

    public init(
        lifeRate: LifeHoursReferenceRate?,
        safeToSpend: SafeToSpendSummary,
        workAllocation: WorkHoursAllocationSummary?
    ) {
        self.lifeRate = lifeRate
        self.safeToSpend = safeToSpend
        self.workAllocation = workAllocation
    }
}

public struct LifeHoursAndSafeSpendService: Sendable {
    private let database: DatabaseManager
    private let insightsService: InsightsService
    private let workLogRepository: WorkLogRepository
    private let recurringRuleRepository: RecurringRuleRepository
    private let calendar: Calendar

    public init(
        database: DatabaseManager,
        calendar: Calendar = {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .current
            return cal
        }()
    ) {
        self.database = database
        self.insightsService = InsightsService(database: database, calendar: calendar)
        self.workLogRepository = WorkLogRepository(database: database)
        self.recurringRuleRepository = RecurringRuleRepository(database: database, calendar: calendar)
        self.calendar = calendar
    }

    public func computeDashboard(
        ledgerID: UUID,
        year: Int,
        month: Int,
        referenceDate: Date = Date(),
        savingsTargetMinor: Int64 = 0,
        refundMode: RefundAttributionMode = .byOccurrenceMonth
    ) throws -> CockpitDashboardSummary {
        let clampedSavingsTarget = max(0, savingsTargetMinor)
        let ledger = try database.reader.read { db in
            try Ledger
                .filter(Column("id") == ledgerID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db)
        }
        let currencyCode = ledger?.currencyCode.uppercased() ?? "CNY"

        let monthlySummary = try insightsService.monthlySummary(
            ledgerID: ledgerID,
            year: year,
            month: month,
            refundMode: refundMode
        )
        let categoryItems = try insightsService.categoryBreakdown(
            ledgerID: ledgerID,
            year: year,
            month: month,
            refundMode: refundMode
        )
        let dailyPoints = try insightsService.dailyHeatmap(
            ledgerID: ledgerID,
            year: year,
            month: month,
            refundMode: refundMode
        )
        let budgetPace = try insightsService.budgetPace(
            ledgerID: ledgerID,
            year: year,
            month: month,
            referenceDate: referenceDate,
            refundMode: refundMode
        )

        // Resolve personal work rate (supports viewing life-hours even from personal ledger or fallback).
        let lifeRate = try resolveLifeRate(
            preferredLedgerID: ledgerID,
            expectedCurrencyCode: currencyCode,
            year: year,
            month: month
        )

        // Compute remaining days & today's spend in target month.
        let refComponents = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        let daysInMonth = max(1, dailyPoints.count)
        let isCurrentMonth = (refComponents.year == year && refComponents.month == month)
        let currentDay = isCurrentMonth ? min(max(1, refComponents.day ?? 1), daysInMonth) : daysInMonth
        let daysRemainingIncludingToday = isCurrentMonth ? max(1, daysInMonth - currentDay + 1) : 1
        let todaySpentMinor: Int64 = isCurrentMonth
            ? max(0, dailyPoints.first(where: { $0.day == currentDay })?.netExpenseMinor ?? 0)
            : 0

        // Upcoming active expense recurring bills still due in the remainder of this month.
        let upcomingFixedBillsMinor = try computeRemainingMonthFixedBills(
            ledgerID: ledgerID,
            currencyCode: currencyCode,
            year: year,
            month: month,
            referenceDate: referenceDate,
            isCurrentMonth: isCurrentMonth
        )

        // Determine monthly income / budget base.
        let (incomeBaseMinor, incomeBaseSource) = resolveIncomeBase(
            monthlySummary: monthlySummary,
            lifeRate: lifeRate,
            budgetPace: budgetPace
        )

        let spentNetMinor = max(0, monthlySummary.netExpenseMinor)
        let remainingDiscretionaryMinor = incomeBaseMinor - upcomingFixedBillsMinor - clampedSavingsTarget - spentNetMinor
        let remainingBeforeTodayMinor = remainingDiscretionaryMinor + todaySpentMinor

        let dailyBudgetFromStartOfTodayMinor: Int64
        if incomeBaseMinor <= 0 {
            dailyBudgetFromStartOfTodayMinor = 0
        } else {
            dailyBudgetFromStartOfTodayMinor = floorDivide(
                remainingBeforeTodayMinor,
                by: Int64(daysRemainingIncludingToday)
            )
        }
        let todayRemainingMinor = incomeBaseMinor <= 0
            ? 0
            : (dailyBudgetFromStartOfTodayMinor - todaySpentMinor)

        let status: SafeToSpendStatus
        if incomeBaseMinor <= 0 {
            status = .unconfigured
        } else if remainingDiscretionaryMinor < 0 || todayRemainingMinor < 0 {
            status = .overspent
        } else {
            // Compare today's remaining against baseline daily allowance.
            let baselineDaily = max(
                Int64(1),
                floorDivide(
                    max(0, incomeBaseMinor - upcomingFixedBillsMinor - clampedSavingsTarget),
                    by: Int64(daysInMonth)
                )
            )
            if todayRemainingMinor * 2 < baselineDaily {
                status = .tight
            } else {
                status = .comfortable
            }
        }

        // Breakeven calculation: how much of this month's spend + fixed bills has been earned so far.
        let breakevenTargetMinor = spentNetMinor + upcomingFixedBillsMinor
        let earnedSoFarMinor: Int64
        if monthlySummary.disposableIncomeMinor > 0 {
            earnedSoFarMinor = monthlySummary.disposableIncomeMinor
        } else if let lifeRate, lifeRate.estimatedMonthlyIncomeMinor > 0 {
            if lifeRate.totalLoggedMinutesThisMonth > 0 {
                var raw = (Decimal(lifeRate.hourlyRateMinor) * Decimal(lifeRate.totalLoggedMinutesThisMonth)) / Decimal(60)
                var rounded = Decimal()
                NSDecimalRound(&rounded, &raw, 0, .plain)
                earnedSoFarMinor = NSDecimalNumber(decimal: rounded).int64Value
            } else {
                var raw = (Decimal(lifeRate.estimatedMonthlyIncomeMinor) * Decimal(currentDay)) / Decimal(daysInMonth)
                var rounded = Decimal()
                NSDecimalRound(&rounded, &raw, 0, .plain)
                earnedSoFarMinor = NSDecimalNumber(decimal: rounded).int64Value
            }
        } else {
            earnedSoFarMinor = 0
        }

        let isBreakevenReached = breakevenTargetMinor > 0 && earnedSoFarMinor >= breakevenTargetMinor
        let breakevenProgressRatio: Decimal?
        if breakevenTargetMinor > 0 {
            let rawRatio = Decimal(max(0, earnedSoFarMinor)) / Decimal(breakevenTargetMinor)
            breakevenProgressRatio = rawRatio > 1 ? 1 : rawRatio
        } else {
            breakevenProgressRatio = nil
        }

        let estimatedBreakevenDay: Int?
        if incomeBaseMinor > 0 && breakevenTargetMinor > 0 {
            var rawDay = (Decimal(breakevenTargetMinor) * Decimal(daysInMonth)) / Decimal(incomeBaseMinor)
            var ceiled = Decimal()
            NSDecimalRound(&ceiled, &rawDay, 0, .up)
            let dayInt = NSDecimalNumber(decimal: ceiled).intValue
            estimatedBreakevenDay = (1...daysInMonth).contains(dayInt) ? dayInt : nil
        } else {
            estimatedBreakevenDay = nil
        }

        let savedLifeMinutesThisMonth: Int64?
        if let lifeRate, incomeBaseMinor > 0 {
            let keptMoneyMinor = max(0, incomeBaseMinor - spentNetMinor - upcomingFixedBillsMinor)
            savedLifeMinutesThisMonth = LifeHoursFormatter.minutes(
                forAmountMinor: keptMoneyMinor,
                hourlyRateMinor: lifeRate.hourlyRateMinor
            )
        } else {
            savedLifeMinutesThisMonth = nil
        }

        let safeToSpend = SafeToSpendSummary(
            year: year,
            month: month,
            currencyCode: currencyCode,
            monthlyIncomeBaseMinor: incomeBaseMinor,
            incomeBaseSource: incomeBaseSource,
            upcomingFixedBillsMinor: upcomingFixedBillsMinor,
            savingsTargetMinor: clampedSavingsTarget,
            spentNetMinor: spentNetMinor,
            remainingDiscretionaryMinor: remainingDiscretionaryMinor,
            daysRemainingIncludingToday: daysRemainingIncludingToday,
            dailyBudgetFromStartOfTodayMinor: dailyBudgetFromStartOfTodayMinor,
            todaySpentMinor: todaySpentMinor,
            todayRemainingMinor: todayRemainingMinor,
            status: status,
            breakevenTargetMinor: breakevenTargetMinor,
            earnedSoFarMinor: earnedSoFarMinor,
            isBreakevenReached: isBreakevenReached,
            breakevenProgressRatio: breakevenProgressRatio,
            estimatedBreakevenDay: estimatedBreakevenDay,
            savedLifeMinutesThisMonth: savedLifeMinutesThisMonth
        )

        let workAllocation = buildWorkAllocation(
            lifeRate: lifeRate,
            categoryItems: categoryItems,
            upcomingFixedBillsMinor: upcomingFixedBillsMinor
        )

        return CockpitDashboardSummary(
            lifeRate: lifeRate,
            safeToSpend: safeToSpend,
            workAllocation: workAllocation
        )
    }

    // MARK: - Private Helpers

    private func resolveLifeRate(
        preferredLedgerID: UUID,
        expectedCurrencyCode: String,
        year: Int,
        month: Int
    ) throws -> LifeHoursReferenceRate? {
        guard let personalLedgerID = try workLogRepository.resolvePersonalWorkLedgerID(
            preferredLedgerID: preferredLedgerID
        ) else {
            return nil
        }
        let activeProfiles = try workLogRepository
            .listProfiles(ledgerID: personalLedgerID, includeInactive: false)
            .filter { $0.currencyCode.uppercased() == expectedCurrencyCode }
        guard let primary = activeProfiles.first else {
            return nil
        }

        let summary = try workLogRepository.monthlySummary(
            profileID: primary.id,
            year: year,
            month: month
        )
        let totalLoggedMinutes = summary.totalLoggedMinutes

        switch primary.payMode {
        case .monthly:
            if let netPayRate = summary.actualHourlyByNetPayMinor, netPayRate > 0 {
                return LifeHoursReferenceRate(
                    hourlyRateMinor: netPayRate,
                    dailyStandardMinutes: primary.defaultRegularMinutes,
                    sourceLabel: "本月实发时薪",
                    currencyCode: primary.currencyCode,
                    totalLoggedMinutesThisMonth: totalLoggedMinutes,
                    estimatedMonthlyIncomeMinor: summary.matchedNetPayMinor ?? (primary.monthlySalaryMinor ?? 0),
                    primaryProfileID: primary.id,
                    primaryProfileName: primary.name
                )
            }
            if let actualRate = summary.actualHourlyByProfileMinor, actualRate > 0 {
                let estimatedIncome = (primary.monthlySalaryMinor ?? 0) + summary.totalOvertimeEarnedMinor
                return LifeHoursReferenceRate(
                    hourlyRateMinor: actualRate,
                    dailyStandardMinutes: primary.defaultRegularMinutes,
                    sourceLabel: "当月实际时薪",
                    currencyCode: primary.currencyCode,
                    totalLoggedMinutesThisMonth: totalLoggedMinutes,
                    estimatedMonthlyIncomeMinor: estimatedIncome,
                    primaryProfileID: primary.id,
                    primaryProfileName: primary.name
                )
            }
            if summary.standardHourlyRateMinor > 0 {
                return LifeHoursReferenceRate(
                    hourlyRateMinor: summary.standardHourlyRateMinor,
                    dailyStandardMinutes: primary.defaultRegularMinutes,
                    sourceLabel: "标准折算时薪",
                    currencyCode: primary.currencyCode,
                    totalLoggedMinutesThisMonth: totalLoggedMinutes,
                    estimatedMonthlyIncomeMinor: primary.monthlySalaryMinor ?? 0,
                    primaryProfileID: primary.id,
                    primaryProfileName: primary.name
                )
            }
            return nil

        case .hourly:
            guard let hourlyRate = primary.hourlyRateMinor, hourlyRate > 0 else { return nil }
            let effectiveRate: Int64
            if totalLoggedMinutes > 0 && summary.totalEarnedMinor > 0 {
                var raw = (Decimal(summary.totalEarnedMinor) * Decimal(60)) / Decimal(totalLoggedMinutes)
                var rounded = Decimal()
                NSDecimalRound(&rounded, &raw, 0, .plain)
                effectiveRate = max(1, NSDecimalNumber(decimal: rounded).int64Value)
            } else {
                effectiveRate = hourlyRate
            }
            return LifeHoursReferenceRate(
                hourlyRateMinor: effectiveRate,
                dailyStandardMinutes: primary.defaultRegularMinutes,
                sourceLabel: totalLoggedMinutes > 0 ? "本月综合时薪" : "小时工时薪",
                currencyCode: primary.currencyCode,
                totalLoggedMinutesThisMonth: totalLoggedMinutes,
                estimatedMonthlyIncomeMinor: summary.totalEarnedMinor,
                primaryProfileID: primary.id,
                primaryProfileName: primary.name
            )
        }
    }

    private func computeRemainingMonthFixedBills(
        ledgerID: UUID,
        currencyCode: String,
        year: Int,
        month: Int,
        referenceDate: Date,
        isCurrentMonth: Bool
    ) throws -> Int64 {
        guard isCurrentMonth else { return 0 }
        let upcoming = try recurringRuleRepository.upcomingBills(
            ledgerID: ledgerID,
            withinDays: 31,
            referenceDate: referenceDate
        )
        var total: Int64 = 0
        for bill in upcoming {
            guard bill.rule.kind == .expense,
                  bill.rule.currencyCode.uppercased() == currencyCode else { continue }
            let dueDate = Date(timeIntervalSince1970: TimeInterval(bill.rule.nextDueAt) / 1000)
            let dueComps = calendar.dateComponents([.year, .month], from: dueDate)
            if dueComps.year == year && dueComps.month == month {
                total += bill.rule.amountMinor
            }
        }
        return total
    }

    private func resolveIncomeBase(
        monthlySummary: MonthlySummary,
        lifeRate: LifeHoursReferenceRate?,
        budgetPace: BudgetPace?
    ) -> (Int64, String) {
        if monthlySummary.disposableIncomeMinor > 0 {
            return (monthlySummary.disposableIncomeMinor, "本月实收")
        }
        if let lifeRate, lifeRate.estimatedMonthlyIncomeMinor > 0 {
            let label = lifeRate.sourceLabel.contains("小时工") ? "小时工已挣" : "月薪配置"
            return (lifeRate.estimatedMonthlyIncomeMinor, label)
        }
        if let budgetPace, budgetPace.limitMinor > 0 {
            return (budgetPace.limitMinor, "月度预算")
        }
        return (0, "未配置")
    }

    private func buildWorkAllocation(
        lifeRate: LifeHoursReferenceRate?,
        categoryItems: [CategorySpendItem],
        upcomingFixedBillsMinor: Int64
    ) -> WorkHoursAllocationSummary? {
        guard let lifeRate, lifeRate.hourlyRateMinor > 0 else { return nil }

        let isEstimatedBaseline: Bool
        let referenceMinutes: Int64
        if lifeRate.totalLoggedMinutesThisMonth > 0 {
            referenceMinutes = Int64(lifeRate.totalLoggedMinutesThisMonth)
            isEstimatedBaseline = false
        } else if lifeRate.estimatedMonthlyIncomeMinor > 0,
                  let estimatedMins = LifeHoursFormatter.minutes(
                    forAmountMinor: lifeRate.estimatedMonthlyIncomeMinor,
                    hourlyRateMinor: lifeRate.hourlyRateMinor
                  ),
                  estimatedMins > 0 {
            referenceMinutes = estimatedMins
            isEstimatedBaseline = true
        } else {
            return nil
        }

        var spentMinutesTotal: Int64 = 0
        var rawItems: [(id: String, title: String, categoryID: UUID?, amountMinor: Int64, lifeMinutes: Int64, isSavings: Bool, icon: String?, colorToken: String?)] = []

        for item in categoryItems where item.netAmountMinor > 0 {
            let mins = LifeHoursFormatter.minutes(
                forAmountMinor: item.netAmountMinor,
                hourlyRateMinor: lifeRate.hourlyRateMinor
            ) ?? 0
            guard mins > 0 else { continue }
            spentMinutesTotal += mins
            rawItems.append((
                id: "cat-\(item.id)",
                title: item.categoryName,
                categoryID: item.categoryID,
                amountMinor: item.netAmountMinor,
                lifeMinutes: mins,
                isSavings: false,
                icon: item.icon,
                colorToken: item.colorToken
            ))
        }

        if upcomingFixedBillsMinor > 0,
           let fixedMins = LifeHoursFormatter.minutes(
            forAmountMinor: upcomingFixedBillsMinor,
            hourlyRateMinor: lifeRate.hourlyRateMinor
           ),
           fixedMins > 0 {
            spentMinutesTotal += fixedMins
            rawItems.append((
                id: "fixed-upcoming",
                title: "本月待扣固定账单",
                categoryID: nil,
                amountMinor: upcomingFixedBillsMinor,
                lifeMinutes: fixedMins,
                isSavings: false,
                icon: "calendar.badge.clock",
                colorToken: "indigo"
            ))
        }

        let savedMinutes = max(0, referenceMinutes - spentMinutesTotal)
        if savedMinutes > 0 {
            let savedAmountMinor = max(0, lifeRate.estimatedMonthlyIncomeMinor - categoryItems.reduce(Int64(0)) { $0 + max(0, $1.netAmountMinor) } - upcomingFixedBillsMinor)
            rawItems.append((
                id: "kept-savings",
                title: "真正留给自己（储蓄）",
                categoryID: nil,
                amountMinor: savedAmountMinor,
                lifeMinutes: savedMinutes,
                isSavings: true,
                icon: "sparkles",
                colorToken: "green"
            ))
        }

        let denominator = max(referenceMinutes, spentMinutesTotal)
        let allocationItems = rawItems
            .sorted { lhs, rhs in
                if lhs.isSavings != rhs.isSavings { return !lhs.isSavings }
                if lhs.lifeMinutes != rhs.lifeMinutes { return lhs.lifeMinutes > rhs.lifeMinutes }
                return lhs.title < rhs.title
            }
            .map { row in
                let share: Decimal = denominator > 0
                    ? Decimal(row.lifeMinutes) / Decimal(denominator)
                    : 0
                return WorkHoursAllocationItem(
                    id: row.id,
                    title: row.title,
                    categoryID: row.categoryID,
                    amountMinor: row.amountMinor,
                    lifeMinutes: row.lifeMinutes,
                    shareRatio: share,
                    isSavings: row.isSavings,
                    icon: row.icon,
                    colorToken: row.colorToken
                )
            }

        return WorkHoursAllocationSummary(
            totalReferenceMinutes: referenceMinutes,
            totalSpentLifeMinutes: spentMinutesTotal,
            savedLifeMinutes: savedMinutes,
            hourlyRateMinor: lifeRate.hourlyRateMinor,
            dailyStandardMinutes: lifeRate.dailyStandardMinutes,
            isEstimatedBaseline: isEstimatedBaseline,
            items: allocationItems
        )
    }

    private func floorDivide(_ dividend: Int64, by divisor: Int64) -> Int64 {
        precondition(divisor > 0)
        let q = dividend / divisor
        let r = dividend % divisor
        if r < 0 {
            return q - 1
        }
        return q
    }
}
