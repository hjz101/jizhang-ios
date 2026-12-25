import Foundation
import GRDB

/// Scaling factor for 4-decimal fractional units & fund NAVs (1.0000 = 10_000).
public enum WealthScale {
    public static let microsPerUnit: Int64 = 10_000

    /// Parse a decimal string (e.g. "1.2345" or "100") into 10^-4 micros using exact Decimal math.
    public static func parseMicros(_ raw: String) -> Int64? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
        guard !cleaned.isEmpty, let dec = Decimal(string: cleaned), dec >= 0 else {
            return nil
        }
        var scaled = dec * Decimal(microsPerUnit)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    public static func formatMicros(_ micros: Int64, maxFractionDigits: Int = 4) -> String {
        let dec = Decimal(micros) / Decimal(microsPerUnit)
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = maxFractionDigits
        formatter.groupingSeparator = ""
        return formatter.string(from: NSDecimalNumber(decimal: dec)) ?? "0"
    }

    /// Compute exact market value in minor units (fen): (unitsMicros * priceMicros) / 10^6 rounded .plain.
    /// Because units are 10^-4 and price is 10^-4 CNY, product is 10^-8 CNY = 10^-6 fen.
    public static func valueMinor(unitsMicros: Int64, priceMicros: Int64) -> Int64 {
        guard unitsMicros > 0, priceMicros > 0 else { return 0 }
        let product = Decimal(unitsMicros) * Decimal(priceMicros)
        var fen = product / Decimal(1_000_000)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &fen, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }
}

public enum InvestmentAssetClass: String, Codable, Sendable, CaseIterable {
    case stock
    case etf
    case fund
    case gold
    case bond
    case deposit
    case other

    public var displayName: String {
        switch self {
        case .stock: "股票"
        case .etf: "ETF"
        case .fund: "基金"
        case .gold: "黄金"
        case .bond: "债券/理财"
        case .deposit: "定期存款"
        case .other: "其他资产"
        }
    }

    public var systemImage: String {
        switch self {
        case .stock: "chart.xyaxis.line"
        case .etf: "chart.bar.doc.horizontal.fill"
        case .fund: "chart.pie.fill"
        case .gold: "sparkles"
        case .bond: "doc.text.fill"
        case .deposit: "building.columns.fill"
        case .other: "briefcase.fill"
        }
    }
}

public enum InvestmentTradeType: String, Codable, Sendable, CaseIterable {
    case buy
    case sell
    case dividend
    case dca

    public var displayName: String {
        switch self {
        case .buy: "买入"
        case .sell: "卖出"
        case .dividend: "分红"
        case .dca: "定投"
        }
    }
}

