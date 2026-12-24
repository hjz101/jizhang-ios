# Phase 4 Shortcuts Bill Import, Work Hours Ledger & Smart Reminder Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver Phase 4 of `JiZhang` — Channel B Shortcuts intelligent bill import (`ImportBillFileIntent` + `JiZhangAppShortcuts` + native `ShortcutsLink()` + staged file handoff + signed `.shortcut` helper script), decoupled personal work-hours & earnings ledger (`work_profiles` & `work_logs` supporting monthly dual hourly rates, hourly settlement, and fixed per-profile overtime multipliers), and anti-annoyance rolling 7-day local check-in reminders (`WorkNotificationScheduler`).

**Architecture:** All work-hours models, exact integer-minute / `Int64` minor-unit / `Decimal` earnings math, monthly dual hourly-rate calculations, atomic hourly settlement into `TransactionRepository`, and `v5_work_hours_ledger` migration live in `Packages/LedgerCore` (unit-testable on macOS via `swift test`). `App/JiZhangApp` hosts `ImportBillFileIntent`, `StagedBillImportStore`, `WorkNotificationScheduler` (`UNUserNotificationCenter`), and Liquid Glass UI views across Assets, Ledger, Settings, and Automation.

**Tech Stack:** Swift 6.4, SwiftUI (iOS 26 Liquid Glass), AppIntents (`ShortcutsLink`), UserNotifications (`UNUserNotificationCenter`), GRDB.swift (`7.0.0+`), Foundation. Zero new SPM dependencies.

**Spec:** `docs/superpowers/specs/2026-12-24-phase4-shortcuts-and-worklog-design.md`

## Global Constraints

- Minimum deployment target: **iOS 26.0** (app target); `Packages/LedgerCore` supports `.iOS(.v26)` and `.macOS(.v15)`.
- Signing: **Free Apple Personal Team** — zero CloudKit/iCloud container entitlements, zero App Groups, zero APNs push. All `AppIntents` execute strictly in-process; all reminders use local `UNUserNotificationCenter`.
- Privacy: 100% local offline by default. `work_profiles` and `work_logs` are strictly personal/local tables — NEVER written to `sync_outbox` and NEVER replicated across devices. Hourly settlement income transactions use sanitized `"工时结算"` note (`merchant = nil`) so private job names and notes never leak into `sync_outbox`.
- Money & duration precision: All monetary values use `Int64` minor units (fen) and `Decimal` with plain rounding; all work durations use integer minutes (`Int`); all overtime multipliers use integer percentage `overtime_multiplier_bps` (`0, 100, 150, 200, 300`) — **never `Double` or `Float`** for money or duration calculations.
- Visual language: All new UI views must use the iOS 26 card-based Liquid Glass system (`LiquidGlassBackground`, `cardContainerStyle`, `GlassEffectContainer`, `.glassEffect`).
- Dependencies: Add **zero** new SPM packages; never bundle unsigned `.shortcut` files.

## Review Focus

1. **Exact integer-minute & `Decimal` wage math + monthly dual hourly rates**: Hourly and monthly overtime earnings must round once with `NSDecimalRound(..., 0, .plain)` with zero float error; monthly `actualHourlyByProfileMinor` must include paid overtime `(monthlySalaryMinor + totalOvertimeEarnedMinor) * 60 / totalLoggedMinutes`, while unpaid overtime (`bps == 0`) adds `0` pay and lowers actual hourly rate; `actualHourlyByNetPayMinor` must compute from matching `SalaryRecord.netPayMinor` and return `nil` cleanly when logged minutes are `0` (pinned in Task 1).
2. **Bidirectional settlement lock, soft-delete unlock & currency/privacy isolation**: Settling hourly `work_logs` must enforce matching `account.currencyCode == profile.currencyCode`, emit sanitized `"工时结算"` income with `merchant = nil`, reject editing/deleting settled `work_logs`, block editing settled income amount/account in `TransactionRepository.updateTransaction`, and atomically clear `work_logs.settled_transaction_id = NULL` when the settlement income transaction is soft-deleted; `work_profiles` / `work_logs` must NEVER emit `sync_outbox` rows (pinned in Task 1).
3. **Immutable `pay_mode`/`currency_code` with existing logs & backup round-trip**: Once non-deleted `work_logs` exist on a `WorkProfile`, changing `pay_mode` or `currency_code` must fail; `v5_work_hours_ledger` must preserve pre-migration snapshots and `BackupService` `export.json` must round-trip optional `workProfiles`/`workLogs` cleanly while staying backward-compatible with pre-v5 JSON (pinned in Task 1).
4. **Staged bill import handoff safety & file cleanup**: `ImportBillFileIntent` must sanitize filenames against path traversal, stage files in `Application Support/JiZhang/StagedImports/<UUID>/`, prune stale staged directories (>24h), and hand off cleanly into `BillImportCenterView` without leaking staged files or breaking encrypted ZIP password prompts (pinned in Task 2).
5. **Anti-annoyance rolling 7-day notification scheduling & multi-profile quick actions**: Already-logged/rest-marked days and non-selected weekdays must be skipped; `WORK_LOG_NORMAL` must log the first *unlogged* active profile (never overwriting an already-logged profile); `WORK_LOG_REST` must mark all *unlogged* active profiles as rest days and cancel today's pending notification; switching to a shared ledger must still target the personal ledger for reminders (pinned in Task 3).

