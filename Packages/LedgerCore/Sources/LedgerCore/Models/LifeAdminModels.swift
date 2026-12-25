import Foundation
import GRDB

// MARK: - 1. Insurance Vault Models

public enum InsuranceCoverageType: String, Codable, Sendable, CaseIterable {
    case medical
    case criticalIllness = "critical_illness"
    case accident
    case life
    case auto
    case property
    case pet

    public var displayName: String {
        switch self {
        case .medical: "百万医疗"
        case .criticalIllness: "重疾险"
        case .accident: "意外险"
        case .life: "定期寿险"
        case .auto: "车险"
        case .property: "家财险"
        case .pet: "宠物险"
        }
    }

    public var shortLabel: String {
        switch self {
        case .medical: "医疗"
        case .criticalIllness: "重疾"
        case .accident: "意外"
        case .life: "寿险"
        case .auto: "车险"
        case .property: "家财"
        case .pet: "宠物"
        }
    }
}

public struct InsurancePolicy: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "insurance_policies"
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy { .uppercaseString }

    public var id: UUID
    public var ledgerID: UUID
    public var policyName: String
    public var insurer: String
    public var insuredPerson: String
    public var coverageType: InsuranceCoverageType
    public var annualPremiumMinor: Int64
    public var coverageAmountMinor: Int64
    public var deductibleMinor: Int64
    public var policyNumber: String?
    public var claimPhone: String?
    public var renewalDateMs: Int64
    public var isActive: Bool
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        policyName: String,
        insurer: String,
        insuredPerson: String = "本人",
        coverageType: InsuranceCoverageType,
        annualPremiumMinor: Int64,
        coverageAmountMinor: Int64,
        deductibleMinor: Int64 = 0,
        policyNumber: String? = nil,
        claimPhone: String? = nil,
        renewalDateMs: Int64,
        isActive: Bool = true,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.policyName = policyName
        self.insurer = insurer
        self.insuredPerson = insuredPerson
        self.coverageType = coverageType
        self.annualPremiumMinor = max(0, annualPremiumMinor)
        self.coverageAmountMinor = max(0, coverageAmountMinor)
        self.deductibleMinor = max(0, deductibleMinor)
        self.policyNumber = policyNumber
        self.claimPhone = claimPhone
        self.renewalDateMs = renewalDateMs
        self.isActive = isActive
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case policyName = "policy_name"
        case insurer
        case insuredPerson = "insured_person"
        case coverageType = "coverage_type"
        case annualPremiumMinor = "annual_premium_minor"
        case coverageAmountMinor = "coverage_amount_minor"
        case deductibleMinor = "deductible_minor"
        case policyNumber = "policy_number"
        case claimPhone = "claim_phone"
        case renewalDateMs = "renewal_date_ms"
        case isActive = "is_active"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct MemberCoverageMatrixRow: Sendable, Equatable, Identifiable {
    public var id: String { insuredPerson }
    public let insuredPerson: String
    public let coveredTypes: Set<InsuranceCoverageType>
    public let totalAnnualPremiumMinor: Int64
    public let totalCoverageMinor: Int64
    public let missingCorePillars: [InsuranceCoverageType]

    public init(
        insuredPerson: String,
        coveredTypes: Set<InsuranceCoverageType>,
        totalAnnualPremiumMinor: Int64,
        totalCoverageMinor: Int64,
        missingCorePillars: [InsuranceCoverageType]
    ) {
        self.insuredPerson = insuredPerson
        self.coveredTypes = coveredTypes
        self.totalAnnualPremiumMinor = totalAnnualPremiumMinor
        self.totalCoverageMinor = totalCoverageMinor
        self.missingCorePillars = missingCorePillars
    }
}

public struct InsuranceVaultOverview: Sendable, Equatable {
    public let policies: [InsurancePolicy]
    public let totalAnnualPremiumMinor: Int64
    public let totalCoverageMinor: Int64
    public let upcomingRenewals30d: [InsurancePolicy]
    public let memberMatrix: [MemberCoverageMatrixRow]

    public init(
        policies: [InsurancePolicy],
        totalAnnualPremiumMinor: Int64,
        totalCoverageMinor: Int64,
        upcomingRenewals30d: [InsurancePolicy],
        memberMatrix: [MemberCoverageMatrixRow]
    ) {
        self.policies = policies
        self.totalAnnualPremiumMinor = totalAnnualPremiumMinor
        self.totalCoverageMinor = totalCoverageMinor
        self.upcomingRenewals30d = upcomingRenewals30d
        self.memberMatrix = memberMatrix
    }
}

// MARK: - 2. Life Admin Vault Models (Memberships, Contracts, Documents)

