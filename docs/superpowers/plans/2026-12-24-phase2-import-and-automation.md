# Phase 2 Bill Import, Automation & On-Device Intelligence Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver Phase 2 of `JiZhang` — lossless deduplicated bill import (WeChat, Alipay, CCB debit/credit CSV·XLSX·PDF, and generic CSV/XLSX column mapping with batch undo & merchant rule learning), in-process iOS 26 `AppIntents` automation (Apple Pay Wallet trigger, CCB 95533 SMS trigger, Back Tap screenshot local `Vision` OCR), Pending Inbox workflow, and privacy-first Tier 1/Tier 2 (`FoundationModels` + opt-in BYOK Keychain) smart parsing.

**Architecture:** All parsing, zip extraction, deduplication, normalization, merchant-rule learning, SMS/screenshot text parsing, pending-inbox persistence, and Tier 1/Tier 2 parsing orchestration live in `Packages/LedgerCore` (unit-testable on macOS via `swift test`), while `App/JiZhangApp` hosts `Vision` OCR, in-process `AppIntents`, and Liquid Glass UI screens for Bill Import Center, Pending Inbox, Automation Setup Wizard, and Quick-Entry natural-language input.

**Tech Stack:** Swift 6.4, SwiftUI (iOS 26 Liquid Glass), GRDB.swift (`7.0.0+`), SwiftCSV (`0.9.0+`), CoreXLSX (`0.14.0+`), ZipArchive / `SSZipArchive` (`2.5.0+`), `PDFKit`, `Vision`, `AppIntents`, `Security` (Keychain), `CryptoKit`, optional `FoundationModels` (`#if canImport(FoundationModels)`).

**Spec:** `docs/superpowers/specs/2026-12-24-ios-bookkeeping-design.md` (§7, §8, §9)

## Global Constraints

- Minimum deployment target: **iOS 26.0** (app target); `Packages/LedgerCore` supports `.iOS(.v26)` and `.macOS(.v15)` so `swift test` runs natively on macOS.
- Signing: **Free Apple Personal Team** — zero CloudKit/iCloud container entitlements, zero App Groups, zero APNs push. All `AppIntents` execute strictly in-process inside the main app.
- Privacy: 100% local offline by default. Tier 2 BYOK LLM is strictly opt-in (disabled by default, zero network calls unless user explicitly enables it); API keys live exclusively in OS Keychain — NEVER in `UserDefaults`, SQLite, or `.jizhangbackup` / JSON exports.
- Money precision: All stored/parsed monetary values use `Int64` minor units (fen) parsed via `Decimal`/`Money.parseMinorUnits` — **never `Double` or `Float`**.
- Couple-sharing isolation (1A): `import_batches`, `merchant_category_rules`, `pending_inbox_items`, and `bank_mapping_templates` are strictly local/private and NEVER write to `sync_outbox`. Only committed `transactions` emit `.transaction` outbox rows.
- Visual language: All new UI views must use the iOS 26 card-based Liquid Glass system (`LiquidGlassBackground`, `cardContainerStyle`, `GlassEffectContainer`, `.glassEffect`).
- Dependencies: Add only the 3 spec-approved SPM packages (`SwiftCSV`, `CoreXLSX`, `ZipArchive`); use Apple native frameworks for PDF (`PDFKit`), OCR (`Vision`), Intents (`AppIntents`), Keychain (`Security`), and on-device LLM (`FoundationModels`).

## Review Focus

1. **Encrypted ZIP wrong password & zip-slip traversal**: Extracting a password-protected WeChat/Alipay ZIP with the wrong password must return a clean `.invalidZipPassword` error without leaving temp files; any archive entry with `..` or absolute path traversal must be rejected before extraction (pinned in Task 1).
2. **Alipay GB18030 encoding + preamble/footer noise**: Alipay CSVs encoded in GB18030 with 20+ metadata preamble lines, space-padded cells (`"支出 "`), and summary footers must decode cleanly, locate headers dynamically, and never import summary lines as transactions (pinned in Task 2).
3. **Two-level deduplication, internal transfer normalization & safe batch undo**: Re-importing overlapping statements must skip exact `(ledger_id, external_source, external_tx_id)` matches, flag 5-minute fuzzy duplicates, convert internal moves (`零钱提现`/`余额宝转入`/`信用卡还款`) to `.transfer`, and `revertImportBatch` must protect expenses that later gained manual child refunds (pinned in Task 3).
4. **CCB 95533 SMS & noisy payment screenshot parsing**: CCB 95533 SMS variants (spend, payroll credit, credit card, refund, comma-formatted amounts `"12,345.67"`) and noisy multi-line WeChat/Alipay/Meituan screenshots (with balance, discount, order ID lines) must extract the actual paid amount—never the balance or order ID—and downgrade ambiguous inputs to low-confidence inbox drafts (pinned in Task 4).
5. **BYOK zero-network default & Keychain isolation**: With BYOK disabled, `SmartEntryCoordinator` must make zero network calls; API keys stay in Keychain (excluded from DB/backup); malformed LLM JSON or HTTP timeouts must degrade gracefully back to Tier 1 without crashing (pinned in Task 5).

