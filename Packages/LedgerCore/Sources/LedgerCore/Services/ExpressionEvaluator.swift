import Foundation

public enum ExpressionError: Error, Sendable, Equatable {
    case empty
    case invalidCharacter(Character)
    case malformedNumber(String)
    case unexpectedToken(String)
    case divisionByZero
    case overflow
    case nonPositiveResult(Int64)
}

public enum ExpressionEvaluator {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let minMinorDecimal = Decimal(Int64.min)
    private static let maxMinorDecimal = Decimal(Int64.max)

    /// Evaluates an arithmetic expression (`+`, `-`, `×`/`*`, `÷`/`/`) using exact `Decimal` math
    /// and rounds to minor units (fen) with `.plain` rounding. Never uses `NSExpression`.
    public static func evaluateToMinorUnits(
        _ expression: String,
        requirePositive: Bool = false
    ) -> Result<Int64, ExpressionError> {
        let tokens: [Token]
        switch tokenize(expression) {
        case .success(let parsed):
            tokens = parsed
        case .failure(let error):
            return .failure(error)
        }

        guard !tokens.isEmpty else {
            return .failure(.empty)
        }

        var parser = Parser(tokens: tokens)
        let decimalValue: Decimal
        switch parser.parse() {
        case .success(let value):
            decimalValue = value
        case .failure(let error):
            return .failure(error)
        }

        var valueCopy = decimalValue
        var scaled = Decimal()
        let scaleError = NSDecimalMultiplyByPowerOf10(&scaled, &valueCopy, 2, .plain)
        guard scaleError == .noError || scaleError == .lossOfPrecision, !scaled.isNaN else {
            return .failure(.overflow)
        }

        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard !rounded.isNaN, rounded >= minMinorDecimal, rounded <= maxMinorDecimal else {
            return .failure(.overflow)
        }

        let minorUnits = NSDecimalNumber(decimal: rounded).int64Value
        if requirePositive && minorUnits <= 0 {
            return .failure(.nonPositiveResult(minorUnits))
        }
        return .success(minorUnits)
    }

    private enum BinaryOperator: Equatable {
        case add
        case subtract
        case multiply
        case divide

        var symbol: String {
            switch self {
            case .add: "+"
            case .subtract: "-"
            case .multiply: "×"
            case .divide: "÷"
            }
        }
    }

    private enum Token: Equatable {
        case number(Decimal)
        case op(BinaryOperator)
    }

    private static func tokenize(_ input: String) -> Result<[Token], ExpressionError> {
        var tokens: [Token] = []
        var index = input.startIndex

        while index < input.endIndex {
            let ch = input[index]
            if ch.isWhitespace {
                index = input.index(after: index)
                continue
            }

            switch ch {
            case "+":
                tokens.append(.op(.add))
                index = input.index(after: index)
            case "-":
                tokens.append(.op(.subtract))
                index = input.index(after: index)
            case "×", "*":
                tokens.append(.op(.multiply))
                index = input.index(after: index)
            case "÷", "/":
                tokens.append(.op(.divide))
                index = input.index(after: index)
            case "0"..."9", ".":
                let start = index
                while index < input.endIndex {
                    let current = input[index]
                    if (current >= "0" && current <= "9") || current == "." {
                        index = input.index(after: index)
                    } else {
                        break
                    }
                }
                let raw = String(input[start..<index])
                let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
                guard parts.count <= 2,
                      !parts[0].isEmpty,
                      parts.count == 1 || !parts[1].isEmpty,
                      let decimal = Decimal(string: raw, locale: posixLocale),
                      !decimal.isNaN else {
                    return .failure(.malformedNumber(raw))
                }
                tokens.append(.number(decimal))
            default:
                return .failure(.invalidCharacter(ch))
            }
        }

        return .success(tokens)
    }

    private struct Parser {
        let tokens: [Token]
        var index: Int = 0

        mutating func parse() -> Result<Decimal, ExpressionError> {
            let result = parseExpression()
            guard case .success(let value) = result else {
                return result
            }
            if let leftover = peek() {
                return .failure(.unexpectedToken(describe(leftover)))
            }
            return .success(value)
        }

