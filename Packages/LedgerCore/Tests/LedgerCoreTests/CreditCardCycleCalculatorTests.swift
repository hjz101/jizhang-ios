import Foundation
import Testing
@testable import LedgerCore

private func makeBeijingCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
    return calendar
}

private func makeDate(
    _ year: Int,
    _ month: Int,
    _ day: Int,
    hour: Int = 0,
    minute: Int = 0,
    calendar: Calendar
) -> Date {
    let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
    return calendar.date(from: components)!
}

private func ms(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000.0).rounded())
}

private func makeCreditCardAccount(
    ledgerID: UUID = UUID(),
    actorID: UUID = UUID(),
    initialBalanceMinor: Int64 = 0,
    creditLimitMinor: Int64? = 500_000,
    statementDay: Int? = 10,
    repaymentRuleType: RepaymentRuleType? = .fixedDay,
    repaymentDayValue: Int? = 28,
    type: AccountType = .creditCard
) -> Account {
    let nowMs: Int64 = 1_700_000_000_000
    return Account(
        ledgerID: ledgerID,
        name: "招商信用卡",
        type: type,
        initialBalanceMinor: initialBalanceMinor,
        creditLimitMinor: creditLimitMinor,
        statementDay: statementDay,
        repaymentRuleType: repaymentRuleType,
        repaymentDayValue: repaymentDayValue,
        createdBy: actorID,
        updatedBy: actorID,
        createdAt: nowMs,
        updatedAt: nowMs
    )
}

@Test func fixedDayRuleComputesBilledUnbilledAndInterestFreeDays() throws {
    let calendar = makeBeijingCalendar()
    let ledgerID = UUID()
    let otherLedgerID = UUID()
    let actorID = UUID()
    let checkingID = UUID()
    let card = makeCreditCardAccount(
        ledgerID: ledgerID,
        actorID: actorID,
        creditLimitMinor: 500_000,
        statementDay: 10,
        repaymentRuleType: .fixedDay,
        repaymentDayValue: 28
    )

    let referenceDate = makeDate(2026, 5, 12, hour: 15, minute: 30, calendar: calendar)

    let transactions: [Transaction] = [
        // Prior closed cycle (2026-04-05) fully repaid on 2026-04-20 -> nets to 0
        Transaction(
            ledgerID: ledgerID,
            kind: .expense,
            amountMinor: 50_000,
            occurredAt: ms(makeDate(2026, 4, 5, hour: 12, calendar: calendar)),
            accountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        ),
        Transaction(
            ledgerID: ledgerID,
            kind: .transfer,
            amountMinor: 50_000,
            occurredAt: ms(makeDate(2026, 4, 20, hour: 10, calendar: calendar)),
            accountID: checkingID,
            counterpartyAccountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        ),

        // Current statement cycle (2026-04-11 .. 2026-05-10): 30_000 + 70_000 = 100_000
        Transaction(
            ledgerID: ledgerID,
            kind: .expense,
            amountMinor: 30_000,
            occurredAt: ms(makeDate(2026, 4, 11, hour: 9, calendar: calendar)),
            accountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        ),
        Transaction(
            ledgerID: ledgerID,
            kind: .expense,
            amountMinor: 70_000,
            occurredAt: ms(makeDate(2026, 5, 10, hour: 23, minute: 50, calendar: calendar)),
            accountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        ),

        // Post-statement repayments & refunds (reduce statementBalanceMinor by 40_000 + 10_000 = 50_000)
        Transaction(
            ledgerID: ledgerID,
            kind: .transfer,
            amountMinor: 40_000,
            occurredAt: ms(makeDate(2026, 5, 11, hour: 11, calendar: calendar)),
            accountID: checkingID,
            counterpartyAccountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        ),
        Transaction(
            ledgerID: ledgerID,
            kind: .refund,
            amountMinor: 10_000,
            occurredAt: ms(makeDate(2026, 5, 12, hour: 10, calendar: calendar)),
            accountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        ),

        // Unbilled expenses (2026-05-11 .. 2026-05-12): 15_000 + 5_000 = 20_000
        Transaction(
            ledgerID: ledgerID,
            kind: .expense,
            amountMinor: 15_000,
            occurredAt: ms(makeDate(2026, 5, 11, hour: 18, calendar: calendar)),
            accountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        ),
        Transaction(
            ledgerID: ledgerID,
            kind: .expense,
            amountMinor: 5_000,
            occurredAt: ms(makeDate(2026, 5, 12, hour: 20, calendar: calendar)),
            accountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        ),

        // Noise that MUST be ignored: soft-deleted, other ledger, other account, future date
        Transaction(
            ledgerID: ledgerID,
            kind: .expense,
            amountMinor: 99_999,
            occurredAt: ms(makeDate(2026, 5, 5, hour: 12, calendar: calendar)),
            accountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1,
            deletedAt: 2
        ),
        Transaction(
            ledgerID: otherLedgerID,
            kind: .expense,
            amountMinor: 88_888,
            occurredAt: ms(makeDate(2026, 5, 5, hour: 12, calendar: calendar)),
            accountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        ),
        Transaction(
            ledgerID: ledgerID,
            kind: .expense,
            amountMinor: 77_777,
            occurredAt: ms(makeDate(2026, 5, 5, hour: 12, calendar: calendar)),
            accountID: checkingID,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        ),
        Transaction(
            ledgerID: ledgerID,
            kind: .expense,
            amountMinor: 66_666,
            occurredAt: ms(makeDate(2026, 5, 13, hour: 8, calendar: calendar)),
            accountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        )
    ]

    let summary = try CreditCardCycleCalculator.summarize(
        account: card,
        transactions: transactions,
        referenceDate: referenceDate,
        calendar: calendar
    )

    #expect(summary.statementBalanceMinor == 50_000)
    #expect(summary.unbilledBalanceMinor == 20_000)
    #expect(summary.currentStatementDate == makeDate(2026, 5, 10, calendar: calendar))
    #expect(summary.nextStatementDate == makeDate(2026, 6, 10, calendar: calendar))
    #expect(summary.nextDueDate == makeDate(2026, 5, 28, calendar: calendar))
    #expect(summary.daysUntilDue == 16)
    #expect(summary.interestFreeDaysIfSpentToday == 47)
    #expect(summary.utilizationRatio == Decimal(70_000) / Decimal(500_000))
}

