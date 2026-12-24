import Foundation
import GRDB
import Testing
@testable import LedgerCore

private struct RecurringTestEnv {
    let db: DatabaseManager
    let ctx: BootstrapContext
    let ledgerRepo: LedgerRepository
    let accountRepo: AccountRepository
    let txRepo: TransactionRepository
    let recurringRepo: RecurringRuleRepository
    let calendar: Calendar
    let debitCard: Account
    let savingsCard: Account
    let receivableAccount: Account
    let diningCategory: LedgerCore.Category
    let housingCategory: LedgerCore.Category
    let salaryCategory: LedgerCore.Category
}

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

private func utcDate(year: Int, month: Int, day: Int, hour: Int = 9, minute: Int = 0, second: Int = 0) -> Date {
    utcCalendar().date(
        from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
    )!
}

private func utcMs(year: Int, month: Int, day: Int, hour: Int = 9, minute: Int = 0, second: Int = 0) -> Int64 {
    Int64((utcDate(year: year, month: month, day: day, hour: hour, minute: minute, second: second).timeIntervalSince1970 * 1000).rounded())
}

private func makeRecurringTestEnv() throws -> RecurringTestEnv {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let ledgerRepo = LedgerRepository(database: db)
    let accountRepo = AccountRepository(database: db)
    let txRepo = TransactionRepository(database: db)
    let calendar = utcCalendar()
    let recurringRepo = RecurringRuleRepository(database: db, calendar: calendar)

    let debitCard = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "招商储蓄卡",
            type: .debitCard,
            initialBalanceMinor: 1_000_000,
            actorID: ctx.userID
        )
    )
    let savingsCard = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "备用储蓄卡",
            type: .debitCard,
            initialBalanceMinor: 500_000,
            actorID: ctx.userID
        )
    )
    let accounts = try accountRepo.listAccountBalances(ledgerID: ctx.ledgerID)
    let receivableAccount = accounts.first { $0.account.type == .receivable }!.account

    let expenseCategories = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense)
    let incomeCategories = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .income)
    let diningCategory = expenseCategories.first { $0.name == "餐饮" }!
    let housingCategory = expenseCategories.first { $0.name == "居住" } ?? expenseCategories.first!
    let salaryCategory = incomeCategories.first { $0.name == "工资" } ?? incomeCategories.first!

    return RecurringTestEnv(
        db: db,
        ctx: ctx,
        ledgerRepo: ledgerRepo,
        accountRepo: accountRepo,
        txRepo: txRepo,
        recurringRepo: recurringRepo,
        calendar: calendar,
        debitCard: debitCard,
        savingsCard: savingsCard,
        receivableAccount: receivableAccount,
        diningCategory: diningCategory,
        housingCategory: housingCategory,
        salaryCategory: salaryCategory
    )
}

private struct OutboxRow: FetchableRecord, Sendable {
    let entityType: String
    let entityID: String
    let ledgerID: String
    let operation: String
    let payloadJSON: String

    init(row: Row) {
        self.entityType = row["entity_type"]
        self.entityID = row["entity_id"]
        self.ledgerID = row["ledger_id"]
        self.operation = row["operation"]
        self.payloadJSON = row["payload_json"]
    }
}

private func fetchOutboxRows(db: DatabaseManager, entityType: String? = nil) throws -> [OutboxRow] {
    try db.reader.read { conn in
        if let entityType {
            return try OutboxRow.fetchAll(
                conn,
                sql: "SELECT entity_type, entity_id, ledger_id, operation, payload_json FROM sync_outbox WHERE entity_type = ? ORDER BY rowid ASC",
                arguments: [entityType]
            )
        }
        return try OutboxRow.fetchAll(
            conn,
            sql: "SELECT entity_type, entity_id, ledger_id, operation, payload_json FROM sync_outbox ORDER BY rowid ASC"
        )
    }
}

private func decodeRule(_ json: String) throws -> RecurringRule {
    try JSONDecoder().decode(RecurringRule.self, from: Data(json.utf8))
}

