import Foundation
import GRDB
import Testing
@testable import LedgerCore

private func makeWorkTestContext() throws -> (
    db: DatabaseManager,
    ctx: BootstrapContext,
    accountRepo: AccountRepository,
    ledgerRepo: LedgerRepository,
    txRepo: TransactionRepository,
    salaryRepo: SalaryRepository,
    workRepo: WorkLogRepository,
    cnyAccount: Account
) {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let accountRepo = AccountRepository(database: db)
    let ledgerRepo = LedgerRepository(database: db)
    let txRepo = TransactionRepository(database: db)
    let salaryRepo = SalaryRepository(database: db)
    let workRepo = WorkLogRepository(database: db)
    let cnyAccount = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "招商储蓄卡",
            type: .debitCard,
            currencyCode: "CNY",
            initialBalanceMinor: 0,
            actorID: ctx.userID
        )
    )
    return (db, ctx, accountRepo, ledgerRepo, txRepo, salaryRepo, workRepo, cnyAccount)
}

@Test func workProfileCRUDValidationAndImmutabilityWithLogs() throws {
    let env = try makeWorkTestContext()
    let sharedLedger = try env.ledgerRepo.createLedger(
        name: "情侣共享",
        kind: .sharedReserved,
        ownerID: env.ctx.userID
    )
    let otherPersonal = try env.ledgerRepo.createLedger(
        name: "副账本",
        kind: .personal,
        ownerID: env.ctx.userID
    )
    let usdAccount = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: env.ctx.ledgerID,
            name: "美元账户",
            type: .debitCard,
            currencyCode: "USD",
            actorID: env.ctx.userID
        )
    )
    let otherLedgerAccount = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: otherPersonal.id,
            name: "副账本卡",
            type: .debitCard,
            currencyCode: "CNY",
            actorID: env.ctx.userID
        )
    )
    var archivedAccount = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: env.ctx.ledgerID,
            name: "旧卡",
            type: .debitCard,
            currencyCode: "CNY",
            actorID: env.ctx.userID
        )
    )
    archivedAccount = try env.accountRepo.setAccountArchived(
        id: archivedAccount.id,
        isArchived: true,
        actorID: env.ctx.userID
    )

    let outboxCountBefore = try env.db.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
    }

    // Non-personal ledger rejected
    #expect(throws: WorkLogRepositoryError.nonPersonalLedgerNotAllowed(sharedLedger.id)) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: sharedLedger.id,
                name: "主业",
                payMode: .monthly,
                monthlySalaryMinor: 1_000_000
            )
        )
    }

    // Blank name & invalid currency
    #expect(throws: WorkLogRepositoryError.invalidName) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "   ",
                payMode: .monthly,
                monthlySalaryMinor: 1_000_000
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.invalidCurrencyCode("CN1")) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "主业",
                payMode: .monthly,
                currencyCode: "CN1",
                monthlySalaryMinor: 1_000_000
            )
        )
    }

    // Monthly requires monthlySalaryMinor > 0; hourly requires hourlyRateMinor > 0
    #expect(throws: WorkLogRepositoryError.invalidAmount) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "月薪",
                payMode: .monthly,
                monthlySalaryMinor: nil
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.invalidAmount) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "月薪",
                payMode: .monthly,
                monthlySalaryMinor: 0
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.invalidAmount) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "兼职",
                payMode: .hourly,
                hourlyRateMinor: nil
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.invalidAmount) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "兼职",
                payMode: .hourly,
                hourlyRateMinor: -500
            )
        )
    }

    // Multiplier allowlist {0, 100, 150, 200, 300}
    #expect(throws: WorkLogRepositoryError.invalidOvertimeMultiplier(125)) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "月薪",
                payMode: .monthly,
                monthlySalaryMinor: 1_000_000,
                defaultOvertimeMultiplierBps: 125
            )
        )
    }

    // defaultRegularMinutes & standardMonthlyMinutes bounds
    #expect(throws: WorkLogRepositoryError.invalidDuration) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "月薪",
                payMode: .monthly,
                monthlySalaryMinor: 1_000_000,
                defaultRegularMinutes: 1441
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.invalidDuration) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "月薪",
                payMode: .monthly,
                monthlySalaryMinor: 1_000_000,
                standardMonthlyMinutes: 0
            )
        )
    }

    // defaultAccountID validation: archived, receivable, cross-currency, cross-ledger
    #expect(throws: WorkLogRepositoryError.archivedAccountNotAllowed(archivedAccount.id)) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "兼职",
                payMode: .hourly,
                hourlyRateMinor: 10_000,
                defaultAccountID: archivedAccount.id
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.receivableAccountNotAllowed(env.ctx.receivableAccountID)) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "兼职",
                payMode: .hourly,
                hourlyRateMinor: 10_000,
                defaultAccountID: env.ctx.receivableAccountID
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.currencyMismatch(expected: "CNY", actual: "USD")) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "兼职",
                payMode: .hourly,
                currencyCode: "cny",
                hourlyRateMinor: 10_000,
                defaultAccountID: usdAccount.id
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.crossLedgerReference(expectedLedgerID: env.ctx.ledgerID, entityID: otherLedgerAccount.id)) {
        _ = try env.workRepo.createProfile(
            CreateWorkProfileInput(
                ledgerID: env.ctx.ledgerID,
                name: "兼职",
                payMode: .hourly,
                hourlyRateMinor: 10_000,
                defaultAccountID: otherLedgerAccount.id
            )
        )
    }

    // Valid create normalizes currency code and trims name
    var profile = try env.workRepo.createProfile(
        CreateWorkProfileInput(
            ledgerID: env.ctx.ledgerID,
            name: "  主业研发  ",
            payMode: .monthly,
            currencyCode: "cny",
            monthlySalaryMinor: 1_740_000,
            defaultOvertimeMultiplierBps: 150,
            defaultAccountID: env.cnyAccount.id
        )
    )
    #expect(profile.name == "主业研发")
    #expect(profile.currencyCode == "CNY")
    #expect(profile.standardMonthlyMinutes == 10_440)
    #expect(profile.defaultRegularMinutes == 480)
    #expect(profile.hourlyRateMinor == nil)

    // Before any active logs exist, payMode and currencyCode CAN be changed.
    profile = try env.workRepo.updateProfile(
        UpdateWorkProfileInput(
            id: profile.id,
            name: "临时小时工",
            payMode: .hourly,
            currencyCode: "USD",
            hourlyRateMinor: 5_000,
            defaultOvertimeMultiplierBps: 100,
            defaultAccountID: usdAccount.id
        )
    )
    #expect(profile.payMode == .hourly)
    #expect(profile.currencyCode == "USD")
    #expect(profile.monthlySalaryMinor == nil)

    // Revert back to CNY monthly, then create a log and soft-delete it: still mutable!
    profile = try env.workRepo.updateProfile(
        UpdateWorkProfileInput(
            id: profile.id,
            name: "主业研发",
            payMode: .monthly,
            currencyCode: "CNY",
            monthlySalaryMinor: 1_740_000,
            defaultOvertimeMultiplierBps: 150,
            defaultAccountID: env.cnyAccount.id
        )
    )
    let tempLog = try env.workRepo.upsertLog(
        UpsertWorkLogInput(
            profileID: profile.id,
            workDate: "2026-12-01",
            regularMinutes: 480,
            overtimeMinutes: 60
        )
    )
    #expect(tempLog.overtimeMultiplierBps == 150)
    try env.workRepo.softDeleteLog(id: tempLog.id)
    profile = try env.workRepo.updateProfile(
        UpdateWorkProfileInput(
            id: profile.id,
            name: "主业研发",
            payMode: .hourly,
            currencyCode: "USD",
            hourlyRateMinor: 10_000,
            defaultOvertimeMultiplierBps: 100,
            defaultAccountID: usdAccount.id
        )
    )
    #expect(profile.payMode == .hourly)

    // Now add an active mixed regular + overtime log: payMode and currencyCode become immutable.
    let activeLog = try env.workRepo.upsertLog(
        UpsertWorkLogInput(
            profileID: profile.id,
            workDate: "2026-12-02",
            regularMinutes: 480,
            overtimeMinutes: 60,
            overtimeMultiplierBps: 150
        )
    )
    let originalSnapshotEarned = activeLog.computedEarnedMinor
    #expect(originalSnapshotEarned == 95_000)
    let summaryBeforeRateChange = try env.workRepo.monthlySummary(profileID: profile.id, year: 2026, month: 12)
    #expect(summaryBeforeRateChange.totalOvertimeEarnedMinor == 15_000)

    #expect(throws: WorkLogRepositoryError.cannotChangePayModeWithLogs(profile.id)) {
        _ = try env.workRepo.updateProfile(
            UpdateWorkProfileInput(
                id: profile.id,
                name: "改月薪",
                payMode: .monthly,
                currencyCode: "USD",
                monthlySalaryMinor: 1_000_000
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.cannotChangeCurrencyWithLogs(profile.id)) {
        _ = try env.workRepo.updateProfile(
            UpdateWorkProfileInput(
                id: profile.id,
                name: "改币种",
                payMode: .hourly,
                currencyCode: "CNY",
                hourlyRateMinor: 10_000
            )
        )
    }

    // Giving a raise keeps historical log snapshot intact.
    profile = try env.workRepo.updateProfile(
        UpdateWorkProfileInput(
            id: profile.id,
            name: "涨薪兼职",
            payMode: .hourly,
            currencyCode: "USD",
            hourlyRateMinor: 12_000,
            defaultOvertimeMultiplierBps: 200,
            defaultAccountID: usdAccount.id
        )
    )
    let logsAfterRaise = try env.workRepo.listLogs(profileID: profile.id)
    #expect(logsAfterRaise.count == 1)
    #expect(logsAfterRaise[0].computedEarnedMinor == originalSnapshotEarned)
    let summaryAfterRaise = try env.workRepo.monthlySummary(profileID: profile.id, year: 2026, month: 12)
    #expect(summaryAfterRaise.totalOvertimeEarnedMinor == 15_000)
    #expect(summaryAfterRaise.totalEarnedMinor == originalSnapshotEarned)

    // Lowering the hourly rate also keeps historical overtime share unchanged.
    profile = try env.workRepo.updateProfile(
        UpdateWorkProfileInput(
            id: profile.id,
            name: "降薪兼职",
            payMode: .hourly,
            currencyCode: "USD",
            hourlyRateMinor: 5_000,
            defaultOvertimeMultiplierBps: 200,
            defaultAccountID: usdAccount.id
        )
    )
    let summaryAfterCut = try env.workRepo.monthlySummary(profileID: profile.id, year: 2026, month: 12)
    #expect(summaryAfterCut.totalOvertimeEarnedMinor == 15_000)
    #expect(summaryAfterCut.totalEarnedMinor == originalSnapshotEarned)

    // setProfileActive & softDeleteProfile
    profile = try env.workRepo.setProfileActive(id: profile.id, isActive: false)
    #expect(!profile.isActive)
    #expect(try env.workRepo.listProfiles(ledgerID: env.ctx.ledgerID, includeInactive: false).isEmpty)
    #expect(try env.workRepo.listProfiles(ledgerID: env.ctx.ledgerID, includeInactive: true).count == 1)
    try env.workRepo.softDeleteProfile(id: profile.id)
    #expect(try env.workRepo.listProfiles(ledgerID: env.ctx.ledgerID, includeInactive: true).isEmpty)

    // Zero sync_outbox rows emitted for work_profiles / work_logs
    let outboxCountAfter = try env.db.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
    }
    #expect(outboxCountAfter == outboxCountBefore)
}

