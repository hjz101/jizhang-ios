import Foundation

public enum CreditCardCycleError: Error, Sendable, Equatable {
    case notACreditCardAccount(AccountType)
    case missingBillingCycleConfiguration
    case invalidStatementDay(Int)
    case invalidRepaymentDayValue(Int)
    case invalidCalendarCalculation
}

public struct CreditCardCycleSummary: Sendable, Equatable {
    public let statementBalanceMinor: Int64
    public let unbilledBalanceMinor: Int64
    public let currentStatementDate: Date
    public let nextStatementDate: Date
    public let nextDueDate: Date
    public let daysUntilDue: Int
    public let interestFreeDaysIfSpentToday: Int
    public let utilizationRatio: Decimal?

    public init(
        statementBalanceMinor: Int64,
        unbilledBalanceMinor: Int64,
        currentStatementDate: Date,
        nextStatementDate: Date,
        nextDueDate: Date,
        daysUntilDue: Int,
        interestFreeDaysIfSpentToday: Int,
        utilizationRatio: Decimal?
    ) {
        self.statementBalanceMinor = statementBalanceMinor
        self.unbilledBalanceMinor = unbilledBalanceMinor
        self.currentStatementDate = currentStatementDate
        self.nextStatementDate = nextStatementDate
        self.nextDueDate = nextDueDate
        self.daysUntilDue = daysUntilDue
        self.interestFreeDaysIfSpentToday = interestFreeDaysIfSpentToday
        self.utilizationRatio = utilizationRatio
    }
}

public enum CreditCardCycleCalculator {
    public static func summarize(
        account: Account,
        transactions: [Transaction],
        referenceDate: Date,
        calendar: Calendar = .current
    ) throws -> CreditCardCycleSummary {
        guard account.type == .creditCard else {
            throw CreditCardCycleError.notACreditCardAccount(account.type)
        }
        guard let statementDay = account.statementDay,
              let ruleType = account.repaymentRuleType,
              let repaymentDayValue = account.repaymentDayValue else {
            throw CreditCardCycleError.missingBillingCycleConfiguration
        }
        guard (1...28).contains(statementDay) else {
            throw CreditCardCycleError.invalidStatementDay(statementDay)
        }
        switch ruleType {
        case .fixedDay:
            guard (1...28).contains(repaymentDayValue) else {
                throw CreditCardCycleError.invalidRepaymentDayValue(repaymentDayValue)
            }
        case .daysAfterStatement:
            guard repaymentDayValue >= 1 else {
                throw CreditCardCycleError.invalidRepaymentDayValue(repaymentDayValue)
            }
        }

        let referenceDay = calendar.startOfDay(for: referenceDate)
        let refComponents = calendar.dateComponents([.year, .month], from: referenceDay)
        guard let refYear = refComponents.year, let refMonth = refComponents.month else {
            throw CreditCardCycleError.invalidCalendarCalculation
        }

        let thisMonthStatement = try clampedDate(
            year: refYear,
            month: refMonth,
            day: statementDay,
            calendar: calendar
        )

        let previousStatementDate: Date
        let currentStatementDate: Date
        let nextStatementDate: Date

        if referenceDay >= thisMonthStatement {
            previousStatementDate = try shiftedClampedDate(
                from: thisMonthStatement,
                months: -1,
                day: statementDay,
                calendar: calendar
            )
            currentStatementDate = thisMonthStatement
            nextStatementDate = try shiftedClampedDate(
                from: thisMonthStatement,
                months: 1,
                day: statementDay,
                calendar: calendar
            )
        } else {
            previousStatementDate = try shiftedClampedDate(
                from: thisMonthStatement,
                months: -2,
                day: statementDay,
                calendar: calendar
            )
            currentStatementDate = try shiftedClampedDate(
                from: thisMonthStatement,
                months: -1,
                day: statementDay,
                calendar: calendar
            )
            nextStatementDate = thisMonthStatement
        }

        let candidateDueDates = try [previousStatementDate, currentStatementDate, nextStatementDate].map {
            try dueDate(
                forStatementDate: $0,
                statementDay: statementDay,
                ruleType: ruleType,
                repaymentDayValue: repaymentDayValue,
                calendar: calendar
            )
        }
        guard let nextDueDate = candidateDueDates.first(where: { $0 >= referenceDay }) ?? candidateDueDates.last,
              let daysUntilDue = calendar.dateComponents([.day], from: referenceDay, to: nextDueDate).day else {
            throw CreditCardCycleError.invalidCalendarCalculation
        }

        // Expenses on statementDay close into currentStatementDate; spending from the next day enters nextStatementDate.
        let spentStatementDate = referenceDay == currentStatementDate ? currentStatementDate : nextStatementDate
        let spentDueDate = try dueDate(
            forStatementDate: spentStatementDate,
            statementDay: statementDay,
            ruleType: ruleType,
            repaymentDayValue: repaymentDayValue,
            calendar: calendar
        )
        guard let interestFreeDaysIfSpentToday = calendar.dateComponents(
            [.day],
            from: referenceDay,
            to: spentDueDate
        ).day else {
            throw CreditCardCycleError.invalidCalendarCalculation
        }

        var balanceAtStatementMinor = account.initialBalanceMinor
        var postStatementChargesMinor: Int64 = 0
        var postStatementCreditsMinor: Int64 = 0

        for tx in transactions {
            guard tx.deletedAt == nil, tx.ledgerID == account.ledgerID else {
                continue
            }
            let delta = accountDeltaMinor(for: tx, accountID: account.id)
            guard delta != 0 else {
                continue
            }

            let txDate = Date(timeIntervalSince1970: TimeInterval(tx.occurredAt) / 1000.0)
            let txDay = calendar.startOfDay(for: txDate)
            guard txDay <= referenceDay else {
                continue
            }

            if txDay <= currentStatementDate {
                balanceAtStatementMinor += delta
            } else if delta > 0 {
                postStatementCreditsMinor += delta
            } else {
                postStatementChargesMinor -= delta
            }
        }

        let rawStatementDebtMinor = -balanceAtStatementMinor
        let statementBalanceMinor: Int64
        let remainingCreditMinor: Int64
        if rawStatementDebtMinor > 0 {
            let appliedCredit = min(rawStatementDebtMinor, postStatementCreditsMinor)
            statementBalanceMinor = rawStatementDebtMinor - appliedCredit
            remainingCreditMinor = postStatementCreditsMinor - appliedCredit
        } else {
            statementBalanceMinor = 0
            remainingCreditMinor = postStatementCreditsMinor + (-rawStatementDebtMinor)
        }
        let unbilledBalanceMinor = max(0, postStatementChargesMinor - remainingCreditMinor)

        let utilizationRatio: Decimal?
        if let creditLimitMinor = account.creditLimitMinor, creditLimitMinor > 0 {
            let totalOwedMinor = statementBalanceMinor + unbilledBalanceMinor
            utilizationRatio = Decimal(totalOwedMinor) / Decimal(creditLimitMinor)
        } else {
            utilizationRatio = nil
        }

        return CreditCardCycleSummary(
            statementBalanceMinor: statementBalanceMinor,
            unbilledBalanceMinor: unbilledBalanceMinor,
            currentStatementDate: currentStatementDate,
            nextStatementDate: nextStatementDate,
            nextDueDate: nextDueDate,
            daysUntilDue: daysUntilDue,
            interestFreeDaysIfSpentToday: interestFreeDaysIfSpentToday,
            utilizationRatio: utilizationRatio
        )
    }

