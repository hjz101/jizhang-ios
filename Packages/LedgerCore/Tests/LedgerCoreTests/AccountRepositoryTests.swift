import Foundation
import GRDB
import Testing
@testable import LedgerCore

private func makeSeededDB() throws -> (DatabaseManager, BootstrapContext, LedgerRepository, AccountRepository) {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    return (db, ctx, LedgerRepository(database: db), AccountRepository(database: db))
}

@Test func eventSourcedBalanceReflectsInitialAndCalibrationAndValuation() throws {
    let (db, ctx, _, accountRepo) = try makeSeededDB()

    let debit = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "工资卡",
            type: .debitCard,
            initialBalanceMinor: 100_000,
            actorID: ctx.userID
        )
    )
    let investment = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "指数基金",
            type: .investmentManual,
            initialBalanceMinor: 500_000,
            actorID: ctx.userID
        )
    )

    let t1: Int64 = 1_700_000_000_000
    let calibrationDelta = try accountRepo.recordBalanceAdjustment(
        ledgerID: ctx.ledgerID,
        accountID: debit.id,
        targetBalanceMinor: 125_000,
        subtype: .calibration,
        occurredAtMs: t1,
        note: "核对银行余额",
        actorID: ctx.userID
    )
    #expect(calibrationDelta == 25_000)

    let valuationDelta = try accountRepo.recordBalanceAdjustment(
        ledgerID: ctx.ledgerID,
        accountID: investment.id,
        targetBalanceMinor: 530_000,
        subtype: .valuationChange,
        occurredAtMs: t1 + 1_000,
        note: "月末估值更新",
        actorID: ctx.userID
    )
    #expect(valuationDelta == 30_000)

    let balances = try accountRepo.listAccountBalances(ledgerID: ctx.ledgerID, asOfMs: nil)
    let balanceByID = Dictionary(uniqueKeysWithValues: balances.map { ($0.account.id, $0.balanceMinor) })
    #expect(balanceByID[debit.id] == 125_000)
    #expect(balanceByID[investment.id] == 530_000)

    let netWorth = try accountRepo.netWorth(ledgerID: ctx.ledgerID, asOfMs: nil)
    #expect(netWorth.totalAssetsMinor == 655_000)
    #expect(netWorth.totalLiabilitiesMinor == 0)
    #expect(netWorth.netWorthMinor == 655_000)

    let adjustments = try db.reader.read { db in
        try Transaction
            .filter(Column("kind") == TransactionKind.balanceAdjustment.rawValue)
            .order(Column("occurred_at").asc)
            .fetchAll(db)
    }
    #expect(adjustments.count == 2)
    #expect(adjustments[0].adjustmentSubtype == .calibration)
    #expect(adjustments[0].signedDeltaMinor == 25_000)
    #expect(adjustments[0].amountMinor == 25_000)
    #expect(adjustments[1].adjustmentSubtype == .valuationChange)
    #expect(adjustments[1].signedDeltaMinor == 30_000)
    #expect(adjustments[1].amountMinor == 30_000)

    // Downward calibration keeps amountMinor non-negative while signedDeltaMinor is negative.
    let downDelta = try accountRepo.recordBalanceAdjustment(
        ledgerID: ctx.ledgerID,
        accountID: debit.id,
        targetBalanceMinor: 110_000,
        subtype: .calibration,
        occurredAtMs: t1 + 2_000,
        note: "回调",
        actorID: ctx.userID
    )
    #expect(downDelta == -15_000)
    let debitAfterDown = try db.reader.read { db in
        try AccountRepository.balanceMinor(in: db, accountID: debit.id, asOfMs: nil)
    }
    #expect(debitAfterDown == 110_000)
    let debitBeforeDown = try db.reader.read { db in
        try AccountRepository.balanceMinor(in: db, accountID: debit.id, asOfMs: t1 + 1_500)
    }
    #expect(debitBeforeDown == 125_000)
}

