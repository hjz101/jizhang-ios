# Phase 3 Insights Enhancement & Couple-Sharing Sync Contract Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver Phase 3 of `JiZhang` — recurring bills & subscription auto-detection radar (`RecurringRuleRepository`), high-spend anomaly detection & MoM/YoY/annual period review analytics (`InsightsService`), bidirectional couple-sharing `SyncEngineProtocol` state machine with LWW conflict archiving and dual-device mock integration tests (`SyncEngine`, `InMemorySyncRelay`, `MockSyncAdapter`), and Liquid Glass UI across Insights and Settings.

**Architecture:** All domain models, recurring bill scheduling & subscription cadence detection, anomaly & review calculations, and the bidirectional sync engine / conflict resolution state machine live in `Packages/LedgerCore` (unit-testable on macOS via `swift test`), reusing existing v1–v3 SQLite tables (`recurring_rules`, `sync_outbox`, `sync_cursors`, `sync_conflicts`) without requiring a schema migration. `App/JiZhangApp` exposes the Phase 3 repositories/engine through `AppEnvironment` and adds Liquid Glass UI views for Recurring Bills Radar, Period Review & Anomalies, and Sync Status / Conflict Resolution.

**Tech Stack:** Swift 6.4, SwiftUI (iOS 26 Liquid Glass), Swift Charts, GRDB.swift (`7.0.0+`), Foundation. Zero new SPM dependencies.

**Spec:** `docs/superpowers/specs/2026-12-24-ios-bookkeeping-design.md` (§4.2, §6, §8, §9)

## Global Constraints

- Minimum deployment target: **iOS 26.0** (app target); `Packages/LedgerCore` supports `.iOS(.v26)` and `.macOS(.v15)` so `swift test` runs natively on macOS.
- Signing: **Free Apple Personal Team** — zero CloudKit/iCloud container entitlements, zero App Groups, zero APNs push. All `AppIntents` execute strictly in-process inside the main app.
- Privacy: 100% local offline by default. Default sync adapter remains `LocalOnlySyncAdapter` (zero network calls); BYOK LLM remains disabled by default with API keys strictly in OS Keychain.
- Money precision: All stored/computed monetary values use `Int64` minor units (fen) and `Decimal` ratios — **never `Double` or `Float`** for monetary storage or math (only Swift Charts presentation bridge at view level if needed).
- Couple-sharing isolation (1A): Private/device-local tables (`salary_profiles`, `salary_records`, `import_batches`, `merchant_category_rules`, `pending_inbox_items`, `bank_mapping_templates`, `sync_cursors`, `sync_conflicts`) NEVER write to `sync_outbox` and NEVER replicate across devices.
- Visual language: All new UI views must use the iOS 26 card-based Liquid Glass system (`LiquidGlassBackground`, `cardContainerStyle`, `GlassEffectContainer`, `.glassEffect`).
- Dependencies: Add **zero** new SPM packages.

## Review Focus

1. **Month-end recurring date drift & atomic due-bill posting**: Monthly recurring rules anchored on day 29/30/31 (e.g., Jan 31) must clamp cleanly to Feb 28 (or Feb 29 in leap years), Mar 31, Apr 30 without skipping months, and `postDueRule` must atomically create the transaction, advance `next_due_at`, and emit both `.transaction` and `.recurringRule` rows to `sync_outbox` (pinned in Task 1).
2. **Anomaly & review math under refunds, reimbursables & cross-year boundaries**: Fully refunded or 100%-reimbursable expenses must never trigger false high-spend anomalies; January MoM deltas must compare against December of `year - 1`; zero-income or zero-baseline months must yield `nil` ratios without division-by-zero crashes (pinned in Task 2).
3. **Bidirectional sync ping-pong loops & out-of-order FK safety**: Applying remote changes pulled from a partner device must NEVER emit new `sync_outbox` rows (preventing infinite sync echoes) and must apply entities in FK-safe topological order (`ledger` → `ledgerMember` → `account` → `category` → `budget` → `recurringRule` → parent `transaction` → child refund `transaction` → `transactionSplit` → `reimbursementLink`) even when remote batches arrive shuffled (pinned in Task 3).
4. **Deterministic LWW conflict resolution & strict ledger/privacy isolation**: Concurrent offline edits on two devices must converge to the identical winning state via `(updatedAt, updatedBy)` LWW, archive the losing snapshot into `sync_conflicts`, allow `.restoreDiscardedSnapshot` to propagate back to the partner, and strictly block private tables and cross-ledger records from crossing ledgers or devices (pinned in Task 3).
5. **Outbox durability on push failure & seed-entity payload completeness**: When `SyncAdapter.push` throws an error, `sync_outbox` rows must remain unsynced with incremented `attempt_count` and recorded `last_error` so retries succeed without duplicate apply; bootstrap & seeded `Ledger`/`LedgerMember`/`Account`/`Category` outbox rows must contain full `Codable` JSON so a partner device can hydrate a shared ledger cleanly (pinned in Task 3).

