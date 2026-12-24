import Foundation
import GRDB

public struct InsightsService: Sendable {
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
            yearMonth: Self.formatYearMonth(year: year, month: month),
            netExpenseMinor: netExpenseMinor,
            disposableIncomeMinor: disposableIncomeMinor,
            totalCompensationIncomeMinor: totalCompensationIncomeMinor,
            netCashFlowMinor: disposableIncomeMinor - netExpenseMinor
        )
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
            let categories = try Category
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .fetchAll(db)
            let map = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
            return (events, map)
        }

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

    private static func formatYearMonth(year: Int, month: Int) -> String {
        String(format: "%04d-%02d", year, month)
    }

    private static func timestampMs(from date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private static func date(fromMs ms: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
    }
}