public struct InvestmentHolding: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "investment_holdings"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var symbol: String
    public var name: String
    public var assetClass: InvestmentAssetClass
    public var currencyCode: String
    public var unitsMicros: Int64
    public var avgCostMicros: Int64
    public var latestPriceMicros: Int64
    public var realizedPnLMinor: Int64
    public var totalDividendsMinor: Int64
    public var note: String?
    public var isArchived: Bool
    public var priceUpdatedAt: Int64
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        symbol: String,
        name: String,
        assetClass: InvestmentAssetClass,
        currencyCode: String = "CNY",
        unitsMicros: Int64 = 0,
        avgCostMicros: Int64 = 0,
        latestPriceMicros: Int64 = 0,
        realizedPnLMinor: Int64 = 0,
        totalDividendsMinor: Int64 = 0,
        note: String? = nil,
        isArchived: Bool = false,
        priceUpdatedAt: Int64,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.symbol = symbol
        self.name = name
        self.assetClass = assetClass
        self.currencyCode = currencyCode
        self.unitsMicros = unitsMicros
        self.avgCostMicros = avgCostMicros
        self.latestPriceMicros = latestPriceMicros
        self.realizedPnLMinor = realizedPnLMinor
        self.totalDividendsMinor = totalDividendsMinor
        self.note = note
        self.isArchived = isArchived
        self.priceUpdatedAt = priceUpdatedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case symbol
        case name
        case assetClass = "asset_class"
        case currencyCode = "currency_code"
        case unitsMicros = "units_micros"
        case avgCostMicros = "avg_cost_micros"
        case latestPriceMicros = "latest_price_micros"
        case realizedPnLMinor = "realized_pnl_minor"
        case totalDividendsMinor = "total_dividends_minor"
        case note
        case isArchived = "is_archived"
        case priceUpdatedAt = "price_updated_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct InvestmentTrade: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "investment_trades"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var holdingID: UUID
    public var ledgerID: UUID
    public var tradeType: InvestmentTradeType
    public var unitsMicros: Int64
    public var priceMicros: Int64
    public var totalAmountMinor: Int64
    public var feeMinor: Int64
    public var occurredAt: Int64
    public var note: String?
    public var createdAt: Int64

    public init(
        id: UUID = UUID(),
        holdingID: UUID,
        ledgerID: UUID,
        tradeType: InvestmentTradeType,
        unitsMicros: Int64,
        priceMicros: Int64,
        totalAmountMinor: Int64,
        feeMinor: Int64 = 0,
        occurredAt: Int64,
        note: String? = nil,
        createdAt: Int64
    ) {
        self.id = id
        self.holdingID = holdingID
        self.ledgerID = ledgerID
        self.tradeType = tradeType
        self.unitsMicros = unitsMicros
        self.priceMicros = priceMicros
        self.totalAmountMinor = totalAmountMinor
        self.feeMinor = feeMinor
        self.occurredAt = occurredAt
        self.note = note
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case holdingID = "holding_id"
        case ledgerID = "ledger_id"
        case tradeType = "trade_type"
        case unitsMicros = "units_micros"
        case priceMicros = "price_micros"
        case totalAmountMinor = "total_amount_minor"
        case feeMinor = "fee_minor"
        case occurredAt = "occurred_at"
        case note
        case createdAt = "created_at"
    }
}

public struct HoldingValuation: Sendable, Equatable, Identifiable {
    public var id: UUID { holding.id }
    public let holding: InvestmentHolding
    public let costBasisMinor: Int64
    public let marketValueMinor: Int64
    public let unrealizedPnLMinor: Int64
    public let totalPnLMinor: Int64
    public let returnRatio: Decimal

    public init(
        holding: InvestmentHolding,
        costBasisMinor: Int64,
        marketValueMinor: Int64,
        unrealizedPnLMinor: Int64,
        totalPnLMinor: Int64,
        returnRatio: Decimal
    ) {
        self.holding = holding
        self.costBasisMinor = costBasisMinor
        self.marketValueMinor = marketValueMinor
        self.unrealizedPnLMinor = unrealizedPnLMinor
        self.totalPnLMinor = totalPnLMinor
        self.returnRatio = returnRatio
    }
}

public struct AssetAllocationSlice: Sendable, Equatable, Identifiable {
    public var id: String { label }
    public let label: String
    public let amountMinor: Int64
    public let shareRatio: Decimal

    public init(label: String, amountMinor: Int64, shareRatio: Decimal) {
        self.label = label
        self.amountMinor = amountMinor
        self.shareRatio = shareRatio
    }
}

public struct PortfolioSummary: Sendable, Equatable {
    public let holdings: [HoldingValuation]
    public let totalCostBasisMinor: Int64
    public let totalMarketValueMinor: Int64
    public let totalUnrealizedPnLMinor: Int64
    public let totalRealizedPnLMinor: Int64
    public let totalDividendsMinor: Int64
    public let overallReturnRatio: Decimal
    public let allocationByClass: [AssetAllocationSlice]

    public init(
        holdings: [HoldingValuation],
        totalCostBasisMinor: Int64,
        totalMarketValueMinor: Int64,
        totalUnrealizedPnLMinor: Int64,
        totalRealizedPnLMinor: Int64,
        totalDividendsMinor: Int64,
        overallReturnRatio: Decimal,
        allocationByClass: [AssetAllocationSlice]
    ) {
        self.holdings = holdings
        self.totalCostBasisMinor = totalCostBasisMinor
        self.totalMarketValueMinor = totalMarketValueMinor
        self.totalUnrealizedPnLMinor = totalUnrealizedPnLMinor
        self.totalRealizedPnLMinor = totalRealizedPnLMinor
        self.totalDividendsMinor = totalDividendsMinor
        self.overallReturnRatio = overallReturnRatio
        self.allocationByClass = allocationByClass
    }
}

