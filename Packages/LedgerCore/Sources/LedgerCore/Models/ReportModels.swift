import Foundation
import GRDB

public enum RefundAttributionMode: String, Codable, Sendable, CaseIterable {
    case byOccurrenceMonth
    case byOriginalExpenseMonth
}

public enum BudgetPeriod: String, Codable, Sendable, CaseIterable {
    case monthly
    case yearly
}

public struct Budget: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "budgets"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var categoryID: UUID?
    public var period: BudgetPeriod
    public var yearMonth: String
    public var limitMinor: Int64
    public var createdBy: UUID
    public var updatedBy: UUID
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var syncVersion: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        categoryID: UUID? = nil,
        period: BudgetPeriod = .monthly,
        yearMonth: String,
        limitMinor: Int64,
        createdBy: UUID,
        updatedBy: UUID,
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64? = nil,
        syncVersion: Int64 = 0
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.categoryID = categoryID
        self.period = period
        self.yearMonth = yearMonth
        self.limitMinor = limitMinor
        self.createdBy = createdBy
        self.updatedBy = updatedBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.syncVersion = syncVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case categoryID = "category_id"
        case period
        case yearMonth = "year_month"
        case limitMinor = "limit_minor"
        case createdBy = "created_by"
        case updatedBy = "updated_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case syncVersion = "sync_version"
    }
}

public enum BudgetRepositoryError: Error, Sendable, Equatable {
    case invalidAmount
    case invalidYearMonth(String)
    case ledgerNotFound(UUID)
    case categoryNotFound(UUID)
    case budgetNotFound(UUID)
    case crossLedgerReference(expectedLedgerID: UUID, entityID: UUID)
    case categoryDirectionMismatch(categoryID: UUID, expected: CategoryDirection)
}

public enum InsightsServiceError: Error, Sendable, Equatable {
    case invalidYear(Int)
    case invalidYearMonth(year: Int, month: Int)
    case invalidCalendarCalculation
}

public struct MonthlySummary: Sendable, Equatable {
    public let year: Int
    public let month: Int
    public let yearMonth: String
    public let netExpenseMinor: Int64
    public let disposableIncomeMinor: Int64
    public let totalCompensationIncomeMinor: Int64
    public let netCashFlowMinor: Int64

    public init(
        year: Int,
        month: Int,
        yearMonth: String,
        netExpenseMinor: Int64,
        disposableIncomeMinor: Int64,
        totalCompensationIncomeMinor: Int64,
        netCashFlowMinor: Int64
    ) {
        self.year = year
        self.month = month
        self.yearMonth = yearMonth
        self.netExpenseMinor = netExpenseMinor
        self.disposableIncomeMinor = disposableIncomeMinor
        self.totalCompensationIncomeMinor = totalCompensationIncomeMinor
        self.netCashFlowMinor = netCashFlowMinor
    }
}

public struct CategorySpendItem: Sendable, Equatable, Identifiable {
    public var id: String { categoryID?.uuidString ?? "uncategorized" }
    public let categoryID: UUID?
    public let categoryName: String
    public let icon: String?
    public let colorToken: String?
    public let netAmountMinor: Int64

    public init(
        categoryID: UUID?,
        categoryName: String,
        icon: String? = nil,
        colorToken: String? = nil,
        netAmountMinor: Int64
    ) {
        self.categoryID = categoryID
        self.categoryName = categoryName
        self.icon = icon
        self.colorToken = colorToken
        self.netAmountMinor = netAmountMinor
    }
}

public struct DailySpendPoint: Sendable, Equatable, Identifiable {
    public var id: String { dateString }
    public let day: Int
    public let dateString: String
    public let netExpenseMinor: Int64

    public init(day: Int, dateString: String, netExpenseMinor: Int64) {
        self.day = day
        self.dateString = dateString
        self.netExpenseMinor = netExpenseMinor
    }
}

public struct BudgetPace: Sendable, Equatable {
    public let budget: Budget
    public let limitMinor: Int64
    public let spentMinor: Int64
    public let remainingMinor: Int64
    public let spentRatio: Decimal
    public let elapsedMonthRatio: Decimal

