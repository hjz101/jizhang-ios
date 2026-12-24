import Foundation
import GRDB
import Testing
@testable import LedgerCore

private struct TestEnv {
    let db: DatabaseManager
    let ctx: BootstrapContext
    let ledgerRepo: LedgerRepository
    let accountRepo: AccountRepository
    let txRepo: TransactionRepository
    let debit: Account
    let wallet: Account
    let diningCategory: LedgerCore.Category
    let shoppingCategory: LedgerCore.Category
    let salaryCategory: LedgerCore.Category
}

private func makeTestEnv() throws -> TestEnv {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let ledgerRepo = LedgerRepository(database: db)
    let accountRepo = AccountRepository(database: db)
    let txRepo = TransactionRepository(database: db)

    let debit = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "招商储蓄卡",
            type: .debitCard,
            initialBalanceMinor: 1_000_000,
            actorID: ctx.userID
        )
    )
    let wallet = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "微信零钱",
            type: .digitalWallet,
            initialBalanceMinor: 50_000,
            actorID: ctx.userID
        )
    )

    let expenseCats = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense)
    let incomeCats = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .income)

    return TestEnv(
        db: db,
        ctx: ctx,
        ledgerRepo: ledgerRepo,
        accountRepo: accountRepo,
        txRepo: txRepo,
        debit: debit,
        wallet: wallet,
        diningCategory: expenseCats[0],
        shoppingCategory: expenseCats[2],
        salaryCategory: incomeCats[0]
    )
}

private func balanceMap(_ env: TestEnv, asOfMs: Int64? = nil) throws -> [UUID: Int64] {
    let snapshots = try env.accountRepo.listAccountBalances(ledgerID: env.ctx.ledgerID, asOfMs: asOfMs)
    return Dictionary(uniqueKeysWithValues: snapshots.map { ($0.account.id, $0.balanceMinor) })
}

@Test func splitExpenseWithPerSplitReimbursableUpdatesBalancesAndValidatesSum() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    let detail = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 80_000,
            splits: [
                SplitInput(
                    categoryID: env.diningCategory.id,
                    amountMinor: 60_000,
                    reimbursableMinor: 60_000,
                    note: "出差酒店"
                ),
                SplitInput(
                    categoryID: env.shoppingCategory.id,
                    amountMinor: 20_000,
                    reimbursableMinor: 0,
                    note: "个人买水"
                )
            ],
            occurredAtMs: t0,
            merchant: "亚朵酒店",
            note: "出差合单",
            actorID: env.ctx.userID
        )
    )

    #expect(detail.transaction.isSplit == true)
    #expect(detail.transaction.amountMinor == 80_000)
    #expect(detail.transaction.reimbursableMinor == 60_000)
    #expect(detail.transaction.reimbursementStatus == .pending)
    #expect(detail.splits.count == 2)
    #expect(detail.pendingReimbursableMinor == 60_000)

    let balances = try balanceMap(env)
    #expect(balances[env.debit.id] == 920_000)
    #expect(balances[env.ctx.receivableAccountID] == 60_000)

    let nw = try env.accountRepo.netWorth(ledgerID: env.ctx.ledgerID)
    // Initial net worth = 1_000_000 + 50_000 = 1_050_000; drop by 20_000 -> 1_030_000.
    #expect(nw.netWorthMinor == 1_030_000)
    #expect(nw.pendingReceivableMinor == 60_000)

    // Mismatched split sum must fail atomically with splitSumMismatch.
    #expect(throws: TransactionValidationError.splitSumMismatch(expected: 80_000, actual: 70_000)) {
        _ = try env.txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.debit.id,
                amountMinor: 80_000,
                splits: [
                    SplitInput(categoryID: env.diningCategory.id, amountMinor: 50_000),
                    SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 20_000)
                ],
                occurredAtMs: t0 + 1_000,
                actorID: env.ctx.userID
            )
        )
    }

    let postErrorBalances = try balanceMap(env)
    #expect(postErrorBalances[env.debit.id] == 920_000)
}

@Test func partialRefundsOffsetOriginalAndRejectOverRefundUnlessAllowed() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    let expense = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.shoppingCategory.id,
            amountMinor: 10_000,
            occurredAtMs: t0,
            merchant: "京东",
            actorID: env.ctx.userID
        )
    )
    #expect(expense.transaction.reimbursementStatus == ReimbursementStatus.none)

    _ = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: expense.id,
            accountID: env.debit.id,
            amountMinor: 3_000,
            occurredAtMs: t0 + 1_000,
            note: "部分退货1",
            actorID: env.ctx.userID
        )
    )
    _ = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: expense.id,
            accountID: env.debit.id,
            amountMinor: 4_000,
            occurredAtMs: t0 + 2_000,
            note: "部分退货2",
            actorID: env.ctx.userID
        )
    )

    let fetched = try env.txRepo.fetchLedgerTransactions(ledgerID: env.ctx.ledgerID, fromMs: nil, toMs: nil)
    let expenseDetail = try #require(fetched.first(where: { $0.id == expense.id }))
    #expect(expenseDetail.refunds.count == 2)
    #expect(expenseDetail.totalRefundedMinor == 7_000)
    #expect(expenseDetail.netPaidMinor == 3_000)
    #expect(try balanceMap(env)[env.debit.id] == 997_000)

    // Another ¥40 would bring total refunds to ¥110 > ¥100 -> rejected unless allowed.
    #expect(throws: TransactionValidationError.overRefundRequiresConfirmation(
        parentTransactionID: expense.id,
        existingRefundMinor: 7_000,
        requestedMinor: 4_000,
        limitMinor: 10_000
    )) {
        _ = try env.txRepo.createRefund(
            CreateRefundInput(
                parentTransactionID: expense.id,
                accountID: env.debit.id,
                amountMinor: 4_000,
                allowOverRefund: false,
                occurredAtMs: t0 + 3_000,
                note: "超额退款",
                actorID: env.ctx.userID
            )
        )
    }
    #expect(try balanceMap(env)[env.debit.id] == 997_000)

    // Explicit confirmation allows over-refund (e.g. shipping insurance / compensation).
    _ = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: expense.id,
            accountID: env.debit.id,
            amountMinor: 4_000,
            allowOverRefund: true,
            occurredAtMs: t0 + 4_000,
            note: "含运费险补偿",
            actorID: env.ctx.userID
        )
    )
    #expect(try balanceMap(env)[env.debit.id] == 1_001_000)

    // Refunding an income throws invalidRefundTarget.
    let income = try env.txRepo.createIncome(
        CreateIncomeInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.salaryCategory.id,
            amountMinor: 5_000,
            occurredAtMs: t0 + 5_000,
            actorID: env.ctx.userID
        )
    )
    #expect(throws: TransactionValidationError.invalidRefundTarget(income.id)) {
        _ = try env.txRepo.createRefund(
            CreateRefundInput(
                parentTransactionID: income.id,
                accountID: env.debit.id,
                amountMinor: 1_000,
                occurredAtMs: t0 + 6_000,
                actorID: env.ctx.userID
            )
        )
    }

    // Refunding a soft-deleted expense throws invalidRefundTarget.
    let deletedExpense = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.shoppingCategory.id,
            amountMinor: 2_000,
            occurredAtMs: t0 + 7_000,
            actorID: env.ctx.userID
        )
    )
    try env.txRepo.softDeleteTransaction(id: deletedExpense.id, actorID: env.ctx.userID)

    #expect(throws: TransactionValidationError.invalidRefundTarget(deletedExpense.id)) {
        _ = try env.txRepo.createRefund(
            CreateRefundInput(
                parentTransactionID: deletedExpense.id,
                accountID: env.debit.id,
                amountMinor: 500,
                occurredAtMs: t0 + 8_000,
                actorID: env.ctx.userID
            )
        )
    }
}

