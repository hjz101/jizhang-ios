import Foundation
import GRDB
import Testing
@testable import LedgerCore

private func makeShanghaiDate(
    year: Int,
    month: Int,
    day: Int,
    hour: Int = 0,
    minute: Int = 0,
    second: Int = 0
) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return calendar.date(
        from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
    )!
}

private func shanghaiMs(
    year: Int,
    month: Int,
    day: Int,
    hour: Int = 0,
    minute: Int = 0
) -> Int64 {
    Int64((makeShanghaiDate(year: year, month: month, day: day, hour: hour, minute: minute).timeIntervalSince1970 * 1000).rounded())
}

private struct InboxTestEnv {
    let db: DatabaseManager
    let ctx: BootstrapContext
    let accountRepo: AccountRepository
    let txRepo: TransactionRepository
    let inboxRepo: PendingInboxRepository
    let debitCard: Account
    let creditCard: Account
    let diningCategory: LedgerCore.Category
    let incomeCategory: LedgerCore.Category
}

private func makeInboxEnv() throws -> InboxTestEnv {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let accountRepo = AccountRepository(database: db)
    let txRepo = TransactionRepository(database: db)
    let ledgerRepo = LedgerRepository(database: db)
    let inboxRepo = PendingInboxRepository(database: db)

    let debitCard = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "建设银行储蓄卡",
            type: .debitCard,
            initialBalanceMinor: 500_000,
            actorID: ctx.userID
        )
    )
    let creditCard = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "建设银行信用卡",
            type: .creditCard,
            initialBalanceMinor: 0,
            actorID: ctx.userID
        )
    )
    let categories = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID)
    let diningCategory = try #require(categories.first { $0.direction == .expense && $0.name == "餐饮" })
    let incomeCategory = try #require(categories.first { $0.direction == .income && $0.name == "工资" })

    return InboxTestEnv(
        db: db,
        ctx: ctx,
        accountRepo: accountRepo,
        txRepo: txRepo,
        inboxRepo: inboxRepo,
        debitCard: debitCard,
        creditCard: creditCard,
        diningCategory: diningCategory,
        incomeCategory: incomeCategory
    )
}

@Test func ccbDebitSpendIgnoresBalance() throws {
    let receivedAt = makeShanghaiDate(year: 2026, month: 12, day: 24, hour: 12, minute: 20)
    let sms = "您尾号8842的储蓄卡账户12月24日12时15分消费支出人民币38.50元，商户：瑞幸咖啡，当前活期余额12,345.67元。[建设银行]"

    let draft = try #require(BankSMSParser.parse(sms, receivedAt: receivedAt))
    #expect(draft.source == .bankSMS)
    #expect(draft.kind == .expense)
    #expect(draft.amountMinor == 3_850)
    #expect(draft.cardLast4 == "8842")
    #expect(draft.merchant == "瑞幸咖啡")
    #expect(draft.accountHint == "建设银行储蓄卡")
    #expect(draft.confidence >= 85)
    #expect(draft.occurredAtMs == shanghaiMs(year: 2026, month: 12, day: 24, hour: 12, minute: 15))
    #expect(draft.rawText == sms)
}

@Test func ccbDebitPayrollIncomeIgnoresBalance() throws {
    let receivedAt = makeShanghaiDate(year: 2026, month: 12, day: 15, hour: 18, minute: 0)
    let sms = "您尾号8842的储蓄卡12月15日工资收入人民币16,700.00元，活期余额88,120.40元。[建设银行]"

    let draft = try #require(BankSMSParser.parse(sms, receivedAt: receivedAt))
    #expect(draft.source == .bankSMS)
    #expect(draft.kind == .income)
    #expect(draft.amountMinor == 1_670_000)
    #expect(draft.cardLast4 == "8842")
    #expect(draft.accountHint == "建设银行储蓄卡")
    #expect(draft.occurredAtMs == shanghaiMs(year: 2026, month: 12, day: 15))
}

