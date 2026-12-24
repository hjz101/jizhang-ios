# Phase 1 Core MVP Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the runnable Phase 1 self-use native iOS 26 bookkeeping app—combining a GRDB SQLite quasi-double-entry core (`LedgerCore` Swift Package with event-sourced balances, all 7 transaction kinds, credit card billing cycles, salary slips, isolated multi-ledger sync outbox, and verified backup/export) with a 4-tab Kapi-inspired SwiftUI iOS app (`JiZhang`).

**Architecture:** All domain models, SQLite migrations, accounting invariants, insights queries, backup verification, and sync interfaces live in a local Swift Package `Packages/LedgerCore` (testable on macOS in seconds via `swift test`), linked by a native SwiftUI iOS app `JiZhang.xcodeproj` with zero paid entitlements (compatible with free Apple Personal Team). Phase 2 (bill importers + App Intents/OCR) and Phase 3 (subscription radar + two-device sync verification) will have their own separate plans on top of this schema.

**Tech Stack:** Swift 6.4, SwiftUI, Swift Charts, GRDB.swift (`from: "7.0.0"`), CryptoKit, Foundation (`NSFileCoordinator`, Security-Scoped Bookmarks), Swift Testing (`Testing`), Xcode 27.2 (iOS 27.2 SDK).

**Spec:** `docs/superpowers/specs/2026-12-24-ios-bookkeeping-design.md`

## Global Constraints

- Minimum deployment target: **iOS 26.0** (app target); `Packages/LedgerCore` supports `.iOS(.v26)` and `.macOS(.v15)` so `swift test` runs natively on macOS.
- Signing: **Free Apple Personal Team** — zero CloudKit/iCloud container entitlements, zero App Groups, zero APNs push, zero WidgetKit cross-process extensions.
- Privacy: 100% local offline by default, zero telemetry, zero mandatory login or cloud calls.
- Money precision: Default currency `CNY`; all stored monetary values use `Int64` minor units (fen); formatting/parsing uses `Decimal` — **never `Double` or `Float`**.
- Account balances: Strictly event-sourced (`initial_balance_minor + SUM(transaction effects)`); never overwrite a mutable balance checkpoint.
- Couple-sharing isolation (1A): Shared ledgers are isolated per `ledger_id` with independent accounts and independent `receivable` virtual accounts; `salary_profiles`, `salary_records`, `import_batches`, `merchant_category_rules`, `sync_cursors`, and `sync_conflicts` NEVER write to shared `sync_outbox`.
- Dependencies: Only `GRDB.swift` (`7.0.0+`) in Phase 1; all other capabilities use Apple native frameworks.

## Review Focus

1. **Credit card billing date rollovers**: Statement day 28 with `days_after_statement` crossing Feb 28/29 (leap & non-leap) or Dec→Jan must compute valid dates and non-negative interest-free days (pinned in Task 3).
2. **Over-refund & split-refund guardrails**: Refunding a non-expense/deleted transaction, or exceeding original/split net amount without explicit `allowOverRefund: true`, must throw atomically without mutating account or `receivable` balances (pinned in Task 4).
3. **Salary slip edit/delete cascade & privacy isolation**: Editing or soft-deleting a recorded salary slip must atomically update/soft-delete all linked `salary_credit` transactions, update account balances, and never leak `salary_records` into shared `sync_outbox` (pinned in Task 5).
4. **Tampered or corrupt backup restore**: Restoring a `.jizhangbackup` with mismatched SHA-256, missing SQLite file, or unreadable schema must fail during verification and leave the live database completely untouched (pinned in Task 7).
5. **Calculator keypad malformed expressions**: Expressions like `"15+"`, `"100/0"`, `"12.3.4"`, or `"10-20"` must never crash, return `NaN`, or allow saving a non-positive expense (pinned in Task 9).

---

## File Structure

- `Packages/LedgerCore/Package.swift` — Local Swift Package manifest (`LedgerCore` + `LedgerCoreTests`, `GRDB.swift` v7).
- `Packages/LedgerCore/Sources/LedgerCore/`
  - `Support/Money.swift` — `Int64` minor-unit helpers, `Decimal` parsing & CNY formatting.
  - `Database/DatabaseManager.swift` — GRDB `DatabasePool` (WAL + FK), pre-migration SQLite snapshot, v1 schema (all 13 spec tables), initial personal ledger/user/categories/receivable seeding.
  - `Database/SyncOutboxWriter.swift` — Allowlisted syncable entity enum + transactional outbox append helper.
  - `Models/LedgerModels.swift` — `Ledger`, `LedgerMember`, `Category`.
  - `Models/AccountModels.swift` — `Account`, `AccountType`, `RepaymentRuleType`, `AccountBalanceSnapshot`, `NetWorthSummary`.
  - `Models/TransactionModels.swift` — `Transaction`, `TransactionKind`, `AdjustmentSubtype`, `ReimbursementStatus`, `TransactionSplit`, `ReimbursementLink`, input DTOs.
  - `Models/SalaryModels.swift` — `SalaryProfile`, `SalaryRecord`, `SocialSecurityBreakdown`, `AnnualCompensationSummary`.
  - `Models/ReportModels.swift` — `Budget`, `RefundAttributionMode`, `MonthlySummary`, `CategorySpendItem`, `DailySpendPoint`, `BudgetPace`, `InvestmentPnLSummary`.
  - `Repositories/LedgerRepository.swift` — Ledger & category queries/CRUD.
  - `Repositories/AccountRepository.swift` — Account CRUD, event-sourced balance SQL, net worth, `balance_adjustment`.
  - `Repositories/TransactionRepository.swift` — Atomic mutations for expense/split, income, transfer, refund, reimbursement settlement, write-off, soft delete.
  - `Repositories/SalaryRepository.swift` — Salary profile CRUD, atomic slip recording/updating/deleting, annual compensation aggregation.
  - `Repositories/BudgetRepository.swift` — Budget CRUD.
  - `Services/CreditCardCycleCalculator.swift` — Statement/unbilled amounts, next statement/due dates, interest-free days.
  - `Services/InsightsService.swift` — Monthly/yearly summaries, cross-month refund toggle, budget pace, calendar heatmap, investment P&L.
  - `Services/ExpressionEvaluator.swift` — Pure arithmetic expression evaluator for quick-entry keypad (`+ - × ÷`).
  - `Sync/SyncEngineProtocol.swift` — `SyncAdapter`, `OutboxChange`, `SyncPushResult`, `SyncPullResult`, `LocalOnlySyncAdapter`.
  - `Backup/BackupService.swift` — `.jizhangbackup` creation with SHA-256 manifest, dry-run verification, atomic restore, 10-file rotation, full CSV/JSON export.
