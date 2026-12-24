import Foundation
import GRDB
import Testing
@testable import LedgerCore

private struct InsightsTestEnv {
    let db: DatabaseManager
    let ctx: BootstrapContext
    let ledgerRepo: LedgerRepository
    let accountRepo: AccountRepository
    let txRepo: TransactionRepository
    let salaryRepo: SalaryRepository
    let budgetRepo: BudgetRepository
    let insights: InsightsService
    let calendar: Calendar
    let debitCard: Account
    let savingsCard: Account
    let housingFund: Account
    let investmentAccount: Account
    let diningCategory: LedgerCore.Category
    let shoppingCategory: LedgerCore.Category
    let feeCategory: LedgerCore.Category
    let hotelCategory: LedgerCore.Category
}

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

private func utcDate(year: Int, month: Int, day: Int, hour: Int = 10, minute: Int = 0) -> Date {
    utcCalendar().date(
        from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
    )!
}

private func utcMs(year: Int, month: Int, day: Int, hour: Int = 10, minute: Int = 0) -> Int64 {
    Int64((utcDate(year: year, month: month, day: day, hour: hour, minute: minute).timeIntervalSince1970 * 1000).rounded())
}

private func makeInsightsTestEnv() throws -> InsightsTestEnv {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let ledgerRepo = LedgerRepository(database: db)
    let accountRepo = AccountRepository(database: db)
    let txRepo = TransactionRepository(database: db)
    let salaryRepo = SalaryRepository(database: db)
    let budgetRepo = BudgetRepository(database: db)
    let calendar = utcCalendar()
    let insights = InsightsService(database: db, calendar: calendar)

    let debitCard = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "招商储蓄卡",
            type: .debitCard,
            initialBalanceMinor: 5_000_000,
            actorID: ctx.userID
        )
    )
    let savingsCard = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "备用金",
            type: .debitCard,
            initialBalanceMinor: 1_000_000,
            actorID: ctx.userID
        )
    )
    let housingFund = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "公积金",
            type: .housingFund,
            initialBalanceMinor: 0,
            actorID: ctx.userID
        )
    )
    let investmentAccount = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "基金账户",
            type: .investmentManual,
            initialBalanceMinor: 1_000_000,
            actorID: ctx.userID
        )
    )

    let expenseCategories = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense)
    let diningCategory = expenseCategories.first { $0.name == "餐饮" }!
    let shoppingCategory = expenseCategories.first { $0.name == "购物" }!
    let feeCategory = expenseCategories.first { $0.name == "手续费" }!

    let nowMs = utcMs(year: 2026, month: 4, day: 1)
    let hotelCategory = LedgerCore.Category(
        ledgerID: ctx.ledgerID,
        name: "酒店",
        icon: "bed.double.fill",
        colorToken: "indigo",
        direction: .expense,
        sortOrder: 99,
        isSystem: false,
        createdBy: ctx.userID,
        updatedBy: ctx.userID,
        createdAt: nowMs,
        updatedAt: nowMs
    )
    try db.writer.write { conn in
        try hotelCategory.insert(conn)
    }

    return InsightsTestEnv(
        db: db,
        ctx: ctx,
        ledgerRepo: ledgerRepo,
        accountRepo: accountRepo,
        txRepo: txRepo,
        salaryRepo: salaryRepo,
        budgetRepo: budgetRepo,
        insights: insights,
        calendar: calendar,
        debitCard: debitCard,
        savingsCard: savingsCard,
        housingFund: housingFund,
        investmentAccount: investmentAccount,
        diningCategory: diningCategory,
        shoppingCategory: shoppingCategory,
        feeCategory: feeCategory,
        hotelCategory: hotelCategory
    )
}