@Test func ccbCreditCardSpendExtractsParentheticalMerchant() throws {
    let receivedAt = makeShanghaiDate(year: 2026, month: 12, day: 24, hour: 15, minute: 0)
    let sms = "您尾号6618的龙卡信用卡12月24日消费人民币1,288.00元（京东商城）。[建设银行]"

    let draft = try #require(BankSMSParser.parse(sms, receivedAt: receivedAt))
    #expect(draft.kind == .expense)
    #expect(draft.amountMinor == 128_800)
    #expect(draft.cardLast4 == "6618")
    #expect(draft.merchant == "京东商城")
    #expect(draft.accountHint == "建设银行信用卡")
    #expect(draft.confidence >= 85)
}

@Test func ccbCreditCardRefundClassifiesAsRefund() throws {
    let receivedAt = makeShanghaiDate(year: 2026, month: 12, day: 24, hour: 16, minute: 0)
    let sms = "您尾号6618的信用卡退货/退款入账人民币299.00元。[建设银行]"

    let draft = try #require(BankSMSParser.parse(sms, receivedAt: receivedAt))
    #expect(draft.kind == .refund)
    #expect(draft.amountMinor == 29_900)
    #expect(draft.cardLast4 == "6618")
    #expect(draft.accountHint == "建设银行信用卡")
}

@Test func smsDateRollsYearBackAcrossDecJanBoundary() throws {
    let receivedAt = makeShanghaiDate(year: 2027, month: 1, day: 1, hour: 0, minute: 5)
    let sms = "您尾号8842的储蓄卡12月31日23时55分消费支出人民币19.90元。[建设银行]"

    let draft = try #require(BankSMSParser.parse(sms, receivedAt: receivedAt))
    #expect(draft.occurredAtMs == shanghaiMs(year: 2026, month: 12, day: 31, hour: 23, minute: 55))
}

@Test func genericBankSMSFallbackAndRejection() throws {
    let receivedAt = makeShanghaiDate(year: 2026, month: 12, day: 24, hour: 10, minute: 35)

    let cmb = try #require(BankSMSParser.parse(
        "【招商银行】您账户8842于12月24日10:30消费人民币56.00元，商户：美团外卖，余额3,210.00元。",
        receivedAt: receivedAt
    ))
    #expect(cmb.kind == .expense)
    #expect(cmb.amountMinor == 5_600)
    #expect(cmb.cardLast4 == "8842")
    #expect(cmb.merchant == "美团外卖")
    #expect(cmb.confidence >= 70 && cmb.confidence < 85)

    let icbc = try #require(BankSMSParser.parse(
        "【工商银行】您尾号1234卡12月24日转入100.50元，可用余额2,000.00元。",
        receivedAt: receivedAt
    ))
    #expect(icbc.kind == .income)
    #expect(icbc.amountMinor == 10_050)
    #expect(icbc.cardLast4 == "1234")

    #expect(BankSMSParser.parse("【建设银行】验证码123456，您正在消费人民币100.00元，切勿告知他人。", receivedAt: receivedAt) == nil)
    #expect(BankSMSParser.parse("【建设银行】您尾号8842的储蓄卡当前活期余额12,345.67元。", receivedAt: receivedAt) == nil)
    #expect(BankSMSParser.parse("【建设银行】双12消费满100元立减20元，点击链接参与活动。", receivedAt: receivedAt) == nil)
    #expect(BankSMSParser.parse("【建设银行】您尾号6618信用卡账单已出，本期应还人民币1,234.56元。", receivedAt: receivedAt) == nil)
    #expect(BankSMSParser.parse("明天帮我买杯咖啡，大概消费35元。", receivedAt: receivedAt) == nil)
}