@Test("RecurringRule CRUD emits full outbox rows and enforces validation")
func recurringRuleCRUDAndOutboxEmission() throws {
    let env = try makeRecurringTestEnv()
    let otherLedger = try env.ledgerRepo.createLedger(name: "副账本", kind: .sharedReserved, ownerID: env.ctx.userID)
    let otherAccount = try env.accountRepo.createAccount(
        CreateAccountInput(ledgerID: otherLedger.id, name: "共享卡", type: .debitCard, actorID: env.ctx.userID)
    )
    let otherCategory = try env.ledgerRepo.listCategories(ledgerID: otherLedger.id, direction: .expense).first!
    let archivedAccount = try env.accountRepo.createAccount(
        CreateAccountInput(ledgerID: env.ctx.ledgerID, name: "旧卡", type: .debitCard, actorID: env.ctx.userID)
    )
    _ = try env.accountRepo.setAccountArchived(id: archivedAccount.id, isArchived: true, actorID: env.ctx.userID)

    // Validation errors
    #expect(throws: RecurringRepositoryError.invalidTitle) {
        try env.recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: env.ctx.ledgerID,
                title: "   ",
                kind: .expense,
                frequency: .monthly,
                nextDueAt: utcMs(year: 2026, month: 5, day: 1),
                amountMinor: 2100,
                accountID: env.debitCard.id,
                categoryID: env.housingCategory.id,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: RecurringRepositoryError.invalidAmount) {
        try env.recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: env.ctx.ledgerID,
                title: "iCloud",
                kind: .expense,
                frequency: .monthly,
                nextDueAt: utcMs(year: 2026, month: 5, day: 1),
                amountMinor: 0,
                accountID: env.debitCard.id,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: RecurringRepositoryError.invalidIntervalCount) {
        try env.recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: env.ctx.ledgerID,
                title: "iCloud",
                kind: .expense,
                frequency: .monthly,
                intervalCount: 0,
                nextDueAt: utcMs(year: 2026, month: 5, day: 1),
                amountMinor: 2100,
                accountID: env.debitCard.id,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: RecurringRepositoryError.receivableAccountNotAllowed(accountID: env.receivableAccount.id)) {
        try env.recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: env.ctx.ledgerID,
                title: "iCloud",
                kind: .expense,
                frequency: .monthly,
                nextDueAt: utcMs(year: 2026, month: 5, day: 1),
                amountMinor: 2100,
                accountID: env.receivableAccount.id,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: RecurringRepositoryError.accountArchived(archivedAccount.id)) {
        try env.recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: env.ctx.ledgerID,
                title: "iCloud",
                kind: .expense,
                frequency: .monthly,
                nextDueAt: utcMs(year: 2026, month: 5, day: 1),
                amountMinor: 2100,
                accountID: archivedAccount.id,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: RecurringRepositoryError.crossLedgerReference(expectedLedgerID: env.ctx.ledgerID, entityID: otherAccount.id)) {
        try env.recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: env.ctx.ledgerID,
                title: "iCloud",
                kind: .expense,
                frequency: .monthly,
                nextDueAt: utcMs(year: 2026, month: 5, day: 1),
                amountMinor: 2100,
                accountID: otherAccount.id,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: RecurringRepositoryError.transferRequiresDistinctCounterparty) {
        try env.recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: env.ctx.ledgerID,
                title: "定存转账",
                kind: .transfer,
                frequency: .monthly,
                nextDueAt: utcMs(year: 2026, month: 5, day: 1),
                amountMinor: 100_000,
                accountID: env.debitCard.id,
                counterpartyAccountID: env.debitCard.id,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: RecurringRepositoryError.transferRequiresDistinctCounterparty) {
        try env.recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: env.ctx.ledgerID,
                title: "定存转账",
                kind: .transfer,
                frequency: .monthly,
                nextDueAt: utcMs(year: 2026, month: 5, day: 1),
                amountMinor: 100_000,
                accountID: env.debitCard.id,
                counterpartyAccountID: nil,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: RecurringRepositoryError.categoryDirectionMismatch(categoryID: env.salaryCategory.id, expected: .expense)) {
        try env.recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: env.ctx.ledgerID,
                title: "房租",
                kind: .expense,
                frequency: .monthly,
                nextDueAt: utcMs(year: 2026, month: 5, day: 1),
                amountMinor: 450_000,
                accountID: env.debitCard.id,
                categoryID: env.salaryCategory.id,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: RecurringRepositoryError.crossLedgerReference(expectedLedgerID: env.ctx.ledgerID, entityID: otherCategory.id)) {
        try env.recurringRepo.createRule(
            CreateRecurringRuleInput(
                ledgerID: env.ctx.ledgerID,
                title: "房租",
                kind: .expense,
                frequency: .monthly,
                nextDueAt: utcMs(year: 2026, month: 5, day: 1),
                amountMinor: 450_000,
                accountID: env.debitCard.id,
                categoryID: otherCategory.id,
                actorID: env.ctx.userID
            )
        )
    }

    // Create -> Update -> Toggle -> Soft Delete
    let created = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "  iCloud+ 200GB  ",
            kind: .expense,
            frequency: .monthly,
            intervalCount: 1,
            nextDueAt: utcMs(year: 2026, month: 5, day: 10),
            amountMinor: 2100,
            accountID: env.debitCard.id,
            categoryID: env.housingCategory.id,
            autoPost: false,
            note: " 云盘订阅 ",
            actorID: env.ctx.userID
        )
    )
    #expect(created.title == "iCloud+ 200GB")
    #expect(created.note == "云盘订阅")
    #expect(created.currencyCode == "CNY")
    #expect(created.syncVersion == 0)

    let updated = try env.recurringRepo.updateRule(
        UpdateRecurringRuleInput(
            id: created.id,
            title: "iCloud+ 2TB",
            kind: .expense,
            frequency: .monthly,
            intervalCount: 1,
            nextDueAt: utcMs(year: 2026, month: 5, day: 12),
            amountMinor: 6800,
            accountID: env.savingsCard.id,
            categoryID: env.diningCategory.id,
            autoPost: true,
            isActive: true,
            note: "升级容量",
            actorID: env.ctx.userID
        )
    )
    #expect(updated.title == "iCloud+ 2TB")
    #expect(updated.amountMinor == 6800)
    #expect(updated.syncVersion == 1)

    let paused = try env.recurringRepo.setRuleActive(id: created.id, isActive: false, actorID: env.ctx.userID)
    #expect(paused.isActive == false)
    #expect(paused.syncVersion == 2)
    #expect(try env.recurringRepo.listRules(ledgerID: env.ctx.ledgerID, includeInactive: false).isEmpty)
    #expect(try env.recurringRepo.listRules(ledgerID: env.ctx.ledgerID, includeInactive: true).count == 1)

    try env.recurringRepo.softDeleteRule(id: created.id, actorID: env.ctx.userID)
    #expect(try env.recurringRepo.listRules(ledgerID: env.ctx.ledgerID).isEmpty)
    let withDeleted = try env.recurringRepo.listRules(ledgerID: env.ctx.ledgerID, includeDeleted: true)
    #expect(withDeleted.count == 1)
    #expect(withDeleted[0].deletedAt != nil)
    #expect(withDeleted[0].syncVersion == 3)

    let outbox = try fetchOutboxRows(db: env.db, entityType: "recurring_rule")
    #expect(outbox.count == 4)
    #expect(outbox.map(\.operation) == ["insert", "update", "update", "delete"])
    #expect(try decodeRule(outbox[0].payloadJSON) == created)
    #expect(try decodeRule(outbox[1].payloadJSON) == updated)
    #expect(try decodeRule(outbox[2].payloadJSON) == paused)
    #expect(try decodeRule(outbox[3].payloadJSON) == withDeleted[0])
}