    public init(
        budget: Budget,
        limitMinor: Int64,
        spentMinor: Int64,
        remainingMinor: Int64,
        spentRatio: Decimal,
        elapsedMonthRatio: Decimal
    ) {
        self.budget = budget
        self.limitMinor = limitMinor
        self.spentMinor = spentMinor
        self.remainingMinor = remainingMinor
        self.spentRatio = spentRatio
        self.elapsedMonthRatio = elapsedMonthRatio
    }
}

public struct AccountPnLItem: Sendable, Equatable, Identifiable {
    public var id: UUID { accountID }
    public let accountID: UUID
    public let accountName: String
    public let valuationDeltaMinor: Int64

    public init(accountID: UUID, accountName: String, valuationDeltaMinor: Int64) {
        self.accountID = accountID
        self.accountName = accountName
        self.valuationDeltaMinor = valuationDeltaMinor
    }
}

public struct InvestmentPnLSummary: Sendable, Equatable {
    public let fromMs: Int64
    public let toMs: Int64
    public let totalValuationDeltaMinor: Int64
    public let byAccount: [AccountPnLItem]

    public init(
        fromMs: Int64,
        toMs: Int64,
        totalValuationDeltaMinor: Int64,
        byAccount: [AccountPnLItem]
    ) {
        self.fromMs = fromMs
        self.toMs = toMs
        self.totalValuationDeltaMinor = totalValuationDeltaMinor
        self.byAccount = byAccount
    }
}

public struct SpendingAnomaly: Sendable, Equatable, Identifiable {
    public var id: UUID { transactionID }
    public let transactionID: UUID
    public let merchantOrNote: String
    public let categoryID: UUID?
    public let categoryName: String
    public let netAmountMinor: Int64
    public let baselineMinor: Int64
    public let multiple: Decimal
    public let occurredAt: Int64
    public let reason: String

    public init(
        transactionID: UUID,
        merchantOrNote: String,
        categoryID: UUID?,
        categoryName: String,
        netAmountMinor: Int64,
        baselineMinor: Int64,
        multiple: Decimal,
        occurredAt: Int64,
        reason: String
    ) {
        self.transactionID = transactionID
        self.merchantOrNote = merchantOrNote
        self.categoryID = categoryID
        self.categoryName = categoryName
        self.netAmountMinor = netAmountMinor
        self.baselineMinor = baselineMinor
        self.multiple = multiple
        self.occurredAt = occurredAt
        self.reason = reason
    }
}

public struct CategoryDeltaItem: Sendable, Equatable, Identifiable {
    public var id: String { categoryID?.uuidString ?? "uncategorized" }
    public let categoryID: UUID?
    public let categoryName: String
    public let icon: String?
    public let colorToken: String?
    public let currentMinor: Int64
    public let previousMinor: Int64
    public let deltaMinor: Int64
    public let deltaRatio: Decimal?

    public init(
        categoryID: UUID?,
        categoryName: String,
        icon: String? = nil,
        colorToken: String? = nil,
        currentMinor: Int64,
        previousMinor: Int64,
        deltaMinor: Int64,
        deltaRatio: Decimal?
    ) {
        self.categoryID = categoryID
        self.categoryName = categoryName
        self.icon = icon
        self.colorToken = colorToken
        self.currentMinor = currentMinor
        self.previousMinor = previousMinor
        self.deltaMinor = deltaMinor
        self.deltaRatio = deltaRatio
    }
}

public struct MonthlyReviewSummary: Sendable, Equatable {
    public let year: Int
    public let month: Int
    public let currentSummary: MonthlySummary
    public let previousMonthSummary: MonthlySummary
    public let lastYearMonthSummary: MonthlySummary
    public let momExpenseDeltaMinor: Int64
    public let momExpenseDeltaRatio: Decimal?
    public let yoyExpenseDeltaMinor: Int64
    public let yoyExpenseDeltaRatio: Decimal?
    public let savingRate: Decimal?
    public let topCategoryChanges: [CategoryDeltaItem]
    public let anomalies: [SpendingAnomaly]