@Test func crossMonthRefundRespectsAttributionModeToggle() throws {
    let env = try makeInsightsTestEnv()

    let clothingExpense = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debitCard.id,
            categoryID: env.shoppingCategory.id,
            amountMinor: 50_000,
            occurredAtMs: utcMs(year: 2026, month: 4, day: 28),
            merchant: "Clothing",
            actorID: env.ctx.userID
        )
    )
    _ = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: clothingExpense.id,
            accountID: env.debitCard.id,
            amountMinor: 20_000,
            occurredAtMs: utcMs(year: 2026, month: 5, day: 3),
            note: "Partial clothing refund",
            actorID: env.ctx.userID
        )
    )

    let aprilOccurrence = try env.insights.monthlySummary(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOccurrenceMonth
    )
    let mayOccurrence = try env.insights.monthlySummary(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 5,
        refundMode: .byOccurrenceMonth
    )
    #expect(aprilOccurrence.netExpenseMinor == 50_000)
    #expect(mayOccurrence.netExpenseMinor == -20_000)

    let aprilOriginal = try env.insights.monthlySummary(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOriginalExpenseMonth
    )
    let mayOriginal = try env.insights.monthlySummary(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 5,
        refundMode: .byOriginalExpenseMonth
    )
    #expect(aprilOriginal.netExpenseMinor == 30_000)
    #expect(mayOriginal.netExpenseMinor == 0)

    let mayHeatmapOccurrence = try env.insights.dailyHeatmap(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 5,
        refundMode: .byOccurrenceMonth
    )
    #expect(mayHeatmapOccurrence.count == 31)
    #expect(mayHeatmapOccurrence.first { $0.day == 3 }?.netExpenseMinor == -20_000)

    let aprilHeatmapOriginal = try env.insights.dailyHeatmap(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOriginalExpenseMonth
    )
    #expect(aprilHeatmapOriginal.count == 30)
    #expect(aprilHeatmapOriginal.first { $0.day == 28 }?.netExpenseMinor == 30_000)

    let trendOccurrence = try env.insights.monthlyTrend(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        refundMode: .byOccurrenceMonth
    )
    #expect(trendOccurrence.count == 12)
    #expect(trendOccurrence[3].netExpenseMinor == 50_000)
    #expect(trendOccurrence[4].netExpenseMinor == -20_000)
}

@Test func categoryBreakdownUnfoldsSplitsExcludesReimbursableAndIncludesWriteOff() throws {
    let env = try makeInsightsTestEnv()

    let splitExpense = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debitCard.id,
            amountMinor: 80_000,
            splits: [
                SplitInput(categoryID: env.hotelCategory.id, amountMinor: 60_000, reimbursableMinor: 60_000),
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 20_000, reimbursableMinor: 0)
            ],
            occurredAtMs: utcMs(year: 2026, month: 4, day: 10),
            actorID: env.ctx.userID
        )
    )

    let beforeWriteOff = try env.insights.categoryBreakdown(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOccurrenceMonth
    )
    #expect(beforeWriteOff.first { $0.categoryID == env.diningCategory.id }?.netAmountMinor == 20_000)
    #expect((beforeWriteOff.first { $0.categoryID == env.hotelCategory.id }?.netAmountMinor ?? 0) == 0)

    _ = try env.txRepo.writeOffReimbursement(
        expenseID: splitExpense.id,
        amountMinor: 10_000,
        writtenOffAtMs: utcMs(year: 2026, month: 5, day: 2),
        actorID: env.ctx.userID
    )

    // Occurrence month places the May write-off in May, keeping April at Dining 200 / Hotel 0.
    let aprilOccurrence = try env.insights.categoryBreakdown(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOccurrenceMonth
    )
    let mayOccurrence = try env.insights.categoryBreakdown(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 5,
        refundMode: .byOccurrenceMonth
    )
    #expect(aprilOccurrence.first { $0.categoryID == env.diningCategory.id }?.netAmountMinor == 20_000)
    #expect((aprilOccurrence.first { $0.categoryID == env.hotelCategory.id }?.netAmountMinor ?? 0) == 0)
    #expect(mayOccurrence.first { $0.categoryID == env.hotelCategory.id }?.netAmountMinor == 10_000)

    // Original expense month folds the write-off back into April under Hotel.
    let aprilOriginal = try env.insights.categoryBreakdown(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOriginalExpenseMonth
    )
    #expect(aprilOriginal.first { $0.categoryID == env.diningCategory.id }?.netAmountMinor == 20_000)
    #expect(aprilOriginal.first { $0.categoryID == env.hotelCategory.id }?.netAmountMinor == 10_000)
}

