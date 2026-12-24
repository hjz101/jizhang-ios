import Foundation
import GRDB
import Testing
@testable import LedgerCore

private struct SalaryTestEnv {
    let db: DatabaseManager
    let ctx: BootstrapContext
    let ledgerRepo: LedgerRepository
    let accountRepo: AccountRepository
    let salaryRepo: SalaryRepository
    let salaryCard: Account
    let housingFund: Account
    let salaryCategory: LedgerCore.Category
}

private func makeSalaryTestEnv() throws -> SalaryTestEnv {
    let db = try DatabaseManager.inMemory()
    let ctx = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
    let ledgerRepo = LedgerRepository(database: db)
    let accountRepo = AccountRepository(database: db)
    let salaryRepo = SalaryRepository(database: db)

    let salaryCard = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "招商工资卡",
            type: .debitCard,
            initialBalanceMinor: 0,
            actorID: ctx.userID
        )
    )
    let housingFund = try accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: ctx.ledgerID,
            name: "公积金",
            type: .housingFund,
            initialBalanceMinor: 0,
            actorID: ctx.userID
        )
    )
    let salaryCategory = try ledgerRepo
        .listCategories(ledgerID: ctx.ledgerID, direction: .income)
        .first { $0.name == "工资" }!

    return SalaryTestEnv(
        db: db,
        ctx: ctx,
        ledgerRepo: ledgerRepo,
        accountRepo: accountRepo,
        salaryRepo: salaryRepo,
        salaryCard: salaryCard,
        housingFund: housingFund,
        salaryCategory: salaryCategory
    )
}

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

private func utcDate(year: Int, month: Int, day: Int) -> Date {
    utcCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: 10))!
}

private func utcMs(year: Int, month: Int, day: Int) -> Int64 {
    Int64((utcDate(year: year, month: month, day: day).timeIntervalSince1970 * 1000).rounded())
}

private func salaryOutboxEntityTypes(in db: DatabaseManager) throws -> [String] {
    try db.reader.read { conn in
        try String.fetchAll(
            conn,
            sql: """
            SELECT entity_type FROM sync_outbox
            WHERE entity_type LIKE '%salary%'
            """
        )
    }
}

private func activeSalaryCredits(in db: DatabaseManager, recordID: UUID) throws -> [Transaction] {
    try db.reader.read { conn in
        try Transaction
            .filter(
                Column("salary_record_id") == recordID.uuidString
                    && Column("kind") == TransactionKind.salaryCredit.rawValue
                    && Column("deleted_at") == nil
            )
            .fetchAll(conn)
    }
}

private func balanceMinor(in env: SalaryTestEnv, accountID: UUID) throws -> Int64 {
    try env.db.reader.read { db in
        try AccountRepository.balanceMinor(in: db, accountID: accountID)
    }
}

