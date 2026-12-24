import Testing
@testable import LedgerCore

@Test func evaluatesValidArithmeticExpressionsExactly() throws {
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("15+22-5").get() == 3200)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("12.5×3").get() == 3750)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("100÷4+0.5").get() == 2550)
}

@Test func respectsOperatorPrecedenceAsciiOperatorsAndWhitespace() throws {
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("10 + 2 * 3").get() == 1600)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("10 - 6 / 4").get() == 850)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits(" 1.25 * 4 + 2.5 ÷ 2 ").get() == 625)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("-5 + 12.3").get() == 730)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("10 - 20").get() == -1000)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("0").get() == 0)
}

@Test func roundsRepeatingAndSubCentDecimalsWithPlainRounding() throws {
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("10÷3").get() == 333)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("20÷3").get() == 667)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("0.005").get() == 1)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("0.1+0.2").get() == 30)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("19.99-19.98").get() == 1)
}

@Test func rejectsMalformedAndDangerousExpressions() {
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("   ").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("15+").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("15++2").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("15+-2").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("×5").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("--5").get() }
    #expect(ExpressionEvaluator.evaluateToMinorUnits("100÷0") == .failure(.divisionByZero))
    #expect(ExpressionEvaluator.evaluateToMinorUnits("100÷0.00") == .failure(.divisionByZero))
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("12.3.4").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits(".").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits(".5").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("12.").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("1e5").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("NaN").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("10 20").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("10-20", requirePositive: true).get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("0", requirePositive: true).get() }
}

@Test func rejectsOverflowOutsideInt64MinorBounds() {
    #expect(ExpressionEvaluator.evaluateToMinorUnits("99999999999999999999") == .failure(.overflow))
    #expect(ExpressionEvaluator.evaluateToMinorUnits("9999999999999999999999999999999999999999") == .failure(.overflow))
    #expect(ExpressionEvaluator.evaluateToMinorUnits("100000000000000000") == .failure(.overflow))
    #expect(ExpressionEvaluator.evaluateToMinorUnits("-100000000000000000") == .failure(.overflow))
}

@Test func acceptsValuesAtInt64MinorBounds() throws {
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("92233720368547758.07").get() == Int64.max)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("-92233720368547758.08").get() == Int64.min)
}