@Test("postDueRule advances month-end and leap-year dates and atomically writes tx + outbox")
func postDueRuleAdvancesMonthEndAndLeapYearCleanly() throws {
    let env = try makeRecurringTestEnv()

    let nonLeapRule = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "月末房租",
            kind: .expense,
            frequency: .monthly,
            intervalCount: 1,
            nextDueAt: utcMs(year: 2026, month: 1, day: 31, hour: 9, minute: 30, second: 15),
            amountMinor: 450_000,
            accountID: env.debitCard.id,
            categoryID: env.housingCategory.id,
            note: "一居室",
            actorID: env.ctx.userID
        )
    )
    #expect(nonLeapRule.anchorDay == 31)
    let nonLeapResult = try env.recurringRepo.postDueRule(id: nonLeapRule.id, actorID: env.ctx.userID)
    #expect(nonLeapResult.transaction.kind == .expense)
    #expect(nonLeapResult.transaction.amountMinor == 450_000)
    #expect(nonLeapResult.transaction.occurredAt == utcMs(year: 2026, month: 1, day: 31, hour: 9, minute: 30, second: 15))
    #expect(nonLeapResult.updatedRule.nextDueAt == utcMs(year: 2026, month: 2, day: 28, hour: 9, minute: 30, second: 15))
    #expect(nonLeapResult.updatedRule.anchorDay == 31)
    #expect(nonLeapResult.updatedRule.syncVersion == 1)

    // Editing title without changing nextDueAt or frequency preserves anchorDay = 31.
    let renamedNonLeap = try env.recurringRepo.updateRule(
        UpdateRecurringRuleInput(
            id: nonLeapRule.id,
            title: "月末房租（主卧）",
            kind: .expense,
            frequency: .monthly,
            intervalCount: 1,
            nextDueAt: nonLeapResult.updatedRule.nextDueAt,
            amountMinor: 450_000,
            accountID: env.debitCard.id,
            categoryID: env.housingCategory.id,
            note: "一居室",
            actorID: env.ctx.userID
        )
    )
    #expect(renamedNonLeap.anchorDay == 31)

    let nonLeapPost2 = try env.recurringRepo.postDueRule(id: nonLeapRule.id, actorID: env.ctx.userID)
    #expect(nonLeapPost2.updatedRule.nextDueAt == utcMs(year: 2026, month: 3, day: 31, hour: 9, minute: 30, second: 15))
    let nonLeapPost3 = try env.recurringRepo.postDueRule(id: nonLeapRule.id, actorID: env.ctx.userID)
    #expect(nonLeapPost3.updatedRule.nextDueAt == utcMs(year: 2026, month: 4, day: 30, hour: 9, minute: 30, second: 15))

    let leapRule = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "闰年订阅",
            kind: .expense,
            frequency: .monthly,
            intervalCount: 1,
            nextDueAt: utcMs(year: 2024, month: 1, day: 31),
            amountMinor: 2100,
            accountID: env.debitCard.id,
            actorID: env.ctx.userID
        )
    )
    #expect(leapRule.anchorDay == 31)
    let leapResult = try env.recurringRepo.postDueRule(id: leapRule.id, actorID: env.ctx.userID)
    #expect(leapResult.updatedRule.nextDueAt == utcMs(year: 2024, month: 2, day: 29))
    let leapPost2 = try env.recurringRepo.postDueRule(id: leapRule.id, actorID: env.ctx.userID)
    #expect(leapPost2.updatedRule.nextDueAt == utcMs(year: 2024, month: 3, day: 31))

    let yearlyLeapRule = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "闰日年费",
            kind: .expense,
            frequency: .yearly,
            intervalCount: 1,
            nextDueAt: utcMs(year: 2024, month: 2, day: 29, hour: 12, minute: 15, second: 45),
            amountMinor: 10_000,
            accountID: env.debitCard.id,
            actorID: env.ctx.userID
        )
    )
    #expect(yearlyLeapRule.anchorDay == 29)
    let y1 = try env.recurringRepo.postDueRule(id: yearlyLeapRule.id, actorID: env.ctx.userID)
    #expect(y1.updatedRule.nextDueAt == utcMs(year: 2025, month: 2, day: 28, hour: 12, minute: 15, second: 45))
    let y2 = try env.recurringRepo.postDueRule(id: yearlyLeapRule.id, actorID: env.ctx.userID)
    #expect(y2.updatedRule.nextDueAt == utcMs(year: 2026, month: 2, day: 28, hour: 12, minute: 15, second: 45))
    let y3 = try env.recurringRepo.postDueRule(id: yearlyLeapRule.id, actorID: env.ctx.userID)
    #expect(y3.updatedRule.nextDueAt == utcMs(year: 2027, month: 2, day: 28, hour: 12, minute: 15, second: 45))
    let y4 = try env.recurringRepo.postDueRule(id: yearlyLeapRule.id, actorID: env.ctx.userID)
    #expect(y4.updatedRule.nextDueAt == utcMs(year: 2028, month: 2, day: 29, hour: 12, minute: 15, second: 45))

    let incomeRule = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "租金收入",
            kind: .income,
            frequency: .monthly,
            nextDueAt: utcMs(year: 2026, month: 3, day: 5),
            amountMinor: 100_000,
            accountID: env.debitCard.id,
            categoryID: env.salaryCategory.id,
            actorID: env.ctx.userID
        )
    )
    #expect(incomeRule.anchorDay == 5)
    let incomeResult = try env.recurringRepo.postDueRule(id: incomeRule.id, actorID: env.ctx.userID)
    #expect(incomeResult.transaction.kind == .income)
    #expect(incomeResult.updatedRule.nextDueAt == utcMs(year: 2026, month: 4, day: 5))

    let transferRule = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "强制储蓄",
            kind: .transfer,
            frequency: .weekly,
            nextDueAt: utcMs(year: 2026, month: 4, day: 1),
            amountMinor: 50_000,
            accountID: env.debitCard.id,
            counterpartyAccountID: env.savingsCard.id,
            actorID: env.ctx.userID
        )
    )
    #expect(transferRule.anchorDay == nil)
    let transferResult = try env.recurringRepo.postDueRule(id: transferRule.id, actorID: env.ctx.userID)
    #expect(transferResult.transaction.kind == .transfer)
    #expect(transferResult.transaction.counterpartyAccountID == env.savingsCard.id)
    #expect(transferResult.updatedRule.nextDueAt == utcMs(year: 2026, month: 4, day: 8))

    // Balances reflect 3x non-leap rent, 2x leap sub, 4x yearly leap fee, 1x income, 1x transfer
    let snapshots = try env.accountRepo.listAccountBalances(ledgerID: env.ctx.ledgerID)
    let debitBalance = snapshots.first { $0.account.id == env.debitCard.id }!.balanceMinor
    let savingsBalance = snapshots.first { $0.account.id == env.savingsCard.id }!.balanceMinor
    #expect(debitBalance == 1_000_000 - (450_000 * 3) - (2_100 * 2) - (10_000 * 4) + 100_000 - 50_000)
    #expect(savingsBalance == 500_000 + 50_000)

    // Both transaction insert and recurring_rule update outbox entries exist
    let txOutbox = try fetchOutboxRows(db: env.db, entityType: "transaction")
    #expect(txOutbox.count == 11)
    let ruleOutbox = try fetchOutboxRows(db: env.db, entityType: "recurring_rule")
    let updatedNonLeapOutbox = ruleOutbox.last { $0.entityID == nonLeapRule.id.uuidString && $0.operation == "update" }!
    #expect(try decodeRule(updatedNonLeapOutbox.payloadJSON) == nonLeapPost3.updatedRule)

    // Backward-compatible decoding when legacy JSON omits anchor_day
    var legacyDict = try #require(
        JSONSerialization.jsonObject(with: Data(updatedNonLeapOutbox.payloadJSON.utf8)) as? [String: Any]
    )
    legacyDict.removeValue(forKey: "anchor_day")
    let legacyData = try JSONSerialization.data(withJSONObject: legacyDict)
    let decodedLegacy = try JSONDecoder().decode(RecurringRule.self, from: legacyData)
    #expect(decodedLegacy.anchorDay == nil)

    // Changing nextDueAt recomputes anchorDay; switching to .weekly clears anchorDay to nil
    let movedRule = try env.recurringRepo.updateRule(
        UpdateRecurringRuleInput(
            id: nonLeapRule.id,
            title: "月末房租（主卧）",
            kind: .expense,
            frequency: .monthly,
            intervalCount: 1,
            nextDueAt: utcMs(year: 2026, month: 5, day: 15),
            amountMinor: 450_000,
            accountID: env.debitCard.id,
            categoryID: env.housingCategory.id,
            actorID: env.ctx.userID
        )
    )
    #expect(movedRule.anchorDay == 15)
    let weeklyRule = try env.recurringRepo.updateRule(
        UpdateRecurringRuleInput(
            id: nonLeapRule.id,
            title: "月末房租（主卧）",
            kind: .expense,
            frequency: .weekly,
            intervalCount: 1,
            nextDueAt: utcMs(year: 2026, month: 5, day: 15),
            amountMinor: 450_000,
            accountID: env.debitCard.id,
            categoryID: env.housingCategory.id,
            actorID: env.ctx.userID
        )
    )
    #expect(weeklyRule.anchorDay == nil)

    // Salary credit cannot be auto-posted
    let salaryRule = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "发薪提醒",
            kind: .salaryCredit,
            frequency: .monthly,
            nextDueAt: utcMs(year: 2026, month: 4, day: 15),
            amountMinor: 2_000_000,
            accountID: env.debitCard.id,
            categoryID: env.salaryCategory.id,
            actorID: env.ctx.userID
        )
    )
    #expect(throws: RecurringRepositoryError.unsupportedAutoPostKind(.salaryCredit)) {
        try env.recurringRepo.postDueRule(id: salaryRule.id, actorID: env.ctx.userID)
    }

    // Inactive and deleted rules rejected
    _ = try env.recurringRepo.setRuleActive(id: incomeRule.id, isActive: false, actorID: env.ctx.userID)
    #expect(throws: RecurringRepositoryError.ruleInactive(incomeRule.id)) {
        try env.recurringRepo.postDueRule(id: incomeRule.id, actorID: env.ctx.userID)
    }
    try env.recurringRepo.softDeleteRule(id: transferRule.id, actorID: env.ctx.userID)
    #expect(throws: RecurringRepositoryError.ruleNotFound(transferRule.id)) {
        try env.recurringRepo.postDueRule(id: transferRule.id, actorID: env.ctx.userID)
    }
}

