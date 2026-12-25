import Foundation
import GRDB

public struct WorkLogRepository: Sendable {
    private static let sanitizedSettlementNote = "工时结算"
    private static let minutesPerHour = Decimal(60)
    private static let bpsScale = Decimal(100)
    private static let hourlyBpsDivisor = Decimal(6_000)

    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    public func resolvePersonalWorkLedgerID(preferredLedgerID: UUID) throws -> UUID? {
        try database.reader.read { db in
            if let preferred = try Ledger
                .filter(Column("id") == preferredLedgerID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db),
               preferred.kind == .personal {
                return preferred.id
            }

            return try Ledger
                .filter(Column("kind") == LedgerKind.personal.rawValue && Column("deleted_at") == nil)
                .order(Column("created_at").asc, Column("id").asc)
                .fetchOne(db)?
                .id
        }
    }

    public func listProfiles(ledgerID: UUID, includeInactive: Bool = true) throws -> [WorkProfile] {
        try database.reader.read { db in
            var request = WorkProfile
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
            if !includeInactive {
                request = request.filter(Column("is_active") == true)
            }
            return try request
                .order(Column("sort_order").asc, Column("created_at").asc, Column("id").asc)
                .fetchAll(db)
        }
    }

    /// Inserts a personal-ledger work profile. Private table: never writes to `sync_outbox`.
    public func createProfile(_ input: CreateWorkProfileInput) throws -> WorkProfile {
        let validated = try validateProfileFields(
            name: input.name,
            payMode: input.payMode,
            currencyCode: input.currencyCode,
            monthlySalaryMinor: input.monthlySalaryMinor,
            standardMonthlyMinutes: input.standardMonthlyMinutes,
            hourlyRateMinor: input.hourlyRateMinor,
            defaultRegularMinutes: input.defaultRegularMinutes,
            defaultOvertimeMultiplierBps: input.defaultOvertimeMultiplierBps
        )

        return try database.writer.write { db in
            try ensurePersonalLedger(in: db, ledgerID: input.ledgerID)
            if let defaultAccountID = input.defaultAccountID {
                _ = try fetchValidAccount(
                    in: db,
                    ledgerID: input.ledgerID,
                    accountID: defaultAccountID,
                    expectedCurrencyCode: validated.currencyCode
                )
            }

            let nowMs = currentTimestampMs()
            let profile = WorkProfile(
                ledgerID: input.ledgerID,
                name: validated.name,
                payMode: input.payMode,
                currencyCode: validated.currencyCode,
                monthlySalaryMinor: validated.monthlySalaryMinor,
                standardMonthlyMinutes: input.standardMonthlyMinutes,
                hourlyRateMinor: validated.hourlyRateMinor,
                defaultRegularMinutes: input.defaultRegularMinutes,
                defaultOvertimeMultiplierBps: input.defaultOvertimeMultiplierBps,
                defaultAccountID: input.defaultAccountID,
                isActive: input.isActive,
                sortOrder: input.sortOrder,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try profile.insert(db)
            return profile
        }
    }

    /// Updates a personal-ledger work profile. `payMode` and `currencyCode` are immutable once active logs exist.
    public func updateProfile(_ input: UpdateWorkProfileInput) throws -> WorkProfile {
        let validated = try validateProfileFields(
            name: input.name,
            payMode: input.payMode,
            currencyCode: input.currencyCode,
            monthlySalaryMinor: input.monthlySalaryMinor,
            standardMonthlyMinutes: input.standardMonthlyMinutes,
            hourlyRateMinor: input.hourlyRateMinor,
            defaultRegularMinutes: input.defaultRegularMinutes,
            defaultOvertimeMultiplierBps: input.defaultOvertimeMultiplierBps
        )

        return try database.writer.write { db in
            guard var profile = try WorkProfile
                .filter(Column("id") == input.id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw WorkLogRepositoryError.profileNotFound(input.id)
            }
            try ensurePersonalLedger(in: db, ledgerID: profile.ledgerID)

            let activeLogCount = try WorkLog
                .filter(Column("profile_id") == profile.id.uuidString && Column("deleted_at") == nil)
                .fetchCount(db)
            if activeLogCount > 0 {
                if input.payMode != profile.payMode {
                    throw WorkLogRepositoryError.cannotChangePayModeWithLogs(profile.id)
                }
                if validated.currencyCode != profile.currencyCode {
                    throw WorkLogRepositoryError.cannotChangeCurrencyWithLogs(profile.id)
                }
            }

            if let defaultAccountID = input.defaultAccountID {
                _ = try fetchValidAccount(
                    in: db,
                    ledgerID: profile.ledgerID,
                    accountID: defaultAccountID,
                    expectedCurrencyCode: validated.currencyCode
                )
            }

            profile.name = validated.name
            profile.payMode = input.payMode
            profile.currencyCode = validated.currencyCode
            profile.monthlySalaryMinor = validated.monthlySalaryMinor
            profile.standardMonthlyMinutes = input.standardMonthlyMinutes
            profile.hourlyRateMinor = validated.hourlyRateMinor
            profile.defaultRegularMinutes = input.defaultRegularMinutes
            profile.defaultOvertimeMultiplierBps = input.defaultOvertimeMultiplierBps
            profile.defaultAccountID = input.defaultAccountID
            profile.sortOrder = input.sortOrder
            profile.updatedAt = currentTimestampMs()
            try profile.update(db)
            return profile
        }
    }

    public func setProfileActive(id: UUID, isActive: Bool) throws -> WorkProfile {
        try database.writer.write { db in
            guard var profile = try WorkProfile
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw WorkLogRepositoryError.profileNotFound(id)
            }
            profile.isActive = isActive
            profile.updatedAt = currentTimestampMs()
            try profile.update(db)
            return profile
        }
    }