@Test func weChatPayScreenshotIgnoresOrderIDAndBalance() throws {
    let capturedAt = makeShanghaiDate(year: 2026, month: 12, day: 24, hour: 14, minute: 0)
    let lines = [
        "支付成功",
        "星巴克咖啡",
        "-¥42.00",
        "支付方式",
        "建设银行信用卡(6618)",
        "交易单号 4200002399123456",
        "商户单号 10000399990001",
        "可用余额 ¥5,000.00"
    ]

    let draft = try #require(PaymentScreenshotParser.parse(lines: lines, capturedAt: capturedAt))
    #expect(draft.source == .screenshotOCR)
    #expect(draft.kind == .expense)
    #expect(draft.amountMinor == 4_200)
    #expect(draft.merchant == "星巴克咖啡")
    #expect(draft.accountHint == "建设银行信用卡(6618)")
    #expect(draft.cardLast4 == "6618")
    #expect(draft.confidence >= 80)
    #expect(draft.occurredAtMs == Int64((capturedAt.timeIntervalSince1970 * 1000).rounded()))
}

@Test func alipayScreenshotIgnoresDiscountAndBillID() throws {
    let capturedAt = makeShanghaiDate(year: 2026, month: 12, day: 24, hour: 14, minute: 30)
    let lines = [
        "付款成功",
        "盒马鲜生",
        "128.60",
        "优惠 -10.00",
        "付款方式 余额宝",
        "账单号 202612240001"
    ]

    let draft = try #require(PaymentScreenshotParser.parse(lines: lines, capturedAt: capturedAt))
    #expect(draft.source == .screenshotOCR)
    #expect(draft.kind == .expense)
    #expect(draft.amountMinor == 12_860)
    #expect(draft.merchant == "盒马鲜生")
    #expect(draft.accountHint == "余额宝")
    #expect(draft.cardLast4 == nil)
    #expect(draft.confidence >= 80)
}

@Test func screenshotRefundAndAmbiguousInput() throws {
    let refundLines = [
        "退款成功",
        "京东商城",
        "+¥299.00",
        "退款去向 建设银行信用卡（6618）",
        "订单号 2026122499887766"
    ]
    let refundDraft = try #require(PaymentScreenshotParser.parse(lines: refundLines))
    #expect(refundDraft.kind == .refund)
    #expect(refundDraft.amountMinor == 29_900)
    #expect(refundDraft.cardLast4 == "6618")

    #expect(PaymentScreenshotParser.parse(lines: ["今天天气真不错", "123456789012"]) == nil)
    #expect(PaymentScreenshotParser.parse(lines: ["可用余额 ¥5,000.00", "交易单号 4200002399123456"]) == nil)

    if let ambiguous = PaymentScreenshotParser.parse(lines: ["随便拍的纸条", "12.50"]) {
        #expect(ambiguous.confidence < 60)
    }
}

