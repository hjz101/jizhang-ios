import Foundation
import Testing
@testable import LedgerCore

@Suite("LifeHours, SafeToSpend & Companion")
struct LifeHoursAndCompanionTests {
    private static func makeGregorianUTC() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private static func makeDate(year: Int, month: Int, day: Int, hour: Int = 12) -> Date {
        let cal = makeGregorianUTC()
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private static func makeMs(year: Int, month: Int, day: Int, hour: Int = 12) -> Int64 {
        Int64(makeDate(year: year, month: month, day: day, hour: hour).timeIntervalSince1970 * 1000)
    }

    @Test("LifeHoursFormatter converts money to exact integer minutes and Chinese labels")
    func lifeHoursFormatterExactRounding() {
        // ¥100/hour = 10_000 fen/hour
        #expect(LifeHoursFormatter.minutes(forAmountMinor: 5_000, hourlyRateMinor: 10_000) == 30)
        #expect(LifeHoursFormatter.format(minutes: 30) == "30 分钟")
        #expect(LifeHoursFormatter.format(minutes: 150) == "2.5 小时")
        #expect(LifeHoursFormatter.format(minutes: 480, dailyStandardMinutes: 480) == "1 天班")
        #expect(LifeHoursFormatter.format(minutes: 720, dailyStandardMinutes: 480) == "1.5 天班")
        #expect(LifeHoursFormatter.minutes(forAmountMinor: 100, hourlyRateMinor: 0) == nil)
    }

    @Test("Cockpit computes Safe-to-Spend, fixed-bill reserve, savings goal, breakeven, and work allocation")
    func cockpitDashboardSafeToSpendAndAllocation() throws {
        let cal = Self.makeGregorianUTC()
        let db = try DatabaseManager.inMemory()
        let actorID = UUID()
        let ledgerRepo = LedgerRepository(database: db)
        let ledger = try ledgerRepo.createLedger(name: "个人账本", kind: .personal, ownerID: actorID)
        let accountRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)
        let workRepo = WorkLogRepository(database: db)
        let recurringRepo = RecurringRuleRepository(database: db, calendar: cal)
        let service = LifeHoursAndSafeSpendService(database: db, calendar: cal)

        let categories = try ledgerRepo.listCategories(ledgerID: ledger.id, direction: .expense)
        let dining = try #require(categories.first(where: { $0.name == "餐饮" }))
        let housing = try #require(categories.first(where: { $0.name == "住房" }))

        let bank = try accountRepo.createAccount(
            CreateAccountInput(
                ledgerID: ledger.id,
                name: "建行储蓄卡",
                type: .debitCard,
                initialBalanceMinor: 2_000_000,
                actorID: actorID
            )
        )

        // Monthly job: ¥10,000 / 100h standard = ¥100/h (10_000 fen/h)
        let profile = try workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: ledger.id,
                name: "主业",
                payMode: .monthly,
                currencyCode: "CNY",
                monthlySalaryMinor: 1_000_000,
                standardMonthlyMinutes: 6_000,
                defaultRegularMinutes: 480,
                defaultOvertimeMultiplierBps: 0
            )
        )

        // Log 10 days x 8h = 80h (4800m) -> actual hourly rate = 1_000_000 * 60 / 4800 = 12_500 fen/h
        for day in 1...10 {
            _ = try workRepo.upsertLog(
                UpsertWorkLogInput(
                    profileID: profile.id,
                    workDate: String(format: "2026-06-%02d", day),
                    regularMinutes: 480,
                    overtimeMinutes: 0,
                    overtimeMultiplierBps: 0
                )
            )
        }

        // Expenses on June 10 (¥2,000 housing + ¥500 dining = ¥2,500)
        _ = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ledger.id,
                accountID: bank.id,
                categoryID: housing.id,
                amountMinor: 200_000,
                occurredAtMs: Self.makeMs(year: 2026, month: 6, day: 10, hour: 10),
                merchant: "房租",
                actorID: actorID
            )
        )
        _ = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ledger.id,
                accountID: bank.id,
                categoryID: dining.id,
                amountMinor: 50_000,
                occurredAtMs: Self.makeMs(year: 2026, month: 6, day: 11, hour: 12),
                merchant: "大餐",
                actorID: actorID
            )
        )

        // Upcoming recurring bill on June 20: ¥1,500
        _ = try recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: ledger.id,
                title: "水电物业",
                kind: .expense,
                frequency: .monthly,
                nextDueAt: Self.makeMs(year: 2026, month: 6, day: 20, hour: 9),
                amountMinor: 150_000,
                accountID: bank.id,
                categoryID: housing.id,
                actorID: actorID
            )
        )

        // Reference date: June 11 (20 days remaining including June 11; 30-day month)
        // Income base: ¥10,000 (1_000_000)
        // Upcoming fixed: ¥1,500 (150_000)
        // Savings target: ¥2,000 (200_000)
        // Spent so far: ¥2,500 (250_000), of which today (June 11) is ¥500 (50_000)
        // Remaining discretionary: 1_000_000 - 150_000 - 200_000 - 250_000 = 400_000
        // Before today: 450_000 / 20 days = 22_500 per day; after ¥500 today -> todayRemaining = -27_500 -> overspent!
        let dashboard = try service.computeDashboard(
            ledgerID: ledger.id,
            year: 2026,
            month: 6,
            referenceDate: Self.makeDate(year: 2026, month: 6, day: 11, hour: 18),
            savingsTargetMinor: 200_000,
            refundMode: .byOccurrenceMonth
        )

        let rate = try #require(dashboard.lifeRate)
        #expect(rate.hourlyRateMinor == 12_500)
        #expect(rate.sourceLabel == "当月实际时薪")
        #expect(rate.totalLoggedMinutesThisMonth == 4_800)

        let safe = dashboard.safeToSpend
        #expect(safe.monthlyIncomeBaseMinor == 1_000_000)
        #expect(safe.upcomingFixedBillsMinor == 150_000)
        #expect(safe.savingsTargetMinor == 200_000)
        #expect(safe.spentNetMinor == 250_000)
        #expect(safe.remainingDiscretionaryMinor == 400_000)
        #expect(safe.daysRemainingIncludingToday == 20)
        #expect(safe.dailyBudgetFromStartOfTodayMinor == 22_500)
        #expect(safe.todaySpentMinor == 50_000)
        #expect(safe.todayRemainingMinor == -27_500)
        #expect(safe.status == .overspent)
        #expect(safe.isBreakevenReached == true)
        #expect(safe.estimatedBreakevenDay == 12) // 400_000 / 1_000_000 * 30 = 12

        let allocation = try #require(dashboard.workAllocation)
        #expect(allocation.totalReferenceMinutes == 4_800)
        #expect(allocation.isEstimatedBaseline == false)
        // Spent life minutes: housing 200_000/12_500*60 = 960m, dining 50_000/12_500*60 = 240m, fixed 150_000/12_500*60 = 720m -> 1920m
        #expect(allocation.totalSpentLifeMinutes == 1_920)
        #expect(allocation.savedLifeMinutes == 2_880)
        #expect(allocation.items.contains(where: { $0.isSavings && $0.lifeMinutes == 2_880 }))
    }
}
