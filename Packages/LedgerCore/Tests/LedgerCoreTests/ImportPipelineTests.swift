import Foundation
import GRDB
import Testing
@testable import LedgerCore

private struct ImportTestEnv {
    let db: DatabaseManager
    let ctx: BootstrapContext
    let ledgerRepo: LedgerRepository
    let accountRepo: AccountRepository
    let txRepo: TransactionRepository
    let ruleRepo: MerchantRuleRepository
    let pipeline: ImportPipeline
    let debitCard: Account
    let wechatWallet: Account
    let alipayWallet: Account
    let yuebao: Account
    let creditCard: Account
    let diningCategory: LedgerCore.Category
    let shoppingCategory: LedgerCore.Category
    let incomeOtherCategory: LedgerCore.Category
}

private func makeImportEnv() throws -> ImportTestEnv {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let ledgerRepo = LedgerRepository(database: db)
    let accountRepo = AccountRepository(database: db)
    let txRepo = TransactionRepository(database: db)
    let ruleRepo = MerchantRuleRepository(database: db)
    let pipeline = ImportPipeline(database: db)

    let debitCard = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "招商储蓄卡",
            type: .debitCard,
            initialBalanceMinor: 1_000_000,
            actorID: ctx.userID
        )
    )
    let wechatWallet = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "微信零钱",
            type: .digitalWallet,
            initialBalanceMinor: 50_000,
            actorID: ctx.userID
        )
    )
    let alipayWallet = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "支付宝余额",
            type: .digitalWallet,
            initialBalanceMinor: 80_000,
            actorID: ctx.userID
        )
    )
    let yuebao = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "余额宝",
            type: .digitalWallet,
            initialBalanceMinor: 200_000,
            actorID: ctx.userID
        )
    )
    let creditCard = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "建行信用卡",
            type: .creditCard,
            initialBalanceMinor: -100_000,
            actorID: ctx.userID
        )
    )

    let expenseCats = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .expense)
    let incomeCats = try ledgerRepo.listCategories(ledgerID: ctx.ledgerID, direction: .income)
    let dining = try #require(expenseCats.first { $0.name == "餐饮" })
    let shopping = try #require(expenseCats.first { $0.name == "购物" })
    let incomeOther = try #require(incomeCats.first { $0.name == "其他" })

    return ImportTestEnv(
        db: db,
        ctx: ctx,
        ledgerRepo: ledgerRepo,
        accountRepo: accountRepo,
        txRepo: txRepo,
        ruleRepo: ruleRepo,
        pipeline: pipeline,
        debitCard: debitCard,
        wechatWallet: wechatWallet,
        alipayWallet: alipayWallet,
        yuebao: yuebao,
        creditCard: creditCard,
        diningCategory: dining,
        shoppingCategory: shopping,
        incomeOtherCategory: incomeOther
    )
}

private func baseMs() -> Int64 {
    // 2026-12-01 12:00:00 +08:00
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 12, minute: 0, second: 0))!
    return Int64((date.timeIntervalSince1970 * 1000).rounded())
}

private func balanceMap(in db: DatabaseManager, ledgerID: UUID) throws -> [UUID: Int64] {
    let snapshots = try AccountRepository(database: db).listAccountBalances(ledgerID: ledgerID)
    return Dictionary(uniqueKeysWithValues: snapshots.map { ($0.account.id, $0.balanceMinor) })
}

@Suite("ImportPipeline & MerchantRuleRepository")
struct ImportPipelineTests {
    @Test("Exact dedup imports N rows once, 0 on re-import, and deduplicates duplicates inside one file")
    func exactDedupIdempotent() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        let records = [
            RawBillRecord(
                externalTxID: "WX-001",
                occurredAtMs: t0,
                direction: .expense,
                amountMinor: 3_250,
                counterparty: "瑞幸咖啡",
                itemDescription: "生椰拿铁",
                paymentMethod: "微信零钱",
                rawLineSummary: "r1"
            ),
            RawBillRecord(
                externalTxID: "WX-002",
                occurredAtMs: t0 + 60_000,
                direction: .income,
                amountMinor: 10_000,
                counterparty: "朋友转账",
                itemDescription: "红包",
                paymentMethod: "微信零钱",
                rawLineSummary: "r2"
            ),
            // Same externalTxID repeated inside the same batch
            RawBillRecord(
                externalTxID: "WX-001",
                occurredAtMs: t0,
                direction: .expense,
                amountMinor: 3_250,
                counterparty: "瑞幸咖啡",
                itemDescription: "生椰拿铁",
                paymentMethod: "微信零钱",
                rawLineSummary: "r1-dup"
            )
        ]
        let parseResult = BillParseResult(
            source: .wechat,
            records: records,
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0 + 60_000
        )