@Test func refundOnReimbursableExpenseOffsetsReceivableFirstByDefault() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    let exp1 = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.diningCategory.id,
            amountMinor: 30_000,
            reimbursableMinor: 20_000,
            occurredAtMs: t0,
            actorID: env.ctx.userID
        )
    )
    #expect(try balanceMap(env)[env.ctx.receivableAccountID] == 20_000)

    // Default nil offset -> offsets receivable first (¥150).
    let defaultRefund = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: exp1.id,
            accountID: env.debit.id,
            amountMinor: 15_000,
            reimbursableOffsetMinor: nil,
            occurredAtMs: t0 + 1_000,
            actorID: env.ctx.userID
        )
    )
    #expect(defaultRefund.refundReimbursableOffsetMinor == 15_000)
    #expect(try balanceMap(env)[env.ctx.receivableAccountID] == 5_000)
    let nwAfterDefault = try env.accountRepo.netWorth(ledgerID: env.ctx.ledgerID)
    // Personal spend stayed ¥100 (10_000).
    #expect(nwAfterDefault.netWorthMinor == 1_040_000)

    // Second scenario: explicit offset ¥50 reduces receivable by ¥50 and personal spend by ¥100.
    let exp2 = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.diningCategory.id,
            amountMinor: 30_000,
            reimbursableMinor: 20_000,
            occurredAtMs: t0 + 2_000,
            actorID: env.ctx.userID
        )
    )
    // Receivable is now 5_000 + 20_000 = 25_000; net worth is 1_040_000 - 10_000 = 1_030_000.
    let explicitRefund = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: exp2.id,
            accountID: env.debit.id,
            amountMinor: 15_000,
            reimbursableOffsetMinor: 5_000,
            occurredAtMs: t0 + 3_000,
            actorID: env.ctx.userID
        )
    )
    #expect(explicitRefund.refundReimbursableOffsetMinor == 5_000)
    #expect(try balanceMap(env)[env.ctx.receivableAccountID] == 20_000)
    let nwAfterExplicit = try env.accountRepo.netWorth(ledgerID: env.ctx.ledgerID)
    // Refund increased debit by 15_000 and decreased receivable by 5_000 -> net worth +10_000.
    #expect(nwAfterExplicit.netWorthMinor == 1_040_000)

    // Explicit offset exceeding pending reimbursable is rejected.
    #expect(throws: TransactionValidationError.invalidReimbursableOffset(requestedMinor: 6_000, maxAllowedMinor: 5_000)) {
        _ = try env.txRepo.createRefund(
            CreateRefundInput(
                parentTransactionID: exp1.id,
                accountID: env.debit.id,
                amountMinor: 10_000,
                reimbursableOffsetMinor: 6_000,
                occurredAtMs: t0 + 4_000,
                actorID: env.ctx.userID
            )
        )
    }

    // Offsetting remaining ¥50 transitions parent exp1 from pending to settled.
    _ = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: exp1.id,
            accountID: env.debit.id,
            amountMinor: 5_000,
            reimbursableOffsetMinor: nil,
            occurredAtMs: t0 + 5_000,
            actorID: env.ctx.userID
        )
    )
    let exp1Row = try env.db.reader.read { db in
        try Transaction.fetchOne(db, key: exp1.id.uuidString)
    }
    #expect(exp1Row?.reimbursementStatus == .settled)
}

@Test func batchReimbursementSettlementAndWriteOff() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    let exp1 = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.diningCategory.id,
            amountMinor: 20_000,
            reimbursableMinor: 20_000,
            occurredAtMs: t0,
            actorID: env.ctx.userID
        )
    )
    let exp2 = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.shoppingCategory.id,
            amountMinor: 15_000,
            reimbursableMinor: 15_000,
            occurredAtMs: t0 + 1_000,
            actorID: env.ctx.userID
        )
    )

    let pendingBefore = try env.txRepo.listPendingReimbursements(ledgerID: env.ctx.ledgerID)
    #expect(pendingBefore.count == 2)
    #expect(pendingBefore[0].pendingMinor == 20_000)
    #expect(pendingBefore[1].pendingMinor == 15_000)

    let settlement = try env.txRepo.settleReimbursements(
        SettleReimbursementsInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            allocations: [
                ReimbursementAllocationInput(expenseID: exp1.id, settledMinor: 20_000),
                ReimbursementAllocationInput(expenseID: exp2.id, settledMinor: 10_000)
            ],
            occurredAtMs: t0 + 2_000,
            note: "公司报销打款",
            actorID: env.ctx.userID
        )
    )

    #expect(settlement.kind == .reimbursementSettlement)
    #expect(settlement.amountMinor == 30_000)

    let afterSettleRows = try env.db.reader.read { db in
        (
            exp1: try Transaction.fetchOne(db, key: exp1.id.uuidString),
            exp2: try Transaction.fetchOne(db, key: exp2.id.uuidString),
            links: try ReimbursementLink.filter(Column("settlement_transaction_id") == settlement.id.uuidString).fetchAll(db)
        )
    }
    #expect(afterSettleRows.exp1?.reimbursementStatus == .settled)
    #expect(afterSettleRows.exp1?.reimbursedMinor == 20_000)
    #expect(afterSettleRows.exp2?.reimbursementStatus == .partial)
    #expect(afterSettleRows.exp2?.reimbursedMinor == 10_000)
    #expect(afterSettleRows.links.count == 2)
    let settleOutbox = try env.db.reader.read { db in
        try String.fetchAll(
            db,
            sql: """
            SELECT entity_type || ':' || operation
            FROM sync_outbox
            WHERE entity_type IN ('reimbursement_link', 'transaction')
            """
        )
    }
    #expect(settleOutbox.filter { $0 == "reimbursement_link:insert" }.count == 2)
    #expect(settleOutbox.filter { $0 == "transaction:update" }.count == 2)
    #expect(try balanceMap(env)[env.ctx.receivableAccountID] == 5_000)
    #expect(try balanceMap(env)[env.debit.id] == 995_000)

    let pendingAfterSettle = try env.txRepo.listPendingReimbursements(ledgerID: env.ctx.ledgerID)
    #expect(pendingAfterSettle.count == 1)
    #expect(pendingAfterSettle[0].id == exp2.id)
    #expect(pendingAfterSettle[0].pendingMinor == 5_000)

    // Write off remaining ¥50 on second expense.
    let writtenOff = try env.txRepo.writeOffReimbursement(
        expenseID: exp2.id,
        amountMinor: nil,
        writtenOffAtMs: t0 + 5_000,
        actorID: env.ctx.userID
    )
    #expect(writtenOff.reimbursementStatus == .writtenOff)
    #expect(writtenOff.writtenOffMinor == 5_000)
    #expect(writtenOff.writtenOffAt == t0 + 5_000)
    #expect(try balanceMap(env)[env.ctx.receivableAccountID] == 0)
    #expect(try env.txRepo.listPendingReimbursements(ledgerID: env.ctx.ledgerID).isEmpty)
    #expect(try balanceMap(env, asOfMs: t0 + 4_999)[env.ctx.receivableAccountID] == 5_000)
}