    public init(
        year: Int,
        month: Int,
        currentSummary: MonthlySummary,
        previousMonthSummary: MonthlySummary,
        lastYearMonthSummary: MonthlySummary,
        momExpenseDeltaMinor: Int64,
        momExpenseDeltaRatio: Decimal?,
        yoyExpenseDeltaMinor: Int64,
        yoyExpenseDeltaRatio: Decimal?,
        savingRate: Decimal?,
        topCategoryChanges: [CategoryDeltaItem],
        anomalies: [SpendingAnomaly]
    ) {
        self.year = year
        self.month = month
        self.currentSummary = currentSummary
        self.previousMonthSummary = previousMonthSummary
        self.lastYearMonthSummary = lastYearMonthSummary
        self.momExpenseDeltaMinor = momExpenseDeltaMinor
        self.momExpenseDeltaRatio = momExpenseDeltaRatio
        self.yoyExpenseDeltaMinor = yoyExpenseDeltaMinor
        self.yoyExpenseDeltaRatio = yoyExpenseDeltaRatio
        self.savingRate = savingRate
        self.topCategoryChanges = topCategoryChanges
        self.anomalies = anomalies
    }
}

public struct AnnualReviewSummary: Sendable, Equatable {
    public let year: Int
    public let totalNetExpenseMinor: Int64
    public let totalDisposableIncomeMinor: Int64
    public let totalCompensationIncomeMinor: Int64
    public let netSavingsMinor: Int64
    public let savingRate: Decimal?
    public let previousYearNetExpenseMinor: Int64
    public let yoyExpenseDeltaMinor: Int64
    public let yoyExpenseDeltaRatio: Decimal?
    public let peakExpenseMonth: MonthlySummary?
    public let topCategories: [CategorySpendItem]
    public let monthlySummaries: [MonthlySummary]

    public init(
        year: Int,
        totalNetExpenseMinor: Int64,
        totalDisposableIncomeMinor: Int64,
        totalCompensationIncomeMinor: Int64,
        netSavingsMinor: Int64,
        savingRate: Decimal?,
        previousYearNetExpenseMinor: Int64,
        yoyExpenseDeltaMinor: Int64,
        yoyExpenseDeltaRatio: Decimal?,
        peakExpenseMonth: MonthlySummary?,
        topCategories: [CategorySpendItem],
        monthlySummaries: [MonthlySummary]
    ) {
        self.year = year
        self.totalNetExpenseMinor = totalNetExpenseMinor
        self.totalDisposableIncomeMinor = totalDisposableIncomeMinor
        self.totalCompensationIncomeMinor = totalCompensationIncomeMinor
        self.netSavingsMinor = netSavingsMinor
        self.savingRate = savingRate
        self.previousYearNetExpenseMinor = previousYearNetExpenseMinor
        self.yoyExpenseDeltaMinor = yoyExpenseDeltaMinor
        self.yoyExpenseDeltaRatio = yoyExpenseDeltaRatio
        self.peakExpenseMonth = peakExpenseMonth
        self.topCategories = topCategories
        self.monthlySummaries = monthlySummaries
    }
}

public struct CategoryBudgetPace: Sendable, Equatable, Identifiable {
    public var id: UUID { budget.id }
    public let budget: Budget
    public let categoryID: UUID
    public let categoryName: String
    public let icon: String?
    public let colorToken: String?
    public let limitMinor: Int64
    public let spentMinor: Int64
    public let remainingMinor: Int64
    public let spentRatio: Decimal
    public let elapsedMonthRatio: Decimal

    public init(
        budget: Budget,
        categoryID: UUID,
        categoryName: String,
        icon: String?,
        colorToken: String?,
        limitMinor: Int64,
        spentMinor: Int64,
        remainingMinor: Int64,
        spentRatio: Decimal,
        elapsedMonthRatio: Decimal
    ) {
        self.budget = budget
        self.categoryID = categoryID
        self.categoryName = categoryName
        self.icon = icon
        self.colorToken = colorToken
        self.limitMinor = limitMinor
        self.spentMinor = spentMinor
        self.remainingMinor = remainingMinor
        self.spentRatio = spentRatio
        self.elapsedMonthRatio = elapsedMonthRatio
    }
}

public struct SpendIntentBreakdownItem: Sendable, Equatable, Identifiable {
    public var id: String { intent?.rawValue ?? "untagged" }
    public let intent: SpendIntent?
    public let label: String
    public let amountMinor: Int64
    public let count: Int
    public let shareRatio: Decimal