@Test func daysAfterStatementHandlesLeapYearFebruaryAndYearBoundary() throws {
    let calendar = makeBeijingCalendar()
    let card = makeCreditCardAccount(
        statementDay: 28,
        repaymentRuleType: .daysAfterStatement,
        repaymentDayValue: 20
    )

    // 1. Non-leap year Feb 28 (2026-02-28 + 20 days = 2026-03-20)
    let nonLeapRef = makeDate(2026, 2, 28, hour: 10, calendar: calendar)
    let nonLeap = try CreditCardCycleCalculator.summarize(
        account: card,
        transactions: [],
        referenceDate: nonLeapRef,
        calendar: calendar
    )
    #expect(nonLeap.currentStatementDate == makeDate(2026, 2, 28, calendar: calendar))
    #expect(nonLeap.nextStatementDate == makeDate(2026, 3, 28, calendar: calendar))
    #expect(nonLeap.nextDueDate == makeDate(2026, 3, 20, calendar: calendar))
    #expect(nonLeap.daysUntilDue == 20)
    #expect(nonLeap.interestFreeDaysIfSpentToday >= 20)
    #expect(nonLeap.interestFreeDaysIfSpentToday == 20)

    // 2. Leap year Feb 28 (2028-02-28 + 20 days across 29-day Feb = 2028-03-19)
    let leapRef = makeDate(2028, 2, 28, hour: 10, calendar: calendar)
    let leap = try CreditCardCycleCalculator.summarize(
        account: card,
        transactions: [],
        referenceDate: leapRef,
        calendar: calendar
    )
    #expect(leap.currentStatementDate == makeDate(2028, 2, 28, calendar: calendar))
    #expect(leap.nextStatementDate == makeDate(2028, 3, 28, calendar: calendar))
    #expect(leap.nextDueDate == makeDate(2028, 3, 19, calendar: calendar))
    #expect(leap.daysUntilDue == 20)
    #expect(leap.interestFreeDaysIfSpentToday >= 0)
    #expect(leap.interestFreeDaysIfSpentToday == 20)

    // 3. Year boundary (2026-12-29 -> current statement 2026-12-28, due 2027-01-17, next statement 2027-01-28)
    let yearEndRef = makeDate(2026, 12, 29, hour: 10, calendar: calendar)
    let yearEnd = try CreditCardCycleCalculator.summarize(
        account: card,
        transactions: [],
        referenceDate: yearEndRef,
        calendar: calendar
    )
    #expect(yearEnd.currentStatementDate == makeDate(2026, 12, 28, calendar: calendar))
    #expect(yearEnd.nextStatementDate == makeDate(2027, 1, 28, calendar: calendar))
    #expect(yearEnd.nextDueDate == makeDate(2027, 1, 17, calendar: calendar))
    #expect(yearEnd.daysUntilDue == 19)
    // Spent on 2026-12-29 closes 2027-01-28, due 2027-02-17 -> 50 days
    #expect(yearEnd.interestFreeDaysIfSpentToday == 50)
}