---

## File Structure

- `Packages/LedgerCore/Sources/LedgerCore/`
  - `Database/DatabaseManager.swift` — Add `v5_work_hours_ledger` migration (`work_profiles`, `work_logs`, `idx_work_logs_profile_date_active`).
  - `Models/WorkModels.swift` — `WorkPayMode`, `OvertimeMultiplierOption`, `WorkProfile`, `WorkLog`, `CreateWorkProfileInput`, `UpdateWorkProfileInput`, `UpsertWorkLogInput`, `SettleWorkLogsInput`, `MonthlyWorkSummary`, `WorkLogRepositoryError`.
  - `Repositories/WorkLogRepository.swift` — Profile CRUD, daily log upsert/delete, dual-rate monthly summary, atomic hourly settlement, unlogged-today queries, personal ledger resolution.
  - `Repositories/TransactionRepository.swift` — Guard settled work-income amount/account edits in `updateTransaction`; clear `work_logs.settled_transaction_id = NULL` in `softDeleteTransaction`.
  - `Backup/BackupService.swift` — Include optional `workProfiles` and `workLogs` in `BackupSnapshotPayload`.
- `Packages/LedgerCore/Tests/LedgerCoreTests/`
  - `WorkLogRepositoryTests.swift` — Comprehensive unit tests covering Review Focus #1–#3.
  - Update `DatabaseManagerTests.swift`, `ArchiveAndEncodingTests.swift`, `BackupServiceTests.swift` for `v5_work_hours_ledger`.
- `App/JiZhangApp/`
  - `Automation/StagedBillImportStore.swift` — Safe staged import file storage, filename sanitization, 24h pruning, and notification handoff.
  - `Automation/JiZhangAppIntents.swift` — Add `ImportBillFileIntent` and register in `JiZhangAppShortcuts`.
  - `Automation/WorkNotificationScheduler.swift` — Rolling 7-day `UNUserNotificationCenter` scheduler, pure date-planning logic, and `UNUserNotificationCenterDelegate` quick actions (`WORK_LOG_NORMAL`, `WORK_LOG_REST`, tap-to-open).
  - `AppEnvironment.swift` — Expose `workLogRepository`, reminder preferences, `pendingStagedImportURL`, `pendingOpenWorkLogDate`, and reload on DB reopen.
  - `JiZhangApp.swift` & `RootTabView.swift` — Wire notification delegate, foreground reschedule, staged import sheet, and quick check-in sheet deep links.
  - `Features/Import/BillImportCenterView.swift` — Accept optional `initialStagedFileURL` and auto-stage on appear.
  - `Features/Automation/AutomationSetupView.swift` — Add top Liquid Glass `ShortcutsLink()` card, bundled signed `.shortcut` auto-detection, and `shortcuts://create-automation` deep link.
  - `Features/WorkHours/WorkProfileEditorSheet.swift`, `WorkLogCheckInSheet.swift`, `WorkReminderSettingsSheet.swift`, `WorkHoursHomeView.swift`.
  - Modify `AssetsTabView.swift`, `LedgerTabView.swift`, `SettingsTabView.swift` to surface Work Hours & Reminder Settings.
- `scripts/build_signed_shortcuts.sh` — Local macOS helper to generate & sign `.shortcut` templates when signed into iCloud.

