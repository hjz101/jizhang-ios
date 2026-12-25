import Foundation
import GRDB

public enum WealthError: Error, LocalizedError, Sendable, Equatable {
    case invalidInput(String)
    case holdingNotFound
    case insufficientUnits
    case loanNotFound
    case loanAlreadyPaidOff

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let msg): msg
        case .holdingNotFound: "未找到对应投资持仓。"
        case .insufficientUnits: "卖出份额超过当前持有份额。"
        case .loanNotFound: "未找到对应贷款记录。"
        case .loanAlreadyPaidOff: "该笔贷款已结清。"
        }
    }
}

/// Strictly local-only wealth repository for holdings, trades, mortgages, and daily net-worth snapshots.
/// NEVER writes to `sync_outbox`.
public struct WealthRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    // MARK: - Investment Holdings & Trades

    public func createHolding(
        ledgerID: UUID,
        symbol: String,
        name: String,
        assetClass: InvestmentAssetClass,
        currencyCode: String = "CNY",
        initialUnitsMicros: Int64 = 0,
        initialAvgCostMicros: Int64 = 0,
        latestPriceMicros: Int64? = nil,
        note: String? = nil
    ) throws -> InvestmentHolding {
        let cleanSymbol = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSymbol.isEmpty, !cleanName.isEmpty else {
            throw WealthError.invalidInput("标的代码和名称不能为空。")
        }
        guard initialUnitsMicros >= 0, initialAvgCostMicros >= 0 else {
            throw WealthError.invalidInput("份额与成本价不能为负数。")
        }

        let nowMs = currentTimestampMs()
        let resolvedPrice = max(0, latestPriceMicros ?? initialAvgCostMicros)
        let holding = InvestmentHolding(
            ledgerID: ledgerID,
            symbol: cleanSymbol,
            name: cleanName,
            assetClass: assetClass,
            currencyCode: currencyCode,
            unitsMicros: initialUnitsMicros,
            avgCostMicros: initialAvgCostMicros,
            latestPriceMicros: resolvedPrice,
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
            priceUpdatedAt: nowMs,
            createdAt: nowMs,
            updatedAt: nowMs
        )

        try database.writer.write { db in
            try holding.insert(db)
            if initialUnitsMicros > 0 && initialAvgCostMicros > 0 {
                let initialTotal = max(1, WealthScale.valueMinor(unitsMicros: initialUnitsMicros, priceMicros: initialAvgCostMicros))
                let seedTrade = InvestmentTrade(
                    holdingID: holding.id,
                    ledgerID: ledgerID,
                    tradeType: .buy,
                    unitsMicros: initialUnitsMicros,
                    priceMicros: initialAvgCostMicros,
                    totalAmountMinor: initialTotal,
                    feeMinor: 0,
                    occurredAt: nowMs,
                    note: "建仓初始持仓",
                    createdAt: nowMs
                )
                try seedTrade.insert(db)
            }
        }
        return holding
    }

    public func listHoldings(ledgerID: UUID, includeArchived: Bool = false) throws -> [InvestmentHolding] {
        try database.reader.read { db in
            var req = InvestmentHolding.filter(Column("ledger_id") == ledgerID.uuidString)
            if !includeArchived {
                req = req.filter(Column("is_archived") == false)
            }
            return try req.order(Column("created_at").desc).fetchAll(db)
        }
    }

    public func listTrades(holdingID: UUID) throws -> [InvestmentTrade] {
        try database.reader.read { db in
            try InvestmentTrade
                .filter(Column("holding_id") == holdingID.uuidString)
                .order(Column("occurred_at").desc, Column("created_at").desc)
                .fetchAll(db)
        }
    }

    @discardableResult
    public func recordTrade(
        holdingID: UUID,
        tradeType: InvestmentTradeType,
        unitsMicros: Int64,
        priceMicros: Int64,
        totalAmountMinor: Int64? = nil,
        feeMinor: Int64 = 0,
        occurredAtMs: Int64? = nil,
        note: String? = nil
    ) throws -> (holding: InvestmentHolding, trade: InvestmentTrade) {
        let nowMs = currentTimestampMs()
        let eventMs = occurredAtMs ?? nowMs
        guard feeMinor >= 0 else {
            throw WealthError.invalidInput("手续费不能为负数。")
        }

        return try database.writer.write { db in
            guard var holding = try InvestmentHolding.fetchOne(db, key: holdingID.uuidString) else {
                throw WealthError.holdingNotFound
            }

            let resolvedTotal: Int64
            switch tradeType {
            case .buy, .dca:
                guard unitsMicros > 0, priceMicros > 0 else {
                    throw WealthError.invalidInput("买入/定投份额与成交价必须大于 0。")
                }
                let rawTotal = totalAmountMinor ?? (WealthScale.valueMinor(unitsMicros: unitsMicros, priceMicros: priceMicros) + feeMinor)
                resolvedTotal = max(1, rawTotal)

                let oldCostMicrosTotal = Decimal(holding.unitsMicros) * Decimal(holding.avgCostMicros)
                let newCostMicrosTotal = Decimal(unitsMicros) * Decimal(priceMicros) + Decimal(feeMinor) * Decimal(1_000_000)
                let nextUnits = holding.unitsMicros + unitsMicros
                var nextAvg = (oldCostMicrosTotal + newCostMicrosTotal) / Decimal(nextUnits)
                var roundedAvg = Decimal()
                NSDecimalRound(&roundedAvg, &nextAvg, 0, .plain)

                holding.unitsMicros = nextUnits
                holding.avgCostMicros = max(0, NSDecimalNumber(decimal: roundedAvg).int64Value)
                holding.latestPriceMicros = priceMicros
                holding.priceUpdatedAt = nowMs

            case .sell:
                guard unitsMicros > 0, priceMicros > 0 else {
                    throw WealthError.invalidInput("卖出份额与成交价必须大于 0。")
                }
                guard unitsMicros <= holding.unitsMicros else {
                    throw WealthError.insufficientUnits
                }
                let grossMinor = WealthScale.valueMinor(unitsMicros: unitsMicros, priceMicros: priceMicros)
                let netProceeds = max(1, (totalAmountMinor ?? grossMinor) - feeMinor)
                resolvedTotal = netProceeds

                let soldCostMinor = WealthScale.valueMinor(unitsMicros: unitsMicros, priceMicros: holding.avgCostMicros)
                holding.realizedPnLMinor += (netProceeds - soldCostMinor)
                holding.unitsMicros -= unitsMicros
                if holding.unitsMicros == 0 {
                    holding.avgCostMicros = 0
                }
                holding.latestPriceMicros = priceMicros
                holding.priceUpdatedAt = nowMs

            case .dividend:
                guard let divAmount = totalAmountMinor, divAmount > 0 else {
                    throw WealthError.invalidInput("分红金额必须大于 0。")
                }
                resolvedTotal = divAmount
                holding.totalDividendsMinor += divAmount
                holding.realizedPnLMinor += divAmount
            }

            holding.updatedAt = nowMs
            try holding.update(db)

            let trade = InvestmentTrade(
                holdingID: holding.id,
                ledgerID: holding.ledgerID,
                tradeType: tradeType,
                unitsMicros: tradeType == .dividend ? 0 : unitsMicros,
                priceMicros: tradeType == .dividend ? 0 : priceMicros,
                totalAmountMinor: resolvedTotal,
                feeMinor: feeMinor,
                occurredAt: eventMs,
                note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
                createdAt: nowMs
            )
            try trade.insert(db)
            return (holding, trade)
        }
    }

    @discardableResult
    public func updateLatestPrice(holdingID: UUID, latestPriceMicros: Int64) throws -> InvestmentHolding {
        guard latestPriceMicros >= 0 else {
            throw WealthError.invalidInput("最新净值/现价不能为负数。")
        }
        let nowMs = currentTimestampMs()
        return try database.writer.write { db in
            guard var holding = try InvestmentHolding.fetchOne(db, key: holdingID.uuidString) else {
                throw WealthError.holdingNotFound
            }
            holding.latestPriceMicros = latestPriceMicros
            holding.priceUpdatedAt = nowMs
            holding.updatedAt = nowMs
            try holding.update(db)
            return holding
        }
    }

    public func deleteHolding(id: UUID) throws {
        try database.writer.write { db in
            _ = try InvestmentHolding.deleteOne(db, key: id.uuidString)
        }
    }

    public func portfolioSummary(ledgerID: UUID) throws -> PortfolioSummary {
        let holdings = try listHoldings(ledgerID: ledgerID, includeArchived: false)
        var valuations: [HoldingValuation] = []
        var totalCost: Int64 = 0
        var totalMarket: Int64 = 0
        var totalRealized: Int64 = 0
        var totalDivs: Int64 = 0
        var marketByClass: [InvestmentAssetClass: Int64] = [:]

        for h in holdings {
            let cost = WealthScale.valueMinor(unitsMicros: h.unitsMicros, priceMicros: h.avgCostMicros)
            let market = WealthScale.valueMinor(unitsMicros: h.unitsMicros, priceMicros: h.latestPriceMicros)
            let unrealized = market - cost
            let totalPnL = unrealized + h.realizedPnLMinor
            let ratio: Decimal = cost > 0 ? Decimal(totalPnL) / Decimal(cost) : 0

            valuations.append(
                HoldingValuation(
                    holding: h,
                    costBasisMinor: cost,
                    marketValueMinor: market,
                    unrealizedPnLMinor: unrealized,
                    totalPnLMinor: totalPnL,
                    returnRatio: ratio
                )
            )
            totalCost += cost
            totalMarket += market
            totalRealized += h.realizedPnLMinor
            totalDivs += h.totalDividendsMinor
            if market > 0 {
                marketByClass[h.assetClass, default: 0] += market
            }
        }

        let totalUnrealized = totalMarket - totalCost
        let overallRatio: Decimal = totalCost > 0
            ? Decimal(totalUnrealized + totalRealized) / Decimal(totalCost)
            : 0

        let slices = marketByClass
            .sorted { $0.value > $1.value }
            .map { assetClass, amount in
                AssetAllocationSlice(
                    label: assetClass.displayName,
                    amountMinor: amount,
                    shareRatio: totalMarket > 0 ? Decimal(amount) / Decimal(totalMarket) : 0
                )
            }

        return PortfolioSummary(
            holdings: valuations,
            totalCostBasisMinor: totalCost,
            totalMarketValueMinor: totalMarket,
            totalUnrealizedPnLMinor: totalUnrealized,
            totalRealizedPnLMinor: totalRealized,
            totalDividendsMinor: totalDivs,
            overallReturnRatio: overallRatio,
            allocationByClass: slices
        )
    }

    // MARK: - Loans & Mortgages

    public func createLoan(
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
        note: String? = nil
    ) throws -> LoanMortgage {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw WealthError.invalidInput("贷款名称不能为空。")
        }
        guard principalMinor > 0, (1...600).contains(totalMonths), (0...totalMonths).contains(paidMonths) else {
            throw WealthError.invalidInput("本金或期数超出有效范围。")
        }
        guard (0...5000).contains(annualRateBps) else {
            throw WealthError.invalidInput("年利率必须在 0% ~ 50% 之间。")
        }

        let nowMs = currentTimestampMs()
        let loan = LoanMortgage(
            ledgerID: ledgerID,
            title: cleanTitle,
            loanType: loanType,
            repaymentMethod: repaymentMethod,
            principalMinor: principalMinor,
            remainingPrincipalMinor: min(principalMinor, max(0, remainingPrincipalMinor ?? principalMinor)),
            annualRateBps: annualRateBps,
            totalMonths: totalMonths,
            paidMonths: paidMonths,
            paymentDay: min(max(paymentDay, 1), 28),
            startYearMonth: startYearMonth,
            linkedAccountID: linkedAccountID,
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: nowMs,
            updatedAt: nowMs
        )
        try database.writer.write { db in
            try loan.insert(db)
        }
        return loan
    }

    public func listLoans(ledgerID: UUID, includeArchived: Bool = false) throws -> [LoanMortgage] {
        try database.reader.read { db in
            var req = LoanMortgage.filter(Column("ledger_id") == ledgerID.uuidString)
            if !includeArchived {
                req = req.filter(Column("is_archived") == false)
            }
            return try req.order(Column("created_at").desc).fetchAll(db)
        }
    }

    @discardableResult
    public func recordMonthlyPayment(loanID: UUID) throws -> (loan: LoanMortgage, period: AmortizationPeriod) {
        let nowMs = currentTimestampMs()
        return try database.writer.write { db in
            guard var loan = try LoanMortgage.fetchOne(db, key: loanID.uuidString) else {
                throw WealthError.loanNotFound
            }
            guard let next = LoanAmortizationEngine.nextPeriodPayment(for: loan) else {
                throw WealthError.loanAlreadyPaidOff
            }
            loan.remainingPrincipalMinor = next.endingBalanceMinor
            loan.paidMonths = min(loan.totalMonths, loan.paidMonths + 1)
            if loan.remainingPrincipalMinor == 0 {
                loan.isArchived = true
            }
            loan.updatedAt = nowMs
            try loan.update(db)
            return (loan, next)
        }
    }

    @discardableResult
    public func updateLoanRate(loanID: UUID, newAnnualRateBps: Int) throws -> LoanMortgage {
        guard (0...5000).contains(newAnnualRateBps) else {
            throw WealthError.invalidInput("年利率必须在 0% ~ 50% 之间。")
        }
        let nowMs = currentTimestampMs()
        return try database.writer.write { db in
            guard var loan = try LoanMortgage.fetchOne(db, key: loanID.uuidString) else {
                throw WealthError.loanNotFound
            }
            loan.annualRateBps = newAnnualRateBps
            loan.updatedAt = nowMs
            try loan.update(db)
            return loan
        }
    }

    @discardableResult
    public func applyPrepayment(
        loanID: UUID,
        extraPrepaymentMinor: Int64,
        strategy: PrepaymentStrategy
    ) throws -> (loan: LoanMortgage, simulation: PrepaymentSimulationResult) {
        guard extraPrepaymentMinor > 0 else {
            throw WealthError.invalidInput("提前还款本金必须大于 0。")
        }
        let nowMs = currentTimestampMs()
        return try database.writer.write { db in
            guard var loan = try LoanMortgage.fetchOne(db, key: loanID.uuidString) else {
                throw WealthError.loanNotFound
            }
            guard loan.remainingPrincipalMinor > 0, loan.remainingMonths > 0 else {
                throw WealthError.loanAlreadyPaidOff
            }
            let sim = LoanAmortizationEngine.simulatePrepayment(
                remainingPrincipalMinor: loan.remainingPrincipalMinor,
                annualRateBps: loan.annualRateBps,
                remainingMonths: loan.remainingMonths,
                method: loan.repaymentMethod,
                extraPrepaymentMinor: extraPrepaymentMinor,
                strategy: strategy
            )
            loan.remainingPrincipalMinor = max(0, loan.remainingPrincipalMinor - sim.extraPrepaymentMinor)
            if strategy == .shortenTerm {
                loan.totalMonths = loan.paidMonths + sim.newRemainingMonths
            }
            if loan.remainingPrincipalMinor == 0 {
                loan.isArchived = true
            }
            loan.updatedAt = nowMs
            try loan.update(db)
            return (loan, sim)
        }
    }

    public func deleteLoan(id: UUID) throws {
        try database.writer.write { db in
            _ = try LoanMortgage.deleteOne(db, key: id.uuidString)
        }
    }

    // MARK: - Wealth Panorama & Daily Net-Worth Snapshots

    public func wealthPanorama(ledgerID: UUID) throws -> WealthPanoramaSummary {
        let accountRepo = AccountRepository(database: database)
        let baseNetWorth = try accountRepo.netWorth(ledgerID: ledgerID)
        let portfolio = try portfolioSummary(ledgerID: ledgerID)
        let loans = try listLoans(ledgerID: ledgerID, includeArchived: false)

        let loanLiability = loans.reduce(Int64(0)) { $0 + $1.remainingPrincipalMinor }
        let monthlyLoanPay = loans.reduce(Int64(0)) { partial, loan in
            partial + (LoanAmortizationEngine.nextPeriodPayment(for: loan)?.paymentMinor ?? 0)
        }

        // baseNetWorth.totalAssetsMinor includes cash/debit/wallet/housing/investmentManual accounts.
        let cashAndManual = baseNetWorth.totalAssetsMinor
        let investmentMarket = portfolio.totalMarketValueMinor
        let receivables = baseNetWorth.pendingReceivableMinor
        let creditDebt = baseNetWorth.totalLiabilitiesMinor

        let totalAssets = cashAndManual + investmentMarket + receivables
        let totalLiabilities = creditDebt + loanLiability
        let netWorth = totalAssets - totalLiabilities

        let rawSlices: [(String, Int64)] = [
            ("账户与现金", cashAndManual),
            ("投资持仓", investmentMarket),
            ("待报销/债权", receivables)
        ].filter { $0.1 > 0 }
        let slices = rawSlices.map { label, amt in
            AssetAllocationSlice(
                label: label,
                amountMinor: amt,
                shareRatio: totalAssets > 0 ? Decimal(amt) / Decimal(totalAssets) : 0
            )
        }

        return WealthPanoramaSummary(
            cashAccountsMinor: cashAndManual,
            investmentMarketMinor: investmentMarket,
            receivablesMinor: receivables,
            creditDebtMinor: creditDebt,
            loanLiabilityMinor: loanLiability,
            totalAssetsMinor: totalAssets,
            totalLiabilitiesMinor: totalLiabilities,
            netWorthMinor: netWorth,
            monthlyLoanPaymentMinor: monthlyLoanPay,
            allocationSlices: slices
        )
    }

    @discardableResult
    public func recordOrUpdateDailySnapshot(ledgerID: UUID, snapshotDate: String? = nil) throws -> NetWorthDailySnapshot {
        let panorama = try wealthPanorama(ledgerID: ledgerID)
        let dateStr = snapshotDate ?? Self.todayDateString()
        let nowMs = currentTimestampMs()

        return try database.writer.write { db in
            if var existing = try NetWorthDailySnapshot
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("snapshot_date") == dateStr)
                .fetchOne(db) {
                existing.cashAccountsMinor = panorama.cashAccountsMinor
                existing.investmentMarketMinor = panorama.investmentMarketMinor
                existing.receivablesMinor = panorama.receivablesMinor
                existing.creditDebtMinor = panorama.creditDebtMinor
                existing.loanLiabilityMinor = panorama.loanLiabilityMinor
                existing.netWorthMinor = panorama.netWorthMinor
                existing.createdAt = nowMs
                try existing.update(db)
                return existing
            }

            let created = NetWorthDailySnapshot(
                ledgerID: ledgerID,
                snapshotDate: dateStr,
                cashAccountsMinor: panorama.cashAccountsMinor,
                investmentMarketMinor: panorama.investmentMarketMinor,
                receivablesMinor: panorama.receivablesMinor,
                creditDebtMinor: panorama.creditDebtMinor,
                loanLiabilityMinor: panorama.loanLiabilityMinor,
                netWorthMinor: panorama.netWorthMinor,
                createdAt: nowMs
            )
            try created.insert(db)
            return created
        }
    }

    public func listSnapshots(ledgerID: UUID, limit: Int = 90) throws -> [NetWorthDailySnapshot] {
        try database.reader.read { db in
            let rows = try NetWorthDailySnapshot
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .order(Column("snapshot_date").desc)
                .limit(limit)
                .fetchAll(db)
            return rows.reversed()
        }
    }

    private static func todayDateString() -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
}
