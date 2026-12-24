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
