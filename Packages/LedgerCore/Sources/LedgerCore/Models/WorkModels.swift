import Foundation
import GRDB

public enum WorkPayMode: String, Codable, Sendable, CaseIterable {
    case monthly
    case hourly
}

public enum OvertimeMultiplierOption: Int, Codable, Sendable, CaseIterable, Identifiable {
    case none = 0
    case oneX = 100
    case oneAndHalfX = 150
    case twoX = 200
    case threeX = 300

    public var id: Int { rawValue }
    public var bps: Int { rawValue }

    public var displayLabel: String {
        switch self {
        case .none: return "无"
        case .oneX: return "1x"
        case .oneAndHalfX: return "1.5x"
        case .twoX: return "2x"
        case .threeX: return "3x"
        }
    }

    public static let allowedBps: Set<Int> = Set(allCases.map(\.rawValue))
}

public struct WorkProfile: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "work_profiles"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var name: String
    public var payMode: WorkPayMode
    public var currencyCode: String
    public var monthlySalaryMinor: Int64?
    public var standardMonthlyMinutes: Int
    public var hourlyRateMinor: Int64?
    public var defaultRegularMinutes: Int
    public var defaultOvertimeMultiplierBps: Int
    public var defaultAccountID: UUID?
    public var isActive: Bool
    public var sortOrder: Int
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        name: String,
        payMode: WorkPayMode,
        currencyCode: String = "CNY",
        monthlySalaryMinor: Int64? = nil,
        standardMonthlyMinutes: Int = 10_440,
        hourlyRateMinor: Int64? = nil,
        defaultRegularMinutes: Int = 480,
        defaultOvertimeMultiplierBps: Int = 0,
        defaultAccountID: UUID? = nil,
        isActive: Bool = true,
        sortOrder: Int = 0,
        createdAt: Int64 = 0,
        updatedAt: Int64 = 0,
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.name = name
        self.payMode = payMode
        self.currencyCode = currencyCode
        self.monthlySalaryMinor = monthlySalaryMinor
        self.standardMonthlyMinutes = standardMonthlyMinutes
        self.hourlyRateMinor = hourlyRateMinor
        self.defaultRegularMinutes = defaultRegularMinutes
        self.defaultOvertimeMultiplierBps = defaultOvertimeMultiplierBps
        self.defaultAccountID = defaultAccountID
        self.isActive = isActive
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case name
        case payMode = "pay_mode"
        case currencyCode = "currency_code"
        case monthlySalaryMinor = "monthly_salary_minor"
        case standardMonthlyMinutes = "standard_monthly_minutes"
        case hourlyRateMinor = "hourly_rate_minor"
        case defaultRegularMinutes = "default_regular_minutes"
        case defaultOvertimeMultiplierBps = "default_overtime_multiplier_bps"
        case defaultAccountID = "default_account_id"
        case isActive = "is_active"
        case sortOrder = "sort_order"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}

public struct WorkLog: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "work_logs"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var profileID: UUID
    public var workDate: String
    public var isRestDay: Bool
    public var regularMinutes: Int
    public var overtimeMinutes: Int
    public var overtimeMultiplierBps: Int
    public var computedEarnedMinor: Int64
    public var settledTransactionID: UUID?
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        profileID: UUID,
        workDate: String,
        isRestDay: Bool = false,
        regularMinutes: Int = 0,
        overtimeMinutes: Int = 0,
        overtimeMultiplierBps: Int = 0,
        computedEarnedMinor: Int64 = 0,
        settledTransactionID: UUID? = nil,
        note: String? = nil,
        createdAt: Int64 = 0,
        updatedAt: Int64 = 0,
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.profileID = profileID
        self.workDate = workDate
        self.isRestDay = isRestDay
        self.regularMinutes = regularMinutes
        self.overtimeMinutes = overtimeMinutes
        self.overtimeMultiplierBps = overtimeMultiplierBps
        self.computedEarnedMinor = computedEarnedMinor
        self.settledTransactionID = settledTransactionID
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case profileID = "profile_id"
        case workDate = "work_date"
        case isRestDay = "is_rest_day"
        case regularMinutes = "regular_minutes"
        case overtimeMinutes = "overtime_minutes"
        case overtimeMultiplierBps = "overtime_multiplier_bps"
        case computedEarnedMinor = "computed_earned_minor"
        case settledTransactionID = "settled_transaction_id"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}

