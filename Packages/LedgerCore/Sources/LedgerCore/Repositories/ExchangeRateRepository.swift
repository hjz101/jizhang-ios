import Foundation
import GRDB

/// Device-local offline exchange rate store. Intentionally NEVER written to `sync_outbox`.
public struct ExchangeRateRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    /// Lists all supported foreign currencies (excluding base CNY) with stored override or built-in default rate.
    public func listRates() throws -> [ExchangeRate] {
        let overrides = try database.reader.read { db in
            try ExchangeRate.fetchAll(db)
        }
        let overrideMap = Dictionary(uniqueKeysWithValues: overrides.map { ($0.currencyCode.uppercased(), $0) })

        return CurrencyMetadata.supported
            .filter { $0.code != "CNY" }
            .map { meta in
                if let saved = overrideMap[meta.code] {
                    return saved
                }
                return ExchangeRate(
                    currencyCode: meta.code,
                    rateToBaseMicros: meta.defaultRateToCNYMicros,
                    updatedAt: 0
                )
            }
    }

    public func rateMicros(for currencyCode: String) throws -> Int64 {
        let upper = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper == "CNY" {
            return 1_000_000
        }
        if let stored = try database.reader.read({ db in
            try ExchangeRate.filter(Column("currency_code") == upper).fetchOne(db)
        }) {
            return stored.rateToBaseMicros
        }
        if let meta = CurrencyMetadata.metadata(for: upper) {
            return meta.defaultRateToCNYMicros
        }
        throw ExchangeRateError.invalidCurrencyCode
    }

    @discardableResult
    public func upsertRate(
        currencyCode: String,
        decimalRate: Decimal,
        nowMs: Int64? = nil
    ) throws -> ExchangeRate {
        let upper = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard upper.count == 3, upper != "CNY" else {
            throw ExchangeRateError.invalidCurrencyCode
        }
        guard decimalRate > 0 else {
            throw ExchangeRateError.invalidRate
        }
        var scaled = decimalRate * Decimal(1_000_000)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        let micros = NSDecimalNumber(decimal: rounded).int64Value
        guard micros > 0 else {
            throw ExchangeRateError.invalidRate
        }
        let effectiveNow = nowMs ?? currentTimestampMs()
        let entry = ExchangeRate(currencyCode: upper, rateToBaseMicros: micros, updatedAt: effectiveNow)
        try database.writer.write { db in
            try entry.save(db)
        }
        return entry
    }

    public func resetRate(currencyCode: String) throws {
        let upper = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        try database.writer.write { db in
            _ = try ExchangeRate.filter(Column("currency_code") == upper).deleteAll(db)
        }
    }

    /// Converts an amount in `currencyCode` minor units into base currency (CNY) minor units using Decimal `.plain` rounding.
    public static func convertToBaseMinor(
        originalMinor: Int64,
        rateToBaseMicros: Int64
    ) -> Int64 {
        guard originalMinor > 0, rateToBaseMicros > 0 else { return 0 }
        var raw = Decimal(originalMinor) * Decimal(rateToBaseMicros) / Decimal(1_000_000)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &raw, 0, .plain)
        return max(1, NSDecimalNumber(decimal: rounded).int64Value)
    }

    /// Formats a rate from micros into a clean user-facing string (e.g. "7.25", "0.048").
    public static func formatRate(micros: Int64) -> String {
        let decimal = Decimal(micros) / Decimal(1_000_000)
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 4
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSDecimalNumber(decimal: decimal)) ?? "1.00"
    }
}
