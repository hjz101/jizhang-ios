import Foundation
import GRDB

public enum AccountType: String, Codable, Sendable, CaseIterable {
    case cash
    case debitCard = "debit_card"
    case digitalWallet = "digital_wallet"
    case creditCard = "credit_card"
    case housingFund = "housing_fund"
    case receivable
    case investmentManual = "investment_manual"
}

public enum RepaymentRuleType: String, Codable, Sendable, CaseIterable {
    case fixedDay = "fixed_day"
    case daysAfterStatement = "days_after_statement"
}

public struct Account: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "accounts"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var name: String
    public var type: AccountType
    public var currencyCode: String
    public var initialBalanceMinor: Int64
    public var includeInNetWorth: Bool
    public var creditLimitMinor: Int64?
    public var statementDay: Int?
    public var repaymentRuleType: RepaymentRuleType?
    public var repaymentDayValue: Int?
    public var icon: String
    public var colorToken: String?
    public var isSystem: Bool
    public var isArchived: Bool
    public var sortOrder: Int
    public var createdBy: UUID
    public var updatedBy: UUID
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var syncVersion: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        name: String,
        type: AccountType,
        currencyCode: String = "CNY",
        initialBalanceMinor: Int64 = 0,
        includeInNetWorth: Bool = true,
        creditLimitMinor: Int64? = nil,
        statementDay: Int? = nil,
        repaymentRuleType: RepaymentRuleType? = nil,
        repaymentDayValue: Int? = nil,
        icon: String = "creditcard",
        colorToken: String? = nil,
        isSystem: Bool = false,
        isArchived: Bool = false,
        sortOrder: Int = 0,
        createdBy: UUID,
        updatedBy: UUID,
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64? = nil,
        syncVersion: Int64 = 0
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.name = name
        self.type = type
        self.currencyCode = currencyCode
        self.initialBalanceMinor = initialBalanceMinor
        self.includeInNetWorth = includeInNetWorth
        self.creditLimitMinor = creditLimitMinor
        self.statementDay = statementDay
        self.repaymentRuleType = repaymentRuleType
        self.repaymentDayValue = repaymentDayValue
        self.icon = icon
        self.colorToken = colorToken
        self.isSystem = isSystem
        self.isArchived = isArchived
        self.sortOrder = sortOrder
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
        case name
        case type = "account_type"
        case currencyCode = "currency_code"
        case initialBalanceMinor = "initial_balance_minor"
        case includeInNetWorth = "include_in_net_worth"
        case creditLimitMinor = "credit_limit_minor"
        case statementDay = "statement_day"
        case repaymentRuleType = "repayment_rule_type"
        case repaymentDayValue = "repayment_day_value"
        case icon
        case colorToken = "color_token"
        case isSystem = "is_system"
        case isArchived = "is_archived"
        case sortOrder = "sort_order"
        case createdBy = "created_by"
        case updatedBy = "updated_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case syncVersion = "sync_version"
    }
}

public struct CreateAccountInput: Sendable, Equatable {
    public let ledgerID: UUID
    public let name: String
    public let type: AccountType
    public let currencyCode: String
    public let initialBalanceMinor: Int64
    public let includeInNetWorth: Bool
    public let creditLimitMinor: Int64?
    public let statementDay: Int?
    public let repaymentRuleType: RepaymentRuleType?
    public let repaymentDayValue: Int?
    public let icon: String
    public let colorToken: String?
    public let sortOrder: Int
    public let actorID: UUID

    public init(
        ledgerID: UUID,
        name: String,
        type: AccountType,
        currencyCode: String = "CNY",
        initialBalanceMinor: Int64 = 0,
        includeInNetWorth: Bool = true,
        creditLimitMinor: Int64? = nil,
        statementDay: Int? = nil,
        repaymentRuleType: RepaymentRuleType? = nil,
        repaymentDayValue: Int? = nil,
        icon: String = "creditcard",
        colorToken: String? = nil,
        sortOrder: Int = 0,
        actorID: UUID
    ) {
        self.ledgerID = ledgerID
        self.name = name
        self.type = type
        self.currencyCode = currencyCode
        self.initialBalanceMinor = initialBalanceMinor
        self.includeInNetWorth = includeInNetWorth
        self.creditLimitMinor = creditLimitMinor
        self.statementDay = statementDay
        self.repaymentRuleType = repaymentRuleType
        self.repaymentDayValue = repaymentDayValue
        self.icon = icon
        self.colorToken = colorToken
        self.sortOrder = sortOrder
        self.actorID = actorID
    }
}

public struct UpdateAccountInput: Sendable, Equatable {
    public let accountID: UUID
    public let name: String
    public let icon: String
    public let colorToken: String?
    public let includeInNetWorth: Bool
    public let creditLimitMinor: Int64?
    public let statementDay: Int?
    public let repaymentRuleType: RepaymentRuleType?
    public let repaymentDayValue: Int?
    public let actorID: UUID

    public init(
        accountID: UUID,
        name: String,
        icon: String,
        colorToken: String? = nil,
        includeInNetWorth: Bool = true,
        creditLimitMinor: Int64? = nil,
        statementDay: Int? = nil,
        repaymentRuleType: RepaymentRuleType? = nil,
        repaymentDayValue: Int? = nil,
        actorID: UUID
    ) {
        self.accountID = accountID
        self.name = name
        self.icon = icon
        self.colorToken = colorToken
        self.includeInNetWorth = includeInNetWorth
        self.creditLimitMinor = creditLimitMinor
        self.statementDay = statementDay
        self.repaymentRuleType = repaymentRuleType
        self.repaymentDayValue = repaymentDayValue
        self.actorID = actorID
    }
}

public struct AccountBalanceSnapshot: Sendable, Equatable, Identifiable {
    public var id: UUID { account.id }
    public let account: Account
    public let balanceMinor: Int64

    public init(account: Account, balanceMinor: Int64) {
        self.account = account
        self.balanceMinor = balanceMinor
    }
}

public struct NetWorthSummary: Sendable, Equatable {
    public let totalAssetsMinor: Int64
    public let totalLiabilitiesMinor: Int64
    public let netWorthMinor: Int64
    public let pendingReceivableMinor: Int64

    public init(
        totalAssetsMinor: Int64,
        totalLiabilitiesMinor: Int64,
        netWorthMinor: Int64,
        pendingReceivableMinor: Int64
    ) {
        self.totalAssetsMinor = totalAssetsMinor
        self.totalLiabilitiesMinor = totalLiabilitiesMinor
        self.netWorthMinor = netWorthMinor
        self.pendingReceivableMinor = pendingReceivableMinor
    }
}