@Test func pendingInboxLifecycleStaysLocalAndConfirmsAtomically() throws {
    let env = try makeInboxEnv()
    let nowMs = shanghaiMs(year: 2026, month: 12, day: 24, hour: 12, minute: 15)

    let outboxBefore = try env.db.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
    }

    let draft = ParsedAutomationDraft(
        source: .bankSMS,
        kind: .expense,
        amountMinor: 3_850,
        occurredAtMs: nowMs,
        merchant: "瑞幸咖啡",
        accountHint: "建设银行储蓄卡",
        cardLast4: "8842",
        confidence: 92,
        rawText: "raw sms"
    )
    let item = try env.inboxRepo.enqueue(
        ledgerID: env.ctx.ledgerID,
        draft: draft,
        matchedAccountID: env.debitCard.id,
        matchedCategoryID: env.diningCategory.id
    )
    #expect(item.status == .pending)
    #expect(try env.inboxRepo.pendingCount(ledgerID: env.ctx.ledgerID) == 1)
    #expect(try env.inboxRepo.listPending(ledgerID: env.ctx.ledgerID).map(\.id) == [item.id])

    let outboxAfterEnqueue = try env.db.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
    }
    #expect(outboxAfterEnqueue == outboxBefore)

    // Validation failure (income category on expense draft) must roll back cleanly.
    #expect(throws: TransactionValidationError.self) {
        try env.inboxRepo.confirmItem(
            id: item.id,
            accountID: env.debitCard.id,
            categoryID: env.incomeCategory.id,
            actorID: env.ctx.userID
        )
    }
    #expect(try env.inboxRepo.pendingCount(ledgerID: env.ctx.ledgerID) == 1)

    let confirmed = try env.inboxRepo.confirmItem(
        id: item.id,
        accountID: env.debitCard.id,
        categoryID: env.diningCategory.id,
        amountMinor: 3_900,
        merchant: "瑞幸咖啡(国贸)",
        note: "拿铁",
        occurredAtMs: nowMs + 1_000,
        actorID: env.ctx.userID
    )
    #expect(confirmed.transaction.kind == .expense)
    #expect(confirmed.transaction.amountMinor == 3_900)
    #expect(confirmed.transaction.merchant == "瑞幸咖啡(国贸)")
    #expect(try env.inboxRepo.pendingCount(ledgerID: env.ctx.ledgerID) == 0)

    let storedConfirmed = try env.db.reader.read { db in
        try PendingInboxItem.fetchOne(db, key: item.id.uuidString)
    }
    #expect(storedConfirmed?.status == .confirmed)
    #expect(storedConfirmed?.confirmedTransactionID == confirmed.transaction.id)

    let outboxAfterConfirm = try env.db.reader.read { db in
        try String.fetchAll(db, sql: "SELECT entity_type FROM sync_outbox WHERE created_at >= ?", arguments: [0])
    }
    #expect(outboxAfterConfirm.count == outboxBefore + 1)
    #expect(outboxAfterConfirm.filter { $0 == "transaction" }.count == 1)
    #expect(!outboxAfterConfirm.contains("pending_inbox_item"))
    #expect(!outboxAfterConfirm.contains("pending_inbox_items"))

    // Dismiss flow emits zero outbox rows and blocks later confirmation.
    let dismissDraft = ParsedAutomationDraft(
        source: .screenshotOCR,
        kind: .expense,
        amountMinor: 4_200,
        occurredAtMs: nowMs,
        merchant: "星巴克",
        confidence: 88,
        rawText: "ocr lines"
    )
    let toDismiss = try env.inboxRepo.enqueue(ledgerID: env.ctx.ledgerID, draft: dismissDraft)
    try env.inboxRepo.dismissItem(id: toDismiss.id)
    #expect(try env.inboxRepo.pendingCount(ledgerID: env.ctx.ledgerID) == 0)

    let storedDismissed = try env.db.reader.read { db in
        try PendingInboxItem.fetchOne(db, key: toDismiss.id.uuidString)
    }
    #expect(storedDismissed?.status == .dismissed)

    #expect(throws: PendingInboxRepositoryError.self) {
        try env.inboxRepo.confirmItem(
            id: toDismiss.id,
            accountID: env.debitCard.id,
            categoryID: env.diningCategory.id,
            actorID: env.ctx.userID
        )
    }

    let outboxAfterDismiss = try env.db.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
    }
    #expect(outboxAfterDismiss == outboxAfterConfirm.count)
}