- `Packages/LedgerCore/Tests/LedgerCoreTests/` — Dedicated Swift Testing suites per task.
- `JiZhang.xcodeproj/project.pbxproj` — Native iOS 26 Xcode project linking local `Packages/LedgerCore`.
- `App/JiZhangApp/`
  - `JiZhangApp.swift`, `AppEnvironment.swift`, `RootTabView.swift`, `ExternalBackupCoordinator.swift`
  - `Features/QuickEntry/` — `QuickEntrySheet.swift`, `CalculatorKeypadView.swift`, `SplitEditorView.swift`
  - `Features/Ledger/` — `LedgerTabView.swift`, `MonthlySummaryCard.swift`, `TransactionRowView.swift`, `TransactionDetailSheet.swift`
  - `Features/Assets/` — `AssetsTabView.swift`, `AccountFormSheet.swift`, `BalanceCalibrationSheet.swift`, `ReimbursementSettlementSheet.swift`, `SalaryProfileSheet.swift`, `SalarySlipConfirmationSheet.swift`
  - `Features/Insights/` — `InsightsTabView.swift`
  - `Features/Settings/` — `SettingsTabView.swift`, `LedgerSwitcherSheet.swift`, `BackupCenterView.swift`

---

### Task 1: `LedgerCore` Package Scaffold, `Money`, GRDB Schema & Outbox Writer

**Files:**
- Create: `Packages/LedgerCore/Package.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Support/Money.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Database/SyncOutboxWriter.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Database/DatabaseManager.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/DatabaseManagerTests.swift`

**Interfaces:**
- Produces:
  - `Money.parseMinorUnits(_ input: String) throws -> Int64`
  - `Money.format(_ minorUnits: Int64, currencyCode: String = "CNY", showSign: Bool = false) -> String`
  - `SyncableEntityType: String, Sendable` (`ledger`, `ledgerMember`, `account`, `category`, `transaction`, `transactionSplit`, `reimbursementLink`, `budget`, `recurringRule`)
  - `SyncOutboxWriter.record(_ db: Database, entityType: SyncableEntityType, entityID: UUID, ledgerID: UUID, operation: SyncOperation, payloadJSON: String, nowMs: Int64) throws`
  - `DatabaseManager.init(path: String, backupsDirectory: URL?) throws`
  - `DatabaseManager.inMemory() throws -> DatabaseManager`
  - `DatabaseManager.writer: any DatabaseWriter` and `DatabaseManager.reader: any DatabaseReader` (backed by `DatabasePool` for file DBs and `DatabaseQueue` for `:memory:` tests)
  - `DatabaseManager.bootstrapDefaultPersonalLedger(localUserID: UUID) throws -> BootstrapContext` (returns `ledgerID`, `userID`, `receivableAccountID`)

- [ ] **Step 1: Create `Packages/LedgerCore/Package.swift` and failing `DatabaseManagerTests.swift`**

Configure `Package.swift` with `swift-tools-version: 6.0`, platforms `[.iOS(.v26), .macOS(.v15)]`, dependency `https://github.com/groue/GRDB.swift.git` `from: "7.0.0"`, library target `LedgerCore` depending on `.product(name: "GRDB", package: "GRDB.swift")`, and test target `LedgerCoreTests`.

Write `DatabaseManagerTests.swift` with tests:
```swift
@Test func moneyParsesAndFormatsExactMinorUnits() throws {
    #expect(try Money.parseMinorUnits("12.34") == 1234)
    #expect(try Money.parseMinorUnits("0.01") == 1)
    #expect(try Money.parseMinorUnits("100") == 10000)
    #expect(Money.format(1234) == "¥12.34")
    #expect(Money.format(-500) == "-¥5.00")
    #expect(throws: MoneyError.self) { _ = try Money.parseMinorUnits("12.345") }
}

@Test func databaseCreatesAllThirteenTablesAndSeedsPersonalLedger() throws {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let tables = try db.reader.read { db in
        try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
    }
    for expected in [
        "ledgers", "ledger_members", "accounts", "categories", "transactions",
        "transaction_splits", "reimbursement_links", "salary_profiles", "salary_records",
        "budgets", "recurring_rules", "import_batches", "merchant_category_rules",
        "sync_outbox", "sync_cursors", "sync_conflicts"
    ] {
        #expect(tables.contains(expected))
    }
    #expect(ctx.ledgerID != UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
}

@Test func preMigrationSnapshotCreatedBeforePendingMigrations() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dbURL = dir.appendingPathComponent("ledger.sqlite")
    let backupDir = dir.appendingPathComponent("Backups")
    // Create pre-existing non-empty SQLite file with user_version = 0 so migration triggers snapshot
    _ = try DatabaseQueue(path: dbURL.path)
    _ = try DatabaseManager(path: dbURL.path, backupsDirectory: backupDir)
    let snapshots = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
    #expect(snapshots.count == 1)
    #expect(snapshots[0].lastPathComponent.hasPrefix("pre-migration-"))
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/LedgerCore --filter DatabaseManagerTests`
Expected: FAIL (missing `Money`, `DatabaseManager`, `SyncOutboxWriter`).