---

## File Structure

- `Packages/LedgerCore/Package.swift` — Add `SwiftCSV`, `CoreXLSX`, `ZipArchive`.
- `Packages/LedgerCore/Sources/LedgerCore/`
  - `Database/DatabaseManager.swift` — Add `v3_phase2_inbox_and_column_templates` migration (`pending_inbox_items`, `bank_mapping_templates`).
  - `Import/ArchiveAndEncodingHelper.swift` — Safe ZIP inspection/decryption (zip-slip guard) & GB18030/UTF-8 BOM text decoder.
  - `Import/BillParserProtocol.swift` — `BillSource`, `BillDirection`, `RawBillRecord`, `BillParser`, `GenericColumnMapping`, `ColumnMappingTemplateRepository`.
  - `Import/WeChatBillParser.swift` — WeChat `.xlsx` / `.csv` parser.
  - `Import/AlipayBillParser.swift` — Alipay `.csv` parser (GB18030/UTF-8 BOM, preamble/footer skipping).
  - `Import/CCBBillParser.swift` — China Construction Bank debit/credit CSV/XLSX/PDF (`PDFKit`) parser.
  - `Import/GenericCSVXLSXParser.swift` — Raw header preview + arbitrary column-mapped CSV/XLSX parser.
  - `Import/MerchantRuleRepository.swift` — Local merchant category rule CRUD, priority matching (`exact > regex > contains`), and learning.
  - `Import/ImportPipeline.swift` — Preview generation (exact + 5-min fuzzy dedup, internal transfer detection, refund parent recommendation, category auto-fill), transactional commit, batch list & safe undo.
  - `Automation/BankSMSParser.swift` — CCB 95533 priority regex rules + generic Chinese bank SMS fallback.
  - `Automation/PaymentScreenshotParser.swift` — Pure OCR-line structured parser for WeChat/Alipay/Meituan/JD/Apple Pay receipts.
  - `Automation/PendingInboxRepository.swift` — Local `pending_inbox_items` queue CRUD + atomic confirm into `TransactionRepository`.
  - `Intelligence/SmartParsingModels.swift` — `ParsedEntryDraft`, `BYOKConfiguration`, `SecretStore` protocol + OS Keychain implementation.
  - `Intelligence/RuleBasedNaturalLanguageParser.swift` — Tier 1 offline multi-entry Chinese text parser (`"早饭15 奶茶22"`).
  - `Intelligence/FoundationModelsParser.swift` — Optional iOS 26+ on-device `FoundationModels` parser (`#if canImport(FoundationModels)`).
  - `Intelligence/BYOKLLMParser.swift` — Opt-in OpenAI-compatible HTTP client with strict JSON decoding & timeout.
  - `Intelligence/SmartEntryCoordinator.swift` — Tier 1 → optional Tier 2 on-device → optional BYOK orchestrator.
- `App/JiZhangApp/`
  - `AppEnvironment.swift` — Expose `merchantRuleRepository`, `columnMappingTemplateRepository`, `importPipeline`, `pendingInboxRepository`, `smartEntryCoordinator`.
  - `Automation/VisionOCRService.swift` — Local `VNRecognizeTextRequest` (`zh-Hans`, `en-US`, `.accurate`).
  - `Automation/JiZhangAppIntents.swift` — `QuickAddTransactionIntent`, `ParseBankSMSIntent`, `ParsePaymentScreenshotIntent`, `JiZhangAppShortcuts`.
  - `Features/Import/BillImportCenterView.swift`, `ColumnMappingSheet.swift`, `ImportBatchHistoryView.swift`, `MerchantRulesView.swift`.
  - `Features/Automation/PendingInboxView.swift`, `AutomationSetupView.swift`, `NaturalLanguageEntrySheet.swift`.
  - Modify `SettingsTabView.swift`, `LedgerTabView.swift`, `QuickEntrySheet.swift` to wire Phase 2 entries.

---

### Task 1: Phase 2 SPM Dependencies, Schema v3 & Safe Archive/Encoding Helper

**Files:**
- Modify: `Packages/LedgerCore/Package.swift`
- Modify: `Packages/LedgerCore/Sources/LedgerCore/Database/DatabaseManager.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Import/ArchiveAndEncodingHelper.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/ArchiveAndEncodingTests.swift`

**Interfaces:**
- Consumes: `DatabaseManager`, `SwiftCSV`, `CoreXLSX`, `ZipArchive`
- Produces:
  - `v3_phase2_inbox_and_column_templates` SQLite migration (`pending_inbox_items`, `bank_mapping_templates`)
  - `ArchiveError: Error, Equatable, Sendable` (`passwordRequired`, `invalidZipPassword`, `unsafeArchivePath`, `emptyArchive`, `unsupportedEncoding`, `ioFailure(String)`)
  - `ArchiveAndEncodingHelper.extractSupportedBillFiles(from zipURL: URL, password: String?, into destinationDir: URL) throws -> [URL]`
  - `ArchiveAndEncodingHelper.decodeText(from data: Data) throws -> (text: String, encodingName: String)` (handles UTF-8 BOM, UTF-8, GB18030/GBK, UTF-16)