public enum LoanType: String, Codable, Sendable, CaseIterable {
    case mortgageCommercial = "mortgage_commercial"
    case mortgageProvident = "mortgage_provident"
    case autoLoan = "auto_loan"
    case consumerLoan = "consumer_loan"

    public var displayName: String {
        switch self {
        case .mortgageCommercial: "商业房贷"
        case .mortgageProvident: "公积金房贷"
        case .autoLoan: "车贷"
        case .consumerLoan: "消费贷"
        }
    }
}

public enum LoanRepaymentMethod: String, Codable, Sendable, CaseIterable {
    case equalInstallment = "equal_installment"
    case equalPrincipal = "equal_principal"

    public var displayName: String {
        switch self {
        case .equalInstallment: "等额本息"
        case .equalPrincipal: "等额本金"
        }
    }
}

public enum PrepaymentStrategy: String, Sendable, CaseIterable {
    case shortenTerm
    case reduceMonthlyPayment

    public var displayName: String {
        switch self {
        case .shortenTerm: "缩短年限（月供基本不变）"
        case .reduceMonthlyPayment: "年限不变（降低月供）"
        }
    }
}

public struct LoanMortgage: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "loan_mortgages"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var title: String
    public var loanType: LoanType
    public var repaymentMethod: LoanRepaymentMethod
    public var principalMinor: Int64
    public var remainingPrincipalMinor: Int64
    public var annualRateBps: Int
    public var totalMonths: Int
    public var paidMonths: Int
    public var paymentDay: Int
    public var startYearMonth: String
    public var linkedAccountID: UUID?
    public var isArchived: Bool
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public var remainingMonths: Int {
        max(0, totalMonths - paidMonths)
    }

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        title: String,
        loanType: LoanType,
        repaymentMethod: LoanRepaymentMethod,
        principalMinor: Int64,
        remainingPrincipalMinor: Int64? = nil,
        annualRateBps: Int,
        totalMonths: Int,
        paidMonths: Int = 0,
        paymentDay: Int = 15,
        startYearMonth: String,
        linkedAccountID: UUID? = nil,
        isArchived: Bool = false,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.title = title
        self.loanType = loanType
        self.repaymentMethod = repaymentMethod
        self.principalMinor = principalMinor
        self.remainingPrincipalMinor = remainingPrincipalMinor ?? principalMinor
        self.annualRateBps = annualRateBps
        self.totalMonths = totalMonths
        self.paidMonths = paidMonths
        self.paymentDay = paymentDay
        self.startYearMonth = startYearMonth
        self.linkedAccountID = linkedAccountID
        self.isArchived = isArchived
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case title
        case loanType = "loan_type"
        case repaymentMethod = "repayment_method"
        case principalMinor = "principal_minor"
        case remainingPrincipalMinor = "remaining_principal_minor"
        case annualRateBps = "annual_rate_bps"
        case totalMonths = "total_months"
        case paidMonths = "paid_months"
        case paymentDay = "payment_day"
        case startYearMonth = "start_year_month"
        case linkedAccountID = "linked_account_id"
        case isArchived = "is_archived"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct AmortizationPeriod: Sendable, Equatable, Identifiable {
    public var id: Int { periodIndex }
    public let periodIndex: Int
    public let paymentMinor: Int64
    public let principalMinor: Int64
    public let interestMinor: Int64
    public let endingBalanceMinor: Int64

    public init(
        periodIndex: Int,
        paymentMinor: Int64,
        principalMinor: Int64,
        interestMinor: Int64,
        endingBalanceMinor: Int64
    ) {
        self.periodIndex = periodIndex
        self.paymentMinor = paymentMinor
        self.principalMinor = principalMinor
        self.interestMinor = interestMinor
        self.endingBalanceMinor = endingBalanceMinor
    }
}

public struct PrepaymentSimulationResult: Sendable, Equatable {
    public let strategy: PrepaymentStrategy
    public let extraPrepaymentMinor: Int64
    public let oldMonthlyPaymentMinor: Int64
    public let newMonthlyPaymentMinor: Int64
    public let oldRemainingMonths: Int
    public let newRemainingMonths: Int
    public let monthsSaved: Int
    public let originalTotalInterestMinor: Int64
    public let newTotalInterestMinor: Int64
    public let savedInterestMinor: Int64

