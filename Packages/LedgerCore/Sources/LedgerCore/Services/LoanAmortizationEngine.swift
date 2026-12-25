import Foundation

/// Exact Decimal mortgage & loan amortization engine (zero Double/Float money math).
public enum LoanAmortizationEngine {
    /// Generates the full remaining amortization schedule.
    public static func generateSchedule(
        principalMinor: Int64,
        annualRateBps: Int,
        totalMonths: Int,
        method: LoanRepaymentMethod
    ) -> [AmortizationPeriod] {
        guard principalMinor > 0, totalMonths > 0 else { return [] }

        let monthlyRate: Decimal = Decimal(max(0, annualRateBps)) / Decimal(10_000) / Decimal(12)
        var remaining = principalMinor
        var schedule: [AmortizationPeriod] = []
        schedule.reserveCapacity(totalMonths)

        switch method {
        case .equalInstallment:
            let fixedPaymentMinor = computeEqualInstallmentPayment(
                principalMinor: principalMinor,
                monthlyRate: monthlyRate,
                months: totalMonths
            )
            for idx in 1...totalMonths {
                guard remaining > 0 else { break }
                let interest = roundFen(Decimal(remaining) * monthlyRate)
                let principalPart: Int64
                let payment: Int64
                if idx == totalMonths || fixedPaymentMinor >= remaining + interest {
                    principalPart = remaining
                    payment = remaining + interest
                } else {
                    principalPart = max(1, fixedPaymentMinor - interest)
                    payment = principalPart + interest
                }
                remaining = max(0, remaining - principalPart)
                schedule.append(
                    AmortizationPeriod(
                        periodIndex: idx,
                        paymentMinor: payment,
                        principalMinor: principalPart,
                        interestMinor: interest,
                        endingBalanceMinor: remaining
                    )
                )
            }

        case .equalPrincipal:
            let basePrincipal = roundFen(Decimal(principalMinor) / Decimal(totalMonths))
            for idx in 1...totalMonths {
                guard remaining > 0 else { break }
                let interest = roundFen(Decimal(remaining) * monthlyRate)
                let principalPart = (idx == totalMonths || basePrincipal >= remaining) ? remaining : max(1, basePrincipal)
                let payment = principalPart + interest
                remaining = max(0, remaining - principalPart)
                schedule.append(
                    AmortizationPeriod(
                        periodIndex: idx,
                        paymentMinor: payment,
                        principalMinor: principalPart,
                        interestMinor: interest,
                        endingBalanceMinor: remaining
                    )
                )
            }
        }

        return schedule
    }

    public static func nextPeriodPayment(for loan: LoanMortgage) -> AmortizationPeriod? {
        guard loan.remainingPrincipalMinor > 0, loan.remainingMonths > 0 else { return nil }
        return generateSchedule(
            principalMinor: loan.remainingPrincipalMinor,
            annualRateBps: loan.annualRateBps,
            totalMonths: loan.remainingMonths,
            method: loan.repaymentMethod
        ).first
    }