@Test func disposableIncomeExcludesHousingFundWhileTotalCompensationIncludesIt() throws {
    let env = try makeInsightsTestEnv()

    _ = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-04",
            payDateMs: utcMs(year: 2026, month: 4, day: 15),
            salaryAccountID: env.debitCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 2_000_000,
            bonusMinor: 200_000,
            taxMinor: 150_000,
            socialSecurityMinor: 180_000,
            housingFundPersonalMinor: 200_000,
            housingFundCompanyMinor: 200_000,
            actorID: env.ctx.userID
        )
    )

    let summary = try env.insights.monthlySummary(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOccurrenceMonth
    )
    #expect(summary.disposableIncomeMinor == 1_670_000)
    #expect(summary.totalCompensationIncomeMinor == 2_070_000)
    #expect(summary.netCashFlowMinor == 1_670_000)
}

@Test func budgetPaceAndInvestmentPnLExcludeBalanceCalibration() throws {
    let env = try makeInsightsTestEnv()
    let nowMs = utcMs(year: 2026, month: 4, day: 1)

    try env.budgetRepo.upsertBudget(
        Budget(
            ledgerID: env.ctx.ledgerID,
            categoryID: nil,
            period: .monthly,
            yearMonth: "2026-04",
            limitMinor: 300_000,
            createdBy: env.ctx.userID,
            updatedBy: env.ctx.userID,
            createdAt: nowMs,
            updatedAt: nowMs
        ),
        actorID: env.ctx.userID
    )

    _ = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debitCard.id,
            categoryID: env.diningCategory.id,
            amountMinor: 120_000,
            occurredAtMs: utcMs(year: 2026, month: 4, day: 12),
            actorID: env.ctx.userID
        )
    )
    // Calibration +¥500 and valuationChange +¥300 must never affect expense or budget pace.
    _ = try env.accountRepo.recordBalanceAdjustment(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        targetBalanceMinor: 4_930_000, // 5_000_000 - 120_000 + 50_000
        subtype: .calibration,
        occurredAtMs: utcMs(year: 2026, month: 4, day: 13),
        note: "Bank reconciliation",
        actorID: env.ctx.userID
    )
    _ = try env.accountRepo.recordBalanceAdjustment(
        ledgerID: env.ctx.ledgerID,
        accountID: env.investmentAccount.id,
        targetBalanceMinor: 1_030_000, // +30_000
        subtype: .valuationChange,
        occurredAtMs: utcMs(year: 2026, month: 4, day: 14),
        note: "April valuation",
        actorID: env.ctx.userID
    )

    let summary = try env.insights.monthlySummary(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOccurrenceMonth
    )
    #expect(summary.netExpenseMinor == 120_000)
    #expect(summary.disposableIncomeMinor == 0)

    let pace = try env.insights.budgetPace(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        referenceDate: utcDate(year: 2026, month: 4, day: 15),
        refundMode: .byOccurrenceMonth
    )
    #expect(pace != nil)
    #expect(pace?.limitMinor == 300_000)
    #expect(pace?.spentMinor == 120_000)
    #expect(pace?.remainingMinor == 180_000)
    #expect(pace?.spentRatio == Decimal(string: "0.4")!)
    #expect(pace?.elapsedMonthRatio == Decimal(string: "0.5")!)

    let pnl = try env.insights.investmentPnL(
        ledgerID: env.ctx.ledgerID,
        fromMs: utcMs(year: 2026, month: 4, day: 1, hour: 0),
        toMs: utcMs(year: 2026, month: 4, day: 30, hour: 23, minute: 59)
    )
    #expect(pnl.totalValuationDeltaMinor == 30_000)
    #expect(pnl.byAccount.count == 1)
    #expect(pnl.byAccount.first?.accountID == env.investmentAccount.id)
    #expect(pnl.byAccount.first?.valuationDeltaMinor == 30_000)
}

