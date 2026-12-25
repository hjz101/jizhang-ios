import Foundation
import GRDB

public enum RecurringFrequency: String, Codable, Sendable, CaseIterable {
    case daily
    case weekly
    case monthly
    case yearly
}

public enum RecurringRuleKind: String, Codable, Sendable, CaseIterable {
    case expense
    case income
    case transfer
    case salaryCredit = "salary_credit"
}

public struct RecurringRule: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "recurring_rules"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var title: String
    public var kind: RecurringRuleKind
    public var frequency: RecurringFrequency
    public var intervalCount: Int
    public var nextDueAt: Int64
    public var anchorDay: Int?
    public var amountMinor: Int64
    public var currencyCode: String
    public var accountID: UUID
    public var counterpartyAccountID: UUID?
    public var categoryID: UUID?
    public var autoPost: Bool
    public var isActive: Bool
    public var note: String?
    public var createdBy: UUID
    public var updatedBy: UUID
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var syncVersion: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        title: String,
        kind: RecurringRuleKind,
        frequency: RecurringFrequency,
        intervalCount: Int = 1,
        nextDueAt: Int64,
        anchorDay: Int? = nil,
        amountMinor: Int64,
        currencyCode: String = "CNY",
        accountID: UUID,
        counterpartyAccountID: UUID? = nil,
        categoryID: UUID? = nil,
        autoPost: Bool = false,
        isActive: Bool = true,
        note: String? = nil,
        createdBy: UUID,
        updatedBy: UUID,
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64? = nil,
        syncVersion: Int64 = 0
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.title = title
        self.kind = kind
        self.frequency = frequency
        self.intervalCount = intervalCount
        self.nextDueAt = nextDueAt
        self.anchorDay = anchorDay
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.accountID = accountID
        self.counterpartyAccountID = counterpartyAccountID
        self.categoryID = categoryID
        self.autoPost = autoPost
        self.isActive = isActive
        self.note = note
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
        case title
        case kind
        case frequency
        case intervalCount = "interval_count"
        case nextDueAt = "next_due_at"
        case anchorDay = "anchor_day"
        case amountMinor = "amount_minor"
        case currencyCode = "currency_code"
        case accountID = "account_id"
        case counterpartyAccountID = "counterparty_account_id"
        case categoryID = "category_id"
        case autoPost = "auto_post"
        case isActive = "is_active"
        case note
        case createdBy = "created_by"
        case updatedBy = "updated_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case syncVersion = "sync_version"
    }
}

public struct CreateRecurringRuleInput: Sendable, Equatable {
    public let ledgerID: UUID
    public let title: String
    public let kind: RecurringRuleKind
    public let frequency: RecurringFrequency
    public let intervalCount: Int
    public let nextDueAt: Int64
    public let amountMinor: Int64
    public let accountID: UUID
    public let counterpartyAccountID: UUID?
    public let categoryID: UUID?
    public let autoPost: Bool
    public let isActive: Bool
    public let note: String?
    public let actorID: UUID

    public init(
        ledgerID: UUID,
        title: String,
        kind: RecurringRuleKind,
        frequency: RecurringFrequency,
        intervalCount: Int = 1,
        nextDueAt: Int64,
        amountMinor: Int64,
        accountID: UUID,
        counterpartyAccountID: UUID? = nil,
        categoryID: UUID? = nil,
        autoPost: Bool = false,
        isActive: Bool = true,
        note: String? = nil,
        actorID: UUID
    ) {
        self.ledgerID = ledgerID
        self.title = title
        self.kind = kind
        self.frequency = frequency
        self.intervalCount = intervalCount
        self.nextDueAt = nextDueAt
        self.amountMinor = amountMinor
        self.accountID = accountID
        self.counterpartyAccountID = counterpartyAccountID
        self.categoryID = categoryID
        self.autoPost = autoPost
        self.isActive = isActive
        self.note = note
        self.actorID = actorID
    }
}

public struct UpdateRecurringRuleInput: Sendable, Equatable {
    public let id: UUID
    public let title: String
    public let kind: RecurringRuleKind
    public let frequency: RecurringFrequency
    public let intervalCount: Int
    public let nextDueAt: Int64
    public let amountMinor: Int64
    public let accountID: UUID
    public let counterpartyAccountID: UUID?
    public let categoryID: UUID?
    public let autoPost: Bool
    public let isActive: Bool
    public let note: String?
    public let actorID: UUID

