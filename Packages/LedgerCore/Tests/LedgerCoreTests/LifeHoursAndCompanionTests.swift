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

    @Test("SpendIntent persists & SpendReflectionRepository tracks 7-day due/verdict/late-night stats without sync_outbox leakage")
    func spendIntentAndSevenDayReflections() throws {
        let cal = Self.makeGregorianUTC()
        let db = try DatabaseManager.inMemory()
        let actorID = UUID()
        let ledgerRepo = LedgerRepository(database: db)
        let ledger = try ledgerRepo.createLedger(name: "个人账本", kind: .personal, ownerID: actorID)
        let accountRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)
        let reflectionRepo = SpendReflectionRepository(database: db, calendar: cal)

        let categories = try ledgerRepo.listCategories(ledgerID: ledger.id, direction: .expense)
        let shopping = try #require(categories.first(where: { $0.name == "购物" }) ?? categories.first)
        let bank = try accountRepo.createAccount(
            CreateAccountInput(
                ledgerID: ledger.id,
                name: "建行储蓄卡",
                type: .debitCard,
                initialBalanceMinor: 500_000,
                actorID: actorID
            )
        )

        // 1. Small essential expense (¥50) -> NOT enqueued
        let smallEssential = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ledger.id,
                accountID: bank.id,
                categoryID: shopping.id,
                amountMinor: 5_000,
                occurredAtMs: Self.makeMs(year: 2026, month: 6, day: 1, hour: 10),
                merchant: "超市",
                spendIntent: .essential,
                actorID: actorID
            )
        )
        #expect(smallEssential.transaction.spendIntent == .essential)
        #expect(try reflectionRepo.enqueueIfEligible(transactionID: smallEssential.id) == nil)

        // 2. Late-night impulse expense (¥120 at 23:00 on June 1) -> auto-enqueued due June 8 23:00
        let impulseTx = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ledger.id,
                accountID: bank.id,
                categoryID: shopping.id,
                amountMinor: 12_000,
                occurredAtMs: Self.makeMs(year: 2026, month: 6, day: 1, hour: 23),
                merchant: "深夜直播间",
                spendIntent: .impulse,
                actorID: actorID
            )
        )
        let impulseReflection = try #require(try reflectionRepo.enqueueIfEligible(transactionID: impulseTx.id))
        #expect(impulseReflection.dueAt == impulseTx.transaction.occurredAt + SpendReflectionRepository.reflectionDelayMs)

        // 3. Large joy expense (¥500 on June 2) -> auto-enqueued due June 9
        let largeJoyTx = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ledger.id,
                accountID: bank.id,
                categoryID: shopping.id,
                amountMinor: 50_000,
                occurredAtMs: Self.makeMs(year: 2026, month: 6, day: 2, hour: 15),
                merchant: "降噪耳机",
                spendIntent: .joy,
                actorID: actorID
            )
        )
        _ = try #require(try reflectionRepo.enqueueIfEligible(transactionID: largeJoyTx.id))

        // Before June 8: 0 due, 2 upcoming
        let asOfJune5 = Self.makeMs(year: 2026, month: 6, day: 5, hour: 12)
        #expect(try reflectionRepo.listDueReflections(ledgerID: ledger.id, asOfMs: asOfJune5).isEmpty)
        #expect(try reflectionRepo.listUpcomingReflections(ledgerID: ledger.id, afterMs: asOfJune5).count == 2)

        // On June 10: both due
        let asOfJune10 = Self.makeMs(year: 2026, month: 6, day: 10, hour: 12)
        let dueItems = try reflectionRepo.listDueReflections(ledgerID: ledger.id, asOfMs: asOfJune10)
        #expect(dueItems.count == 2)

        let outboxCountBefore = try db.reader.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
        }

        // Submit verdicts: impulse -> regret, largeJoy -> worthIt
        _ = try reflectionRepo.submitVerdict(transactionID: impulseTx.id, verdict: .regret, note: "完全没用上")
        _ = try reflectionRepo.submitVerdict(transactionID: largeJoyTx.id, verdict: .worthIt, note: "通勤真香")

        let outboxCountAfter = try db.reader.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
        }
        // Strictly local-only: reflections NEVER write to sync_outbox!
        #expect(outboxCountAfter == outboxCountBefore)

        let summary = try reflectionRepo.summary(ledgerID: ledger.id, asOfMs: asOfJune10, year: 2026, month: 6)
        #expect(summary.worthItCount == 1)
        #expect(summary.regretCount == 1)
        #expect(summary.pendingDueCount == 0)
        #expect(summary.regretTotalMinor == 12_000)
        #expect(summary.worthItTopItems.first?.title == "降噪耳机")
        #expect(summary.regretTopItems.first?.title == "深夜直播间")
        #expect(summary.lateNightImpulseCount == 1)
        #expect(summary.lateNightImpulseMinor == 12_000)
        #expect(summary.regretStatsByIntent.first(where: { $0.intent == .impulse })?.regretCount == 1)

        // Update spendIntent via updateTransaction
        let updated = try txRepo.updateTransaction(
            UpdateTransactionInput(
                transactionID: smallEssential.id,
                amountMinor: 5_000,
                occurredAtMs: smallEssential.transaction.occurredAt,
                accountID: bank.id,
                categoryID: shopping.id,
                merchant: "超市",
                note: "改标签",
                spendIntent: .social,
                actorID: actorID
            )
        )
        #expect(updated.transaction.spendIntent == .social)

        // Search by spendIntent returns exact subset
        let socialMatches = try txRepo.searchTransactions(
            ledgerID: ledger.id,
            filter: TransactionSearchFilter(spendIntent: .social)
        )
        #expect(socialMatches.map(\.id) == [smallEssential.id])

        // Manual reflection enqueue & fetchReflection work for small expense without touching sync_outbox
        #expect(try reflectionRepo.fetchReflection(transactionID: smallEssential.id) == nil)
        let manual = try #require(try reflectionRepo.enqueueManual(transactionID: smallEssential.id))
        #expect(try reflectionRepo.fetchReflection(transactionID: smallEssential.id)?.id == manual.id)
        try reflectionRepo.dismissReflection(transactionID: smallEssential.id)
        let reactivated = try #require(try reflectionRepo.enqueueManual(transactionID: smallEssential.id))
        #expect(reactivated.isDismissed == false)
    }

    @Test("CompanionCommentaryEngine generates offline 3-persona responses with zero network by default")
    func companionOfflinePersonasAndZeroNetwork() async {
        let cal = Self.makeGregorianUTC()
        let engine = CompanionCommentaryEngine(calendar: cal)
        let lateNightMs = Self.makeMs(year: 2026, month: 6, day: 1, hour: 23)

        final class ForbiddenTransport: HTTPTransport, @unchecked Sendable {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                Issue.record("Network transport must NEVER be called when BYOK is disabled")
                throw URLError(.cancelled)
            }
        }

        let forbidden = ForbiddenTransport()
        for persona in CompanionPersona.allCases {
            let remark = await engine.commentOnExpense(
                persona: persona,
                amountMinor: 45_000,
                merchant: "潮玩手办",
                spendIntent: .impulse,
                occurredAtMs: lateNightMs,
                lifeMinutes: 270,
                todayRemainingMinor: -12_000,
                useOnDeviceAI: false,
                byokConfiguration: .defaultValue,
                httpTransport: forbidden
            )
            #expect(remark.persona == persona)
            #expect(remark.tier == .tier1Rules)
            #expect(!remark.headline.isEmpty)
            #expect(!remark.message.isEmpty)

            let workRemark = engine.commentOnWorkLog(
                persona: persona,
                regularMinutes: 480,
                overtimeMinutes: 180,
                isRestDay: false,
                actualHourlyRateMinor: 10_000,
                isBreakevenReached: true
            )
            #expect(workRemark.persona == persona)
            #expect(!workRemark.message.isEmpty)
        }
    }

    @Test("Category budgets, spend intent breakdown, merchant suggestions, inbox intent, and monthly CSV export")
    func categoryBudgetsIntentBreakdownSuggestionsAndMonthlyCSV() throws {
        let cal = Self.makeGregorianUTC()
        let db = try DatabaseManager.inMemory()
        let actorID = UUID()
        let ledgerRepo = LedgerRepository(database: db)
        let ledger = try ledgerRepo.createLedger(name: "个人账本", kind: .personal, ownerID: actorID)
        let accountRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)
        let budgetRepo = BudgetRepository(database: db)
        let inboxRepo = PendingInboxRepository(database: db)
        let reflectionRepo = SpendReflectionRepository(database: db, calendar: cal)
        let insights = InsightsService(database: db, calendar: cal)

        let categories = try ledgerRepo.listCategories(ledgerID: ledger.id, direction: .expense)
        let dining = try #require(categories.first(where: { $0.name == "餐饮" }))
        let shopping = try #require(categories.first(where: { $0.name == "购物" }) ?? categories.last)
        let bank = try accountRepo.createAccount(
            CreateAccountInput(ledgerID: ledger.id, name: "微信", type: .digitalWallet, initialBalanceMinor: 500_000, actorID: actorID)
        )

        // Category budget on dining (¥500) set in 2026-05 -> carries forward to 2026-06
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        try budgetRepo.upsertBudget(
            Budget(
                ledgerID: ledger.id,
                categoryID: dining.id,
                period: .monthly,
                yearMonth: "2026-05",
                limitMinor: 50_000,
                createdBy: actorID,
                updatedBy: actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            ),
            actorID: actorID
        )

        // Create recent expenses in 2026-06 (and one in 2026-05 to test CSV month filtering)
        let mayTx = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ledger.id,
                accountID: bank.id,
                categoryID: dining.id,
                amountMinor: 3_000,
                occurredAtMs: Self.makeMs(year: 2026, month: 5, day: 15, hour: 12),
                merchant: "五月食堂",
                spendIntent: .essential,
                actorID: actorID
            )
        )
        _ = mayTx

        let juneCoffee1 = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ledger.id,
                accountID: bank.id,
                categoryID: dining.id,
                amountMinor: 20_000,
                occurredAtMs: Self.makeMs(year: 2026, month: 6, day: 10, hour: 9),
                merchant: "瑞幸咖啡",
                spendIntent: .essential,
                actorID: actorID
            )
        )
        _ = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ledger.id,
                accountID: bank.id,
                categoryID: dining.id,
                amountMinor: 10_000,
                occurredAtMs: Self.makeMs(year: 2026, month: 6, day: 11, hour: 9),
                merchant: "瑞幸咖啡",
                spendIntent: .joy,
                actorID: actorID
            )
        )
        _ = try reflectionRepo.submitVerdict(transactionID: juneCoffee1.id, verdict: .worthIt)

        // Confirm pending inbox item with `.impulse` intent
        let draft = ParsedAutomationDraft(
            source: .applePay,
            kind: .expense,
            amountMinor: 15_000,
            occurredAtMs: Self.makeMs(year: 2026, month: 6, day: 12, hour: 21),
            merchant: "盲盒店",
            note: nil,
            confidence: 90,
            rawText: "Apple Pay 盲盒店 150"
        )
        let pending = try inboxRepo.enqueue(ledgerID: ledger.id, draft: draft, matchedAccountID: bank.id, matchedCategoryID: shopping.id)
        let confirmed = try inboxRepo.confirmItem(
            id: pending.id,
            accountID: bank.id,
            categoryID: shopping.id,
            spendIntent: .impulse,
            actorID: actorID
        )
        #expect(confirmed.transaction.spendIntent == .impulse)

        // Verify categoryBudgetPaces carry-forward
        let catPaces = try insights.categoryBudgetPaces(
            ledgerID: ledger.id,
            year: 2026,
            month: 6,
            referenceDate: Self.makeDate(year: 2026, month: 6, day: 15)
        )
        #expect(catPaces.count == 1)
        #expect(catPaces[0].categoryID == dining.id)
        #expect(catPaces[0].spentMinor == 30_000)
        #expect(catPaces[0].remainingMinor == 20_000)

        // Verify spendIntentBreakdown
        let breakdown = try insights.spendIntentBreakdown(ledgerID: ledger.id, year: 2026, month: 6)
        #expect(breakdown.first(where: { $0.intent == .essential })?.amountMinor == 20_000)
        #expect(breakdown.first(where: { $0.intent == .joy })?.amountMinor == 10_000)
        #expect(breakdown.first(where: { $0.intent == .impulse })?.amountMinor == 15_000)

        // Verify CSV includes 消费意图 & 复盘结论 and filters by date window
        let juneStart = Self.makeMs(year: 2026, month: 6, day: 1, hour: 0)
        let juneEnd = Self.makeMs(year: 2026, month: 6, day: 30, hour: 23)
        let juneCSV = try BackupService.exportCSV(db: db, ledgerID: ledger.id, fromMs: juneStart, toMs: juneEnd)
        let juneText = try #require(String(data: juneCSV.dropFirst(3), encoding: .utf8))
        #expect(juneText.contains("消费意图,复盘结论"))
        #expect(!juneText.contains("五月食堂"))
        #expect(juneText.contains("瑞幸咖啡"))
        #expect(juneText.contains("刚需,值回票价"))
        #expect(juneText.contains("冲动,"))
    }

    @Test("NetWorthTrend, WorkLog monthlyTrend, and CoolingWishlist lifecycle without sync_outbox leakage")
    func netWorthTrendHourlyTrendAndCoolingWishlist() throws {
        let cal = Self.makeGregorianUTC()
        let db = try DatabaseManager.inMemory()
        let actorID = UUID()
        let ledgerRepo = LedgerRepository(database: db)
        let ledger = try ledgerRepo.createLedger(name: "个人账本", kind: .personal, ownerID: actorID)
        let accountRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)
        let workRepo = WorkLogRepository(database: db)
        let wishlistRepo = CoolingWishlistRepository(database: db)
        let insights = InsightsService(database: db, calendar: cal)

        let bank = try accountRepo.createAccount(
            CreateAccountInput(ledgerID: ledger.id, name: "储蓄卡", type: .debitCard, initialBalanceMinor: 100_000, actorID: actorID)
        )
        _ = try txRepo.createIncome(
            CreateIncomeInput(
                ledgerID: ledger.id,
                accountID: bank.id,
                amountMinor: 50_000,
                occurredAtMs: Self.makeMs(year: 2026, month: 5, day: 10),
                actorID: actorID
            )
        )
        _ = try txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: ledger.id,
                accountID: bank.id,
                amountMinor: 20_000,
                occurredAtMs: Self.makeMs(year: 2026, month: 6, day: 10),
                actorID: actorID
            )
        )

        let nwTrend = try insights.netWorthTrend(
            ledgerID: ledger.id,
            months: 3,
            referenceDate: Self.makeDate(year: 2026, month: 6, day: 15)
        )
        #expect(nwTrend.count == 3)
        #expect(nwTrend[0].yearMonth == "2026-04" && nwTrend[0].netWorthMinor == 100_000)
        #expect(nwTrend[1].yearMonth == "2026-05" && nwTrend[1].netWorthMinor == 150_000)
        #expect(nwTrend[2].yearMonth == "2026-06" && nwTrend[2].netWorthMinor == 130_000)

        // Work hourly trend
        let profile = try workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: ledger.id,
                name: "主业",
                payMode: .monthly,
                currencyCode: "CNY",
                monthlySalaryMinor: 1_000_000,
                standardMonthlyMinutes: 6_000
            )
        )
        _ = try workRepo.upsertLog(UpsertWorkLogInput(profileID: profile.id, workDate: "2026-06-05", regularMinutes: 480, overtimeMinutes: 120, overtimeMultiplierBps: 0))
        let workTrend = try workRepo.monthlyTrend(profileID: profile.id, months: 3, referenceYear: 2026, referenceMonth: 6)
        #expect(workTrend.count == 3)
        #expect(workTrend.last?.totalWorkedMinutes == 600)
        #expect(workTrend.last?.totalOvertimeMinutes == 120)

        // Cooling wishlist lifecycle: add + markAvoided must NEVER emit sync_outbox; convertToExpense emits only transaction outbox
        let outboxBefore = try db.reader.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0 }
        let t0 = Self.makeMs(year: 2026, month: 6, day: 1, hour: 10)
        let wish1 = try wishlistRepo.addItem(ledgerID: ledger.id, title: "机械键盘", amountMinor: 69_900, coolingHours: 72, nowMs: t0)
        let wish2 = try wishlistRepo.addItem(ledgerID: ledger.id, title: "咖啡机", amountMinor: 120_000, coolingHours: 72, nowMs: t0)
        _ = try wishlistRepo.markAvoided(id: wish1.id, nowMs: t0 + 73 * 3600 * 1000)

        let outboxAfterAvoid = try db.reader.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0 }
        #expect(outboxAfterAvoid == outboxBefore)

        let summaryBeforeBuy = try wishlistRepo.summary(ledgerID: ledger.id, asOfMs: t0 + 73 * 3600 * 1000)
        #expect(summaryBeforeBuy.avoidedCount == 1)
        #expect(summaryBeforeBuy.avoidedTotalMinor == 69_900)
        #expect(summaryBeforeBuy.coolingCount == 1)
        #expect(summaryBeforeBuy.readyCount == 1)

        let converted = try wishlistRepo.convertToExpense(id: wish2.id, accountID: bank.id, spendIntent: .joy, actorID: actorID, occurredAtMs: t0 + 74 * 3600 * 1000)
        #expect(converted.item.status == .purchased)
        #expect(converted.item.convertedTransactionID == converted.transaction.id)
        #expect(converted.transaction.transaction.amountMinor == 120_000)
    }
}