@Test func transferExcludesPrincipalFromSpendAndDeductsFee() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000
    let nwBefore = try env.accountRepo.netWorth(ledgerID: env.ctx.ledgerID).netWorthMinor

    let transfer = try env.txRepo.createTransfer(
        CreateTransferInput(
            ledgerID: env.ctx.ledgerID,
            fromAccountID: env.debit.id,
            toAccountID: env.wallet.id,
            amountMinor: 500_000,
            feeMinor: 500,
            occurredAtMs: t0,
            note: "微信提现反向测试",
            actorID: env.ctx.userID
        )
    )

    #expect(transfer.kind == .transfer)
    #expect(transfer.amountMinor == 500_000)
    #expect(transfer.feeMinor == 500)
    #expect(transfer.counterpartyAccountID == env.wallet.id)

    let balances = try balanceMap(env)
    #expect(balances[env.debit.id] == 499_500)
    #expect(balances[env.wallet.id] == 550_000)

    let nwAfter = try env.accountRepo.netWorth(ledgerID: env.ctx.ledgerID).netWorthMinor
    #expect(nwBefore - nwAfter == 500)

    #expect(throws: TransactionValidationError.invalidTransferAccounts) {
        _ = try env.txRepo.createTransfer(
            CreateTransferInput(
                ledgerID: env.ctx.ledgerID,
                fromAccountID: env.debit.id,
                toAccountID: env.debit.id,
                amountMinor: 1_000,
                occurredAtMs: t0 + 1_000,
                actorID: env.ctx.userID
            )
        )
    }
}

@Test func rejectsCrossLedgerAndReceivableAccountReferences() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000
    let otherLedger = try env.ledgerRepo.createLedger(
        name: "备用账本",
        kind: .sharedReserved,
        ownerID: env.ctx.userID
    )
    let otherAccount = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: otherLedger.id,
            name: "备用卡",
            type: .debitCard,
            actorID: env.ctx.userID
        )
    )

    // Cross-ledger account on expense
    #expect(throws: TransactionValidationError.crossLedgerReference(
        expectedLedgerID: env.ctx.ledgerID,
        entityID: otherAccount.id
    )) {
        _ = try env.txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: env.ctx.ledgerID,
                accountID: otherAccount.id,
                amountMinor: 1_000,
                occurredAtMs: t0,
                actorID: env.ctx.userID
            )
        )
    }

    // Receivable account disallowed directly on expense, income, and transfer
    #expect(throws: TransactionValidationError.receivableAccountNotAllowed(accountID: env.ctx.receivableAccountID)) {
        _ = try env.txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.ctx.receivableAccountID,
                amountMinor: 1_000,
                occurredAtMs: t0,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: TransactionValidationError.receivableAccountNotAllowed(accountID: env.ctx.receivableAccountID)) {
        _ = try env.txRepo.createIncome(
            CreateIncomeInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.ctx.receivableAccountID,
                amountMinor: 1_000,
                occurredAtMs: t0,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: TransactionValidationError.receivableAccountNotAllowed(accountID: env.ctx.receivableAccountID)) {
        _ = try env.txRepo.createTransfer(
            CreateTransferInput(
                ledgerID: env.ctx.ledgerID,
                fromAccountID: env.debit.id,
                toAccountID: env.ctx.receivableAccountID,
                amountMinor: 1_000,
                occurredAtMs: t0,
                actorID: env.ctx.userID
            )
        )
    }

    // Cross-ledger refund account rejected
    let exp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 5_000,
            occurredAtMs: t0,
            actorID: env.ctx.userID
        )
    )
    #expect(throws: TransactionValidationError.crossLedgerReference(
        expectedLedgerID: env.ctx.ledgerID,
        entityID: otherAccount.id
    )) {
        _ = try env.txRepo.createRefund(
            CreateRefundInput(
                parentTransactionID: exp.id,
                accountID: otherAccount.id,
                amountMinor: 1_000,
                occurredAtMs: t0 + 1_000,
                actorID: env.ctx.userID
            )
        )
    }
}

@Test func splitRefundCapsOffsetToSplitReimbursableAndChecksSplitLimit() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    let detail = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 80_000,
            splits: [
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 60_000, reimbursableMinor: 60_000),
                SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 20_000, reimbursableMinor: 0)
            ],
            occurredAtMs: t0,
            actorID: env.ctx.userID
        )
    )
    let waterSplit = detail.splits[1]

    // Refunding the non-reimbursable split defaults offset to 0, leaving receivable untouched.
    let waterRefund = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: detail.id,
            parentSplitID: waterSplit.id,
            accountID: env.debit.id,
            amountMinor: 10_000,
            reimbursableOffsetMinor: nil,
            occurredAtMs: t0 + 1_000,
            actorID: env.ctx.userID
        )
    )
    #expect(waterRefund.refundReimbursableOffsetMinor == 0)
    #expect(waterRefund.categoryID == env.shoppingCategory.id)
    #expect(try balanceMap(env)[env.ctx.receivableAccountID] == 60_000)

    // Refunding past the split's own amount requires confirmation even when below total parent expense.
    #expect(throws: TransactionValidationError.overRefundRequiresConfirmation(
        parentTransactionID: detail.id,
        existingRefundMinor: 10_000,
        requestedMinor: 15_000,
        limitMinor: 20_000
    )) {
        _ = try env.txRepo.createRefund(
            CreateRefundInput(
                parentTransactionID: detail.id,
                parentSplitID: waterSplit.id,
                accountID: env.debit.id,
                amountMinor: 15_000,
                allowOverRefund: false,
                occurredAtMs: t0 + 2_000,
                actorID: env.ctx.userID
            )
        )
    }
}

@Test func writeOffValidatesTimestampAndAmount() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    let exp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 10_000,
            reimbursableMinor: 10_000,
            occurredAtMs: t0,
            actorID: env.ctx.userID
        )
    )

    #expect(throws: TransactionValidationError.invalidWriteOffTimestamp(
        writtenOffAtMs: t0 - 1,
        expenseOccurredAtMs: t0
    )) {
        _ = try env.txRepo.writeOffReimbursement(
            expenseID: exp.id,
            amountMinor: 5_000,
            writtenOffAtMs: t0 - 1,
            actorID: env.ctx.userID
        )
    }

    #expect(throws: TransactionValidationError.invalidWriteOffAmount(requestedMinor: 12_000, pendingMinor: 10_000)) {
        _ = try env.txRepo.writeOffReimbursement(
            expenseID: exp.id,
            amountMinor: 12_000,
            writtenOffAtMs: t0 + 1_000,
            actorID: env.ctx.userID
        )
    }
}

