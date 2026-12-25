import Foundation
import LedgerCore
import os
import UserNotifications

extension Notification.Name {
    static let jiZhangOpenWorkLogRequested = Notification.Name("jizhang.app.openWorkLogRequested")
    static let jiZhangOpenReflectionsRequested = Notification.Name("jizhang.app.openReflectionsRequested")
}

final class WorkNotificationScheduler: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = WorkNotificationScheduler()

    static let identifierPrefix = "jizhang.work_reminder."
    static let reflectionIdentifierPrefix = "jizhang.reflection_due."
    static let billIdentifierPrefix = "jizhang.bill_due."
    static let categoryIdentifier = "WORK_LOG_REMINDER"
    static let normalActionIdentifier = "WORK_LOG_NORMAL"
    static let restActionIdentifier = "WORK_LOG_REST"
    static let pendingOpenWorkLogDateKey = "jizhang.app.pendingOpenWorkLogDate"
    static let pendingOpenReflectionsKey = "jizhang.app.pendingOpenReflections"

    private let serialQueue = RescheduleSerialQueue()
    private let logger = Logger(subsystem: "com.local.jizhang", category: "WorkNotificationScheduler")

    private override init() {
        super.init()
    }

    func registerCategoriesAndDelegate() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let normalAction = UNNotificationAction(
            identifier: Self.normalActionIdentifier,
            title: "正常打卡",
            options: []
        )
        let restAction = UNNotificationAction(
            identifier: Self.restActionIdentifier,
            title: "今天休息",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [normalAction, restAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
    }

    func requestAuthorization() async -> UNAuthorizationStatus {
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        return await center.notificationSettings().authorizationStatus
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    @MainActor
    func rescheduleRollingWeek(environment: AppEnvironment, now: Date = Date()) async {
        guard !environment.isDatabaseUnavailable else { return }
        let enabled = environment.workReminderEnabled
        let hour = environment.workReminderHour
        let minute = environment.workReminderMinute
        let weekdays = environment.workReminderWeekdays
        let preferredLedgerID = environment.activeLedgerID
        let repository = environment.workLogRepository

        await serialQueue.run { [self] in
            await self.performReschedule(
                enabled: enabled,
                hour: hour,
                minute: minute,
                weekdays: weekdays,
                preferredLedgerID: preferredLedgerID,
                repository: repository,
                now: now,
                calendar: .current
            )
        }
    }

    @MainActor
    func rescheduleReflectionReminders(environment: AppEnvironment, now: Date = Date()) async {
        guard !environment.isDatabaseUnavailable else { return }
        let enabled = environment.reflectionReminderEnabled
        let ledgerID = environment.activeLedgerID
        let repo = environment.spendReflectionRepository

        await serialQueue.run {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let oldIDs = pending
                .map(\.identifier)
                .filter { $0.hasPrefix(Self.reflectionIdentifierPrefix) }
            if !oldIDs.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: oldIDs)
            }

            guard enabled else { return }
            let settings = await center.notificationSettings()
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                break
            default:
                return
            }

            let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded())
            let upcoming = (try? repo.listUpcomingReflections(ledgerID: ledgerID, afterMs: nowMs, limit: 20)) ?? []
            guard !upcoming.isEmpty else { return }

            let cal = Self.gregorianCalendar(matching: .current)
            for reflection in upcoming {
                let rawDate = Date(timeIntervalSince1970: TimeInterval(reflection.dueAt) / 1000)
                let fireDate: Date
                let hour = cal.component(.hour, from: rawDate)
                if hour < 9 || hour >= 22 {
                    // Gently shift late-night/early-morning due times to 10:00 AM next morning
                    let dayStart = cal.startOfDay(for: rawDate)
                    let baseDay = hour >= 22 ? (cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart) : dayStart
                    fireDate = cal.date(bySettingHour: 10, minute: 0, second: 0, of: baseDay) ?? rawDate
                } else {
                    fireDate = rawDate
                }
                guard fireDate > now else { continue }

                var comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
                comps.calendar = cal
                comps.timeZone = cal.timeZone

                let content = UNMutableNotificationContent()
                content.title = "7 天消费回访到期"
                content.body = "7 天前的那笔冲动或大额消费，现在回头看值回票价还是后悔了？"
                content.sound = .default

                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                let request = UNNotificationRequest(
                    identifier: "\(Self.reflectionIdentifierPrefix)\(reflection.id.uuidString)",
                    content: content,
                    trigger: trigger
                )
                try? await center.add(request)
            }
        }
    }

    @MainActor
    func rescheduleBillReminders(environment: AppEnvironment, now: Date = Date()) async {
        guard !environment.isDatabaseUnavailable else { return }
        let enabled = environment.billReminderEnabled
        let daysBefore = min(max(environment.billReminderDaysBefore, 1), 7)
        let ledgerID = environment.activeLedgerID
        let recurringRepo = environment.recurringRuleRepository
        let accountRepo = environment.accountRepository
        let txRepo = environment.transactionRepository

        await serialQueue.run {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let oldIDs = pending
                .map(\.identifier)
                .filter { $0.hasPrefix(Self.billIdentifierPrefix) }
            if !oldIDs.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: oldIDs)
            }

            guard enabled else { return }
            let settings = await center.notificationSettings()
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                break
            default:
                return
            }

            let cal = Self.gregorianCalendar(matching: .current)
            var scheduledCount = 0

            // 1. Recurring expense bills within next 30 days
            if let bills = try? recurringRepo.upcomingBills(ledgerID: ledgerID, withinDays: 30, referenceDate: now) {
                for bill in bills where bill.rule.kind == .expense && scheduledCount < 14 {
                    let dueDate = Date(timeIntervalSince1970: TimeInterval(bill.rule.nextDueAt) / 1000)
                    let dueStart = cal.startOfDay(for: dueDate)
                    let targetDay = cal.date(byAdding: .day, value: -daysBefore, to: dueStart) ?? dueStart
                    guard let fireDate = cal.date(bySettingHour: 9, minute: 30, second: 0, of: targetDay),
                          fireDate > now else {
                        continue
                    }

                    var comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
                    comps.calendar = cal
                    comps.timeZone = cal.timeZone

                    let content = UNMutableNotificationContent()
                    content.title = "固定账单即将到期：\(bill.rule.title)"
                    content.body = "预计支出 \(Money.format(bill.rule.amountMinor, currencyCode: bill.rule.currencyCode))（提前 \(daysBefore) 天提醒），记得核对是否续订。"
                    content.sound = .default

                    let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                    let request = UNNotificationRequest(
                        identifier: "\(Self.billIdentifierPrefix)rule.\(bill.rule.id.uuidString)",
                        content: content,
                        trigger: trigger
                    )
                    try? await center.add(request)
                    scheduledCount += 1
                }
            }

            // 2. Credit card repayment due dates
            if let snapshots = try? accountRepo.listAccountBalances(ledgerID: ledgerID, asOfMs: nil, includeArchived: false),
               let allTxs = try? txRepo.fetchLedgerTransactions(ledgerID: ledgerID, fromMs: nil, toMs: nil) {
                let rawTxs = allTxs.map(\.transaction)
                for snap in snapshots where snap.account.type == .creditCard && scheduledCount < 20 {
                    guard let statementDay = snap.account.statementDay,
                          let dueRule = snap.account.dueRule else { continue }
                    let cardTxs = rawTxs.filter {
                        $0.accountID == snap.account.id || $0.counterpartyAccountID == snap.account.id
                    }
                    guard let cycle = try? CreditCardCycleCalculator.computeCycle(
                        account: snap.account,
                        statementDay: statementDay,
                        dueRule: dueRule,
                        transactions: cardTxs,
                        asOfDate: now
                    ),
                          cycle.statementBalanceMinor > 0,
                          cycle.daysUntilDue > 0 else {
                        continue
                    }

                    let offsetDays = max(0, cycle.daysUntilDue - daysBefore)
                    let todayStart = cal.startOfDay(for: now)
                    let targetDay = cal.date(byAdding: .day, value: offsetDays, to: todayStart) ?? todayStart
                    guard let fireDate = cal.date(bySettingHour: 9, minute: 30, second: 0, of: targetDay),
                          fireDate > now else {
                        continue
                    }

                    var comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
                    comps.calendar = cal
                    comps.timeZone = cal.timeZone

                    let content = UNMutableNotificationContent()
                    content.title = "信用卡还款提醒：\(snap.account.name)"
                    content.body = "本期已出账单 \(Money.format(cycle.statementBalanceMinor, currencyCode: snap.account.currencyCode))，请按期还款避免逾期。"
                    content.sound = .default

                    let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                    let request = UNNotificationRequest(
                        identifier: "\(Self.billIdentifierPrefix)card.\(snap.account.id.uuidString)",
                        content: content,
                        trigger: trigger
                    )
                    try? await center.add(request)
                    scheduledCount += 1
                }
            }
        }
    }

    func rescheduleRollingWeekUsingStoredPreferences(
        database: DatabaseManager,
        preferredLedgerID: UUID?,
        now: Date = Date()
    ) async {
        let prefs = Self.readStoredPreferences(from: .standard)
        let repository = WorkLogRepository(database: database)
        let resolvedPreferredLedgerID = preferredLedgerID
            ?? UserDefaults.standard.string(forKey: AppEnvironment.Keys.activeLedgerID)
                .flatMap(UUID.init(uuidString:))

        await serialQueue.run { [self] in
            await self.performReschedule(
                enabled: prefs.enabled,
                hour: prefs.hour,
                minute: prefs.minute,
                weekdays: prefs.weekdays,
                preferredLedgerID: resolvedPreferredLedgerID,
                repository: repository,
                now: now,
                calendar: .current
            )
        }
    }

    static func computeScheduleDates(
        now: Date,
        hour: Int,
        minute: Int,
        weekdays: Set<Int>,
        completedDateStrings: Set<String>,
        horizonDays: Int = 7,
        calendar: Calendar = .current
    ) -> [(dateString: String, components: DateComponents)] {
        guard horizonDays > 0, !weekdays.isEmpty else { return [] }

        let gregorian = gregorianCalendar(matching: calendar)
        let clampedHour = min(max(hour, 0), 23)
        let clampedMinute = min(max(minute, 0), 59)
        let todayStart = gregorian.startOfDay(for: now)

        var results: [(dateString: String, components: DateComponents)] = []
        results.reserveCapacity(horizonDays)

        for offset in 0..<horizonDays {
            guard let candidateDay = gregorian.date(byAdding: .day, value: offset, to: todayStart) else {
                continue
            }
            let weekday = gregorian.component(.weekday, from: candidateDay)
            guard weekdays.contains(weekday) else { continue }

            let dayParts = gregorian.dateComponents([.year, .month, .day], from: candidateDay)
            guard let year = dayParts.year,
                  let month = dayParts.month,
                  let day = dayParts.day else {
                continue
            }

            let dateString = String(format: "%04d-%02d-%02d", year, month, day)
            guard !completedDateStrings.contains(dateString) else { continue }

            var triggerComponents = DateComponents()
            triggerComponents.calendar = gregorian
            triggerComponents.timeZone = gregorian.timeZone
            triggerComponents.year = year
            triggerComponents.month = month
            triggerComponents.day = day
            triggerComponents.hour = clampedHour
            triggerComponents.minute = clampedMinute
            triggerComponents.second = 0

            guard let fireDate = gregorian.date(from: triggerComponents), fireDate > now else {
                continue
            }

            results.append((dateString: dateString, components: triggerComponents))
        }

        return results
    }

    static func storePendingOpenWorkLogDate(_ dateString: String, userDefaults: UserDefaults = .standard) {
        guard isValidWorkDate(dateString) else { return }
        userDefaults.set(dateString, forKey: pendingOpenWorkLogDateKey)
    }

    static func consumeStoredPendingOpenWorkLogDate(userDefaults: UserDefaults = .standard) -> String? {
        guard let raw = userDefaults.string(forKey: pendingOpenWorkLogDateKey) else {
            return nil
        }
        userDefaults.removeObject(forKey: pendingOpenWorkLogDateKey)
        return isValidWorkDate(raw) ? raw : nil
    }

    static func storePendingOpenReflections(userDefaults: UserDefaults = .standard) {
        userDefaults.set(true, forKey: pendingOpenReflectionsKey)
    }

    static func consumeStoredPendingOpenReflections(userDefaults: UserDefaults = .standard) -> Bool {
        guard userDefaults.bool(forKey: pendingOpenReflectionsKey) else { return false }
        userDefaults.removeObject(forKey: pendingOpenReflectionsKey)
        return true
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let actionID = response.actionIdentifier
        let request = response.notification.request
        let categoryID = request.content.categoryIdentifier
        let requestID = request.identifier
        let userInfoWorkDate = request.content.userInfo["work_date"] as? String

        await handleNotificationAction(
            actionID: actionID,
            categoryID: categoryID,
            requestID: requestID,
            userInfoWorkDate: userInfoWorkDate
        )
    }

    // MARK: - Internal Helpers

    private func handleNotificationAction(
        actionID: String,
        categoryID: String,
        requestID: String,
        userInfoWorkDate: String?
    ) async {
        if requestID.hasPrefix(Self.reflectionIdentifierPrefix) {
            if actionID == UNNotificationDefaultActionIdentifier {
                Self.storePendingOpenReflections()
                await MainActor.run {
                    NotificationCenter.default.post(name: .jiZhangOpenReflectionsRequested, object: nil)
                }
            }
            return
        }

        guard categoryID == Self.categoryIdentifier || requestID.hasPrefix(Self.identifierPrefix) else {
            return
        }

        let extractedDate = Self.extractWorkDate(userInfoWorkDate: userInfoWorkDate, requestIdentifier: requestID)

        switch actionID {
        case UNNotificationDefaultActionIdentifier:
            let targetDate = extractedDate ?? Self.dateString(for: Date(), calendar: .current)
            Self.storePendingOpenWorkLogDate(targetDate)
            await MainActor.run {
                NotificationCenter.default.post(
                    name: .jiZhangOpenWorkLogRequested,
                    object: nil,
                    userInfo: ["work_date": targetDate]
                )
            }

        case Self.normalActionIdentifier:
            guard let workDate = extractedDate else { return }
            await recordQuickWorkAction(workDate: workDate, markRestForAll: false)

        case Self.restActionIdentifier:
            guard let workDate = extractedDate else { return }
            await recordQuickWorkAction(workDate: workDate, markRestForAll: true)

        default:
            break
        }
    }

    private func recordQuickWorkAction(workDate: String, markRestForAll: Bool) async {
        let opened: (database: DatabaseManager, ownsDatabase: Bool)
        do {
            opened = try Self.openDatabase()
        } catch {
            logger.error("Failed to open database for work notification action: \(error.localizedDescription, privacy: .public)")
            return
        }
        defer {
            if opened.ownsDatabase {
                try? opened.database.writer.close()
            }
        }

        let defaults = UserDefaults.standard
        let preferredLedgerID = defaults.string(forKey: AppEnvironment.Keys.activeLedgerID)
            .flatMap(UUID.init(uuidString:))
        let repository = WorkLogRepository(database: opened.database)

        var didMutate = false
        do {
            if let personalLedgerID = try repository.resolvePersonalWorkLedgerID(
                preferredLedgerID: preferredLedgerID ?? UUID()
            ) {
                let unloggedProfiles = try repository.unloggedActiveProfiles(
                    ledgerID: personalLedgerID,
                    workDate: workDate
                )

                if markRestForAll {
                    for profile in unloggedProfiles {
                        _ = try repository.upsertLog(
                            UpsertWorkLogInput(
                                profileID: profile.id,
                                workDate: workDate,
                                isRestDay: true,
                                regularMinutes: 0,
                                overtimeMinutes: 0,
                                overtimeMultiplierBps: profile.defaultOvertimeMultiplierBps
                            )
                        )
                        didMutate = true
                    }
                } else if let firstProfile = unloggedProfiles.first {
                    _ = try repository.upsertLog(
                        UpsertWorkLogInput(
                            profileID: firstProfile.id,
                            workDate: workDate,
                            isRestDay: false,
                            regularMinutes: firstProfile.defaultRegularMinutes,
                            overtimeMinutes: 0,
                            overtimeMultiplierBps: firstProfile.defaultOvertimeMultiplierBps
                        )
                    )
                    didMutate = true
                }
            }
        } catch {
            logger.error("Failed to record work log from notification action: \(error.localizedDescription, privacy: .public)")
        }

        if didMutate {
            AppEnvironment.recordExternalMutation(userDefaults: defaults)
            NotificationCenter.default.post(name: .jizhangExternalDataDidChange, object: nil)
        }

        await rescheduleRollingWeekUsingStoredPreferences(
            database: opened.database,
            preferredLedgerID: preferredLedgerID
        )
    }

    private func performReschedule(
        enabled: Bool,
        hour: Int,
        minute: Int,
        weekdays: Set<Int>,
        preferredLedgerID: UUID?,
        repository: WorkLogRepository,
        now: Date,
        calendar: Calendar
    ) async {
        let center = UNUserNotificationCenter.current()
        guard enabled, !weekdays.isEmpty else {
            await Self.removePendingWorkReminders(center: center)
            return
        }

        let authStatus = await center.notificationSettings().authorizationStatus
        guard authStatus == .authorized || authStatus == .provisional || authStatus == .ephemeral else {
            await Self.removePendingWorkReminders(center: center)
            return
        }

        do {
            guard let personalLedgerID = try repository.resolvePersonalWorkLedgerID(
                preferredLedgerID: preferredLedgerID ?? UUID()
            ) else {
                await Self.removePendingWorkReminders(center: center)
                return
            }

            let activeProfiles = try repository.listProfiles(ledgerID: personalLedgerID, includeInactive: false)
            guard !activeProfiles.isEmpty else {
                await Self.removePendingWorkReminders(center: center)
                return
            }

            let horizonDays = 7
            let candidateDates = Self.dateStrings(startingAt: now, horizonDays: horizonDays, calendar: calendar)
            let completedDates = try repository.loggedDateSet(ledgerID: personalLedgerID, dates: candidateDates)
            let scheduleItems = Self.computeScheduleDates(
                now: now,
                hour: hour,
                minute: minute,
                weekdays: weekdays,
                completedDateStrings: completedDates,
                horizonDays: horizonDays,
                calendar: calendar
            )

            await Self.removePendingWorkReminders(center: center)

            for item in scheduleItems {
                let content = UNMutableNotificationContent()
                content.title = "今天上了几个小时班？"
                content.body = "轻点记录今日工时，或长按快捷打卡。"
                content.sound = .default
                content.categoryIdentifier = Self.categoryIdentifier
                content.userInfo = ["work_date": item.dateString]

                let trigger = UNCalendarNotificationTrigger(dateMatching: item.components, repeats: false)
                let request = UNNotificationRequest(
                    identifier: Self.identifierPrefix + item.dateString,
                    content: content,
                    trigger: trigger
                )
                do {
                    try await center.add(request)
                } catch {
                    logger.error("Failed to schedule work reminder for \(item.dateString, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        } catch {
            logger.error("Failed to compute work reminders: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func openDatabase() throws -> (database: DatabaseManager, ownsDatabase: Bool) {
        if let activeDatabase = AppEnvironment.activeDatabaseManager() {
            return (activeDatabase, false)
        }
        let paths = try AppEnvironment.sharedDatabasePaths()
        let database = try DatabaseManager(
            path: paths.databaseURL.path,
            backupsDirectory: paths.backupsDirectoryURL
        )
        return (database, true)
    }

    private static func readStoredPreferences(
        from userDefaults: UserDefaults
    ) -> (enabled: Bool, hour: Int, minute: Int, weekdays: Set<Int>) {
        let enabled = userDefaults.bool(forKey: AppEnvironment.Keys.workReminderEnabled)
        let hour = (userDefaults.object(forKey: AppEnvironment.Keys.workReminderHour) as? NSNumber)
            .map { min(max($0.intValue, 0), 23) } ?? 21
        let minute = (userDefaults.object(forKey: AppEnvironment.Keys.workReminderMinute) as? NSNumber)
            .map { min(max($0.intValue, 0), 59) } ?? 0
        let weekdays: Set<Int>
        if let stored = userDefaults.array(forKey: AppEnvironment.Keys.workReminderWeekdays) as? [Int] {
            weekdays = Set(stored.filter { (1...7).contains($0) })
        } else {
            weekdays = [2, 3, 4, 5, 6]
        }
        return (enabled, hour, minute, weekdays)
    }

    private static func removePendingWorkReminders(center: UNUserNotificationCenter) async {
        let pending = await center.pendingNotificationRequests()
        let idsToRemove = pending
            .map(\.identifier)
            .filter { $0.hasPrefix(identifierPrefix) }
        if !idsToRemove.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: idsToRemove)
        }
    }

    private static func gregorianCalendar(matching calendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }

    private static func dateStrings(startingAt now: Date, horizonDays: Int, calendar: Calendar) -> [String] {
        let gregorian = gregorianCalendar(matching: calendar)
        let todayStart = gregorian.startOfDay(for: now)
        var dates: [String] = []
        dates.reserveCapacity(horizonDays)
        for offset in 0..<horizonDays {
            if let day = gregorian.date(byAdding: .day, value: offset, to: todayStart) {
                dates.append(dateString(for: day, calendar: gregorian))
            }
        }
        return dates
    }

    private static func dateString(for date: Date, calendar: Calendar) -> String {
        let gregorian = gregorianCalendar(matching: calendar)
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    private static func extractWorkDate(userInfoWorkDate: String?, requestIdentifier: String) -> String? {
        if let candidate = userInfoWorkDate, isValidWorkDate(candidate) {
            return candidate
        }
        if requestIdentifier.hasPrefix(identifierPrefix) {
            let suffix = String(requestIdentifier.dropFirst(identifierPrefix.count))
            if isValidWorkDate(suffix) {
                return suffix
            }
        }
        return nil
    }

    private static func isValidWorkDate(_ value: String) -> Bool {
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
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            return false
        }
        let roundTripped = calendar.dateComponents([.year, .month, .day], from: date)
        return roundTripped.year == year && roundTripped.month == month && roundTripped.day == day
    }
}

private actor RescheduleSerialQueue {
    private var tail: Task<Void, Never>?

    func run(_ operation: @escaping @Sendable () async -> Void) async {
        let previous = tail
        let current = Task {
            await previous?.value
            await operation()
        }
        tail = current
        await current.value
    }
}