@Test func monthlyDualHourlyRatesAndOvertimeMath() throws {
    let env = try makeWorkTestContext()
    let profile = try env.workRepo.createProfile(
        CreateWorkProfileInput(
            ledgerID: env.ctx.ledgerID,
            name: "核心研发",
            payMode: .monthly,
            monthlySalaryMinor: 1_740_000,
            standardMonthlyMinutes: 10_440,
            defaultRegularMinutes: 480,
            defaultOvertimeMultiplierBps: 0
        )
    )

    // Empty month -> actual rates are nil, standard rate still computed
    let emptySummary = try env.workRepo.monthlySummary(profileID: profile.id, year: 2026, month: 10)
    #expect(emptySummary.yearMonth == "2026-10")
    #expect(emptySummary.standardHourlyRateMinor == 10_000)
    #expect(emptySummary.actualHourlyByProfileMinor == nil)
    #expect(emptySummary.actualHourlyByNetPayMinor == nil)
    #expect(emptySummary.matchedNetPayMinor == nil)
    #expect(emptySummary.totalLoggedMinutes == 0)

    // Strict Gregorian workDate validation
    for badDate in ["2026-02-29", "2026-04-31", "2026-13-01", "2026-1-1", "2026-12-01 "] {
        #expect(throws: WorkLogRepositoryError.invalidWorkDate(badDate)) {
            _ = try env.workRepo.upsertLog(
                UpsertWorkLogInput(profileID: profile.id, workDate: badDate, regularMinutes: 480)
            )
        }
    }
    // Leap day is valid
    let leapLog = try env.workRepo.upsertLog(
        UpsertWorkLogInput(profileID: profile.id, workDate: "2024-02-29", regularMinutes: 480)
    )
    #expect(leapLog.workDate == "2024-02-29")

    // Duration validation
    #expect(throws: WorkLogRepositoryError.invalidDuration) {
        _ = try env.workRepo.upsertLog(
            UpsertWorkLogInput(profileID: profile.id, workDate: "2026-11-01", regularMinutes: 0, overtimeMinutes: 0)
        )
    }
    #expect(throws: WorkLogRepositoryError.invalidDuration) {
        _ = try env.workRepo.upsertLog(
            UpsertWorkLogInput(profileID: profile.id, workDate: "2026-11-01", regularMinutes: 900, overtimeMinutes: 600)
        )
    }

    // Unpaid overtime lowers actualHourlyByProfileMinor
    let unpaidOT = try env.workRepo.upsertLog(
        UpsertWorkLogInput(
            profileID: profile.id,
            workDate: "2026-11-02",
            regularMinutes: 480,
            overtimeMinutes: 120
        )
    )
    #expect(unpaidOT.overtimeMultiplierBps == 0)
    #expect(unpaidOT.computedEarnedMinor == 0)

    // Duplicate upsert on same date updates instead of inserting
    let updatedUnpaid = try env.workRepo.upsertLog(
        UpsertWorkLogInput(
            profileID: profile.id,
            workDate: "2026-11-02",
            regularMinutes: 480,
            overtimeMinutes: 120,
            note: "发布夜"
        )
    )
    #expect(updatedUnpaid.id == unpaidOT.id)
    #expect(updatedUnpaid.note == "发布夜")

    // Rest day zeros minutes & earnings
    let restLog = try env.workRepo.upsertLog(
        UpsertWorkLogInput(
            profileID: profile.id,
            workDate: "2026-11-03",
            isRestDay: true,
            regularMinutes: 480,
            overtimeMinutes: 60
        )
    )
    #expect(restLog.isRestDay)
    #expect(restLog.regularMinutes == 0)
    #expect(restLog.overtimeMinutes == 0)
    #expect(restLog.computedEarnedMinor == 0)

    // Check November: 1 logged day (600 min), 1 rest day, 0 OT pay
    // actualHourlyByProfileMinor = round(1_740_000 * 60 / 600) = 174_000
    let novSummary = try env.workRepo.monthlySummary(profileID: profile.id, year: 2026, month: 11)
    #expect(novSummary.loggedDayCount == 1)
    #expect(novSummary.restDayCount == 1)
    #expect(novSummary.totalRegularMinutes == 480)
    #expect(novSummary.totalOvertimeMinutes == 120)
    #expect(novSummary.totalLoggedMinutes == 600)
    #expect(novSummary.totalOvertimeEarnedMinor == 0)
    #expect(novSummary.actualHourlyByProfileMinor == 174_000)
    #expect(novSummary.actualHourlyByNetPayMinor == nil)

    // Paid overtime month (2026-12): 20 * 480 + 840 = 10440 reg mins, plus 60m @1.5x + 60m @2.0x
    // Use 18 days * 580m? Easier: 10 days * 1044m = 10440 reg mins + 2 days OT
    for day in 1...10 {
        _ = try env.workRepo.upsertLog(
            UpsertWorkLogInput(
                profileID: profile.id,
                workDate: String(format: "2026-12-%02d", day),
                regularMinutes: 1044
            )
        )
    }
    let ot15 = try env.workRepo.upsertLog(
        UpsertWorkLogInput(
            profileID: profile.id,
            workDate: "2026-12-11",
            regularMinutes: 0,
            overtimeMinutes: 60,
            overtimeMultiplierBps: 150
        )
    )
    let ot20 = try env.workRepo.upsertLog(
        UpsertWorkLogInput(
            profileID: profile.id,
            workDate: "2026-12-12",
            regularMinutes: 0,
            overtimeMinutes: 60,
            overtimeMultiplierBps: 200
        )
    )
    #expect(ot15.computedEarnedMinor == 15_000)
    #expect(ot20.computedEarnedMinor == 20_000)

    // Record matching salary slip with netPayMinor = 1_400_000
    _ = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-12",
            payDateMs: 1_796_083_200_000,
            salaryAccountID: env.cnyAccount.id,
            baseSalaryMinor: 1_740_000,
            taxMinor: 140_000,
            socialSecurityMinor: 200_000,
            actorID: env.ctx.userID
        )
    )

    // totalLoggedMinutes = 10440 + 120 = 10560
    // totalOvertimeEarnedMinor = 35_000
    // totalEarnedMinor = 1_775_000
    // actualHourlyByProfileMinor = round(1_775_000 * 60 / 10560) = round(10085.227...) = 10_085
    // actualHourlyByNetPayMinor = round(1_400_000 * 60 / 10560) = round(7954.545...) = 7_955
    let decSummary = try env.workRepo.monthlySummary(profileID: profile.id, year: 2026, month: 12)
    #expect(decSummary.standardHourlyRateMinor == 10_000)
    #expect(decSummary.totalOvertimeEarnedMinor == 35_000)
    #expect(decSummary.totalEarnedMinor == 1_775_000)
    #expect(decSummary.totalLoggedMinutes == 10_560)
    #expect(decSummary.actualHourlyByProfileMinor == 10_085)
    #expect(decSummary.matchedNetPayMinor == 1_400_000)
    #expect(decSummary.actualHourlyByNetPayMinor == 7_955)

    // Non-divisible standard rate plain rounding check: 1_000_000 * 60 / 10440 = 5747.126... -> 5747
    let oddProfile = try env.workRepo.createProfile(
        CreateWorkProfileInput(
            ledgerID: env.ctx.ledgerID,
            name: "非整除月薪",
            payMode: .monthly,
            monthlySalaryMinor: 1_000_000,
            standardMonthlyMinutes: 10_440
        )
    )
    let oddSummary = try env.workRepo.monthlySummary(profileID: oddProfile.id, year: 2026, month: 12)
    #expect(oddSummary.standardHourlyRateMinor == 5_747)
}