@Test func softDeleteReversesRefundAndSettlementAndBlocksReferencedExpense() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    let exp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 20_000,
            reimbursableMinor: 20_000,
            occurredAtMs: t0,
            actorID: env.ctx.userID
        )
    )
    let refund = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: exp.id,
            accountID: env.debit.id,
            amountMinor: 20_000,
            occurredAtMs: t0 + 1_000,
            actorID: env.ctx.userID
        )
    )
    #expect(try env.db.reader.read { try Transaction.fetchOne($0, key: exp.id.uuidString) }?.reimbursementStatus == .settled)

    // Deleting referenced expense must fail.
    #expect(throws: TransactionValidationError.cannotDeleteReferencedExpense(exp.id)) {
        try env.txRepo.softDeleteTransaction(id: exp.id, actorID: env.ctx.userID)
    }

    // Deleting the refund restores parent status to pending and receivable to 20_000.
    try env.txRepo.softDeleteTransaction(id: refund.id, actorID: env.ctx.userID)
    #expect(try env.db.reader.read { try Transaction.fetchOne($0, key: exp.id.uuidString) }?.reimbursementStatus == .pending)
    #expect(try balanceMap(env)[env.ctx.receivableAccountID] == 20_000)

    // Settle and verify deleting settlement reverses reimbursedMinor, status, and links.
    let settlement = try env.txRepo.settleReimbursements(
        SettleReimbursementsInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            allocations: [ReimbursementAllocationInput(expenseID: exp.id, settledMinor: 20_000)],
            occurredAtMs: t0 + 2_000,
            actorID: env.ctx.userID
        )
    )
    #expect(throws: TransactionValidationError.cannotDeleteReferencedExpense(exp.id)) {
        try env.txRepo.softDeleteTransaction(id: exp.id, actorID: env.ctx.userID)
    }
    try env.txRepo.softDeleteTransaction(id: settlement.id, actorID: env.ctx.userID)

    let afterDelete = try env.db.reader.read { db in
        (
            exp: try Transaction.fetchOne(db, key: exp.id.uuidString),
            activeLinks: try ReimbursementLink
                .filter(Column("settlement_transaction_id") == settlement.id.uuidString && Column("deleted_at") == nil)
                .fetchCount(db)
        )
    }
    #expect(afterDelete.exp?.reimbursedMinor == 0)
    #expect(afterDelete.exp?.reimbursementStatus == .pending)
    #expect(afterDelete.activeLinks == 0)
    #expect(try balanceMap(env)[env.ctx.receivableAccountID] == 20_000)

    // Now the unreferenced split expense can be soft-deleted cleanly.
    let splitExp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 10_000,
            splits: [
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 6_000),
                SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 4_000)
            ],
            occurredAtMs: t0 + 3_000,
            actorID: env.ctx.userID
        )
    )
    try env.txRepo.softDeleteTransaction(id: splitExp.id, actorID: env.ctx.userID)
    let activeSplits = try env.db.reader.read { db in
        try TransactionSplit
            .filter(Column("transaction_id") == splitExp.id.uuidString && Column("deleted_at") == nil)
            .fetchCount(db)
    }
    #expect(activeSplits == 0)
}

@Test func fetchLedgerTransactionsIncludesCrossMonthRefundsAndEmitsSyncOutbox() throws {
    let env = try makeTestEnv()
    let jan: Int64 = 1_704_067_200_000
    let feb: Int64 = 1_706_745_600_000

    let exp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 30_000,
            splits: [
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 20_000, reimbursableMinor: 20_000),
                SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 10_000, reimbursableMinor: 0)
            ],
            occurredAtMs: jan,
            actorID: env.ctx.userID
        )
    )
    let refund = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: exp.id,
            accountID: env.debit.id,
            amountMinor: 5_000,
            occurredAtMs: feb,
            actorID: env.ctx.userID
        )
    )

    let janOnly = try env.txRepo.fetchLedgerTransactions(
        ledgerID: env.ctx.ledgerID,
        fromMs: jan,
        toMs: jan + 1_000
    )
    #expect(janOnly.count == 1)
    #expect(janOnly[0].id == exp.id)
    #expect(janOnly[0].refunds.map(\.id) == [refund.id])
    #expect(janOnly[0].netPaidMinor == 25_000)
    #expect(janOnly[0].pendingReimbursableMinor == 15_000)

    let outboxTypes = try env.db.reader.read { db in
        try String.fetchAll(
            db,
            sql: """
            SELECT entity_type || ':' || operation
            FROM sync_outbox
            WHERE entity_type IN ('transaction', 'transaction_split', 'reimbursement_link')
            ORDER BY created_at ASC
            """
        )
    }
    #expect(outboxTypes.filter { $0 == "transaction:insert" }.count == 2)
    #expect(outboxTypes.filter { $0 == "transaction_split:insert" }.count == 2)
}

@Test func splitExpenseValidatesTopLevelReimbursableMatchesSplitSum() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    #expect(throws: TransactionValidationError.splitReimbursableSumMismatch(expected: 60_000, actual: 10_000)) {
        _ = try env.txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.debit.id,
                amountMinor: 80_000,
                reimbursableMinor: 10_000,
                splits: [
                    SplitInput(categoryID: env.diningCategory.id, amountMinor: 60_000, reimbursableMinor: 60_000),
                    SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 20_000, reimbursableMinor: 0)
                ],
                occurredAtMs: t0,
                actorID: env.ctx.userID
            )
        )
    }

    let countAfterRejection = try env.db.reader.read { db in
        try Transaction.filter(Column("ledger_id") == env.ctx.ledgerID.uuidString).fetchCount(db)
    }
    #expect(countAfterRejection == 0)

    let accepted = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 80_000,
            reimbursableMinor: 60_000,
            splits: [
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 60_000, reimbursableMinor: 60_000),
                SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 20_000, reimbursableMinor: 0)
            ],
            occurredAtMs: t0 + 1_000,
            actorID: env.ctx.userID
        )
    )
    #expect(accepted.transaction.isSplit == true)
    #expect(accepted.transaction.reimbursableMinor == 60_000)
    #expect(accepted.transaction.reimbursementStatus == .pending)
}