@Test func recordSalarySlipSplitsNetPayAndHousingFundAtomically() throws {
    let env = try makeSalaryTestEnv()

    let result = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-03",
            payDateMs: utcMs(year: 2026, month: 3, day: 15),
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 2_000_000,
            bonusMinor: 200_000,
            allowanceMinor: 0,
            taxMinor: 150_000,
            socialSecurityMinor: 180_000,
            housingFundPersonalMinor: 200_000,
            housingFundCompanyMinor: 200_000,
            otherDeductionMinor: 0,
            note: "三月工资",
            actorID: env.ctx.userID
        )
    )

    #expect(result.record.grossMinor == 2_200_000)
    #expect(result.record.netPayMinor == 1_670_000)
    #expect(result.netPayTransaction?.amountMinor == 1_670_000)
    #expect(result.netPayTransaction?.salaryComponent == .netPay)
    #expect(result.netPayTransaction?.salaryRecordID == result.record.id)
    #expect(result.netPayTransaction?.categoryID == env.salaryCategory.id)
    #expect(result.netPayTransaction?.accountID == env.salaryCard.id)
    #expect(result.netPayTransaction?.note == "2026-03 工资")

    #expect(result.housingFundTransaction?.amountMinor == 400_000)
    #expect(result.housingFundTransaction?.salaryComponent == .housingFund)
    #expect(result.housingFundTransaction?.salaryRecordID == result.record.id)
    #expect(result.housingFundTransaction?.categoryID == nil)
    #expect(result.housingFundTransaction?.accountID == env.housingFund.id)

    #expect(try balanceMinor(in: env, accountID: env.salaryCard.id) == 1_670_000)
    #expect(try balanceMinor(in: env, accountID: env.housingFund.id) == 400_000)
    #expect(try salaryOutboxEntityTypes(in: env.db).isEmpty)

    let txOutboxOps = try env.db.reader.read { db in
        try String.fetchAll(
            db,
            sql: """
            SELECT operation FROM sync_outbox
            WHERE entity_type = 'transaction' AND entity_id IN (?, ?)
            ORDER BY id ASC
            """,
            arguments: [
                result.netPayTransaction!.id.uuidString,
                result.housingFundTransaction!.id.uuidString
            ]
        )
    }
    #expect(txOutboxOps == ["insert", "insert"])
}

@Test func editAndDeleteSalarySlipCascadeTransactionsWithoutLeakingPrivateOutbox() throws {
    let env = try makeSalaryTestEnv()

    let created = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-04",
            payDateMs: utcMs(year: 2026, month: 4, day: 15),
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 2_000_000,
            bonusMinor: 200_000,
            taxMinor: 150_000,
            socialSecurityMinor: 180_000,
            housingFundPersonalMinor: 200_000,
            housingFundCompanyMinor: 200_000,
            actorID: env.ctx.userID
        )
    )
    let originalNetTxID = created.netPayTransaction!.id
    let originalFundTxID = created.housingFundTransaction!.id

    // Update bonus from ¥2,000 to ¥5,000 in place without duplicating salary_credit rows.
    let updatedBonus = try env.salaryRepo.updateSalarySlip(
        recordID: created.record.id,
        input: RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-04",
            payDateMs: utcMs(year: 2026, month: 4, day: 15),
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 2_000_000,
            bonusMinor: 500_000,
            taxMinor: 150_000,
            socialSecurityMinor: 180_000,
            housingFundPersonalMinor: 200_000,
            housingFundCompanyMinor: 200_000,
            actorID: env.ctx.userID
        )
    )

    #expect(updatedBonus.record.id == created.record.id)
    #expect(updatedBonus.record.grossMinor == 2_500_000)
    #expect(updatedBonus.record.netPayMinor == 1_970_000)
    #expect(updatedBonus.netPayTransaction?.id == originalNetTxID)
    #expect(updatedBonus.netPayTransaction?.syncVersion == 1)
    #expect(updatedBonus.housingFundTransaction?.id == originalFundTxID)
    #expect(updatedBonus.housingFundTransaction?.syncVersion == 0)
    #expect(try activeSalaryCredits(in: env.db, recordID: created.record.id).count == 2)
    #expect(try balanceMinor(in: env, accountID: env.salaryCard.id) == 1_970_000)
    #expect(try balanceMinor(in: env, accountID: env.housingFund.id) == 400_000)

    // Remove housing fund on edit -> soft-deletes old housing_fund credit cleanly.
    let removedFund = try env.salaryRepo.updateSalarySlip(
        recordID: created.record.id,
        input: RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-04",
            payDateMs: utcMs(year: 2026, month: 4, day: 15),
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: nil,
            baseSalaryMinor: 2_000_000,
            bonusMinor: 500_000,
            taxMinor: 150_000,
            socialSecurityMinor: 180_000,
            housingFundPersonalMinor: 0,
            housingFundCompanyMinor: 0,
            actorID: env.ctx.userID
        )
    )

    #expect(removedFund.housingFundTransaction == nil)
    #expect(removedFund.netPayTransaction?.id == originalNetTxID)
    #expect(try activeSalaryCredits(in: env.db, recordID: created.record.id).count == 1)
    #expect(try balanceMinor(in: env, accountID: env.housingFund.id) == 0)
    #expect(try balanceMinor(in: env, accountID: env.salaryCard.id) == 2_170_000)

    // Re-add housing fund -> inserts a fresh housing_fund credit without duplicating net_pay.
    let readdedFund = try env.salaryRepo.updateSalarySlip(
        recordID: created.record.id,
        input: RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-04",
            payDateMs: utcMs(year: 2026, month: 4, day: 15),
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 2_000_000,
            bonusMinor: 500_000,
            taxMinor: 150_000,
            socialSecurityMinor: 180_000,
            housingFundPersonalMinor: 200_000,
            housingFundCompanyMinor: 200_000,
            actorID: env.ctx.userID
        )
    )

    #expect(readdedFund.housingFundTransaction != nil)
    #expect(readdedFund.housingFundTransaction?.id != originalFundTxID)
    #expect(try activeSalaryCredits(in: env.db, recordID: created.record.id).count == 2)
    #expect(try balanceMinor(in: env, accountID: env.salaryCard.id) == 1_970_000)
    #expect(try balanceMinor(in: env, accountID: env.housingFund.id) == 400_000)

    // Soft-delete cascades to both active linked salary_credit transactions and returns balances to 0.
    try env.salaryRepo.softDeleteSalarySlip(recordID: created.record.id, actorID: env.ctx.userID)

    #expect(try activeSalaryCredits(in: env.db, recordID: created.record.id).isEmpty)
    #expect(try balanceMinor(in: env, accountID: env.salaryCard.id) == 0)
    #expect(try balanceMinor(in: env, accountID: env.housingFund.id) == 0)

    let deletedAt = try env.db.reader.read { db in
        try Int64.fetchOne(
            db,
            sql: "SELECT deleted_at FROM salary_records WHERE id = ?",
            arguments: [created.record.id.uuidString]
        )
    }
    #expect(deletedAt != nil)
    #expect(try salaryOutboxEntityTypes(in: env.db).isEmpty)

    let deleteOutboxCount = try env.db.reader.read { db in
        try Int.fetchOne(
            db,
            sql: """
            SELECT COUNT(*) FROM sync_outbox
            WHERE entity_type = 'transaction' AND operation = 'delete' AND entity_id IN (?, ?)
            """,
            arguments: [
                originalNetTxID.uuidString,
                readdedFund.housingFundTransaction!.id.uuidString
            ]
        ) ?? 0
    }
    #expect(deleteOutboxCount == 2)
}