---

## File Structure

- `Packages/LedgerCore/Sources/LedgerCore/`
  - `Models/RecurringModels.swift` — `RecurringFrequency`, `RecurringRuleKind`, `RecurringRule`, `CreateRecurringRuleInput`, `UpdateRecurringRuleInput`, `UpcomingRecurringBill`, `DetectedSubscriptionCandidate`, `RecurringRepositoryError`.
  - `Repositories/RecurringRuleRepository.swift` — Recurring rule CRUD (with `.recurringRule` outbox writes), upcoming bills radar, atomic `postDueRule` (transaction + date advance), and 6-month merchant cadence subscription auto-detection.
  - `Models/ReportModels.swift` — Extend with `SpendingAnomaly`, `CategoryDeltaItem`, `MonthlyReviewSummary`, `AnnualReviewSummary`.
  - `Services/InsightsService.swift` — Extend with `detectAnomalies`, `monthlyReview`, and `annualReview`.
  - `Database/DatabaseManager.swift` — Emit full `Codable` JSON payloads (`encodeSyncPayload`) in `seedDefaultPersonalLedger` and `seedDefaultCategories` outbox writes so seeded entities deserialize cleanly on remote sync.
  - `Sync/SyncEngineProtocol.swift` — Extend with `SyncCursor`, `SyncConflict`, `SyncCycleSummary`, `SyncConflictResolutionChoice`, `SyncEngineError`, and `SyncEngineProtocol`.
  - `Sync/SyncEngine.swift` — Concrete `SyncEngine` state machine (outbox push with retry metadata, FK-ordered remote pull/apply without outbox echo, deterministic LWW + `sync_conflicts` archival, and conflict resolution).
  - `Sync/InMemorySyncRelay.swift` — Thread-safe `actor InMemorySyncRelay` + `MockSyncAdapter` for dual-device integration tests and offline on-device contract self-checks.
- `Packages/LedgerCore/Tests/LedgerCoreTests/`
  - `RecurringAndAnomalyTests.swift` — Tests for Tasks 1 & 2 (recurring CRUD, month-end/leap-year clamping, atomic `postDueRule`, subscription detection, anomaly detection, MoM/YoY/annual reviews).
  - `SyncEngineIntegrationTests.swift` — Tests for Task 3 (full dual-device sync contract, shuffled FK apply, ping-pong echo guard, concurrent LWW conflict archival & restore, push failure retry, private-table & cross-ledger isolation).
- `App/JiZhangApp/`
  - `AppEnvironment.swift` — Expose `recurringRuleRepository` and `syncEngine`.
  - `Features/Insights/RecurringRulesView.swift` — Liquid Glass recurring bills & detected subscription candidates manager.
  - `Features/Insights/InsightsTabView.swift` — Add 固定支出与订阅雷达, 月度/年度同比复盘, and 异常高额消费提示 cards.
  - `Features/Settings/SyncStatusView.swift` — Liquid Glass shared-ledger sync status, pending outbox & cursor overview, `sync_conflicts` resolution UI, and offline dual-device contract self-check.
  - `Features/Settings/SettingsTabView.swift` & `Features/Settings/LedgerSwitcherSheet.swift` — Wire `SyncStatusView` entry with unresolved-conflict badge and sync-ready indicator.

---

### Task 1: `RecurringRule` Models, `RecurringRuleRepository` & Subscription Auto-Detection

**Files:**
- Create: `Packages/LedgerCore/Sources/LedgerCore/Models/RecurringModels.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Repositories/RecurringRuleRepository.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/RecurringAndAnomalyTests.swift`