- [ ] **Step 3: Implement `Money.swift`, `SyncOutboxWriter.swift`, and `DatabaseManager.swift`**

- `Money.swift`: parse via `Decimal(string:locale: Locale(identifier: "en_US_POSIX"))`, reject >2 fractional digits, NaN, or overflow; convert via `NSDecimalNumber` multiplying by 100 with `.plain` rounding check.
- `SyncOutboxWriter.swift`: enforce compile-time `SyncableEntityType` allowlist so private entities (`salary_profiles`, `salary_records`, `import_batches`, `merchant_category_rules`) cannot accidentally be emitted to `sync_outbox`.
- `DatabaseManager.swift`: enable `PRAGMA foreign_keys = ON` and WAL on file `DatabasePool`; before running `DatabaseMigrator`, inspect if DB file exists and has unapplied migrations—if so, run SQLite `backup(to:)` into `backupsDirectory/pre-migration-<timestamp>.sqlite` and prune oldest snapshots beyond 5. Define `v1_initial_schema` covering all columns from spec §6.2–§6.3, plus `salary_component TEXT NULL` (`net_pay | housing_fund`) on `transactions`, and a unique partial index on `(external_source, external_tx_id)` where non-null and non-deleted. Implement idempotent `bootstrapDefaultPersonalLedger` creating personal ledger, owner member, default `receivable` account, and default Chinese expense/income categories (餐饮/交通/购物/日用/住房/医疗/娱乐/人情/手续费/工资/奖金/其他).

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/LedgerCore --filter DatabaseManagerTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): scaffold LedgerCore package, Money utilities, and GRDB v1 schema"
```

---

### Task 2: Ledger, Account & Event-Sourced Balance Repository

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Models/LedgerModels.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Models/AccountModels.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Repositories/LedgerRepository.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Repositories/AccountRepository.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/AccountRepositoryTests.swift`

**Interfaces:**
- Consumes: `DatabaseManager`, `SyncOutboxWriter`, `SyncableEntityType`
- Produces:
  - `LedgerKind: String` (`personal`, `sharedReserved`)
  - `AccountType: String` (`cash`, `debitCard`, `digitalWallet`, `creditCard`, `housingFund`, `receivable`, `investmentManual`)
  - `RepaymentRuleType: String` (`fixedDay`, `daysAfterStatement`)
  - `AdjustmentSubtype: String` (`calibration`, `valuationChange`)
  - `LedgerRepository.listLedgers() throws -> [Ledger]`
  - `LedgerRepository.createLedger(name: String, kind: LedgerKind, currencyCode: String, ownerID: UUID) throws -> Ledger` (also creates that ledger's own `ledger_members` owner row and isolated `receivable` account)
  - `LedgerRepository.listCategories(ledgerID: UUID, direction: CategoryDirection?) throws -> [Category]`
  - `AccountRepository.createAccount(_ input: CreateAccountInput) throws -> Account`
  - `AccountRepository.listAccountBalances(ledgerID: UUID, asOfMs: Int64?) throws -> [AccountBalanceSnapshot]`
  - `AccountRepository.netWorth(ledgerID: UUID, asOfMs: Int64?) throws -> NetWorthSummary` (`totalAssetsMinor`, `totalLiabilitiesMinor`, `netWorthMinor`, `pendingReceivableMinor`)
  - `AccountRepository.recordBalanceAdjustment(ledgerID: UUID, accountID: UUID, targetBalanceMinor: Int64, subtype: AdjustmentSubtype, occurredAtMs: Int64, note: String?, actorID: UUID) throws -> Int64` (computes delta against balance as of `occurredAtMs`, inserts `balance_adjustment` transaction + outbox entry, returns `signedDeltaMinor`)

- [ ] **Step 1: Write failing `AccountRepositoryTests.swift`**

Test assertions:
- `eventSourcedBalanceReflectsInitialAndCalibrationAndValuation`: debit card initial 100000 fen (`¥1000.00`), calibrate to 125000 fen → records `balance_adjustment` (`calibration`, `+25000`), balance becomes `125000`; `investmentManual` initial 500000 fen, valuation update to 530000 fen → `valuationChange` `+30000`, `netWorthMinor` becomes `655000`.
- `netWorthSeparatesAssetsLiabilitiesAndExcludesNonIncludedAccounts`: credit card balance `-120000` adds `120000` to `totalLiabilitiesMinor` and reduces `netWorthMinor` by `120000`; account with `includeInNetWorth == false` is excluded from `netWorthMinor`.
- `ledgersIsolateAccountsAndReceivables`: creating a `sharedReserved` ledger spawns its own `receivable` account and does not see personal ledger accounts.
- `accountMutationsEmitSyncOutbox`: creating an account and recording a balance adjustment append matching rows to `sync_outbox`.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/LedgerCore --filter AccountRepositoryTests`
Expected: FAIL (missing models & repositories).

- [ ] **Step 3: Implement models, `LedgerRepository`, and `AccountRepository`**

Compute account balance purely in SQL from `accounts.initial_balance_minor` + signed effects of all non-deleted transactions up to `asOfMs` (using explicit `CASE kind` rules from spec §5.2: `expense` deducts `amount_minor` from `account_id` and adds `reimbursable_minor` to ledger's `receivable` account; `income` & `salary_credit` & `refund` add `amount_minor` to `account_id`; `refund` also deducts `refund_reimbursable_offset_minor` from `receivable`; `transfer` deducts `amount_minor + fee_minor` from `account_id` and adds `amount_minor` to `counterparty_account_id`; `reimbursement_settlement` adds `amount_minor` to `account_id` and deducts `amount_minor` from `receivable`; `balance_adjustment` adds `signed_delta_minor` to `account_id`; written-off expenses deduct `written_off_minor` from `receivable` when `written_off_at <= asOfMs`). Keep this SQL view/helper shared so every report uses the exact same Single Source of Truth.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/LedgerCore --filter AccountRepositoryTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): add ledger and event-sourced account repositories"
```

---

### Task 3: Credit Card Billing Cycle & Interest-Free Calculator

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Services/CreditCardCycleCalculator.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/CreditCardCycleCalculatorTests.swift`

**Interfaces:**
- Consumes: `Account`, `Transaction`
- Produces:
  - `CreditCardCycleSummary: Sendable, Equatable` (`statementBalanceMinor`, `unbilledBalanceMinor`, `currentStatementDate`, `nextStatementDate`, `nextDueDate`, `daysUntilDue`, `interestFreeDaysIfSpentToday`, `utilizationRatio`)
  - `CreditCardCycleCalculator.summarize(account: Account, transactions: [Transaction], referenceDate: Date, calendar: Calendar) throws -> CreditCardCycleSummary`

- [ ] **Step 1: Write failing `CreditCardCycleCalculatorTests.swift`**

Include tests covering:
- `fixedDayRuleComputesBilledUnbilledAndInterestFreeDays`: statement day 10, fixed due day 28; reference date 2026-05-12 → expenses between 2026-04-11 and 2026-05-10 fall into `statementBalanceMinor` (reduced by repayments/refunds after statement date), expenses on 2026-05-11..12 fall into `unbilledBalanceMinor`; `daysUntilDue == 16`; `interestFreeDaysIfSpentToday` counts days until 2026-06-28 (`47`).
- `daysAfterStatementHandlesLeapYearFebruaryAndYearBoundary` (**Review Focus #1**): statement day 28, `daysAfterStatement = 20`:
  - Reference date 2026-02-28 (non-leap) → due date 2026-03-20, `interestFreeDaysIfSpentToday >= 20`.
  - Reference date 2028-02-28 (leap year, Feb 29 exists) → due date 2028-03-19, valid calendar date, non-negative days.
  - Reference date 2026-12-29 → crosses into Jan 2027 without error.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/LedgerCore --filter CreditCardCycleCalculatorTests`
Expected: FAIL.

- [ ] **Step 3: Implement `CreditCardCycleCalculator.swift`**

Use `Calendar` date components cleanly with clamped day-of-month (`min(day, range.count)`) and `calendar.date(byAdding: .day, value: ...)` for `daysAfterStatement`. Validate `account.type == .creditCard` and non-nil `statementDay`.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/LedgerCore --filter CreditCardCycleCalculatorTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): add credit card billing cycle and interest-free calculator"
```

---

### Task 4: Core Transactions Engine (Splits, Partial Refunds, AA/Reimbursement & Write-off)

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Models/TransactionModels.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Repositories/TransactionRepository.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/TransactionRepositoryTests.swift`