@Test func annualSummaryAggregatesGrossTaxSocialSecurityHousingFundAndNetPay() throws {
    let env = try makeSalaryTestEnv()

    _ = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2025-12",
            payDateMs: utcMs(year: 2025, month: 12, day: 15),
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 1_800_000,
            actorID: env.ctx.userID
        )
    )

    _ = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-01",
            payDateMs: utcMs(year: 2026, month: 1, day: 15),
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 2_000_000,
            bonusMinor: 100_000,
            allowanceMinor: 50_000,
            taxMinor: 120_000,
            socialSecurityMinor: 180_000,
            housingFundPersonalMinor: 200_000,
            housingFundCompanyMinor: 200_000,
            otherDeductionMinor: 10_000,
            actorID: env.ctx.userID
        )
    )

    _ = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-02",
            payDateMs: utcMs(year: 2026, month: 2, day: 15),
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 2_000_000,
            bonusMinor: 300_000,
            allowanceMinor: 50_000,
            taxMinor: 160_000,
            socialSecurityMinor: 180_000,
            housingFundPersonalMinor: 200_000,
            housingFundCompanyMinor: 200_000,
            otherDeductionMinor: 0,
            actorID: env.ctx.userID
        )
    )

    let deletedMarch = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-03",
            payDateMs: utcMs(year: 2026, month: 3, day: 15),
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 2_000_000,
            actorID: env.ctx.userID
        )
    )
    try env.salaryRepo.softDeleteSalarySlip(recordID: deletedMarch.record.id, actorID: env.ctx.userID)

    let summary = try env.salaryRepo.annualSummary(ledgerID: env.ctx.ledgerID, year: 2026)
    #expect(summary.year == 2026)
    #expect(summary.recordCount == 2)
    #expect(summary.totalBaseSalaryMinor == 4_000_000)
    #expect(summary.totalBonusMinor == 400_000)
    #expect(summary.totalAllowanceMinor == 100_000)
    #expect(summary.totalGrossMinor == 4_500_000)
    #expect(summary.totalTaxMinor == 280_000)
    #expect(summary.totalSocialSecurityMinor == 360_000)
    #expect(summary.totalHousingFundPersonalMinor == 400_000)
    #expect(summary.totalHousingFundCompanyMinor == 400_000)
    #expect(summary.totalHousingFundMinor == 800_000)
    #expect(summary.totalOtherDeductionMinor == 10_000)
    #expect(summary.totalNetPayMinor == 3_450_000)
    #expect(summary.totalPackageMinor == 4_900_000)

    let records2026 = try env.salaryRepo.listSalaryRecords(ledgerID: env.ctx.ledgerID, year: 2026)
    #expect(records2026.map(\.yearMonth) == ["2026-02", "2026-01"])
    let allRecords = try env.salaryRepo.listSalaryRecords(ledgerID: env.ctx.ledgerID, year: nil)
    #expect(allRecords.map(\.yearMonth) == ["2026-02", "2026-01", "2025-12"])
}