@Test func overpaymentFloorsStatementBalanceAndReducesUnbilled() throws {
    let calendar = makeBeijingCalendar()
    let ledgerID = UUID()
    let actorID = UUID()
    let checkingID = UUID()
    let card = makeCreditCardAccount(ledgerID: ledgerID, actorID: actorID)
    let referenceDate = makeDate(2026, 5, 15, calendar: calendar)

    let billedExpense = Transaction(
        ledgerID: ledgerID,
        kind: .expense,
        amountMinor: 100_000,
        occurredAt: ms(makeDate(2026, 5, 1, calendar: calendar)),
        accountID: card.id,
        createdBy: actorID,
        updatedBy: actorID,
        createdAt: 1,
        updatedAt: 1
    )
    let unbilledExpense = Transaction(
        ledgerID: ledgerID,
        kind: .expense,
        amountMinor: 20_000,
        occurredAt: ms(makeDate(2026, 5, 12, calendar: calendar)),
        accountID: card.id,
        createdBy: actorID,
        updatedBy: actorID,
        createdAt: 1,
        updatedAt: 1
    )
    let partialOverpay = Transaction(
        ledgerID: ledgerID,
        kind: .transfer,
        amountMinor: 105_000,
        occurredAt: ms(makeDate(2026, 5, 14, calendar: calendar)),
        accountID: checkingID,
        counterpartyAccountID: card.id,
        createdBy: actorID,
        updatedBy: actorID,
        createdAt: 1,
        updatedAt: 1
    )

    let partial = try CreditCardCycleCalculator.summarize(
        account: card,
        transactions: [billedExpense, unbilledExpense, partialOverpay],
        referenceDate: referenceDate,
        calendar: calendar
    )
    #expect(partial.statementBalanceMinor == 0)
    #expect(partial.unbilledBalanceMinor == 15_000)

    let hugeOverpay = Transaction(
        ledgerID: ledgerID,
        kind: .transfer,
        amountMinor: 200_000,
        occurredAt: ms(makeDate(2026, 5, 14, calendar: calendar)),
        accountID: checkingID,
        counterpartyAccountID: card.id,
        createdBy: actorID,
        updatedBy: actorID,
        createdAt: 1,
        updatedAt: 1
    )
    let surplus = try CreditCardCycleCalculator.summarize(
        account: card,
        transactions: [billedExpense, unbilledExpense, hugeOverpay],
        referenceDate: referenceDate,
        calendar: calendar
    )
    #expect(surplus.statementBalanceMinor == 0)
    #expect(surplus.unbilledBalanceMinor == 0)
    #expect(surplus.utilizationRatio == 0)
}

@Test func fixedDayDueBeforeStatementDayRollsToNextMonth() throws {
    let calendar = makeBeijingCalendar()
    let card = makeCreditCardAccount(
        creditLimitMinor: nil,
        statementDay: 20,
        repaymentRuleType: .fixedDay,
        repaymentDayValue: 8
    )

    // Between statement (May 20) and due date (June 8)
    let inGrace = try CreditCardCycleCalculator.summarize(
        account: card,
        transactions: [],
        referenceDate: makeDate(2026, 5, 25, calendar: calendar),
        calendar: calendar
    )
    #expect(inGrace.currentStatementDate == makeDate(2026, 5, 20, calendar: calendar))
    #expect(inGrace.nextStatementDate == makeDate(2026, 6, 20, calendar: calendar))
    #expect(inGrace.nextDueDate == makeDate(2026, 6, 8, calendar: calendar))
    #expect(inGrace.daysUntilDue == 14)
    #expect(inGrace.interestFreeDaysIfSpentToday == 44) // May 25 -> July 8
    #expect(inGrace.utilizationRatio == nil)

    // After June 8 due date, before June 20 statement
    let afterDue = try CreditCardCycleCalculator.summarize(
        account: card,
        transactions: [],
        referenceDate: makeDate(2026, 6, 9, calendar: calendar),
        calendar: calendar
    )
    #expect(afterDue.currentStatementDate == makeDate(2026, 5, 20, calendar: calendar))
    #expect(afterDue.nextStatementDate == makeDate(2026, 6, 20, calendar: calendar))
    #expect(afterDue.nextDueDate == makeDate(2026, 7, 8, calendar: calendar))
    #expect(afterDue.daysUntilDue == 29)
    #expect(afterDue.interestFreeDaysIfSpentToday == 29)
}

