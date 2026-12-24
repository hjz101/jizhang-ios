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

@Test func ledgerRenameAndCategoryCRUDEnforceHierarchyAndSystemProtection() throws {
    let (db, ctx, ledgerRepo, _) = try makeSeededDB()
    let otherLedger = try ledgerRepo.createLedger(
        name: "备用账本",
        kind: .sharedReserved,
        ownerID: ctx.userID
    )

    // Rename ledger validates name, bumps sync_version, and writes outbox.
    #expect(throws: LedgerRepositoryError.invalidName) {
        _ = try ledgerRepo.renameLedger(id: ctx.ledgerID, name: "   ", actorID: ctx.userID)
    }
    #expect(throws: LedgerRepositoryError.ledgerNotFound(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)) {
        _ = try ledgerRepo.renameLedger(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            name: "不存在",
            actorID: ctx.userID
        )
    }
    let renamed = try ledgerRepo.renameLedger(id: ctx.ledgerID, name: "  我的日常账本  ", actorID: ctx.userID)
    #expect(renamed.name == "我的日常账本")
    #expect(renamed.syncVersion == 1)

    let expenseCats = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense)
    let incomeCat = try #require(ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .income).first)
    let systemExpense = expenseCats[0]
    let otherLedgerExpense = try #require(ledgerRepo.listCategories(ledgerID: otherLedger.id, direction: .expense).first)

    // Create top-level & second-level custom categories.
    #expect(throws: LedgerRepositoryError.invalidName) {
        _ = try ledgerRepo.createCategory(
            ledgerID: ctx.ledgerID,
            parentID: nil,
            name: "  ",
            icon: "tag",
            colorToken: "blue",
            direction: .expense,
            actorID: ctx.userID
        )
    }
    let travel = try ledgerRepo.createCategory(
        ledgerID: ctx.ledgerID,
        parentID: nil,
        name: "  旅行  ",
        icon: "airplane",
        colorToken: "cyan",
        direction: .expense,
        actorID: ctx.userID
    )
    #expect(travel.name == "旅行")
    #expect(!travel.isSystem)
    #expect(travel.sortOrder > (expenseCats.map(\.sortOrder).max() ?? 0))

    // Reject cross-ledger and direction-mismatched parent.
    #expect(throws: LedgerRepositoryError.crossLedgerCategoryReference(categoryID: otherLedgerExpense.id, expectedLedgerID: ctx.ledgerID)) {
        _ = try ledgerRepo.createCategory(
            ledgerID: ctx.ledgerID,
            parentID: otherLedgerExpense.id,
            name: "越权子分类",
            icon: "tag",
            colorToken: "blue",
            direction: .expense,
            actorID: ctx.userID
        )
    }
    #expect(throws: LedgerRepositoryError.categoryDirectionMismatch(categoryID: incomeCat.id, expected: .expense)) {
        _ = try ledgerRepo.createCategory(
            ledgerID: ctx.ledgerID,
            parentID: incomeCat.id,
            name: "方向不匹配",
            icon: "tag",
            colorToken: "blue",
            direction: .expense,
            actorID: ctx.userID
        )
    }

    let flight = try ledgerRepo.createCategory(
        ledgerID: ctx.ledgerID,
        parentID: travel.id,
        name: "机票",
        icon: "ticket.fill",
        colorToken: "cyan",
        direction: .expense,
        actorID: ctx.userID
    )
    #expect(flight.parentID == travel.id)

    // Reject third-level category.
    #expect(throws: LedgerRepositoryError.invalidCategoryHierarchy) {
        _ = try ledgerRepo.createCategory(
            ledgerID: ctx.ledgerID,
            parentID: flight.id,
            name: "国内机票",
            icon: "ticket",
            colorToken: "cyan",
            direction: .expense,
            actorID: ctx.userID
        )
    }

    // Update category guards: cannot self-parent, cannot reparent a parent with active children.
    #expect(throws: LedgerRepositoryError.invalidCategoryHierarchy) {
        _ = try ledgerRepo.updateCategory(
            id: travel.id,
            name: "旅行",
            icon: "airplane",
            colorToken: "cyan",
            parentID: travel.id,
            actorID: ctx.userID
        )
    }
    #expect(throws: LedgerRepositoryError.invalidCategoryHierarchy) {
        _ = try ledgerRepo.updateCategory(
            id: travel.id,
            name: "旅行",
            icon: "airplane",
            colorToken: "cyan",
            parentID: systemExpense.id,
            actorID: ctx.userID
        )
    }
    let updatedFlight = try ledgerRepo.updateCategory(
        id: flight.id,
        name: "  机票高铁  ",
        icon: "tram.fill",
        colorToken: "teal",
        parentID: systemExpense.id,
        actorID: ctx.userID
    )
    #expect(updatedFlight.name == "机票高铁")
    #expect(updatedFlight.parentID == systemExpense.id)
    #expect(updatedFlight.syncVersion == 1)

    // Move back under travel to verify delete-parent-with-children rejection.
    _ = try ledgerRepo.updateCategory(
        id: flight.id,
        name: "机票高铁",
        icon: "tram.fill",
        colorToken: "teal",
        parentID: travel.id,
        actorID: ctx.userID
    )

    // System category and parent with children cannot be deleted.
    #expect(throws: LedgerRepositoryError.cannotDeleteSystemCategory) {
        try ledgerRepo.softDeleteCategory(id: systemExpense.id, actorID: ctx.userID)
    }
    #expect(throws: LedgerRepositoryError.cannotDeleteCategoryWithChildren) {
        try ledgerRepo.softDeleteCategory(id: travel.id, actorID: ctx.userID)
    }

    // Deleting child first then parent succeeds.
    try ledgerRepo.softDeleteCategory(id: flight.id, actorID: ctx.userID)
    try ledgerRepo.softDeleteCategory(id: travel.id, actorID: ctx.userID)

    let activeIDs = Set(try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense).map(\.id))
    #expect(!activeIDs.contains(flight.id))
    #expect(!activeIDs.contains(travel.id))
    let includingDeletedIDs = Set(
        try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense, includeDeleted: true).map(\.id)
    )
    #expect(includingDeletedIDs.contains(flight.id))
    #expect(includingDeletedIDs.contains(travel.id))

    let outboxOps = try db.reader.read { db in
        try String.fetchAll(
            db,
            sql: """
            SELECT entity_type || ':' || operation
            FROM sync_outbox
            WHERE entity_id IN (?, ?, ?)
            ORDER BY rowid ASC
            """,
            arguments: [ctx.ledgerID.uuidString, travel.id.uuidString, flight.id.uuidString]
        )
    }
    #expect(outboxOps.contains("ledger:update"))
    #expect(outboxOps.contains("category:insert"))
    #expect(outboxOps.contains("category:update"))
    #expect(outboxOps.contains("category:delete"))
}