**Interfaces:**
- Consumes: `DatabaseManager`, `AccountRepository`, `SyncOutboxWriter`
- Produces:
  - `TransactionRepository.createExpense(_ input: CreateExpenseInput) throws -> TransactionDetail`
  - `TransactionRepository.createIncome(_ input: CreateIncomeInput) throws -> Transaction`
  - `TransactionRepository.createTransfer(_ input: CreateTransferInput) throws -> Transaction`
  - `TransactionRepository.createRefund(_ input: CreateRefundInput) throws -> Transaction` (fields: `parentTransactionID`, `parentSplitID: UUID?`, `accountID`, `amountMinor`, `reimbursableOffsetMinor: Int64?`, `allowOverRefund: Bool = false`, `occurredAtMs`, `note`, `actorID`)
  - `TransactionRepository.settleReimbursements(_ input: SettleReimbursementsInput) throws -> Transaction` (`allocations: [(expenseID: UUID, settledMinor: Int64)]`)
  - `TransactionRepository.writeOffReimbursement(expenseID: UUID, amountMinor: Int64?, writtenOffAtMs: Int64, actorID: UUID) throws -> Transaction`
  - `TransactionRepository.softDeleteTransaction(id: UUID, actorID: UUID) throws`
  - `TransactionRepository.fetchLedgerTransactions(ledgerID: UUID, fromMs: Int64?, toMs: Int64?) throws -> [TransactionDetail]`
  - `TransactionRepository.listPendingReimbursements(ledgerID: UUID) throws -> [PendingReimbursementItem]`

- [ ] **Step 1: Write failing `TransactionRepositoryTests.swift`**