**Interfaces:**
- Consumes: `DatabaseManager`, `TransactionRepository` (internal `createExpense(in:_:)`, `createIncome(in:_:)`, `createTransfer(in:_:)`), `SyncOutboxWriter`, `encodeSyncPayload`, `Account`, `Category`, `Transaction`
- Produces:
  - `RecurringFrequency: String, Codable, Sendable, CaseIterable` (`daily`, `weekly`, `monthly`, `yearly`)
  - `RecurringRuleKind: String, Codable, Sendable, CaseIterable` (`expense`, `income`, `transfer`, `salaryCredit = "salary_credit"`)
  - `RecurringRule: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable` (table `"recurring_rules"`, `.uppercaseString` UUID strategy, exact SQLite columns from `DatabaseManager.swift:678-699`)
  - `UpcomingRecurringBill: Sendable, Equatable, Identifiable` (`rule`, `daysUntilDue`, `isOverdue`)
  - `DetectedSubscriptionCandidate: Sendable, Equatable, Identifiable` (`id`, `merchantDisplay`, `normalizedKey`, `suggestedFrequency`, `medianAmountMinor`, `occurrenceCount`, `lastOccurredAt`, `estimatedNextDueAt`, `suggestedAccountID`, `suggestedCategoryID`)
  - `RecurringRuleRepository`:
    - `listRules(ledgerID: UUID, includeInactive: Bool = true, includeDeleted: Bool = false) throws -> [RecurringRule]`
    - `createRule(_ input: CreateRecurringRuleInput) throws -> RecurringRule`
    - `updateRule(_ input: UpdateRecurringRuleInput) throws -> RecurringRule`
    - `setRuleActive(id: UUID, isActive: Bool, actorID: UUID) throws -> RecurringRule`
    - `softDeleteRule(id: UUID, actorID: UUID) throws`
    - `upcomingBills(ledgerID: UUID, withinDays: Int = 30, referenceDate: Date = Date()) throws -> [UpcomingRecurringBill]`
    - `postDueRule(id: UUID, actorID: UUID, occurredAt: Int64? = nil) throws -> (transaction: Transaction, updatedRule: RecurringRule)`
    - `detectSubscriptionCandidates(ledgerID: UUID, referenceDate: Date = Date()) throws -> [DetectedSubscriptionCandidate]`

- [ ] **Step 1: Write failing tests in `Packages/LedgerCore/Tests/LedgerCoreTests/RecurringAndAnomalyTests.swift`**