@Test func hourlyEarningsSettlementLocksAndSoftDeleteUnlock() throws {
    let env = try makeWorkTestContext()
    let usdAccount = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: env.ctx.ledgerID,
            name: "美元卡",
            type: .debitCard,
            currencyCode: "USD",
            actorID: env.ctx.userID
        )
    )
    let secondCNYAccount = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: env.ctx.ledgerID,
            name: "建行储蓄卡",
            type: .debitCard,
            currencyCode: "CNY",
            actorID: env.ctx.userID
        )
    )
    var archivedCNYAccount = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: env.ctx.ledgerID,
            name: "停用卡",
            type: .debitCard,
            currencyCode: "CNY",
            actorID: env.ctx.userID
        )
    )
    archivedCNYAccount = try env.accountRepo.setAccountArchived(
        id: archivedCNYAccount.id,
        isArchived: true,
        actorID: env.ctx.userID
    )
    let monthlyProfile = try env.workRepo.createProfile(
        CreateWorkProfileInput(
            ledgerID: env.ctx.ledgerID,
            name: "月薪主业",
            payMode: .monthly,
            monthlySalaryMinor: 1_000_000
        )
    )
    let monthlyLog = try env.workRepo.upsertLog(
        UpsertWorkLogInput(profileID: monthlyProfile.id, workDate: "2026-12-01", regularMinutes: 480)
    )

    let hourlyProfile = try env.workRepo.createProfile(
        CreateWorkProfileInput(
            ledgerID: env.ctx.ledgerID,
            name: "私密兼职项目X",
            payMode: .hourly,
            currencyCode: "CNY",
            hourlyRateMinor: 10_001,
            defaultOvertimeMultiplierBps: 150,
            defaultAccountID: env.cnyAccount.id
        )
    )

    // 8h30m (510m) regular + 1h15m (75m) OT @ 1.5x (150 bps)
    // (10001*510*100 + 10001*75*150) / 6000 = 622_562_250 / 6000 = 103_760.375 -> single plain round = 103_760
    let log1 = try env.workRepo.upsertLog(
        UpsertWorkLogInput(
            profileID: hourlyProfile.id,
            workDate: "2026-12-01",
            regularMinutes: 510,
            overtimeMinutes: 75,
            note: "客户机密需求"
        )
    )
    #expect(log1.computedEarnedMinor == 103_760)

    // 0h regular + 1h15m (75m) OT @ 2.0x (200 bps)
    // 10001 * 75 * 200 / 6000 = 25_002.5 -> plain round = 25_003
    let log2 = try env.workRepo.upsertLog(
        UpsertWorkLogInput(
            profileID: hourlyProfile.id,
            workDate: "2026-12-02",
            regularMinutes: 0,
            overtimeMinutes: 75,
            overtimeMultiplierBps: 200
        )
    )
    #expect(log2.computedEarnedMinor == 25_003)

    let restLog = try env.workRepo.upsertLog(
        UpsertWorkLogInput(profileID: hourlyProfile.id, workDate: "2026-12-03", isRestDay: true)
    )

    // Validation rejections before settlement
    let settledAtMs: Int64 = 1_796_256_000_000
    #expect(throws: WorkLogRepositoryError.settlementRequiresHourlyProfile(monthlyProfile.id)) {
        _ = try env.workRepo.settleWorkLogs(
            SettleWorkLogsInput(
                profileID: monthlyProfile.id,
                logIDs: [monthlyLog.id],
                accountID: env.cnyAccount.id,
                occurredAtMs: settledAtMs,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.emptySettlementLogs) {
        _ = try env.workRepo.settleWorkLogs(
            SettleWorkLogsInput(
                profileID: hourlyProfile.id,
                logIDs: [],
                accountID: env.cnyAccount.id,
                occurredAtMs: settledAtMs,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.duplicateSettlementLog(log1.id)) {
        _ = try env.workRepo.settleWorkLogs(
            SettleWorkLogsInput(
                profileID: hourlyProfile.id,
                logIDs: [log1.id, log1.id],
                accountID: env.cnyAccount.id,
                occurredAtMs: settledAtMs,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.currencyMismatch(expected: "CNY", actual: "USD")) {
        _ = try env.workRepo.settleWorkLogs(
            SettleWorkLogsInput(
                profileID: hourlyProfile.id,
                logIDs: [log1.id],
                accountID: usdAccount.id,
                occurredAtMs: settledAtMs,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.archivedAccountNotAllowed(archivedCNYAccount.id)) {
        _ = try env.workRepo.settleWorkLogs(
            SettleWorkLogsInput(
                profileID: hourlyProfile.id,
                logIDs: [log1.id],
                accountID: archivedCNYAccount.id,
                occurredAtMs: settledAtMs,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.invalidSettlementLog(restLog.id)) {
        _ = try env.workRepo.settleWorkLogs(
            SettleWorkLogsInput(
                profileID: hourlyProfile.id,
                logIDs: [restLog.id],
                accountID: env.cnyAccount.id,
                occurredAtMs: settledAtMs,
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: WorkLogRepositoryError.invalidSettlementLog(monthlyLog.id)) {
        _ = try env.workRepo.settleWorkLogs(
            SettleWorkLogsInput(
                profileID: hourlyProfile.id,
                logIDs: [monthlyLog.id],
                accountID: env.cnyAccount.id,
                occurredAtMs: settledAtMs,
                actorID: env.ctx.userID
            )
        )
    }

    let outboxBeforeSettle = try env.db.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
    }

    // Valid settlement emits sanitized "工时结算" income & locks logs
    let settlement = try env.workRepo.settleWorkLogs(
        SettleWorkLogsInput(
            profileID: hourlyProfile.id,
            logIDs: [log1.id, log2.id],
            accountID: env.cnyAccount.id,
            occurredAtMs: settledAtMs,
            actorID: env.ctx.userID
        )
    )
    #expect(settlement.transaction.kind == .income)
    #expect(settlement.transaction.amountMinor == 128_763)
    #expect(settlement.transaction.note == "工时结算")
    #expect(settlement.transaction.merchant == nil)
    #expect(settlement.settledLogs.count == 2)
    #expect(settlement.settledLogs.allSatisfy { $0.settledTransactionID == settlement.transaction.id })

    let incomeSalaryCategory = try env.ledgerRepo.listCategories(ledgerID: env.ctx.ledgerID, direction: .income)
        .first { $0.name == "工资" }
    #expect(settlement.transaction.categoryID == incomeSalaryCategory?.id)

    // Only the .transaction row was added to sync_outbox, and no private text leaked
    let newOutboxRows = try env.db.reader.read { db in
        try Row.fetchAll(
            db,
            sql: "SELECT entity_type, payload_json FROM sync_outbox ORDER BY rowid DESC LIMIT ?",
            arguments: [1]
        )
    }
    let outboxAfterSettle = try env.db.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox") ?? 0
    }
    #expect(outboxAfterSettle == outboxBeforeSettle + 1)
    #expect(newOutboxRows[0]["entity_type"] == "transaction")
    let outboxPayload: String = newOutboxRows[0]["payload_json"]
    #expect(!outboxPayload.contains("私密兼职项目X"))
    #expect(!outboxPayload.contains("客户机密需求"))

    // Summary reflects settled vs unsettled amounts
    let settledSummary = try env.workRepo.monthlySummary(profileID: hourlyProfile.id, year: 2026, month: 12)
    #expect(settledSummary.totalEarnedMinor == 128_763)
    #expect(settledSummary.settledEarnedMinor == 128_763)
    #expect(settledSummary.unsettledEarnedMinor == 0)

    // Bidirectional lock 1: editing, deleting, or re-settling settled work_log fails
    #expect(throws: WorkLogRepositoryError.workLogAlreadySettled(log1.id)) {
        _ = try env.workRepo.upsertLog(
            UpsertWorkLogInput(profileID: hourlyProfile.id, workDate: "2026-12-01", regularMinutes: 480)
        )
    }
    #expect(throws: WorkLogRepositoryError.workLogAlreadySettled(log1.id)) {
        try env.workRepo.softDeleteLog(id: log1.id)
    }
    #expect(throws: WorkLogRepositoryError.workLogAlreadySettled(log1.id)) {
        _ = try env.workRepo.settleWorkLogs(
            SettleWorkLogsInput(
                profileID: hourlyProfile.id,
                logIDs: [log1.id],
                accountID: env.cnyAccount.id,
                occurredAtMs: settledAtMs,
                actorID: env.ctx.userID
            )
        )
    }

    // Bidirectional lock 2: changing amount or account on settled income tx fails
    #expect(throws: TransactionValidationError.cannotModifySettledWorkIncome(settlement.transaction.id)) {
        _ = try env.txRepo.updateTransaction(
            UpdateTransactionInput(
                transactionID: settlement.transaction.id,
                amountMinor: 100_000,
                occurredAtMs: settledAtMs,
                accountID: env.cnyAccount.id,
                categoryID: settlement.transaction.categoryID,
                note: "工时结算",
                actorID: env.ctx.userID
            )
        )
    }
    #expect(throws: TransactionValidationError.cannotModifySettledWorkIncome(settlement.transaction.id)) {
        _ = try env.txRepo.updateTransaction(
            UpdateTransactionInput(
                transactionID: settlement.transaction.id,
                amountMinor: 128_763,
                occurredAtMs: settledAtMs,
                accountID: secondCNYAccount.id,
                categoryID: settlement.transaction.categoryID,
                note: "工时结算",
                actorID: env.ctx.userID
            )
        )
    }

    // Non-amount/account note edit on settled income tx remains allowed
    let noteUpdated = try env.txRepo.updateTransaction(
        UpdateTransactionInput(
            transactionID: settlement.transaction.id,
            amountMinor: 128_763,
            occurredAtMs: settledAtMs,
            accountID: env.cnyAccount.id,
            categoryID: settlement.transaction.categoryID,
            note: "工时结算-12月",
            actorID: env.ctx.userID
        )
    )
    #expect(noteUpdated.transaction.note == "工时结算-12月")

    // Soft-deleting the settlement income tx atomically unlocks work_logs
    try env.txRepo.softDeleteTransaction(id: settlement.transaction.id, actorID: env.ctx.userID)
    let unlockedLogs = try env.workRepo.listLogs(profileID: hourlyProfile.id, unsettledOnly: true)
    #expect(unlockedLogs.count == 3)
    #expect(unlockedLogs.allSatisfy { $0.settledTransactionID == nil })

    let unlockedSummary = try env.workRepo.monthlySummary(profileID: hourlyProfile.id, year: 2026, month: 12)
    #expect(unlockedSummary.settledEarnedMinor == 0)
    #expect(unlockedSummary.unsettledEarnedMinor == 128_763)

    // Unlocked log can now be edited and soft-deleted
    let editedLog1 = try env.workRepo.upsertLog(
        UpsertWorkLogInput(profileID: hourlyProfile.id, workDate: "2026-12-01", regularMinutes: 480)
    )
    #expect(editedLog1.id == log1.id)
    try env.workRepo.softDeleteLog(id: log2.id)
}

@Test func monthlySummaryIgnoresCrossCurrencySalaryRecord() throws {
    let env = try makeWorkTestContext()
    let usdAccount = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: env.ctx.ledgerID,
            name: "美元工资卡",
            type: .debitCard,
            currencyCode: "USD",
            actorID: env.ctx.userID
        )
    )
    let usdProfile = try env.workRepo.createProfile(
        CreateWorkProfileInput(
            ledgerID: env.ctx.ledgerID,
            name: "海外远程主业",
            payMode: .monthly,
            currencyCode: "USD",
            monthlySalaryMinor: 600_000,
            standardMonthlyMinutes: 9_600
        )
    )
    _ = try env.workRepo.upsertLog(
        UpsertWorkLogInput(profileID: usdProfile.id, workDate: "2026-12-01", regularMinutes: 480)
    )
    _ = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-12",
            payDateMs: 1_796_083_200_000,
            salaryAccountID: env.cnyAccount.id,
            baseSalaryMinor: 2_000_000,
            actorID: env.ctx.userID
        )
    )

    let crossCurrencySummary = try env.workRepo.monthlySummary(profileID: usdProfile.id, year: 2026, month: 12)
    #expect(crossCurrencySummary.matchedNetPayMinor == nil)
    #expect(crossCurrencySummary.actualHourlyByNetPayMinor == nil)

    _ = try env.workRepo.upsertLog(
        UpsertWorkLogInput(profileID: usdProfile.id, workDate: "2027-01-05", regularMinutes: 480)
    )
    _ = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2027-01",
            payDateMs: 1_799_107_200_000,
            salaryAccountID: usdAccount.id,
            baseSalaryMinor: 500_000,
            actorID: env.ctx.userID
        )
    )

    let sameCurrencySummary = try env.workRepo.monthlySummary(profileID: usdProfile.id, year: 2027, month: 1)
    #expect(sameCurrencySummary.matchedNetPayMinor == 500_000)
    #expect(sameCurrencySummary.actualHourlyByNetPayMinor == 62_500)
}