- [ ] **Step 1: Add `SwiftCSV`, `CoreXLSX`, and `ZipArchive` to `Package.swift` and write failing `ArchiveAndEncodingTests.swift`**

Tests assert:
- v2 → v3 migration creates `pending_inbox_items` and `bank_mapping_templates` and triggers `pre-migration-*.sqlite`.
- Creating a password-protected ZIP (via `SSZipArchive.createZipFile`), extracting with correct password succeeds; wrong password throws `.invalidZipPassword` with zero leaked temp files; `nil` password on encrypted ZIP throws `.passwordRequired` (**Review Focus #1**).
- A crafted ZIP containing `../evil.csv` throws `.unsafeArchivePath` before writing anything outside `destinationDir` (**Review Focus #1**).
- `decodeText(from:)` accurately decodes GB18030 Chinese CSV bytes (`"交易时间,商品说明,金额"`) and UTF-8 BOM bytes (stripping leading `\u{FEFF}`).

- [ ] **Step 2: Run test to verify RED**

Run: `swift test --package-path Packages/LedgerCore --filter ArchiveAndEncodingTests`
Expected: FAIL (missing `ArchiveAndEncodingHelper` and v3 tables).

- [ ] **Step 3: Implement v3 migration and `ArchiveAndEncodingHelper.swift`**

- `v3_phase2_inbox_and_column_templates`:
  - `pending_inbox_items`: `id TEXT PK`, `ledger_id TEXT NOT NULL REFERENCES ledgers(id)`, `source TEXT NOT NULL CHECK (source IN ('apple_pay', 'bank_sms', 'screenshot_ocr', 'natural_language', 'shortcut'))`, `kind TEXT NOT NULL CHECK (kind IN ('expense', 'income', 'transfer', 'refund'))`, `amount_minor INTEGER NOT NULL CHECK (amount_minor > 0)`, `currency_code TEXT NOT NULL DEFAULT 'CNY'`, `occurred_at INTEGER NOT NULL`, `account_id TEXT NULL REFERENCES accounts(id)`, `counterparty_account_id TEXT NULL REFERENCES accounts(id)`, `category_id TEXT NULL REFERENCES categories(id)`, `merchant TEXT NULL`, `note TEXT NULL`, `raw_text TEXT NOT NULL`, `confidence INTEGER NOT NULL DEFAULT 50 CHECK (confidence BETWEEN 0 AND 100)`, `status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'dismissed'))`, `confirmed_transaction_id TEXT NULL REFERENCES transactions(id)`, `created_at INTEGER NOT NULL`, `updated_at INTEGER NOT NULL`.
  - `bank_mapping_templates`: `id TEXT PK`, `name TEXT NOT NULL`, `file_format TEXT NOT NULL CHECK (file_format IN ('csv', 'xlsx'))`, `mapping_json TEXT NOT NULL`, `created_at INTEGER NOT NULL`, `updated_at INTEGER NOT NULL`.
- `ArchiveAndEncodingHelper`: inspect ZIP central directory / entries for `..` or leading `/` before invoking `SSZipArchive.unzipFile(atPath:toDestination:overwrite:password:error:)`, map password errors cleanly, and decode GB18030 via `CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))`.

- [ ] **Step 4: Run full `LedgerCore` test suite**

Run: `swift test --package-path Packages/LedgerCore`
Expected: All tests PASS with 0 warnings.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): add Phase 2 SPM dependencies, v3 schema migration, and safe archive/encoding helper"
```

---

### Task 2: Multi-Source Bill Parsers (WeChat, Alipay, CCB CSV/XLSX/PDF, Generic Column Mapper)

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Import/BillParserProtocol.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Import/WeChatBillParser.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Import/AlipayBillParser.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Import/CCBBillParser.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Import/GenericCSVXLSXParser.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/BillParsersTests.swift`

**Interfaces:**
- Consumes: `ArchiveAndEncodingHelper`, `Money`, `DatabaseManager`, `SwiftCSV`, `CoreXLSX`, `PDFKit`
- Produces:
  - `BillSource: String, Codable, Sendable, CaseIterable` (`wechat`, `alipay`, `ccbDebit`, `ccbCredit`, `genericBank`)
  - `BillDirection: String, Codable, Sendable` (`expense`, `income`, `neutral`)
  - `RawBillRecord: Sendable, Equatable` (`externalTxID: String?`, `occurredAtMs: Int64`, `direction: BillDirection`, `amountMinor: Int64`, `counterparty: String`, `itemDescription: String`, `paymentMethod: String?`, `rawCategory: String?`, `rawStatus: String?`, `isRefundHint: Bool`, `rawLineSummary: String`)
  - `BillParseResult: Sendable, Equatable` (`source: BillSource`, `records: [RawBillRecord]`, `skippedRowCount: Int`, `periodStartMs: Int64?`, `periodEndMs: Int64?`)
  - `WeChatBillParser.parse(fileURL: URL) throws -> BillParseResult` (`.xlsx` and `.csv`)
  - `AlipayBillParser.parse(fileURL: URL) throws -> BillParseResult` (`.csv`)
  - `CCBBillParser.parse(fileURL: URL) throws -> BillParseResult` (`.csv`, `.xlsx`, `.pdf`) and `parsePDFText(_ text: String) throws -> BillParseResult`
  - `GenericCSVXLSXParser.inspectHeaders(fileURL: URL) throws -> (headers: [String], sampleRows: [[String]])`
  - `GenericCSVXLSXParser.parse(fileURL: URL, mapping: GenericColumnMapping) throws -> BillParseResult`
  - `ColumnMappingTemplateRepository` (`saveTemplate`, `listTemplates`, `deleteTemplate`)

- [ ] **Step 1: Write failing `BillParsersTests.swift`**

Tests pin:
- WeChat CSV & synthetic `.xlsx` (built cleanly or minimal valid xlsx fixture) skipping preamble, stripping `"¥"` and commas (`"¥1,234.50"` → `123450`), mapping `"支出"` / `"收入"` / `"/"` (neutral), flagging `"已全额退款"`/`"已退款"`.
- Alipay GB18030-encoded CSV with 20 metadata preamble lines, space-padded cells (`" 支出 "`), UTF-8 BOM variant, and footer summary lines (**Review Focus #2**): verifies exact transaction count, zero summary rows parsed, exact `externalTxID`, and exact `Int64` minor units.
- CCB debit CSV (`交易日期,交易时间,支出,收入,余额,对方户名,摘要`) + CCB credit CSV (`交易日,记账日,交易描述,交易金额`) + CCB PDF extracted text lines (`2026-12-05  财付通-瑞幸咖啡  -18.50  12,345.67`) parsing exact amounts & directions.
- `GenericCSVXLSXParser.inspectHeaders` + `parse(fileURL:mapping:)` + `ColumnMappingTemplateRepository` CRUD round-trip.

- [ ] **Step 2: Run test to verify RED**

Run: `swift test --package-path Packages/LedgerCore --filter BillParsersTests`
Expected: FAIL.

- [ ] **Step 3: Implement all 5 parser files**

Normalize all monetary strings cleanly (strip `¥`, `￥`, `,`, whitespace, leading `+`/`-`) before calling `Money.parseMinorUnits`; reject failed/closed unpaid statuses (`"交易关闭"`, `"未支付"`, `"失败"`) into `skippedRowCount`. Use explicit Gregorian `DateFormatter` with `Asia/Shanghai` fallback for Chinese statement timestamps (`yyyy-MM-dd HH:mm:ss`, `yyyy/MM/dd HH:mm`, `yyyyMMdd`).

- [ ] **Step 4: Run full `LedgerCore` test suite**

Run: `swift test --package-path Packages/LedgerCore`
Expected: PASS, 0 warnings.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): add WeChat, Alipay, CCB, and generic CSV/XLSX/PDF bill parsers"
```

---

### Task 3: Import Pipeline (Two-Level Dedup, Transfer/Refund Normalization, Merchant Rules & Batch Undo)

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Import/MerchantRuleRepository.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Import/ImportPipeline.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/ImportPipelineTests.swift`

**Interfaces:**
- Consumes: `DatabaseManager`, `TransactionRepository`, `AccountRepository`, `LedgerRepository`, `RawBillRecord`, `BillParseResult`, `CryptoKit`
- Produces:
  - `MerchantCategoryRule: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable`
  - `MerchantRuleRepository`: `upsertRule`, `listRules(ledgerID:)`, `softDeleteRule(id:)`, `match(ledgerID:merchant:itemDescription:) -> MerchantRuleMatch?`, `learnRule(ledgerID:merchant:categoryID:defaultAccountID:)`
  - `ImportDuplicateStatus: String, Sendable` (`unique`, `exactDuplicate`, `suspectedDuplicate`)
  - `ImportSuggestedAction: String, Sendable` (`expense`, `income`, `transfer`, `refund`, `skip`)
  - `ImportPreviewRow: Sendable, Equatable, Identifiable` (`id`, `raw`, `duplicateStatus`, `suggestedAction`, `suggestedCategoryID`, `suggestedAccountID`, `suggestedCounterpartyAccountID`, `suggestedRefundParentID`, `shouldImport: Bool`)
  - `ImportPreview: Sendable, Equatable` (`source`, `fileName`, `periodStartMs`, `periodEndMs`, `rows: [ImportPreviewRow]`, `exactDuplicateCount`, `suspectedDuplicateCount`)
  - `ImportBatch: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable`
  - `ImportCommitResult: Sendable, Equatable` (`batch: ImportBatch`, `importedCount`, `skippedCount`)
  - `ImportRevertResult: Sendable, Equatable` (`batch: ImportBatch`, `revertedTransactionCount`, `skippedReferencedCount`)
  - `ImportPipeline.preparePreview(ledgerID:parseResult:defaultAccountID:) throws -> ImportPreview`
  - `ImportPipeline.commitImport(ledgerID:preview:decisions:[ImportRowDecision], actorID: UUID) throws -> ImportCommitResult`
  - `ImportPipeline.listBatches(ledgerID: UUID) throws -> [ImportBatch]`
  - `ImportPipeline.revertBatch(batchID: UUID, actorID: UUID) throws -> ImportRevertResult`

- [ ] **Step 1: Write failing `ImportPipelineTests.swift`**

Tests pin (**Review Focus #3**):
- Exact dedup: importing the same WeChat batch twice inserts N rows first time, 0 rows second time (`exactDuplicateCount == N`), and does NOT fail on unique index.
- Fuzzy 5-minute dedup: a manually entered ¥32.50 expense at 12:00 flags an imported ¥32.50 expense at 12:03 with same direction as `.suspectedDuplicate` (`shouldImport == false` by default, overrideable by user decision).
- Internal transfer detection: rows matching `"零钱提现"`, `"余额宝转入"`, `"零钱通"`, `"信用卡还款"` suggest `.transfer` (and match wallet/bank/credit accounts by name when available) so spending is never double-counted.
- Refund recommendation: Alipay/WeChat refund row recommends `.refund` with `suggestedRefundParentID` pointing to the matching active expense.
- Merchant rule learning: overriding `"瑞幸咖啡"` → 餐饮 during commit persists a rule so the next preview auto-assigns 餐饮; `exact > regex > contains` priority holds; neither `import_batches` nor `merchant_category_rules` ever writes to `sync_outbox`.
- Safe batch undo: `revertBatch` soft-deletes imported transactions (restoring account balances to pre-import values) and marks batch `status == "reverted"`; if an imported expense later received a manual child refund, `revertBatch` skips deleting that referenced expense (`skippedReferencedCount == 1`) without corrupting balances.

- [ ] **Step 2: Run test to verify RED**

Run: `swift test --package-path Packages/LedgerCore --filter ImportPipelineTests`
Expected: FAIL.

- [ ] **Step 3: Implement `MerchantRuleRepository.swift` and `ImportPipeline.swift`**

Compute `dedup_fingerprint = SHA256("\(occurredAtMs / 60_000)|\(amountMinor)|\(direction.rawValue)|\(normalizedMerchant)")`. When committing `.refund` rows inside a batch, verify parent exists (either pre-existing or created earlier in the same batch) and fall back cleanly if user unlinked it. Emit `.transaction` `sync_outbox` rows for imported/reverted transactions; NEVER emit outbox rows for `import_batches` or `merchant_category_rules`.

- [ ] **Step 4: Run full `LedgerCore` test suite**

Run: `swift test --package-path Packages/LedgerCore`
Expected: PASS, 0 warnings.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): add MerchantRuleRepository and idempotent ImportPipeline with batch undo"
```

---

### Task 4: Bank SMS Parser (CCB 95533), Payment Screenshot Text Parser & Pending Inbox Repository

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Automation/BankSMSParser.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Automation/PaymentScreenshotParser.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Automation/PendingInboxRepository.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/AutomationParsersTests.swift`

**Interfaces:**
- Consumes: `DatabaseManager`, `TransactionRepository`, `MerchantRuleRepository`, `Money`
- Produces:
  - `ParsedAutomationDraft: Sendable, Equatable` (`source: InboxSource`, `kind: TransactionKind`, `amountMinor: Int64`, `occurredAtMs: Int64`, `merchant: String?`, `accountHint: String?`, `cardLast4: String?`, `note: String?`, `confidence: Int`, `rawText: String`)
  - `BankSMSParser.parse(_ smsText: String, receivedAt: Date = Date()) -> ParsedAutomationDraft?`
  - `PaymentScreenshotParser.parse(lines: [String], capturedAt: Date = Date()) -> ParsedAutomationDraft?`
  - `PendingInboxItem: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable`
  - `PendingInboxRepository`: `enqueue(ledgerID:draft:matchedAccountID:matchedCategoryID:) throws -> PendingInboxItem`, `listPending(ledgerID:) throws -> [PendingInboxItem]`, `pendingCount(ledgerID:) throws -> Int`, `confirmItem(id:accountID:categoryID:amountMinor:merchant:note:occurredAtMs:actorID:) throws -> TransactionDetail`, `dismissItem(id:) throws`

- [ ] **Step 1: Write failing `AutomationParsersTests.swift`**

Tests pin (**Review Focus #4**):
- CCB 95533 SMS variants:
  - Debit spend: `"您尾号8842的储蓄卡账户12月24日12时15分消费支出人民币38.50元，商户：瑞幸咖啡，当前活期余额12,345.67元。[建设银行]"` → `.expense`, `3850`, `cardLast4 == "8842"`, `merchant == "瑞幸咖啡"`, `confidence >= 85` (never picks balance `1234567`!).
  - Debit payroll income: `"您尾号8842的储蓄卡12月15日工资收入人民币16,700.00元，活期余额88,120.40元。[建设银行]"` → `.income`, `1670000`.
  - Credit card spend: `"您尾号6618的龙卡信用卡12月24日消费人民币1,288.00元（京东商城）。[建设银行]"` → `.expense`, `128800`, `cardLast4 == "6618"`.
  - Credit card refund: `"您尾号6618的信用卡退货/退款入账人民币299.00元。[建设银行]"` → `.refund`, `29900`.
  - Generic bank SMS fallback (e.g., 招商银行/工商银行) extracts amount & direction.
- Noisy payment screenshots:
  - WeChat Pay receipt lines `["支付成功", "星巴克咖啡", "-¥42.00", "支付方式", "建设银行信用卡(6618)", "交易单号 4200002399123456", "可用余额 ¥5,000.00"]` → `.expense`, `4200`, `merchant == "星巴克咖啡"`, `cardLast4 == "6618"`, ignores order number and balance!
  - Alipay receipt lines `["付款成功", "盒马鲜生", "128.60", "优惠 -10.00", "付款方式 余额宝", "账单号 202612240001"]` → `.expense`, `12860`, `merchant == "盒马鲜生"`, `accountHint == "余额宝"`.
  - Ambiguous/unstructured text returns `nil` or `confidence < 60`.
- `PendingInboxRepository`: enqueue → listPending → confirmItem creates real `Transaction` (with outbox row) & marks item `confirmed` while `pending_inbox_items` emits zero outbox rows; dismissItem marks `dismissed`.

- [ ] **Step 2: Run test to verify RED**

Run: `swift test --package-path Packages/LedgerCore --filter AutomationParsersTests`
Expected: FAIL.

- [ ] **Step 3: Implement `BankSMSParser.swift`, `PaymentScreenshotParser.swift`, and `PendingInboxRepository.swift`**

Keep regex rules declarative and well-tested; strip commas before calling `Money.parseMinorUnits`; explicitly ignore balance/order-ID/discount lines in screenshot parsing.

- [ ] **Step 4: Run full `LedgerCore` test suite**

Run: `swift test --package-path Packages/LedgerCore`
Expected: PASS, 0 warnings.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): add CCB 95533 SMS parser, payment screenshot parser, and pending inbox repository"
```

---

### Task 5: Tier 1/Tier 2 Smart Parsing (`RuleBasedNaturalLanguageParser`, `FoundationModels`, Opt-In BYOK + Keychain)

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Intelligence/SmartParsingModels.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Intelligence/RuleBasedNaturalLanguageParser.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Intelligence/FoundationModelsParser.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Intelligence/BYOKLLMParser.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Intelligence/SmartEntryCoordinator.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/SmartParsingTests.swift`

**Interfaces:**
- Consumes: `Money`, `MerchantRuleRepository`, `Security` (Keychain), `Foundation` (`URLSession`), optional `FoundationModels`
- Produces:
  - `ParsedEntryDraft: Codable, Sendable, Equatable, Identifiable` (`id`, `kind`, `amountMinor`, `merchant`, `categoryHint`, `matchedCategoryID`, `note`, `occurredAtMs`, `confidence`, `tierUsed: ParsingTier`)
  - `ParsingTier: String, Codable, Sendable` (`tier1Rules`, `tier2OnDevice`, `tier2BYOK`)
  - `BYOKConfiguration: Codable, Sendable, Equatable` (`isEnabled: Bool`, `baseURL: String`, `model: String`) — note: API key is NEVER stored in `BYOKConfiguration`!
  - `SecretStore: Sendable` protocol (`saveAPIKey(_:)`, `loadAPIKey()`, `deleteAPIKey()`) + `KeychainSecretStore: SecretStore`
  - `HTTPTransport: Sendable` protocol (for deterministic unit testing without real network calls!) + `URLSessionHTTPTransport`
  - `SmartEntryCoordinator.parseNaturalLanguage(_ text: String, ledgerID: UUID, referenceDate: Date) async -> [ParsedEntryDraft]`

- [ ] **Step 1: Write failing `SmartParsingTests.swift`**

Tests pin (**Review Focus #5**):
- Tier 1 offline splitter: `"今天早饭15元，买奶茶22.5，打车38"` → 3 exact `ParsedEntryDraft`s (`1500`, `2250`, `3800`) with zero network calls (`mockHTTP.requestCount == 0`) and `"昨天收红包200"` → `.income`, `20000`.
- BYOK disabled by default: even when a mock key exists, `BYOKConfiguration(isEnabled: false, ...)` makes **0** HTTP calls.
- BYOK enabled with valid OpenAI-compatible JSON response parses multi-entry drafts via `Money.parseMinorUnits` (never trusting floating-point cents blindly) and sends `Authorization: Bearer <key>` loaded from `SecretStore`.
- BYOK malformed JSON or HTTP 500/timeout degrades gracefully back to Tier 1 results without throwing/crashing.
- `BYOKConfiguration` JSON encoding contains ZERO secret key fields.

- [ ] **Step 2: Run test to verify RED**

Run: `swift test --package-path Packages/LedgerCore --filter SmartParsingTests`
Expected: FAIL.

- [ ] **Step 3: Implement all 5 files under `Intelligence/`**

- `FoundationModelsParser.swift`: wrap in `#if canImport(FoundationModels)` + `@available(iOS 26.0, macOS 26.0, *)`, check `SystemLanguageModel.default.availability == .available` before creating a session, return `nil` gracefully if unavailable (never block or crash on unsupported hardware/regions!).
- `BYOKLLMParser.swift`: validate HTTPS (or `http://localhost` / `http://127.0.0.1` / LAN for Ollama), enforce 15s timeout, strip markdown code fences if LLM wraps JSON, parse decimal amount strings strictly through `Money.parseMinorUnits`.

- [ ] **Step 4: Run full `LedgerCore` test suite**

Run: `swift test --package-path Packages/LedgerCore`
Expected: PASS, 0 warnings.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): add Tier 1 offline parser, optional FoundationModels, and opt-in BYOK Keychain parser"
```

---

### Task 6: Native iOS 26 `AppIntents` & Local `Vision` OCR Bridge

**Files:**
- Modify: `App/JiZhangApp/AppEnvironment.swift` (wire `merchantRuleRepository`, `columnMappingTemplateRepository`, `importPipeline`, `pendingInboxRepository`, `smartEntryCoordinator`, persisted `useOnDeviceAI: Bool` and `byokConfig: BYOKConfiguration` in `UserDefaults`, Keychain API key helper)
- Create: `App/JiZhangApp/Automation/VisionOCRService.swift`
- Create: `App/JiZhangApp/Automation/JiZhangAppIntents.swift`

**Interfaces:**
- Consumes: `LedgerCore` (`DatabaseManager`, `TransactionRepository`, `AccountRepository`, `MerchantRuleRepository`, `BankSMSParser`, `PaymentScreenshotParser`, `PendingInboxRepository`, `SmartEntryCoordinator`), `Vision`, `AppIntents`
- Produces:
  - `VisionOCRService.recognizeTextLines(from imageData: Data) async throws -> [String]` (`VNRecognizeTextRequest`, `.accurate`, `["zh-Hans", "en-US"]`, top-to-bottom sorted)
  - `QuickAddTransactionIntent: AppIntent` (Apple Pay Wallet Transaction / Siri / Shortcuts: `amount: Double` converted safely via formatted 2-decimal `String` → `Money.parseMinorUnits`, `merchant: String?`, `accountName: String?`, `note: String?`, `saveDirectly: Bool = false`)
  - `ParseBankSMSIntent: AppIntent` (`smsText: String`, `autoSaveHighConfidence: Bool = false`)
  - `ParsePaymentScreenshotIntent: AppIntent` (`screenshot: IntentFile`, `autoSaveHighConfidence: Bool = false`)
  - `JiZhangAppShortcuts: AppShortcutsProvider`

- [ ] **Step 1: Update `AppEnvironment.swift` and implement `VisionOCRService.swift` & `JiZhangAppIntents.swift`**

All 3 `AppIntent.perform()` methods open the persistent SQLite DB at `Application Support/JiZhang/ledger.sqlite` safely in-process (zero App Groups!), match account by card last-4 or account name substring, match category via `MerchantRuleRepository`, and either save directly via `TransactionRepository` (when `saveDirectly`/`autoSaveHighConfidence` is true AND confidence >= 85 AND account matched) or enqueue into `PendingInboxRepository` and return a clear Chinese `IntentDialog` confirmation (`"已加入待确认收件箱：瑞幸咖啡 ¥38.50"` or `"已入账：瑞幸咖啡 ¥38.50"`).

- [ ] **Step 2: Build iOS Simulator target & verify `AppIntents` metadata extraction + zero Swift warnings**

Run:
```bash
swift test --package-path Packages/LedgerCore && \
xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -derivedDataPath /tmp/jizhang-sim-build build
```
Expected: `** BUILD SUCCEEDED **`, 0 Swift warnings/errors, and `AppIntents` metadata extracted cleanly (no paid entitlements!).

- [ ] **Step 3: Commit**

```bash
git add App/JiZhangApp
git commit -m "feat(app): add local Vision OCR service and in-process iOS 26 AppIntents"
```

---

### Task 7: Liquid Glass Bill Import Center, Generic Column Mapper, Batch History & Merchant Rules UI

**Files:**
- Create: `App/JiZhangApp/Features/Import/ColumnMappingSheet.swift`
- Create: `App/JiZhangApp/Features/Import/ImportBatchHistoryView.swift`
- Create: `App/JiZhangApp/Features/Import/MerchantRulesView.swift`
- Create: `App/JiZhangApp/Features/Import/BillImportCenterView.swift`
- Modify: `App/JiZhangApp/Features/Settings/SettingsTabView.swift` (add `"账单导入中心"` and `"商户归类规则"` entries)

**Interfaces:**
- Consumes: `AppEnvironment` (`importPipeline`, `columnMappingTemplateRepository`, `merchantRuleRepository`, `accountRepository`, `ledgerRepository`)
- Produces: Complete Liquid Glass bill import workflow (file picker for `.zip`/`.xlsx`/`.csv`/`.pdf`, ZIP password prompt, source auto-detection + Generic Column Mapping sheet, interactive preview list with duplicate/transfer/refund-link/category controls, atomic commit, batch history with 1-tap undo, merchant rules viewer/editor).

- [ ] **Step 1: Implement all 4 Liquid Glass Import views and wire into `SettingsTabView.swift`**

Ensure single `.fileImporter` per view node, security-scoped resource cleanup with `defer` + `NSFileCoordinator`, clear summary badges (`新增 X 笔 · 跳过重复 Y 笔 · 疑似重复 Z 笔`), confirmation alert before reverting an import batch, and `environment.notifyMutation()` after every commit or revert.

- [ ] **Step 2: Build iOS Simulator target**

Run: `xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -derivedDataPath /tmp/jizhang-sim-build build`
Expected: `** BUILD SUCCEEDED **`, 0 Swift warnings/errors.

- [ ] **Step 3: Commit**

```bash
git add App/JiZhangApp
git commit -m "feat(app): add Liquid Glass Bill Import Center, column mapper, batch undo, and merchant rules UI"
```

---

### Task 8: Pending Inbox UI, Natural Language Multi-Entry Sheet, Automation & BYOK Settings + Final Verification

**Files:**
- Create: `App/JiZhangApp/Features/Automation/PendingInboxView.swift`
- Create: `App/JiZhangApp/Features/Automation/AutomationSetupView.swift`
- Create: `App/JiZhangApp/Features/Automation/NaturalLanguageEntrySheet.swift`
- Modify: `App/JiZhangApp/Features/Ledger/LedgerTabView.swift` (show Liquid Glass `"待确认收件箱 (N)"` banner when `pendingCount > 0`)
- Modify: `App/JiZhangApp/Features/QuickEntry/QuickEntrySheet.swift` (add `"一句话速记"` toolbar/capsule button opening `NaturalLanguageEntrySheet`)
- Modify: `App/JiZhangApp/Features/Settings/SettingsTabView.swift` (add `"自动化与智能解析"` card linking to `AutomationSetupView` & `PendingInboxView`)

**Interfaces:**
- Consumes: `AppEnvironment` (`pendingInboxRepository`, `smartEntryCoordinator`, `accountRepository`, `ledgerRepository`, `transactionRepository`), `VisionOCRService`, `BankSMSParser`, `PaymentScreenshotParser`
- Produces: Complete Phase 2 end-to-end user experience across Ledger, Quick Entry, and Settings.

- [ ] **Step 1: Implement `PendingInboxView`, `AutomationSetupView`, `NaturalLanguageEntrySheet` and wire into `LedgerTabView`, `QuickEntrySheet`, and `SettingsTabView`**

- `PendingInboxView`: Liquid Glass cards showing each SMS / OCR / Apple Pay draft with source badge, confidence pill, account/category pickers, 1-tap **"确认入账"** (`confirmItem` + `notifyMutation()`) and **"忽略"** (`dismissItem`).
- `AutomationSetupView`:
  - Step-by-step Liquid Glass cards for setting up: (1) **Apple Pay 钱包「交易」自动化**, (2) **建行 95533 短信自动化**, (3) **轻点背面 / 操作按钮截屏 OCR 快捷指令** (naming the exact App Intent titles exposed by `JiZhangAppIntents`).
  - Built-in **本地解析测试台** (paste a CCB 95533 SMS or pick a photo via `PhotosPicker` to test local `Vision` OCR + parser live without waiting for a real bank swipe!).
  - **Tier 2 智能解析设置** card: toggle for iOS 26 端侧 `FoundationModels` (shows live hardware availability status) + opt-in **BYOK（自带 API Key）** toggle, Base URL, Model name, and `SecureField` API Key saved strictly to Keychain (`KeychainSecretStore`) with `"清除 Key"` button.
- `NaturalLanguageEntrySheet`: text input (`"例如：今天早饭15元，买奶茶22.5，打车38"`) → calls `smartEntryCoordinator.parseNaturalLanguage` → displays editable preview cards (showing Tier 1 / 端侧 AI / BYOK badge) → 1-tap batch save via `TransactionRepository` + `notifyMutation()`.

- [ ] **Step 2: Run full verification (`swift test` + `xcodebuild` + Simulator install/launch + screenshot check)**

Run:
```bash
swift test --package-path Packages/LedgerCore && \
xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -derivedDataPath /tmp/jizhang-sim-build build
```
Install & launch `com.local.jizhang` on booted `iPhone 18 Pro Max` simulator and verify alive after 3s with zero crash reports.

- [ ] **Step 3: Commit**

```bash
git add App/JiZhangApp
git commit -m "feat(app): add Pending Inbox, Natural Language multi-entry, and Automation/BYOK setup UI"
```