@Test("upcomingBills filters window, excludes inactive/deleted, sorts ascending, and flags overdue")
func upcomingBillsFiltersWindowAndFlagsOverdue() throws {
    let env = try makeRecurringTestEnv()
    let referenceDate = utcDate(year: 2026, month: 4, day: 10, hour: 12, minute: 0)

    let overdue = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "逾期宽带",
            kind: .expense,
            frequency: .monthly,
            nextDueAt: utcMs(year: 2026, month: 4, day: 7, hour: 23, minute: 59),
            amountMinor: 12_900,
            accountID: env.debitCard.id,
            actorID: env.ctx.userID
        )
    )
    let dueToday = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "今日水费",
            kind: .expense,
            frequency: .monthly,
            nextDueAt: utcMs(year: 2026, month: 4, day: 10, hour: 0, minute: 0),
            amountMinor: 5_000,
            accountID: env.debitCard.id,
            actorID: env.ctx.userID
        )
    )
    let onBoundary = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "窗口末日房租",
            kind: .expense,
            frequency: .monthly,
            nextDueAt: utcMs(year: 2026, month: 4, day: 20, hour: 23, minute: 59),
            amountMinor: 450_000,
            accountID: env.debitCard.id,
            actorID: env.ctx.userID
        )
    )
    _ = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "超出窗口",
            kind: .expense,
            frequency: .monthly,
            nextDueAt: utcMs(year: 2026, month: 4, day: 21, hour: 0, minute: 0),
            amountMinor: 10_000,
            accountID: env.debitCard.id,
            actorID: env.ctx.userID
        )
    )
    let inactive = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "已暂停",
            kind: .expense,
            frequency: .monthly,
            nextDueAt: utcMs(year: 2026, month: 4, day: 12),
            amountMinor: 3_000,
            accountID: env.debitCard.id,
            isActive: false,
            actorID: env.ctx.userID
        )
    )
    let deleted = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "已删除",
            kind: .expense,
            frequency: .monthly,
            nextDueAt: utcMs(year: 2026, month: 4, day: 11),
            amountMinor: 3_000,
            accountID: env.debitCard.id,
            actorID: env.ctx.userID
        )
    )
    try env.recurringRepo.softDeleteRule(id: deleted.id, actorID: env.ctx.userID)
    #expect(inactive.isActive == false)

    let bills = try env.recurringRepo.upcomingBills(
        ledgerID: env.ctx.ledgerID,
        withinDays: 10,
        referenceDate: referenceDate
    )
    #expect(bills.map(\.rule.id) == [overdue.id, dueToday.id, onBoundary.id])
    #expect(bills[0].isOverdue == true)
    #expect(bills[0].daysUntilDue == -3)
    #expect(bills[1].isOverdue == false)
    #expect(bills[1].daysUntilDue == 0)
    #expect(bills[2].isOverdue == false)
    #expect(bills[2].daysUntilDue == 10)
}

@Test("detectSubscriptionCandidates finds monthly and weekly expenses and excludes tracked or noisy entries")
func detectSubscriptionCandidatesFindsMonthlyAndWeeklyAndExcludesTrackedOrNoisy() throws {
    let env = try makeRecurringTestEnv()
    let referenceDate = utcDate(year: 2026, month: 6, day: 1, hour: 12, minute: 0)

    // 1. Monthly iCloud (<=10% variance, 2100/2100/2200) -> median 2100
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id, categoryID: env.housingCategory.id,
        amountMinor: 2100, occurredAtMs: utcMs(year: 2026, month: 3, day: 15), merchant: "iCloud", actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id, categoryID: env.housingCategory.id,
        amountMinor: 2100, occurredAtMs: utcMs(year: 2026, month: 4, day: 15), merchant: " icloud ", actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id, categoryID: env.housingCategory.id,
        amountMinor: 2200, occurredAtMs: utcMs(year: 2026, month: 5, day: 15), merchant: "iCloud", actorID: env.ctx.userID
    ))

    // 2. Monthly 房租 via note fallback (no merchant)
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.savingsCard.id, categoryID: env.housingCategory.id,
        amountMinor: 450_000, occurredAtMs: utcMs(year: 2026, month: 4, day: 1), note: "房 租", actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.savingsCard.id, categoryID: env.housingCategory.id,
        amountMinor: 450_000, occurredAtMs: utcMs(year: 2026, month: 5, day: 2), note: "房租", actorID: env.ctx.userID
    ))

    // 3. Weekly 健身私教
    for day in [10, 17, 24] {
        _ = try env.txRepo.createExpense(CreateExpenseInput(
            ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id, categoryID: env.diningCategory.id,
            amountMinor: 20_000, occurredAtMs: utcMs(year: 2026, month: 5, day: day), merchant: "健身私教", actorID: env.ctx.userID
        ))
    }

    // 4. One-off merchant -> excluded
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 9900, occurredAtMs: utcMs(year: 2026, month: 5, day: 10), merchant: "一次性购买", actorID: env.ctx.userID
    ))

    // 5. Wildly varying merchant (>10% variance) -> excluded
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 10_000, occurredAtMs: utcMs(year: 2026, month: 4, day: 1), merchant: "变动商超", actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 20_000, occurredAtMs: utcMs(year: 2026, month: 5, day: 1), merchant: "变动商超", actorID: env.ctx.userID
    ))

    // 6. Soft-deleted second occurrence -> leaves only 1 -> excluded
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 3_000, occurredAtMs: utcMs(year: 2026, month: 4, day: 5), merchant: "已删会员", actorID: env.ctx.userID
    ))
    let deletedTx = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 3_000, occurredAtMs: utcMs(year: 2026, month: 5, day: 5), merchant: "已删会员", actorID: env.ctx.userID
    ))
    try env.txRepo.softDeleteTransaction(id: deletedTx.transaction.id, actorID: env.ctx.userID)

    // 7. Fully refunded second occurrence -> leaves only 1 -> excluded
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 1_800, occurredAtMs: utcMs(year: 2026, month: 4, day: 8), merchant: "全退视频会员", actorID: env.ctx.userID
    ))
    let refundedTx = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 1_800, occurredAtMs: utcMs(year: 2026, month: 5, day: 8), merchant: "全退视频会员", actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createRefund(CreateRefundInput(
        parentTransactionID: refundedTx.transaction.id,
        accountID: env.debitCard.id,
        amountMinor: 1_800,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 9),
        actorID: env.ctx.userID
    ))

    // 8. Covered by active RecurringRule -> excluded (case/space insensitive)
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 1_500, occurredAtMs: utcMs(year: 2026, month: 4, day: 20), merchant: "Spotify", actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 1_500, occurredAtMs: utcMs(year: 2026, month: 5, day: 20), merchant: "spotify", actorID: env.ctx.userID
    ))
    _ = try env.recurringRepo.createRule(CreateRecurringRuleInput(
        ledgerID: env.ctx.ledgerID,
        title: " Spotify ",
        kind: .expense,
        frequency: .monthly,
        nextDueAt: utcMs(year: 2026, month: 6, day: 20),
        amountMinor: 1_500,
        accountID: env.debitCard.id,
        actorID: env.ctx.userID
    ))

    // 9. Older than 185 days -> leaves only 1 in window -> excluded
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 5_000, occurredAtMs: utcMs(year: 2025, month: 11, day: 1), merchant: "过期杂志", actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 5_000, occurredAtMs: utcMs(year: 2026, month: 5, day: 1), merchant: "过期杂志", actorID: env.ctx.userID
    ))

    // 10. Covered only by inactive rule -> still detected
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 2_500, occurredAtMs: utcMs(year: 2026, month: 4, day: 2), merchant: "音乐会员", actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID, accountID: env.debitCard.id,
        amountMinor: 2_500, occurredAtMs: utcMs(year: 2026, month: 5, day: 2), merchant: "音乐会员", actorID: env.ctx.userID
    ))
    _ = try env.recurringRepo.createRule(CreateRecurringRuleInput(
        ledgerID: env.ctx.ledgerID,
        title: "音乐会员",
        kind: .expense,
        frequency: .monthly,
        nextDueAt: utcMs(year: 2026, month: 6, day: 2),
        amountMinor: 2_500,
        accountID: env.debitCard.id,
        isActive: false,
        actorID: env.ctx.userID
    ))

    let candidates = try env.recurringRepo.detectSubscriptionCandidates(
        ledgerID: env.ctx.ledgerID,
        referenceDate: referenceDate
    )
    let byKey = Dictionary(uniqueKeysWithValues: candidates.map { ($0.normalizedKey, $0) })

    #expect(Set(byKey.keys) == Set(["icloud", "房租", "健身私教", "音乐会员"]))

    let iCloud = try #require(byKey["icloud"])
    #expect(iCloud.suggestedFrequency == .monthly)
    #expect(iCloud.medianAmountMinor == 2100)
    #expect(iCloud.occurrenceCount == 3)
    #expect(iCloud.lastOccurredAt == utcMs(year: 2026, month: 5, day: 15))
    #expect(iCloud.estimatedNextDueAt == utcMs(year: 2026, month: 6, day: 15))
    #expect(iCloud.suggestedAccountID == env.debitCard.id)
    #expect(iCloud.suggestedCategoryID == env.housingCategory.id)

    let rent = try #require(byKey["房租"])
    #expect(rent.suggestedFrequency == .monthly)
    #expect(rent.medianAmountMinor == 450_000)
    #expect(rent.occurrenceCount == 2)
    #expect(rent.merchantDisplay == "房租")
    #expect(rent.suggestedAccountID == env.savingsCard.id)

    let gym = try #require(byKey["健身私教"])
    #expect(gym.suggestedFrequency == .weekly)
    #expect(gym.medianAmountMinor == 20_000)
    #expect(gym.occurrenceCount == 3)
    #expect(gym.estimatedNextDueAt == utcMs(year: 2026, month: 5, day: 31))
}