Write tests pinning every accounting rule in spec §5.2–§5.3:
- `splitExpenseWithPerSplitReimbursableUpdatesBalancesAndValidatesSum`: ¥800 split into Hotel ¥600 (reimbursable ¥600) + Water ¥200 (reimbursable ¥0) → debit card `-80000`, `receivable` `+60000`, net worth `-20000`; mismatched split sum throws `TransactionValidationError.splitSumMismatch`.
- `partialRefundsOffsetOriginalAndRejectOverRefundUnlessAllowed` (**Review Focus #2**): ¥100 expense, refund ¥30 + refund ¥40 succeeds (net paid ¥30); refunding another ¥40 with `allowOverRefund: false` throws `TransactionValidationError.overRefundRequiresConfirmation` and leaves balances untouched; passing `allowOverRefund: true` succeeds. Refunding an `income` or soft-deleted expense throws `TransactionValidationError.invalidRefundTarget`.
- `refundOnReimbursableExpenseOffsetsReceivableFirstByDefault`: ¥300 expense with ¥200 reimbursable receives ¥150 refund (`reimbursableOffsetMinor: nil`) → defaults to offsetting ¥150 of reimbursable (`receivable` drops from ¥200 to ¥50); passing explicit `reimbursableOffsetMinor: 5000` reduces `receivable` by ¥50 and personal spend by ¥100.
- `batchReimbursementSettlementAndWriteOff`: two pending expenses (¥200 + ¥150) settled in one ¥300 company payout (¥200 + ¥100) transitions first to `.settled` and second to `.partial` (`receivable` = ¥50); calling `writeOffReimbursement` on second transitions it to `.writtenOff`, drops `receivable` to `0`, and records `written_off_minor = 5000`.
- `transferExcludesPrincipalFromSpendAndDeductsFee`: transfer ¥5000 with ¥5 fee moves ¥5000 to destination, deducts ¥5005 from source, net worth drops by exactly ¥5.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/LedgerCore --filter TransactionRepositoryTests`
Expected: FAIL.

- [ ] **Step 3: Implement `TransactionModels.swift` and `TransactionRepository.swift`**

Enforce all validations inside `dbWriter.write` transactions and append `sync_outbox` records for every created/updated/soft-deleted `transaction`, `transaction_split`, and `reimbursement_link`. Reject cross-ledger account references (all referenced accounts & parent transactions must share the same `ledger_id`).

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/LedgerCore --filter TransactionRepositoryTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): implement transaction repository with splits, refunds, reimbursements, and write-offs"
```

---

### Task 5: Salary Profile & Monthly Salary Slip Engine

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Models/SalaryModels.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Repositories/SalaryRepository.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/SalaryRepositoryTests.swift`

**Interfaces:**
- Consumes: `DatabaseManager`, `AccountRepository`, `SyncOutboxWriter`
- Produces:
  - `SalaryRepository.saveProfile(_ profile: SalaryProfile) throws -> SalaryProfile` (rejects non-personal ledger)
  - `SalaryRepository.activeProfile(ledgerID: UUID) throws -> SalaryProfile?`
  - `SalaryRepository.recordSalarySlip(_ input: RecordSalarySlipInput) throws -> SalarySlipResult` (writes `salary_records` + linked `salary_credit` for net pay + optional `salary_credit` for personal+company housing fund)
  - `SalaryRepository.updateSalarySlip(recordID: UUID, input: RecordSalarySlipInput) throws -> SalarySlipResult`
  - `SalaryRepository.softDeleteSalarySlip(recordID: UUID, actorID: UUID) throws`
  - `SalaryRepository.annualSummary(ledgerID: UUID, year: Int) throws -> AnnualCompensationSummary`
  - `SalaryRepository.needsCurrentMonthSlip(ledgerID: UUID, referenceDate: Date, calendar: Calendar) throws -> Bool`

- [ ] **Step 1: Write failing `SalaryRepositoryTests.swift`**

Write tests:
- `recordSalarySlipSplitsNetPayAndHousingFundAtomically`: gross ¥20,000 + bonus ¥2,000, tax ¥1,500, social security ¥1,800, personal housing fund ¥2,000, company housing fund ¥2,000 → `netPayMinor == 1670000` credited to salary debit card; `400000` credited to housing fund account.
- `editAndDeleteSalarySlipCascadeTransactionsWithoutLeakingPrivateOutbox` (**Review Focus #3**): updating bonus from ¥2,000 to ¥5,000 updates `salary_records` and updates linked `salary_credit` amount cleanly (no duplicate credit); soft-deleting slip soft-deletes both linked `salary_credit` transactions so account balances return to `0`; querying `sync_outbox` confirms zero rows with `entity_type` matching salary tables.
- `annualSummaryAggregatesGrossTaxSocialSecurityHousingFundAndNetPay` and `needsCurrentMonthSlipTriggersOnOrAfterPayday`.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/LedgerCore --filter SalaryRepositoryTests`
Expected: FAIL.

- [ ] **Step 3: Implement `SalaryModels.swift` and `SalaryRepository.swift`**

Compute `netPayMinor = grossMinor + bonusMinor + allowanceMinor - taxMinor - socialSecurityMinor - housingFundPersonalMinor - otherDeductionMinor` and reject negative `netPayMinor`. Enforce personal-ledger check on `salary_profiles`/`salary_records`. Write linked `salary_credit` rows with `salary_record_id` and `salary_component` (`net_pay` vs `housing_fund`, defined in Task 1's v1 schema) so `InsightsService` distinguishes disposable cash income vs housing fund deterministically.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/LedgerCore --filter SalaryRepositoryTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): add salary profiles, monthly salary slips, and annual compensation summary"
```

---

### Task 6: Insights, Budgets & Reporting Query Service

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Models/ReportModels.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Repositories/BudgetRepository.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Services/InsightsService.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/InsightsServiceTests.swift`

**Interfaces:**
- Consumes: `DatabaseManager`, `TransactionRepository`, `SalaryRepository`, `AccountRepository`
- Produces:
  - `RefundAttributionMode: String, Sendable` (`byOccurrenceMonth`, `byOriginalExpenseMonth`)
  - `BudgetRepository.upsertBudget(_ budget: Budget, actorID: UUID) throws`
  - `BudgetRepository.listBudgets(ledgerID: UUID, yearMonth: String) throws -> [Budget]`
  - `InsightsService.monthlySummary(ledgerID: UUID, year: Int, month: Int, refundMode: RefundAttributionMode) throws -> MonthlySummary` (`netExpenseMinor`, `disposableIncomeMinor`, `totalCompensationIncomeMinor`, `netCashFlowMinor`)
  - `InsightsService.categoryBreakdown(ledgerID: UUID, year: Int, month: Int, refundMode: RefundAttributionMode) throws -> [CategorySpendItem]`
  - `InsightsService.monthlyTrend(ledgerID: UUID, year: Int, refundMode: RefundAttributionMode) throws -> [MonthlySummary]`
  - `InsightsService.dailyHeatmap(ledgerID: UUID, year: Int, month: Int, refundMode: RefundAttributionMode) throws -> [DailySpendPoint]`
  - `InsightsService.budgetPace(ledgerID: UUID, year: Int, month: Int, referenceDate: Date, refundMode: RefundAttributionMode) throws -> BudgetPace?`
  - `InsightsService.investmentPnL(ledgerID: UUID, fromMs: Int64, toMs: Int64) throws -> InvestmentPnLSummary`

- [ ] **Step 1: Write failing `InsightsServiceTests.swift`**

Write tests:
- `crossMonthRefundRespectsAttributionModeToggle`: ¥500 Clothing expense on 2026-04-28, ¥200 refund on 2026-05-03:
  - `.byOccurrenceMonth`: April net expense `50000`, May net expense `-20000`.
  - `.byOriginalExpenseMonth`: April net expense `30000`, May net expense `0`.
- `categoryBreakdownUnfoldsSplitsExcludesReimbursableAndIncludesWriteOff`: ¥800 split (Hotel ¥600 reimbursable + Dining ¥200 personal) → Dining `20000`, Hotel `0`; after writing off ¥100 of Hotel, Hotel becomes `10000`.
- `disposableIncomeExcludesHousingFundWhileTotalCompensationIncludesIt`: salary net pay ¥16,700 + housing fund ¥4,000 → `disposableIncomeMinor == 1670000`, `totalCompensationIncomeMinor == 2070000`.
- `budgetPaceAndInvestmentPnLExcludeBalanceCalibration`: `calibration` +¥500 and `valuationChange` +¥300 never affect `netExpenseMinor` or `budgetPace.spentMinor`, while `investmentPnL.totalValuationDeltaMinor == 30000`.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/LedgerCore --filter InsightsServiceTests`
Expected: FAIL.

- [ ] **Step 3: Implement `ReportModels.swift`, `BudgetRepository.swift`, and `InsightsService.swift`**

Ensure transfer `fee_minor > 0` counts under the "手续费" category in net expense while transfer principal is strictly excluded. Compute `elapsedMonthRatio` cleanly from `referenceDate` vs days in that month (clamped `0...1`).

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/LedgerCore --filter InsightsServiceTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): add budget repository and insights reporting service"
```

---

### Task 7: `SyncEngineProtocol`, `.jizhangbackup` Verified Snapshot Service & CSV/JSON Export

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Sync/SyncEngineProtocol.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Backup/BackupService.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/BackupServiceTests.swift`

**Interfaces:**
- Consumes: `DatabaseManager`, `TransactionRepository`, `AccountRepository`, `CryptoKit`
- Produces:
  - `SyncAdapter` protocol (`adapterID`, `push(ledgerID:changes:)`, `pull(ledgerID:since:)`) + `LocalOnlySyncAdapter`
  - `BackupManifest: Codable, Sendable` (`formatVersion`, `createdAtMs`, `appSchemaVersion`, `ledgerCount`, `transactionCount`, `sqliteSHA256`, `jsonSHA256`)
  - `BackupService.createSnapshot(db: DatabaseManager, destinationFolder: URL, filenamePrefix: String = "jizhang") throws -> URL` (writes `.jizhangbackup` directory containing `database.sqlite`, `export.json`, `manifest.json`)
  - `BackupService.rotateSnapshots(in folder: URL, keepNewest: Int = 10) throws`
  - `BackupService.verifyBackup(at bundleURL: URL) throws -> BackupManifest`
  - `BackupService.restoreBackup(from bundleURL: URL, to liveDatabaseURL: URL, backupsDirectory: URL) throws -> BackupManifest` (verifies SHA-256 + SQLite integrity check first; stages backup of current live DB; atomically replaces live DB only after verification passes)
  - `BackupService.exportCSV(db: DatabaseManager, ledgerID: UUID) throws -> Data` (UTF-8 BOM so Excel/Numbers opens Chinese cleanly)
  - `BackupService.exportJSON(db: DatabaseManager, ledgerID: UUID) throws -> Data`

- [ ] **Step 1: Write failing `BackupServiceTests.swift`**

Write tests:
- `snapshotVerifyAndRestoreRoundTripPreservesAllData`: create ledger, account, split expense, salary slip → `createSnapshot` → mutate live DB → `restoreBackup` → reopen `DatabaseManager` and assert exact original balances and transaction counts.
- `restoreRejectsTamperedOrMissingFilesWithoutTouchingLiveDB` (**Review Focus #4**):
  - Flip 1 byte in `database.sqlite` inside `.jizhangbackup` → `restoreBackup` throws `BackupError.checksumMismatch`, live DB remains intact with original rows.
  - Delete `database.sqlite` → throws `BackupError.missingPayload`, live DB untouched.
- `rotateSnapshotsKeepsNewestTenOnly`: create 12 timestamped `.jizhangbackup` bundles → `rotateSnapshots(keepNewest: 10)` leaves exactly the 10 newest.
- `csvAndJsonExportProduceValidUTF8WithChineseHeaders`: assert CSV starts with UTF-8 BOM (`0xEF 0xBB 0xBF`), contains expected headers and formatted decimal amounts (`12.34`), and JSON decodes cleanly.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/LedgerCore --filter BackupServiceTests`
Expected: FAIL.

- [ ] **Step 3: Implement `SyncEngineProtocol.swift` and `BackupService.swift`**

Use GRDB online `backup(to:)` for consistent hot SQLite snapshots (never raw file copy of WAL-mode SQLite!). Compute SHA-256 with `CryptoKit.SHA256`. On restore, run `PRAGMA integrity_check` on the extracted candidate SQLite before swapping via `FileManager.replaceItemAt`.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --package-path Packages/LedgerCore --filter BackupServiceTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): add sync protocol stub, SHA-256 verified backup/restore, and CSV/JSON export"
```

---

### Task 8: Native iOS 26 Xcode Project Scaffold, App Container & External Backup Coordinator

**Files:**
- Modify: `.gitignore` (ignore Xcode `xcuserdata/`, `DerivedData/`, `.swiftpm/`, `.build/`)
- Create: `JiZhang.xcodeproj/project.pbxproj`
- Create: `App/JiZhangApp/Info.plist`
- Create: `App/JiZhangApp/JiZhangApp.swift`
- Create: `App/JiZhangApp/AppEnvironment.swift`
- Create: `App/JiZhangApp/ExternalBackupCoordinator.swift`
- Create: `App/JiZhangApp/RootTabView.swift`

**Interfaces:**
- Consumes: `LedgerCore` (`DatabaseManager`, all repositories, `InsightsService`, `BackupService`)
- Produces:
  - `@Observable @MainActor final class AppEnvironment` exposing `activeLedgerID`, `localUserID`, all repositories/services, `refreshToken` (incremented on mutations so SwiftUI views refresh cleanly), `launchToQuickEntry: Bool`, `externalBackupCoordinator: ExternalBackupCoordinator`
  - `ExternalBackupCoordinator`: stores user-chosen external directory Security-Scoped Bookmark in `UserDefaults`, writes rotated `.jizhangbackup` via `NSFileCoordinator` on `scenePhase == .background` when `lastMutationAtMs > lastBackupAtMs`, tracks stale bookmark alert state and 6-day re-sign backup reminder (`daysSinceLastBackup >= 6`).

- [ ] **Step 1: Update `.gitignore` and create `JiZhang.xcodeproj` + `App/JiZhangApp/` shell files**

Configure `JiZhang.xcodeproj` with:
- `IPHONEOS_DEPLOYMENT_TARGET = 26.0`, `SWIFT_VERSION = 6.0`, `TARGETED_DEVICE_FAMILY = "1"` (iPhone), `CODE_SIGN_STYLE = Automatic`, **no entitlements file** (no CloudKit, no App Groups).
- Local Swift Package reference (`XCLocalSwiftPackageReference`) pointing to `Packages/LedgerCore` and linking product `LedgerCore`.
- `Info.plist` configuring `UTExportedTypeDeclarations` for `.jizhangbackup` (`com.local.jizhang.backup` conforming to `com.apple.package` / `public.directory`) and `CFBundleDisplayName = 记账`.
- `RootTabView` with 4 placeholder tabs (`明细`, `资产`, `洞察`, `我的`) wired to `AppEnvironment`.

- [ ] **Step 2: Build app for iOS Simulator to verify project & SPM integration**

Run: `xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' build`
Expected: `** BUILD SUCCEEDED **` with zero Swift 6 concurrency errors.

- [ ] **Step 3: Commit**

```bash
git add .gitignore JiZhang.xcodeproj App/JiZhangApp
git commit -m "feat(app): scaffold iOS 26 Xcode project, AppEnvironment, and external backup coordinator"
```

---

### Task 9: Calculator Expression Evaluator, Kapi-Style Quick Entry Sheet & Ledger Tab

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Services/ExpressionEvaluator.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/ExpressionEvaluatorTests.swift`
- Create: `App/JiZhangApp/Features/QuickEntry/CalculatorKeypadView.swift`
- Create: `App/JiZhangApp/Features/QuickEntry/SplitEditorView.swift`
- Create: `App/JiZhangApp/Features/QuickEntry/QuickEntrySheet.swift`
- Create: `App/JiZhangApp/Features/Ledger/MonthlySummaryCard.swift`
- Create: `App/JiZhangApp/Features/Ledger/TransactionRowView.swift`
- Create: `App/JiZhangApp/Features/Ledger/TransactionDetailSheet.swift`
- Create: `App/JiZhangApp/Features/Ledger/LedgerTabView.swift`
- Modify: `App/JiZhangApp/RootTabView.swift` (wire `LedgerTabView` + floating `+` / launch-to-entry trigger)

**Interfaces:**
- Consumes: `AppEnvironment`, `TransactionRepository`, `AccountRepository`, `LedgerRepository`, `SalaryRepository`, `InsightsService`, `Money`
- Produces:
  - `ExpressionEvaluator.evaluateToMinorUnits(_ expression: String, requirePositive: Bool = false) -> Result<Int64, ExpressionError>` (supports `+`, `-`, `×`/`*`, `÷`/`/`, standard operator precedence, exact `Decimal` math; when `requirePositive == true`, rejects `<= 0`)
  - Complete interactive Ledger Tab + Quick Entry Sheet covering all 6 daily modes (支出 / 收入 / 转账 / 退款 / 报销 / 发薪) + time-of-day category ordering + tactile keypad + split editor + swipe/detail actions (refund, reimburse/write-off, delete).

- [ ] **Step 1: Write failing `ExpressionEvaluatorTests.swift`**

```swift
@Test func evaluatesValidArithmeticExpressionsExactly() throws {
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("15+22-5").get() == 3200)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("12.5×3").get() == 3750)
    #expect(try ExpressionEvaluator.evaluateToMinorUnits("100÷4+0.5").get() == 2550)
}