    public init(
        strategy: PrepaymentStrategy,
        extraPrepaymentMinor: Int64,
        oldMonthlyPaymentMinor: Int64,
        newMonthlyPaymentMinor: Int64,
        oldRemainingMonths: Int,
        newRemainingMonths: Int,
        monthsSaved: Int,
        originalTotalInterestMinor: Int64,
        newTotalInterestMinor: Int64,
        savedInterestMinor: Int64
    ) {
        self.strategy = strategy
        self.extraPrepaymentMinor = extraPrepaymentMinor
        self.oldMonthlyPaymentMinor = oldMonthlyPaymentMinor
        self.newMonthlyPaymentMinor = newMonthlyPaymentMinor
        self.oldRemainingMonths = oldRemainingMonths
        self.newRemainingMonths = newRemainingMonths
        self.monthsSaved = monthsSaved
        self.originalTotalInterestMinor = originalTotalInterestMinor
        self.newTotalInterestMinor = newTotalInterestMinor
        self.savedInterestMinor = savedInterestMinor
    }
}

public struct NetWorthDailySnapshot: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "net_worth_snapshots"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var snapshotDate: String
    public var cashAccountsMinor: Int64
    public var investmentMarketMinor: Int64
    public var receivablesMinor: Int64
    public var creditDebtMinor: Int64
    public var loanLiabilityMinor: Int64
    public var netWorthMinor: Int64
    public var createdAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        snapshotDate: String,
        cashAccountsMinor: Int64,
        investmentMarketMinor: Int64,
        receivablesMinor: Int64,
        creditDebtMinor: Int64,
        loanLiabilityMinor: Int64,
        netWorthMinor: Int64,
        createdAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.snapshotDate = snapshotDate
        self.cashAccountsMinor = cashAccountsMinor
        self.investmentMarketMinor = investmentMarketMinor
        self.receivablesMinor = receivablesMinor
        self.creditDebtMinor = creditDebtMinor
        self.loanLiabilityMinor = loanLiabilityMinor
        self.netWorthMinor = netWorthMinor
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case snapshotDate = "snapshot_date"
        case cashAccountsMinor = "cash_accounts_minor"
        case investmentMarketMinor = "investment_market_minor"
        case receivablesMinor = "receivables_minor"
        case creditDebtMinor = "credit_debt_minor"
        case loanLiabilityMinor = "loan_liability_minor"
        case netWorthMinor = "net_worth_minor"
        case createdAt = "created_at"
    }
}

public struct WealthPanoramaSummary: Sendable, Equatable {
    public let cashAccountsMinor: Int64
    public let investmentMarketMinor: Int64
    public let receivablesMinor: Int64
    public let creditDebtMinor: Int64
    public let loanLiabilityMinor: Int64
    public let totalAssetsMinor: Int64
    public let totalLiabilitiesMinor: Int64
    public let netWorthMinor: Int64
    public let monthlyLoanPaymentMinor: Int64
    public let allocationSlices: [AssetAllocationSlice]

    public init(
        cashAccountsMinor: Int64,
        investmentMarketMinor: Int64,
        receivablesMinor: Int64,
        creditDebtMinor: Int64,
        loanLiabilityMinor: Int64,
        totalAssetsMinor: Int64,
        totalLiabilitiesMinor: Int64,
        netWorthMinor: Int64,
        monthlyLoanPaymentMinor: Int64,
        allocationSlices: [AssetAllocationSlice]
    ) {
        self.cashAccountsMinor = cashAccountsMinor
        self.investmentMarketMinor = investmentMarketMinor
        self.receivablesMinor = receivablesMinor
        self.creditDebtMinor = creditDebtMinor
        self.loanLiabilityMinor = loanLiabilityMinor
        self.totalAssetsMinor = totalAssetsMinor
        self.totalLiabilitiesMinor = totalLiabilitiesMinor
        self.netWorthMinor = netWorthMinor
        self.monthlyLoanPaymentMinor = monthlyLoanPaymentMinor
        self.allocationSlices = allocationSlices
    }
}