@Test func netWorthSeparatesAssetsLiabilitiesAndExcludesNonIncludedAccounts() throws {
    let (_, ctx, _, accountRepo) = try makeSeededDB()

    _ = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "储蓄卡",
            type: .debitCard,
            initialBalanceMinor: 300_000,
            includeInNetWorth: true,
            actorID: ctx.userID
        )
    )
    _ = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "信用卡",
            type: .creditCard,
            initialBalanceMinor: -120_000,
            includeInNetWorth: true,
            creditLimitMinor: 500_000,
            statementDay: 10,
            repaymentRuleType: .fixedDay,
            repaymentDayValue: 28,
            actorID: ctx.userID
        )
    )
    _ = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "暂不计入账户",
            type: .housingFund,
            initialBalanceMinor: 999_999,
            includeInNetWorth: false,
            actorID: ctx.userID
        )
    )

    let summary = try accountRepo.netWorth(ledgerID: ctx.ledgerID, asOfMs: nil)
    #expect(summary.totalAssetsMinor == 300_000)
    #expect(summary.totalLiabilitiesMinor == 120_000)
    #expect(summary.netWorthMinor == 180_000)
    #expect(summary.pendingReceivableMinor == 0)
}

@Test func ledgersIsolateAccountsAndReceivables() throws {
    let (db, ctx, ledgerRepo, accountRepo) = try makeSeededDB()

    let personalDebit = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "个人招行卡",
            type: .debitCard,
            initialBalanceMinor: 50_000,
            actorID: ctx.userID
        )
    )

    let sharedOwnerID = UUID()
    let sharedLedger = try ledgerRepo.createLedger(
        name: "情侣共同账本",
        kind: .sharedReserved,
        currencyCode: "CNY",
        ownerID: sharedOwnerID
    )

    let ledgers = try ledgerRepo.listLedgers()
    #expect(ledgers.count == 2)
    #expect(ledgers.contains(where: { $0.id == ctx.ledgerID && $0.kind == .personal }))
    #expect(ledgers.contains(where: { $0.id == sharedLedger.id && $0.kind == .sharedReserved }))

    let sharedAccounts = try accountRepo.listAccountBalances(ledgerID: sharedLedger.id, asOfMs: nil)
    #expect(sharedAccounts.count == 1)
    #expect(sharedAccounts[0].account.type == .receivable)
    #expect(sharedAccounts[0].account.id != ctx.receivableAccountID)
    #expect(!sharedAccounts.contains(where: { $0.account.id == personalDebit.id }))

    let sharedMembers = try db.reader.read { db in
        try LedgerMember.filter(Column("ledger_id") == sharedLedger.id.uuidString).fetchAll(db)
    }
    #expect(sharedMembers.count == 1)
    #expect(sharedMembers[0].memberID == sharedOwnerID)
    #expect(sharedMembers[0].role == .owner)

    // Recording a reimbursable expense in personal ledger must not leak into shared receivable.
    let now: Int64 = 1_700_000_000_000
    try db.writer.write { db in
        let tx = Transaction(
            ledgerID: ctx.ledgerID,
            kind: .expense,
            amountMinor: 20_000,
            occurredAt: now,
            accountID: personalDebit.id,
            reimbursableMinor: 20_000,
            reimbursementStatus: .pending,
            createdBy: ctx.userID,
            updatedBy: ctx.userID,
            createdAt: now,
            updatedAt: now
        )
        try tx.insert(db)
    }

    let personalNW = try accountRepo.netWorth(ledgerID: ctx.ledgerID, asOfMs: nil)
    let sharedNW = try accountRepo.netWorth(ledgerID: sharedLedger.id, asOfMs: nil)
    #expect(personalNW.pendingReceivableMinor == 20_000)
    #expect(sharedNW.pendingReceivableMinor == 0)

    let expenseCategories = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense)
    let incomeCategories = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .income)
    let allCategories = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: nil)
    #expect(expenseCategories.count == 10)
    #expect(incomeCategories.count == 3)
    #expect(allCategories.count == 13)
    let sharedCategories = try ledgerRepo.listCategories(ledgerID: sharedLedger.id, direction: nil)
    #expect(sharedCategories.count == 13)
    #expect(Set(sharedCategories.map(\.id)).isDisjoint(with: Set(allCategories.map(\.id))))
}