@Test func settleWorkLogsRespectsDefaultToSalaryCategoryFlag() throws {
    let env = try makeWorkTestContext()
    let hourlyProfile = try env.workRepo.createProfile(
        CreateWorkProfileInput(
            ledgerID: env.ctx.ledgerID,
            name: "兼职咨询",
            payMode: .hourly,
            currencyCode: "CNY",
            hourlyRateMinor: 20_000,
            defaultAccountID: env.cnyAccount.id
        )
    )
    let log1 = try env.workRepo.upsertLog(
        UpsertWorkLogInput(profileID: hourlyProfile.id, workDate: "2026-12-01", regularMinutes: 60)
    )
    let log2 = try env.workRepo.upsertLog(
        UpsertWorkLogInput(profileID: hourlyProfile.id, workDate: "2026-12-02", regularMinutes: 60)
    )
    let salaryCategory = try env.ledgerRepo.listCategories(ledgerID: env.ctx.ledgerID, direction: .income)
        .first { $0.name == "工资" }
    #expect(salaryCategory != nil)

    let uncategorized = try env.workRepo.settleWorkLogs(
        SettleWorkLogsInput(
            profileID: hourlyProfile.id,
            logIDs: [log1.id],
            accountID: env.cnyAccount.id,
            categoryID: nil,
            defaultToSalaryCategory: false,
            occurredAtMs: 1_796_256_000_000,
            actorID: env.ctx.userID
        )
    )
    #expect(uncategorized.transaction.categoryID == nil)

    let defaulted = try env.workRepo.settleWorkLogs(
        SettleWorkLogsInput(
            profileID: hourlyProfile.id,
            logIDs: [log2.id],
            accountID: env.cnyAccount.id,
            categoryID: nil,
            defaultToSalaryCategory: true,
            occurredAtMs: 1_796_342_400_000,
            actorID: env.ctx.userID
        )
    )
    #expect(defaulted.transaction.categoryID == salaryCategory?.id)
}