        let firstPreview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.wechatWallet.id
        )
        #expect(firstPreview.exactDuplicateCount == 1)
        #expect(firstPreview.rows[0].duplicateStatus == .unique)
        #expect(firstPreview.rows[0].shouldImport == true)
        #expect(firstPreview.rows[2].duplicateStatus == .exactDuplicate)
        #expect(firstPreview.rows[2].shouldImport == false)

        let firstCommit = try env.pipeline.commitImport(
            ledgerID: env.ctx.ledgerID,
            preview: firstPreview,
            decisions: [],
            actorID: env.ctx.userID
        )
        #expect(firstCommit.importedCount == 2)
        #expect(firstCommit.skippedCount == 1)
        #expect(firstCommit.batch.status == "completed")
        #expect(firstCommit.batch.skippedDuplicateCount == 1)

        // Second import: even if user forces shouldImport = true on an exact duplicate, commit must not crash on UNIQUE index.
        let secondPreview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.wechatWallet.id
        )
        #expect(secondPreview.exactDuplicateCount == 3)
        #expect(secondPreview.rows.allSatisfy { !$0.shouldImport })

        let forcedOverride = secondPreview.rows.map {
            ImportRowDecision(
                rowID: $0.id,
                shouldImport: true,
                action: $0.suggestedAction,
                accountID: env.wechatWallet.id
            )
        }
        let secondCommit = try env.pipeline.commitImport(
            ledgerID: env.ctx.ledgerID,
            preview: secondPreview,
            decisions: forcedOverride,
            actorID: env.ctx.userID
        )
        #expect(secondCommit.importedCount == 0)
        #expect(secondCommit.skippedCount == 3)

        let batches = try env.pipeline.listBatches(ledgerID: env.ctx.ledgerID)
        #expect(batches.count == 2)
    }

    @Test("Fuzzy 5-minute dedup flags same amount and direction within 5 minutes and allows user override")
    func fuzzyDedupWindowAndOverride() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        _ = try env.txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.wechatWallet.id,
                categoryID: env.diningCategory.id,
                amountMinor: 3_250,
                occurredAtMs: t0,
                merchant: "咖啡",
                actorID: env.ctx.userID
            )
        )

        let parseResult = BillParseResult(
            source: .wechat,
            records: [
                // +3 min, same amount & direction -> suspectedDuplicate
                RawBillRecord(
                    externalTxID: "WX-FUZZY-1",
                    occurredAtMs: t0 + 180_000,
                    direction: .expense,
                    amountMinor: 3_250,
                    counterparty: "瑞幸咖啡(中关村店)",
                    itemDescription: "拿铁",
                    rawLineSummary: "f1"
                ),
                // +6 min -> unique
                RawBillRecord(
                    externalTxID: "WX-FUZZY-2",
                    occurredAtMs: t0 + 360_000,
                    direction: .expense,
                    amountMinor: 3_250,
                    counterparty: "瑞幸咖啡(中关村店)",
                    itemDescription: "拿铁2",
                    rawLineSummary: "f2"
                ),
                // +2 min, opposite direction -> unique
                RawBillRecord(
                    externalTxID: "WX-FUZZY-3",
                    occurredAtMs: t0 + 120_000,
                    direction: .income,
                    amountMinor: 3_250,
                    counterparty: "转账",
                    itemDescription: "收款",
                    rawLineSummary: "f3"
                ),
                // Zero amount -> skipped
                RawBillRecord(
                    externalTxID: "WX-ZERO",
                    occurredAtMs: t0 + 120_000,
                    direction: .expense,
                    amountMinor: 0,
                    counterparty: "测试零元",
                    itemDescription: "",
                    rawLineSummary: "z1"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0 + 360_000
        )

        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.wechatWallet.id
        )
        #expect(preview.suspectedDuplicateCount == 1)
        #expect(preview.rows[0].duplicateStatus == .suspectedDuplicate)
        #expect(preview.rows[0].shouldImport == false)
        #expect(preview.rows[1].duplicateStatus == .unique)
        #expect(preview.rows[1].shouldImport == true)
        #expect(preview.rows[2].duplicateStatus == .unique)
        #expect(preview.rows[2].shouldImport == true)
        #expect(preview.rows[3].suggestedAction == .skip)
        #expect(preview.rows[3].shouldImport == false)

        // Override suspectedDuplicate to import it anyway
        let decisions = [
            ImportRowDecision(
                rowID: preview.rows[0].id,
                shouldImport: true,
                action: .expense,
                accountID: env.wechatWallet.id,
                categoryID: env.diningCategory.id
            )
        ]
        let result = try env.pipeline.commitImport(
            ledgerID: env.ctx.ledgerID,
            preview: preview,
            decisions: decisions,
            actorID: env.ctx.userID
        )
        #expect(result.importedCount == 3)
        #expect(result.skippedCount == 1)
    }

    @Test("Internal transfer keywords suggest transfer and auto-match non-receivable distinct accounts")
    func internalTransferDetectionAndMatching() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        let parseResult = BillParseResult(
            source: .alipay,
            records: [
                RawBillRecord(
                    externalTxID: "T-1",
                    occurredAtMs: t0,
                    direction: .neutral,
                    amountMinor: 50_000,
                    counterparty: "招商储蓄卡",
                    itemDescription: "零钱提现",
                    paymentMethod: "微信零钱",
                    rawLineSummary: "t1"
                ),
                RawBillRecord(
                    externalTxID: "T-2",
                    occurredAtMs: t0 + 10_000,
                    direction: .neutral,
                    amountMinor: 30_000,
                    counterparty: "余额宝",
                    itemDescription: "余额宝转入",
                    paymentMethod: "支付宝余额",
                    rawLineSummary: "t2"
                ),
                RawBillRecord(
                    externalTxID: "T-3",
                    occurredAtMs: t0 + 20_000,
                    direction: .neutral,
                    amountMinor: 20_000,
                    counterparty: "零钱通",
                    itemDescription: "零钱通转入",
                    paymentMethod: "微信零钱",
                    rawLineSummary: "t3"
                ),
                RawBillRecord(
                    externalTxID: "T-4",
                    occurredAtMs: t0 + 30_000,
                    direction: .expense,
                    amountMinor: 40_000,
                    counterparty: "建行信用卡",
                    itemDescription: "信用卡还款",
                    paymentMethod: "招商储蓄卡",
                    rawLineSummary: "t4"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0 + 30_000
        )

        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.debitCard.id
        )
        for row in preview.rows {
            #expect(row.suggestedAction == .transfer)
            #expect(row.suggestedAccountID != env.ctx.receivableAccountID)
            #expect(row.suggestedCounterpartyAccountID != env.ctx.receivableAccountID)
            if let from = row.suggestedAccountID, let to = row.suggestedCounterpartyAccountID {
                #expect(from != to)
            }
        }

        // 零钱提现: 微信零钱 -> 招商储蓄卡
        #expect(preview.rows[0].suggestedAccountID == env.wechatWallet.id)
        #expect(preview.rows[0].suggestedCounterpartyAccountID == env.debitCard.id)
        // 余额宝转入: 支付宝余额 -> 余额宝
        #expect(preview.rows[1].suggestedAccountID == env.alipayWallet.id)
        #expect(preview.rows[1].suggestedCounterpartyAccountID == env.yuebao.id)
        // 信用卡还款: 招商储蓄卡 -> 建行信用卡
        #expect(preview.rows[3].suggestedAccountID == env.debitCard.id)
        #expect(preview.rows[3].suggestedCounterpartyAccountID == env.creditCard.id)
    }

    @Test("Transfer without matching counterparty leaves suggestedCounterpartyAccountID nil when only one account exists")
    func transferSingleAccountFallback() throws {
        let db = try DatabaseManager.inMemory()
        let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let onlyAccount = try AccountRepository(database: db).createAccount(
            CreateAccountInput(
                ledgerID: ctx.ledgerID,
                name: "现金",
                type: .cash,
                initialBalanceMinor: 10_000,
                actorID: ctx.userID
            )
        )
        let pipeline = ImportPipeline(database: db)
        let t0 = baseMs()
        let parseResult = BillParseResult(
            source: .wechat,
            records: [
                RawBillRecord(
                    externalTxID: "T-SINGLE",
                    occurredAtMs: t0,
                    direction: .neutral,
                    amountMinor: 5_000,
                    counterparty: "招商银行",
                    itemDescription: "零钱提现",
                    rawLineSummary: "ts"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0
        )

        let preview = try pipeline.preparePreview(
            ledgerID: ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: onlyAccount.id
        )
        #expect(preview.rows[0].suggestedAction == .transfer)
        #expect(preview.rows[0].suggestedAccountID == onlyAccount.id)
        #expect(preview.rows[0].suggestedCounterpartyAccountID == nil)
    }

    @Test("Refund recommendation ranks exact merchant over substring over closest timestamp and offsets reimbursable parent")
    func refundRecommendationAndCommit() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        let dayMs: Int64 = 86_400_000

        let olderSubstring = try env.txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.alipayWallet.id,
                categoryID: env.shoppingCategory.id,
                amountMinor: 20_000,
                occurredAtMs: t0 - 2 * dayMs,
                merchant: "淘宝旗舰店",
                actorID: env.ctx.userID
            )
        ).transaction
        let exactMerchant = try env.txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.alipayWallet.id,
                categoryID: env.shoppingCategory.id,
                amountMinor: 15_000,
                reimbursableMinor: 15_000,
                occurredAtMs: t0 - 5 * dayMs,
                merchant: "淘宝",
                actorID: env.ctx.userID
            )
        ).transaction
        // Too old (61 days ago) — must not be recommended
        _ = try env.txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.alipayWallet.id,
                categoryID: env.shoppingCategory.id,
                amountMinor: 30_000,
                occurredAtMs: t0 - 61 * dayMs,
                merchant: "京东",
                actorID: env.ctx.userID
            )
        )

        let parseResult = BillParseResult(
            source: .alipay,
            records: [
                RawBillRecord(
                    externalTxID: "REF-1",
                    occurredAtMs: t0,
                    direction: .income,
                    amountMinor: 15_000,
                    counterparty: "淘宝",
                    itemDescription: "退款-衣物",
                    rawStatus: "退款成功",
                    isRefundHint: true,
                    rawLineSummary: "ref1"
                ),
                // Unmatched refund (京东 expense is 61 days old)
                RawBillRecord(
                    externalTxID: "REF-2",
                    occurredAtMs: t0,
                    direction: .income,
                    amountMinor: 30_000,
                    counterparty: "京东",
                    itemDescription: "退货退款",
                    rawStatus: "退款成功",
                    isRefundHint: true,
                    rawLineSummary: "ref2"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0
        )

        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.alipayWallet.id
        )
        #expect(preview.rows[0].suggestedAction == .refund)
        #expect(preview.rows[0].suggestedRefundParentID == exactMerchant.id)
        #expect(preview.rows[0].suggestedRefundParentID != olderSubstring.id)
        #expect(preview.rows[0].suggestedCategoryID == env.shoppingCategory.id)

        // REF-2 has no eligible parent in last 60 days -> falls back cleanly to .income
        #expect(preview.rows[1].suggestedRefundParentID == nil)
        #expect(preview.rows[1].suggestedAction == .income)

        let commit = try env.pipeline.commitImport(
            ledgerID: env.ctx.ledgerID,
            preview: preview,
            decisions: [],
            actorID: env.ctx.userID
        )
        #expect(commit.importedCount == 2)

        let detail = try #require(
            env.txRepo.fetchLedgerTransactions(ledgerID: env.ctx.ledgerID, fromMs: nil, toMs: nil)
                .first { $0.id == exactMerchant.id }
        )
        #expect(detail.refunds.count == 1)
        #expect(detail.refunds[0].refundReimbursableOffsetMinor == 15_000)
        #expect(detail.transaction.reimbursementStatus == .settled)
        #expect(detail.pendingReimbursableMinor == 0)
    }

    @Test("Merchant rules learn on override, respect exact > regex > contains priority, and never emit sync_outbox rows")
    func merchantRuleLearningPriorityAndPrivacy() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()

        // Seed contains, regex, and exact rules for priority verification
        let containsRule = try env.ruleRepo.upsertRule(
            ledgerID: env.ctx.ledgerID,
            pattern: "咖啡",
            matchType: .contains,
            targetCategoryID: env.shoppingCategory.id,
            manualWeight: 10
        )
        _ = try env.ruleRepo.upsertRule(
            ledgerID: env.ctx.ledgerID,
            pattern: "^星巴克.*",
            matchType: .regex,
            targetCategoryID: env.diningCategory.id,
            manualWeight: 2
        )
        _ = try env.ruleRepo.upsertRule(
            ledgerID: env.ctx.ledgerID,
            pattern: "星巴克",
            matchType: .exact,
            targetCategoryID: env.shoppingCategory.id,
            manualWeight: 1
        )

        // exact beats regex beats contains regardless of manualWeight
        let exactHit = try env.ruleRepo.match(ledgerID: env.ctx.ledgerID, merchant: "星巴克", itemDescription: "")
        #expect(exactHit?.categoryID == env.shoppingCategory.id)
        let regexHit = try env.ruleRepo.match(ledgerID: env.ctx.ledgerID, merchant: "星巴克咖啡", itemDescription: "")
        #expect(regexHit?.categoryID == env.diningCategory.id)
        let containsHit = try env.ruleRepo.match(ledgerID: env.ctx.ledgerID, merchant: "蓝瓶咖啡", itemDescription: "")
        #expect(containsHit?.categoryID == env.shoppingCategory.id)

        // Invalid regex is rejected by upsertRule
        #expect(throws: MerchantRuleRepositoryError.invalidPattern) {
            _ = try env.ruleRepo.upsertRule(
                ledgerID: env.ctx.ledgerID,
                pattern: "[unclosed",
                matchType: .regex,
                targetCategoryID: env.diningCategory.id
            )
        }

        // Override "瑞幸咖啡" -> 餐饮 during commit persists learned rule
        let firstBatch = BillParseResult(
            source: .wechat,
            records: [
                RawBillRecord(
                    externalTxID: "RULE-1",
                    occurredAtMs: t0,
                    direction: .expense,
                    amountMinor: 2_900,
                    counterparty: "瑞幸咖啡",
                    itemDescription: "美式",
                    rawLineSummary: "rule1"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0
        )
        let preview1 = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: firstBatch,
            defaultAccountID: env.wechatWallet.id
        )
        // Before learning, "咖啡" contains rule suggested shoppingCategory
        #expect(preview1.rows[0].suggestedCategoryID == env.shoppingCategory.id)

        let decisions1 = [
            ImportRowDecision(
                rowID: preview1.rows[0].id,
                shouldImport: true,
                action: .expense,
                accountID: env.wechatWallet.id,
                categoryID: env.diningCategory.id
            )
        ]
        _ = try env.pipeline.commitImport(
            ledgerID: env.ctx.ledgerID,
            preview: preview1,
            decisions: decisions1,
            actorID: env.ctx.userID
        )

        // Learned rule for clean name "瑞幸咖啡" uses .exact, beating broad .contains "咖啡" even with weight 10.
        let rulesAfterLearn = try env.ruleRepo.listRules(ledgerID: env.ctx.ledgerID)
        #expect(rulesAfterLearn.contains {
            $0.pattern == "瑞幸咖啡"
                && $0.matchType == .exact
                && $0.targetCategoryID == env.diningCategory.id
                && $0.manualWeight == 1
        })

        let secondBatch = BillParseResult(
            source: .wechat,
            records: [
                RawBillRecord(
                    externalTxID: "RULE-2",
                    occurredAtMs: t0 + 60_000,
                    direction: .expense,
                    amountMinor: 1_900,
                    counterparty: "瑞幸咖啡",
                    itemDescription: "拿铁",
                    rawLineSummary: "rule2"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0 + 60_000,
            periodEndMs: t0 + 60_000
        )
        let preview2 = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: secondBatch,
            defaultAccountID: env.wechatWallet.id
        )
        #expect(preview2.rows[0].suggestedCategoryID == env.diningCategory.id)

        // Accepting the matched rule increments hit_count on commit.
        _ = try env.pipeline.commitImport(
            ledgerID: env.ctx.ledgerID,
            preview: preview2,
            decisions: [],
            actorID: env.ctx.userID
        )
        let hitRule = try #require(
            env.ruleRepo.listRules(ledgerID: env.ctx.ledgerID).first { $0.pattern == "瑞幸咖啡" }
        )
        #expect(hitRule.hitCount == 1)

        // Soft-deleting a rule prevents it from matching afterward.
        try env.ruleRepo.softDeleteRule(id: containsRule.id)
        #expect(try env.ruleRepo.match(ledgerID: env.ctx.ledgerID, merchant: "蓝瓶咖啡", itemDescription: "") == nil)

        // Overriding an existing .exact rule updates it in place and increments manualWeight.
        let updatedExact = try env.ruleRepo.learnRule(
            ledgerID: env.ctx.ledgerID,
            merchant: "瑞幸咖啡",
            categoryID: env.shoppingCategory.id
        )
        #expect(updatedExact.id == hitRule.id)
        #expect(updatedExact.matchType == .exact)
        #expect(updatedExact.targetCategoryID == env.shoppingCategory.id)
        #expect(updatedExact.manualWeight == 2)

        // Invalid regex inserted directly in DB is safely ignored during matching.
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        try env.db.writer.write { db in
            try MerchantCategoryRule(
                ledgerID: env.ctx.ledgerID,
                pattern: "[bad-regex",
                matchType: .regex,
                targetCategoryID: env.diningCategory.id,
                createdAt: nowMs,
                updatedAt: nowMs
            ).insert(db)
        }
        #expect(try env.ruleRepo.match(ledgerID: env.ctx.ledgerID, merchant: "无关商户", itemDescription: "") == nil)

        // Privacy check: sync_outbox MUST never contain import_batches or merchant_category_rules
        let outboxEntityTypes = try env.db.reader.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT entity_type FROM sync_outbox")
        }
        #expect(!outboxEntityTypes.contains("import_batch"))
        #expect(!outboxEntityTypes.contains("import_batches"))
        #expect(!outboxEntityTypes.contains("merchant_category_rule"))
        #expect(!outboxEntityTypes.contains("merchant_category_rules"))
        let allowed = Set(SyncableEntityType.allCases.map(\.rawValue))
        #expect(Set(outboxEntityTypes).isSubset(of: allowed))
    }

    @Test("Same-batch refund links to imported expense, unlinked refund falls back to income, and revert deletes refund first")
    func sameBatchRefundAndUnlinkedFallback() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()

        // Already-fully-refunded expense must not be recommended as refund parent.
        let fullyRefunded = try env.txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.alipayWallet.id,
                categoryID: env.shoppingCategory.id,
                amountMinor: 5_000,
                occurredAtMs: t0 - 86_400_000,
                merchant: "完全退款店",
                actorID: env.ctx.userID
            )
        ).transaction
        _ = try env.txRepo.createRefund(
            CreateRefundInput(
                parentTransactionID: fullyRefunded.id,
                accountID: env.alipayWallet.id,
                amountMinor: 5_000,
                occurredAtMs: t0 - 43_200_000,
                actorID: env.ctx.userID
            )
        )
        let afterSeedBalances = try balanceMap(in: env.db, ledgerID: env.ctx.ledgerID)

        let parseResult = BillParseResult(
            source: .alipay,
            records: [
                RawBillRecord(
                    externalTxID: "SB-EXP",
                    occurredAtMs: t0,
                    direction: .expense,
                    amountMinor: 12_000,
                    counterparty: "数码旗舰店",
                    itemDescription: "耳机",
                    paymentMethod: "支付宝余额",
                    rawLineSummary: "sb1"
                ),
                RawBillRecord(
                    externalTxID: "SB-REF",
                    occurredAtMs: t0 + 3_600_000,
                    direction: .income,
                    amountMinor: 4_000,
                    counterparty: "数码旗舰店",
                    itemDescription: "部分退款",
                    paymentMethod: "支付宝余额",
                    rawStatus: "退款成功",
                    isRefundHint: true,
                    rawLineSummary: "sb2"
                ),
                RawBillRecord(
                    externalTxID: "UNLINK-REF",
                    occurredAtMs: t0 + 7_200_000,
                    direction: .income,
                    amountMinor: 5_000,
                    counterparty: "完全退款店",
                    itemDescription: "退款",
                    paymentMethod: "支付宝余额",
                    rawStatus: "退款成功",
                    isRefundHint: true,
                    rawLineSummary: "sb3"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0 + 7_200_000
        )

        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.alipayWallet.id
        )
        // UNLINK-REF must NOT match fullyRefunded because remaining == 0.
        #expect(preview.rows[2].suggestedRefundParentID == nil)

        // Link SB-REF to SB-EXP (intra-batch) and keep UNLINK-REF as .refund with nil parent (falls back to .income).
        let decisions = [
            ImportRowDecision(
                rowID: preview.rows[0].id,
                shouldImport: true,
                action: .expense,
                accountID: env.alipayWallet.id,
                categoryID: env.shoppingCategory.id
            ),
            ImportRowDecision(
                rowID: preview.rows[1].id,
                shouldImport: true,
                action: .refund,
                accountID: env.alipayWallet.id,
                refundParentID: preview.rows[0].id
            ),
            ImportRowDecision(
                rowID: preview.rows[2].id,
                shouldImport: true,
                action: .refund,
                accountID: env.alipayWallet.id,
                categoryID: env.shoppingCategory.id,
                refundParentID: nil
            )
        ]

        let commit = try env.pipeline.commitImport(
            ledgerID: env.ctx.ledgerID,
            preview: preview,
            decisions: decisions,
            actorID: env.ctx.userID
        )
        #expect(commit.importedCount == 3)

        let unlinkedTx = try #require(
            env.db.reader.read { db in
                try Transaction
                    .filter(Column("external_tx_id") == "UNLINK-REF" && Column("deleted_at") == nil)
                    .fetchOne(db)
            }
        )
        #expect(unlinkedTx.kind == .income)
        #expect(unlinkedTx.categoryID == nil)

        // Reverting the batch deletes the refund first and cleanly reverts all 3 rows.
        let revert = try env.pipeline.revertBatch(batchID: commit.batch.id, actorID: env.ctx.userID)
        #expect(revert.revertedTransactionCount == 3)
        #expect(revert.skippedReferencedCount == 0)
        #expect(try balanceMap(in: env.db, ledgerID: env.ctx.ledgerID) == afterSeedBalances)
    }

    @Test("Direction mismatch rule is not applied in preview")
    func merchantRuleDirectionGuard() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        _ = try env.ruleRepo.upsertRule(
            ledgerID: env.ctx.ledgerID,
            pattern: "公司报销",
            matchType: .exact,
            targetCategoryID: env.diningCategory.id
        )
        let parseResult = BillParseResult(
            source: .alipay,
            records: [
                RawBillRecord(
                    externalTxID: "DIR-1",
                    occurredAtMs: t0,
                    direction: .income,
                    amountMinor: 50_000,
                    counterparty: "公司报销",
                    itemDescription: "打车款",
                    rawLineSummary: "dir1"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0
        )
        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.alipayWallet.id
        )
        #expect(preview.rows[0].suggestedAction == .income)
        #expect(preview.rows[0].suggestedCategoryID == nil)
    }

    @Test("revertBatch restores balances cleanly and skips imported expenses referenced by post-import manual refunds")
    func revertBatchAndReferencedExpenseSafety() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        let preBalances = try balanceMap(in: env.db, ledgerID: env.ctx.ledgerID)

        let parseResult = BillParseResult(
            source: .wechat,
            records: [
                RawBillRecord(
                    externalTxID: "UNDO-EXP-1",
                    occurredAtMs: t0,
                    direction: .expense,
                    amountMinor: 10_000,
                    counterparty: "餐馆A",
                    itemDescription: "晚餐",
                    paymentMethod: "微信零钱",
                    rawLineSummary: "u1"
                ),
                RawBillRecord(
                    externalTxID: "UNDO-EXP-2",
                    occurredAtMs: t0 + 10_000,
                    direction: .expense,
                    amountMinor: 20_000,
                    counterparty: "商城B",
                    itemDescription: "外套",
                    paymentMethod: "招商储蓄卡",
                    rawLineSummary: "u2"
                ),
                RawBillRecord(
                    externalTxID: "UNDO-TRF-1",
                    occurredAtMs: t0 + 20_000,
                    direction: .neutral,
                    amountMinor: 5_000,
                    counterparty: "余额宝",
                    itemDescription: "余额宝转入",
                    paymentMethod: "支付宝余额",
                    rawLineSummary: "u3"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0 + 20_000
        )

        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.wechatWallet.id
        )
        let commit = try env.pipeline.commitImport(
            ledgerID: env.ctx.ledgerID,
            preview: preview,
            decisions: [],
            actorID: env.ctx.userID
        )
        #expect(commit.importedCount == 3)

        // Revert clean batch restores exact pre-import balances
        let revert1 = try env.pipeline.revertBatch(batchID: commit.batch.id, actorID: env.ctx.userID)
        #expect(revert1.batch.status == "reverted")
        #expect(revert1.revertedTransactionCount == 3)
        #expect(revert1.skippedReferencedCount == 0)
        #expect(try balanceMap(in: env.db, ledgerID: env.ctx.ledgerID) == preBalances)

        // Double revert is rejected
        #expect(throws: ImportPipelineError.batchAlreadyReverted(commit.batch.id)) {
            _ = try env.pipeline.revertBatch(batchID: commit.batch.id, actorID: env.ctx.userID)
        }

        // Re-import (previously soft-deleted external_tx_ids are reusable!) and attach a manual refund to UNDO-EXP-2
        let preview2 = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.wechatWallet.id
        )
        #expect(preview2.exactDuplicateCount == 0)
        let commit2 = try env.pipeline.commitImport(
            ledgerID: env.ctx.ledgerID,
            preview: preview2,
            decisions: [],
            actorID: env.ctx.userID
        )
        let importedJacket = try #require(
            env.db.reader.read { db in
                try Transaction
                    .filter(Column("external_tx_id") == "UNDO-EXP-2" && Column("deleted_at") == nil)
                    .fetchOne(db)
            }
        )
        let manualRefund = try env.txRepo.createRefund(
            CreateRefundInput(
                parentTransactionID: importedJacket.id,
                accountID: env.debitCard.id,
                amountMinor: 8_000,
                occurredAtMs: t0 + 86_400_000,
                note: "手动部分退款",
                actorID: env.ctx.userID
            )
        )

        let revert2 = try env.pipeline.revertBatch(batchID: commit2.batch.id, actorID: env.ctx.userID)
        #expect(revert2.batch.status == "reverted")
        #expect(revert2.revertedTransactionCount == 2)
        #expect(revert2.skippedReferencedCount == 1)

        // Jacket expense + manual refund remain consistent: debitCard = preBalance - 20_000 + 8_000
        let postBalances = try balanceMap(in: env.db, ledgerID: env.ctx.ledgerID)
        #expect(postBalances[env.wechatWallet.id] == preBalances[env.wechatWallet.id])
        #expect(postBalances[env.alipayWallet.id] == preBalances[env.alipayWallet.id])
        #expect(postBalances[env.yuebao.id] == preBalances[env.yuebao.id])
        #expect(postBalances[env.debitCard.id] == (preBalances[env.debitCard.id] ?? 0) - 20_000 + 8_000)

        let stillActive = try env.txRepo.fetchLedgerTransactions(ledgerID: env.ctx.ledgerID, fromMs: nil, toMs: nil)
            .first { $0.id == importedJacket.id }
        #expect(stillActive != nil)
        #expect(stillActive?.refunds.first?.id == manualRefund.id)
    }

    @Test("Expense rows with refund status or refund insurance stay expenses")
    func expenseRowsWithRefundKeywordsStayExpense() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        let parseResult = BillParseResult(
            source: .wechat,
            records: [
                RawBillRecord(
                    externalTxID: "EXP-REF-STATUS",
                    occurredAtMs: t0,
                    direction: .expense,
                    amountMinor: 9_900,
                    counterparty: "淘宝商户",
                    itemDescription: "运动鞋",
                    paymentMethod: "微信零钱",
                    rawStatus: "已全额退款",
                    isRefundHint: true,
                    rawLineSummary: "e1"
                ),
                RawBillRecord(
                    externalTxID: "EXP-INSURANCE",
                    occurredAtMs: t0 + 1_000,
                    direction: .expense,
                    amountMinor: 500,
                    counterparty: "保险公司",
                    itemDescription: "退货运费险",
                    paymentMethod: "支付宝余额",
                    rawLineSummary: "e2"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0 + 1_000
        )

        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.wechatWallet.id
        )
        #expect(preview.rows[0].suggestedAction == .expense)
        #expect(preview.rows[0].suggestedRefundParentID == nil)
        #expect(preview.rows[1].suggestedAction == .expense)
        #expect(preview.rows[1].suggestedRefundParentID == nil)
    }

    @Test("Two same-batch refunds exceeding parent cap do not both link and commit rejects forced over-refund")
    func intraBatchRefundCapAndOverRefundGuard() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        let parent = try env.txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.alipayWallet.id,
                categoryID: env.shoppingCategory.id,
                amountMinor: 10_000,
                occurredAtMs: t0 - 86_400_000,
                merchant: "某商城",
                actorID: env.ctx.userID
            )
        ).transaction

        let parseResult = BillParseResult(
            source: .alipay,
            records: [
                RawBillRecord(
                    externalTxID: "CAP-REF-1",
                    occurredAtMs: t0,
                    direction: .income,
                    amountMinor: 8_000,
                    counterparty: "某商城",
                    itemDescription: "部分退款1",
                    rawStatus: "退款成功",
                    isRefundHint: true,
                    rawLineSummary: "cr1"
                ),
                RawBillRecord(
                    externalTxID: "CAP-REF-2",
                    occurredAtMs: t0 + 1_000,
                    direction: .income,
                    amountMinor: 8_000,
                    counterparty: "某商城",
                    itemDescription: "部分退款2",
                    rawStatus: "退款成功",
                    isRefundHint: true,
                    rawLineSummary: "cr2"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0 + 1_000
        )

        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.alipayWallet.id
        )
        #expect(preview.rows[0].suggestedAction == .refund)
        #expect(preview.rows[0].suggestedRefundParentID == parent.id)
        #expect(preview.rows[1].suggestedRefundParentID == nil)
        #expect(preview.rows[1].suggestedAction == .income)

        let forcedOverRefund = preview.rows.map {
            ImportRowDecision(
                rowID: $0.id,
                shouldImport: true,
                action: .refund,
                accountID: env.alipayWallet.id,
                refundParentID: parent.id
            )
        }
        #expect(throws: ImportPipelineError.overRefundNotAllowed(
            parentTransactionID: parent.id,
            existingRefundMinor: 8_000,
            requestedMinor: 8_000,
            limitMinor: 10_000
        )) {
            _ = try env.pipeline.commitImport(
                ledgerID: env.ctx.ledgerID,
                preview: preview,
                decisions: forcedOverRefund,
                actorID: env.ctx.userID
            )
        }
    }

    @Test("revertBatch preserves parent status and monotonic sync_version when reverting same-batch refund and expense")
    func revertBatchPreservesUpdatedParentSnapshot() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        let parseResult = BillParseResult(
            source: .alipay,
            records: [
                RawBillRecord(
                    externalTxID: "SYNC-PARENT",
                    occurredAtMs: t0,
                    direction: .expense,
                    amountMinor: 10_000,
                    counterparty: "差旅平台",
                    itemDescription: "车票",
                    paymentMethod: "支付宝余额",
                    rawLineSummary: "sp"
                ),
                RawBillRecord(
                    externalTxID: "SYNC-CHILD",
                    occurredAtMs: t0 + 60_000,
                    direction: .income,
                    amountMinor: 10_000,
                    counterparty: "差旅平台",
                    itemDescription: "退票",
                    paymentMethod: "支付宝余额",
                    rawStatus: "退款成功",
                    isRefundHint: true,
                    rawLineSummary: "sc"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0 + 60_000
        )

        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.alipayWallet.id
        )
        let decisions = [
            ImportRowDecision(
                rowID: preview.rows[0].id,
                shouldImport: true,
                action: .expense,
                accountID: env.alipayWallet.id,
                categoryID: env.shoppingCategory.id
            ),
            ImportRowDecision(
                rowID: preview.rows[1].id,
                shouldImport: true,
                action: .refund,
                accountID: env.alipayWallet.id,
                refundParentID: preview.rows[0].id
            )
        ]
        let commit = try env.pipeline.commitImport(
            ledgerID: env.ctx.ledgerID,
            preview: preview,
            decisions: decisions,
            actorID: env.ctx.userID
        )

        let parentID = try #require(
            env.db.writer.write { db -> UUID? in
                guard var parent = try Transaction
                    .filter(Column("external_tx_id") == "SYNC-PARENT" && Column("deleted_at") == nil)
                    .fetchOne(db),
                      var child = try Transaction
                    .filter(Column("external_tx_id") == "SYNC-CHILD" && Column("deleted_at") == nil)
                    .fetchOne(db) else {
                    return nil
                }
                parent.reimbursableMinor = 10_000
                parent.reimbursementStatus = .settled
                try parent.update(db)
                child.refundReimbursableOffsetMinor = 10_000
                try child.update(db)
                return parent.id
            }
        )

        let revert = try env.pipeline.revertBatch(batchID: commit.batch.id, actorID: env.ctx.userID)
        #expect(revert.revertedTransactionCount == 2)
        #expect(revert.skippedReferencedCount == 0)

        let revertedParent = try #require(
            env.db.reader.read { db in
                try Transaction.filter(Column("id") == parentID.uuidString).fetchOne(db)
            }
        )
        #expect(revertedParent.deletedAt != nil)
        #expect(revertedParent.reimbursementStatus == .pending)
        #expect(revertedParent.syncVersion == 2)

        let payloads = try env.db.reader.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT payload_json FROM sync_outbox WHERE entity_id = ? ORDER BY rowid ASC",
                arguments: [parentID.uuidString]
            )
        }
        let versions = try payloads.map { json -> Int64 in
            let data = Data(json.utf8)
            let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require((obj["sync_version"] as? NSNumber)?.int64Value)
        }
        #expect(versions == [0, 1, 2])
    }

    @Test("Unrelated-merchant refund stays unlinked even with matching amount")
    func unrelatedMerchantRefundStaysUnlinked() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        _ = try env.txRepo.createExpense(
            CreateExpenseInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.alipayWallet.id,
                categoryID: env.diningCategory.id,
                amountMinor: 5_000,
                occurredAtMs: t0 - 86_400_000,
                merchant: "咖啡馆",
                actorID: env.ctx.userID
            )
        )

        let parseResult = BillParseResult(
            source: .alipay,
            records: [
                RawBillRecord(
                    externalTxID: "UNREL-REF",
                    occurredAtMs: t0,
                    direction: .income,
                    amountMinor: 5_000,
                    counterparty: "某书店",
                    itemDescription: "退款",
                    rawStatus: "退款成功",
                    isRefundHint: true,
                    rawLineSummary: "ur"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0
        )
        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.alipayWallet.id
        )
        #expect(preview.rows[0].suggestedRefundParentID == nil)
        #expect(preview.rows[0].suggestedAction == .income)
    }

    @Test("Transfer into missing fund wallet leaves counterparty nil instead of aliasing another wallet")
    func missingFundWalletDoesNotAliasBaseWallet() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        let parseResult = BillParseResult(
            source: .wechat,
            records: [
                RawBillRecord(
                    externalTxID: "LQT-1",
                    occurredAtMs: t0,
                    direction: .neutral,
                    amountMinor: 20_000,
                    counterparty: "零钱通",
                    itemDescription: "零钱通转入",
                    paymentMethod: "微信零钱",
                    rawLineSummary: "lqt1"
                ),
                RawBillRecord(
                    externalTxID: "LQT-2",
                    occurredAtMs: t0 + 1_000,
                    direction: .neutral,
                    amountMinor: 10_000,
                    counterparty: "零钱通",
                    itemDescription: "零钱通转入",
                    paymentMethod: "招商储蓄卡",
                    rawLineSummary: "lqt2"
                )
            ],
            skippedRowCount: 0,
            periodStartMs: t0,
            periodEndMs: t0 + 1_000
        )

        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: parseResult,
            defaultAccountID: env.debitCard.id
        )
        #expect(preview.rows[0].suggestedAction == .transfer)
        #expect(preview.rows[0].suggestedAccountID == env.wechatWallet.id)
        #expect(preview.rows[0].suggestedCounterpartyAccountID == nil)
        #expect(preview.rows[1].suggestedAction == .transfer)
        #expect(preview.rows[1].suggestedAccountID == env.debitCard.id)
        #expect(preview.rows[1].suggestedCounterpartyAccountID == nil)
    }

    @Test("Noisy merchant override stores exact rule beating regex and keeps expense/income directions separate")
    func noisyMerchantExactOverrideAndDirectionIsolation() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        _ = try env.ruleRepo.upsertRule(
            ledgerID: env.ctx.ledgerID,
            pattern: ".*咖啡.*",
            matchType: .regex,
            targetCategoryID: env.shoppingCategory.id,
            manualWeight: 10
        )
        let learnedNoisy = try env.ruleRepo.learnRule(
            ledgerID: env.ctx.ledgerID,
            merchant: "瑞幸咖啡(中关村店)",
            categoryID: env.diningCategory.id
        )
        #expect(learnedNoisy.matchType == .exact)

        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: BillParseResult(
                source: .wechat,
                records: [
                    RawBillRecord(
                        externalTxID: "NOISY-1",
                        occurredAtMs: t0,
                        direction: .expense,
                        amountMinor: 2_200,
                        counterparty: "瑞幸咖啡(中关村店)",
                        itemDescription: "拿铁",
                        rawLineSummary: "n1"
                    )
                ],
                skippedRowCount: 0,
                periodStartMs: t0,
                periodEndMs: t0
            ),
            defaultAccountID: env.wechatWallet.id
        )
        #expect(preview.rows[0].suggestedCategoryID == env.diningCategory.id)

        let expenseRule = try env.ruleRepo.learnRule(
            ledgerID: env.ctx.ledgerID,
            merchant: "公司",
            categoryID: env.diningCategory.id
        )
        let incomeRule = try env.ruleRepo.learnRule(
            ledgerID: env.ctx.ledgerID,
            merchant: "公司",
            categoryID: env.incomeOtherCategory.id
        )
        #expect(expenseRule.id != incomeRule.id)

        let bothPreview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: BillParseResult(
                source: .alipay,
                records: [
                    RawBillRecord(
                        externalTxID: "CO-EXP",
                        occurredAtMs: t0,
                        direction: .expense,
                        amountMinor: 3_000,
                        counterparty: "公司",
                        itemDescription: "食堂餐费",
                        rawLineSummary: "ce"
                    ),
                    RawBillRecord(
                        externalTxID: "CO-INC",
                        occurredAtMs: t0 + 1_000,
                        direction: .income,
                        amountMinor: 50_000,
                        counterparty: "公司",
                        itemDescription: "补贴",
                        rawLineSummary: "ci"
                    )
                ],
                skippedRowCount: 0,
                periodStartMs: t0,
                periodEndMs: t0 + 1_000
            ),
            defaultAccountID: env.alipayWallet.id
        )
        #expect(bothPreview.rows[0].suggestedCategoryID == env.diningCategory.id)
        #expect(bothPreview.rows[1].suggestedCategoryID == env.incomeOtherCategory.id)
    }

    @Test("MerchantRuleRepository rejects archived defaultAccountID")
    func merchantRuleRejectsArchivedDefaultAccount() throws {
        let env = try makeImportEnv()
        _ = try env.accountRepo.setAccountArchived(id: env.alipayWallet.id, isArchived: true, actorID: env.ctx.userID)

        #expect(throws: MerchantRuleRepositoryError.accountNotFound(env.alipayWallet.id)) {
            _ = try env.ruleRepo.upsertRule(
                ledgerID: env.ctx.ledgerID,
                pattern: "归档测试",
                matchType: .exact,
                targetCategoryID: env.diningCategory.id,
                defaultAccountID: env.alipayWallet.id
            )
        }
        #expect(throws: MerchantRuleRepositoryError.accountNotFound(env.alipayWallet.id)) {
            _ = try env.ruleRepo.learnRule(
                ledgerID: env.ctx.ledgerID,
                merchant: "归档测试",
                categoryID: env.diningCategory.id,
                defaultAccountID: env.alipayWallet.id
            )
        }
    }

    @Test("MerchantRuleRepository.match respects direction fallback on dual-direction merchants")
    func merchantRuleMatchDirectionFallback() throws {
        let env = try makeImportEnv()
        _ = try env.ruleRepo.upsertRule(
            ledgerID: env.ctx.ledgerID,
            pattern: "双边商户",
            matchType: .exact,
            targetCategoryID: env.incomeOtherCategory.id
        )
        _ = try env.ruleRepo.upsertRule(
            ledgerID: env.ctx.ledgerID,
            pattern: "双边",
            matchType: .contains,
            targetCategoryID: env.diningCategory.id
        )

        let expenseMatch = try env.ruleRepo.match(
            ledgerID: env.ctx.ledgerID,
            merchant: "双边商户",
            itemDescription: "",
            direction: .expense
        )
        #expect(expenseMatch?.categoryID == env.diningCategory.id)

        let incomeMatch = try env.ruleRepo.match(
            ledgerID: env.ctx.ledgerID,
            merchant: "双边商户",
            itemDescription: "",
            direction: .income
        )
        #expect(incomeMatch?.categoryID == env.incomeOtherCategory.id)
    }

    @Test("matchAccount does not match base wallet hint 零钱 to distinct fund wallet 零钱通")
    func matchAccountBlocksBaseWalletHintToFundWallet() throws {
        let db = try DatabaseManager.inMemory()
        let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accountRepo = AccountRepository(database: db)
        let pipeline = ImportPipeline(database: db)
        let fundWallet = try accountRepo.createAccount(
            CreateAccountInput(
                ledgerID: ctx.ledgerID,
                name: "零钱通",
                type: .digitalWallet,
                initialBalanceMinor: 0,
                actorID: ctx.userID
            )
        )
        let t0 = baseMs()
        let preview = try pipeline.preparePreview(
            ledgerID: ctx.ledgerID,
            parseResult: BillParseResult(
                source: .wechat,
                records: [
                    RawBillRecord(
                        externalTxID: "WALLET-GUARD-1",
                        occurredAtMs: t0,
                        direction: .expense,
                        amountMinor: 1_200,
                        counterparty: "测试商店",
                        itemDescription: "矿泉水",
                        paymentMethod: "零钱",
                        rawLineSummary: "w1"
                    )
                ],
                skippedRowCount: 0,
                periodStartMs: t0,
                periodEndMs: t0
            ),
            defaultAccountID: nil
        )
        #expect(preview.rows[0].suggestedAccountID != fundWallet.id)
        #expect(preview.rows[0].suggestedAccountID == nil)
    }

    @Test("Unlinked refund fallback matches existing income within 5 minutes as suspected duplicate")
    func unlinkedRefundFallbackFuzzyMatchesExistingIncome() throws {
        let env = try makeImportEnv()
        let t0 = baseMs()
        _ = try env.txRepo.createIncome(
            CreateIncomeInput(
                ledgerID: env.ctx.ledgerID,
                accountID: env.alipayWallet.id,
                categoryID: env.incomeOtherCategory.id,
                amountMinor: 8_800,
                occurredAtMs: t0 + 120_000,
                merchant: "无原单退款店",
                note: "手工录入",
                actorID: env.ctx.userID
            )
        )
        let preview = try env.pipeline.preparePreview(
            ledgerID: env.ctx.ledgerID,
            parseResult: BillParseResult(
                source: .alipay,
                records: [
                    RawBillRecord(
                        externalTxID: "UNLINKED-REFUND-DUP-1",
                        occurredAtMs: t0,
                        direction: .income,
                        amountMinor: 8_800,
                        counterparty: "无原单退款店",
                        itemDescription: "退款",
                        rawLineSummary: "r1"
                    )
                ],
                skippedRowCount: 0,
                periodStartMs: t0,
                periodEndMs: t0
            ),
            defaultAccountID: env.alipayWallet.id
        )
        #expect(preview.rows[0].suggestedAction == .income)
        #expect(preview.rows[0].duplicateStatus == .suspectedDuplicate)
        #expect(preview.suspectedDuplicateCount == 1)
    }
}