public struct CreateWorkProfileInput: Sendable, Equatable {
    public let ledgerID: UUID
    public let name: String
    public let payMode: WorkPayMode
    public let currencyCode: String
    public let monthlySalaryMinor: Int64?
    public let standardMonthlyMinutes: Int
    public let hourlyRateMinor: Int64?
    public let defaultRegularMinutes: Int
    public let defaultOvertimeMultiplierBps: Int
    public let defaultAccountID: UUID?
    public let isActive: Bool
    public let sortOrder: Int

    public init(
        ledgerID: UUID,
        name: String,
        payMode: WorkPayMode,
        currencyCode: String = "CNY",
        monthlySalaryMinor: Int64? = nil,
        standardMonthlyMinutes: Int = 10_440,
        hourlyRateMinor: Int64? = nil,
        defaultRegularMinutes: Int = 480,
        defaultOvertimeMultiplierBps: Int = 0,
        defaultAccountID: UUID? = nil,
        isActive: Bool = true,
        sortOrder: Int = 0
    ) {
        self.ledgerID = ledgerID
        self.name = name
        self.payMode = payMode
        self.currencyCode = currencyCode
        self.monthlySalaryMinor = monthlySalaryMinor
        self.standardMonthlyMinutes = standardMonthlyMinutes
        self.hourlyRateMinor = hourlyRateMinor
        self.defaultRegularMinutes = defaultRegularMinutes
        self.defaultOvertimeMultiplierBps = defaultOvertimeMultiplierBps
        self.defaultAccountID = defaultAccountID
        self.isActive = isActive
        self.sortOrder = sortOrder
    }
}

public struct UpdateWorkProfileInput: Sendable, Equatable {
    public let id: UUID
    public let name: String
    public let payMode: WorkPayMode
    public let currencyCode: String
    public let monthlySalaryMinor: Int64?
    public let standardMonthlyMinutes: Int
    public let hourlyRateMinor: Int64?
    public let defaultRegularMinutes: Int
    public let defaultOvertimeMultiplierBps: Int
    public let defaultAccountID: UUID?
    public let sortOrder: Int

    public init(
        id: UUID,
        name: String,
        payMode: WorkPayMode,
        currencyCode: String = "CNY",
        monthlySalaryMinor: Int64? = nil,
        standardMonthlyMinutes: Int = 10_440,
        hourlyRateMinor: Int64? = nil,
        defaultRegularMinutes: Int = 480,
        defaultOvertimeMultiplierBps: Int = 0,
        defaultAccountID: UUID? = nil,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.payMode = payMode
        self.currencyCode = currencyCode
        self.monthlySalaryMinor = monthlySalaryMinor
        self.standardMonthlyMinutes = standardMonthlyMinutes
        self.hourlyRateMinor = hourlyRateMinor
        self.defaultRegularMinutes = defaultRegularMinutes
        self.defaultOvertimeMultiplierBps = defaultOvertimeMultiplierBps
        self.defaultAccountID = defaultAccountID
        self.sortOrder = sortOrder
    }
}

public struct UpsertWorkLogInput: Sendable, Equatable {
    public let profileID: UUID
    public let workDate: String
    public let isRestDay: Bool
    public let regularMinutes: Int
    public let overtimeMinutes: Int
    public let overtimeMultiplierBps: Int?
    public let note: String?

    public init(
        profileID: UUID,
        workDate: String,
        isRestDay: Bool = false,
        regularMinutes: Int = 0,
        overtimeMinutes: Int = 0,
        overtimeMultiplierBps: Int? = nil,
        note: String? = nil
    ) {
        self.profileID = profileID
        self.workDate = workDate
        self.isRestDay = isRestDay
        self.regularMinutes = regularMinutes
        self.overtimeMinutes = overtimeMinutes
        self.overtimeMultiplierBps = overtimeMultiplierBps
        self.note = note
    }
}