---

### Task 1: Schema `v5_work_hours_ledger`, `WorkModels`, `WorkLogRepository` & Backup/Transaction Integration

**Files:**
- Modify: `Packages/LedgerCore/Sources/LedgerCore/Database/DatabaseManager.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Models/WorkModels.swift`
- Create: `Packages/LedgerCore/Sources/LedgerCore/Repositories/WorkLogRepository.swift`
- Modify: `Packages/LedgerCore/Sources/LedgerCore/Repositories/TransactionRepository.swift`
- Modify: `Packages/LedgerCore/Sources/LedgerCore/Backup/BackupService.swift`
- Create: `Packages/LedgerCore/Tests/LedgerCoreTests/WorkLogRepositoryTests.swift`
- Modify: `Packages/LedgerCore/Tests/LedgerCoreTests/DatabaseManagerTests.swift`
- Modify: `Packages/LedgerCore/Tests/LedgerCoreTests/ArchiveAndEncodingTests.swift`
- Modify: `Packages/LedgerCore/Tests/LedgerCoreTests/BackupServiceTests.swift`

**Interfaces:**
- Consumes: `DatabaseManager`, `TransactionRepository.createIncome(in:_:)`, `SalaryRecord`, `Account`, `Ledger`, `BackupService`
- Produces:
  - `WorkPayMode: String, Codable, Sendable, CaseIterable` (`monthly`, `hourly`)
  - `WorkProfile: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable` (table `"work_profiles"`)
  - `WorkLog: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable` (table `"work_logs"`)
  - `MonthlyWorkSummary: Sendable, Equatable` (`year`, `month`, `yearMonth`, `profile`, `totalRegularMinutes`, `totalOvertimeMinutes`, `totalLoggedMinutes`, `loggedDayCount`, `restDayCount`, `standardHourlyRateMinor`, `actualHourlyByProfileMinor`, `actualHourlyByNetPayMinor`, `matchedNetPayMinor`, `totalOvertimeEarnedMinor`, `totalEarnedMinor`, `unsettledEarnedMinor`, `settledEarnedMinor`)
  - `WorkLogRepository`:
    - `resolvePersonalWorkLedgerID(preferredLedgerID: UUID) throws -> UUID?`
    - `listProfiles(ledgerID: UUID, includeInactive: Bool = true) throws -> [WorkProfile]`
    - `createProfile(_ input: CreateWorkProfileInput) throws -> WorkProfile`
    - `updateProfile(_ input: UpdateWorkProfileInput) throws -> WorkProfile`
    - `setProfileActive(id: UUID, isActive: Bool) throws -> WorkProfile`
    - `softDeleteProfile(id: UUID) throws`
    - `listLogs(profileID: UUID, fromDate: String? = nil, toDate: String? = nil, unsettledOnly: Bool = false) throws -> [WorkLog]`
    - `upsertLog(_ input: UpsertWorkLogInput) throws -> WorkLog`
    - `softDeleteLog(id: UUID) throws`
    - `unloggedActiveProfiles(ledgerID: UUID, workDate: String) throws -> [WorkProfile]`
    - `loggedDateSet(ledgerID: UUID, dates: [String]) throws -> Set<String>` (dates where ALL active profiles in `ledgerID` are already logged/rested)
    - `monthlySummary(profileID: UUID, year: Int, month: Int) throws -> MonthlyWorkSummary`
    - `settleWorkLogs(_ input: SettleWorkLogsInput) throws -> (transaction: Transaction, settledLogs: [WorkLog])`

- [ ] **Step 1: Write failing tests in `WorkLogRepositoryTests.swift` and update migration assertions**

