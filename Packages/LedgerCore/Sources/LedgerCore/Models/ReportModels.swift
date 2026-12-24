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