@Test func fetchLedgerTransactionsSubqueryReturnsChildEntitiesAndIsolatesLedgers() throws {
    let env = try makeTestEnv()
    let jan: Int64 = 1_704_067_200_000
    let feb: Int64 = 1_706_745_600_000
    let mar: Int64 = 1_709_251_200_000

    let primaryExp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 30_000,
            reimbursableMinor: 20_000,
            splits: [
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 20_000, reimbursableMinor: 20_000),
                SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 10_000, reimbursableMinor: 0)
            ],
            occurredAtMs: jan,
            actorID: env.ctx.userID
        )
    )
    let primaryRefund = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: primaryExp.id,
            accountID: env.debit.id,
            amountMinor: 5_000,
            occurredAtMs: feb,
            actorID: env.ctx.userID
        )
    )
    let primarySettlement = try env.txRepo.settleReimbursements(
        SettleReimbursementsInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            allocations: [ReimbursementAllocationInput(expenseID: primaryExp.id, settledMinor: 15_000)],
            occurredAtMs: mar,
            actorID: env.ctx.userID
        )
    )

    // Populate a second ledger with transactions in the exact same time window.
    let otherLedger = try env.ledgerRepo.createLedger(
        name: "另一账本",
        kind: .sharedReserved,
        ownerID: env.ctx.userID
    )
    let otherAccount = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: otherLedger.id,
            name: "另一账户",
            type: .debitCard,
            initialBalanceMinor: 100_000,
            actorID: env.ctx.userID
        )
    )
    let otherExp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: otherLedger.id,
            accountID: otherAccount.id,
            amountMinor: 12_000,
            reimbursableMinor: 12_000,
            occurredAtMs: jan,
            actorID: env.ctx.userID
        )
    )
    _ = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: otherExp.id,
            accountID: otherAccount.id,
            amountMinor: 2_000,
            occurredAtMs: feb,
            actorID: env.ctx.userID
        )
    )
    _ = try env.txRepo.settleReimbursements(
        SettleReimbursementsInput(
            ledgerID: otherLedger.id,
            accountID: otherAccount.id,
            allocations: [ReimbursementAllocationInput(expenseID: otherExp.id, settledMinor: 10_000)],
            occurredAtMs: mar,
            actorID: env.ctx.userID
        )
    )

    // Inject corrupted cross-ledger child rows pointing at primaryExp to confirm explicit ledger_id filtering.
    try env.db.writer.write { db in
        try TransactionSplit(
            ledgerID: otherLedger.id,
            transactionID: primaryExp.id,
            categoryID: env.diningCategory.id,
            amountMinor: 1_000,
            createdBy: env.ctx.userID,
            updatedBy: env.ctx.userID,
            createdAt: jan,
            updatedAt: jan
        ).insert(db)
        try Transaction(
            ledgerID: otherLedger.id,
            kind: .refund,
            amountMinor: 1_000,
            occurredAt: feb,
            accountID: otherAccount.id,
            parentTransactionID: primaryExp.id,
            createdBy: env.ctx.userID,
            updatedBy: env.ctx.userID,
            createdAt: feb,
            updatedAt: feb
        ).insert(db)
        try ReimbursementLink(
            ledgerID: otherLedger.id,
            settlementTransactionID: primarySettlement.id,
            expenseTransactionID: primaryExp.id,
            settledMinor: 1_000,
            createdBy: env.ctx.userID,
            updatedBy: env.ctx.userID,
            createdAt: mar,
            updatedAt: mar
        ).insert(db)
    }

    let janOnly = try env.txRepo.fetchLedgerTransactions(
        ledgerID: env.ctx.ledgerID,
        fromMs: jan,
        toMs: jan + 1_000
    )
    #expect(janOnly.count == 1)
    #expect(janOnly[0].id == primaryExp.id)
    #expect(janOnly[0].splits.count == 2)
    #expect(janOnly[0].splits.allSatisfy { $0.ledgerID == env.ctx.ledgerID })
    #expect(janOnly[0].refunds.map(\.id) == [primaryRefund.id])
    #expect(janOnly[0].reimbursementLinks.count == 1)
    #expect(janOnly[0].reimbursementLinks[0].settlementTransactionID == primarySettlement.id)
    #expect(janOnly[0].reimbursementLinks[0].ledgerID == env.ctx.ledgerID)
    #expect(janOnly[0].netPaidMinor == 25_000)
    #expect(janOnly[0].pendingReimbursableMinor == 0)

    let allPrimary = try env.txRepo.fetchLedgerTransactions(
        ledgerID: env.ctx.ledgerID,
        fromMs: nil,
        toMs: nil
    )
    #expect(allPrimary.count == 3)
    #expect(allPrimary.allSatisfy { $0.transaction.ledgerID == env.ctx.ledgerID })
    let settlementDetail = try #require(allPrimary.first(where: { $0.id == primarySettlement.id }))
    #expect(settlementDetail.reimbursementLinks.count == 1)
    #expect(settlementDetail.reimbursementLinks[0].expenseTransactionID == primaryExp.id)
}

@Test func fetchRecentExpensesLimitsOrdersIsolatesAndHydratesDetails() throws {
    let env = try makeTestEnv()
    let otherLedger = try env.ledgerRepo.createLedger(name: "其他账本", kind: .personal, ownerID: env.ctx.userID)
    let otherAccount = try env.accountRepo.createAccount(
        CreateAccountInput(ledgerID: otherLedger.id, name: "其他卡", type: .debitCard, actorID: env.ctx.userID)
    )

    let t1: Int64 = 1_700_000_001_000
    let t2: Int64 = 1_700_000_002_000
    let t3: Int64 = 1_700_000_003_000
    let t4: Int64 = 1_700_000_004_000

    let oldest = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.diningCategory.id,
            amountMinor: 1_000,
            occurredAtMs: t1,
            actorID: env.ctx.userID
        )
    ).transaction
    let middle = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 10_000,
            splits: [
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 6_000),
                SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 4_000)
            ],
            occurredAtMs: t2,
            actorID: env.ctx.userID
        )
    ).transaction
    let middleRefund = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: middle.id,
            accountID: env.debit.id,
            amountMinor: 2_000,
            occurredAtMs: t4,
            actorID: env.ctx.userID
        )
    )
    let newest = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.diningCategory.id,
            amountMinor: 3_000,
            occurredAtMs: t3,
            actorID: env.ctx.userID
        )
    ).transaction
    let deletedExpense = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.diningCategory.id,
            amountMinor: 5_000,
            occurredAtMs: t4,
            actorID: env.ctx.userID
        )
    ).transaction
    try env.txRepo.softDeleteTransaction(id: deletedExpense.id, actorID: env.ctx.userID)

    // Non-expense rows and other-ledger expenses must be excluded.
    _ = try env.txRepo.createIncome(
        CreateIncomeInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 20_000,
            occurredAtMs: t4 + 1_000,
            actorID: env.ctx.userID
        )
    )
    _ = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: otherLedger.id,
            accountID: otherAccount.id,
            amountMinor: 9_000,
            occurredAtMs: t4 + 2_000,
            actorID: env.ctx.userID
        )
    )

    let recentTwo = try env.txRepo.fetchRecentExpenses(ledgerID: env.ctx.ledgerID, limit: 2)
    #expect(recentTwo.map(\.id) == [newest.id, middle.id])
    #expect(recentTwo[1].splits.count == 2)
    #expect(recentTwo[1].refunds.map(\.id) == [middleRefund.id])
    #expect(recentTwo[1].netPaidMinor == 8_000)

    let allExpenses = try env.txRepo.fetchRecentExpenses(ledgerID: env.ctx.ledgerID, limit: 10)
    #expect(allExpenses.map(\.id) == [newest.id, middle.id, oldest.id])
    #expect(try env.txRepo.fetchRecentExpenses(ledgerID: env.ctx.ledgerID, limit: 0).isEmpty)
}

