import Foundation
import GRDB

public struct SalaryProfile: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "salary_profiles"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var paydayDay: Int
    public var salaryAccountID: UUID
    public var housingFundAccountID: UUID?
    public var baseSalaryMinor: Int64
    public var fixedAllowanceMinor: Int64
    public var pensionPersonalMinor: Int64
    public var medicalPersonalMinor: Int64
    public var unemploymentPersonalMinor: Int64
    public var otherSocialSecurityMinor: Int64
    public var housingFundPersonalMinor: Int64
    public var housingFundCompanyMinor: Int64
    public var estimatedTaxMinor: Int64
    public var isActive: Bool
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        paydayDay: Int,
        salaryAccountID: UUID,
        housingFundAccountID: UUID? = nil,
        baseSalaryMinor: Int64 = 0,
        fixedAllowanceMinor: Int64 = 0,
        pensionPersonalMinor: Int64 = 0,
        medicalPersonalMinor: Int64 = 0,
        unemploymentPersonalMinor: Int64 = 0,
        otherSocialSecurityMinor: Int64 = 0,
        housingFundPersonalMinor: Int64 = 0,
        housingFundCompanyMinor: Int64 = 0,
        estimatedTaxMinor: Int64 = 0,
        isActive: Bool = true,
        createdAt: Int64 = 0,
        updatedAt: Int64 = 0,
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.paydayDay = paydayDay
        self.salaryAccountID = salaryAccountID
        self.housingFundAccountID = housingFundAccountID
        self.baseSalaryMinor = baseSalaryMinor
        self.fixedAllowanceMinor = fixedAllowanceMinor
        self.pensionPersonalMinor = pensionPersonalMinor
        self.medicalPersonalMinor = medicalPersonalMinor
        self.unemploymentPersonalMinor = unemploymentPersonalMinor
        self.otherSocialSecurityMinor = otherSocialSecurityMinor
        self.housingFundPersonalMinor = housingFundPersonalMinor
        self.housingFundCompanyMinor = housingFundCompanyMinor
        self.estimatedTaxMinor = estimatedTaxMinor
        self.isActive = isActive
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case paydayDay = "payday_day"
        case salaryAccountID = "salary_account_id"
        case housingFundAccountID = "housing_fund_account_id"
        case baseSalaryMinor = "base_salary_minor"
        case fixedAllowanceMinor = "fixed_allowance_minor"
        case pensionPersonalMinor = "pension_personal_minor"
        case medicalPersonalMinor = "medical_personal_minor"
        case unemploymentPersonalMinor = "unemployment_personal_minor"
        case otherSocialSecurityMinor = "other_social_security_minor"
        case housingFundPersonalMinor = "housing_fund_personal_minor"
        case housingFundCompanyMinor = "housing_fund_company_minor"
        case estimatedTaxMinor = "estimated_tax_minor"
        case isActive = "is_active"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}

public struct SalaryRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "salary_records"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var profileID: UUID?
    public var yearMonth: String
    public var payDateMs: Int64
    public var salaryAccountID: UUID
    public var housingFundAccountID: UUID?
    public var baseSalaryMinor: Int64
    public var bonusMinor: Int64
    public var allowanceMinor: Int64
    public var grossMinor: Int64
    public var taxMinor: Int64
    public var socialSecurityMinor: Int64
    public var socialSecurityJSON: String?
    public var housingFundPersonalMinor: Int64
    public var housingFundCompanyMinor: Int64
    public var otherDeductionMinor: Int64
    public var netPayMinor: Int64
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        profileID: UUID? = nil,
        yearMonth: String,
        payDateMs: Int64,
        salaryAccountID: UUID,
        housingFundAccountID: UUID? = nil,
        baseSalaryMinor: Int64 = 0,
        bonusMinor: Int64 = 0,
        allowanceMinor: Int64 = 0,
        grossMinor: Int64,
        taxMinor: Int64 = 0,
        socialSecurityMinor: Int64 = 0,
        socialSecurityJSON: String? = nil,
        housingFundPersonalMinor: Int64 = 0,
        housingFundCompanyMinor: Int64 = 0,
        otherDeductionMinor: Int64 = 0,
        netPayMinor: Int64,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.profileID = profileID
        self.yearMonth = yearMonth
        self.payDateMs = payDateMs
        self.salaryAccountID = salaryAccountID
        self.housingFundAccountID = housingFundAccountID
        self.baseSalaryMinor = baseSalaryMinor
        self.bonusMinor = bonusMinor
        self.allowanceMinor = allowanceMinor
        self.grossMinor = grossMinor
        self.taxMinor = taxMinor
        self.socialSecurityMinor = socialSecurityMinor
        self.socialSecurityJSON = socialSecurityJSON
        self.housingFundPersonalMinor = housingFundPersonalMinor
        self.housingFundCompanyMinor = housingFundCompanyMinor
        self.otherDeductionMinor = otherDeductionMinor
        self.netPayMinor = netPayMinor
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case profileID = "profile_id"
        case yearMonth = "year_month"
        case payDateMs = "pay_date_ms"
        case salaryAccountID = "salary_account_id"
        case housingFundAccountID = "housing_fund_account_id"
        case baseSalaryMinor = "base_salary_minor"
        case bonusMinor = "bonus_minor"
        case allowanceMinor = "allowance_minor"
        case grossMinor = "gross_minor"
        case taxMinor = "tax_minor"
        case socialSecurityMinor = "social_security_minor"
        case socialSecurityJSON = "social_security_json"
        case housingFundPersonalMinor = "housing_fund_personal_minor"
        case housingFundCompanyMinor = "housing_fund_company_minor"
        case otherDeductionMinor = "other_deduction_minor"
        case netPayMinor = "net_pay_minor"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}