    private static func accountDeltaMinor(for tx: Transaction, accountID: UUID) -> Int64 {
        var delta: Int64 = 0
        if tx.accountID == accountID {
            switch tx.kind {
            case .expense:
                delta -= tx.amountMinor
            case .income, .salaryCredit, .refund, .reimbursementSettlement:
                delta += tx.amountMinor
            case .transfer:
                delta -= (tx.amountMinor + tx.feeMinor)
            case .balanceAdjustment:
                delta += (tx.signedDeltaMinor ?? 0)
            }
        }
        if tx.kind == .transfer, tx.counterpartyAccountID == accountID {
            delta += tx.amountMinor
        }
        return delta
    }

    private static func dueDate(
        forStatementDate statementDate: Date,
        statementDay: Int,
        ruleType: RepaymentRuleType,
        repaymentDayValue: Int,
        calendar: Calendar
    ) throws -> Date {
        switch ruleType {
        case .fixedDay:
            if repaymentDayValue > statementDay {
                return try shiftedClampedDate(
                    from: statementDate,
                    months: 0,
                    day: repaymentDayValue,
                    calendar: calendar
                )
            } else {
                return try shiftedClampedDate(
                    from: statementDate,
                    months: 1,
                    day: repaymentDayValue,
                    calendar: calendar
                )
            }
        case .daysAfterStatement:
            guard let added = calendar.date(byAdding: .day, value: repaymentDayValue, to: statementDate) else {
                throw CreditCardCycleError.invalidCalendarCalculation
            }
            return calendar.startOfDay(for: added)
        }
    }

    private static func clampedDate(
        year: Int,
        month: Int,
        day: Int,
        calendar: Calendar
    ) throws -> Date {
        var firstComponents = DateComponents()
        firstComponents.year = year
        firstComponents.month = month
        firstComponents.day = 1
        guard let firstOfMonth = calendar.date(from: firstComponents),
              let dayRange = calendar.range(of: .day, in: .month, for: firstOfMonth) else {
            throw CreditCardCycleError.invalidCalendarCalculation
        }

        var targetComponents = DateComponents()
        targetComponents.year = year
        targetComponents.month = month
        targetComponents.day = min(day, dayRange.count)
        guard let date = calendar.date(from: targetComponents) else {
            throw CreditCardCycleError.invalidCalendarCalculation
        }
        return calendar.startOfDay(for: date)
    }

    private static func shiftedClampedDate(
        from baseDate: Date,
        months: Int,
        day: Int,
        calendar: Calendar
    ) throws -> Date {
        let baseComponents = calendar.dateComponents([.year, .month], from: baseDate)
        guard let year = baseComponents.year, let month = baseComponents.month else {
            throw CreditCardCycleError.invalidCalendarCalculation
        }

        var firstComponents = DateComponents()
        firstComponents.year = year
        firstComponents.month = month
        firstComponents.day = 1
        guard let firstOfBaseMonth = calendar.date(from: firstComponents),
              let shiftedFirst = calendar.date(byAdding: .month, value: months, to: firstOfBaseMonth) else {
            throw CreditCardCycleError.invalidCalendarCalculation
        }

        let shiftedComponents = calendar.dateComponents([.year, .month], from: shiftedFirst)
        guard let targetYear = shiftedComponents.year, let targetMonth = shiftedComponents.month else {
            throw CreditCardCycleError.invalidCalendarCalculation
        }
        return try clampedDate(year: targetYear, month: targetMonth, day: day, calendar: calendar)
    }
}