@Test func pendingInboxHandlesRefundTransferAndValidation() throws {
    let env = try makeInboxEnv()
    let nowMs = shanghaiMs(year: 2026, month: 12, day: 24, hour: 16, minute: 0)

    let badDraft = ParsedAutomationDraft(
        source: .bankSMS,
        kind: .expense,
        amountMinor: 0,
        occurredAtMs: nowMs,
        confidence: 90,
        rawText: "zero"
    )
    #expect(throws: PendingInboxRepositoryError.invalidAmount) {
        try env.inboxRepo.enqueue(ledgerID: env.ctx.ledgerID, draft: badDraft)
    }

    let parentExpense = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: env.ctx.ledgerID,
            accountID: env.creditCard.id,
            categoryID: env.diningCategory.id,
            amountMinor: 50_000,
            occurredAtMs: nowMs - 10_000,
            merchant: "京东商城",
            actorID: env.ctx.userID
        )
    )

    let refundDraft = ParsedAutomationDraft(
        source: .bankSMS,
        kind: .refund,
        amountMinor: 29_900,
        occurredAtMs: nowMs,
        merchant: "京东商城",
        confidence: 90,
        rawText: "refund sms"
    )
    let refundItem = try env.inboxRepo.enqueue(
        ledgerID: env.ctx.ledgerID,
        draft: refundDraft,
        matchedAccountID: env.creditCard.id
    )

    #expect(throws: PendingInboxRepositoryError.missingRefundParent) {
        try env.inboxRepo.confirmItem(
            id: refundItem.id,
            accountID: env.creditCard.id,
            categoryID: nil,
            actorID: env.ctx.userID
        )
    }

    let confirmedRefund = try env.inboxRepo.confirmItem(
        id: refundItem.id,
        accountID: env.creditCard.id,
        categoryID: nil,
        refundParentID: parentExpense.transaction.id,
        actorID: env.ctx.userID
    )
    #expect(confirmedRefund.transaction.kind == .refund)
    #expect(confirmedRefund.transaction.parentTransactionID == parentExpense.transaction.id)

    let overrideItem = try env.inboxRepo.enqueue(
        ledgerID: env.ctx.ledgerID,
        draft: refundDraft,
        matchedAccountID: env.debitCard.id
    )
    let overridden = try env.inboxRepo.confirmItem(
        id: overrideItem.id,
        accountID: env.debitCard.id,
        categoryID: env.incomeCategory.id,
        overrideKind: .income,
        actorID: env.ctx.userID
    )
    #expect(overridden.transaction.kind == .income)

    let transferDraft = ParsedAutomationDraft(
        source: .bankSMS,
        kind: .transfer,
        amountMinor: 10_000,
        occurredAtMs: nowMs,
        confidence: 80,
        rawText: "transfer"
    )
    let transferItem = try env.inboxRepo.enqueue(ledgerID: env.ctx.ledgerID, draft: transferDraft)
    #expect(throws: PendingInboxRepositoryError.missingCounterpartyAccount) {
        try env.inboxRepo.confirmItem(
            id: transferItem.id,
            accountID: env.debitCard.id,
            categoryID: nil,
            actorID: env.ctx.userID
        )
    }
    let confirmedTransfer = try env.inboxRepo.confirmItem(
        id: transferItem.id,
        accountID: env.debitCard.id,
        categoryID: nil,
        counterpartyAccountID: env.creditCard.id,
        actorID: env.ctx.userID
    )
    #expect(confirmedTransfer.transaction.kind == .transfer)
    #expect(confirmedTransfer.transaction.counterpartyAccountID == env.creditCard.id)
}

@Test func screenshotSplitLineAccountHintPaidLabelPriorityAndRejectsSubCent() throws {
    let splitMethodLines = [
        "付款成功",
        "盒马鲜生",
        "¥138.60",
        "优惠 -10.00",
        "实付款 ¥128.60",
        "付款方式",
        "余额宝",
        "账单号 202612240001"
    ]
    let draft = try #require(PaymentScreenshotParser.parse(lines: splitMethodLines))
    #expect(draft.amountMinor == 12_860)
    #expect(draft.merchant == "盒马鲜生")
    #expect(draft.accountHint == "余额宝")

    let actualAmountLines = [
        "支付成功",
        "美团外卖",
        "-¥50.00",
        "实付金额 ¥42.50",
        "支付方式",
        "零钱余额"
    ]
    let actualDraft = try #require(PaymentScreenshotParser.parse(lines: actualAmountLines))
    #expect(actualDraft.amountMinor == 4_250)
    #expect(actualDraft.accountHint == "零钱余额")

    let balanceTrapMethodLines = [
        "支付成功",
        "星巴克",
        "-¥35.00",
        "支付方式",
        "可用余额 ¥5,000.00"
    ]
    let trapDraft = try #require(PaymentScreenshotParser.parse(lines: balanceTrapMethodLines))
    #expect(trapDraft.accountHint == nil)

    #expect(PaymentScreenshotParser.parse(lines: ["支付成功", "实付 ¥12.345"]) == nil)
    #expect(PaymentScreenshotParser.parse(lines: ["单价 ¥10.999/kg"]) == nil)
}