@Test func updateTransactionEditsUnreferencedExpenseRewritesSplitsAndProtectsReferencedExpense() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    let original = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.diningCategory.id,
            amountMinor: 10_000,
            reimbursableMinor: 0,
            occurredAtMs: t0,
            merchant: "旧商户",
            note: "旧备注",
            actorID: env.ctx.userID
        )
    )

    // Unreferenced expense can change amount, account, reimbursable, and become split atomically.
    let editedSplit = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: original.id,
            amountMinor: 25_000,
            occurredAtMs: t0 + 1_000,
            accountID: env.wallet.id,
            categoryID: nil,
            merchant: "新商户",
            note: "拆单编辑",
            reimbursableMinor: 15_000,
            splits: [
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 15_000, reimbursableMinor: 15_000, note: "公费"),
                SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 10_000, reimbursableMinor: 0, note: "自费")
            ],
            actorID: env.ctx.userID
        )
    )
    #expect(editedSplit.transaction.amountMinor == 25_000)
    #expect(editedSplit.transaction.accountID == env.wallet.id)
    #expect(editedSplit.transaction.reimbursableMinor == 15_000)
    #expect(editedSplit.transaction.reimbursementStatus == .pending)
    #expect(editedSplit.transaction.isSplit == true)
    #expect(editedSplit.transaction.syncVersion == 1)
    #expect(editedSplit.splits.count == 2)
    #expect(try balanceMap(env)[env.debit.id] == 1_000_000)
    #expect(try balanceMap(env)[env.wallet.id] == 25_000)
    #expect(try balanceMap(env)[env.ctx.receivableAccountID] == 15_000)

    // Rewriting splits soft-deletes old splits and inserts new splits.
    let oldSplitIDs = Set(editedSplit.splits.map(\.id))
    let rewritten = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: original.id,
            amountMinor: 20_000,
            occurredAtMs: t0 + 2_000,
            accountID: env.wallet.id,
            merchant: "再编辑",
            note: "重写拆单",
            reimbursableMinor: 10_000,
            splits: [
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 10_000, reimbursableMinor: 10_000, note: "新公费"),
                SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 10_000, reimbursableMinor: 0, note: "新自费")
            ],
            actorID: env.ctx.userID
        )
    )
    #expect(rewritten.splits.count == 2)
    #expect(Set(rewritten.splits.map(\.id)).isDisjoint(with: oldSplitIDs))
    let deletedOldSplits = try env.db.reader.read { db in
        try TransactionSplit
            .filter(oldSplitIDs.map(\.uuidString).contains(Column("id")) && Column("deleted_at") != nil)
            .fetchCount(db)
    }
    #expect(deletedOldSplits == 2)

    // Once a refund references the expense, financial fields are locked while metadata remains editable.
    _ = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: original.id,
            accountID: env.wallet.id,
            amountMinor: 5_000,
            occurredAtMs: t0 + 3_000,
            actorID: env.ctx.userID
        )
    )
    let splitInputs = rewritten.splits.map {
        SplitInput(categoryID: $0.categoryID, amountMinor: $0.amountMinor, reimbursableMinor: $0.reimbursableMinor, note: $0.note)
    }
    #expect(throws: TransactionValidationError.cannotModifyAmountsOnReferencedExpense(original.id)) {
        _ = try env.txRepo.updateTransaction(
            UpdateTransactionInput(
                transactionID: original.id,
                amountMinor: 21_000,
                occurredAtMs: t0 + 2_000,
                accountID: env.wallet.id,
                reimbursableMinor: 10_000,
                splits: splitInputs,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: TransactionValidationError.cannotModifyAmountsOnReferencedExpense(original.id)) {
        _ = try env.txRepo.updateTransaction(
            UpdateTransactionInput(
                transactionID: original.id,
                amountMinor: 20_000,
                occurredAtMs: t0 + 2_000,
                accountID: env.debit.id,
                reimbursableMinor: 10_000,
                splits: splitInputs,
                actorID: env.ctx.userID
            )
        )
    }
    let metadataEdited = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: original.id,
            amountMinor: 20_000,
            occurredAtMs: t0 + 2_500,
            accountID: env.wallet.id,
            merchant: "元数据更新",
            note: "备注更新",
            reimbursableMinor: 10_000,
            splits: splitInputs,
            actorID: env.ctx.userID
        )
    )
    #expect(metadataEdited.transaction.merchant == "元数据更新")
    #expect(metadataEdited.transaction.note == "备注更新")
    #expect(metadataEdited.transaction.occurredAt == t0 + 2_500)
}

@Test func updateTransactionHandlesIncomeTransferRefundAdjustmentAndRejectsUnsupportedKinds() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    let income = try env.txRepo.createIncome(
        CreateIncomeInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.salaryCategory.id,
            amountMinor: 50_000,
            occurredAtMs: t0,
            merchant: "公司",
            actorID: env.ctx.userID
        )
    )
    let editedIncome = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: income.id,
            amountMinor: 60_000,
            occurredAtMs: t0 + 100,
            accountID: env.wallet.id,
            categoryID: env.salaryCategory.id,
            merchant: "兼职",
            note: "调增",
            actorID: env.ctx.userID
        )
    )
    #expect(editedIncome.transaction.amountMinor == 60_000)
    #expect(editedIncome.transaction.accountID == env.wallet.id)

    let transfer = try env.txRepo.createTransfer(
        CreateTransferInput(
            ledgerID: env.ctx.ledgerID,
            fromAccountID: env.debit.id,
            toAccountID: env.wallet.id,
            amountMinor: 10_000,
            feeMinor: 100,
            occurredAtMs: t0,
            actorID: env.ctx.userID
        )
    )
    let editedTransfer = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: transfer.id,
            amountMinor: 20_000,
            feeMinor: 200,
            occurredAtMs: t0 + 200,
            accountID: env.wallet.id,
            counterpartyAccountID: env.debit.id,
            note: "反向转账",
            actorID: env.ctx.userID
        )
    )
    #expect(editedTransfer.transaction.amountMinor == 20_000)
    #expect(editedTransfer.transaction.feeMinor == 200)
    #expect(editedTransfer.transaction.accountID == env.wallet.id)
    #expect(editedTransfer.transaction.counterpartyAccountID == env.debit.id)

    // Refund update checks over-refund cap and offset <= amountMinor.
    let exp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.diningCategory.id,
            amountMinor: 10_000,
            reimbursableMinor: 6_000,
            occurredAtMs: t0,
            actorID: env.ctx.userID
        )
    )
    let refund = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: exp.id,
            accountID: env.debit.id,
            amountMinor: 5_000,
            occurredAtMs: t0 + 100,
            actorID: env.ctx.userID
        )
    )
    #expect(throws: TransactionValidationError.overRefundRequiresConfirmation(
        parentTransactionID: exp.id,
        existingRefundMinor: 0,
        requestedMinor: 12_000,
        limitMinor: 10_000
    )) {
        _ = try env.txRepo.updateTransaction(
            UpdateTransactionInput(
                transactionID: refund.id,
                amountMinor: 12_000,
                occurredAtMs: t0 + 100,
                accountID: env.debit.id,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: TransactionValidationError.invalidReimbursableOffset(requestedMinor: 5_000, maxAllowedMinor: 4_000)) {
        _ = try env.txRepo.updateTransaction(
            UpdateTransactionInput(
                transactionID: refund.id,
                amountMinor: 4_000,
                occurredAtMs: t0 + 100,
                accountID: env.debit.id,
                actorID: env.ctx.userID
            )
        )
    }
    let editedRefund = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: refund.id,
            amountMinor: 8_000,
            occurredAtMs: t0 + 300,
            accountID: env.wallet.id,
            note: "退回零钱",
            actorID: env.ctx.userID
        )
    )
    #expect(editedRefund.transaction.amountMinor == 8_000)
    #expect(editedRefund.transaction.accountID == env.wallet.id)

    // Balance adjustment preserves signedDeltaMinor while editing occurredAtMs and note.
    let delta = try env.accountRepo.recordBalanceAdjustment(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debit.id,
        targetBalanceMinor: 1_000_000,
        subtype: .calibration,
        occurredAtMs: t0 + 400,
        note: "初始校准",
        actorID: env.ctx.userID
    )
    let adj = try #require(env.txRepo.fetchLedgerTransactions(ledgerID: env.ctx.ledgerID, fromMs: nil, toMs: nil)
        .first(where: { $0.transaction.kind == .balanceAdjustment }))
    let editedAdj = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: adj.id,
            amountMinor: 999_999,
            occurredAtMs: t0 + 500,
            accountID: env.wallet.id,
            note: "校准备注",
            actorID: env.ctx.userID
        )
    )
    #expect(editedAdj.transaction.signedDeltaMinor == delta)
    #expect(editedAdj.transaction.accountID == env.debit.id)
    #expect(editedAdj.transaction.occurredAt == t0 + 500)
    #expect(editedAdj.transaction.note == "校准备注")

    // Settlement and salaryCredit are rejected with unsupportedEditKind.
    let exp2 = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 5_000,
            reimbursableMinor: 5_000,
            occurredAtMs: t0,
            actorID: env.ctx.userID
        )
    )
    let settlement = try env.txRepo.settleReimbursements(
        SettleReimbursementsInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            allocations: [ReimbursementAllocationInput(expenseID: exp2.id, settledMinor: 5_000)],
            occurredAtMs: t0 + 600,
            actorID: env.ctx.userID
        )
    )
    #expect(throws: TransactionValidationError.unsupportedEditKind(.reimbursementSettlement)) {
        _ = try env.txRepo.updateTransaction(
            UpdateTransactionInput(
                transactionID: settlement.id,
                amountMinor: 5_000,
                occurredAtMs: t0 + 600,
                accountID: env.debit.id,
                actorID: env.ctx.userID
            )
        )
    }

    let salaryRepo = SalaryRepository(database: env.db)
    _ = try salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-04",
            payDateMs: t0 + 700,
            salaryAccountID: env.debit.id,
            housingFundAccountID: nil,
            baseSalaryMinor: 100_000,
            actorID: env.ctx.userID
        )
    )
    let salaryTx = try #require(env.txRepo.fetchLedgerTransactions(ledgerID: env.ctx.ledgerID, fromMs: nil, toMs: nil)
        .first(where: { $0.transaction.kind == .salaryCredit }))
    #expect(throws: TransactionValidationError.unsupportedEditKind(.salaryCredit)) {
        _ = try env.txRepo.updateTransaction(
            UpdateTransactionInput(
                transactionID: salaryTx.id,
                amountMinor: 100_000,
                occurredAtMs: t0 + 700,
                accountID: env.debit.id,
                actorID: env.ctx.userID
            )
        )
    }
}