@Test("detectAnomalies flags outliers, uses fallback baseline, and ignores refunded or reimbursable expenses")
func anomalyDetectionFlagsOutliersAndIgnoresRefundedOrReimbursableExpenses() throws {
    let env = try makeRecurringTestEnv()
    let insights = InsightsService(database: env.db, calendar: env.calendar)
    let expenseCategories = try env.ledgerRepo.listCategories(ledgerID: env.ctx.ledgerID, direction: .expense)
    let shoppingCategory = expenseCategories.first { $0.name == "购物" } ?? env.housingCategory

    // 4 normal dining expenses (¥40 each) in the prior 6-month baseline window (2025-11..2026-04)
    for (year, month, day, amount) in [
        (2025, 11, 10, Int64(3_800)),
        (2026, 1, 12, Int64(4_000)),
        (2026, 2, 14, Int64(4_000)),
        (2026, 3, 20, Int64(4_200))
    ] {
        _ = try env.txRepo.createExpense(CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debitCard.id,
            categoryID: env.diningCategory.id,
            amountMinor: amount,
            occurredAtMs: utcMs(year: year, month: month, day: day),
            merchant: "日常快餐",
            actorID: env.ctx.userID
        ))
    }

    // Outlier dining expense in 2026-05 (¥350 vs ¥40 median => 8.75x)
    let diningOutlier = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 35_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 15),
        merchant: "高端日料",
        actorID: env.ctx.userID
    )).transaction

    // Below ¥200 floor (¥150 is 3.75x baseline) -> must NOT trigger
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 15_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 12),
        merchant: "双人简餐",
        actorID: env.ctx.userID
    ))

    // ¥600 dining expense refunded in full within the SAME month -> 0 anomalies in both modes
    let sameMonthRefunded = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 60_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 10),
        merchant: "误扣餐厅",
        actorID: env.ctx.userID
    )).transaction
    _ = try env.txRepo.createRefund(CreateRefundInput(
        parentTransactionID: sameMonthRefunded.id,
        accountID: env.debitCard.id,
        amountMinor: 60_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 11),
        actorID: env.ctx.userID
    ))

    // ¥600 dining expense refunded in full in NEXT month (2026-06)
    let crossMonthRefunded = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 60_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 20),
        merchant: "跨月退款宴席",
        actorID: env.ctx.userID
    )).transaction
    _ = try env.txRepo.createRefund(CreateRefundInput(
        parentTransactionID: crossMonthRefunded.id,
        accountID: env.debitCard.id,
        amountMinor: 60_000,
        occurredAtMs: utcMs(year: 2026, month: 6, day: 2),
        actorID: env.ctx.userID
    ))

    // ¥600 expense that is 100% reimbursable -> must NOT trigger
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 60_000,
        reimbursableMinor: 60_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 18),
        merchant: "公司团建垫付",
        actorID: env.ctx.userID
    ))

    // Split ¥600 expense with ¥550 reimbursable and ¥50 personal -> net ¥50 -> must NOT trigger
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: nil,
        amountMinor: 60_000,
        splits: [
            SplitInput(categoryID: env.diningCategory.id, amountMinor: 5_000, reimbursableMinor: 0),
            SplitInput(categoryID: env.housingCategory.id, amountMinor: 55_000, reimbursableMinor: 55_000)
        ],
        occurredAtMs: utcMs(year: 2026, month: 5, day: 19),
        merchant: "差旅合并支付",
        actorID: env.ctx.userID
    ))

    // Shopping has <3 baseline entries, so falls back to overall median (¥40) with 2.5x threshold.
    // Shopping ¥250 (6.25x overall median >= 2.5x and >= ¥200) -> triggers; note fallback used when merchant is nil.
    let shoppingOutlier = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: shoppingCategory.id,
        amountMinor: 25_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 16),
        note: "电器配件",
        actorID: env.ctx.userID
    )).transaction

    // Fully refunded baseline expense (¥500) must not distort baseline median.
    let refundedBaseline = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: shoppingCategory.id,
        amountMinor: 50_000,
        occurredAtMs: utcMs(year: 2026, month: 3, day: 10),
        merchant: "已退商品",
        actorID: env.ctx.userID
    )).transaction
    _ = try env.txRepo.createRefund(CreateRefundInput(
        parentTransactionID: refundedBaseline.id,
        accountID: env.debitCard.id,
        amountMinor: 50_000,
        occurredAtMs: utcMs(year: 2026, month: 3, day: 12),
        actorID: env.ctx.userID
    ))

    // Under .byOriginalExpenseMonth, cross-month full refund wipes out the ¥600 anomaly.
    let originalAnomalies = try insights.detectAnomalies(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 5,
        refundMode: .byOriginalExpenseMonth
    )
    #expect(originalAnomalies.map(\.transactionID) == [diningOutlier.id, shoppingOutlier.id])
    #expect(originalAnomalies[0].id == diningOutlier.id)
    #expect(originalAnomalies[0].merchantOrNote == "高端日料")
    #expect(originalAnomalies[0].categoryID == env.diningCategory.id)
    #expect(originalAnomalies[0].categoryName == env.diningCategory.name)
    #expect(originalAnomalies[0].netAmountMinor == 35_000)
    #expect(originalAnomalies[0].baselineMinor == 4_000)
    #expect(originalAnomalies[0].multiple == Decimal(string: "8.75")!)
    #expect(originalAnomalies[0].occurredAt == utcMs(year: 2026, month: 5, day: 15))
    #expect(!originalAnomalies[0].reason.isEmpty)

    #expect(originalAnomalies[1].merchantOrNote == "电器配件")
    #expect(originalAnomalies[1].netAmountMinor == 25_000)
    #expect(originalAnomalies[1].baselineMinor == 4_000)
    #expect(originalAnomalies[1].multiple == Decimal(string: "6.25")!)

    // Under .byOccurrenceMonth, the June refund is not applied to May, so crossMonthRefunded appears first.
    let occurrenceAnomalies = try insights.detectAnomalies(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 5,
        refundMode: .byOccurrenceMonth
    )
    #expect(occurrenceAnomalies.map(\.transactionID) == [crossMonthRefunded.id, diningOutlier.id, shoppingOutlier.id])

    // Verify overall fallback strict 2.5x boundary: add 3 expenses of ¥100 so overall median becomes ¥100.
    // Then add ¥240 (2.4x < 2.5x) and ¥250 (2.5x == 2.5x) in 住房 (0 baseline items).
    let freshEnv = try makeRecurringTestEnv()
    let freshInsights = InsightsService(database: freshEnv.db, calendar: freshEnv.calendar)
    let freshHousing = try #require(
        try freshEnv.ledgerRepo.listCategories(ledgerID: freshEnv.ctx.ledgerID, direction: .expense).first { $0.name == "住房" }
    )
    for month in [2, 3, 4] {
        _ = try freshEnv.txRepo.createExpense(CreateExpenseInput(
            ledgerID: freshEnv.ctx.ledgerID,
            accountID: freshEnv.debitCard.id,
            categoryID: freshEnv.diningCategory.id,
            amountMinor: 10_000,
            occurredAtMs: utcMs(year: 2026, month: month, day: 5),
            merchant: "基准消费",
            actorID: freshEnv.ctx.userID
        ))
    }
    _ = try freshEnv.txRepo.createExpense(CreateExpenseInput(
        ledgerID: freshEnv.ctx.ledgerID,
        accountID: freshEnv.debitCard.id,
        categoryID: freshHousing.id,
        amountMinor: 24_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 5),
        merchant: "2.4倍非异常",
        actorID: freshEnv.ctx.userID
    ))
    let boundaryTx = try freshEnv.txRepo.createExpense(CreateExpenseInput(
        ledgerID: freshEnv.ctx.ledgerID,
        accountID: freshEnv.debitCard.id,
        categoryID: freshHousing.id,
        amountMinor: 25_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 6),
        merchant: "2.5倍边界异常",
        actorID: freshEnv.ctx.userID
    )).transaction
    let boundaryAnomalies = try freshInsights.detectAnomalies(
        ledgerID: freshEnv.ctx.ledgerID,
        year: 2026,
        month: 5,
        refundMode: .byOriginalExpenseMonth
    )
    #expect(boundaryAnomalies.map(\.transactionID) == [boundaryTx.id])
    #expect(boundaryAnomalies[0].multiple == Decimal(string: "2.5")!)

    // A ledger with only fully refunded / 100% reimbursable expenses yields zero anomalies.
    let emptyEnv = try makeRecurringTestEnv()
    let emptyInsights = InsightsService(database: emptyEnv.db, calendar: emptyEnv.calendar)
    let fullRefundOnly = try emptyEnv.txRepo.createExpense(CreateExpenseInput(
        ledgerID: emptyEnv.ctx.ledgerID,
        accountID: emptyEnv.debitCard.id,
        categoryID: emptyEnv.diningCategory.id,
        amountMinor: 60_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 1),
        merchant: "全额退款",
        actorID: emptyEnv.ctx.userID
    )).transaction
    _ = try emptyEnv.txRepo.createRefund(CreateRefundInput(
        parentTransactionID: fullRefundOnly.id,
        accountID: emptyEnv.debitCard.id,
        amountMinor: 60_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 2),
        actorID: emptyEnv.ctx.userID
    ))
    _ = try emptyEnv.txRepo.createExpense(CreateExpenseInput(
        ledgerID: emptyEnv.ctx.ledgerID,
        accountID: emptyEnv.debitCard.id,
        categoryID: emptyEnv.diningCategory.id,
        amountMinor: 60_000,
        reimbursableMinor: 60_000,
        occurredAtMs: utcMs(year: 2026, month: 5, day: 3),
        merchant: "全额报销",
        actorID: emptyEnv.ctx.userID
    ))
    #expect(try emptyInsights.detectAnomalies(ledgerID: emptyEnv.ctx.ledgerID, year: 2026, month: 5, refundMode: .byOccurrenceMonth).isEmpty)
}