public enum LifeAdminRecordKind: String, Codable, Sendable, CaseIterable {
    case membership
    case contract
    case document

    public var displayName: String {
        switch self {
        case .membership: "会员回本"
        case .contract: "租房 / 合约"
        case .document: "重要证件"
        }
    }

    public var systemImage: String {
        switch self {
        case .membership: "crown.fill"
        case .contract: "doc.text.fill"
        case .document: "person.text.rectangle.fill"
        }
    }
}

public struct LifeAdminRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "life_admin_records"
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy { .uppercaseString }

    public var id: UUID
    public var ledgerID: UUID
    public var title: String
    public var recordKind: LifeAdminRecordKind
    public var annualFeeMinor: Int64
    public var recoveredValueMinor: Int64
    public var usageCount: Int
    public var expiryDateMs: Int64
    public var autoRenew: Bool
    public var remindDaysBefore: Int
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        title: String,
        recordKind: LifeAdminRecordKind,
        annualFeeMinor: Int64 = 0,
        recoveredValueMinor: Int64 = 0,
        usageCount: Int = 0,
        expiryDateMs: Int64,
        autoRenew: Bool = false,
        remindDaysBefore: Int = 14,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.title = title
        self.recordKind = recordKind
        self.annualFeeMinor = max(0, annualFeeMinor)
        self.recoveredValueMinor = max(0, recoveredValueMinor)
        self.usageCount = max(0, usageCount)
        self.expiryDateMs = expiryDateMs
        self.autoRenew = autoRenew
        self.remindDaysBefore = max(0, remindDaysBefore)
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case title
        case recordKind = "record_kind"
        case annualFeeMinor = "annual_fee_minor"
        case recoveredValueMinor = "recovered_value_minor"
        case usageCount = "usage_count"
        case expiryDateMs = "expiry_date_ms"
        case autoRenew = "auto_renew"
        case remindDaysBefore = "remind_days_before"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct LifeAdminRecordMetrics: Sendable, Equatable, Identifiable {
    public var id: UUID { record.id }
    public let record: LifeAdminRecord
    public let daysUntilExpiry: Int
    public let roiPercent: Int
    public let roiVerdict: String

    public init(record: LifeAdminRecord, daysUntilExpiry: Int, roiPercent: Int, roiVerdict: String) {
        self.record = record
        self.daysUntilExpiry = daysUntilExpiry
        self.roiPercent = roiPercent
        self.roiVerdict = roiVerdict
    }
}

// MARK: - 3. Price Book & Pantry Models

public struct PriceBookItem: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "price_book_items"
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy { .uppercaseString }

    public var id: UUID
    public var ledgerID: UUID
    public var name: String
    public var category: String
    public var standardUnit: String
    public var stockRemainingCount: Int
    public var avgDaysPerPack: Int
    public var lastOpenedAtMs: Int64?
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        name: String,
        category: String = "日用",
        standardUnit: String = "kg",
        stockRemainingCount: Int = 1,
        avgDaysPerPack: Int = 30,
        lastOpenedAtMs: Int64? = nil,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.name = name
        self.category = category
        self.standardUnit = standardUnit
        self.stockRemainingCount = max(0, stockRemainingCount)
        self.avgDaysPerPack = max(1, avgDaysPerPack)
        self.lastOpenedAtMs = lastOpenedAtMs
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case name
        case category
        case standardUnit = "standard_unit"
        case stockRemainingCount = "stock_remaining_count"
        case avgDaysPerPack = "avg_days_per_pack"
        case lastOpenedAtMs = "last_opened_at_ms"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct PriceBookEntry: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "price_book_entries"
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy { .uppercaseString }

    public var id: UUID
    public var itemID: UUID
    public var ledgerID: UUID
    public var storeName: String
    public var paidMinor: Int64
    public var packQuantityMicros: Int64
    public var unitPriceMinor: Int64
    public var occurredAtMs: Int64
    public var note: String?
    public var createdAt: Int64

    public init(
        id: UUID = UUID(),
        itemID: UUID,
        ledgerID: UUID,
        storeName: String,
        paidMinor: Int64,
        packQuantityMicros: Int64,
        unitPriceMinor: Int64,
        occurredAtMs: Int64,
        note: String? = nil,
        createdAt: Int64
    ) {
        self.id = id
        self.itemID = itemID
        self.ledgerID = ledgerID
        self.storeName = storeName
        self.paidMinor = paidMinor
        self.packQuantityMicros = packQuantityMicros
        self.unitPriceMinor = unitPriceMinor
        self.occurredAtMs = occurredAtMs
        self.note = note
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case itemID = "item_id"
        case ledgerID = "ledger_id"
        case storeName = "store_name"
        case paidMinor = "paid_minor"
        case packQuantityMicros = "pack_quantity_micros"
        case unitPriceMinor = "unit_price_minor"
        case occurredAtMs = "occurred_at_ms"
        case note
        case createdAt = "created_at"
    }
}

