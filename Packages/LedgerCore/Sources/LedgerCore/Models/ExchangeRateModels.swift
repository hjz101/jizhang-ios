import Foundation
import GRDB

/// Offline exchange rate entry. `rateToBaseMicros` represents 1 unit of `currencyCode` in base currency (CNY) * 1_000_000.
/// For example, 1 USD = 7.25 CNY -> `7_250_000`.
public struct ExchangeRate: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "exchange_rates"

    public var id: String { currencyCode }
    public var currencyCode: String
    public var rateToBaseMicros: Int64
    public var updatedAt: Int64

    public init(currencyCode: String, rateToBaseMicros: Int64, updatedAt: Int64) {
        self.currencyCode = currencyCode.uppercased()
        self.rateToBaseMicros = rateToBaseMicros
        self.updatedAt = updatedAt
    }

    public var decimalRate: Decimal {
        Decimal(rateToBaseMicros) / Decimal(1_000_000)
    }

    private enum CodingKeys: String, CodingKey {
        case currencyCode = "currency_code"
        case rateToBaseMicros = "rate_to_base_micros"
        case updatedAt = "updated_at"
    }
}

public struct CurrencyMetadata: Sendable, Equatable, Identifiable {
    public var id: String { code }
    public let code: String
    public let symbol: String
    public let chineseName: String
    public let defaultRateToCNYMicros: Int64

    public init(code: String, symbol: String, chineseName: String, defaultRateToCNYMicros: Int64) {
        self.code = code
        self.symbol = symbol
        self.chineseName = chineseName
        self.defaultRateToCNYMicros = defaultRateToCNYMicros
    }

    public static let supported: [CurrencyMetadata] = [
        CurrencyMetadata(code: "CNY", symbol: "¥", chineseName: "人民币", defaultRateToCNYMicros: 1_000_000),
        CurrencyMetadata(code: "USD", symbol: "$", chineseName: "美元", defaultRateToCNYMicros: 7_250_000),
        CurrencyMetadata(code: "HKD", symbol: "HK$", chineseName: "港币", defaultRateToCNYMicros: 930_000),
        CurrencyMetadata(code: "JPY", symbol: "JPY¥", chineseName: "日元", defaultRateToCNYMicros: 48_000),
        CurrencyMetadata(code: "EUR", symbol: "€", chineseName: "欧元", defaultRateToCNYMicros: 7_850_000),
        CurrencyMetadata(code: "GBP", symbol: "£", chineseName: "英镑", defaultRateToCNYMicros: 9_200_000),
        CurrencyMetadata(code: "SGD", symbol: "S$", chineseName: "新加坡元", defaultRateToCNYMicros: 5_400_000),
        CurrencyMetadata(code: "AUD", symbol: "A$", chineseName: "澳元", defaultRateToCNYMicros: 4_700_000),
        CurrencyMetadata(code: "TWD", symbol: "NT$", chineseName: "新台币", defaultRateToCNYMicros: 225_000),
        CurrencyMetadata(code: "KRW", symbol: "₩", chineseName: "韩元", defaultRateToCNYMicros: 5_200)
    ]

    public static func metadata(for code: String) -> CurrencyMetadata? {
        let upper = code.uppercased()
        return supported.first(where: { $0.code == upper })
    }
}

public enum ExchangeRateError: Error, Sendable, Equatable {
    case invalidCurrencyCode
    case invalidRate
}