@Test("monthlyReview compares Jan against Dec of prior year, ranks category changes, and guards zero denominators")
func monthlyReviewComputesJanToDecMoMYoYAndZeroIncomeSavingRateNil() throws {
    let env = try makeRecurringTestEnv()
    let insights = InsightsService(database: env.db, calendar: env.calendar)
    let expenseCategories = try env.ledgerRepo.listCategories(ledgerID: env.ctx.ledgerID, direction: .expense)
    let shoppingCategory = try #require(expenseCategories.first { $0.name == "购物" })
    let housingCategory = try #require(expenseCategories.first { $0.name == "住房" })

    // Jan 2025: ¥500 dining
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 50_000,
        occurredAtMs: utcMs(year: 2025, month: 1, day: 10),
        actorID: env.ctx.userID
    ))

    // Dec 2025: ¥500 dining + ¥300 shopping = ¥800
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 50_000,
        occurredAtMs: utcMs(year: 2025, month: 12, day: 8),
        actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: shoppingCategory.id,
        amountMinor: 30_000,
        occurredAtMs: utcMs(year: 2025, month: 12, day: 18),
        actorID: env.ctx.userID
    ))

    // Jan 2026: ¥400 dining (-¥100), ¥600 shopping (+¥300), ¥500 housing (new, prev=0) = ¥1500; zero income
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 40_000,
        occurredAtMs: utcMs(year: 2026, month: 1, day: 5),
        actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: shoppingCategory.id,
        amountMinor: 60_000,
        occurredAtMs: utcMs(year: 2026, month: 1, day: 15),
        actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: housingCategory.id,
        amountMinor: 50_000,
        occurredAtMs: utcMs(year: 2026, month: 1, day: 20),
        actorID: env.ctx.userID
    ))

    let review = try insights.monthlyReview(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        month: 1,
        refundMode: .byOriginalExpenseMonth
    )
    #expect(review.year == 2026)
    #expect(review.month == 1)
    #expect(review.currentSummary.yearMonth == "2026-01")
    #expect(review.currentSummary.netExpenseMinor == 150_000)
    #expect(review.previousMonthSummary.yearMonth == "2025-12")
    #expect(review.previousMonthSummary.netExpenseMinor == 80_000)
    #expect(review.lastYearMonthSummary.yearMonth == "2025-01")
    #expect(review.lastYearMonthSummary.netExpenseMinor == 50_000)

    #expect(review.momExpenseDeltaMinor == 70_000)
    #expect(review.momExpenseDeltaRatio == Decimal(string: "0.875")!)
    #expect(review.yoyExpenseDeltaMinor == 100_000)
    #expect(review.yoyExpenseDeltaRatio == Decimal(2))
    #expect(review.savingRate == nil)

    // Ranked by abs(deltaMinor) descending: Housing (+500), Shopping (+300), Dining (-100)
    #expect(review.topCategoryChanges.map(\.categoryID) == [housingCategory.id, shoppingCategory.id, env.diningCategory.id])
    #expect(review.topCategoryChanges[0].deltaMinor == 50_000)
    #expect(review.topCategoryChanges[0].deltaRatio == nil)
    #expect(review.topCategoryChanges[1].deltaMinor == 30_000)
    #expect(review.topCategoryChanges[1].deltaRatio == Decimal(1))
    #expect(review.topCategoryChanges[2].deltaMinor == -10_000)
    #expect(review.topCategoryChanges[2].deltaRatio == Decimal(string: "-0.2")!)

    // Zero baseline month yields nil ratios without division-by-zero crashes
    let zeroBaselineReview = try insights.monthlyReview(
        ledgerID: env.ctx.ledgerID,
        year: 2025,
        month: 1,
        refundMode: .byOriginalExpenseMonth
    )
    #expect(zeroBaselineReview.momExpenseDeltaMinor == 50_000)
    #expect(zeroBaselineReview.momExpenseDeltaRatio == nil)
    #expect(zeroBaselineReview.yoyExpenseDeltaMinor == 50_000)
    #expect(zeroBaselineReview.yoyExpenseDeltaRatio == nil)
    #expect(zeroBaselineReview.savingRate == nil)
}

