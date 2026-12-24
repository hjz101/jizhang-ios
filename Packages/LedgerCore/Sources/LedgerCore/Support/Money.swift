import Foundation

public enum MoneyError: Error, Equatable, Sendable {
    case invalidFormat
    case tooManyFractionalDigits
    case overflow
}

public enum Money {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let minMinorDecimal = Decimal(Int64.min)
    private static let maxMinorDecimal = Decimal(Int64.max)

    /// Parses a decimal currency string (up to 2 fractional digits) into exact Int64 minor units (fen).
    public static func parseMinorUnits(_ input: String) throws -> Int64 {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MoneyError.invalidFormat
        }

        let body: Substring
        if trimmed.hasPrefix("+") || trimmed.hasPrefix("-") {
            body = trimmed.dropFirst()
        } else {
            body = trimmed[...]
        }
        guard !body.isEmpty else {
            throw MoneyError.invalidFormat
        }

        // Reject trailing junk, scientific notation, grouping commas, NaN/Inf, and multiple dots
        // before handing off to Decimal(string:locale:), which otherwise ignores trailing characters.
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else {
            throw MoneyError.invalidFormat
        }
        let intPart = parts[0]
        guard !intPart.isEmpty, intPart.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw MoneyError.invalidFormat
        }
        if parts.count == 2 {
            let fracPart = parts[1]
            guard !fracPart.isEmpty, fracPart.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                throw MoneyError.invalidFormat
            }
            if fracPart.count > 2 {
                throw MoneyError.tooManyFractionalDigits
            }
        }

        guard var decimal = Decimal(string: trimmed, locale: posixLocale), !decimal.isNaN else {
            throw MoneyError.invalidFormat
        }

        var scaled = Decimal()
        let multiplyError = NSDecimalMultiplyByPowerOf10(&scaled, &decimal, 2, .plain)
        guard multiplyError == .noError, !scaled.isNaN else {
            throw MoneyError.overflow
        }

        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard rounded == scaled else {
            throw MoneyError.tooManyFractionalDigits
        }

        guard scaled >= minMinorDecimal, scaled <= maxMinorDecimal else {
            throw MoneyError.overflow
        }

        return NSDecimalNumber(decimal: scaled).int64Value
    }

    /// Formats Int64 minor units into a currency display string without floating-point conversion.
    public static func format(
        _ minorUnits: Int64,
        currencyCode: String = "CNY",
        showSign: Bool = false
    ) -> String {
        let sign: String
        if minorUnits < 0 {
            sign = "-"
        } else if showSign && minorUnits > 0 {
            sign = "+"
        } else {
            sign = ""
        }

        let symbol: String
        switch currencyCode.uppercased() {
        case "CNY", "JPY":
            symbol = "¥"
        case "USD":
            symbol = "$"
        case "EUR":
            symbol = "€"
        case "GBP":
            symbol = "£"
        case "HKD":
            symbol = "HK$"
        default:
            symbol = "\(currencyCode.uppercased()) "
        }

        // UInt64 magnitude avoids Int64.min negation trap and preserves exact precision to the last fen.
        let magnitude = minorUnits.magnitude
        let major = magnitude / 100
        let minor = magnitude % 100
        let paddedMinor = minor < 10 ? "0\(minor)" : "\(minor)"
        return "\(sign)\(symbol)\(major).\(paddedMinor)"
    }
}