public struct PriceBookItemSummary: Sendable, Equatable, Identifiable {
    public var id: UUID { item.id }
    public let item: PriceBookItem
    public let entries: [PriceBookEntry]
    public let historicalLowUnitMinor: Int64?
    public let historicalLowStore: String?
    public let latestUnitMinor: Int64?
    public let predictedDaysUntilOut: Int

    public init(
        item: PriceBookItem,
        entries: [PriceBookEntry],
        historicalLowUnitMinor: Int64?,
        historicalLowStore: String?,
        latestUnitMinor: Int64?,
        predictedDaysUntilOut: Int
    ) {
        self.item = item
        self.entries = entries
        self.historicalLowUnitMinor = historicalLowUnitMinor
        self.historicalLowStore = historicalLowStore
        self.latestUnitMinor = latestUnitMinor
        self.predictedDaysUntilOut = predictedDaysUntilOut
    }
}

// MARK: - 4. Mood Diary & Wrapped Story Models

public enum SpendMood: String, Codable, Sendable, CaseIterable {
    case happy
    case calm
    case celebrate
    case tired
    case anxious
    case down

    public var displayName: String {
        switch self {
        case .happy: "开心"
        case .calm: "平静"
        case .celebrate: "庆祝"
        case .tired: "疲惫"
        case .anxious: "焦虑"
        case .down: "低落"
        }
    }

    public var emoji: String {
        switch self {
        case .happy: "😄"
        case .calm: "😌"
        case .celebrate: "🎉"
        case .tired: "😮‍💨"
        case .anxious: "😰"
        case .down: "🌧️"
        }
    }

    public var isStressMood: Bool {
        self == .tired || self == .anxious || self == .down
    }
}

public struct SpendMoodDiary: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "spend_mood_diaries"
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy { .uppercaseString }

    public var id: UUID
    public var ledgerID: UUID
    public var diaryDate: String
    public var mood: SpendMood
    public var headline: String
    public var content: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        diaryDate: String,
        mood: SpendMood,
        headline: String,
        content: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.diaryDate = diaryDate
        self.mood = mood
        self.headline = headline
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case diaryDate = "diary_date"
        case mood
        case headline
        case content
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct MoodSpendCorrelation: Sendable, Equatable {
    public let stressDaysCount: Int
    public let stressAvgSpendMinor: Int64
    public let positiveDaysCount: Int
    public let positiveAvgSpendMinor: Int64
    public let insightMessage: String

    public init(
        stressDaysCount: Int,
        stressAvgSpendMinor: Int64,
        positiveDaysCount: Int,
        positiveAvgSpendMinor: Int64,
        insightMessage: String
    ) {
        self.stressDaysCount = stressDaysCount
        self.stressAvgSpendMinor = stressAvgSpendMinor
        self.positiveDaysCount = positiveDaysCount
        self.positiveAvgSpendMinor = positiveAvgSpendMinor
        self.insightMessage = insightMessage
    }
}

public struct WrappedStoryReport: Sendable, Equatable {
    public let year: Int
    public let totalExpenseMinor: Int64
    public let totalIncomeMinor: Int64
    public let netSavedMinor: Int64
    public let transactionCount: Int
    public let topCategoryName: String
    public let topCategoryMinor: Int64
    public let topMerchantName: String
    public let topMerchantCount: Int
    public let lateNightCount: Int
    public let avoidedWishlistMinor: Int64
    public let personaTitle: String
    public let personaSummary: String

    public init(
        year: Int,
        totalExpenseMinor: Int64,
        totalIncomeMinor: Int64,
        netSavedMinor: Int64,
        transactionCount: Int,
        topCategoryName: String,
        topCategoryMinor: Int64,
        topMerchantName: String,
        topMerchantCount: Int,
        lateNightCount: Int,
        avoidedWishlistMinor: Int64,
        personaTitle: String,
        personaSummary: String
    ) {
        self.year = year
        self.totalExpenseMinor = totalExpenseMinor
        self.totalIncomeMinor = totalIncomeMinor
        self.netSavedMinor = netSavedMinor
        self.transactionCount = transactionCount
        self.topCategoryName = topCategoryName
        self.topCategoryMinor = topCategoryMinor
        self.topMerchantName = topMerchantName
        self.topMerchantCount = topMerchantCount
        self.lateNightCount = lateNightCount
        self.avoidedWishlistMinor = avoidedWishlistMinor
        self.personaTitle = personaTitle
        self.personaSummary = personaSummary
    }
}