    public init(
        intent: SpendIntent?,
        label: String,
        amountMinor: Int64,
        count: Int,
        shareRatio: Decimal
    ) {
        self.intent = intent
        self.label = label
        self.amountMinor = amountMinor
        self.count = count
        self.shareRatio = shareRatio
    }
}

public struct NetWorthTrendPoint: Sendable, Equatable, Identifiable {
    public var id: String { yearMonth }
    public let year: Int
    public let month: Int
    public let yearMonth: String
    public let netWorthMinor: Int64
    public let totalAssetsMinor: Int64
    public let totalLiabilitiesMinor: Int64

    public init(
        year: Int,
        month: Int,
        yearMonth: String,
        netWorthMinor: Int64,
        totalAssetsMinor: Int64,
        totalLiabilitiesMinor: Int64
    ) {
        self.year = year
        self.month = month
        self.yearMonth = yearMonth
        self.netWorthMinor = netWorthMinor
        self.totalAssetsMinor = totalAssetsMinor
        self.totalLiabilitiesMinor = totalLiabilitiesMinor
    }
}

public struct NoSpendStreakSummary: Sendable, Equatable {
    public let noSpendDaysCount: Int
    public let elapsedDaysCount: Int
    public let currentStreakDays: Int
    public let longestStreakDays: Int

    public init(
        noSpendDaysCount: Int,
        elapsedDaysCount: Int,
        currentStreakDays: Int,
        longestStreakDays: Int
    ) {
        self.noSpendDaysCount = noSpendDaysCount
        self.elapsedDaysCount = elapsedDaysCount
        self.currentStreakDays = currentStreakDays
        self.longestStreakDays = longestStreakDays
    }
}

public struct TagSpendSummary: Sendable, Equatable, Identifiable {
    public var id: String { tag }
    public let tag: String
    public let totalNetMinor: Int64
    public let count: Int

    public init(tag: String, totalNetMinor: Int64, count: Int) {
        self.tag = tag
        self.totalNetMinor = totalNetMinor
        self.count = count
    }
}

public struct MerchantLeaderboardItem: Sendable, Equatable, Identifiable {
    public var id: String { merchant }
    public let merchant: String
    public let totalNetMinor: Int64
    public let count: Int
    public let averageMinor: Int64
    public let shareRatio: Decimal

    public init(
        merchant: String,
        totalNetMinor: Int64,
        count: Int,
        averageMinor: Int64,
        shareRatio: Decimal
    ) {
        self.merchant = merchant
        self.totalNetMinor = totalNetMinor
        self.count = count
        self.averageMinor = averageMinor
        self.shareRatio = shareRatio
    }
}

public struct HabitDiagnosticsSummary: Sendable, Equatable {
    public let totalNetExpenseMinor: Int64
    public let topMerchants: [MerchantLeaderboardItem]
    public let latteFactorThresholdMinor: Int64
    public let latteFactorCount: Int
    public let latteFactorTotalMinor: Int64
    public let weekdaySpendMinor: Int64
    public let weekendSpendMinor: Int64
    public let lateNightSpendMinor: Int64
    public let lateNightCount: Int

    public init(
        totalNetExpenseMinor: Int64,
        topMerchants: [MerchantLeaderboardItem],
        latteFactorThresholdMinor: Int64,
        latteFactorCount: Int,
        latteFactorTotalMinor: Int64,
        weekdaySpendMinor: Int64,
        weekendSpendMinor: Int64,
        lateNightSpendMinor: Int64,
        lateNightCount: Int
    ) {
        self.totalNetExpenseMinor = totalNetExpenseMinor
        self.topMerchants = topMerchants
        self.latteFactorThresholdMinor = latteFactorThresholdMinor
        self.latteFactorCount = latteFactorCount
        self.latteFactorTotalMinor = latteFactorTotalMinor
        self.weekdaySpendMinor = weekdaySpendMinor
        self.weekendSpendMinor = weekendSpendMinor
        self.lateNightSpendMinor = lateNightSpendMinor
        self.lateNightCount = lateNightCount
    }
}