@Test func rejectsMalformedAndDangerousExpressions() { // Review Focus #5
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("15+").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("100÷0").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("12.3.4").get() }
    #expect(throws: ExpressionError.self) { _ = try ExpressionEvaluator.evaluateToMinorUnits("10-20", requirePositive: true).get() }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/LedgerCore --filter ExpressionEvaluatorTests`
Expected: FAIL.

- [ ] **Step 3: Implement `ExpressionEvaluator.swift` and run unit tests**

Implement recursive-descent / shunting-yard parser using `Decimal` (no `NSExpression`, which throws Obj-C exceptions on malformed input!).
Run: `swift test --package-path Packages/LedgerCore --filter ExpressionEvaluatorTests`
Expected: PASS.

- [ ] **Step 4: Implement Quick Entry Sheet and Ledger Tab views**

Build:
- `CalculatorKeypadView`: 4x4 grid with `+ - × ÷`, `⌫`, `再记一笔`, `完成`, `UIImpactFeedbackGenerator` light haptic tap.
- `QuickEntrySheet`: 6-mode segmented control, time-of-day smart category ordering (morning 05-10 prioritizes 餐饮/交通; lunch/dinner prioritizes 餐饮), expandable controls for Account, Split (`SplitEditorView` with per-split `reimbursable`), AA/Reimbursable amount, Refund parent selector, Note.
- `LedgerTabView`: Monthly summary card (net expense, disposable income, budget pace bar), payday Salary Slip confirmation banner when `needsCurrentMonthSlip == true`, daily grouped cards with badges (`拆单`, `已退 ¥X / 净付 ¥Y`, `待报销`, `转账`, `工资`), swipe actions + `TransactionDetailSheet`.