public struct SettleWorkLogsInput: Sendable, Equatable {
    public let profileID: UUID
    public let logIDs: [UUID]
    public let accountID: UUID
    public let categoryID: UUID?
    public let defaultToSalaryCategory: Bool
    public let occurredAtMs: Int64
    public let actorID: UUID

    public init(
        profileID: UUID,
        logIDs: [UUID],
        accountID: UUID,
        categoryID: UUID? = nil,
        defaultToSalaryCategory: Bool = true,
        occurredAtMs: Int64,
        actorID: UUID
    ) {
        self.profileID = profileID
        self.logIDs = logIDs
        self.accountID = accountID
        self.categoryID = categoryID
        self.defaultToSalaryCategory = defaultToSalaryCategory
        self.occurredAtMs = occurredAtMs
        self.actorID = actorID
    }
}

public struct MonthlyWorkSummary: Sendable, Equatable {
    public let year: Int
    public let month: Int
    public let yearMonth: String
    public let profile: WorkProfile
    public let totalRegularMinutes: Int
    public let totalOvertimeMinutes: Int
    public let totalLoggedMinutes: Int
    public let loggedDayCount: Int
    public let restDayCount: Int
    public let standardHourlyRateMinor: Int64
    public let actualHourlyByProfileMinor: Int64?
    public let actualHourlyByNetPayMinor: Int64?
    public let matchedNetPayMinor: Int64?
    public let totalOvertimeEarnedMinor: Int64
    public let totalEarnedMinor: Int64
    public let unsettledEarnedMinor: Int64
    public let settledEarnedMinor: Int64

    public init(
        year: Int,
        month: Int,
        yearMonth: String,
        profile: WorkProfile,
        totalRegularMinutes: Int,
        totalOvertimeMinutes: Int,
        totalLoggedMinutes: Int,
        loggedDayCount: Int,
        restDayCount: Int,
        standardHourlyRateMinor: Int64,
        actualHourlyByProfileMinor: Int64?,
        actualHourlyByNetPayMinor: Int64?,
        matchedNetPayMinor: Int64?,
        totalOvertimeEarnedMinor: Int64,
        totalEarnedMinor: Int64,
        unsettledEarnedMinor: Int64,
        settledEarnedMinor: Int64
    ) {
        self.year = year
        self.month = month
        self.yearMonth = yearMonth
        self.profile = profile
        self.totalRegularMinutes = totalRegularMinutes
        self.totalOvertimeMinutes = totalOvertimeMinutes
        self.totalLoggedMinutes = totalLoggedMinutes
        self.loggedDayCount = loggedDayCount
        self.restDayCount = restDayCount
        self.standardHourlyRateMinor = standardHourlyRateMinor
        self.actualHourlyByProfileMinor = actualHourlyByProfileMinor
        self.actualHourlyByNetPayMinor = actualHourlyByNetPayMinor
        self.matchedNetPayMinor = matchedNetPayMinor
        self.totalOvertimeEarnedMinor = totalOvertimeEarnedMinor
        self.totalEarnedMinor = totalEarnedMinor
        self.unsettledEarnedMinor = unsettledEarnedMinor
        self.settledEarnedMinor = settledEarnedMinor
    }
}

public enum WorkLogRepositoryError: Error, Sendable, Equatable {
    case ledgerNotFound(UUID)
    case nonPersonalLedgerNotAllowed(UUID)
    case profileNotFound(UUID)
    case workLogNotFound(UUID)
    case accountNotFound(UUID)
    case archivedAccountNotAllowed(UUID)
    case receivableAccountNotAllowed(UUID)
    case crossLedgerReference(expectedLedgerID: UUID, entityID: UUID)
    case currencyMismatch(expected: String, actual: String)
    case invalidName
    case invalidCurrencyCode(String)
    case invalidAmount
    case invalidDuration
    case invalidOvertimeMultiplier(Int)
    case invalidWorkDate(String)
    case invalidYearMonth(year: Int, month: Int)
    case cannotChangePayModeWithLogs(UUID)
    case cannotChangeCurrencyWithLogs(UUID)
    case workLogAlreadySettled(UUID)
    case settlementRequiresHourlyProfile(UUID)
    case emptySettlementLogs
    case duplicateSettlementLog(UUID)
    case invalidSettlementLog(UUID)
    case amountOverflow
}