@Test func unloggedActiveProfilesAndPersonalLedgerResolution() throws {
    let emptyDB = try DatabaseManager.inMemory()
    let emptyWorkRepo = WorkLogRepository(database: emptyDB)
    #expect(try emptyWorkRepo.resolvePersonalWorkLedgerID(preferredLedgerID: UUID()) == nil)

    let env = try makeWorkTestContext()
    let sharedLedger = try env.ledgerRepo.createLedger(
        name: "情侣账本",
        kind: .sharedReserved,
        ownerID: env.ctx.userID
    )
    let laterPersonal = try env.ledgerRepo.createLedger(
        name: "副个人账本",
        kind: .personal,
        ownerID: env.ctx.userID
    )

    // Preferred personal ledger wins; shared ledger falls back to earliest personal ledger
    #expect(try env.workRepo.resolvePersonalWorkLedgerID(preferredLedgerID: laterPersonal.id) == laterPersonal.id)
    #expect(try env.workRepo.resolvePersonalWorkLedgerID(preferredLedgerID: sharedLedger.id) == env.ctx.ledgerID)

    // No active profiles -> loggedDateSet is empty
    #expect(try env.workRepo.loggedDateSet(ledgerID: env.ctx.ledgerID, dates: ["2026-12-01"]).isEmpty)

    let second = try env.workRepo.createProfile(
        CreateWorkProfileInput(
            ledgerID: env.ctx.ledgerID,
            name: "第二项目",
            payMode: .hourly,
            hourlyRateMinor: 10_000,
            sortOrder: 20
        )
    )
    let first = try env.workRepo.createProfile(
        CreateWorkProfileInput(
            ledgerID: env.ctx.ledgerID,
            name: "第一项目",
            payMode: .monthly,
            monthlySalaryMinor: 1_000_000,
            sortOrder: 10
        )
    )
    _ = try env.workRepo.createProfile(
        CreateWorkProfileInput(
            ledgerID: env.ctx.ledgerID,
            name: "已停用项目",
            payMode: .hourly,
            hourlyRateMinor: 10_000,
            isActive: false,
            sortOrder: 0
        )
    )

    // Ordered by sort_order ASC, created_at ASC, id ASC; excludes inactive
    let initialUnlogged = try env.workRepo.unloggedActiveProfiles(ledgerID: env.ctx.ledgerID, workDate: "2026-12-01")
    #expect(initialUnlogged.map(\.id) == [first.id, second.id])

    // Logging only one profile does NOT mark date complete
    _ = try env.workRepo.upsertLog(
        UpsertWorkLogInput(profileID: first.id, workDate: "2026-12-01", regularMinutes: 480)
    )
    let remaining = try env.workRepo.unloggedActiveProfiles(ledgerID: env.ctx.ledgerID, workDate: "2026-12-01")
    #expect(remaining.map(\.id) == [second.id])
    #expect(try env.workRepo.loggedDateSet(ledgerID: env.ctx.ledgerID, dates: ["2026-12-01", "2026-12-02"]).isEmpty)

    // Resting the second profile completes 2026-12-01 (even while inactive profile has no log)
    _ = try env.workRepo.upsertLog(
        UpsertWorkLogInput(profileID: second.id, workDate: "2026-12-01", isRestDay: true)
    )
    #expect(try env.workRepo.unloggedActiveProfiles(ledgerID: env.ctx.ledgerID, workDate: "2026-12-01").isEmpty)
    #expect(try env.workRepo.loggedDateSet(ledgerID: env.ctx.ledgerID, dates: ["2026-12-01", "2026-12-02"]) == ["2026-12-01"])
}