@Test func initialBalanceTransferOutFeeAndAdjustmentAffectDebt() throws {
    let calendar = makeBeijingCalendar()
    let ledgerID = UUID()
    let actorID = UUID()
    let debitID = UUID()
    let card = makeCreditCardAccount(
        ledgerID: ledgerID,
        actorID: actorID,
        initialBalanceMinor: -25_000,
        creditLimitMinor: 100_000,
        statementDay: 10,
        repaymentRuleType: .fixedDay,
        repaymentDayValue: 28
    )

    let transactions: [Transaction] = [
        // Cash advance (transfer out with fee) during unbilled period: increases debt by 10_000 + 500
        Transaction(
            ledgerID: ledgerID,
            kind: .transfer,
            amountMinor: 10_000,
            feeMinor: 500,
            occurredAt: ms(makeDate(2026, 5, 12, calendar: calendar)),
            accountID: card.id,
            counterpartyAccountID: debitID,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        ),
        // Positive calibration adjustment before statement reduces debt by 5_000
        Transaction(
            ledgerID: ledgerID,
            kind: .balanceAdjustment,
            amountMinor: 5_000,
            signedDeltaMinor: 5_000,
            adjustmentSubtype: .calibration,
            occurredAt: ms(makeDate(2026, 5, 5, calendar: calendar)),
            accountID: card.id,
            createdBy: actorID,
            updatedBy: actorID,
            createdAt: 1,
            updatedAt: 1
        )
    ]

    let summary = try CreditCardCycleCalculator.summarize(
        account: card,
        transactions: transactions,
        referenceDate: makeDate(2026, 5, 15, calendar: calendar),
        calendar: calendar
    )
    #expect(summary.statementBalanceMinor == 20_000)
    #expect(summary.unbilledBalanceMinor == 10_500)
    #expect(summary.utilizationRatio == Decimal(30_500) / Decimal(100_000))
}

@Test func validationRejectsNonCreditCardOrIncompleteBillingCycle() throws {
    let calendar = makeBeijingCalendar()
    let now = makeDate(2026, 5, 12, calendar: calendar)

    let debit = makeCreditCardAccount(type: .debitCard)
    #expect(throws: CreditCardCycleError.notACreditCardAccount(.debitCard)) {
        _ = try CreditCardCycleCalculator.summarize(account: debit, transactions: [], referenceDate: now, calendar: calendar)
    }

    let missingStatement = makeCreditCardAccount(statementDay: nil)
    #expect(throws: CreditCardCycleError.missingBillingCycleConfiguration) {
        _ = try CreditCardCycleCalculator.summarize(account: missingStatement, transactions: [], referenceDate: now, calendar: calendar)
    }

    let invalidStatement = makeCreditCardAccount(statementDay: 29)
    #expect(throws: CreditCardCycleError.invalidStatementDay(29)) {
        _ = try CreditCardCycleCalculator.summarize(account: invalidStatement, transactions: [], referenceDate: now, calendar: calendar)
    }

    let invalidFixedDue = makeCreditCardAccount(repaymentRuleType: .fixedDay, repaymentDayValue: 31)
    #expect(throws: CreditCardCycleError.invalidRepaymentDayValue(31)) {
        _ = try CreditCardCycleCalculator.summarize(account: invalidFixedDue, transactions: [], referenceDate: now, calendar: calendar)
    }

    let invalidDaysAfter = makeCreditCardAccount(repaymentRuleType: .daysAfterStatement, repaymentDayValue: 0)
    #expect(throws: CreditCardCycleError.invalidRepaymentDayValue(0)) {
        _ = try CreditCardCycleCalculator.summarize(account: invalidDaysAfter, transactions: [], referenceDate: now, calendar: calendar)
    }
}
