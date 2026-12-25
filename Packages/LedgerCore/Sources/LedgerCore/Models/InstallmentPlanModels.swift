import Foundation
import GRDB

public enum InstallmentPlanKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case installment
    case loan
    case borrowed
    case lent

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .installment: "消费分期"
        case .loan: "房贷/车贷"
        case .borrowed: "我借入"
        case .lent: "我借出"
        }
    }

    public var isDebtOutflow: Bool {
        self != .lent
    }
}

public struct InstallmentPlan: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "installment_plans"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var title: String
    public var kind: InstallmentPlanKind
    public var totalPrincipalMinor: Int64
    public var totalPeriods: Int
    public var paidPeriods: Int
    public var perPeriodMinor: Int64
    public var feePerPeriodMinor: Int64
    public var currencyCode: String
    public var accountID: UUID?
    public var categoryID: UUID?
    public var dueDay: Int
    public var startYearMonth: String
    public var isArchived: Bool
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        title: String,
        kind: InstallmentPlanKind,
        totalPrincipalMinor: Int64,
        totalPeriods: Int,
        paidPeriods: Int = 0,
        perPeriodMinor: Int64,
        feePerPeriodMinor: Int64 = 0,
        currencyCode: String = "CNY",
        accountID: UUID? = nil,
        categoryID: UUID? = nil,
        dueDay: Int = 15,
        startYearMonth: String,
        isArchived: Bool = false,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.title = title
        self.kind = kind
        self.totalPrincipalMinor = totalPrincipalMinor
        self.totalPeriods = totalPeriods
        self.paidPeriods = paidPeriods
        self.perPeriodMinor = perPeriodMinor
        self.feePerPeriodMinor = feePerPeriodMinor
        self.currencyCode = currencyCode
        self.accountID = accountID
        self.categoryID = categoryID
        self.dueDay = dueDay
        self.startYearMonth = startYearMonth
        self.isArchived = isArchived
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var remainingPeriods: Int {
        max(0, totalPeriods - paidPeriods)
    }

    public var monthlyPaymentMinor: Int64 {
        perPeriodMinor + feePerPeriodMinor
    }

    public var remainingTotalMinor: Int64 {
        Int64(remainingPeriods) * monthlyPaymentMinor
    }

    public var isCompleted: Bool {
        paidPeriods >= totalPeriods
    }

    public var progressRatio: Decimal {
        guard totalPeriods > 0 else { return 0 }
        return min(Decimal(1), max(Decimal(0), Decimal(paidPeriods) / Decimal(totalPeriods)))
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case title
        case kind
        case totalPrincipalMinor = "total_principal_minor"
        case totalPeriods = "total_periods"
        case paidPeriods = "paid_periods"
        case perPeriodMinor = "per_period_minor"
        case feePerPeriodMinor = "fee_per_period_minor"
        case currencyCode = "currency_code"
        case accountID = "account_id"
        case categoryID = "category_id"
        case dueDay = "due_day"
        case startYearMonth = "start_year_month"
        case isArchived = "is_archived"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct InstallmentSummary: Sendable, Equatable {
    public let activePlanCount: Int
    public let monthlyLockedOutflowMinor: Int64
    public let totalRemainingDebtMinor: Int64
    public let totalRemainingLentMinor: Int64

    public init(
        activePlanCount: Int,
        monthlyLockedOutflowMinor: Int64,
        totalRemainingDebtMinor: Int64,
        totalRemainingLentMinor: Int64
    ) {
        self.activePlanCount = activePlanCount
        self.monthlyLockedOutflowMinor = monthlyLockedOutflowMinor
        self.totalRemainingDebtMinor = totalRemainingDebtMinor
        self.totalRemainingLentMinor = totalRemainingLentMinor
    }
}

public enum InstallmentPlanError: Error, Sendable, Equatable {
    case invalidTitle
    case invalidAmount
    case invalidPeriods
    case planNotFound(UUID)
    case alreadyCompleted
    case accountRequiredForTransaction
}