Cover:
1. `recurringRuleCRUDAndOutboxEmission` — create/update/toggle/softDelete emit `.recurringRule` outbox rows with full `RecurringRule` JSON; validates non-empty title, `amountMinor > 0`, `intervalCount >= 1`, active non-receivable account in same ledger, transfer requires distinct counterparty account, category matches direction.
2. `postDueRuleAdvancesMonthEndAndLeapYearCleanly` — monthly rule on `2026-01-31` advances to `2026-02-28`, and in leap year `2024-01-31` advances to `2024-02-29`; atomically posts transaction matching rule kind (`.expense` / `.income` / `.transfer`), updates account balance, bumps `syncVersion`, and emits both `.transaction` and `.recurringRule` outbox rows (Review Focus #1).
3. `upcomingBillsFiltersWindowAndFlagsOverdue` — returns active non-deleted rules due on or before `referenceDate + withinDays`, sorted by `nextDueAt ASC`, flagging `isOverdue == true` when `nextDueAt < startOfToday`.
4. `detectSubscriptionCandidatesFindsMonthlyAndWeeklyAndExcludesTrackedOrNoisy` — detects recurring monthly (25–35 day gap, >=2 occurrences, <=10% amount variance) and weekly (6–8 day gap) expenses (e.g., iCloud ¥21, 房租 ¥4500), ignores one-off or wildly varying merchants, ignores soft-deleted/fully refunded rows, and excludes merchants already covered by an active `RecurringRule` title.

- [ ] **Step 2: Run targeted tests to verify RED**

Run: `swift test --package-path Packages/LedgerCore --filter RecurringAndAnomalyTests`
Expected: FAIL (types not defined).

- [ ] **Step 3: Implement `RecurringModels.swift` and `RecurringRuleRepository.swift`**

- Use `Calendar(identifier: .gregorian)` with exact date-component addition (`Calendar.date(byAdding:)`) for `.daily`/`.weekly`/`.monthly`/`.yearly` so month-end dates clamp naturally (Jan 31 + 1 month → Feb 28/29).
- In `postDueRule`: reject `.salaryCredit` with `RecurringRepositoryError.unsupportedAutoPostKind(.salaryCredit)` (salary slips require tax/housing-fund confirmation via `SalaryRepository`); reject inactive or deleted rules.
- In `detectSubscriptionCandidates`: scan last 185 days of non-deleted `.expense` transactions; normalize merchant/note (trim, lowercase, strip whitespace); skip fully refunded expenses; compute median `Int64` minor units using integer math (no `Double`/`Float` money math) and check variance via `Decimal` (`abs(amount - median) * 10 <= median`).

- [ ] **Step 4: Run targeted tests to verify GREEN**

Run: `swift test --package-path Packages/LedgerCore --filter RecurringAndAnomalyTests`
Expected: PASS, 0 warnings.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore/Sources/LedgerCore/Models/RecurringModels.swift \
        Packages/LedgerCore/Sources/LedgerCore/Repositories/RecurringRuleRepository.swift \
        Packages/LedgerCore/Tests/LedgerCoreTests/RecurringAndAnomalyTests.swift
git commit -m "feat(core): add RecurringRuleRepository, due-bill posting, and subscription radar"
```

---

### Task 2: High-Spend Anomaly Detection & Monthly/Annual Period Review in `InsightsService`

**Files:**
- Modify: `Packages/LedgerCore/Sources/LedgerCore/Models/ReportModels.swift`
- Modify: `Packages/LedgerCore/Sources/LedgerCore/Services/InsightsService.swift`
- Modify: `Packages/LedgerCore/Tests/LedgerCoreTests/RecurringAndAnomalyTests.swift`

**Interfaces:**
- Consumes: `InsightsService` (`monthlySummary`, `categoryBreakdown`, `monthlyTrend`, `loadReportEvents`), `ReportModels`
- Produces:
  - `SpendingAnomaly: Sendable, Equatable, Identifiable` (`id: UUID`, `transactionID: UUID`, `merchantOrNote: String`, `categoryID: UUID?`, `categoryName: String`, `netAmountMinor: Int64`, `baselineMinor: Int64`, `multiple: Decimal`, `occurredAt: Int64`, `reason: String`)
  - `CategoryDeltaItem: Sendable, Equatable, Identifiable` (`id: String`, `categoryID: UUID?`, `categoryName: String`, `icon: String?`, `colorToken: String?`, `currentMinor: Int64`, `previousMinor: Int64`, `deltaMinor: Int64`, `deltaRatio: Decimal?`)
  - `MonthlyReviewSummary: Sendable, Equatable` (`year`, `month`, `currentSummary`, `previousMonthSummary`, `lastYearMonthSummary`, `momExpenseDeltaMinor`, `momExpenseDeltaRatio: Decimal?`, `yoyExpenseDeltaMinor`, `yoyExpenseDeltaRatio: Decimal?`, `savingRate: Decimal?`, `topCategoryChanges: [CategoryDeltaItem]`, `anomalies: [SpendingAnomaly]`)
  - `AnnualReviewSummary: Sendable, Equatable` (`year`, `totalNetExpenseMinor`, `totalDisposableIncomeMinor`, `totalCompensationIncomeMinor`, `netSavingsMinor`, `savingRate: Decimal?`, `previousYearNetExpenseMinor`, `yoyExpenseDeltaMinor`, `yoyExpenseDeltaRatio: Decimal?`, `peakExpenseMonth: MonthlySummary?`, `topCategories: [CategorySpendItem]`, `monthlySummaries: [MonthlySummary]`)
  - `InsightsService.detectAnomalies(ledgerID: UUID, year: Int, month: Int, refundMode: RefundAttributionMode) throws -> [SpendingAnomaly]`
  - `InsightsService.monthlyReview(ledgerID: UUID, year: Int, month: Int, refundMode: RefundAttributionMode) throws -> MonthlyReviewSummary`
  - `InsightsService.annualReview(ledgerID: UUID, year: Int, refundMode: RefundAttributionMode) throws -> AnnualReviewSummary`

- [ ] **Step 1: Append failing tests to `Packages/LedgerCore/Tests/LedgerCoreTests/RecurringAndAnomalyTests.swift`**

Cover:
1. `anomalyDetectionFlagsOutliersAndIgnoresRefundedOrReimbursableExpenses` — 4 normal dining expenses (~¥40 each) in prior months + 1 outlier dining expense (¥350) in current month triggers `SpendingAnomaly` with exact `Decimal` multiple; a ¥600 expense that is fully refunded or 100% reimbursable produces **zero** anomalies (Review Focus #2).
2. `monthlyReviewComputesJanToDecMoMYoYAndZeroIncomeSavingRateNil` — verifies Jan `year` compares MoM against Dec `year - 1` and YoY against Jan `year - 1`, ranks `topCategoryChanges` by `abs(deltaMinor)` descending, and returns `savingRate == nil` / `deltaRatio == nil` when denominator is `<= 0` (Review Focus #2).
3. `annualReviewAggregatesFullYearTopCategoriesPeakMonthAndYoY` — verifies annual net expense, disposable income, total compensation, net savings, saving rate, peak expense month, top categories, and YoY delta vs `year - 1`.

- [ ] **Step 2: Run targeted tests to verify RED**

Run: `swift test --package-path Packages/LedgerCore --filter RecurringAndAnomalyTests`
Expected: FAIL (methods/types not defined).

- [ ] **Step 3: Implement models in `ReportModels.swift` and analytics methods in `InsightsService.swift`**

- `detectAnomalies`:
  - Computes net personal expense per `.expense` transaction in `(year, month)` (subtracting `reimbursableMinor` and active child refunds, honoring `refundMode` for attribution and capping net personal amount at `>= 0`).
  - Baseline window: 6 calendar months immediately preceding `(year, month)`.
  - If the expense's category has `>= 3` baseline net personal expenses (`> 0`), `baseline = categoryMedian`; anomaly triggers when `netAmountMinor >= 20_000` (¥200 floor) AND `netAmountMinor >= baseline * 2` (`Decimal(netAmountMinor) / Decimal(baseline) >= 2`).
  - Otherwise, if overall baseline has `>= 3` net personal expenses, `baseline = overallMedian`; anomaly triggers when `netAmountMinor >= 20_000` AND `Decimal(netAmountMinor) / Decimal(baseline) >= Decimal(string: "2.5")!`.
  - Sort anomalies by `netAmountMinor DESC`, `occurredAt DESC`, `transactionID.uuidString ASC`.
- All ratio calculations use `Decimal` strictly; never `Double` or `Float`.

- [ ] **Step 4: Run targeted tests to verify GREEN**

Run: `swift test --package-path Packages/LedgerCore --filter RecurringAndAnomalyTests`
Expected: PASS, 0 warnings.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore/Sources/LedgerCore/Models/ReportModels.swift \
        Packages/LedgerCore/Sources/LedgerCore/Services/InsightsService.swift \
        Packages/LedgerCore/Tests/LedgerCoreTests/RecurringAndAnomalyTests.swift
git commit -m "feat(core): add spending anomaly detection and monthly/annual review insights"
```

---

### Task 3: Full-Record Seed Outbox Fix + `SyncEngine` State Machine, Conflict Archiving & Dual-Device Integration Tests

**Files:**
- Modify: `Packages/LedgerCore/Sources/LedgerCore/Database/DatabaseManager.swift`
- Modify: `Packages/LedgerCore/Sources/LedgerCore/Sync/SyncEngineProtocol.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Sync/SyncEngine.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Sync/InMemorySyncRelay.swift`
- Test: `Packages/LedgerCore/Tests/LedgerCoreTests/SyncEngineIntegrationTests.swift`

**Interfaces:**
- Consumes: `DatabaseManager`, `SyncableEntityType`, `SyncOperation`, `OutboxChange`, `SyncPushResult`, `SyncPullResult`, `SyncAdapter`, `LocalOnlySyncAdapter`, `Ledger`, `LedgerMember`, `Account`, `Category`, `Transaction`, `TransactionSplit`, `ReimbursementLink`, `Budget`, `RecurringRule`
- Produces:
  - `SyncCursor: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable` (table `"sync_cursors"`)
  - `SyncConflict: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable` (table `"sync_conflicts"`)
  - `SyncCycleSummary: Sendable, Equatable` (`pushedCount`, `pulledCount`, `appliedCount`, `skippedCount`, `conflictCount`, `newCursor`, `syncedAt`)
  - `SyncConflictResolutionChoice: String, Sendable, Equatable, CaseIterable` (`keepCurrentWinner`, `restoreDiscardedSnapshot`)
  - `SyncEngineError: Error, Sendable, Equatable` (`conflictNotFound(UUID)`, `conflictAlreadyResolved(UUID)`, `invalidPayload(entityType: String, entityID: UUID)`, `crossLedgerMismatch(expected: UUID, actual: UUID)`, `unsupportedEntityType(String)`)
  - `SyncEngineProtocol: Sendable`:
    - `sync(ledgerID: UUID, adapter: any SyncAdapter) async throws -> SyncCycleSummary`
    - `pendingOutboxCount(ledgerID: UUID) throws -> Int`
    - `listConflicts(ledgerID: UUID, includeResolved: Bool) throws -> [SyncConflict]`
    - `resolveConflict(id: UUID, choice: SyncConflictResolutionChoice, actorID: UUID) throws`
    - `lastCursor(ledgerID: UUID, adapterID: String) throws -> SyncCursor?`
  - `SyncEngine: SyncEngineProtocol, Sendable`
  - `InMemorySyncRelay` (`actor`) & `MockSyncAdapter: SyncAdapter`

- [ ] **Step 1: Write failing dual-device integration tests in `Packages/LedgerCore/Tests/LedgerCoreTests/SyncEngineIntegrationTests.swift`**

Cover:
1. `dualDeviceFullLifecyclePushPullConvergesBalancesWithoutEchoLoop` — Device A creates a `sharedReserved` ledger (seeding full-record categories/member/receivable), adds accounts, expense with splits & reimbursable, partial refund, settlement, budget, and recurring rule; pushes to `InMemorySyncRelay`; Device B pulls on a fresh database (even when relay returns changes in reversed/shuffled order to prove FK-safe topological ordering!), converges to identical account balances & monthly summary, and emits **0** new `sync_outbox` rows on Device B (Review Focus #3 & #5).
2. `editAndSoftDeletePropagateCleanlyAcrossDevices` — Device A edits a transaction amount/note and soft-deletes another; Device B pulls and reflects updated balances and tombstones.
3. `concurrentOfflineEditsResolveDeterministicallyByLWWArchiveConflictAndRestorePropagates` — Device A and Device B both edit the same transaction offline with different timestamps/actors; after both sync, both devices converge to the exact same LWW winner (`updatedAt`, tie-break `updatedBy.uuidString`), a `sync_conflicts` row (`resolved == false`) preserves the losing snapshot, and calling `resolveConflict(id:choice: .restoreDiscardedSnapshot, actorID:)` restores the discarded snapshot, bumps `updatedAt`/`syncVersion`, marks `resolved == true`, and propagates cleanly to the partner device on next sync (Review Focus #4).
4. `pushFailureIncrementsAttemptCountAndRecordsErrorWithoutLosingOutbox` — a failing `SyncAdapter` increments `attempt_count` and sets `last_error` on pending outbox rows while keeping `synced_at IS NULL`; subsequent retry with healthy adapter succeeds and clears pending count (Review Focus #5).
5. `privateTablesAndCrossLedgerChangesNeverLeakAcrossSyncBoundary` — Device A writes `salary_profiles`, `salary_records`, `import_batches`, `merchant_category_rules`, `pending_inbox_items`, and `bank_mapping_templates`, plus transactions in a separate personal ledger; syncing the shared ledger leaks **zero** private rows and rejects/ignores cross-ledger changes (Review Focus #4).

- [ ] **Step 2: Run targeted tests to verify RED**

Run: `swift test --package-path Packages/LedgerCore --filter SyncEngineIntegrationTests`
Expected: FAIL (`SyncEngine` / `InMemorySyncRelay` not defined).

- [ ] **Step 3: Update `DatabaseManager.swift` seed outbox payloads and implement `SyncEngineProtocol.swift`, `SyncEngine.swift`, `InMemorySyncRelay.swift`**

- In `DatabaseManager.swift`: replace partial dictionary `encodeJSON([...])` in `seedDefaultPersonalLedger` and `seedDefaultCategories` with full `Codable` `Ledger`, `LedgerMember`, `Account`, `Category` JSON encoded via `encodeSyncPayload(...)` so seeded records deserialize identically to repository-created records.
- In `SyncEngine.swift`:
  - **Push**: query `sync_outbox WHERE ledger_id = ? AND synced_at IS NULL ORDER BY created_at ASC, rowid ASC`. Call `adapter.push(ledgerID:changes:)`. On success, mark only `acknowledgedChangeIDs` that belong to the pushed batch as `synced_at = nowMs`. On error, increment `attempt_count += 1` and record `last_error` for pushed batch rows, then rethrow.
  - **Pull & Apply**: read `sync_cursors` for `(ledgerID, adapter.adapterID)`. Call `adapter.pull(ledgerID:since:)`. Inside a single `database.writer.write`:
    - Validate every `OutboxChange` has `change.ledgerID == ledgerID` (ignore/skip or reject mismatches; specifically skip/reject cross-ledger records before touching DB).
    - Sort incoming changes in FK-safe topological order: `ledger (0)`, `ledgerMember (1)`, `account (2)`, `category (3, parentID == nil before children)`, `budget (4)`, `recurringRule (5)`, `transaction (6, parentTransactionID == nil before child refunds)`, `transactionSplit (7)`, `reimbursementLink (8)`; tie-break by `createdAt ASC`, `id.uuidString ASC`.
    - For each entity, decode full `Codable` record (verifying decoded `record.ledgerID == ledgerID` and `record.id == change.entityID`), compare against existing local row if present:
      - Identical payload / same `(updatedAt, updatedBy, deletedAt, syncVersion)` → skip (idempotent, no conflict).
      - Local absent → insert directly (never writing to `sync_outbox`).
      - Local present & differing: compare `(remote.updatedAt, remote.updatedBy.uuidString)` vs `(local.updatedAt, local.updatedBy.uuidString)`.
        - Check if conflict should be archived: if remote loses (`remote < local`), ALWAYS archive remote payload into `sync_conflicts` (`winningUpdatedAt: local.updatedAt`, `winningUpdatedBy: local.updatedBy`, `discardedPayloadJSON: change.payloadJSON`). If remote wins (`remote > local`), archive local payload into `sync_conflicts` when local has a concurrent modification (different `updatedBy` or an unsynced/conflicting local edit not superseded cleanly by the same author, or simply whenever `local.updatedBy != remote.updatedBy && local.updatedAt > 0` and local had unpushed/divergent state — concretely: detect concurrent edit when `hasUnsyncedOutboxForEntity` OR `local.updatedBy != remote.updatedBy && remote.syncVersion <= local.syncVersion` OR remote loses). Update local row to remote when remote wins (never writing to `sync_outbox`).
    - Upsert `sync_cursors` with `pullResult.nextCursor` (when non-nil or unchanged) and `updated_at = nowMs`.
  - **Resolve Conflict**:
    - `.keepCurrentWinner`: mark `resolved = 1`.
    - `.restoreDiscardedSnapshot`: decode `discardedPayloadJSON` by `entityType`, bump `updatedAt = max(currentTimestampMs(), existingUpdatedAt + 1)`, `updatedBy = actorID`, `syncVersion = max(existingSyncVersion, decodedSyncVersion) + 1`, upsert row, record outbound `SyncOutboxWriter.record(..., operation: .update, payloadJSON: encodeSyncPayload(restored), ...)` so partner device receives it, and mark `resolved = 1`.
- In `InMemorySyncRelay.swift`:
  - `actor InMemorySyncRelay`: stores append-only per-ledger `(sequence: Int64, originDeviceID: String, change: OutboxChange)` log, deduplicating re-pushed `change.id` values cleanly; `pull(ledgerID:forDeviceID:since:)` returns changes with `sequence > cursorInt` (skipping entries pushed by `originDeviceID` itself if desired, or letting `SyncEngine` skip self-echoes idempotently — better: filter out `originDeviceID == callerDeviceID` in `MockSyncAdapter` while ALSO testing self-echo idempotency in `SyncEngine`).

- [ ] **Step 4: Run full `LedgerCore` test suite to verify GREEN**

Run: `swift test --package-path Packages/LedgerCore`
Expected: ALL tests pass, 0 warnings/errors.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore/Sources/LedgerCore/Database/DatabaseManager.swift \
        Packages/LedgerCore/Sources/LedgerCore/Sync/SyncEngineProtocol.swift \
        Packages/LedgerCore/Sources/LedgerCore/Sync/SyncEngine.swift \
        Packages/LedgerCore/Sources/LedgerCore/Sync/InMemorySyncRelay.swift \
        Packages/LedgerCore/Tests/LedgerCoreTests/SyncEngineIntegrationTests.swift
git commit -m "feat(core): implement SyncEngine bidirectional state machine, LWW conflicts, and dual-device tests"
```

---

### Task 4: Liquid Glass Recurring Bills Radar, Anomaly Alerts & Period Review UI

**Files:**
- Modify: `App/JiZhangApp/AppEnvironment.swift` (expose `recurringRuleRepository` and `syncEngine`, reloaded cleanly on `reloadDatabase`)
- Create: `App/JiZhangApp/Features/Insights/RecurringRulesView.swift`
- Modify: `App/JiZhangApp/Features/Insights/InsightsTabView.swift`

**Interfaces:**
- Consumes: `AppEnvironment` (`recurringRuleRepository`, `insightsService`, `accountRepository`, `ledgerRepository`), `UpcomingRecurringBill`, `DetectedSubscriptionCandidate`, `MonthlyReviewSummary`, `AnnualReviewSummary`, `SpendingAnomaly`
- Produces: Liquid Glass recurring bills & detected subscription manager (`RecurringRulesView`) and enhanced `InsightsTabView` with 固定支出与订阅雷达, 月度/年度同比复盘, and 异常高额消费提示 cards.

- [ ] **Step 1: Wire `recurringRuleRepository` and `syncEngine` into `AppEnvironment.swift`, create `RecurringRulesView.swift`, and enhance `InsightsTabView.swift`**

Requirements:
- `RecurringRulesView`:
  - Liquid Glass layout (`LiquidGlassBackground`, `cardContainerStyle`, `GlassEffectContainer`, `.glassEffect`).
  - Section 1: **即将到期 / 已到期固定账单** (with 1-tap **"立即入账"** calling `recurringRuleRepository.postDueRule(...)` + `environment.notifyMutation()`, disabled while busy).
  - Section 2: **自动识别的疑似订阅** (`detectSubscriptionCandidates`): shows merchant, cadence (`每月`/`每周`), median amount, occurrence count, estimated next due date, and 1-tap **"转为固定账单"** pre-filling the rule editor sheet.
  - Section 3: **全部固定账单规则** (toggle active/paused, edit sheet, swipe/button soft delete with confirmation).
  - Rule editor sheet uses `Money.parseMinorUnits` strictly (zero `Double`/`Float` money math), filters out archived/receivable accounts, and validates transfer distinct counterparty.
- `InsightsTabView`:
  - Add **固定支出与订阅雷达** Liquid Glass card showing next-30-day upcoming count + total upcoming amount + auto-detected candidate count + `NavigationLink` to `RecurringRulesView`.
  - Add **月度复盘与异常消费** Liquid Glass card showing MoM/YoY delta badges, saving rate, top category movers (`topCategoryChanges`), and highlighted `anomalies` (amount, baseline, multiple, reason).
  - Add **年度复盘** Liquid Glass card (`AnnualReviewSummary`: full-year net expense, disposable income, net savings, saving rate, YoY delta, peak month, top 3 categories).

- [ ] **Step 2: Build iOS Simulator target**

Run: `xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -derivedDataPath /tmp/jizhang-sim-build build`
Expected: `** BUILD SUCCEEDED **`, 0 Swift warnings/errors.

- [ ] **Step 3: Commit**

```bash
git add App/JiZhangApp/AppEnvironment.swift \
        App/JiZhangApp/Features/Insights/RecurringRulesView.swift \
        App/JiZhangApp/Features/Insights/InsightsTabView.swift
git commit -m "feat(app): add Liquid Glass recurring radar, anomaly alerts, and period review UI"
```

---

### Task 5: Liquid Glass Shared Ledger Sync Status, Conflict Center & Final Verification

**Files:**
- Create: `App/JiZhangApp/Features/Settings/SyncStatusView.swift`
- Modify: `App/JiZhangApp/Features/Settings/SettingsTabView.swift`
- Modify: `App/JiZhangApp/Features/Settings/LedgerSwitcherSheet.swift`

**Interfaces:**
- Consumes: `AppEnvironment` (`syncEngine`, `ledgerRepository`, `activeLedgerID`, `localUserID`), `SyncCursor`, `SyncConflict`, `SyncConflictResolutionChoice`, `LocalOnlySyncAdapter`, `InMemorySyncRelay`, `MockSyncAdapter`
- Produces: Complete Phase 3 couple-sharing sync readiness & conflict resolution experience in Settings and Ledger Switcher.

- [ ] **Step 1: Implement `SyncStatusView.swift` and wire into `SettingsTabView.swift` & `LedgerSwitcherSheet.swift`**

Requirements:
- `SyncStatusView`:
  - Liquid Glass card showing active ledger name, kind badge (`个人账本` vs `共享账本（同步接口就绪）`), current adapter (`LocalOnlySyncAdapter · 100% 本地离线，零网络请求`), pending `sync_outbox` count, last cursor state, and unresolved `sync_conflicts` count.
  - **冲突留档处理** section: lists unresolved (and toggleable resolved) `sync_conflicts` for the active ledger, showing entity type, winning timestamp/actor, expandable formatted `discardedPayloadJSON`, and two action buttons (**"保留当前版本"** / **"恢复被覆盖版本"**) calling `syncEngine.resolveConflict(...)` + `environment.notifyMutation()`, guarded against double-tap and ledger switch.
  - **双向同步契约本地自检** card: 1-tap button running a 100% offline, in-memory dual-device check using two ephemeral `DatabaseManager.inMemory()` instances + `InMemorySyncRelay` (zero network, zero touch on live DB), displaying live pass/fail metrics (pushed, pulled, conflict archived & resolved, zero outbox echo).
- `SettingsTabView`:
  - Add `"同步状态与冲突中心"` `NavigationLink` to `SyncStatusView` inside the ledger/tools area with an orange unresolved-conflict badge when `unresolvedConflictCount > 0`.
- `LedgerSwitcherSheet`:
  - Show a subtle `"同步接口就绪"` pill on `.sharedReserved` ledgers so users clearly distinguish shared-ready ledgers from personal ledgers.

- [ ] **Step 2: Run full verification (`swift test` + `xcodebuild` + Simulator install/launch + screenshot check)**

Run:
```bash
swift test --package-path Packages/LedgerCore && \
xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -derivedDataPath /tmp/jizhang-sim-build build
```
Install & launch `com.local.jizhang` on booted `iPhone 18 Pro Max` simulator, verify alive after 3s with zero crash reports, and capture a sanity screenshot.

- [ ] **Step 3: Commit**

```bash
git add App/JiZhangApp/Features/Settings/SyncStatusView.swift \
        App/JiZhangApp/Features/Settings/SettingsTabView.swift \
        App/JiZhangApp/Features/Settings/LedgerSwitcherSheet.swift
git commit -m "feat(app): add Liquid Glass Sync Status, Conflict Center, and offline contract self-check"
```
