import Foundation
import GRDB

public struct InsightsService: Sendable {
    private static let anomalyFloorMinor: Int64 = 20_000
    private static let anomalyMinBaselineCount = 3
    private static let anomalyLookbackMonths = 6

    private let database: DatabaseManager
    private let calendar: Calendar

    public init(
        database: DatabaseManager,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) {
        self.database = database
        self.calendar = calendar
    }

    public func monthlySummary(
        ledgerID: UUID,
        year: Int,
        month: Int,
        refundMode: RefundAttributionMode
    ) throws -> MonthlySummary {
        let range = try monthBounds(year: year, month: month)
        let events = try database.reader.read { db in
            try loadReportEvents(
                in: db,
                ledgerID: ledgerID,
                startMs: range.startMs,
                endExclusiveMs: range.endExclusiveMs,
                refundMode: refundMode
            )
        }
        return Self.buildMonthlySummary(year: year, month: month, from: events)
    }

    public func categoryBreakdown(
        ledgerID: UUID,
        year: Int,
        month: Int,
        refundMode: RefundAttributionMode
    ) throws -> [CategorySpendItem] {
        let range = try monthBounds(year: year, month: month)
        let (events, categoriesByID) = try database.reader.read { db -> (ReportEvents, [UUID: Category]) in
            let events = try loadReportEvents(
                in: db,
                ledgerID: ledgerID,
                startMs: range.startMs,
                endExclusiveMs: range.endExclusiveMs,
                refundMode: refundMode
            )
            let categoriesByID = try fetchCategoriesByID(in: db, ledgerID: ledgerID)
            return (events, categoriesByID)
        }
        return buildCategoryBreakdown(from: events, categoriesByID: categoriesByID)
    }

    public func monthlyTrend(
        ledgerID: UUID,
        year: Int,
        refundMode: RefundAttributionMode
    ) throws -> [MonthlySummary] {
        guard (1...9999).contains(year) else {
            throw InsightsServiceError.invalidYear(year)
        }
        let yearStart = try monthBounds(year: year, month: 1).startMs
        let nextYearStart = try monthBounds(year: year, month: 12).endExclusiveMs

        let events = try database.reader.read { db in
            try loadReportEvents(
                in: db,
                ledgerID: ledgerID,
                startMs: yearStart,
                endExclusiveMs: nextYearStart,
                refundMode: refundMode
            )
        }
        return buildMonthlyTrend(year: year, from: events)
    }

    public func dailyHeatmap(
        ledgerID: UUID,
        year: Int,
        month: Int,
        refundMode: RefundAttributionMode
    ) throws -> [DailySpendPoint] {
        let range = try monthBounds(year: year, month: month)
        let events = try database.reader.read { db in
            try loadReportEvents(
                in: db,
                ledgerID: ledgerID,
                startMs: range.startMs,
                endExclusiveMs: range.endExclusiveMs,
                refundMode: refundMode
            )
        }

        var dailyTotals = Array(repeating: Int64(0), count: range.daysInMonth)
        for posting in events.expensePostings {
            let day = calendar.component(.day, from: Self.date(fromMs: posting.timestampMs))
            guard (1...range.daysInMonth).contains(day) else { continue }
            dailyTotals[day - 1] += posting.amountMinor
        }

        let yearMonth = Self.formatYearMonth(year: year, month: month)
        return (1...range.daysInMonth).map { day in
            DailySpendPoint(
                day: day,
                dateString: String(format: "%@-%02d", yearMonth, day),
                netExpenseMinor: dailyTotals[day - 1]
            )
        }
    }

    public func budgetPace(
        ledgerID: UUID,
        year: Int,
        month: Int,
        referenceDate: Date,
        refundMode: RefundAttributionMode
    ) throws -> BudgetPace? {
        let range = try monthBounds(year: year, month: month)
        let targetYearMonth = Self.formatYearMonth(year: year, month: month)

        let (budget, spentMinor) = try database.reader.read { db -> (Budget?, Int64) in
            let activeBudget = try Budget
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("category_id") == nil
                        && Column("period") == BudgetPeriod.monthly.rawValue
                        && Column("year_month") <= targetYearMonth
                        && Column("deleted_at") == nil
                )
                .order(Column("year_month").desc, Column("updated_at").desc, Column("id").asc)
                .fetchOne(db)

            guard activeBudget != nil else { return (nil, 0) }
            let events = try loadReportEvents(
                in: db,
                ledgerID: ledgerID,
                startMs: range.startMs,
                endExclusiveMs: range.endExclusiveMs,
                refundMode: refundMode
            )
            let spent = events.expensePostings.reduce(Int64(0)) { $0 + $1.amountMinor }
            return (activeBudget, spent)
        }

        guard let budget else { return nil }
        let limitMinor = budget.limitMinor
        let spentRatio: Decimal = limitMinor > 0 ? Decimal(spentMinor) / Decimal(limitMinor) : 0
        let elapsedMonthRatio = computeElapsedMonthRatio(
            year: year,
            month: month,
            daysInMonth: range.daysInMonth,
            referenceDate: referenceDate
        )