@Test("annualReview aggregates full year totals, saving rate, peak month, top categories, and YoY delta")
func annualReviewAggregatesFullYearTopCategoriesPeakMonthAndYoY() throws {
    let env = try makeRecurringTestEnv()
    let insights = InsightsService(database: env.db, calendar: env.calendar)
    let salaryRepo = SalaryRepository(database: env.db)
    let housingCategory = try #require(
        try env.ledgerRepo.listCategories(ledgerID: env.ctx.ledgerID, direction: .expense).first { $0.name == "住房" }
    )
    let housingFund = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: env.ctx.ledgerID,
            name: "公积金",
            type: .housingFund,
            initialBalanceMinor: 0,
            actorID: env.ctx.userID
        )
    )

    // 2025 baseline: ¥1,000 total net expense
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 100_000,
        occurredAtMs: utcMs(year: 2025, month: 6, day: 10),
        actorID: env.ctx.userID
    ))

    // 2026 expenses:
    // Mar: Dining ¥300
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 30_000,
        occurredAtMs: utcMs(year: 2026, month: 3, day: 10),
        actorID: env.ctx.userID
    ))
    // Jun: Dining ¥500 + Housing ¥700 = ¥1,200 (peak month)
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 50_000,
        occurredAtMs: utcMs(year: 2026, month: 6, day: 10),
        actorID: env.ctx.userID
    ))
    _ = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: housingCategory.id,
        amountMinor: 70_000,
        occurredAtMs: utcMs(year: 2026, month: 6, day: 15),
        actorID: env.ctx.userID
    ))
    // Sep: Dining ¥200, refunded ¥100 in Oct -> net Dining = 300 + 500 + 200 - 100 = ¥900
    let sepDining = try env.txRepo.createExpense(CreateExpenseInput(
        ledgerID: env.ctx.ledgerID,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 20_000,
        occurredAtMs: utcMs(year: 2026, month: 9, day: 25),
        actorID: env.ctx.userID
    )).transaction
    _ = try env.txRepo.createRefund(CreateRefundInput(
        parentTransactionID: sepDining.id,
        accountID: env.debitCard.id,
        amountMinor: 10_000,
        occurredAtMs: utcMs(year: 2026, month: 10, day: 5),
        actorID: env.ctx.userID
    ))

    // 2026 salary: base ¥20,000, tax ¥1,000, SS ¥2,000, HF personal ¥2,000, HF company ¥2,000
    // disposable = ¥15,000 (1_500_000), total comp = ¥19,000 (1_900_000)
    _ = try salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-04",
            payDateMs: utcMs(year: 2026, month: 4, day: 15),
            salaryAccountID: env.debitCard.id,
            housingFundAccountID: housingFund.id,
            baseSalaryMinor: 2_000_000,
            bonusMinor: 0,
            taxMinor: 100_000,
            socialSecurityMinor: 200_000,
            housingFundPersonalMinor: 200_000,
            housingFundCompanyMinor: 200_000,
            actorID: env.ctx.userID
        )
    )

    let annual = try insights.annualReview(
        ledgerID: env.ctx.ledgerID,
        year: 2026,
        refundMode: .byOriginalExpenseMonth
    )
    #expect(annual.year == 2026)
    #expect(annual.monthlySummaries.count == 12)
    #expect(annual.totalNetExpenseMinor == 160_000)
    #expect(annual.totalDisposableIncomeMinor == 1_500_000)
    #expect(annual.totalCompensationIncomeMinor == 1_900_000)
    #expect(annual.netSavingsMinor == 1_340_000)
    #expect(annual.savingRate == Decimal(1_340_000) / Decimal(1_500_000))
    #expect(annual.previousYearNetExpenseMinor == 100_000)
    #expect(annual.yoyExpenseDeltaMinor == 60_000)
    #expect(annual.yoyExpenseDeltaRatio == Decimal(string: "0.6")!)
    #expect(annual.peakExpenseMonth?.yearMonth == "2026-06")
    #expect(annual.peakExpenseMonth?.netExpenseMinor == 120_000)
    #expect(annual.topCategories.map(\.categoryID) == [env.diningCategory.id, housingCategory.id])
    #expect(annual.topCategories.map(\.netAmountMinor) == [90_000, 70_000])

    // Empty year yields nil savingRate, nil yoyExpenseDeltaRatio, and nil peakExpenseMonth
    let emptyAnnual = try insights.annualReview(
        ledgerID: env.ctx.ledgerID,
        year: 2022,
        refundMode: .byOccurrenceMonth
    )
    #expect(emptyAnnual.totalNetExpenseMinor == 0)
    #expect(emptyAnnual.savingRate == nil)
    #expect(emptyAnnual.yoyExpenseDeltaRatio == nil)
    #expect(emptyAnnual.peakExpenseMonth == nil)
    #expect(emptyAnnual.topCategories.isEmpty)
}