@Test func needsCurrentMonthSlipTriggersOnOrAfterPayday() throws {
    let env = try makeSalaryTestEnv()
    let cal = utcCalendar()

    // No active profile yet -> never prompt.
    #expect(
        try env.salaryRepo.needsCurrentMonthSlip(
            ledgerID: env.ctx.ledgerID,
            referenceDate: utcDate(year: 2026, month: 5, day: 20),
            calendar: cal
        ) == false
    )

    let saved = try env.salaryRepo.saveProfile(
        SalaryProfile(
            ledgerID: env.ctx.ledgerID,
            paydayDay: 15,
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 2_000_000,
            fixedAllowanceMinor: 50_000,
            pensionPersonalMinor: 100_000,
            medicalPersonalMinor: 50_000,
            unemploymentPersonalMinor: 30_000,
            otherSocialSecurityMinor: 0,
            housingFundPersonalMinor: 200_000,
            housingFundCompanyMinor: 200_000,
            estimatedTaxMinor: 150_000
        )
    )
    #expect(try env.salaryRepo.activeProfile(ledgerID: env.ctx.ledgerID)?.id == saved.id)

    #expect(
        try env.salaryRepo.needsCurrentMonthSlip(
            ledgerID: env.ctx.ledgerID,
            referenceDate: utcDate(year: 2026, month: 5, day: 14),
            calendar: cal
        ) == false
    )
    #expect(
        try env.salaryRepo.needsCurrentMonthSlip(
            ledgerID: env.ctx.ledgerID,
            referenceDate: utcDate(year: 2026, month: 5, day: 15),
            calendar: cal
        ) == true
    )
    #expect(
        try env.salaryRepo.needsCurrentMonthSlip(
            ledgerID: env.ctx.ledgerID,
            referenceDate: utcDate(year: 2026, month: 5, day: 25),
            calendar: cal
        ) == true
    )

    let slip = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            profileID: saved.id,
            yearMonth: "2026-05",
            payDateMs: utcMs(year: 2026, month: 5, day: 15),
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 2_000_000,
            actorID: env.ctx.userID
        )
    )

    #expect(
        try env.salaryRepo.needsCurrentMonthSlip(
            ledgerID: env.ctx.ledgerID,
            referenceDate: utcDate(year: 2026, month: 5, day: 20),
            calendar: cal
        ) == false
    )
    #expect(
        try env.salaryRepo.needsCurrentMonthSlip(
            ledgerID: env.ctx.ledgerID,
            referenceDate: utcDate(year: 2026, month: 6, day: 15),
            calendar: cal
        ) == true
    )

    // Soft-deleting the current month's slip re-enables the reminder.
    try env.salaryRepo.softDeleteSalarySlip(recordID: slip.record.id, actorID: env.ctx.userID)
    #expect(
        try env.salaryRepo.needsCurrentMonthSlip(
            ledgerID: env.ctx.ledgerID,
            referenceDate: utcDate(year: 2026, month: 5, day: 20),
            calendar: cal
        ) == true
    )
}