@Test func createSharedReservedLedgerSeedsDefaultCategoriesAndOutboxRows() throws {
    let (db, _, ledgerRepo, _) = try makeSeededDB()
    let ownerID = UUID()
    let sharedLedger = try ledgerRepo.createLedger(
        name: "家庭共享账本",
        kind: .sharedReserved,
        currencyCode: "CNY",
        ownerID: ownerID
    )

    let expenseCategories = try ledgerRepo.listCategories(ledgerID: sharedLedger.id, direction: .expense)
    let incomeCategories = try ledgerRepo.listCategories(ledgerID: sharedLedger.id, direction: .income)
    let allCategories = try ledgerRepo.listCategories(ledgerID: sharedLedger.id, direction: nil)
    #expect(expenseCategories.count == 10)
    #expect(incomeCategories.count == 3)
    #expect(allCategories.count == 13)
    #expect(allCategories.allSatisfy { $0.isSystem && $0.createdBy == ownerID && $0.updatedBy == ownerID })

    let outboxRows = try db.reader.read { db in
        try Row.fetchAll(
            db,
            sql: """
            SELECT entity_id, ledger_id, operation, payload_json
            FROM sync_outbox
            WHERE ledger_id = ? AND entity_type = 'category'
            """,
            arguments: [sharedLedger.id.uuidString]
        )
    }
    #expect(outboxRows.count == allCategories.count)
    let outboxIDs = Set(outboxRows.map { $0["entity_id"] as String })
    #expect(outboxIDs == Set(allCategories.map(\.id.uuidString)))
    for row in outboxRows {
        #expect((row["ledger_id"] as String) == sharedLedger.id.uuidString)
        #expect((row["operation"] as String) == "insert")
        let payload: String = row["payload_json"]
        let parsed = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: String]
        #expect(parsed?["ledger_id"] == sharedLedger.id.uuidString)
        #expect(parsed?["id"] == (row["entity_id"] as String))
    }
}

@Test func accountMutationsEmitSyncOutbox() throws {
    let (db, ctx, _, accountRepo) = try makeSeededDB()

    let account = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "微信零钱",
            type: .digitalWallet,
            initialBalanceMinor: 10_000,
            actorID: ctx.userID
        )
    )

    _ = try accountRepo.recordBalanceAdjustment(
        ledgerID: ctx.ledgerID,
        accountID: account.id,
        targetBalanceMinor: 18_500,
        subtype: .calibration,
        occurredAtMs: 1_700_000_000_000,
        note: "零钱对账",
        actorID: ctx.userID
    )

    let txID = try db.reader.read { db in
        try String.fetchOne(
            db,
            sql: "SELECT id FROM transactions WHERE account_id = ? AND kind = 'balance_adjustment'",
            arguments: [account.id.uuidString]
        )
    }
    #expect(txID != nil)

    let outboxRows = try db.reader.read { db in
        try Row.fetchAll(
            db,
            sql: """
            SELECT entity_type, entity_id, ledger_id, operation, payload_json
            FROM sync_outbox
            WHERE entity_id IN (?, ?)
            ORDER BY created_at ASC
            """,
            arguments: [account.id.uuidString, txID ?? ""]
        )
    }
    #expect(outboxRows.count == 2)
    #expect((outboxRows[0]["entity_type"] as String) == "account")
    #expect((outboxRows[0]["entity_id"] as String) == account.id.uuidString)
    #expect((outboxRows[0]["ledger_id"] as String) == ctx.ledgerID.uuidString)
    #expect((outboxRows[0]["operation"] as String) == "insert")

    #expect((outboxRows[1]["entity_type"] as String) == "transaction")
    #expect((outboxRows[1]["entity_id"] as String) == txID)
    #expect((outboxRows[1]["ledger_id"] as String) == ctx.ledgerID.uuidString)
    #expect((outboxRows[1]["operation"] as String) == "insert")

    for row in outboxRows {
        let payload: String = row["payload_json"]
        let parsed = try JSONSerialization.jsonObject(with: Data(payload.utf8))
        #expect(parsed is [String: Any])
    }
}