- [ ] **Step 5: Build iOS Simulator target to verify compilation**

Run: `xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' build`
Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 6: Commit**

```bash
git add Packages/LedgerCore App/JiZhangApp
git commit -m "feat(app): add ExpressionEvaluator, QuickEntrySheet, and Ledger tab"
```

---

### Task 10: Assets Tab (Credit Cards & Salary Slips), Insights Tab & Settings/Backup Center

**Files:**
- Create: `App/JiZhangApp/Features/Assets/AccountFormSheet.swift`
- Create: `App/JiZhangApp/Features/Assets/BalanceCalibrationSheet.swift`
- Create: `App/JiZhangApp/Features/Assets/ReimbursementSettlementSheet.swift`
- Create: `App/JiZhangApp/Features/Assets/SalaryProfileSheet.swift`
- Create: `App/JiZhangApp/Features/Assets/SalarySlipConfirmationSheet.swift`
- Create: `App/JiZhangApp/Features/Assets/AssetsTabView.swift`
- Create: `App/JiZhangApp/Features/Insights/InsightsTabView.swift`
- Create: `App/JiZhangApp/Features/Settings/LedgerSwitcherSheet.swift`
- Create: `App/JiZhangApp/Features/Settings/BackupCenterView.swift`
- Create: `App/JiZhangApp/Features/Settings/SettingsTabView.swift`
- Modify: `App/JiZhangApp/RootTabView.swift` (wire `AssetsTabView`, `InsightsTabView`, `SettingsTabView`)