        private mutating func parseExpression() -> Result<Decimal, ExpressionError> {
            // Allow at most one optional leading unary minus; reject consecutive binary operators.
            let isLeadingNegative: Bool
            if case .op(.subtract) = peek() {
                isLeadingNegative = true
                index += 1
            } else {
                isLeadingNegative = false
            }

            var firstTerm: Decimal
            switch parseTerm(negateFirst: isLeadingNegative) {
            case .success(let value):
                firstTerm = value
            case .failure(let error):
                return .failure(error)
            }

            while let next = peek() {
                switch next {
                case .op(.add):
                    index += 1
                    switch parseTerm(negateFirst: false) {
                    case .success(let rhs):
                        switch apply(.add, lhs: firstTerm, rhs: rhs) {
                        case .success(let combined):
                            firstTerm = combined
                        case .failure(let error):
                            return .failure(error)
                        }
                    case .failure(let error):
                        return .failure(error)
                    }
                case .op(.subtract):
                    index += 1
                    switch parseTerm(negateFirst: false) {
                    case .success(let rhs):
                        switch apply(.subtract, lhs: firstTerm, rhs: rhs) {
                        case .success(let combined):
                            firstTerm = combined
                        case .failure(let error):
                            return .failure(error)
                        }
                    case .failure(let error):
                        return .failure(error)
                    }
                default:
                    return .success(firstTerm)
                }
            }

            return .success(firstTerm)
        }

        private mutating func parseTerm(negateFirst: Bool) -> Result<Decimal, ExpressionError> {
            let firstResult = parseNumber()
            guard case .success(var value) = firstResult else {
                return firstResult
            }
            if negateFirst {
                value.negate()
            }

            while let next = peek() {
                switch next {
                case .op(.multiply):
                    index += 1
                    switch parseNumber() {
                    case .success(let rhs):
                        switch apply(.multiply, lhs: value, rhs: rhs) {
                        case .success(let combined):
                            value = combined
                        case .failure(let error):
                            return .failure(error)
                        }
                    case .failure(let error):
                        return .failure(error)
                    }
                case .op(.divide):
                    index += 1
                    switch parseNumber() {
                    case .success(let rhs):
                        switch apply(.divide, lhs: value, rhs: rhs) {
                        case .success(let combined):
                            value = combined
                        case .failure(let error):
                            return .failure(error)
                        }
                    case .failure(let error):
                        return .failure(error)
                    }
                default:
                    return .success(value)
                }
            }

            return .success(value)
        }

        private mutating func parseNumber() -> Result<Decimal, ExpressionError> {
            guard let token = peek() else {
                return .failure(.unexpectedToken("end"))
            }
            guard case .number(let decimal) = token else {
                return .failure(.unexpectedToken(describe(token)))
            }
            index += 1
            return .success(decimal)
        }

        private func apply(_ op: BinaryOperator, lhs: Decimal, rhs: Decimal) -> Result<Decimal, ExpressionError> {
            var lhsCopy = lhs
            var rhsCopy = rhs
            var result = Decimal()
            let calcError: NSDecimalNumber.CalculationError

            switch op {
            case .add:
                calcError = NSDecimalAdd(&result, &lhsCopy, &rhsCopy, .plain)
            case .subtract:
                calcError = NSDecimalSubtract(&result, &lhsCopy, &rhsCopy, .plain)
            case .multiply:
                calcError = NSDecimalMultiply(&result, &lhsCopy, &rhsCopy, .plain)
            case .divide:
                if rhsCopy.isZero {
                    return .failure(.divisionByZero)
                }
                calcError = NSDecimalDivide(&result, &lhsCopy, &rhsCopy, .plain)
            }

            switch calcError {
            case .divideByZero:
                return .failure(.divisionByZero)
            case .overflow:
                return .failure(.overflow)
            case .noError, .lossOfPrecision, .underflow:
                if result.isNaN {
                    return .failure(.overflow)
                }
                return .success(result)
            @unknown default:
                return .failure(.overflow)
            }
        }

        private func peek() -> Token? {
            guard index < tokens.count else { return nil }
            return tokens[index]
        }

        private func describe(_ token: Token) -> String {
            switch token {
            case .number(let value): "\(value)"
            case .op(let op): op.symbol
            }
        }
    }
}