    /// Simulates a one-time extra principal prepayment comparing original remaining schedule vs new schedule.
    public static func simulatePrepayment(
        remainingPrincipalMinor: Int64,
        annualRateBps: Int,
        remainingMonths: Int,
        method: LoanRepaymentMethod,
        extraPrepaymentMinor: Int64,
        strategy: PrepaymentStrategy
    ) -> PrepaymentSimulationResult {
        let originalSchedule = generateSchedule(
            principalMinor: remainingPrincipalMinor,
            annualRateBps: annualRateBps,
            totalMonths: remainingMonths,
            method: method
        )
        let originalInterest = originalSchedule.reduce(Int64(0)) { $0 + $1.interestMinor }
        let oldMonthly = originalSchedule.first?.paymentMinor ?? 0

        let clampedExtra = min(max(0, extraPrepaymentMinor), remainingPrincipalMinor)
        let newPrincipal = remainingPrincipalMinor - clampedExtra

        if newPrincipal <= 0 {
            return PrepaymentSimulationResult(
                strategy: strategy,
                extraPrepaymentMinor: clampedExtra,
                oldMonthlyPaymentMinor: oldMonthly,
                newMonthlyPaymentMinor: 0,
                oldRemainingMonths: remainingMonths,
                newRemainingMonths: 0,
                monthsSaved: remainingMonths,
                originalTotalInterestMinor: originalInterest,
                newTotalInterestMinor: 0,
                savedInterestMinor: originalInterest
            )
        }

        let newSchedule: [AmortizationPeriod]
        switch strategy {
        case .reduceMonthlyPayment:
            newSchedule = generateSchedule(
                principalMinor: newPrincipal,
                annualRateBps: annualRateBps,
                totalMonths: remainingMonths,
                method: method
            )

        case .shortenTerm:
            let targetPayment = max(1, oldMonthly)
            let newMonths = solveShortenedMonths(
                newPrincipalMinor: newPrincipal,
                annualRateBps: annualRateBps,
                maxMonths: remainingMonths,
                targetFirstPaymentMinor: targetPayment,
                method: method
            )
            newSchedule = generateSchedule(
                principalMinor: newPrincipal,
                annualRateBps: annualRateBps,
                totalMonths: newMonths,
                method: method
            )
        }

        let newInterest = newSchedule.reduce(Int64(0)) { $0 + $1.interestMinor }
        let newMonthly = newSchedule.first?.paymentMinor ?? 0
        let newCount = newSchedule.count

        return PrepaymentSimulationResult(
            strategy: strategy,
            extraPrepaymentMinor: clampedExtra,
            oldMonthlyPaymentMinor: oldMonthly,
            newMonthlyPaymentMinor: newMonthly,
            oldRemainingMonths: remainingMonths,
            newRemainingMonths: newCount,
            monthsSaved: max(0, remainingMonths - newCount),
            originalTotalInterestMinor: originalInterest,
            newTotalInterestMinor: newInterest,
            savedInterestMinor: max(0, originalInterest - newInterest)
        )
    }

    private static func computeEqualInstallmentPayment(
        principalMinor: Int64,
        monthlyRate: Decimal,
        months: Int
    ) -> Int64 {
        guard months > 0 else { return principalMinor }
        if monthlyRate == 0 {
            return max(1, roundFen(Decimal(principalMinor) / Decimal(months)))
        }
        let factor = decimalPower(Decimal(1) + monthlyRate, exponent: months)
        let numerator = Decimal(principalMinor) * monthlyRate * factor
        let denominator = factor - Decimal(1)
        guard denominator > 0 else {
            return max(1, roundFen(Decimal(principalMinor) / Decimal(months)))
        }
        return max(1, roundFen(numerator / denominator))
    }

    private static func solveShortenedMonths(
        newPrincipalMinor: Int64,
        annualRateBps: Int,
        maxMonths: Int,
        targetFirstPaymentMinor: Int64,
        method: LoanRepaymentMethod
    ) -> Int {
        guard maxMonths > 1 else { return 1 }
        var low = 1
        var high = maxMonths
        var best = maxMonths

        while low <= high {
            let mid = (low + high) / 2
            let firstPayment = generateSchedule(
                principalMinor: newPrincipalMinor,
                annualRateBps: annualRateBps,
                totalMonths: mid,
                method: method
            ).first?.paymentMinor ?? Int64.max

            if firstPayment <= targetFirstPaymentMinor {
                best = mid
                high = mid - 1
            } else {
                low = mid + 1
            }
        }
        return max(1, best)
    }

    private static func decimalPower(_ base: Decimal, exponent: Int) -> Decimal {
        guard exponent > 0 else { return Decimal(1) }
        var result = Decimal(1)
        var currentBase = base
        var exp = exponent
        while exp > 0 {
            if (exp & 1) == 1 {
                result *= currentBase
            }
            exp >>= 1
            if exp > 0 {
                currentBase *= currentBase
            }
        }
        return result
    }

    private static func roundFen(_ value: Decimal) -> Int64 {
        var mutable = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &mutable, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }
}