@Test func transferFeeCountsUnderFeeCategoryWhilePrincipalIsExcluded() throws {
    let env = try makeInsightsTestEnv()

    _ = try env.txRepo.createTransfer(
        CreateTransferInput(
            ledgerID: env.ctx.ledgerID,
            fromAccountID: env.debitCard.id,
            toAccountID: env.savingsCard.id,
            amountMinor: 200_000,
            feeMinor: 150,
            occurredAtMs: utcMs(year: 2026, month: 4, day: 5),
            note: "ATM withdrawal",
            actorID: env.ctx.userID
        )
    )

    let summary = try env.insights.monthlySummary(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOccurrenceMonth
    )
    #expect(summary.netExpenseMinor == 150)
    #expect(summary.disposableIncomeMinor == 0)

    let breakdown = try env.insights.categoryBreakdown(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOccurrenceMonth
    )
    #expect(breakdown.count == 1)
    #expect(breakdown.first?.categoryID == env.feeCategory.id)
    #expect(breakdown.first?.netAmountMinor == 150)
}

@Test func budgetUpsertEmitsSyncOutboxAndUpdatesInPlaceWithCarryForwardPace() throws {
    let env = try makeInsightsTestEnv()
    let nowMs = utcMs(year: 2026, month: 3, day: 1)

    try env.budgetRepo.upsertBudget(
        Budget(
            ledgerID: env.ctx.ledgerID,
            categoryID: nil,
            period: .monthly,
            yearMonth: "2026-03",
            limitMinor: 400_000,
            createdBy: env.ctx.userID,
            updatedBy: env.ctx.userID,
            createdAt: nowMs,
            updatedAt: nowMs
        ),
        actorID: env.ctx.userID
    )
    try env.budgetRepo.upsertBudget(
        Budget(
            ledgerID: env.ctx.ledgerID,
            categoryID: nil,
            period: .monthly,
            yearMonth: "2026-03",
            limitMinor: 500_000,
            createdBy: env.ctx.userID,
            updatedBy: env.ctx.userID,
            createdAt: nowMs,
            updatedAt: nowMs
        ),
        actorID: env.ctx.userID
    )

    let marchBudgets = try env.budgetRepo.listBudgets(ledgerID: env.ctx.ledgerID, yearMonth: "2026-03")
    #expect(marchBudgets.count == 1)
    #expect(marchBudgets.first?.limitMinor == 500_000)

    let outboxOps = try env.db.reader.read { db in
        try String.fetchAll(
            db,
            sql: """
            SELECT operation FROM sync_outbox
            WHERE entity_type = 'budget' AND ledger_id = ?
            ORDER BY created_at ASC, rowid ASC
            """,
            arguments: [env.ctx.ledgerID.uuidString]
        )
    }
    #expect(outboxOps == ["insert", "update"])

    // April inherits the latest earlier active monthly total budget when none is explicitly set.
    let pastPace = try env.insights.budgetPace(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        referenceDate: utcDate(year: 2026, month: 6, day: 1),
        refundMode: .byOccurrenceMonth
    )
    #expect(pastPace?.limitMinor == 500_000)
    #expect(pastPace?.elapsedMonthRatio == 1)

    let futurePace = try env.insights.budgetPace(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        referenceDate: utcDate(year: 2026, month: 3, day: 20),
        refundMode: .byOccurrenceMonth
    )
    #expect(futurePace?.elapsedMonthRatio == 0)
}