@Test func searchTransactionsFiltersByQueryEscapingWildcardsCategoryAccountKindAndDates() throws {
    let env = try makeTestEnv()
    let t1: Int64 = 1_700_000_001_000
    let t2: Int64 = 1_700_000_002_000
    let t3: Int64 = 1_700_000_003_000

    let expCoffee = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.diningCategory.id,
            amountMinor: 3_500,
            occurredAtMs: t1,
            merchant: "Starbucks",
            note: "100%_off_promo",
            actorID: env.ctx.userID
        )
    )
    let expSplit = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.wallet.id,
            amountMinor: 12_000,
            splits: [
                SplitInput(categoryID: env.diningCategory.id, amountMinor: 7_000, note: "团队晚餐"),
                SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 5_000, note: "买书")
            ],
            occurredAtMs: t2,
            merchant: "合单",
            actorID: env.ctx.userID
        )
    )
    let transfer = try env.txRepo.createTransfer(
        CreateTransferInput(
            ledgerID: env.ctx.ledgerID,
            fromAccountID: env.debit.id,
            toAccountID: env.wallet.id,
            amountMinor: 20_000,
            occurredAtMs: t3,
            note: "补零钱",
            actorID: env.ctx.userID
        )
    )
    // Decoy that would match an unescaped LIKE pattern for "100%_off".
    _ = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: nil,
            amountMinor: 1_000,
            occurredAtMs: t3 + 1_000,
            merchant: "Decoy",
            note: "100XXoff_promo",
            actorID: env.ctx.userID
        )
    )

    // Case-insensitive merchant query
    let byMerchant = try env.txRepo.searchTransactions(
        ledgerID: env.ctx.ledgerID,
        filter: TransactionSearchFilter(query: "starb")
    )
    #expect(byMerchant.map(\.id) == [expCoffee.id])

    // Escaped LIKE wildcards match literal % and _ only
    let byWildcard = try env.txRepo.searchTransactions(
        ledgerID: env.ctx.ledgerID,
        filter: TransactionSearchFilter(query: "100%_off")
    )
    #expect(byWildcard.map(\.id) == [expCoffee.id])

    // Split note & split category name search
    let bySplitNote = try env.txRepo.searchTransactions(
        ledgerID: env.ctx.ledgerID,
        filter: TransactionSearchFilter(query: "买书")
    )
    #expect(bySplitNote.map(\.id) == [expSplit.id])
    #expect(bySplitNote[0].splits.count == 2)

    let byCategoryName = try env.txRepo.searchTransactions(
        ledgerID: env.ctx.ledgerID,
        filter: TransactionSearchFilter(query: "购物")
    )
    #expect(byCategoryName.map(\.id) == [expSplit.id])

    // Category filter matches direct category_id and split category_id
    let byDining = try env.txRepo.searchTransactions(
        ledgerID: env.ctx.ledgerID,
        filter: TransactionSearchFilter(categoryID: env.diningCategory.id)
    )
    #expect(byDining.map(\.id) == [expSplit.id, expCoffee.id])

    // Account filter matches both account_id and counterparty_account_id
    let byWallet = try env.txRepo.searchTransactions(
        ledgerID: env.ctx.ledgerID,
        filter: TransactionSearchFilter(accountID: env.wallet.id)
    )
    #expect(byWallet.map(\.id) == [transfer.id, expSplit.id])

    // Kind + date range + limit
    let filtered = try env.txRepo.searchTransactions(
        ledgerID: env.ctx.ledgerID,
        filter: TransactionSearchFilter(kind: .expense, fromMs: t1, toMs: t2, limit: 1)
    )
    #expect(filtered.map(\.id) == [expSplit.id])
}