@Test func balanceCalculationCoversAllSevenTransactionKindsAndWriteOffTiming() throws {
    let (db, ctx, _, accountRepo) = try makeSeededDB()

    let checking = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "主卡",
            type: .debitCard,
            initialBalanceMinor: 100_000,
            actorID: ctx.userID
        )
    )
    let wallet = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "钱包",
            type: .digitalWallet,
            initialBalanceMinor: 5_000,
            actorID: ctx.userID
        )
    )

    let t0: Int64 = 1_700_000_000_000
    try db.writer.write { db in
        // 1. Expense: 30000 total, 20000 reimbursable, 5000 written off later at t0 + 5000
        try Transaction(
            ledgerID: ctx.ledgerID,
            kind: .expense,
            amountMinor: 30_000,
            occurredAt: t0 + 100,
            accountID: checking.id,
            reimbursableMinor: 20_000,
            writtenOffMinor: 5_000,
            writtenOffAt: t0 + 5_000,
            reimbursementStatus: .partial,
            createdBy: ctx.userID,
            updatedBy: ctx.userID,
            createdAt: t0 + 100,
            updatedAt: t0 + 100
        ).insert(db)

        // 2. Income: +12000
        try Transaction(
            ledgerID: ctx.ledgerID,
            kind: .income,
            amountMinor: 12_000,
            occurredAt: t0 + 200,
            accountID: checking.id,
            createdBy: ctx.userID,
            updatedBy: ctx.userID,
            createdAt: t0 + 200,
            updatedAt: t0 + 200
        ).insert(db)

        // 3. Salary credit: +50000
        try Transaction(
            ledgerID: ctx.ledgerID,
            kind: .salaryCredit,
            amountMinor: 50_000,
            occurredAt: t0 + 300,
            accountID: checking.id,
            salaryComponent: .netPay,
            createdBy: ctx.userID,
            updatedBy: ctx.userID,
            createdAt: t0 + 300,
            updatedAt: t0 + 300
        ).insert(db)

        // 4. Refund: +4000 to checking, offsets 3000 from receivable
        try Transaction(
            ledgerID: ctx.ledgerID,
            kind: .refund,
            amountMinor: 4_000,
            occurredAt: t0 + 400,
            accountID: checking.id,
            refundReimbursableOffsetMinor: 3_000,
            createdBy: ctx.userID,
            updatedBy: ctx.userID,
            createdAt: t0 + 400,
            updatedAt: t0 + 400
        ).insert(db)

        // 5. Transfer: 10000 + 200 fee from checking to wallet
        try Transaction(
            ledgerID: ctx.ledgerID,
            kind: .transfer,
            amountMinor: 10_000,
            feeMinor: 200,
            occurredAt: t0 + 500,
            accountID: checking.id,
            counterpartyAccountID: wallet.id,
            createdBy: ctx.userID,
            updatedBy: ctx.userID,
            createdAt: t0 + 500,
            updatedAt: t0 + 500
        ).insert(db)

        // 6. Reimbursement settlement: +8000 to checking, -8000 from receivable
        try Transaction(
            ledgerID: ctx.ledgerID,
            kind: .reimbursementSettlement,
            amountMinor: 8_000,
            occurredAt: t0 + 600,
            accountID: checking.id,
            createdBy: ctx.userID,
            updatedBy: ctx.userID,
            createdAt: t0 + 600,
            updatedAt: t0 + 600
        ).insert(db)

        // 7. Balance adjustment: -1500 on wallet
        try Transaction(
            ledgerID: ctx.ledgerID,
            kind: .balanceAdjustment,
            amountMinor: 1_500,
            signedDeltaMinor: -1_500,
            adjustmentSubtype: .calibration,
            occurredAt: t0 + 700,
            accountID: wallet.id,
            createdBy: ctx.userID,
            updatedBy: ctx.userID,
            createdAt: t0 + 700,
            updatedAt: t0 + 700
        ).insert(db)

        // Soft-deleted expense must be ignored completely
        try Transaction(
            ledgerID: ctx.ledgerID,
            kind: .expense,
            amountMinor: 99_999,
            occurredAt: t0 + 800,
            accountID: checking.id,
            reimbursableMinor: 99_999,
            createdBy: ctx.userID,
            updatedBy: ctx.userID,
            createdAt: t0 + 800,
            updatedAt: t0 + 800,
            deletedAt: t0 + 900
        ).insert(db)
    }

    // Before write-off timestamp (t0 + 4_999):
    // checking = 100000 - 30000 + 12000 + 50000 + 4000 - 10200 + 8000 = 133800
    // wallet   = 5000 + 10000 - 1500 = 13500
    // receivable = 20000 - 3000 - 8000 = 9000
    let beforeWriteOff = try accountRepo.netWorth(ledgerID: ctx.ledgerID, asOfMs: t0 + 4_999)
    let beforeBalances = Dictionary(
        uniqueKeysWithValues: try accountRepo.listAccountBalances(ledgerID: ctx.ledgerID, asOfMs: t0 + 4_999)
            .map { ($0.account.id, $0.balanceMinor) }
    )
    #expect(beforeBalances[checking.id] == 133_800)
    #expect(beforeBalances[wallet.id] == 13_500)
    #expect(beforeBalances[ctx.receivableAccountID] == 9_000)
    #expect(beforeWriteOff.pendingReceivableMinor == 9_000)
    #expect(beforeWriteOff.netWorthMinor == 156_300)

    // At write-off timestamp (t0 + 5_000):
    // receivable drops by writtenOffMinor (5000) -> 4000
    let atWriteOff = try accountRepo.netWorth(ledgerID: ctx.ledgerID, asOfMs: t0 + 5_000)
    #expect(atWriteOff.pendingReceivableMinor == 4_000)
    #expect(atWriteOff.netWorthMinor == 151_300)
}