@Test func splitWriteOffAllocatesProportionallyWithRemainderToLargestReimbursableSplit() throws {
    let env = try makeInsightsTestEnv()

    let splitExpense = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debitCard.id,
            amountMinor: 30_000,
            splits: [
                SplitInput(categoryID: env.hotelCategory.id, amountMinor: 20_000, reimbursableMinor: 20_000),
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 10_000, reimbursableMinor: 10_000)
            ],
            occurredAtMs: utcMs(year: 2026, month: 4, day: 8),
            actorID: env.ctx.userID
        )
    )
    _ = try env.txRepo.writeOffReimbursement(
        expenseID: splitExpense.id,
        amountMinor: 100,
        writtenOffAtMs: utcMs(year: 2026, month: 4, day: 12),
        actorID: env.ctx.userID
    )

    let breakdown = try env.insights.categoryBreakdown(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOccurrenceMonth
    )
    // 100 * 2/3 = 66, 100 * 1/3 = 33, remainder 1 -> largest reimbursable split (Hotel) gets 67.
    #expect(breakdown.first { $0.categoryID == env.hotelCategory.id }?.netAmountMinor == 67)
    #expect(breakdown.first { $0.categoryID == env.diningCategory.id }?.netAmountMinor == 33)
}

@Test func splitWriteOffSubtractsPerSplitRefundReimbursableOffsets() throws {
    let env = try makeInsightsTestEnv()

    let detail = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debitCard.id,
            amountMinor: 80_000,
            splits: [
                SplitInput(categoryID: env.hotelCategory.id, amountMinor: 60_000, reimbursableMinor: 60_000),
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 20_000, reimbursableMinor: 20_000)
            ],
            occurredAtMs: utcMs(year: 2026, month: 4, day: 10),
            actorID: env.ctx.userID
        )
    )
    let hotelSplit = detail.splits.first { $0.categoryID == env.hotelCategory.id }!

    // Refund the entire ¥600 Hotel reimbursable split; only Dining's ¥200 receivable remains.
    _ = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: detail.id,
            parentSplitID: hotelSplit.id,
            accountID: env.debitCard.id,
            amountMinor: 60_000,
            reimbursableOffsetMinor: 60_000,
            occurredAtMs: utcMs(year: 2026, month: 4, day: 15),
            actorID: env.ctx.userID
        )
    )

    // Write off the remaining ¥200 receivable; 100% must land on Dining, ¥0 on Hotel.
    _ = try env.txRepo.writeOffReimbursement(
        expenseID: detail.id,
        amountMinor: 20_000,
        writtenOffAtMs: utcMs(year: 2026, month: 4, day: 20),
        actorID: env.ctx.userID
    )

    let breakdown = try env.insights.categoryBreakdown(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 4,
        refundMode: .byOccurrenceMonth
    )
    #expect((breakdown.first { $0.categoryID == env.hotelCategory.id }?.netAmountMinor ?? 0) == 0)
    #expect(breakdown.first { $0.categoryID == env.diningCategory.id }?.netAmountMinor == 20_000)
}

@Test func deleteBudgetSoftDeletesAndEmitsOutbox() throws {
    let env = try makeInsightsTestEnv()
    let nowMs = utcMs(year: 2026, month: 4, day: 1)
    let budget = Budget(
        ledgerID: env.ctx.ledgerID,
        categoryID: env.diningCategory.id,
        period: .monthly,
        yearMonth: "2026-04",
        limitMinor: 150_000,
        createdBy: env.ctx.userID,
        updatedBy: env.ctx.userID,
        createdAt: nowMs,
        updatedAt: nowMs
    )
    try env.budgetRepo.upsertBudget(budget, actorID: env.ctx.userID)
    try env.budgetRepo.deleteBudget(id: budget.id, actorID: env.ctx.userID)

    #expect(try env.budgetRepo.listBudgets(ledgerID: env.ctx.ledgerID, yearMonth: "2026-04").isEmpty)
    #expect(throws: BudgetRepositoryError.budgetNotFound(budget.id)) {
        try env.budgetRepo.deleteBudget(id: budget.id, actorID: env.ctx.userID)
    }

    let row = try env.db.reader.read { db in
        try Budget.fetchOne(db, key: budget.id.uuidString)
    }
    #expect(row?.deletedAt != nil)
    #expect(row?.syncVersion == 1)

    let ops = try env.db.reader.read { db in
        try String.fetchAll(
            db,
            sql: "SELECT operation FROM sync_outbox WHERE entity_type = 'budget' AND entity_id = ? ORDER BY rowid ASC",
            arguments: [budget.id.uuidString]
        )
    }
    #expect(ops == ["insert", "delete"])
}