@Test func accountUpdateAndArchivePreserveImmutableFieldsAndGuardReceivable() throws {
    let (db, ctx, _, accountRepo) = try makeSeededDB()

    let debit = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "招行储蓄",
            type: .debitCard,
            initialBalanceMinor: 50_000,
            actorID: ctx.userID
        )
    )
    let card = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "招行信用卡",
            type: .creditCard,
            initialBalanceMinor: -10_000,
            creditLimitMinor: 200_000,
            statementDay: 5,
            repaymentRuleType: .fixedDay,
            repaymentDayValue: 25,
            actorID: ctx.userID
        )
    )

    // Receivable cannot be edited or archived.
    #expect(throws: AccountRepositoryError.cannotModifyReceivableAccount) {
        _ = try accountRepo.updateAccount(
            UpdateAccountInput(
                accountID: ctx.receivableAccountID,
                name: "改名",
                icon: "star",
                actorID: ctx.userID
            )
        )
    }
    #expect(throws: AccountRepositoryError.cannotModifyReceivableAccount) {
        _ = try accountRepo.setAccountArchived(id: ctx.receivableAccountID, isArchived: true, actorID: ctx.userID)
    }

    // Non-credit-card cannot set billing cycle fields; credit card rejects negative limit & bad days.
    #expect(throws: AccountRepositoryError.invalidBillingCycle) {
        _ = try accountRepo.updateAccount(
            UpdateAccountInput(
                accountID: debit.id,
                name: "招行储蓄",
                icon: "creditcard",
                statementDay: 10,
                actorID: ctx.userID
            )
        )
    }
    #expect(throws: AccountRepositoryError.invalidCreditLimit) {
        _ = try accountRepo.updateAccount(
            UpdateAccountInput(
                accountID: card.id,
                name: "招行信用卡",
                icon: "creditcard",
                creditLimitMinor: -1,
                actorID: ctx.userID
            )
        )
    }
    #expect(throws: AccountRepositoryError.invalidBillingCycle) {
        _ = try accountRepo.updateAccount(
            UpdateAccountInput(
                accountID: card.id,
                name: "招行信用卡",
                icon: "creditcard",
                statementDay: 29,
                actorID: ctx.userID
            )
        )
    }
    #expect(throws: AccountRepositoryError.invalidBillingCycle) {
        _ = try accountRepo.updateAccount(
            UpdateAccountInput(
                accountID: card.id,
                name: "招行信用卡",
                icon: "creditcard",
                repaymentRuleType: .daysAfterStatement,
                repaymentDayValue: 0,
                actorID: ctx.userID
            )
        )
    }

    // Valid credit card update preserves type and initialBalanceMinor.
    let updatedCard = try accountRepo.updateAccount(
        UpdateAccountInput(
            accountID: card.id,
            name: "  招行全币种  ",
            icon: "creditcard.fill",
            colorToken: "red",
            includeInNetWorth: true,
            creditLimitMinor: 350_000,
            statementDay: 12,
            repaymentRuleType: .daysAfterStatement,
            repaymentDayValue: 20,
            actorID: ctx.userID
        )
    )
    #expect(updatedCard.name == "招行全币种")
    #expect(updatedCard.type == .creditCard)
    #expect(updatedCard.initialBalanceMinor == -10_000)
    #expect(updatedCard.creditLimitMinor == 350_000)
    #expect(updatedCard.statementDay == 12)
    #expect(updatedCard.repaymentRuleType == .daysAfterStatement)
    #expect(updatedCard.repaymentDayValue == 20)
    #expect(updatedCard.syncVersion == 1)

    // Archiving hides account by default from listAccountBalances, but netWorth still counts it.
    let archived = try accountRepo.setAccountArchived(id: debit.id, isArchived: true, actorID: ctx.userID)
    #expect(archived.isArchived)
    #expect(archived.syncVersion == 1)

    let activeOnly = try accountRepo.listAccountBalances(ledgerID: ctx.ledgerID)
    #expect(!activeOnly.contains(where: { $0.account.id == debit.id }))
    let withArchived = try accountRepo.listAccountBalances(ledgerID: ctx.ledgerID, includeArchived: true)
    #expect(withArchived.contains(where: { $0.account.id == debit.id }))

    let nw = try accountRepo.netWorth(ledgerID: ctx.ledgerID)
    #expect(nw.totalAssetsMinor == 50_000)
    #expect(nw.totalLiabilitiesMinor == 10_000)
    #expect(nw.netWorthMinor == 40_000)

    let outboxOps = try db.reader.read { db in
        try String.fetchAll(
            db,
            sql: """
            SELECT entity_id || ':' || operation
            FROM sync_outbox
            WHERE entity_type = 'account' AND entity_id IN (?, ?)
            ORDER BY rowid ASC
            """,
            arguments: [card.id.uuidString, debit.id.uuidString]
        )
    }
    #expect(outboxOps.contains("\(card.id.uuidString):update"))
    #expect(outboxOps.contains("\(debit.id.uuidString):update"))
}