    public init(
        id: UUID,
        title: String,
        kind: RecurringRuleKind,
        frequency: RecurringFrequency,
        intervalCount: Int = 1,
        nextDueAt: Int64,
        amountMinor: Int64,
        accountID: UUID,
        counterpartyAccountID: UUID? = nil,
        categoryID: UUID? = nil,
        autoPost: Bool = false,
        isActive: Bool = true,
        note: String? = nil,
        actorID: UUID
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.frequency = frequency
        self.intervalCount = intervalCount
        self.nextDueAt = nextDueAt
        self.amountMinor = amountMinor
        self.accountID = accountID
        self.counterpartyAccountID = counterpartyAccountID
        self.categoryID = categoryID
        self.autoPost = autoPost
        self.isActive = isActive
        self.note = note
        self.actorID = actorID
    }
}

public struct UpcomingRecurringBill: Sendable, Equatable, Identifiable {
    public var id: UUID { rule.id }
    public let rule: RecurringRule
    public let daysUntilDue: Int
    public let isOverdue: Bool

    public init(rule: RecurringRule, daysUntilDue: Int, isOverdue: Bool) {
        self.rule = rule
        self.daysUntilDue = daysUntilDue
        self.isOverdue = isOverdue
    }
}

public struct DetectedSubscriptionCandidate: Sendable, Equatable, Identifiable {
    public var id: String { "\(normalizedKey)|\(currencyCode)" }
    public let merchantDisplay: String
    public let normalizedKey: String
    public let currencyCode: String
    public let suggestedFrequency: RecurringFrequency
    public let medianAmountMinor: Int64
    public let occurrenceCount: Int
    public let lastOccurredAt: Int64
    public let estimatedNextDueAt: Int64
    public let suggestedAccountID: UUID
    public let suggestedCategoryID: UUID?

    public init(
        merchantDisplay: String,
        normalizedKey: String,
        currencyCode: String = "CNY",
        suggestedFrequency: RecurringFrequency,
        medianAmountMinor: Int64,
        occurrenceCount: Int,
        lastOccurredAt: Int64,
        estimatedNextDueAt: Int64,
        suggestedAccountID: UUID,
        suggestedCategoryID: UUID?
    ) {
        self.merchantDisplay = merchantDisplay
        self.normalizedKey = normalizedKey
        self.currencyCode = currencyCode
        self.suggestedFrequency = suggestedFrequency
        self.medianAmountMinor = medianAmountMinor
        self.occurrenceCount = occurrenceCount
        self.lastOccurredAt = lastOccurredAt
        self.estimatedNextDueAt = estimatedNextDueAt
        self.suggestedAccountID = suggestedAccountID
        self.suggestedCategoryID = suggestedCategoryID
    }
}

public enum RecurringRepositoryError: Error, Sendable, Equatable {
    case invalidTitle
    case invalidAmount
    case invalidIntervalCount
    case ledgerNotFound(UUID)
    case ruleNotFound(UUID)
    case ruleInactive(UUID)
    case accountNotFound(UUID)
    case accountArchived(UUID)
    case receivableAccountNotAllowed(accountID: UUID)
    case categoryNotFound(UUID)
    case categoryDirectionMismatch(categoryID: UUID, expected: CategoryDirection)
    case crossLedgerReference(expectedLedgerID: UUID, entityID: UUID)
    case transferRequiresDistinctCounterparty
    case unexpectedCounterpartyAccount
    case unexpectedCategoryForTransfer
    case unsupportedAutoPostKind(RecurringRuleKind)
    case invalidCalendarCalculation
}

public struct AutoPostBatchResult: Sendable, Equatable {
    public let postedCount: Int
    public let totalPostedMinor: Int64
    public let postedTitles: [String]

    public init(postedCount: Int, totalPostedMinor: Int64, postedTitles: [String]) {
        self.postedCount = postedCount
        self.totalPostedMinor = totalPostedMinor
        self.postedTitles = postedTitles
    }
}

public struct SubscriptionRadarSummary: Sendable, Equatable {
    public let activeExpenseRuleCount: Int
    public let monthlyEquivalentMinor: Int64
    public let annualizedMinor: Int64
    public let annualizedWorkDays: Decimal?
    public let renewingWithin7DaysCount: Int

    public init(
        activeExpenseRuleCount: Int,
        monthlyEquivalentMinor: Int64,
        annualizedMinor: Int64,
        annualizedWorkDays: Decimal?,
        renewingWithin7DaysCount: Int
    ) {
        self.activeExpenseRuleCount = activeExpenseRuleCount
        self.monthlyEquivalentMinor = monthlyEquivalentMinor
        self.annualizedMinor = annualizedMinor
        self.annualizedWorkDays = annualizedWorkDays
        self.renewingWithin7DaysCount = renewingWithin7DaysCount
    }
}