Cover:
1. `workProfileCRUDValidationAndImmutabilityWithLogs` — personal ledger only, monthly requires `monthlySalaryMinor > 0`, hourly requires `hourlyRateMinor > 0`, `defaultOvertimeMultiplierBps` allowlist `{0, 100, 150, 200, 300}`, `defaultAccountID` rejects archived/receivable/cross-currency/cross-ledger, `payMode` & `currencyCode` become immutable once non-deleted `work_logs` exist; **0** `sync_outbox` rows emitted.
2. `monthlyDualHourlyRatesAndOvertimeMath` — standard hourly rate (`monthlySalary * 60 / standardMonthlyMinutes`), unpaid overtime (`bps == 0`) yields `computedEarnedMinor == 0` and lowers `actualHourlyByProfileMinor`, paid `150`/`200` overtime increases `actualHourlyByProfileMinor = (monthlySalary + totalOvertimeEarnedMinor) * 60 / totalLoggedMinutes`, matching `SalaryRecord` populates `actualHourlyByNetPayMinor`, zero logged minutes yields `nil` actual rates (Review Focus #1).
3. `hourlyEarningsSettlementLocksAndSoftDeleteUnlock` — exact `Decimal` plain rounding on fractional hours (`8h30m` + `1h15m` at `1.5x` & `2.0x`), `settleWorkLogs` enforces matching currency and creates sanitized `"工时结算"` income (`merchant == nil`, outbox emitted ONLY for `.transaction`), rejects editing/deleting settled `work_logs`, rejects editing settled income amount/account in `TransactionRepository.updateTransaction`, and soft-deleting that income transaction atomically clears `settled_transaction_id = NULL` (Review Focus #2).
4. `unloggedActiveProfilesAndPersonalLedgerResolution` — verifies `resolvePersonalWorkLedgerID` falls back from `sharedReserved` to earliest `.personal` ledger, `unloggedActiveProfiles` respects `sort_order ASC, created_at ASC, id ASC`, and `loggedDateSet` only marks a date complete when ALL active profiles have a log or rest day.
5. `v5MigrationAndBackupJSONRoundTrip` — updates `DatabaseManagerTests`, `ArchiveAndEncodingTests`, and `BackupServiceTests` to verify `v5_work_hours_ledger`, `workProfiles`/`workLogs` round-trip in `export.json`, and backward-compatible decode of pre-v5 JSON without `workProfiles`/`workLogs` (Review Focus #3).

- [ ] **Step 2: Run targeted tests to verify RED**

Run: `swift test --package-path Packages/LedgerCore --filter WorkLogRepositoryTests`
Expected: FAIL (types not defined).

- [ ] **Step 3: Implement `v5_work_hours_ledger`, `WorkModels.swift`, `WorkLogRepository.swift`, `TransactionRepository.swift` guards, and `BackupService.swift` export fields**

- Validate `workDate` format strictly (`YYYY-MM-DD` real Gregorian calendar date).
- Never use `Double` or `Float` for wages, rates, or duration math.
- Verify `TransactionRepository.softDeleteTransaction` clears `work_logs.settled_transaction_id = NULL` inside the same write transaction.

- [ ] **Step 4: Run full `LedgerCore` test suite to verify GREEN**

Run: `swift test --package-path Packages/LedgerCore`
Expected: ALL tests pass, 0 warnings/errors.

- [ ] **Step 5: Commit**

```bash
git add Packages/LedgerCore
git commit -m "feat(core): add v5 work hours ledger, dual hourly-rate analytics, and settlement locks"
```

---

### Task 2: Channel B — `ImportBillFileIntent`, Staged Import Handoff, `ShortcutsLink` & Signed Shortcut Script

**Files:**
- Create: `App/JiZhangApp/Automation/StagedBillImportStore.swift`
- Modify: `App/JiZhangApp/Automation/JiZhangAppIntents.swift`
- Modify: `App/JiZhangApp/AppEnvironment.swift`
- Modify: `App/JiZhangApp/Features/Import/BillImportCenterView.swift`
- Modify: `App/JiZhangApp/Features/Automation/AutomationSetupView.swift`
- Create: `scripts/build_signed_shortcuts.sh`

**Interfaces:**
- Consumes: `AppEnvironment`, `BillImportCenterView`, `ArchiveAndEncodingHelper`, `WorkLogRepository`
- Produces:
  - `StagedBillImportStore` (`stage(data:suggestedFilename:) throws -> URL`, `pruneExpired(olderThanHours: 24)`, `removeStagedItem(at:)`, `bundledSignedShortcuts() -> [URL]`)
  - `ImportBillFileIntent: AppIntent` (`title = "智能导入账单文件"`, `openAppWhenRun = true`) registered in `JiZhangAppShortcuts`
  - `AppEnvironment`: `workLogRepository`, `workReminderEnabled`, `workReminderHour`, `workReminderMinute`, `workReminderWeekdays`, `pendingStagedImportURL`, `pendingOpenWorkLogDate`, `consumeStagedImportURL()`, `consumeOpenWorkLogDate()`
  - `BillImportCenterView(initialStagedFileURL: URL? = nil)`
  - `scripts/build_signed_shortcuts.sh`

- [ ] **Step 1: Implement `StagedBillImportStore.swift`, `ImportBillFileIntent`, `AppEnvironment` additions, `BillImportCenterView` staged-file auto-start, `AutomationSetupView` `ShortcutsLink` card, and `scripts/build_signed_shortcuts.sh`**

Requirements:
- Sanitize `suggestedFilename` (strip path components, reject `..`, fallback to `"bill.csv"` / extension inferred from `UTType`) before writing to `Application Support/JiZhang/StagedImports/<UUID>/` (Review Focus #4).
- `ImportBillFileIntent` copies `billFile.data`, posts `.jiZhangStagedImportReceived` with the staged URL (and persists pending URL path in `UserDefaults` so cold-start launches pick it up in `AppEnvironment.init` too!).
- `BillImportCenterView(initialStagedFileURL:)` automatically kicks off `stagePickedFile` / `processBillFile` once on appear without requiring the user to tap `"选择账单文件"`, and deletes the staged directory when done or cancelled.
- `AutomationSetupView` top card displays native `ShortcutsLink()`, bundled signed `.shortcut` import buttons when `StagedBillImportStore.bundledSignedShortcuts()` is non-empty (or concise 1-command local iCloud signing hint when empty), plus `"打开快捷指令自动化"` (`shortcuts://create-automation`) and `"复制 95533"`.
- Make `scripts/build_signed_shortcuts.sh` executable (`chmod +x`) and validate its syntax (`bash -n scripts/build_signed_shortcuts.sh`).

- [ ] **Step 2: Build iOS Simulator target**

Run: `xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -derivedDataPath /tmp/jizhang-sim-build build`
Expected: `** BUILD SUCCEEDED **`, 0 warnings/errors, `Metadata.appintents` archived with all 4 App Shortcuts.

- [ ] **Step 3: Commit**

```bash
git add App/JiZhangApp scripts/build_signed_shortcuts.sh
git commit -m "feat(app): add ImportBillFileIntent, staged import handoff, ShortcutsLink, and signing script"
```

---

### Task 3: Smart Anti-Annoyance Local Notification Scheduler (`WorkNotificationScheduler`) & App Wiring

**Files:**
- Create: `App/JiZhangApp/Automation/WorkNotificationScheduler.swift`
- Modify: `App/JiZhangApp/JiZhangApp.swift`
- Modify: `App/JiZhangApp/RootTabView.swift`

**Interfaces:**
- Consumes: `AppEnvironment` (`workLogRepository`, `activeLedgerID`, `workReminderEnabled`, `workReminderHour`, `workReminderMinute`, `workReminderWeekdays`, `pendingStagedImportURL`, `pendingOpenWorkLogDate`), `UNUserNotificationCenter`
- Produces:
  - `WorkNotificationScheduler`:
    - `registerCategoriesAndDelegate()`
    - `requestAuthorization() async -> UNAuthorizationStatus`
    - `authorizationStatus() async -> UNAuthorizationStatus`
    - `rescheduleRollingWeek(environment: AppEnvironment, now: Date = Date()) async`
    - `static func computeScheduleDates(now: Date, hour: Int, minute: Int, weekdays: Set<Int>, completedDateStrings: Set<String>, horizonDays: Int = 7, calendar: Calendar = .current) -> [(dateString: String, components: DateComponents)]`
  - `RootTabView` deep-link sheet presentation for `pendingStagedImportURL` (`BillImportCenterView(initialStagedFileURL:)`) and `pendingOpenWorkLogDate` (placeholder/direct work check-in hook wired cleanly in Task 4).

- [ ] **Step 1: Implement `WorkNotificationScheduler.swift` and wire into `JiZhangApp.swift` & `RootTabView.swift`**

Requirements:
- Use identifier prefix `"jizhang.work_reminder."` and remove ONLY pending requests with that prefix before scheduling new ones.
- Category `"WORK_LOG_REMINDER"` with `"WORK_LOG_NORMAL"` (`"正常打卡"`) and `"WORK_LOG_REST"` (`"今天休息"`), both non-foreground (`options: []`), plus default tap opening the app with `pendingOpenWorkLogDate`.
- In delegate handler:
  - `WORK_LOG_NORMAL`: resolve personal work ledger (`resolvePersonalWorkLedgerID`), pick first profile from `unloggedActiveProfiles(ledgerID:workDate:)`, call `upsertLog` with `regularMinutes: profile.defaultRegularMinutes, overtimeMinutes: 0, overtimeMultiplierBps: profile.defaultOvertimeMultiplierBps, isRestDay: false`, post mutation notification, and reschedule (Review Focus #5).
  - `WORK_LOG_REST`: resolve personal work ledger, loop over ALL profiles in `unloggedActiveProfiles(ledgerID:workDate:)` and call `upsertLog(..., isRestDay: true, regularMinutes: 0, overtimeMinutes: 0)`, post mutation notification, and cancel/reschedule today's notification (Review Focus #5).
  - Default tap: set `pendingOpenWorkLogDate` (extracted from notification identifier or `userInfo["work_date"]`) so `RootTabView` opens check-in immediately.
- In `JiZhangApp.swift`: register categories & delegate on startup; call `rescheduleRollingWeek` on `.active` scene phase.
- In `RootTabView.swift`: present `BillImportCenterView(initialStagedFileURL:)` in a `NavigationStack` sheet whenever `environment.pendingStagedImportURL != nil` (clearing & deleting staged file on dismiss).

- [ ] **Step 2: Build iOS Simulator target**

Run: `xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -derivedDataPath /tmp/jizhang-sim-build build`
Expected: `** BUILD SUCCEEDED **`, 0 Swift warnings/errors.

- [ ] **Step 3: Commit**

```bash
git add App/JiZhangApp/Automation/WorkNotificationScheduler.swift \
        App/JiZhangApp/JiZhangApp.swift \
        App/JiZhangApp/RootTabView.swift
git commit -m "feat(app): add rolling 7-day WorkNotificationScheduler and staged import deep-link routing"
```

---

### Task 4: Liquid Glass Work Hours Home, Profile Editor, Daily Check-In, Settlement & Reminder Settings UI

**Files:**
- Create: `App/JiZhangApp/Features/WorkHours/WorkProfileEditorSheet.swift`
- Create: `App/JiZhangApp/Features/WorkHours/WorkLogCheckInSheet.swift`
- Create: `App/JiZhangApp/Features/WorkHours/WorkReminderSettingsSheet.swift`
- Create: `App/JiZhangApp/Features/WorkHours/WorkHoursHomeView.swift`
- Modify: `App/JiZhangApp/RootTabView.swift` (wire `pendingOpenWorkLogDate` to present `WorkLogCheckInSheet` directly)

**Interfaces:**
- Consumes: `AppEnvironment` (`workLogRepository`, `accountRepository`, `ledgerRepository`, `salaryRepository`), `WorkNotificationScheduler`, `WorkProfile`, `WorkLog`, `MonthlyWorkSummary`
- Produces: Complete Liquid Glass Work Hours management, daily check-in, hourly settlement, and reminder configuration UI.

- [ ] **Step 1: Implement all 4 Liquid Glass Work Hours views and wire `pendingOpenWorkLogDate` sheet in `RootTabView.swift`**

Requirements:
- **Zero `Double`/`Float` money or duration math**: parse money via `Money.parseMinorUnits`, parse decimal hours (e.g. `"8"`, `"8.5"`, `"1.25"`) via `Decimal` → integer minutes (`NSDecimalRound(hours * 60, 0, .plain)`), format minutes cleanly (`"8.5 小时"` / `"8 小时 30 分"`).
- **`WorkProfileEditorSheet`**:
  - Supports `.monthly` (月薪金额、标准月工时默认 `174` 小时即 21.75 天×8h、默认单日工时 `8` 小时、固定加班倍率 `无 / 1.0x / 1.5x / 2.0x / 3.0x`，新建默认 `无`) and `.hourly` (时薪、默认单日工时 `8` 小时、固定加班倍率新建默认 `1.0x`、同币种活跃非应收默认入账账户).
  - Locks `payMode` and `currencyCode` when editing a profile that already has logs (with clear inline hint).
- **`WorkLogCheckInSheet`**:
  - Date selector (`"YYYY-MM-DD"`), quick preset buttons (`默认工时`, `今天休息`), regular hours & overtime hours inputs, overtime multiplier selector pre-filled with `profile.defaultOvertimeMultiplierBps` (can override per day), live preview of `computedEarnedMinor`, note, and locked read-only banner if `log.settledTransactionID != nil`.
  - Calls `environment.notifyMutation()` + `Task { await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: environment) }` on save/delete!
- **`WorkReminderSettingsSheet`**:
  - Enable toggle (requests notification permission cleanly; if `.denied`, displays clear prompt with `"前往系统设置"` `UIApplication.openSettingsURLString` button), reminder time picker, quick presets (`工作日` / `每天`) + 7 weekday toggle chips, live preview of upcoming scheduled dates, triggers `rescheduleRollingWeek` on change.
- **`WorkHoursHomeView`**:
  - Liquid Glass profile switcher pills + add/edit/toggle-active/delete profile;
  - Monthly selector + summary card displaying BOTH standard hourly rate & actual hourly rate (profile + actual net pay when salary slip exists) for `.monthly`, OR total hours + total earned + unsettled amount + **"一键结薪入账"** sheet (select unsettled logs, matching-currency account, income category, confirm) for `.hourly`;
  - Quick today action strip (`正常打卡` / `今天休息` / `自定义打卡`);
  - Monthly log list with settled badge, rest-day badge, overtime badge, and tap-to-edit.

- [ ] **Step 2: Build iOS Simulator target**

Run: `xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -derivedDataPath /tmp/jizhang-sim-build build`
Expected: `** BUILD SUCCEEDED **`, 0 Swift warnings/errors.

- [ ] **Step 3: Commit**

```bash
git add App/JiZhangApp/Features/WorkHours App/JiZhangApp/RootTabView.swift
git commit -m "feat(app): add Liquid Glass Work Hours home, profile editor, check-in, settlement, and reminder UI"
```

---

### Task 5: Wire Work Hours Entry Points into Assets, Ledger & Settings + Full Verification

**Files:**
- Modify: `App/JiZhangApp/Features/Assets/AssetsTabView.swift`
- Modify: `App/JiZhangApp/Features/Ledger/LedgerTabView.swift`
- Modify: `App/JiZhangApp/Features/Settings/SettingsTabView.swift`

**Interfaces:**
- Consumes: `WorkHoursHomeView`, `WorkLogCheckInSheet`, `WorkReminderSettingsSheet`, `AppEnvironment.workLogRepository`
- Produces: Complete Phase 4 entry points across Assets, Ledger, and Settings + full end-to-end verification.

- [ ] **Step 1: Wire entry points cleanly into `AssetsTabView.swift`, `LedgerTabView.swift`, and `SettingsTabView.swift`**

Requirements:
- `AssetsTabView`: In personal ledgers (`activeLedger?.kind == .personal`), display **"工时与计薪"** Liquid Glass card showing active profile summary (today status, monthly total hours, standard vs actual hourly rate or unsettled hourly earnings) with `NavigationLink` to `WorkHoursHomeView` (when no profile yet, show inviting setup CTA).
- `LedgerTabView`: When active ledger is `.personal`, `environment.workReminderEnabled == true`, and `unloggedActiveProfiles(ledgerID:workDate:today)` is non-empty, display a lightweight Liquid Glass **"今日工时未打卡"** banner tapping straight into `WorkLogCheckInSheet`.
- `SettingsTabView`: Add **"工时打卡提醒"** row in preferences/automation section showing current reminder state (`"每日 21:00"` / `"未开启"`) and opening `WorkReminderSettingsSheet`.

- [ ] **Step 2: Run full verification (`swift test` + `xcodebuild` + Simulator install/launch + screenshot check)**

Run:
```bash
swift test --package-path Packages/LedgerCore && \
xcodebuild -project JiZhang.xcodeproj -scheme JiZhang -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -derivedDataPath /tmp/jizhang-sim-build build
```
Install & launch `com.local.jizhang` on booted `iPhone 18 Pro Max` simulator, wait 3s, verify process alive with zero new crash reports, and capture a sanity screenshot.

- [ ] **Step 3: Commit**

```bash
git add App/JiZhangApp/Features/Assets/AssetsTabView.swift \
        App/JiZhangApp/Features/Ledger/LedgerTabView.swift \
        App/JiZhangApp/Features/Settings/SettingsTabView.swift
git commit -m "feat(app): wire Work Hours cards, today check-in banner, and reminder settings across tabs"
```