        return BudgetPace(
            budget: budget,
            limitMinor: limitMinor,
            spentMinor: spentMinor,
            remainingMinor: limitMinor - spentMinor,
            spentRatio: spentRatio,
            elapsedMonthRatio: elapsedMonthRatio
        )
    }

    /// Computes effective category-level monthly budgets (carry-forward latest `year_month <= target`)
    /// paired against net category spend (rolling up child categories when a parent category holds the budget).
    public func categoryBudgetPaces(
        ledgerID: UUID,
        year: Int,
        month: Int,
        referenceDate: Date = Date(),
        refundMode: RefundAttributionMode = .byOccurrenceMonth
    ) throws -> [CategoryBudgetPace] {
        let range = try monthBounds(year: year, month: month)
        let targetYearMonth = String(format: "%04d-%02d", year, month)
        let elapsedMonthRatio = computeElapsedMonthRatio(
            year: year,
            month: month,
            daysInMonth: range.daysInMonth,
            referenceDate: referenceDate
        )

        return try database.reader.read { db in
            let allCategoryBudgets = try Budget.fetchAll(
                db,
                sql: """
                SELECT * FROM budgets
                WHERE ledger_id = ?
                  AND category_id IS NOT NULL
                  AND period = ?
                  AND year_month <= ?
                  AND deleted_at IS NULL
                ORDER BY year_month DESC, updated_at DESC, id ASC
                """,
                arguments: [ledgerID.uuidString, BudgetPeriod.monthly.rawValue, targetYearMonth]
            )

            var effectiveByCategory: [UUID: Budget] = [:]
            for budget in allCategoryBudgets {
                guard let catID = budget.categoryID, effectiveByCategory[catID] == nil else { continue }
                effectiveByCategory[catID] = budget
            }
            guard !effectiveByCategory.isEmpty else { return [] }

            let categoriesByID = try fetchCategoriesByID(in: db, ledgerID: ledgerID)
            let events = try loadReportEvents(
                in: db,
                ledgerID: ledgerID,
                startMs: range.startMs,
                endExclusiveMs: range.endExclusiveMs,
                refundMode: refundMode
            )

            var directSpendByCategory: [UUID: Int64] = [:]
            for posting in events.expensePostings {
                if let catID = posting.categoryID {
                    directSpendByCategory[catID, default: 0] += posting.amountMinor
                }
            }

            // Build parent -> children map so budgeting a top-level category sums its subcategories too.
            var childrenByParent: [UUID: [UUID]] = [:]
            for category in categoriesByID.values {
                if let parentID = category.parentID {
                    childrenByParent[parentID, default: []].append(category.id)
                }
            }

            var paces: [CategoryBudgetPace] = []
            paces.reserveCapacity(effectiveByCategory.count)

            for (catID, budget) in effectiveByCategory {
                guard let category = categoriesByID[catID] else { continue }
                var spentMinor = directSpendByCategory[catID] ?? 0
                if let childIDs = childrenByParent[catID] {
                    for childID in childIDs {
                        spentMinor += directSpendByCategory[childID] ?? 0
                    }
                }
                let limitMinor = budget.limitMinor
                let spentRatio: Decimal = limitMinor > 0 ? Decimal(spentMinor) / Decimal(limitMinor) : 0
                paces.append(
                    CategoryBudgetPace(
                        budget: budget,
                        categoryID: catID,
                        categoryName: category.name,
                        icon: category.icon,
                        colorToken: category.colorToken,
                        limitMinor: limitMinor,
                        spentMinor: spentMinor,
                        remainingMinor: limitMinor - spentMinor,
                        spentRatio: spentRatio,
                        elapsedMonthRatio: elapsedMonthRatio
                    )
                )
            }

            return paces.sorted { lhs, rhs in
                if lhs.spentRatio != rhs.spentRatio {
                    return lhs.spentRatio > rhs.spentRatio
                }
                if lhs.limitMinor != rhs.limitMinor {
                    return lhs.limitMinor > rhs.limitMinor
                }
                return lhs.categoryName < rhs.categoryName
            }
        }
    }

    /// Aggregates monthly personal net expenses by `SpendIntent` (including untagged expenses).
    public func spendIntentBreakdown(
        ledgerID: UUID,
        year: Int,
        month: Int,
        refundMode: RefundAttributionMode = .byOccurrenceMonth
    ) throws -> [SpendIntentBreakdownItem] {
        let range = try monthBounds(year: year, month: month)
        return try database.reader.read { db in
            let expenses = try Transaction
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("kind") == TransactionKind.expense.rawValue
                        && Column("deleted_at") == nil
                        && Column("occurred_at") >= range.startMs
                        && Column("occurred_at") < range.endExclusiveMs
                )
                .fetchAll(db)
            guard !expenses.isEmpty else { return [] }

            let expenseIDs = expenses.map { $0.id.uuidString }
            let refunds = try Transaction
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("kind") == TransactionKind.refund.rawValue
                        && Column("deleted_at") == nil
                        && expenseIDs.contains(Column("parent_transaction_id"))
                )
                .fetchAll(db)
            var refundByParent: [UUID: Int64] = [:]
            for refund in refunds {
                guard let parentID = refund.parentTransactionID else { continue }
                if refundMode == .byOccurrenceMonth {
                    guard refund.occurredAt >= range.startMs && refund.occurredAt < range.endExclusiveMs else { continue }
                }
                refundByParent[parentID, default: 0] += refund.amountMinor
            }

            var amountByKey: [String: (intent: SpendIntent?, amount: Int64, count: Int)] = [:]
            var totalMinor: Int64 = 0

            for tx in expenses {
                let refunded = refundByParent[tx.id] ?? 0
                let personalMinor = max(0, tx.amountMinor - refunded - tx.reimbursableMinor + tx.writtenOffMinor)
                guard personalMinor > 0 else { continue }
                let key = tx.spendIntent?.rawValue ?? "untagged"
                var current = amountByKey[key] ?? (tx.spendIntent, 0, 0)
                current.amount += personalMinor
                current.count += 1
                amountByKey[key] = current
                totalMinor += personalMinor
            }

            guard totalMinor > 0 else { return [] }
            let orderedKeys = ["essential", "joy", "impulse", "social", "untagged"]
            return orderedKeys.compactMap { key in
                guard let bucket = amountByKey[key], bucket.amount > 0 else { return nil }
                let ratio = Decimal(bucket.amount) / Decimal(totalMinor)
                return SpendIntentBreakdownItem(
                    intent: bucket.intent,
                    label: bucket.intent?.displayName ?? "未标记",
                    amountMinor: bucket.amount,
                    count: bucket.count,
                    shareRatio: ratio
                )
            }
        }
    }

    /// Computes monthly end-of-month net worth trajectory for the last `months` months
    /// inside a single SQLite read snapshot so multi-month rendering stays fast and consistent.
    public func netWorthTrend(
        ledgerID: UUID,
        months: Int = 6,
        referenceDate: Date = Date()
    ) throws -> [NetWorthTrendPoint] {
        let count = min(max(months, 1), 24)
        let refComps = calendar.dateComponents([.year, .month], from: referenceDate)
        guard let refYear = refComps.year,
              let refMonth = refComps.month,
              let currentMonthStart = calendar.date(from: DateComponents(year: refYear, month: refMonth, day: 1)) else {
            return []
        }

        let nowMs = Int64((referenceDate.timeIntervalSince1970 * 1000).rounded())
        var monthWindows: [(year: Int, month: Int, yearMonth: String, asOfMs: Int64)] = []
        monthWindows.reserveCapacity(count)

        for offset in stride(from: -(count - 1), through: 0, by: 1) {
            guard let monthStart = calendar.date(byAdding: .month, value: offset, to: currentMonthStart),
                  let nextMonthStart = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
                continue
            }
            let comps = calendar.dateComponents([.year, .month], from: monthStart)
            guard let y = comps.year, let m = comps.month else { continue }
            let endMs = Int64((nextMonthStart.timeIntervalSince1970 * 1000).rounded()) - 1
            let asOfMs = offset == 0 ? nowMs : endMs
            monthWindows.append((y, m, String(format: "%04d-%02d", y, m), asOfMs))
        }

        return try database.reader.read { db in
            var points: [NetWorthTrendPoint] = []
            points.reserveCapacity(monthWindows.count)

            for window in monthWindows {
                let snapshots = try AccountRepository.listAccountBalances(
                    in: db,
                    ledgerID: ledgerID,
                    asOfMs: window.asOfMs,
                    includeArchived: true
                )
                var totalAssets: Int64 = 0
                var totalLiabilities: Int64 = 0
                var netWorth: Int64 = 0
                for snap in snapshots where snap.account.includeInNetWorth {
                    netWorth += snap.balanceMinor
                    if snap.balanceMinor >= 0 {
                        totalAssets += snap.balanceMinor
                    } else {
                        totalLiabilities += -snap.balanceMinor
                    }
                }
                points.append(
                    NetWorthTrendPoint(
                        year: window.year,
                        month: window.month,
                        yearMonth: window.yearMonth,
                        netWorthMinor: netWorth,
                        totalAssetsMinor: totalAssets,
                        totalLiabilitiesMinor: totalLiabilities
                    )
                )
            }
            return points
        }
    }

    public func investmentPnL(
        ledgerID: UUID,
        fromMs: Int64,
        toMs: Int64
    ) throws -> InvestmentPnLSummary {
        let rows = try database.reader.read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT t.account_id,
                       COALESCE(a.name, '') AS account_name,
                       SUM(COALESCE(t.signed_delta_minor, 0)) AS delta_minor
                FROM transactions t
                LEFT JOIN accounts a ON a.id = t.account_id
                WHERE t.ledger_id = ?
                  AND t.deleted_at IS NULL
                  AND t.kind = ?
                  AND t.adjustment_subtype = ?
                  AND t.occurred_at >= ?
                  AND t.occurred_at <= ?
                GROUP BY t.account_id, a.name
                """,
                arguments: [
                    ledgerID.uuidString,
                    TransactionKind.balanceAdjustment.rawValue,
                    AdjustmentSubtype.valuationChange.rawValue,
                    fromMs,
                    toMs
                ]
            )
        }

        var total: Int64 = 0
        let items: [AccountPnLItem] = rows.compactMap { row in
            guard let idString: String = row["account_id"],
                  let accountID = UUID(uuidString: idString) else {
                return nil
            }
            let delta: Int64 = row["delta_minor"]
            let name: String = row["account_name"]
            total += delta
            return AccountPnLItem(
                accountID: accountID,
                accountName: name,
                valuationDeltaMinor: delta
            )
        }
        .sorted { lhs, rhs in
            if lhs.valuationDeltaMinor != rhs.valuationDeltaMinor {
                return lhs.valuationDeltaMinor > rhs.valuationDeltaMinor
            }
            if lhs.accountName != rhs.accountName {
                return lhs.accountName < rhs.accountName
            }
            return lhs.accountID.uuidString < rhs.accountID.uuidString
        }

        return InvestmentPnLSummary(
            fromMs: fromMs,
            toMs: toMs,
            totalValuationDeltaMinor: total,
            byAccount: items
        )
    }

    public func detectAnomalies(
        ledgerID: UUID,
        year: Int,
        month: Int,
        refundMode: RefundAttributionMode
    ) throws -> [SpendingAnomaly] {
        try database.reader.read { db in
            let categoriesByID = try fetchCategoriesByID(in: db, ledgerID: ledgerID)
            return try detectAnomalies(
                in: db,
                ledgerID: ledgerID,
                year: year,
                month: month,
                refundMode: refundMode,
                categoriesByID: categoriesByID
            )
        }
    }

    public func monthlyReview(
        ledgerID: UUID,
        year: Int,
        month: Int,
        refundMode: RefundAttributionMode
    ) throws -> MonthlyReviewSummary {
        let prevYear = month == 1 ? year - 1 : year
        let prevMonth = month == 1 ? 12 : month - 1
        let currentBounds = try monthBounds(year: year, month: month)
        let prevBounds = try monthBounds(year: prevYear, month: prevMonth)
        let lastYearBounds = try monthBounds(year: year - 1, month: month)

        let (
            currentEvents,
            previousMonthEvents,
            lastYearMonthEvents,
            categoriesByID,
            anomalies
        ) = try database.reader.read {
            db -> (ReportEvents, ReportEvents, ReportEvents, [UUID: Category], [SpendingAnomaly]) in
            let currentEvents = try loadReportEvents(
                in: db,
                ledgerID: ledgerID,
                startMs: currentBounds.startMs,
                endExclusiveMs: currentBounds.endExclusiveMs,
                refundMode: refundMode
            )
            let previousMonthEvents = try loadReportEvents(
                in: db,
                ledgerID: ledgerID,
                startMs: prevBounds.startMs,
                endExclusiveMs: prevBounds.endExclusiveMs,
                refundMode: refundMode
            )
            let lastYearMonthEvents = try loadReportEvents(
                in: db,
                ledgerID: ledgerID,
                startMs: lastYearBounds.startMs,
                endExclusiveMs: lastYearBounds.endExclusiveMs,
                refundMode: refundMode
            )
            let categoriesByID = try fetchCategoriesByID(in: db, ledgerID: ledgerID)
            let anomalies = try detectAnomalies(
                in: db,
                ledgerID: ledgerID,
                year: year,
                month: month,
                refundMode: refundMode,
                categoriesByID: categoriesByID
            )
            return (currentEvents, previousMonthEvents, lastYearMonthEvents, categoriesByID, anomalies)
        }

        let currentSummary = Self.buildMonthlySummary(year: year, month: month, from: currentEvents)
        let previousMonthSummary = Self.buildMonthlySummary(year: prevYear, month: prevMonth, from: previousMonthEvents)
        let lastYearMonthSummary = Self.buildMonthlySummary(year: year - 1, month: month, from: lastYearMonthEvents)

        let momExpenseDeltaMinor = currentSummary.netExpenseMinor - previousMonthSummary.netExpenseMinor
        let momExpenseDeltaRatio = Self.ratio(numerator: momExpenseDeltaMinor, denominator: previousMonthSummary.netExpenseMinor)
        let yoyExpenseDeltaMinor = currentSummary.netExpenseMinor - lastYearMonthSummary.netExpenseMinor
        let yoyExpenseDeltaRatio = Self.ratio(numerator: yoyExpenseDeltaMinor, denominator: lastYearMonthSummary.netExpenseMinor)
        let savingRate = Self.ratio(
            numerator: currentSummary.netCashFlowMinor,
            denominator: currentSummary.disposableIncomeMinor
        )

        let currentCategories = buildCategoryBreakdown(from: currentEvents, categoriesByID: categoriesByID)
        let previousCategories = buildCategoryBreakdown(from: previousMonthEvents, categoriesByID: categoriesByID)
        let currentByID = Dictionary(uniqueKeysWithValues: currentCategories.map { ($0.categoryID, $0) })
        let previousByID = Dictionary(uniqueKeysWithValues: previousCategories.map { ($0.categoryID, $0) })
        let allCategoryIDs = Set(currentByID.keys).union(previousByID.keys)

        let topCategoryChanges: [CategoryDeltaItem] = allCategoryIDs.compactMap { categoryID in
            let currentItem = currentByID[categoryID]
            let previousItem = previousByID[categoryID]
            let currentMinor = currentItem?.netAmountMinor ?? 0
            let previousMinor = previousItem?.netAmountMinor ?? 0
            let deltaMinor = currentMinor - previousMinor
            guard deltaMinor != 0 else { return nil }
            let meta = currentItem ?? previousItem
            return CategoryDeltaItem(
                categoryID: categoryID,
                categoryName: meta?.categoryName ?? "未分类",
                icon: meta?.icon,
                colorToken: meta?.colorToken,
                currentMinor: currentMinor,
                previousMinor: previousMinor,
                deltaMinor: deltaMinor,
                deltaRatio: Self.ratio(numerator: deltaMinor, denominator: previousMinor)
            )
        }
        .sorted { lhs, rhs in
            if lhs.deltaMinor.magnitude != rhs.deltaMinor.magnitude {
                return lhs.deltaMinor.magnitude > rhs.deltaMinor.magnitude
            }
            if lhs.categoryName != rhs.categoryName {
                return lhs.categoryName < rhs.categoryName
            }
            return lhs.id < rhs.id
        }

        return MonthlyReviewSummary(
            year: year,
            month: month,
            currentSummary: currentSummary,
            previousMonthSummary: previousMonthSummary,
            lastYearMonthSummary: lastYearMonthSummary,
            momExpenseDeltaMinor: momExpenseDeltaMinor,
            momExpenseDeltaRatio: momExpenseDeltaRatio,
            yoyExpenseDeltaMinor: yoyExpenseDeltaMinor,
            yoyExpenseDeltaRatio: yoyExpenseDeltaRatio,
            savingRate: savingRate,
            topCategoryChanges: topCategoryChanges,
            anomalies: anomalies
        )
    }

    public func annualReview(
        ledgerID: UUID,
        year: Int,
        refundMode: RefundAttributionMode
    ) throws -> AnnualReviewSummary {
        guard (1...9999).contains(year) else {
            throw InsightsServiceError.invalidYear(year)
        }
        guard (1...9999).contains(year - 1) else {
            throw InsightsServiceError.invalidYear(year - 1)
        }
        let yearStart = try monthBounds(year: year, month: 1).startMs
        let nextYearStart = try monthBounds(year: year, month: 12).endExclusiveMs
        let prevYearStart = try monthBounds(year: year - 1, month: 1).startMs
        let prevYearEnd = yearStart

        let (yearEvents, previousYearEvents, categoriesByID) = try database.reader.read {
            db -> (ReportEvents, ReportEvents, [UUID: Category]) in
            let yearEvents = try loadReportEvents(
                in: db,
                ledgerID: ledgerID,
                startMs: yearStart,
                endExclusiveMs: nextYearStart,
                refundMode: refundMode
            )
            let previousYearEvents = try loadReportEvents(
                in: db,
                ledgerID: ledgerID,
                startMs: prevYearStart,
                endExclusiveMs: prevYearEnd,
                refundMode: refundMode
            )
            let categoriesByID = try fetchCategoriesByID(in: db, ledgerID: ledgerID)
            return (yearEvents, previousYearEvents, categoriesByID)
        }

        let monthlySummaries = buildMonthlyTrend(year: year, from: yearEvents)
        let totalNetExpenseMinor = monthlySummaries.reduce(Int64(0)) { $0 + $1.netExpenseMinor }
        let totalDisposableIncomeMinor = monthlySummaries.reduce(Int64(0)) { $0 + $1.disposableIncomeMinor }
        let totalCompensationIncomeMinor = monthlySummaries.reduce(Int64(0)) { $0 + $1.totalCompensationIncomeMinor }
        let netSavingsMinor = totalDisposableIncomeMinor - totalNetExpenseMinor
        let savingRate = Self.ratio(numerator: netSavingsMinor, denominator: totalDisposableIncomeMinor)

        let previousYearNetExpenseMinor = previousYearEvents.expensePostings.reduce(Int64(0)) { $0 + $1.amountMinor }
        let yoyExpenseDeltaMinor = totalNetExpenseMinor - previousYearNetExpenseMinor
        let yoyExpenseDeltaRatio = Self.ratio(numerator: yoyExpenseDeltaMinor, denominator: previousYearNetExpenseMinor)

        let peakExpenseMonth = monthlySummaries
            .filter { $0.netExpenseMinor > 0 }
            .max { $0.netExpenseMinor < $1.netExpenseMinor }

        return AnnualReviewSummary(
            year: year,
            totalNetExpenseMinor: totalNetExpenseMinor,
            totalDisposableIncomeMinor: totalDisposableIncomeMinor,
            totalCompensationIncomeMinor: totalCompensationIncomeMinor,
            netSavingsMinor: netSavingsMinor,
            savingRate: savingRate,
            previousYearNetExpenseMinor: previousYearNetExpenseMinor,
            yoyExpenseDeltaMinor: yoyExpenseDeltaMinor,
            yoyExpenseDeltaRatio: yoyExpenseDeltaRatio,
            peakExpenseMonth: peakExpenseMonth,
            topCategories: buildCategoryBreakdown(from: yearEvents, categoriesByID: categoriesByID),
            monthlySummaries: monthlySummaries
        )
    }

    // MARK: - Internal Helpers

    private func fetchCategoriesByID(in db: Database, ledgerID: UUID) throws -> [UUID: Category] {
        let categories = try Category
            .filter(Column("ledger_id") == ledgerID.uuidString)
            .fetchAll(db)
        return Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
    }

    private static func buildMonthlySummary(year: Int, month: Int, from events: ReportEvents) -> MonthlySummary {
        var netExpenseMinor: Int64 = 0
        var disposableIncomeMinor: Int64 = 0
        var totalCompensationIncomeMinor: Int64 = 0

        for posting in events.expensePostings {
            netExpenseMinor += posting.amountMinor
        }
        for posting in events.incomePostings {
            disposableIncomeMinor += posting.disposableMinor
            totalCompensationIncomeMinor += posting.totalCompensationMinor
        }

        return MonthlySummary(
            year: year,
            month: month,
            yearMonth: formatYearMonth(year: year, month: month),
            netExpenseMinor: netExpenseMinor,
            disposableIncomeMinor: disposableIncomeMinor,
            totalCompensationIncomeMinor: totalCompensationIncomeMinor,
            netCashFlowMinor: disposableIncomeMinor - netExpenseMinor
        )
    }

    private func buildMonthlyTrend(year: Int, from events: ReportEvents) -> [MonthlySummary] {
        var netExpenseByMonth = Array(repeating: Int64(0), count: 12)
        var disposableByMonth = Array(repeating: Int64(0), count: 12)
        var totalCompByMonth = Array(repeating: Int64(0), count: 12)

        for posting in events.expensePostings {
            let month = calendar.component(.month, from: Self.date(fromMs: posting.timestampMs))
            guard (1...12).contains(month) else { continue }
            netExpenseByMonth[month - 1] += posting.amountMinor
        }
        for posting in events.incomePostings {
            let month = calendar.component(.month, from: Self.date(fromMs: posting.timestampMs))
            guard (1...12).contains(month) else { continue }
            disposableByMonth[month - 1] += posting.disposableMinor
            totalCompByMonth[month - 1] += posting.totalCompensationMinor
        }

        return (1...12).map { month in
            let netExpense = netExpenseByMonth[month - 1]
            let disposable = disposableByMonth[month - 1]
            let totalComp = totalCompByMonth[month - 1]
            return MonthlySummary(
                year: year,
                month: month,
                yearMonth: Self.formatYearMonth(year: year, month: month),
                netExpenseMinor: netExpense,
                disposableIncomeMinor: disposable,
                totalCompensationIncomeMinor: totalComp,
                netCashFlowMinor: disposable - netExpense
            )
        }
    }

    private func detectAnomalies(
        in db: Database,
        ledgerID: UUID,
        year: Int,
        month: Int,
        refundMode: RefundAttributionMode,
        categoriesByID: [UUID: Category]
    ) throws -> [SpendingAnomaly] {
        let targetBounds = try monthBounds(year: year, month: month)
        let targetStartDate = calendar.startOfDay(for: Self.date(fromMs: targetBounds.startMs))
        guard let rawBaselineStart = calendar.date(
            byAdding: .month,
            value: -Self.anomalyLookbackMonths,
            to: targetStartDate
        ) else {
            throw InsightsServiceError.invalidCalendarCalculation
        }
        let baselineStartMs = Self.timestampMs(from: calendar.startOfDay(for: rawBaselineStart))

        let ledgerIDString = ledgerID.uuidString
        let expenses = try Transaction
            .filter(
                Column("ledger_id") == ledgerIDString
                    && Column("deleted_at") == nil
                    && Column("kind") == TransactionKind.expense.rawValue
                    && Column("occurred_at") >= baselineStartMs
                    && Column("occurred_at") < targetBounds.endExclusiveMs
            )
            .fetchAll(db)

        let refundRows = try Row.fetchAll(
            db,
            sql: """
            SELECT r.parent_transaction_id,
                   r.amount_minor,
                   r.refund_reimbursable_offset_minor,
                   r.occurred_at
            FROM transactions r
            INNER JOIN transactions p
              ON p.id = r.parent_transaction_id
             AND p.ledger_id = r.ledger_id
            WHERE r.ledger_id = ?
              AND r.deleted_at IS NULL
              AND r.kind = ?
              AND p.deleted_at IS NULL
              AND p.kind = ?
              AND p.occurred_at >= ?
              AND p.occurred_at < ?
            """,
            arguments: [
                ledgerIDString,
                TransactionKind.refund.rawValue,
                TransactionKind.expense.rawValue,
                baselineStartMs,
                targetBounds.endExclusiveMs
            ]
        )

        let splitExpenseIDs = expenses.compactMap { $0.isSplit ? $0.id : nil }
        let splitsByTxID = try fetchSplitsByTransactionID(
            in: db,
            ledgerID: ledgerIDString,
            transactionIDs: splitExpenseIDs
        )

        struct ChildRefund {
            let personalMinor: Int64
            let occurredAt: Int64
        }

        var refundsByParentID: [UUID: [ChildRefund]] = [:]
        for row in refundRows {
            guard let parentString: String = row["parent_transaction_id"],
                  let parentID = UUID(uuidString: parentString) else {
                continue
            }
            let amount: Int64 = row["amount_minor"]
            let offset: Int64 = row["refund_reimbursable_offset_minor"]
            let occurredAt: Int64 = row["occurred_at"]
            refundsByParentID[parentID, default: []].append(
                ChildRefund(personalMinor: amount - offset, occurredAt: occurredAt)
            )
        }

        func resolveNetExpense(for tx: Transaction, isBaseline: Bool) -> (netMinor: Int64, categoryID: UUID?) {
            let personalBase: Int64
            let resolvedCategoryID: UUID?
            if tx.isSplit, let splits = splitsByTxID[tx.id], !splits.isEmpty {
                var sum: Int64 = 0
                var topSplitCategoryID: UUID?
                var topSplitPersonal: Int64 = 0
                for split in splits {
                    let personal = split.amountMinor - split.reimbursableMinor
                    sum += personal
                    if personal > topSplitPersonal {
                        topSplitPersonal = personal
                        topSplitCategoryID = split.categoryID
                    }
                }
                personalBase = sum
                resolvedCategoryID = tx.categoryID ?? topSplitCategoryID
            } else {
                personalBase = tx.amountMinor - tx.reimbursableMinor
                resolvedCategoryID = tx.categoryID
            }

            let personalRefunds = (refundsByParentID[tx.id] ?? []).reduce(Int64(0)) { total, refund in
                let applies: Bool
                switch refundMode {
                case .byOriginalExpenseMonth:
                    applies = true
                case .byOccurrenceMonth:
                    applies = isBaseline
                        ? (refund.occurredAt >= baselineStartMs && refund.occurredAt < targetBounds.startMs)
                        : (refund.occurredAt >= targetBounds.startMs && refund.occurredAt < targetBounds.endExclusiveMs)
                }
                return applies ? total + refund.personalMinor : total
            }
            return (max(0, personalBase - personalRefunds), resolvedCategoryID)
        }

        var baselineByCategory: [UUID: [Int64]] = [:]
        var overallBaseline: [Int64] = []
        var targetExpenses: [(tx: Transaction, netMinor: Int64, categoryID: UUID?)] = []

        for tx in expenses {
            let isBaseline = tx.occurredAt < targetBounds.startMs
            let (netMinor, categoryID) = resolveNetExpense(for: tx, isBaseline: isBaseline)
            if isBaseline {
                guard netMinor > 0 else { continue }
                overallBaseline.append(netMinor)
                if let categoryID {
                    baselineByCategory[categoryID, default: []].append(netMinor)
                }
            } else if netMinor > 0 {
                targetExpenses.append((tx, netMinor, categoryID))
            }
        }

        let overallMedian = overallBaseline.count >= Self.anomalyMinBaselineCount
            ? Self.medianMinor(of: overallBaseline)
            : nil

        var anomalies: [SpendingAnomaly] = []
        for item in targetExpenses {
            guard item.netMinor >= Self.anomalyFloorMinor else { continue }
            let categoryName = item.categoryID.flatMap { categoriesByID[$0]?.name } ?? "未分类"
            let merchantOrNote = Self.trimToNil(item.tx.merchant)
                ?? Self.trimToNil(item.tx.note)
                ?? categoryName

            if let categoryID = item.categoryID,
               let categoryValues = baselineByCategory[categoryID],
               categoryValues.count >= Self.anomalyMinBaselineCount {
                let baseline = Self.medianMinor(of: categoryValues)
                if Int128(item.netMinor) >= Int128(baseline) * 2 {
                    let multiple = Decimal(item.netMinor) / Decimal(baseline)
                    anomalies.append(
                        SpendingAnomaly(
                            transactionID: item.tx.id,
                            merchantOrNote: merchantOrNote,
                            categoryID: categoryID,
                            categoryName: categoryName,
                            netAmountMinor: item.netMinor,
                            baselineMinor: baseline,
                            multiple: multiple,
                            occurredAt: item.tx.occurredAt,
                            reason: "单笔支出高于近6个月「\(categoryName)」中位数 \(Self.formatMultiple(multiple)) 倍"
                        )
                    )
                }
            } else if let baseline = overallMedian {
                if Int128(item.netMinor) * 2 >= Int128(baseline) * 5 {
                    let multiple = Decimal(item.netMinor) / Decimal(baseline)
                    anomalies.append(
                        SpendingAnomaly(
                            transactionID: item.tx.id,
                            merchantOrNote: merchantOrNote,
                            categoryID: item.categoryID,
                            categoryName: categoryName,
                            netAmountMinor: item.netMinor,
                            baselineMinor: baseline,
                            multiple: multiple,
                            occurredAt: item.tx.occurredAt,
                            reason: "单笔支出高于近6个月整体消费中位数 \(Self.formatMultiple(multiple)) 倍"
                        )
                    )
                }
            }
        }

        return anomalies.sorted { lhs, rhs in
            if lhs.netAmountMinor != rhs.netAmountMinor {
                return lhs.netAmountMinor > rhs.netAmountMinor
            }
            if lhs.occurredAt != rhs.occurredAt {
                return lhs.occurredAt > rhs.occurredAt
            }
            return lhs.transactionID.uuidString < rhs.transactionID.uuidString
        }
    }

    // MARK: - Internal Helpers

    private struct MonthBounds {
        let startMs: Int64
        let endExclusiveMs: Int64
        let daysInMonth: Int
    }

    private struct ExpensePosting {
        let timestampMs: Int64
        let categoryID: UUID?
        let amountMinor: Int64
    }

    private struct IncomePosting {
        let timestampMs: Int64
        let disposableMinor: Int64
        let totalCompensationMinor: Int64
    }

    private struct ReportEvents {
        var expensePostings: [ExpensePosting] = []
        var incomePostings: [IncomePosting] = []
    }

    private func monthBounds(year: Int, month: Int) throws -> MonthBounds {
        guard (1...9999).contains(year), (1...12).contains(month) else {
            throw InsightsServiceError.invalidYearMonth(year: year, month: month)
        }
        var startComponents = DateComponents()
        startComponents.year = year
        startComponents.month = month
        startComponents.day = 1
        guard let rawStart = calendar.date(from: startComponents) else {
            throw InsightsServiceError.invalidCalendarCalculation
        }
        let start = calendar.startOfDay(for: rawStart)
        guard let dayRange = calendar.range(of: .day, in: .month, for: start),
              let rawNext = calendar.date(byAdding: .month, value: 1, to: start) else {
            throw InsightsServiceError.invalidCalendarCalculation
        }
        let next = calendar.startOfDay(for: rawNext)
        return MonthBounds(
            startMs: Self.timestampMs(from: start),
            endExclusiveMs: Self.timestampMs(from: next),
            daysInMonth: dayRange.count
        )
    }

    private func computeElapsedMonthRatio(
        year: Int,
        month: Int,
        daysInMonth: Int,
        referenceDate: Date
    ) -> Decimal {
        let components = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        guard let refYear = components.year,
              let refMonth = components.month,
              let refDay = components.day,
              daysInMonth > 0 else {
            return 0
        }

        if (refYear, refMonth) < (year, month) {
            return 0
        }
        if (refYear, refMonth) > (year, month) {
            return 1
        }
        let clampedDay = min(max(refDay, 0), daysInMonth)
        return Decimal(clampedDay) / Decimal(daysInMonth)
    }

    private func loadReportEvents(
        in db: Database,
        ledgerID: UUID,
        startMs: Int64,
        endExclusiveMs: Int64,
        refundMode: RefundAttributionMode
    ) throws -> ReportEvents {
        let ledgerIDString = ledgerID.uuidString
        let useOriginalMonth = refundMode == .byOriginalExpenseMonth

        let baseTransactions = try Transaction
            .filter(
                Column("ledger_id") == ledgerIDString
                    && Column("deleted_at") == nil
                    && Column("occurred_at") >= startMs
                    && Column("occurred_at") < endExclusiveMs
                    && [
                        TransactionKind.expense.rawValue,
                        TransactionKind.income.rawValue,
                        TransactionKind.salaryCredit.rawValue,
                        TransactionKind.transfer.rawValue
                    ].contains(Column("kind"))
            )
            .fetchAll(db)

        let writeOffExpenses = try Transaction.fetchAll(
            db,
            sql: """
            SELECT * FROM transactions
            WHERE ledger_id = :ledgerID
              AND deleted_at IS NULL
              AND kind = :expenseKind
              AND written_off_minor > 0
              AND (
                  CASE WHEN :useOriginalMonth = 1
                       THEN occurred_at
                       ELSE COALESCE(written_off_at, occurred_at)
                  END
              ) >= :startMs
              AND (
                  CASE WHEN :useOriginalMonth = 1
                       THEN occurred_at
                       ELSE COALESCE(written_off_at, occurred_at)
                  END
              ) < :endExclusiveMs
            """,
            arguments: [
                "ledgerID": ledgerIDString,
                "expenseKind": TransactionKind.expense.rawValue,
                "useOriginalMonth": useOriginalMonth ? 1 : 0,
                "startMs": startMs,
                "endExclusiveMs": endExclusiveMs
            ]
        )

        let refundRows = try Row.fetchAll(
            db,
            sql: """
            SELECT r.*,
                   p.occurred_at AS parent_occurred_at,
                   p.category_id AS parent_category_id
            FROM transactions r
            LEFT JOIN transactions p
              ON p.id = r.parent_transaction_id
             AND p.ledger_id = r.ledger_id
            WHERE r.ledger_id = :ledgerID
              AND r.deleted_at IS NULL
              AND r.kind = :refundKind
              AND (
                  CASE WHEN :useOriginalMonth = 1
                       THEN COALESCE(p.occurred_at, r.occurred_at)
                       ELSE r.occurred_at
                  END
              ) >= :startMs
              AND (
                  CASE WHEN :useOriginalMonth = 1
                       THEN COALESCE(p.occurred_at, r.occurred_at)
                       ELSE r.occurred_at
                  END
              ) < :endExclusiveMs
            """,
            arguments: [
                "ledgerID": ledgerIDString,
                "refundKind": TransactionKind.refund.rawValue,
                "useOriginalMonth": useOriginalMonth ? 1 : 0,
                "startMs": startMs,
                "endExclusiveMs": endExclusiveMs
            ]
        )

        let feeCategoryID = try fetchFeeCategoryID(in: db, ledgerID: ledgerIDString)

        var splitExpenseIDs = Set<UUID>()
        for tx in baseTransactions where tx.kind == .expense && tx.isSplit {
            splitExpenseIDs.insert(tx.id)
        }
        for tx in writeOffExpenses where tx.isSplit {
            splitExpenseIDs.insert(tx.id)
        }
        let splitsByTxID = try fetchSplitsByTransactionID(
            in: db,
            ledgerID: ledgerIDString,
            transactionIDs: Array(splitExpenseIDs)
        )

        var writeOffSplitIDs: [UUID] = []
        for expense in writeOffExpenses where expense.isSplit {
            if let splits = splitsByTxID[expense.id] {
                writeOffSplitIDs.append(contentsOf: splits.map(\.id))
            }
        }
        let refundOffsetsBySplitID = try fetchRefundOffsetsBySplitID(
            in: db,
            ledgerID: ledgerIDString,
            splitIDs: writeOffSplitIDs
        )

        var events = ReportEvents()

        for tx in baseTransactions {
            switch tx.kind {
            case .expense:
                if tx.isSplit, let splits = splitsByTxID[tx.id], !splits.isEmpty {
                    for split in splits {
                        let personal = split.amountMinor - split.reimbursableMinor
                        if personal != 0 {
                            events.expensePostings.append(
                                ExpensePosting(
                                    timestampMs: tx.occurredAt,
                                    categoryID: split.categoryID,
                                    amountMinor: personal
                                )
                            )
                        }
                    }
                } else {
                    let personal = tx.amountMinor - tx.reimbursableMinor
                    if personal != 0 {
                        events.expensePostings.append(
                            ExpensePosting(
                                timestampMs: tx.occurredAt,
                                categoryID: tx.categoryID,
                                amountMinor: personal
                            )
                        )
                    }
                }

            case .transfer:
                if tx.feeMinor > 0 {
                    events.expensePostings.append(
                        ExpensePosting(
                            timestampMs: tx.occurredAt,
                            categoryID: feeCategoryID,
                            amountMinor: tx.feeMinor
                        )
                    )
                }

            case .income:
                events.incomePostings.append(
                    IncomePosting(
                        timestampMs: tx.occurredAt,
                        disposableMinor: tx.amountMinor,
                        totalCompensationMinor: tx.amountMinor
                    )
                )

            case .salaryCredit:
                let disposable = tx.salaryComponent == .housingFund ? 0 : tx.amountMinor
                events.incomePostings.append(
                    IncomePosting(
                        timestampMs: tx.occurredAt,
                        disposableMinor: disposable,
                        totalCompensationMinor: tx.amountMinor
                    )
                )

            case .refund, .reimbursementSettlement, .balanceAdjustment:
                break
            }
        }

        for expense in writeOffExpenses {
            let effectiveAt = useOriginalMonth
                ? expense.occurredAt
                : (expense.writtenOffAt ?? expense.occurredAt)
            let allocations = allocateWriteOff(
                expense: expense,
                splits: splitsByTxID[expense.id] ?? [],
                refundOffsetsBySplitID: refundOffsetsBySplitID
            )
            for allocation in allocations where allocation.amountMinor != 0 {
                events.expensePostings.append(
                    ExpensePosting(
                        timestampMs: effectiveAt,
                        categoryID: allocation.categoryID,
                        amountMinor: allocation.amountMinor
                    )
                )
            }
        }

        for row in refundRows {
            let refund = try Transaction(row: row)
            let parentOccurredAt: Int64? = row["parent_occurred_at"]
            let parentCategoryID: UUID? = (row["parent_category_id"] as String?).flatMap(UUID.init(uuidString:))
            let personalRefund = refund.amountMinor - refund.refundReimbursableOffsetMinor
            guard personalRefund != 0 else { continue }
            let effectiveAt = useOriginalMonth ? (parentOccurredAt ?? refund.occurredAt) : refund.occurredAt
            events.expensePostings.append(
                ExpensePosting(
                    timestampMs: effectiveAt,
                    categoryID: refund.categoryID ?? parentCategoryID,
                    amountMinor: -personalRefund
                )
            )
        }

        return events
    }

    /// Allocates a write-off across splits weighted by remaining reimbursable amount after active
    /// per-split refund offsets, falling back to original `reimbursableMinor` when all remaining
    /// weights are zero. Remainder goes to the largest weight (earliest on ties).
    private func allocateWriteOff(
        expense: Transaction,
        splits: [TransactionSplit],
        refundOffsetsBySplitID: [UUID: Int64]
    ) -> [(categoryID: UUID?, amountMinor: Int64)] {
        guard expense.isSplit else {
            return [(expense.categoryID, expense.writtenOffMinor)]
        }
        let remainingWeighted = splits.compactMap { split -> (categoryID: UUID, weight: Int64)? in
            let remaining = max(0, split.reimbursableMinor - (refundOffsetsBySplitID[split.id] ?? 0))
            return remaining > 0 ? (split.categoryID, remaining) : nil
        }
        let weighted: [(categoryID: UUID, weight: Int64)]
        if !remainingWeighted.isEmpty {
            weighted = remainingWeighted
        } else {
            weighted = splits.compactMap { $0.reimbursableMinor > 0 ? ($0.categoryID, $0.reimbursableMinor) : nil }
        }
        guard !weighted.isEmpty else {
            return [(expense.categoryID, expense.writtenOffMinor)]
        }
        if weighted.count == 1 {
            return [(weighted[0].categoryID, expense.writtenOffMinor)]
        }

        let totalWeight = weighted.reduce(Int128(0)) { $0 + Int128($1.weight) }
        var shares = Array(repeating: Int64(0), count: weighted.count)
        var distributed: Int64 = 0
        var largestIndex = 0
        var largestWeight = weighted[0].weight

        for (index, item) in weighted.enumerated() {
            let numerator = Int128(expense.writtenOffMinor) * Int128(item.weight)
            let share = Int64(numerator / totalWeight)
            shares[index] = share
            distributed += share
            if item.weight > largestWeight {
                largestWeight = item.weight
                largestIndex = index
            }
        }

        shares[largestIndex] += expense.writtenOffMinor - distributed
        return zip(weighted, shares).map { ($0.categoryID, $1) }
    }

    private func fetchRefundOffsetsBySplitID(
        in db: Database,
        ledgerID: String,
        splitIDs: [UUID]
    ) throws -> [UUID: Int64] {
        guard !splitIDs.isEmpty else { return [:] }
        var result: [UUID: Int64] = [:]
        let chunkSize = 500
        var startIndex = 0
        while startIndex < splitIDs.count {
            let endIndex = min(startIndex + chunkSize, splitIDs.count)
            let chunkStrings = splitIDs[startIndex..<endIndex].map(\.uuidString)
            let placeholders = Array(repeating: "?", count: chunkStrings.count).joined(separator: ", ")
            var arguments: [DatabaseValueConvertible] = [ledgerID, TransactionKind.refund.rawValue]
            arguments.append(contentsOf: chunkStrings)
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT parent_split_id,
                       SUM(refund_reimbursable_offset_minor) AS offset_minor
                FROM transactions
                WHERE ledger_id = ?
                  AND kind = ?
                  AND deleted_at IS NULL
                  AND parent_split_id IN (\(placeholders))
                GROUP BY parent_split_id
                """,
                arguments: StatementArguments(arguments)
            )
            for row in rows {
                guard let idString: String = row["parent_split_id"],
                      let splitID = UUID(uuidString: idString) else {
                    continue
                }
                let offset: Int64 = row["offset_minor"]
                result[splitID] = offset
            }
            startIndex = endIndex
        }
        return result
    }

    private func fetchFeeCategoryID(in db: Database, ledgerID: String) throws -> UUID? {
        let idString = try String.fetchOne(
            db,
            sql: """
            SELECT id FROM categories
            WHERE ledger_id = ?
              AND direction = 'expense'
              AND name = '手续费'
              AND deleted_at IS NULL
            ORDER BY is_system DESC, sort_order ASC, id ASC
            LIMIT 1
            """,
            arguments: [ledgerID]
        )
        return idString.flatMap(UUID.init(uuidString:))
    }

    private func fetchSplitsByTransactionID(
        in db: Database,
        ledgerID: String,
        transactionIDs: [UUID]
    ) throws -> [UUID: [TransactionSplit]] {
        guard !transactionIDs.isEmpty else { return [:] }
        var result: [UUID: [TransactionSplit]] = [:]
        let chunkSize = 500
        var startIndex = 0
        while startIndex < transactionIDs.count {
            let endIndex = min(startIndex + chunkSize, transactionIDs.count)
            let chunkStrings = transactionIDs[startIndex..<endIndex].map(\.uuidString)
            let splits = try TransactionSplit
                .filter(
                    Column("ledger_id") == ledgerID
                        && Column("deleted_at") == nil
                        && chunkStrings.contains(Column("transaction_id"))
                )
                .order(Column("created_at").asc, Column("id").asc)
                .fetchAll(db)
            for split in splits {
                result[split.transactionID, default: []].append(split)
            }
            startIndex = endIndex
        }
        return result
    }

    private func buildCategoryBreakdown(
        from events: ReportEvents,
        categoriesByID: [UUID: Category]
    ) -> [CategorySpendItem] {
        var totalsByCategory: [UUID?: Int64] = [:]
        for posting in events.expensePostings {
            totalsByCategory[posting.categoryID, default: 0] += posting.amountMinor
        }

        return totalsByCategory
            .compactMap { categoryID, amount -> CategorySpendItem? in
                guard amount != 0 else { return nil }
                let category = categoryID.flatMap { categoriesByID[$0] }
                return CategorySpendItem(
                    categoryID: categoryID,
                    categoryName: category?.name ?? "未分类",
                    icon: category?.icon,
                    colorToken: category?.colorToken,
                    netAmountMinor: amount
                )
            }
            .sorted { lhs, rhs in
                if lhs.netAmountMinor != rhs.netAmountMinor {
                    return lhs.netAmountMinor > rhs.netAmountMinor
                }
                if lhs.categoryName != rhs.categoryName {
                    return lhs.categoryName < rhs.categoryName
                }
                return lhs.id < rhs.id
            }
    }

    private static func ratio(numerator: Int64, denominator: Int64) -> Decimal? {
        guard denominator > 0 else { return nil }
        return Decimal(numerator) / Decimal(denominator)
    }

    private static func medianMinor(of values: [Int64]) -> Int64 {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            let low = sorted[mid - 1]
            let high = sorted[mid]
            return (low / 2) + (high / 2) + (((low % 2) + (high % 2)) / 2)
        }
        return sorted[mid]
    }

    private static func trimToNil(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func formatMultiple(_ value: Decimal) -> String {
        var input = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &input, 1, .plain)
        return String(describing: rounded)
    }

    private static func formatYearMonth(year: Int, month: Int) -> String {
        String(format: "%04d-%02d", year, month)
    }

    private static func timestampMs(from date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private static func date(fromMs ms: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
    }

    /// Computes zero-spend ("No-Spend Day") statistics for elapsed days in the given month.
    public func noSpendStreakSummary(
        from points: [DailySpendPoint],
        year: Int,
        month: Int,
        referenceDate: Date = Date()
    ) -> NoSpendStreakSummary {
        guard !points.isEmpty else {
            return NoSpendStreakSummary(noSpendDaysCount: 0, elapsedDaysCount: 0, currentStreakDays: 0, longestStreakDays: 0)
        }
        let nowComps = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        let currentYear = nowComps.year ?? year
        let currentMonth = nowComps.month ?? month
        let currentDay = nowComps.day ?? points.count

        let maxElapsedDay: Int
        if year > currentYear || (year == currentYear && month > currentMonth) {
            maxElapsedDay = 0
        } else if year == currentYear && month == currentMonth {
            maxElapsedDay = min(points.count, max(0, currentDay))
        } else {
            maxElapsedDay = points.count
        }

        guard maxElapsedDay > 0 else {
            return NoSpendStreakSummary(noSpendDaysCount: 0, elapsedDaysCount: 0, currentStreakDays: 0, longestStreakDays: 0)
        }

        let elapsed = points.sorted(by: { $0.day < $1.day }).filter { $0.day <= maxElapsedDay }
        var noSpendCount = 0
        var longest = 0
        var running = 0

        for point in elapsed {
            if point.netExpenseMinor <= 0 {
                noSpendCount += 1
                running += 1
                longest = max(longest, running)
            } else {
                running = 0
            }
        }

        return NoSpendStreakSummary(
            noSpendDaysCount: noSpendCount,
            elapsedDaysCount: elapsed.count,
            currentStreakDays: running,
            longestStreakDays: longest
        )
    }

    /// Aggregates net personal spending by `#tag` across an optional time range (defaults to all time).
    public func tagBreakdown(
        ledgerID: UUID,
        fromMs: Int64? = nil,
        toMs: Int64? = nil
    ) throws -> [TagSpendSummary] {
        try database.reader.read { db in
            var query = Transaction
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("kind") == TransactionKind.expense.rawValue
                        && Column("deleted_at") == nil
                        && Column("tags_json") != nil
                )
            if let fromMs { query = query.filter(Column("occurred_at") >= fromMs) }
            if let toMs { query = query.filter(Column("occurred_at") <= toMs) }
            let expenses = try query.fetchAll(db)
            guard !expenses.isEmpty else { return [] }

            let expenseIDs = expenses.map { $0.id.uuidString }
            let refunds = try Transaction
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("kind") == TransactionKind.refund.rawValue
                        && Column("deleted_at") == nil
                        && expenseIDs.contains(Column("parent_transaction_id"))
                )
                .fetchAll(db)
            var refundByParent: [UUID: Int64] = [:]
            for r in refunds {
                if let pid = r.parentTransactionID {
                    refundByParent[pid, default: 0] += r.amountMinor
                }
            }

            var buckets: [String: (minor: Int64, count: Int)] = [:]
            for tx in expenses {
                let tags = tx.decodedTags
                guard !tags.isEmpty else { continue }
                let net = max(0, tx.amountMinor - (refundByParent[tx.id] ?? 0) - tx.reimbursableMinor + tx.writtenOffMinor)
                for tag in tags {
                    var entry = buckets[tag] ?? (0, 0)
                    entry.minor += net
                    entry.count += 1
                    buckets[tag] = entry
                }
            }

            return buckets.map { tag, val in
                TagSpendSummary(tag: tag, totalNetMinor: val.minor, count: val.count)
            }.sorted { lhs, rhs in
                if lhs.totalNetMinor != rhs.totalNetMinor { return lhs.totalNetMinor > rhs.totalNetMinor }
                return lhs.tag < rhs.tag
            }
        }
    }

    /// Computes Top 10 merchants, Latte Factor (frequent small expenses <= threshold),
    /// weekday vs weekend split, and late-night (22:00-05:00) spend statistics for a month or full year.
    public func habitDiagnostics(
        ledgerID: UUID,
        year: Int,
        month: Int?,
        latteThresholdMinor: Int64 = 3_000
    ) throws -> HabitDiagnosticsSummary {
        let startMs: Int64
        let endExclusiveMs: Int64
        if let month {
            let bounds = try monthBounds(year: year, month: month)
            startMs = bounds.startMs
            endExclusiveMs = bounds.endExclusiveMs
        } else {
            let jan = try monthBounds(year: year, month: 1)
            let dec = try monthBounds(year: year, month: 12)
            startMs = jan.startMs
            endExclusiveMs = dec.endExclusiveMs
        }

        return try database.reader.read { db in
            let expenses = try Transaction
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("kind") == TransactionKind.expense.rawValue
                        && Column("deleted_at") == nil
                        && Column("occurred_at") >= startMs
                        && Column("occurred_at") < endExclusiveMs
                )
                .fetchAll(db)
            guard !expenses.isEmpty else {
                return HabitDiagnosticsSummary(
                    totalNetExpenseMinor: 0,
                    topMerchants: [],
                    latteFactorThresholdMinor: latteThresholdMinor,
                    latteFactorCount: 0,
                    latteFactorTotalMinor: 0,
                    weekdaySpendMinor: 0,
                    weekendSpendMinor: 0,
                    lateNightSpendMinor: 0,
                    lateNightCount: 0
                )
            }

            let expenseIDs = expenses.map { $0.id.uuidString }
            let refunds = try Transaction
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("kind") == TransactionKind.refund.rawValue
                        && Column("deleted_at") == nil
                        && expenseIDs.contains(Column("parent_transaction_id"))
                )
                .fetchAll(db)
            var refundByParent: [UUID: Int64] = [:]
            for r in refunds {
                if let pid = r.parentTransactionID {
                    refundByParent[pid, default: 0] += r.amountMinor
                }
            }

            var totalNet: Int64 = 0
            var merchantBuckets: [String: (minor: Int64, count: Int)] = [:]
            var latteCount = 0
            var latteTotal: Int64 = 0
            var weekdayTotal: Int64 = 0
            var weekendTotal: Int64 = 0
            var lateNightTotal: Int64 = 0
            var lateNightCount = 0

            for tx in expenses {
                let net = max(0, tx.amountMinor - (refundByParent[tx.id] ?? 0) - tx.reimbursableMinor + tx.writtenOffMinor)
                guard net > 0 else { continue }
                totalNet += net

                if let rawMerchant = tx.merchant?.trimmingCharacters(in: .whitespacesAndNewlines), !rawMerchant.isEmpty {
                    var b = merchantBuckets[rawMerchant] ?? (0, 0)
                    b.minor += net
                    b.count += 1
                    merchantBuckets[rawMerchant] = b
                }

                if net <= latteThresholdMinor {
                    latteCount += 1
                    latteTotal += net
                }

                let date = Date(timeIntervalSince1970: TimeInterval(tx.occurredAt) / 1000.0)
                let comps = calendar.dateComponents([.weekday, .hour], from: date)
                let weekday = comps.weekday ?? 2
                if weekday == 1 || weekday == 7 {
                    weekendTotal += net
                } else {
                    weekdayTotal += net
                }
                let hour = comps.hour ?? 12
                if hour >= 22 || hour < 5 {
                    lateNightCount += 1
                    lateNightTotal += net
                }
            }

            let topMerchants = merchantBuckets
                .sorted { lhs, rhs in
                    if lhs.value.minor != rhs.value.minor { return lhs.value.minor > rhs.value.minor }
                    if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
                    return lhs.key < rhs.key
                }
                .prefix(10)
                .map { merchant, val -> MerchantLeaderboardItem in
                    let avg = val.count > 0 ? val.minor / Int64(val.count) : 0
                    let share: Decimal = totalNet > 0 ? Decimal(val.minor) / Decimal(totalNet) : 0
                    return MerchantLeaderboardItem(
                        merchant: merchant,
                        totalNetMinor: val.minor,
                        count: val.count,
                        averageMinor: avg,
                        shareRatio: share
                    )
                }

            return HabitDiagnosticsSummary(
                totalNetExpenseMinor: totalNet,
                topMerchants: topMerchants,
                latteFactorThresholdMinor: latteThresholdMinor,
                latteFactorCount: latteCount,
                latteFactorTotalMinor: latteTotal,
                weekdaySpendMinor: weekdayTotal,
                weekendSpendMinor: weekendTotal,
                lateNightSpendMinor: lateNightTotal,
                lateNightCount: lateNightCount
            )
        }
    }
}