@Test func confirmRefundRejectsCrossLedgerParentAndRollsBack() throws {
    let env = try makeInboxEnv()
    let ledgerRepo = LedgerRepository(database: env.db)
    let otherLedger = try ledgerRepo.createLedger(
        name: "其他账本",
        kind: .personal,
        ownerID: env.ctx.userID
    )
    let otherAccount = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: otherLedger.id,
            name: "其他信用卡",
            type: .creditCard,
            initialBalanceMinor: 0,
            actorID: env.ctx.userID
        )
    )
    let nowMs = shanghaiMs(year: 2026, month: 12, day: 24, hour: 16, minute: 0)
    let otherParent = try env.txRepo.createExpense(
        CreateExpenseInput(
            ledgerID: otherLedger.id,
            accountID: otherAccount.id,
            categoryID: nil,
            amountMinor: 50_000,
            occurredAtMs: nowMs - 5_000,
            merchant: "京东商城",
            actorID: env.ctx.userID
        )
    )
    let refundItem = try env.inboxRepo.enqueue(
        ledgerID: env.ctx.ledgerID,
        draft: ParsedAutomationDraft(
            source: .bankSMS,
            kind: .refund,
            amountMinor: 20_000,
            occurredAtMs: nowMs,
            merchant: "京东商城",
            confidence: 90,
            rawText: "cross ledger refund"
        ),
        matchedAccountID: env.creditCard.id
    )

    #expect(throws: PendingInboxRepositoryError.crossLedgerReference(
        expectedLedgerID: env.ctx.ledgerID,
        entityID: otherParent.transaction.id
    )) {
        try env.inboxRepo.confirmItem(
            id: refundItem.id,
            accountID: env.creditCard.id,
            categoryID: nil,
            refundParentID: otherParent.transaction.id,
            actorID: env.ctx.userID
        )
    }
    #expect(try env.inboxRepo.pendingCount(ledgerID: env.ctx.ledgerID) == 1)
}

@Test func confirmItemClearsMerchantAndNoteOnExplicitEmptyStringAndPreservesOnNil() throws {
    let env = try makeInboxEnv()
    let nowMs = shanghaiMs(year: 2026, month: 12, day: 24, hour: 17, minute: 0)

    let itemToClear = try env.inboxRepo.enqueue(
        ledgerID: env.ctx.ledgerID,
        draft: ParsedAutomationDraft(
            source: .shortcut,
            kind: .expense,
            amountMinor: 2_500,
            occurredAtMs: nowMs,
            merchant: "原始商户",
            note: "原始备注",
            confidence: 90,
            rawText: "clear test"
        ),
        matchedAccountID: env.creditCard.id
    )
    let cleared = try env.inboxRepo.confirmItem(
        id: itemToClear.id,
        accountID: env.creditCard.id,
        categoryID: nil,
        merchant: "",
        note: "   ",
        actorID: env.ctx.userID
    )
    #expect(cleared.transaction.merchant == nil)
    #expect(cleared.transaction.note == nil)

    let itemToPreserve = try env.inboxRepo.enqueue(
        ledgerID: env.ctx.ledgerID,
        draft: ParsedAutomationDraft(
            source: .shortcut,
            kind: .expense,
            amountMinor: 3_000,
            occurredAtMs: nowMs + 1_000,
            merchant: "保留商户",
            note: "保留备注",
            confidence: 90,
            rawText: "preserve test"
        ),
        matchedAccountID: env.creditCard.id
    )
    let preserved = try env.inboxRepo.confirmItem(
        id: itemToPreserve.id,
        accountID: env.creditCard.id,
        categoryID: nil,
        merchant: nil,
        note: nil,
        actorID: env.ctx.userID
    )
    #expect(preserved.transaction.merchant == "保留商户")
    #expect(preserved.transaction.note == "保留备注")
}