@Test func updateTransactionPreservesSoftDeletedCategoriesAndSkipsUnchangedSplitChurn() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    let deletedExpCat = try env.ledgerRepo.createCategory(
        ledgerID: env.ctx.ledgerID,
        parentID: nil,
        name: "旧支出类",
        icon: "tag",
        colorToken: "blue",
        direction: .expense,
        actorID: env.ctx.userID
    )
    let deletedIncCat = try env.ledgerRepo.createCategory(
        ledgerID: env.ctx.ledgerID,
        parentID: nil,
        name: "旧收入类",
        icon: "star",
        colorToken: "green",
        direction: .income,
        actorID: env.ctx.userID
    )
    let otherDeletedExpCat = try env.ledgerRepo.createCategory(
        ledgerID: env.ctx.ledgerID,
        parentID: nil,
        name: "另一已删类",
        icon: "tag",
        colorToken: "orange",
        direction: .expense,
        actorID: env.ctx.userID
    )

    let exp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: deletedExpCat.id,
            amountMinor: 5_000,
            occurredAtMs: t0,
            note: "原备注",
            actorID: env.ctx.userID
        )
    )
    let inc = try env.txRepo.createIncome(
        CreateIncomeInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: deletedIncCat.id,
            amountMinor: 10_000,
            occurredAtMs: t0,
            note: "原收入",
            actorID: env.ctx.userID
        )
    )
    let splitExp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            amountMinor: 10_000,
            splits: [
                SplitInput(categoryID: deletedExpCat.id, amountMinor: 6_000, note: "拆分1"),
                SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 4_000, note: "拆分2")
            ],
            occurredAtMs: t0 + 500,
            note: "原拆单",
            actorID: env.ctx.userID
        )
    )
    let originalSplitIDs = splitExp.splits.map(\.id)

    try env.ledgerRepo.softDeleteCategory(id: deletedExpCat.id, actorID: env.ctx.userID)
    try env.ledgerRepo.softDeleteCategory(id: deletedIncCat.id, actorID: env.ctx.userID)
    try env.ledgerRepo.softDeleteCategory(id: otherDeletedExpCat.id, actorID: env.ctx.userID)

    let editedExp = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: exp.id,
            amountMinor: 5_000,
            occurredAtMs: t0 + 1_000,
            accountID: env.debit.id,
            categoryID: deletedExpCat.id,
            note: "修改备注",
            actorID: env.ctx.userID
        )
    )
    #expect(editedExp.transaction.categoryID == deletedExpCat.id)
    #expect(editedExp.transaction.note == "修改备注")
    #expect(editedExp.transaction.occurredAt == t0 + 1_000)

    // Switching to a different soft-deleted category must still be rejected.
    #expect(throws: TransactionValidationError.categoryNotFound(otherDeletedExpCat.id)) {
        _ = try env.txRepo.updateTransaction(
            UpdateTransactionInput(
                transactionID: exp.id,
                amountMinor: 5_000,
                occurredAtMs: t0 + 1_000,
                accountID: env.debit.id,
                categoryID: otherDeletedExpCat.id,
                actorID: env.ctx.userID
            )
        )
    }

    let editedInc = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: inc.id,
            amountMinor: 10_000,
            occurredAtMs: t0 + 1_500,
            accountID: env.debit.id,
            categoryID: deletedIncCat.id,
            note: "修改收入备注",
            actorID: env.ctx.userID
        )
    )
    #expect(editedInc.transaction.categoryID == deletedIncCat.id)
    #expect(editedInc.transaction.note == "修改收入备注")

    let splitOutboxCountBefore = try env.db.reader.read { db in
        try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM sync_outbox WHERE entity_type = 'transaction_split'"
        ) ?? 0
    }
    let editedSplit = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: splitExp.id,
            amountMinor: 10_000,
            occurredAtMs: t0 + 2_000,
            accountID: env.debit.id,
            categoryID: deletedExpCat.id,
            note: "仅改拆单备注",
            splits: [
                SplitInput(categoryID: deletedExpCat.id, amountMinor: 6_000, note: "拆分1"),
                SplitInput(categoryID: env.shoppingCategory.id, amountMinor: 4_000, note: "拆分2")
            ],
            actorID: env.ctx.userID
        )
    )
    #expect(editedSplit.transaction.note == "仅改拆单备注")
    #expect(editedSplit.splits.map(\.id) == originalSplitIDs)
    let splitOutboxCountAfter = try env.db.reader.read { db in
        try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM sync_outbox WHERE entity_type = 'transaction_split'"
        ) ?? 0
    }
    #expect(splitOutboxCountAfter == splitOutboxCountBefore)
}

@Test func updateReferencedExpenseCategorySyncsChildRefundsAndInsightsBreakdown() throws {
    let env = try makeTestEnv()
    let calendar = Calendar(identifier: .gregorian)
    let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 5, day: 10, hour: 12)))
    let t0 = Int64((date.timeIntervalSince1970 * 1000).rounded())
    let actor2 = UUID()

    let exp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.diningCategory.id,
            amountMinor: 10_000,
            occurredAtMs: t0,
            actorID: env.ctx.userID
        )
    )
    let refund = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: exp.id,
            accountID: env.debit.id,
            amountMinor: 3_000,
            occurredAtMs: t0 + 1_000,
            actorID: env.ctx.userID
        )
    )

    _ = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: exp.id,
            amountMinor: 10_000,
            occurredAtMs: t0,
            accountID: env.debit.id,
            categoryID: env.shoppingCategory.id,
            actorID: actor2
        )
    )

    let syncedRefund = try env.db.reader.read { db in
        try Transaction.fetchOne(db, key: refund.id.uuidString)
    }
    #expect(syncedRefund?.categoryID == env.shoppingCategory.id)
    #expect(syncedRefund?.syncVersion == 1)
    #expect(syncedRefund?.updatedBy == actor2)

    let refundUpdateOutboxCount = try env.db.reader.read { db in
        try Int.fetchOne(
            db,
            sql: """
            SELECT COUNT(*) FROM sync_outbox
            WHERE entity_type = 'transaction' AND entity_id = ? AND operation = 'update'
            """,
            arguments: [refund.id.uuidString]
        ) ?? 0
    }
    #expect(refundUpdateOutboxCount == 1)

    let insights = InsightsService(database: env.db, calendar: calendar)
    let breakdown = try insights.categoryBreakdown(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 5,
        refundMode: .byOccurrenceMonth
    )
    #expect(breakdown.count == 1)
    #expect(breakdown[0].categoryID == env.shoppingCategory.id)
    #expect(breakdown[0].netAmountMinor == 7_000)
    #expect(!breakdown.contains(where: { $0.categoryID == env.diningCategory.id }))
}

@Test func updateConfirmedOverRefundAllowsReductionAndGatesIncreaseBehindAllowOverRefund() throws {
    let env = try makeTestEnv()
    let t0: Int64 = 1_700_000_000_000

    let exp = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debit.id,
            categoryID: env.shoppingCategory.id,
            amountMinor: 10_000,
            occurredAtMs: t0,
            actorID: env.ctx.userID
        )
    )
    let overRefund = try env.txRepo.createRefund(
        CreateRefundInput(
            parentTransactionID: exp.id,
            accountID: env.debit.id,
            amountMinor: 15_000,
            allowOverRefund: true,
            occurredAtMs: t0 + 1_000,
            actorID: env.ctx.userID
        )
    )

    // Strict reduction from ¥150 to ¥120 (still above ¥100 parent) succeeds without allowOverRefund.
    let reduced = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: overRefund.id,
            amountMinor: 12_000,
            occurredAtMs: t0 + 1_000,
            accountID: env.debit.id,
            actorID: env.ctx.userID
        )
    )
    #expect(reduced.transaction.amountMinor == 12_000)

    // Increasing past cap without allowOverRefund triggers confirmation error.
    #expect(throws: TransactionValidationError.overRefundRequiresConfirmation(
        parentTransactionID: exp.id,
        existingRefundMinor: 0,
        requestedMinor: 16_000,
        limitMinor: 10_000
    )) {
        _ = try env.txRepo.updateTransaction(
            UpdateTransactionInput(
                transactionID: overRefund.id,
                amountMinor: 16_000,
                occurredAtMs: t0 + 1_000,
                accountID: env.debit.id,
                allowOverRefund: false,
                actorID: env.ctx.userID
            )
        )
    }

    // Confirmed increase succeeds with allowOverRefund: true.
    let increased = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: overRefund.id,
            amountMinor: 16_000,
            occurredAtMs: t0 + 1_000,
            accountID: env.debit.id,
            allowOverRefund: true,
            actorID: env.ctx.userID
        )
    )
    #expect(increased.transaction.amountMinor == 16_000)
}