public struct RecordSalarySlipInput: Sendable, Equatable {
    public let ledgerID: UUID
    public let profileID: UUID?
    public let yearMonth: String
    public let payDateMs: Int64
    public let salaryAccountID: UUID
    public let housingFundAccountID: UUID?
    public let baseSalaryMinor: Int64
    public let bonusMinor: Int64
    public let allowanceMinor: Int64
    public let taxMinor: Int64
    public let socialSecurityMinor: Int64
    public let socialSecurityJSON: String?
    public let housingFundPersonalMinor: Int64
    public let housingFundCompanyMinor: Int64
    public let otherDeductionMinor: Int64
    public let note: String?
    public let actorID: UUID

    public init(
        ledgerID: UUID,
        profileID: UUID? = nil,
        yearMonth: String,
        payDateMs: Int64,
        salaryAccountID: UUID,
        housingFundAccountID: UUID? = nil,
        baseSalaryMinor: Int64,
        bonusMinor: Int64 = 0,
        allowanceMinor: Int64 = 0,
        taxMinor: Int64 = 0,
        socialSecurityMinor: Int64 = 0,
        socialSecurityJSON: String? = nil,
        housingFundPersonalMinor: Int64 = 0,
        housingFundCompanyMinor: Int64 = 0,
        otherDeductionMinor: Int64 = 0,
        note: String? = nil,
        actorID: UUID
    ) {
        self.ledgerID = ledgerID
        self.profileID = profileID
        self.yearMonth = yearMonth
        self.payDateMs = payDateMs
        self.salaryAccountID = salaryAccountID
        self.housingFundAccountID = housingFundAccountID
        self.baseSalaryMinor = baseSalaryMinor
        self.bonusMinor = bonusMinor
        self.allowanceMinor = allowanceMinor
        self.taxMinor = taxMinor
        self.socialSecurityMinor = socialSecurityMinor
        self.socialSecurityJSON = socialSecurityJSON
        self.housingFundPersonalMinor = housingFundPersonalMinor
        self.housingFundCompanyMinor = housingFundCompanyMinor
        self.otherDeductionMinor = otherDeductionMinor
        self.note = note
        self.actorID = actorID
    }
}

public struct SalarySlipResult: Sendable, Equatable {
    public let record: SalaryRecord
    public let netPayTransaction: Transaction?
    public let housingFundTransaction: Transaction?

    public init(
        record: SalaryRecord,
        netPayTransaction: Transaction?,
        housingFundTransaction: Transaction?
    ) {
        self.record = record
        self.netPayTransaction = netPayTransaction
        self.housingFundTransaction = housingFundTransaction
    }
}

public struct AnnualCompensationSummary: Sendable, Equatable {
    public let year: Int
    public let recordCount: Int
    public let totalBaseSalaryMinor: Int64
    public let totalBonusMinor: Int64
    public let totalAllowanceMinor: Int64
    public let totalGrossMinor: Int64
    public let totalTaxMinor: Int64
    public let totalSocialSecurityMinor: Int64
    public let totalHousingFundPersonalMinor: Int64
    public let totalHousingFundCompanyMinor: Int64
    public let totalHousingFundMinor: Int64
    public let totalOtherDeductionMinor: Int64
    public let totalNetPayMinor: Int64
    /// Pre-tax gross compensation plus employer housing fund contribution.
    public let totalPackageMinor: Int64

    public init(
        year: Int,
        recordCount: Int = 0,
        totalBaseSalaryMinor: Int64 = 0,
        totalBonusMinor: Int64 = 0,
        totalAllowanceMinor: Int64 = 0,
        totalGrossMinor: Int64 = 0,
        totalTaxMinor: Int64 = 0,
        totalSocialSecurityMinor: Int64 = 0,
        totalHousingFundPersonalMinor: Int64 = 0,
        totalHousingFundCompanyMinor: Int64 = 0,
        totalHousingFundMinor: Int64 = 0,
        totalOtherDeductionMinor: Int64 = 0,
        totalNetPayMinor: Int64 = 0,
        totalPackageMinor: Int64 = 0
    ) {
        self.year = year
        self.recordCount = recordCount
        self.totalBaseSalaryMinor = totalBaseSalaryMinor
        self.totalBonusMinor = totalBonusMinor
        self.totalAllowanceMinor = totalAllowanceMinor
        self.totalGrossMinor = totalGrossMinor
        self.totalTaxMinor = totalTaxMinor
        self.totalSocialSecurityMinor = totalSocialSecurityMinor
        self.totalHousingFundPersonalMinor = totalHousingFundPersonalMinor
        self.totalHousingFundCompanyMinor = totalHousingFundCompanyMinor
        self.totalHousingFundMinor = totalHousingFundMinor
        self.totalOtherDeductionMinor = totalOtherDeductionMinor
        self.totalNetPayMinor = totalNetPayMinor
        self.totalPackageMinor = totalPackageMinor
    }
}

public enum SalaryRepositoryError: Error, Sendable, Equatable {
    case ledgerNotFound(UUID)
    case nonPersonalLedgerNotAllowed(UUID)
    case accountNotFound(UUID)
    case receivableAccountNotAllowed(UUID)
    case profileNotFound(UUID)
    case salaryRecordNotFound(UUID)
    case crossLedgerReference(expectedLedgerID: UUID, entityID: UUID)
    case invalidPaydayDay(Int)
    case invalidYearMonth(String)
    case invalidAmount
    case amountOverflow
    case negativeNetPay(Int64)
    case duplicateSalaryRecordForMonth(ledgerID: UUID, yearMonth: String)
}