**Interfaces:**
- Consumes: `AppEnvironment`, `AccountRepository`, `CreditCardCycleCalculator`, `TransactionRepository`, `SalaryRepository`, `InsightsService`, `BudgetRepository`, `BackupService`, `ExternalBackupCoordinator`
- Produces: Complete Phase 1 user experience across all 4 tabs.

- [ ] **Step 1: Implement Assets Tab & Account/Credit Card/Reimbursement/Salary sheets**

- `AssetsTabView`: Net worth hero card (assets, liabilities, net worth, highlighted pending receivables card tapping into `ReimbursementSettlementSheet` supporting multi-expense batch settlement and write-off).
- Grouped accounts list: Credit cards render `CreditCardCycleSummary` badges (本期已出账单, 未出账单, 今日消费免息 X 天, 还款倒计时); quick actions for Transfer/Repayment, `BalanceCalibrationSheet` (supporting both `calibration` and `investmentManual` `valuationChange`), and Salary Slip entry (`SalaryProfileSheet` + `SalarySlipConfirmationSheet`).

- [ ] **Step 2: Implement Insights Tab (`Swift Charts`)**

- `InsightsTabView`: Month/Year switcher + **Cross-month refund attribution toggle** (`按发生月冲减` vs `归属原消费月`), `Swift Charts` monthly bar/line trend, category breakdown chart/list, daily spend calendar heatmap, budget pace gauge (with inline monthly budget editor), investment `valuationChange` P&L card, and annual salary/tax/housing-fund card.

- [ ] **Step 3: Implement Settings, Ledger Switcher & Backup Center**

- `SettingsTabView`: Active ledger switcher (`LedgerSwitcherSheet`, showing personal ledger + ability to create local or `sharedReserved` ledger with "同步接口已就绪（本地占位）" status), "启动直达记账键盘" toggle, Salary Profile entry, and `BackupCenterView`.
- `BackupCenterView`: Bind/re-authorize external folder in Files (`fileImporter` `.folder` → `ExternalBackupCoordinator`), view last backup timestamp & 6-day re-sign reminder banner, 1-tap manual `.jizhangbackup` export (`fileExporter`), 1-tap restore with `BackupService.verifyBackup` dry-run preview alert before replacing DB, and permanent free full CSV / JSON export.

- [ ] **Step 4: Run full `LedgerCore` test suite + Simulator build & launch verification**

Run:
```bash
swift test --package-path Packages/LedgerCore && \
xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' build
```
Expected: All `LedgerCore` unit tests PASS and Xcode build succeeds (`** BUILD SUCCEEDED **`). Also install and launch the built `.app` in the booted `iPhone 18 Pro Max` simulator (`xcrun simctl install booted ... && xcrun simctl launch booted ...`) to confirm clean launch without crash.

- [ ] **Step 5: Commit**

```bash
git add App/JiZhangApp
git commit -m "feat(app): complete Assets, Insights, and Settings/Backup tabs for Phase 1 MVP"
```