    public func softDeleteProfile(id: UUID) throws {
        try database.writer.write { db in
            guard var profile = try WorkProfile
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw WorkLogRepositoryError.profileNotFound(id)
            }
            let nowMs = currentTimestampMs()
            profile.isActive = false
            profile.deletedAt = nowMs
            profile.updatedAt = nowMs
            try profile.update(db)
        }
    }

    public func listLogs(
        profileID: UUID,
        fromDate: String? = nil,
        toDate: String? = nil,
        unsettledOnly: Bool = false
    ) throws -> [WorkLog] {
        if let fromDate, !Self.isValidWorkDate(fromDate) {
            throw WorkLogRepositoryError.invalidWorkDate(fromDate)
        }
        if let toDate, !Self.isValidWorkDate(toDate) {
            throw WorkLogRepositoryError.invalidWorkDate(toDate)
        }

        return try database.reader.read { db in
            var request = WorkLog
                .filter(Column("profile_id") == profileID.uuidString && Column("deleted_at") == nil)
            if let fromDate {
                request = request.filter(Column("work_date") >= fromDate)
            }
            if let toDate {
                request = request.filter(Column("work_date") <= toDate)
            }
            if unsettledOnly {
                request = request.filter(Column("settled_transaction_id") == nil)
            }
            return try request
                .order(Column("work_date").desc, Column("created_at").desc, Column("id").asc)
                .fetchAll(db)
        }
    }

    /// Inserts or updates the active log for `(profileID, workDate)`. Private table: never writes to `sync_outbox`.
    public func upsertLog(_ input: UpsertWorkLogInput) throws -> WorkLog {
        guard Self.isValidWorkDate(input.workDate) else {
            throw WorkLogRepositoryError.invalidWorkDate(input.workDate)
        }

        return try database.writer.write { db in
            guard let profile = try WorkProfile
                .filter(Column("id") == input.profileID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw WorkLogRepositoryError.profileNotFound(input.profileID)
            }
            try ensurePersonalLedger(in: db, ledgerID: profile.ledgerID)

            let multiplierBps = input.overtimeMultiplierBps ?? profile.defaultOvertimeMultiplierBps
            guard OvertimeMultiplierOption.allowedBps.contains(multiplierBps) else {
                throw WorkLogRepositoryError.invalidOvertimeMultiplier(multiplierBps)
            }

            let regularMinutes: Int
            let overtimeMinutes: Int
            let computedEarnedMinor: Int64
            if input.isRestDay {
                regularMinutes = 0
                overtimeMinutes = 0
                computedEarnedMinor = 0
            } else {
                guard input.regularMinutes >= 0,
                      input.overtimeMinutes >= 0,
                      input.regularMinutes <= 1_440,
                      input.overtimeMinutes <= 1_440,
                      input.regularMinutes + input.overtimeMinutes > 0,
                      input.regularMinutes + input.overtimeMinutes <= 1_440 else {
                    throw WorkLogRepositoryError.invalidDuration
                }
                regularMinutes = input.regularMinutes
                overtimeMinutes = input.overtimeMinutes
                computedEarnedMinor = try Self.computeLogEarnedMinor(
                    profile: profile,
                    regularMinutes: regularMinutes,
                    overtimeMinutes: overtimeMinutes,
                    overtimeMultiplierBps: multiplierBps
                )
            }

            let nowMs = currentTimestampMs()
            if var existing = try WorkLog
                .filter(
                    Column("profile_id") == profile.id.uuidString
                        && Column("work_date") == input.workDate
                        && Column("deleted_at") == nil
                )
                .fetchOne(db) {
                guard existing.settledTransactionID == nil else {
                    throw WorkLogRepositoryError.workLogAlreadySettled(existing.id)
                }
                existing.isRestDay = input.isRestDay
                existing.regularMinutes = regularMinutes
                existing.overtimeMinutes = overtimeMinutes
                existing.overtimeMultiplierBps = multiplierBps
                existing.computedEarnedMinor = computedEarnedMinor
                existing.note = input.note
                existing.updatedAt = nowMs
                try existing.update(db)
                return existing
            }

            let log = WorkLog(
                ledgerID: profile.ledgerID,
                profileID: profile.id,
                workDate: input.workDate,
                isRestDay: input.isRestDay,
                regularMinutes: regularMinutes,
                overtimeMinutes: overtimeMinutes,
                overtimeMultiplierBps: multiplierBps,
                computedEarnedMinor: computedEarnedMinor,
                note: input.note,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try log.insert(db)
            return log
        }
    }

    public func softDeleteLog(id: UUID) throws {
        try database.writer.write { db in
            guard var log = try WorkLog
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw WorkLogRepositoryError.workLogNotFound(id)
            }
            guard log.settledTransactionID == nil else {
                throw WorkLogRepositoryError.workLogAlreadySettled(log.id)
            }
            let nowMs = currentTimestampMs()
            log.deletedAt = nowMs
            log.updatedAt = nowMs
            try log.update(db)
        }
    }

    public func unloggedActiveProfiles(ledgerID: UUID, workDate: String) throws -> [WorkProfile] {
        guard Self.isValidWorkDate(workDate) else {
            throw WorkLogRepositoryError.invalidWorkDate(workDate)
        }

        return try database.reader.read { db in
            let activeProfiles = try WorkProfile
                .filter(
                    Column("ledger_id") == ledgerID.uuidString
                        && Column("is_active") == true
                        && Column("deleted_at") == nil
                )
                .order(Column("sort_order").asc, Column("created_at").asc, Column("id").asc)
                .fetchAll(db)
            guard !activeProfiles.isEmpty else { return [] }

            let loggedProfileIDStrings = Set(
                try String.fetchAll(
                    db,
                    sql: """
                    SELECT profile_id FROM work_logs
                    WHERE ledger_id = ?
                      AND work_date = ?
                      AND deleted_at IS NULL
                    """,
                    arguments: [ledgerID.uuidString, workDate]
                )
            )
            return activeProfiles.filter { !loggedProfileIDStrings.contains($0.id.uuidString) }
        }
    }

    /// Returns only dates where ALL active profiles in `ledgerID` have a non-deleted log or rest-day entry.
    public func loggedDateSet(ledgerID: UUID, dates: [String]) throws -> Set<String> {
        for date in dates where !Self.isValidWorkDate(date) {
            throw WorkLogRepositoryError.invalidWorkDate(date)
        }
        guard !dates.isEmpty else { return [] }

        return try database.reader.read { db in
            let activeProfileIDs = try String.fetchAll(
                db,
                sql: """
                SELECT id FROM work_profiles
                WHERE ledger_id = ?
                  AND is_active = 1
                  AND deleted_at IS NULL
                """,
                arguments: [ledgerID.uuidString]
            )
            let activeSet = Set(activeProfileIDs)
            guard !activeSet.isEmpty else { return [] }

            let uniqueDates = Array(Set(dates))
            let profilePlaceholders = Array(repeating: "?", count: activeProfileIDs.count).joined(separator: ", ")
            let datePlaceholders = Array(repeating: "?", count: uniqueDates.count).joined(separator: ", ")
            var arguments: [DatabaseValueConvertible] = [ledgerID.uuidString]
            arguments.append(contentsOf: activeProfileIDs)
            arguments.append(contentsOf: uniqueDates)

            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT work_date, profile_id FROM work_logs
                WHERE ledger_id = ?
                  AND deleted_at IS NULL
                  AND profile_id IN (\(profilePlaceholders))
                  AND work_date IN (\(datePlaceholders))
                """,
                arguments: StatementArguments(arguments)
            )

            var loggedByDate: [String: Set<String>] = [:]
            for row in rows {
                let date: String = row["work_date"]
                let profileID: String = row["profile_id"]
                loggedByDate[date, default: []].insert(profileID)
            }

            var completeDates = Set<String>()
            for (date, loggedProfiles) in loggedByDate where loggedProfiles == activeSet {
                completeDates.insert(date)
            }
            return completeDates
        }
    }

    public struct MonthlyTrendPoint: Sendable, Equatable, Identifiable {
        public var id: String { yearMonth }
        public let year: Int
        public let month: Int
        public let yearMonth: String
        public let standardHourlyRateMinor: Int64
        public let actualHourlyRateMinor: Int64?
        public let totalWorkedMinutes: Int
        public let totalOvertimeMinutes: Int

        public init(
            year: Int,
            month: Int,
            yearMonth: String,
            standardHourlyRateMinor: Int64,
            actualHourlyRateMinor: Int64?,
            totalWorkedMinutes: Int,
            totalOvertimeMinutes: Int
        ) {
            self.year = year
            self.month = month
            self.yearMonth = yearMonth
            self.standardHourlyRateMinor = standardHourlyRateMinor
            self.actualHourlyRateMinor = actualHourlyRateMinor
            self.totalWorkedMinutes = totalWorkedMinutes
            self.totalOvertimeMinutes = totalOvertimeMinutes
        }
    }

    public func monthlyTrend(
        profileID: UUID,
        months: Int = 6,
        referenceYear: Int,
        referenceMonth: Int
    ) throws -> [MonthlyTrendPoint] {
        let count = min(max(months, 1), 12)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let anchor = cal.date(from: DateComponents(year: referenceYear, month: referenceMonth, day: 1)) else {
            return []
        }

        var points: [MonthlyTrendPoint] = []
        points.reserveCapacity(count)
        for offset in stride(from: -(count - 1), through: 0, by: 1) {
            guard let target = cal.date(byAdding: .month, value: offset, to: anchor) else { continue }
            let comps = cal.dateComponents([.year, .month], from: target)
            guard let y = comps.year, let m = comps.month else { continue }
            let s = try monthlySummary(profileID: profileID, year: y, month: m)
            points.append(
                MonthlyTrendPoint(
                    year: y,
                    month: m,
                    yearMonth: String(format: "%04d-%02d", y, m),
                    standardHourlyRateMinor: s.standardHourlyRateMinor,
                    actualHourlyRateMinor: s.actualHourlyByNetPayMinor ?? s.actualHourlyByProfileMinor,
                    totalWorkedMinutes: s.totalLoggedMinutes,
                    totalOvertimeMinutes: s.totalOvertimeMinutes
                )
            )
        }
        return points
    }

    public func monthlySummary(profileID: UUID, year: Int, month: Int) throws -> MonthlyWorkSummary {
        guard (1...9999).contains(year), (1...12).contains(month) else {
            throw WorkLogRepositoryError.invalidYearMonth(year: year, month: month)
        }
        let yearMonth = String(format: "%04d-%02d", year, month)
        let fromDate = "\(yearMonth)-01"
        let toDate = "\(yearMonth)-31"

        return try database.reader.read { db in
            guard let profile = try WorkProfile
                .filter(Column("id") == profileID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw WorkLogRepositoryError.profileNotFound(profileID)
            }

            let logs = try WorkLog
                .filter(
                    Column("profile_id") == profile.id.uuidString
                        && Column("work_date") >= fromDate
                        && Column("work_date") <= toDate
                        && Column("deleted_at") == nil
                )
                .fetchAll(db)

            var totalRegularMinutes = 0
            var totalOvertimeMinutes = 0
            var loggedDayCount = 0
            var restDayCount = 0
            var totalOvertimeEarnedMinor: Int64 = 0
            var loggedEarnedSumMinor: Int64 = 0
            var settledEarnedMinor: Int64 = 0
            var unsettledEarnedMinor: Int64 = 0

            for log in logs {
                if log.isRestDay {
                    restDayCount += 1
                    continue
                }
                loggedDayCount += 1
                totalRegularMinutes += log.regularMinutes
                totalOvertimeMinutes += log.overtimeMinutes
                loggedEarnedSumMinor = try Self.checkedAdd(loggedEarnedSumMinor, log.computedEarnedMinor)

                switch profile.payMode {
                case .monthly:
                    totalOvertimeEarnedMinor = try Self.checkedAdd(totalOvertimeEarnedMinor, log.computedEarnedMinor)
                case .hourly:
                    if log.overtimeMinutes > 0,
                       log.overtimeMultiplierBps > 0,
                       log.computedEarnedMinor > 0 {
                        // Derive overtime share from the immutable earned snapshot so later rate changes never skew history.
                        let weightedOT = Decimal(log.overtimeMinutes) * Decimal(log.overtimeMultiplierBps)
                        let weightedTotal = Decimal(log.regularMinutes) * Self.bpsScale + weightedOT
                        let otShare = try Self.roundedMinorUnits(
                            Decimal(log.computedEarnedMinor) * weightedOT / weightedTotal
                        )
                        totalOvertimeEarnedMinor = try Self.checkedAdd(totalOvertimeEarnedMinor, otShare)
                    }
                    if log.settledTransactionID != nil {
                        settledEarnedMinor = try Self.checkedAdd(settledEarnedMinor, log.computedEarnedMinor)
                    } else {
                        unsettledEarnedMinor = try Self.checkedAdd(unsettledEarnedMinor, log.computedEarnedMinor)
                    }
                }
            }

            let totalLoggedMinutes = totalRegularMinutes + totalOvertimeMinutes
            let standardHourlyRateMinor: Int64
            let totalEarnedMinor: Int64
            let actualHourlyByProfileMinor: Int64?
            let matchedNetPayMinor: Int64?
            let actualHourlyByNetPayMinor: Int64?

            switch profile.payMode {
            case .monthly:
                guard let monthlySalary = profile.monthlySalaryMinor else {
                    throw WorkLogRepositoryError.invalidAmount
                }
                standardHourlyRateMinor = try Self.roundedMinorUnits(
                    Decimal(monthlySalary) * Self.minutesPerHour / Decimal(profile.standardMonthlyMinutes)
                )
                totalEarnedMinor = try Self.checkedAdd(monthlySalary, totalOvertimeEarnedMinor)
                if totalLoggedMinutes > 0 {
                    actualHourlyByProfileMinor = try Self.roundedMinorUnits(
                        Decimal(totalEarnedMinor) * Self.minutesPerHour / Decimal(totalLoggedMinutes)
                    )
                } else {
                    actualHourlyByProfileMinor = nil
                }

                matchedNetPayMinor = try Int64.fetchOne(
                    db,
                    sql: """
                    SELECT salary_records.net_pay_minor
                    FROM salary_records
                    INNER JOIN accounts ON accounts.id = salary_records.salary_account_id
                    WHERE salary_records.ledger_id = ?
                      AND salary_records.year_month = ?
                      AND salary_records.deleted_at IS NULL
                      AND UPPER(accounts.currency_code) = ?
                    ORDER BY salary_records.pay_date_ms DESC, salary_records.id ASC
                    LIMIT 1
                    """,
                    arguments: [profile.ledgerID.uuidString, yearMonth, profile.currencyCode.uppercased()]
                )
                if let netPay = matchedNetPayMinor, totalLoggedMinutes > 0 {
                    actualHourlyByNetPayMinor = try Self.roundedMinorUnits(
                        Decimal(netPay) * Self.minutesPerHour / Decimal(totalLoggedMinutes)
                    )
                } else {
                    actualHourlyByNetPayMinor = nil
                }

            case .hourly:
                guard let hourlyRate = profile.hourlyRateMinor else {
                    throw WorkLogRepositoryError.invalidAmount
                }
                standardHourlyRateMinor = hourlyRate
                totalEarnedMinor = loggedEarnedSumMinor
                if totalLoggedMinutes > 0 {
                    actualHourlyByProfileMinor = try Self.roundedMinorUnits(
                        Decimal(totalEarnedMinor) * Self.minutesPerHour / Decimal(totalLoggedMinutes)
                    )
                } else {
                    actualHourlyByProfileMinor = nil
                }
                matchedNetPayMinor = nil
                actualHourlyByNetPayMinor = nil
            }

            return MonthlyWorkSummary(
                year: year,
                month: month,
                yearMonth: yearMonth,
                profile: profile,
                totalRegularMinutes: totalRegularMinutes,
                totalOvertimeMinutes: totalOvertimeMinutes,
                totalLoggedMinutes: totalLoggedMinutes,
                loggedDayCount: loggedDayCount,
                restDayCount: restDayCount,
                standardHourlyRateMinor: standardHourlyRateMinor,
                actualHourlyByProfileMinor: actualHourlyByProfileMinor,
                actualHourlyByNetPayMinor: actualHourlyByNetPayMinor,
                matchedNetPayMinor: matchedNetPayMinor,
                totalOvertimeEarnedMinor: totalOvertimeEarnedMinor,
                totalEarnedMinor: totalEarnedMinor,
                unsettledEarnedMinor: unsettledEarnedMinor,
                settledEarnedMinor: settledEarnedMinor
            )
        }
    }

    /// Atomically settles hourly `work_logs` into one sanitized `"工时结算"` income transaction.
    public func settleWorkLogs(_ input: SettleWorkLogsInput) throws -> (transaction: Transaction, settledLogs: [WorkLog]) {
        guard !input.logIDs.isEmpty else {
            throw WorkLogRepositoryError.emptySettlementLogs
        }
        var seenIDs = Set<UUID>()
        for logID in input.logIDs {
            if !seenIDs.insert(logID).inserted {
                throw WorkLogRepositoryError.duplicateSettlementLog(logID)
            }
        }

        let txRepo = TransactionRepository(database: database)
        return try database.writer.write { db in
            guard let profile = try WorkProfile
                .filter(Column("id") == input.profileID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw WorkLogRepositoryError.profileNotFound(input.profileID)
            }
            try ensurePersonalLedger(in: db, ledgerID: profile.ledgerID)
            guard profile.payMode == .hourly else {
                throw WorkLogRepositoryError.settlementRequiresHourlyProfile(profile.id)
            }

            let account = try fetchValidAccount(
                in: db,
                ledgerID: profile.ledgerID,
                accountID: input.accountID,
                expectedCurrencyCode: profile.currencyCode
            )

            let idStrings = input.logIDs.map(\.uuidString)
            let fetchedLogs = try WorkLog
                .filter(idStrings.contains(Column("id")) && Column("deleted_at") == nil)
                .fetchAll(db)
            let logsByID = Dictionary(uniqueKeysWithValues: fetchedLogs.map { ($0.id, $0) })

            var logsToSettle: [WorkLog] = []
            logsToSettle.reserveCapacity(input.logIDs.count)
            var totalMinor: Int64 = 0

            for logID in input.logIDs {
                guard let log = logsByID[logID] else {
                    throw WorkLogRepositoryError.workLogNotFound(logID)
                }
                guard log.ledgerID == profile.ledgerID,
                      log.profileID == profile.id,
                      !log.isRestDay,
                      log.computedEarnedMinor > 0 else {
                    throw WorkLogRepositoryError.invalidSettlementLog(log.id)
                }
                guard log.settledTransactionID == nil else {
                    throw WorkLogRepositoryError.workLogAlreadySettled(log.id)
                }
                totalMinor = try Self.checkedAdd(totalMinor, log.computedEarnedMinor)
                logsToSettle.append(log)
            }

            let resolvedCategoryID: UUID?
            if let categoryID = input.categoryID {
                resolvedCategoryID = categoryID
            } else if input.defaultToSalaryCategory {
                resolvedCategoryID = try fetchSalaryCategoryID(in: db, ledgerID: profile.ledgerID)
            } else {
                resolvedCategoryID = nil
            }
            let tx = try txRepo.createIncome(
                in: db,
                CreateIncomeInput(
                    ledgerID: profile.ledgerID,
                    accountID: account.id,
                    categoryID: resolvedCategoryID,
                    amountMinor: totalMinor,
                    occurredAtMs: input.occurredAtMs,
                    merchant: nil,
                    note: Self.sanitizedSettlementNote,
                    actorID: input.actorID
                )
            )

            let nowMs = currentTimestampMs()
            var settledLogs: [WorkLog] = []
            settledLogs.reserveCapacity(logsToSettle.count)
            for var log in logsToSettle {
                log.settledTransactionID = tx.id
                log.updatedAt = nowMs
                try log.update(db)
                settledLogs.append(log)
            }
            settledLogs.sort {
                if $0.workDate != $1.workDate {
                    return $0.workDate < $1.workDate
                }
                return $0.id.uuidString < $1.id.uuidString
            }
            return (tx, settledLogs)
        }
    }

    // MARK: - Helpers

    private struct ValidatedProfileFields {
        let name: String
        let currencyCode: String
        let monthlySalaryMinor: Int64?
        let hourlyRateMinor: Int64?
    }

    private func validateProfileFields(
        name: String,
        payMode: WorkPayMode,
        currencyCode: String,
        monthlySalaryMinor: Int64?,
        standardMonthlyMinutes: Int,
        hourlyRateMinor: Int64?,
        defaultRegularMinutes: Int,
        defaultOvertimeMultiplierBps: Int
    ) throws -> ValidatedProfileFields {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw WorkLogRepositoryError.invalidName
        }
        guard let normalizedCurrency = normalizeCurrencyCode(currencyCode) else {
            throw WorkLogRepositoryError.invalidCurrencyCode(currencyCode)
        }
        guard standardMonthlyMinutes > 0,
              (1...1_440).contains(defaultRegularMinutes) else {
            throw WorkLogRepositoryError.invalidDuration
        }
        guard OvertimeMultiplierOption.allowedBps.contains(defaultOvertimeMultiplierBps) else {
            throw WorkLogRepositoryError.invalidOvertimeMultiplier(defaultOvertimeMultiplierBps)
        }

        let resolvedMonthlySalary: Int64?
        let resolvedHourlyRate: Int64?
        switch payMode {
        case .monthly:
            guard let salary = monthlySalaryMinor, salary > 0 else {
                throw WorkLogRepositoryError.invalidAmount
            }
            resolvedMonthlySalary = salary
            resolvedHourlyRate = nil
        case .hourly:
            guard let rate = hourlyRateMinor, rate > 0 else {
                throw WorkLogRepositoryError.invalidAmount
            }
            resolvedMonthlySalary = nil
            resolvedHourlyRate = rate
        }

        return ValidatedProfileFields(
            name: trimmedName,
            currencyCode: normalizedCurrency,
            monthlySalaryMinor: resolvedMonthlySalary,
            hourlyRateMinor: resolvedHourlyRate
        )
    }

    private func ensurePersonalLedger(in db: Database, ledgerID: UUID) throws {
        guard let ledger = try Ledger
            .filter(Column("id") == ledgerID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw WorkLogRepositoryError.ledgerNotFound(ledgerID)
        }
        guard ledger.kind == .personal else {
            throw WorkLogRepositoryError.nonPersonalLedgerNotAllowed(ledgerID)
        }
    }

    private func fetchValidAccount(
        in db: Database,
        ledgerID: UUID,
        accountID: UUID,
        expectedCurrencyCode: String
    ) throws -> Account {
        guard let account = try Account
            .filter(Column("id") == accountID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw WorkLogRepositoryError.accountNotFound(accountID)
        }
        guard account.ledgerID == ledgerID else {
            throw WorkLogRepositoryError.crossLedgerReference(
                expectedLedgerID: ledgerID,
                entityID: accountID
            )
        }
        guard !account.isArchived else {
            throw WorkLogRepositoryError.archivedAccountNotAllowed(accountID)
        }
        guard account.type != .receivable else {
            throw WorkLogRepositoryError.receivableAccountNotAllowed(accountID)
        }
        let accountCurrency = account.currencyCode.uppercased()
        guard accountCurrency == expectedCurrencyCode.uppercased() else {
            throw WorkLogRepositoryError.currencyMismatch(
                expected: expectedCurrencyCode.uppercased(),
                actual: accountCurrency
            )
        }
        return account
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

    private static func computeLogEarnedMinor(
        profile: WorkProfile,
        regularMinutes: Int,
        overtimeMinutes: Int,
        overtimeMultiplierBps: Int
    ) throws -> Int64 {
        switch profile.payMode {
        case .hourly:
            guard let rate = profile.hourlyRateMinor, rate > 0 else {
                throw WorkLogRepositoryError.invalidAmount
            }
            let regularNumerator = Decimal(rate) * Decimal(regularMinutes) * bpsScale
            let overtimeNumerator = overtimeMultiplierBps > 0
                ? Decimal(rate) * Decimal(overtimeMinutes) * Decimal(overtimeMultiplierBps)
                : Decimal(0)
            // Single division + single plain rounding avoids double-rounding drift across regular and overtime pay.
            return try roundedMinorUnits((regularNumerator + overtimeNumerator) / hourlyBpsDivisor)

        case .monthly:
            guard overtimeMinutes > 0, overtimeMultiplierBps > 0 else { return 0 }
            guard let monthlySalary = profile.monthlySalaryMinor, monthlySalary > 0 else {
                throw WorkLogRepositoryError.invalidAmount
            }
            let numerator = Decimal(monthlySalary) * Decimal(overtimeMinutes) * Decimal(overtimeMultiplierBps)
            let denominator = Decimal(profile.standardMonthlyMinutes) * bpsScale
            return try roundedMinorUnits(numerator / denominator)
        }
    }

    private static func roundedMinorUnits(_ value: Decimal) throws -> Int64 {
        var source = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &source, 0, .plain)
        guard !rounded.isNaN,
              rounded >= Decimal(Int64.min),
              rounded <= Decimal(Int64.max) else {
            throw WorkLogRepositoryError.amountOverflow
        }
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    private static func checkedAdd(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow else {
            throw WorkLogRepositoryError.amountOverflow
        }
        return sum
    }

    static func isValidWorkDate(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 10,
              bytes[4] == UInt8(ascii: "-"),
              bytes[7] == UInt8(ascii: "-") else {
            return false
        }
        for index in [0, 1, 2, 3, 5, 6, 8, 9] where bytes[index] < UInt8(ascii: "0") || bytes[index] > UInt8(ascii: "9") {
            return false
        }
        guard let year = Int(value.prefix(4)),
              let month = Int(value.dropFirst(5).prefix(2)),
              let day = Int(value.suffix(2)),
              (1...9999).contains(year),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return false
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components) else {
            return false
        }
        let roundTripped = calendar.dateComponents([.year, .month, .day], from: date)
        return roundTripped.year == year && roundTripped.month == month && roundTripped.day == day
    }
}