@Test func rejectsNonPersonalLedgerInvalidAccountsAndNegativeNetPay() throws {
    let env = try makeSalaryTestEnv()
    let sharedLedger = try env.ledgerRepo.createLedger(
        name: "共享账本",
        kind: .sharedReserved,
        ownerID: env.ctx.userID
    )
    let sharedCard = try env.accountRepo.createAccount(
        CreateAccountInput(
            ledgerID: sharedLedger.id,
            name: "共同卡",
            type: .debitCard,
            actorID: env.ctx.userID
        )
    )

    #expect(throws: SalaryRepositoryError.nonPersonalLedgerNotAllowed(sharedLedger.id)) {
        _ = try env.salaryRepo.saveProfile(
            SalaryProfile(
                ledgerID: sharedLedger.id,
                paydayDay: 15,
                salaryAccountID: sharedCard.id
            )
        )
    }

    #expect(throws: SalaryRepositoryError.nonPersonalLedgerNotAllowed(sharedLedger.id)) {
        _ = try env.salaryRepo.recordSalarySlip(
            RecordSalarySlipInput(
                ledgerID: sharedLedger.id,
                yearMonth: "2026-03",
                payDateMs: utcMs(year: 2026, month: 3, day: 15),
                salaryAccountID: sharedCard.id,
                baseSalaryMinor: 1_000_000,
                actorID: env.ctx.userID
            )
        )
    }

    #expect(throws: SalaryRepositoryError.receivableAccountNotAllowed(env.ctx.receivableAccountID)) {
        _ = try env.salaryRepo.recordSalarySlip(
            RecordSalarySlipInput(
                ledgerID: env.ctx.ledgerID,
                yearMonth: "2026-03",
                payDateMs: utcMs(year: 2026, month: 3, day: 15),
                salaryAccountID: env.ctx.receivableAccountID,
                baseSalaryMinor: 1_000_000,
                actorID: env.ctx.userID
            )
        )
    }

    #expect(throws: SalaryRepositoryError.crossLedgerReference(expectedLedgerID: env.ctx.ledgerID, entityID: sharedCard.id)) {
        _ = try env.salaryRepo.recordSalarySlip(
            RecordSalarySlipInput(
                ledgerID: env.ctx.ledgerID,
                yearMonth: "2026-03",
                payDateMs: utcMs(year: 2026, month: 3, day: 15),
                salaryAccountID: env.salaryCard.id,
                housingFundAccountID: sharedCard.id,
                baseSalaryMinor: 1_000_000,
                actorID: env.ctx.userID
            )
        )
    }

    #expect(throws: SalaryRepositoryError.negativeNetPay(-100_000)) {
        _ = try env.salaryRepo.recordSalarySlip(
            RecordSalarySlipInput(
                ledgerID: env.ctx.ledgerID,
                yearMonth: "2026-03",
                payDateMs: utcMs(year: 2026, month: 3, day: 15),
                salaryAccountID: env.salaryCard.id,
                baseSalaryMinor: 100_000,
                taxMinor: 200_000,
                actorID: env.ctx.userID
            )
        )
    }

    #expect(throws: SalaryRepositoryError.invalidYearMonth("2026-13")) {
        _ = try env.salaryRepo.recordSalarySlip(
            RecordSalarySlipInput(
                ledgerID: env.ctx.ledgerID,
                yearMonth: "2026-13",
                payDateMs: utcMs(year: 2026, month: 3, day: 15),
                salaryAccountID: env.salaryCard.id,
                baseSalaryMinor: 100_000,
                actorID: env.ctx.userID
            )
        )
    }

    #expect(throws: SalaryRepositoryError.invalidYearMonth("0000-01")) {
        _ = try env.salaryRepo.recordSalarySlip(
            RecordSalarySlipInput(
                ledgerID: env.ctx.ledgerID,
                yearMonth: "0000-01",
                payDateMs: utcMs(year: 2026, month: 3, day: 15),
                salaryAccountID: env.salaryCard.id,
                baseSalaryMinor: 100_000,
                actorID: env.ctx.userID
            )
        )
    }

    // Saving a new active profile deactivates the previous active profile cleanly.
    let firstProfile = try env.salaryRepo.saveProfile(
        SalaryProfile(
            ledgerID: env.ctx.ledgerID,
            paydayDay: 10,
            salaryAccountID: env.salaryCard.id,
            baseSalaryMinor: 1_500_000
        )
    )
    let secondProfile = try env.salaryRepo.saveProfile(
        SalaryProfile(
            ledgerID: env.ctx.ledgerID,
            paydayDay: 20,
            salaryAccountID: env.salaryCard.id,
            baseSalaryMinor: 2_000_000
        )
    )
    #expect(try env.salaryRepo.activeProfile(ledgerID: env.ctx.ledgerID)?.id == secondProfile.id)
    let activeCount = try env.db.reader.read { db in
        try SalaryProfile
            .filter(Column("ledger_id") == env.ctx.ledgerID.uuidString && Column("is_active") == true && Column("deleted_at") == nil)
            .fetchCount(db)
    }
    #expect(activeCount == 1)
    #expect(firstProfile.id != secondProfile.id)

    // Duplicate active month rejected.
    _ = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-07",
            payDateMs: utcMs(year: 2026, month: 7, day: 15),
            salaryAccountID: env.salaryCard.id,
            baseSalaryMinor: 1_000_000,
            actorID: env.ctx.userID
        )
    )
    #expect(throws: SalaryRepositoryError.duplicateSalaryRecordForMonth(ledgerID: env.ctx.ledgerID, yearMonth: "2026-07")) {
        _ = try env.salaryRepo.recordSalarySlip(
            RecordSalarySlipInput(
                ledgerID: env.ctx.ledgerID,
                yearMonth: "2026-07",
                payDateMs: utcMs(year: 2026, month: 7, day: 16),
                salaryAccountID: env.salaryCard.id,
                baseSalaryMinor: 1_000_000,
                actorID: env.ctx.userID
            )
        )
    }

    // Zero net pay emits no net_pay transaction while still recording optional housing fund credit.
    let zeroNet = try env.salaryRepo.recordSalarySlip(
        RecordSalarySlipInput(
            ledgerID: env.ctx.ledgerID,
            yearMonth: "2026-08",
            payDateMs: utcMs(year: 2026, month: 8, day: 15),
            salaryAccountID: env.salaryCard.id,
            housingFundAccountID: env.housingFund.id,
            baseSalaryMinor: 200_000,
            housingFundPersonalMinor: 200_000,
            housingFundCompanyMinor: 200_000,
            actorID: env.ctx.userID
        )
    )
    #expect(zeroNet.record.netPayMinor == 0)
    #expect(zeroNet.netPayTransaction == nil)
    #expect(zeroNet.housingFundTransaction?.amountMinor == 400_000)

    #expect(try salaryOutboxEntityTypes(in: env.db).isEmpty)
}