@Test("postDueRule rejects archived accounts and backfills legacy nil anchorDay")
func postDueRuleRejectsArchivedAccountsAndBackfillsLegacyAnchorDay() throws {
    let env = try makeRecurringTestEnv()

    let archivedSource = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: env.ctx.ledgerID,
            name: "已归档扣款卡",
            type: .debitCard,
            initialBalanceMinor: 100_000,
            actorID: env.ctx.userID
        )
    )
    let sourceRule = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "归档源账户规则",
            kind: .expense,
            frequency: .monthly,
            nextDueAt: utcMs(year: 2026, month: 4, day: 10),
            amountMinor: 5_000,
            accountID: archivedSource.id,
            categoryID: env.housingCategory.id,
            actorID: env.ctx.userID
        )
    )
    _ = try env.accountRepo.setAccountArchived(id: archivedSource.id, isArchived: true, actorID: env.ctx.userID)
    #expect(throws: RecurringRepositoryError.accountArchived(archivedSource.id)) {
        try env.recurringRepo.postDueRule(id: sourceRule.id, actorID: env.ctx.userID)
    }

    let archivedTarget = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: env.ctx.ledgerID,
            name: "已归档目标卡",
            type: .debitCard,
            initialBalanceMinor: 0,
            actorID: env.ctx.userID
        )
    )
    let transferRule = try env.recurringRepo.createRule(
        CreateRecurringRuleInput(
            ledgerID: env.ctx.ledgerID,
            title: "归档目标账户转账",
            kind: .transfer,
            frequency: .monthly,
            nextDueAt: utcMs(year: 2026, month: 4, day: 10),
            amountMinor: 10_000,
            accountID: env.debitCard.id,
            counterpartyAccountID: archivedTarget.id,
            actorID: env.ctx.userID
        )
    )
    _ = try env.accountRepo.setAccountArchived(id: archivedTarget.id, isArchived: true, actorID: env.ctx.userID)
    #expect(throws: RecurringRepositoryError.accountArchived(archivedTarget.id)) {
        try env.recurringRepo.postDueRule(id: transferRule.id, actorID: env.ctx.userID)
    }

    // Legacy pre-v4 monthly rule with anchor_day = NULL backfills 31 across Jan 31 -> Feb 28 -> Mar 31.
    let legacyRuleID = UUID()
    let jan31Ms = utcMs(year: 2026, month: 1, day: 31, hour: 10, minute: 0, second: 0)
    try env.db.writer.write { db in
        try db.execute(
            sql: """
            INSERT INTO recurring_rules (
                id, ledger_id, title, kind, frequency, interval_count, next_due_at, anchor_day,
                amount_minor, currency_code, account_id, category_id, auto_post, is_active,
                created_by, updated_by, created_at, updated_at, sync_version
            ) VALUES (?, ?, '旧版月末房租', 'expense', 'monthly', 1, ?, NULL, 400000, 'CNY', ?, ?, 0, 1, ?, ?, ?, ?, 0)
            """,
            arguments: [
                legacyRuleID.uuidString,
                env.ctx.ledgerID.uuidString,
                jan31Ms,
                env.debitCard.id.uuidString,
                env.housingCategory.id.uuidString,
                env.ctx.userID.uuidString,
                env.ctx.userID.uuidString,
                jan31Ms,
                jan31Ms
            ]
        )
    }

    let firstPost = try env.recurringRepo.postDueRule(id: legacyRuleID, actorID: env.ctx.userID)
    #expect(firstPost.updatedRule.anchorDay == 31)
    #expect(firstPost.updatedRule.nextDueAt == utcMs(year: 2026, month: 2, day: 28, hour: 10, minute: 0, second: 0))

    let secondPost = try env.recurringRepo.postDueRule(id: legacyRuleID, actorID: env.ctx.userID)
    #expect(secondPost.updatedRule.anchorDay == 31)
    #expect(secondPost.updatedRule.nextDueAt == utcMs(year: 2026, month: 3, day: 31, hour: 10, minute: 0, second: 0))

    let persisted = try #require(
        try env.recurringRepo.listRules(ledgerID: env.ctx.ledgerID).first { $0.id == legacyRuleID }
    )
    #expect(persisted.anchorDay == 31)
    let ruleOutbox = try fetchOutboxRows(db: env.db, entityType: "recurring_rule")
    let latestOutbox = try #require(ruleOutbox.last { $0.entityID == legacyRuleID.uuidString })
    #expect(try decodeRule(latestOutbox.payloadJSON).anchorDay == 31)
}

@Test("detectSubscriptionCandidates isolates currencies and ignores non-expense active rules")
func detectSubscriptionCandidatesIsolatesCurrenciesAndIgnoresNonExpenseRules() throws {
    let env = try makeRecurringTestEnv()
    let referenceDate = utcDate(year: 2026, month: 6, day: 1, hour: 12, minute: 0)

    let usdCard = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: env.ctx.ledgerID,
            name: "美元信用卡",
            type: .debitCard,
            currencyCode: "USD",
            initialBalanceMinor: 100_000,
            actorID: env.ctx.userID
        )
    )

    // Same merchant charged monthly in both CNY and USD must produce two separate candidates.
    for month in [4, 5] {
        _ = try env.txRepo.createExpense(CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debitCard.id,
            categoryID: env.housingCategory.id,
            amountMinor: 15_000,
            occurredAtMs: utcMs(year: 2026, month: month, day: 10),
            merchant: "Cloud Pro",
            actorID: env.ctx.userID
        ))
        _ = try env.txRepo.createExpense(CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: usdCard.id,
            categoryID: env.housingCategory.id,
            amountMinor: 2_000,
            occurredAtMs: utcMs(year: 2026, month: month, day: 10),
            merchant: "Cloud Pro",
            actorID: env.ctx.userID
        ))
    }

    // Expense merchant "房租" with active non-expense rules must still be detected.
    for month in [4, 5] {
        _ = try env.txRepo.createExpense(CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.debitCard.id,
            categoryID: env.housingCategory.id,
            amountMinor: 350_000,
            occurredAtMs: utcMs(year: 2026, month: month, day: 1),
            merchant: "房租",
            actorID: env.ctx.userID
        ))
    }
    _ = try env.recurringRepo.createRule(CreateRecurringRuleInput(
        ledgerID: env.ctx.ledgerID,
        title: "房租",
        kind: .income,
        frequency: .monthly,
        nextDueAt: utcMs(year: 2026, month: 6, day: 1),
        amountMinor: 350_000,
        accountID: env.debitCard.id,
        categoryID: env.salaryCategory.id,
        actorID: env.ctx.userID
    ))
    _ = try env.recurringRepo.createRule(CreateRecurringRuleInput(
        ledgerID: env.ctx.ledgerID,
        title: "房租",
        kind: .transfer,
        frequency: .monthly,
        nextDueAt: utcMs(year: 2026, month: 6, day: 1),
        amountMinor: 350_000,
        accountID: env.debitCard.id,
        counterpartyAccountID: env.savingsCard.id,
        actorID: env.ctx.userID
    ))
    _ = try env.recurringRepo.createRule(CreateRecurringRuleInput(
        ledgerID: env.ctx.ledgerID,
        title: "房租",
        kind: .salaryCredit,
        frequency: .monthly,
        nextDueAt: utcMs(year: 2026, month: 6, day: 1),
        amountMinor: 350_000,
        accountID: env.debitCard.id,
        categoryID: env.salaryCategory.id,
        actorID: env.ctx.userID
    ))

    let candidates = try env.recurringRepo.detectSubscriptionCandidates(
        ledgerID: env.ctx.ledgerID,
        referenceDate: referenceDate
    )
    let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })

    #expect(Set(byID.keys) == Set(["cloudpro|CNY", "cloudpro|USD", "房租|CNY"]))
    #expect(byID["cloudpro|CNY"]?.currencyCode == "CNY")
    #expect(byID["cloudpro|CNY"]?.medianAmountMinor == 15_000)
    #expect(byID["cloudpro|USD"]?.currencyCode == "USD")
    #expect(byID["cloudpro|USD"]?.medianAmountMinor == 2_000)
    #expect(byID["房租|CNY"]?.medianAmountMinor == 350_000)
}