@Test func accountValidationRejectsCrossLedgerAndInvalidInputs() throws {
    let (_, ctx, ledgerRepo, accountRepo) = try makeSeededDB()
    let otherLedger = try ledgerRepo.createLedger(
        name: "备用账本",
        kind: .sharedReserved,
        currencyCode: "CNY",
        ownerID: ctx.userID
    )
    let personalAccount = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "现金",
            type: .cash,
            initialBalanceMinor: 10_000,
            actorID: ctx.userID
        )
    )

    #expect(throws: AccountRepositoryError.self) {
        _ = try accountRepo.createAccount(
            CreateAccountInput(ledgerID: ctx.ledgerID, name: "   ", type: .cash, actorID: ctx.userID)
        )
    }
    #expect(throws: AccountRepositoryError.self) {
        _ = try accountRepo.createAccount(
            CreateAccountInput(ledgerID: ctx.ledgerID, name: "重复应收", type: .receivable, actorID: ctx.userID)
        )
    }
    #expect(throws: AccountRepositoryError.self) {
        _ = try accountRepo.recordBalanceAdjustment(
            ledgerID: otherLedger.id,
            accountID: personalAccount.id,
            targetBalanceMinor: 20_000,
            subtype: .calibration,
            occurredAtMs: 1_700_000_000_000,
            note: nil,
            actorID: ctx.userID
        )
    }
}

@Test func recordBalanceAdjustmentRejectsReceivableAccount() throws {
    let (db, ctx, _, accountRepo) = try makeSeededDB()
    let outboxCountBefore = try db.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
    }

    #expect(throws: AccountRepositoryError.cannotAdjustReceivableAccount) {
        _ = try accountRepo.recordBalanceAdjustment(
            ledgerID: ctx.ledgerID,
            accountID: ctx.receivableAccountID,
            targetBalanceMinor: 50_000,
            subtype: .calibration,
            occurredAtMs: 1_700_000_000_000,
            note: "非法校准",
            actorID: ctx.userID
        )
    }

    let state = try db.reader.read { db in
        (
            balance: try AccountRepository.balanceMinor(in: db, accountID: ctx.receivableAccountID, asOfMs: nil),
            adjustments: try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM transactions WHERE account_id = ? AND kind = 'balance_adjustment'",
                arguments: [ctx.receivableAccountID.uuidString]
            ) ?? 0,
            outboxCount: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
        )
    }
    #expect(state.balance == 0)
    #expect(state.adjustments == 0)
    #expect(state.outboxCount == outboxCountBefore)
}
