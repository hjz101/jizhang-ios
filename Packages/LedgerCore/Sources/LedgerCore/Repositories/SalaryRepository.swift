import Foundation
import GRDB

public struct SalaryRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    /// Inserts or updates a personal-ledger salary profile. Private table: never writes to `sync_outbox`.
    public func saveProfile(_ profile: SalaryProfile) throws -> SalaryProfile {
        guard (1...28).contains(profile.paydayDay) else {
            throw SalaryRepositoryError.invalidPaydayDay(profile.paydayDay)
        }
        let nonNegativeFields = [
            profile.baseSalaryMinor,
            profile.fixedAllowanceMinor,
            profile.pensionPersonalMinor,
            profile.medicalPersonalMinor,
            profile.unemploymentPersonalMinor,
            profile.otherSocialSecurityMinor,
            profile.housingFundPersonalMinor,
            profile.housingFundCompanyMinor,
            profile.estimatedTaxMinor
        ]
        guard nonNegativeFields.allSatisfy({ $0 >= 0 }) else {
            throw SalaryRepositoryError.invalidAmount
        }

        return try database.writer.write { db in
            try ensurePersonalLedger(in: db, ledgerID: profile.ledgerID)
            _ = try fetchValidAccount(in: db, ledgerID: profile.ledgerID, accountID: profile.salaryAccountID)
            if let housingFundAccountID = profile.housingFundAccountID {
                _ = try fetchValidAccount(in: db, ledgerID: profile.ledgerID, accountID: housingFundAccountID)
            }

            let nowMs = currentTimestampMs()
            var saved = profile
            saved.updatedAt = nowMs
            saved.deletedAt = nil

            if let existing = try SalaryProfile
                .filter(Column("id") == profile.id.uuidString)
                .fetchOne(db) {
                guard existing.ledgerID == profile.ledgerID else {
                    throw SalaryRepositoryError.crossLedgerReference(
                        expectedLedgerID: existing.ledgerID,
                        entityID: profile.id
                    )
                }
                guard existing.deletedAt == nil else {
                    throw SalaryRepositoryError.profileNotFound(profile.id)
                }
                saved.createdAt = existing.createdAt
                try saved.update(db)
            } else {
                saved.createdAt = nowMs
                try saved.insert(db)
            }

            if saved.isActive {
                try db.execute(
                    sql: """
                    UPDATE salary_profiles
                    SET is_active = 0, updated_at = ?
                    WHERE ledger_id = ?
                      AND id != ?
                      AND is_active = 1
                      AND deleted_at IS NULL
                    """,
                    arguments: [nowMs, saved.ledgerID.uuidString, saved.id.uuidString]
                )
            }

            return saved
        }
    }

    public func activeProfile(ledgerID: UUID) throws -> SalaryProfile? {
        try database.reader.read { db in
            try fetchActiveProfile(in: db, ledgerID: ledgerID)
        }
    }

    /// Atomically writes a private `salary_records` row and linked `salary_credit` transactions.
    public func recordSalarySlip(_ input: RecordSalarySlipInput) throws -> SalarySlipResult {
        let amounts = try computeAmounts(for: input)

        return try database.writer.write { db in
            try ensurePersonalLedger(in: db, ledgerID: input.ledgerID)
            try validateProfileIfPresent(in: db, ledgerID: input.ledgerID, profileID: input.profileID)
            let salaryAccount = try fetchValidAccount(in: db, ledgerID: input.ledgerID, accountID: input.salaryAccountID)
            let housingFundAccount = try input.housingFundAccountID.map {
                try fetchValidAccount(in: db, ledgerID: input.ledgerID, accountID: $0)
            }
            try ensureUniqueMonth(in: db, ledgerID: input.ledgerID, yearMonth: input.yearMonth, excludingID: nil)

            let nowMs = currentTimestampMs()
            let record = SalaryRecord(
                ledgerID: input.ledgerID,
                profileID: input.profileID,
                yearMonth: input.yearMonth,
                payDateMs: input.payDateMs,
                salaryAccountID: salaryAccount.id,
                housingFundAccountID: housingFundAccount?.id,
                baseSalaryMinor: input.baseSalaryMinor,
                bonusMinor: input.bonusMinor,
                allowanceMinor: input.allowanceMinor,
                grossMinor: amounts.grossMinor,
                taxMinor: input.taxMinor,
                socialSecurityMinor: input.socialSecurityMinor,
                socialSecurityJSON: input.socialSecurityJSON,
                housingFundPersonalMinor: input.housingFundPersonalMinor,
                housingFundCompanyMinor: input.housingFundCompanyMinor,
                otherDeductionMinor: input.otherDeductionMinor,
                netPayMinor: amounts.netPayMinor,
                note: input.note,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try record.insert(db)

            let salaryCategoryID = try fetchSalaryCategoryID(in: db, ledgerID: input.ledgerID)
            let netPayTx = try reconcileCredit(
                in: db,
                existing: [],
                record: record,
                component: .netPay,
                target: amounts.netPayMinor > 0
                    ? CreditTarget(
                        account: salaryAccount,
                        amountMinor: amounts.netPayMinor,
                        categoryID: salaryCategoryID,
                        note: "\(input.yearMonth) 工资"
                    )
                    : nil,
                actorID: input.actorID,
                nowMs: nowMs
            )
            let housingFundTx = try reconcileCredit(
                in: db,
                existing: [],
                record: record,
                component: .housingFund,
                target: housingFundAccount.flatMap { account in
                    amounts.housingFundTotalMinor > 0
                        ? CreditTarget(
                            account: account,
                            amountMinor: amounts.housingFundTotalMinor,
                            categoryID: nil,
                            note: "\(input.yearMonth) 公积金"
                        )
                        : nil
                },
                actorID: input.actorID,
                nowMs: nowMs
            )

            return SalarySlipResult(
                record: record,
                netPayTransaction: netPayTx,
                housingFundTransaction: housingFundTx
            )
        }
    }

    /// Atomically updates a salary slip and reconciles linked `salary_credit` rows without duplicates.
    public func updateSalarySlip(recordID: UUID, input: RecordSalarySlipInput) throws -> SalarySlipResult {
        let amounts = try computeAmounts(for: input)

        return try database.writer.write { db in
            guard var record = try SalaryRecord
                .filter(Column("id") == recordID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw SalaryRepositoryError.salaryRecordNotFound(recordID)
            }
            guard record.ledgerID == input.ledgerID else {
                throw SalaryRepositoryError.crossLedgerReference(
                    expectedLedgerID: input.ledgerID,
                    entityID: record.id
                )
            }
            try ensurePersonalLedger(in: db, ledgerID: record.ledgerID)
            if input.profileID != record.profileID {
                try validateProfileIfPresent(in: db, ledgerID: record.ledgerID, profileID: input.profileID)
            }
            let salaryAccount = try fetchValidAccount(in: db, ledgerID: record.ledgerID, accountID: input.salaryAccountID)
            let housingFundAccount = try input.housingFundAccountID.map {
                try fetchValidAccount(in: db, ledgerID: record.ledgerID, accountID: $0)
            }
            try ensureUniqueMonth(in: db, ledgerID: record.ledgerID, yearMonth: input.yearMonth, excludingID: record.id)

            let nowMs = currentTimestampMs()
            record.profileID = input.profileID
            record.yearMonth = input.yearMonth
            record.payDateMs = input.payDateMs
            record.salaryAccountID = salaryAccount.id
            record.housingFundAccountID = housingFundAccount?.id
            record.baseSalaryMinor = input.baseSalaryMinor
            record.bonusMinor = input.bonusMinor
            record.allowanceMinor = input.allowanceMinor
            record.grossMinor = amounts.grossMinor
            record.taxMinor = input.taxMinor
            record.socialSecurityMinor = input.socialSecurityMinor
            record.socialSecurityJSON = input.socialSecurityJSON
            record.housingFundPersonalMinor = input.housingFundPersonalMinor
            record.housingFundCompanyMinor = input.housingFundCompanyMinor
            record.otherDeductionMinor = input.otherDeductionMinor
            record.netPayMinor = amounts.netPayMinor
            record.note = input.note
            record.updatedAt = nowMs
            try record.update(db)

            let activeCredits = try fetchActiveCredits(in: db, recordID: record.id)
            var creditsByComponent: [SalaryComponent: [Transaction]] = [:]
            for credit in activeCredits {
                if let component = credit.salaryComponent {
                    creditsByComponent[component, default: []].append(credit)
                } else {
                    try softDeleteTransaction(in: db, credit, actorID: input.actorID, nowMs: nowMs)
                }
            }

            let salaryCategoryID = try fetchSalaryCategoryID(in: db, ledgerID: record.ledgerID)
            let netPayTx = try reconcileCredit(
                in: db,
                existing: creditsByComponent[.netPay] ?? [],
                record: record,
                component: .netPay,
                target: amounts.netPayMinor > 0
                    ? CreditTarget(
                        account: salaryAccount,
                        amountMinor: amounts.netPayMinor,
                        categoryID: salaryCategoryID,
                        note: "\(input.yearMonth) 工资"
                    )
                    : nil,
                actorID: input.actorID,
                nowMs: nowMs
            )
            let housingFundTx = try reconcileCredit(
                in: db,
                existing: creditsByComponent[.housingFund] ?? [],
                record: record,
                component: .housingFund,
                target: housingFundAccount.flatMap { account in
                    amounts.housingFundTotalMinor > 0
                        ? CreditTarget(
                            account: account,
                            amountMinor: amounts.housingFundTotalMinor,
                            categoryID: nil,
                            note: "\(input.yearMonth) 公积金"
                        )
                        : nil
                },
                actorID: input.actorID,
                nowMs: nowMs
            )

            return SalarySlipResult(
                record: record,
                netPayTransaction: netPayTx,
                housingFundTransaction: housingFundTx
            )
        }
    }

    /// Soft-deletes a salary slip (no outbox entry) and cascades soft-deletes to linked `salary_credit` rows.
    public func softDeleteSalarySlip(recordID: UUID, actorID: UUID) throws {
        try database.writer.write { db in
            guard var record = try SalaryRecord
                .filter(Column("id") == recordID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw SalaryRepositoryError.salaryRecordNotFound(recordID)
            }
            try ensurePersonalLedger(in: db, ledgerID: record.ledgerID)

            let nowMs = currentTimestampMs()
            record.deletedAt = nowMs
            record.updatedAt = nowMs
            try record.update(db)

            let activeCredits = try fetchActiveCredits(in: db, recordID: record.id)
            for credit in activeCredits {
                try softDeleteTransaction(in: db, credit, actorID: actorID, nowMs: nowMs)
            }
        }
    }

    public func listSalaryRecords(ledgerID: UUID, year: Int? = nil) throws -> [SalaryRecord] {
        try database.reader.read { db in
            try fetchSalaryRecords(in: db, ledgerID: ledgerID, year: year)
        }
    }

    public func annualSummary(ledgerID: UUID, year: Int) throws -> AnnualCompensationSummary {
        let records = try listSalaryRecords(ledgerID: ledgerID, year: year)
        guard !records.isEmpty else {
            return AnnualCompensationSummary(year: year)
        }

        var totalBase: Int64 = 0
        var totalBonus: Int64 = 0
        var totalAllowance: Int64 = 0
        var totalGross: Int64 = 0
        var totalTax: Int64 = 0
        var totalSocial: Int64 = 0
        var totalFundPersonal: Int64 = 0
        var totalFundCompany: Int64 = 0
        var totalOtherDeduction: Int64 = 0
        var totalNetPay: Int64 = 0

        for record in records {
            totalBase = try checkedAdd(totalBase, record.baseSalaryMinor)
            totalBonus = try checkedAdd(totalBonus, record.bonusMinor)
            totalAllowance = try checkedAdd(totalAllowance, record.allowanceMinor)
            totalGross = try checkedAdd(totalGross, record.grossMinor)
            totalTax = try checkedAdd(totalTax, record.taxMinor)
            totalSocial = try checkedAdd(totalSocial, record.socialSecurityMinor)
            totalFundPersonal = try checkedAdd(totalFundPersonal, record.housingFundPersonalMinor)
            totalFundCompany = try checkedAdd(totalFundCompany, record.housingFundCompanyMinor)
            totalOtherDeduction = try checkedAdd(totalOtherDeduction, record.otherDeductionMinor)
            totalNetPay = try checkedAdd(totalNetPay, record.netPayMinor)
        }

        let totalFund = try checkedAdd(totalFundPersonal, totalFundCompany)
        let totalPackage = try checkedAdd(totalGross, totalFundCompany)

        return AnnualCompensationSummary(
            year: year,
            recordCount: records.count,
            totalBaseSalaryMinor: totalBase,
            totalBonusMinor: totalBonus,
            totalAllowanceMinor: totalAllowance,
            totalGrossMinor: totalGross,
            totalTaxMinor: totalTax,
            totalSocialSecurityMinor: totalSocial,
            totalHousingFundPersonalMinor: totalFundPersonal,
            totalHousingFundCompanyMinor: totalFundCompany,
            totalHousingFundMinor: totalFund,
            totalOtherDeductionMinor: totalOtherDeduction,
            totalNetPayMinor: totalNetPay,
            totalPackageMinor: totalPackage
        )
    }

    public func needsCurrentMonthSlip(
        ledgerID: UUID,
        referenceDate: Date,
        calendar: Calendar = .current
    ) throws -> Bool {
        let components = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        guard let year = components.year,
              let month = components.month,
              let day = components.day,
              (1...9999).contains(year),
              (1...12).contains(month) else {
            return false
        }
        let yearMonth = String(format: "%04d-%02d", year, month)

        return try database.reader.read { db in
            guard let profile = try fetchActiveProfile(in: db, ledgerID: ledgerID) else {
                return false
            }
            guard day >= profile.paydayDay else {
                return false
            }
            let exists = try Bool.fetchOne(
                db,
                sql: """
                SELECT EXISTS(
                    SELECT 1 FROM salary_records
                    WHERE ledger_id = ? AND year_month = ? AND deleted_at IS NULL
                )
                """,
                arguments: [ledgerID.uuidString, yearMonth]
            ) ?? false
            return !exists
        }
    }

    // MARK: - Helpers

    private struct ComputedSalaryAmounts {
        let grossMinor: Int64
        let netPayMinor: Int64
        let housingFundTotalMinor: Int64
    }

    private struct CreditTarget {
        let account: Account
        let amountMinor: Int64
        let categoryID: UUID?
        let note: String
    }

    private func computeAmounts(for input: RecordSalarySlipInput) throws -> ComputedSalaryAmounts {
        guard isValidYearMonth(input.yearMonth) else {
            throw SalaryRepositoryError.invalidYearMonth(input.yearMonth)
        }
        let nonNegativeFields = [
            input.baseSalaryMinor,
            input.bonusMinor,
            input.allowanceMinor,
            input.taxMinor,
            input.socialSecurityMinor,
            input.housingFundPersonalMinor,
            input.housingFundCompanyMinor,
            input.otherDeductionMinor
        ]
        guard nonNegativeFields.allSatisfy({ $0 >= 0 }) else {
            throw SalaryRepositoryError.invalidAmount
        }

        let grossWithBonus = try checkedAdd(input.baseSalaryMinor, input.bonusMinor)
        let grossMinor = try checkedAdd(grossWithBonus, input.allowanceMinor)

        var deductions = try checkedAdd(input.taxMinor, input.socialSecurityMinor)
        deductions = try checkedAdd(deductions, input.housingFundPersonalMinor)
        deductions = try checkedAdd(deductions, input.otherDeductionMinor)

        let (netPayMinor, netOverflow) = grossMinor.subtractingReportingOverflow(deductions)
        guard !netOverflow else {
            throw SalaryRepositoryError.amountOverflow
        }
        guard netPayMinor >= 0 else {
            throw SalaryRepositoryError.negativeNetPay(netPayMinor)
        }

        let housingFundTotalMinor = try checkedAdd(input.housingFundPersonalMinor, input.housingFundCompanyMinor)
        return ComputedSalaryAmounts(
            grossMinor: grossMinor,
            netPayMinor: netPayMinor,
            housingFundTotalMinor: housingFundTotalMinor
        )
    }

    private func isValidYearMonth(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 7, bytes[4] == UInt8(ascii: "-") else {
            return false
        }
        let digitIndices = [0, 1, 2, 3, 5, 6]
        guard digitIndices.allSatisfy({ bytes[$0] >= UInt8(ascii: "0") && bytes[$0] <= UInt8(ascii: "9") }) else {
            return false
        }
        guard let year = Int(value.prefix(4)),
              let month = Int(value.suffix(2)) else {
            return false
        }
        return year >= 1 && (1...12).contains(month)
    }

    private func checkedAdd(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow else {
            throw SalaryRepositoryError.amountOverflow
        }
        return sum
    }

    private func ensurePersonalLedger(in db: Database, ledgerID: UUID) throws {
        guard let ledger = try Ledger
            .filter(Column("id") == ledgerID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw SalaryRepositoryError.ledgerNotFound(ledgerID)
        }
        guard ledger.kind == .personal else {
            throw SalaryRepositoryError.nonPersonalLedgerNotAllowed(ledgerID)
        }
    }

    private func validateProfileIfPresent(in db: Database, ledgerID: UUID, profileID: UUID?) throws {
        guard let profileID else { return }
        guard let profile = try SalaryProfile
            .filter(Column("id") == profileID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw SalaryRepositoryError.profileNotFound(profileID)
        }
        guard profile.ledgerID == ledgerID else {
            throw SalaryRepositoryError.crossLedgerReference(
                expectedLedgerID: ledgerID,
                entityID: profileID
            )
        }
    }

    private func fetchValidAccount(in db: Database, ledgerID: UUID, accountID: UUID) throws -> Account {
        guard let account = try Account
            .filter(Column("id") == accountID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw SalaryRepositoryError.accountNotFound(accountID)
        }
        guard account.ledgerID == ledgerID else {
            throw SalaryRepositoryError.crossLedgerReference(
                expectedLedgerID: ledgerID,
                entityID: accountID
            )
        }
        guard account.type != .receivable else {
            throw SalaryRepositoryError.receivableAccountNotAllowed(accountID)
        }
        return account
    }

    private func ensureUniqueMonth(
        in db: Database,
        ledgerID: UUID,
        yearMonth: String,
        excludingID: UUID?
    ) throws {
        var request = SalaryRecord
            .filter(
                Column("ledger_id") == ledgerID.uuidString
                    && Column("year_month") == yearMonth
                    && Column("deleted_at") == nil
            )
        if let excludingID {
            request = request.filter(Column("id") != excludingID.uuidString)
        }
        let exists = try request.fetchCount(db) > 0
        if exists {
            throw SalaryRepositoryError.duplicateSalaryRecordForMonth(
                ledgerID: ledgerID,
                yearMonth: yearMonth
            )
        }
    }

    private func fetchActiveProfile(in db: Database, ledgerID: UUID) throws -> SalaryProfile? {
        try SalaryProfile
            .filter(
                Column("ledger_id") == ledgerID.uuidString
                    && Column("is_active") == true
                    && Column("deleted_at") == nil
            )
            .order(Column("updated_at").desc, Column("id").asc)
            .fetchOne(db)
    }

    private func fetchSalaryRecords(in db: Database, ledgerID: UUID, year: Int?) throws -> [SalaryRecord] {
        var request = SalaryRecord
            .filter(Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
        if let year {
            guard (1...9999).contains(year) else { return [] }
            let prefix = String(format: "%04d", year)
            request = request.filter(
                Column("year_month") >= "\(prefix)-01" && Column("year_month") <= "\(prefix)-12"
            )
        }
        return try request
            .order(Column("year_month").desc, Column("pay_date_ms").desc, Column("id").asc)
            .fetchAll(db)
    }

    private func fetchSalaryCategoryID(in db: Database, ledgerID: UUID) throws -> UUID? {
        let idString = try String.fetchOne(
            db,
            sql: """
            SELECT id FROM categories
            WHERE ledger_id = ?
              AND direction = 'income'
              AND name = '工资'
              AND deleted_at IS NULL
            ORDER BY is_system DESC, sort_order ASC, id ASC
            LIMIT 1
            """,
            arguments: [ledgerID.uuidString]
        )
        return idString.flatMap(UUID.init(uuidString:))
    }

    private func fetchActiveCredits(in db: Database, recordID: UUID) throws -> [Transaction] {
        try Transaction
            .filter(
                Column("salary_record_id") == recordID.uuidString
                    && Column("kind") == TransactionKind.salaryCredit.rawValue
                    && Column("deleted_at") == nil
            )
            .order(Column("created_at").asc, Column("id").asc)
            .fetchAll(db)
    }

    private func reconcileCredit(
        in db: Database,
        existing: [Transaction],
        record: SalaryRecord,
        component: SalaryComponent,
        target: CreditTarget?,
        actorID: UUID,
        nowMs: Int64
    ) throws -> Transaction? {
        guard let target else {
            for tx in existing {
                try softDeleteTransaction(in: db, tx, actorID: actorID, nowMs: nowMs)
            }
            return nil
        }

        guard var current = existing.first else {
            // Keep salary_credit notes minimal so private salary_records notes never leak into sync_outbox.
            let tx = Transaction(
                ledgerID: record.ledgerID,
                kind: .salaryCredit,
                amountMinor: target.amountMinor,
                currencyCode: target.account.currencyCode,
                occurredAt: record.payDateMs,
                accountID: target.account.id,
                categoryID: target.categoryID,
                note: target.note,
                salaryRecordID: record.id,
                salaryComponent: component,
                createdBy: actorID,
                updatedBy: actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try tx.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .transaction,
                entityID: tx.id,
                ledgerID: tx.ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(tx),
                nowMs: nowMs
            )
            return tx
        }

        for duplicate in existing.dropFirst() {
            try softDeleteTransaction(in: db, duplicate, actorID: actorID, nowMs: nowMs)
        }

        let didChange = current.accountID != target.account.id
            || current.currencyCode != target.account.currencyCode
            || current.amountMinor != target.amountMinor
            || current.occurredAt != record.payDateMs
            || current.categoryID != target.categoryID
            || current.note != target.note
        if didChange {
            current.accountID = target.account.id
            current.currencyCode = target.account.currencyCode
            current.amountMinor = target.amountMinor
            current.occurredAt = record.payDateMs
            current.categoryID = target.categoryID
            current.note = target.note
            current.updatedBy = actorID
            current.updatedAt = nowMs
            current.syncVersion += 1
            try current.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .transaction,
                entityID: current.id,
                ledgerID: current.ledgerID,
                operation: .update,
                payloadJSON: encodeSyncPayload(current),
                nowMs: nowMs
            )
        }
        return current
    }

    private func softDeleteTransaction(
        in db: Database,
        _ tx: Transaction,
        actorID: UUID,
        nowMs: Int64
    ) throws {
        var mutable = tx
        mutable.deletedAt = nowMs
        mutable.updatedBy = actorID
        mutable.updatedAt = nowMs
        mutable.syncVersion += 1
        try mutable.update(db)
        try SyncOutboxWriter.record(
            db,
            entityType: .transaction,
            entityID: mutable.id,
            ledgerID: mutable.ledgerID,
            operation: .delete,
            payloadJSON: encodeSyncPayload(mutable),
            nowMs: nowMs
        )
    }
}
