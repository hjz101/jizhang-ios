import Foundation
import LedgerCore
import Observation

extension Notification.Name {
    static let jizhangExternalDataDidChange = Notification.Name("jizhang.app.externalDataDidChange")
}

@Observable
@MainActor
final class AppEnvironment {
    enum Keys {
        nonisolated static let localUserID = "jizhang.app.localUserID"
        nonisolated static let activeLedgerID = "jizhang.app.activeLedgerID"
        nonisolated static let launchToQuickEntry = "jizhang.app.launchToQuickEntry"
        nonisolated static let lastMutationAtMs = "jizhang.app.lastMutationAtMs"
        nonisolated static let themeAccent = "jizhang.app.themeAccent"
        nonisolated static let appearanceMode = "jizhang.app.appearanceMode"
        nonisolated static let useOnDeviceAI = "jizhang.app.useOnDeviceAI"
        nonisolated static let byokConfiguration = "jizhang.app.byokConfiguration"
        nonisolated static let workReminderEnabled = "jizhang.app.workReminderEnabled"
        nonisolated static let workReminderHour = "jizhang.app.workReminderHour"
        nonisolated static let workReminderMinute = "jizhang.app.workReminderMinute"
        nonisolated static let workReminderWeekdays = "jizhang.app.workReminderWeekdays"
        nonisolated static let pendingStagedImportPath = StagedBillImportStore.pendingStagedImportPathKey
        nonisolated static let displayInLifeHours = "jizhang.app.displayInLifeHours"
        nonisolated static let monthlySavingsTargetMinor = "jizhang.app.monthlySavingsTargetMinor"
        nonisolated static let companionPersona = "jizhang.app.companionPersona"
        nonisolated static let reflectionReminderEnabled = "jizhang.app.reflectionReminderEnabled"
        nonisolated static let reflectionThresholdMinor = "jizhang.app.reflectionThresholdMinor"
        nonisolated static let lastUsedAccountID = "jizhang.app.lastUsedAccountID"
        nonisolated static let isPrivacyMaskEnabled = "jizhang.app.isPrivacyMaskEnabled"
        nonisolated static let isBiometricLockEnabled = "jizhang.app.isBiometricLockEnabled"
        nonisolated static let billReminderEnabled = "jizhang.app.billReminderEnabled"
        nonisolated static let billReminderDaysBefore = "jizhang.app.billReminderDaysBefore"
        nonisolated static let clipboardDetectionEnabled = "jizhang.app.clipboardDetectionEnabled"
        nonisolated static let hasCompletedOnboarding = "jizhang.app.hasCompletedOnboarding"
        nonisolated static let cloudSyncConfiguration = "jizhang.app.cloudSyncConfiguration"
        nonisolated static let workspaceConfig = "jizhang.app.workspaceConfig.v2"
    }

    private let userDefaults: UserDefaults
    private let externalDataObserver = ExternalDataObserver()
    private let stagedImportObserver = ExternalDataObserver()

    let databaseURL: URL
    let backupsDirectoryURL: URL
    let attachmentsDirectoryURL: URL
    let externalBackupCoordinator: ExternalBackupCoordinator
    let secretStore: any SecretStore
    let syncSecretStore: any SecretStore
    let syncE2EESecretStore: any SecretStore
    private var autoSyncDebounceTask: Task<Void, Never>?

    private(set) var localUserID: UUID
    var activeLedgerID: UUID {
        didSet {
            userDefaults.set(activeLedgerID.uuidString, forKey: Keys.activeLedgerID)
        }
    }
    var launchToQuickEntry: Bool {
        didSet {
            userDefaults.set(launchToQuickEntry, forKey: Keys.launchToQuickEntry)
        }
    }
    var themeAccent: AppThemeAccent {
        didSet {
            userDefaults.set(themeAccent.rawValue, forKey: Keys.themeAccent)
        }
    }
    var appearanceMode: AppAppearanceMode {
        didSet {
            userDefaults.set(appearanceMode.rawValue, forKey: Keys.appearanceMode)
        }
    }
    var useOnDeviceAI: Bool {
        didSet {
            userDefaults.set(useOnDeviceAI, forKey: Keys.useOnDeviceAI)
        }
    }
    var byokConfiguration: BYOKConfiguration {
        didSet {
            if let data = try? JSONEncoder().encode(byokConfiguration) {
                userDefaults.set(data, forKey: Keys.byokConfiguration)
            }
        }
    }
    var cloudSyncConfiguration: CloudSyncConfiguration {
        didSet {
            if let data = try? JSONEncoder().encode(cloudSyncConfiguration) {
                userDefaults.set(data, forKey: Keys.cloudSyncConfiguration)
            }
        }
    }
    var workspaceConfig: DashboardWorkspaceConfig {
        didSet {
            if let data = try? JSONEncoder().encode(workspaceConfig) {
                userDefaults.set(data, forKey: Keys.workspaceConfig)
            }
        }
    }
    var workReminderEnabled: Bool {
        didSet {
            userDefaults.set(workReminderEnabled, forKey: Keys.workReminderEnabled)
        }
    }
    var workReminderHour: Int {
        didSet {
            let clamped = min(max(workReminderHour, 0), 23)
            if workReminderHour != clamped {
                workReminderHour = clamped
                return
            }
            userDefaults.set(clamped, forKey: Keys.workReminderHour)
        }
    }
    var workReminderMinute: Int {
        didSet {
            let clamped = min(max(workReminderMinute, 0), 59)
            if workReminderMinute != clamped {
                workReminderMinute = clamped
                return
            }
            userDefaults.set(clamped, forKey: Keys.workReminderMinute)
        }
    }
    var workReminderWeekdays: Set<Int> {
        didSet {
            let valid = workReminderWeekdays.filter { (1...7).contains($0) }
            if workReminderWeekdays != valid {
                workReminderWeekdays = valid
                return
            }
            userDefaults.set(Array(valid).sorted(), forKey: Keys.workReminderWeekdays)
        }
    }
    var displayInLifeHours: Bool {
        didSet {
            userDefaults.set(displayInLifeHours, forKey: Keys.displayInLifeHours)
        }
    }
    var monthlySavingsTargetMinor: Int64 {
        didSet {
            let clamped = max(0, monthlySavingsTargetMinor)
            if monthlySavingsTargetMinor != clamped {
                monthlySavingsTargetMinor = clamped
                return
            }
            userDefaults.set(clamped, forKey: Keys.monthlySavingsTargetMinor)
        }
    }
    var companionPersona: CompanionPersona {
        didSet {
            userDefaults.set(companionPersona.rawValue, forKey: Keys.companionPersona)
        }
    }
    var reflectionReminderEnabled: Bool {
        didSet {
            userDefaults.set(reflectionReminderEnabled, forKey: Keys.reflectionReminderEnabled)
        }
    }
    var reflectionThresholdMinor: Int64 {
        didSet {
            let clamped = max(100, reflectionThresholdMinor)
            if reflectionThresholdMinor != clamped {
                reflectionThresholdMinor = clamped
                return
            }
            userDefaults.set(clamped, forKey: Keys.reflectionThresholdMinor)
        }
    }
    var lastUsedAccountID: UUID? {
        didSet {
            userDefaults.set(lastUsedAccountID?.uuidString, forKey: Keys.lastUsedAccountID)
        }
    }
    var isPrivacyMaskEnabled: Bool {
        didSet {
            userDefaults.set(isPrivacyMaskEnabled, forKey: Keys.isPrivacyMaskEnabled)
        }
    }
    var isBiometricLockEnabled: Bool {
        didSet {
            userDefaults.set(isBiometricLockEnabled, forKey: Keys.isBiometricLockEnabled)
        }
    }
    var billReminderEnabled: Bool {
        didSet {
            userDefaults.set(billReminderEnabled, forKey: Keys.billReminderEnabled)
        }
    }
    var billReminderDaysBefore: Int {
        didSet {
            let clamped = min(max(billReminderDaysBefore, 1), 7)
            if billReminderDaysBefore != clamped {
                billReminderDaysBefore = clamped
                return
            }
            userDefaults.set(clamped, forKey: Keys.billReminderDaysBefore)
        }
    }
    var clipboardDetectionEnabled: Bool {
        didSet {
            userDefaults.set(clipboardDetectionEnabled, forKey: Keys.clipboardDetectionEnabled)
        }
    }
    var hasCompletedOnboarding: Bool {
        didSet {
            userDefaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding)
        }
    }
    var latestCompanionCommentary: CompanionCommentary?
    var latestAutoPostSummary: String?
    private(set) var pendingStagedImportURL: URL?
    var pendingOpenWorkLogDate: String?
    var pendingOpenReflections: Bool = false
    var pendingSpotlightTransactionID: UUID?
    private(set) var lastMutationAtMs: Int64 {
        didSet {
            userDefaults.set(lastMutationAtMs, forKey: Keys.lastMutationAtMs)
            externalBackupCoordinator.recordMutation(atMs: lastMutationAtMs)
        }
    }
    private(set) var refreshToken: Int = 0
    private(set) var isDatabaseUnavailable: Bool = false

    private(set) var databaseManager: DatabaseManager
    private(set) var ledgerRepository: LedgerRepository
    private(set) var accountRepository: AccountRepository
    private(set) var transactionRepository: TransactionRepository
    private(set) var salaryRepository: SalaryRepository
    private(set) var budgetRepository: BudgetRepository
    private(set) var recurringRuleRepository: RecurringRuleRepository
    private(set) var syncEngine: SyncEngine
    private(set) var insightsService: InsightsService
    private(set) var merchantRuleRepository: MerchantRuleRepository
    private(set) var columnMappingTemplateRepository: ColumnMappingTemplateRepository
    private(set) var importPipeline: ImportPipeline
    private(set) var pendingInboxRepository: PendingInboxRepository
    private(set) var workLogRepository: WorkLogRepository
    private(set) var lifeHoursService: LifeHoursAndSafeSpendService
    private(set) var spendReflectionRepository: SpendReflectionRepository
    private(set) var coolingWishlistRepository: CoolingWishlistRepository
    private(set) var savingGoalRepository: SavingGoalRepository
    private(set) var attachmentRepository: AttachmentRepository
    private(set) var exchangeRateRepository: ExchangeRateRepository
    private(set) var installmentPlanRepository: InstallmentPlanRepository
    private(set) var wealthRepository: WealthRepository
    private(set) var coupleSplitRepository: CoupleSplitRepository
    private(set) var ownedItemRepository: OwnedItemRepository
    private(set) var geoSpendingService: GeoSpendingService
    private(set) var specialProjectRepository: SpecialProjectRepository
    private(set) var gamificationEngine: GamificationEngine
    private(set) var voiceConciergeEngine: VoiceConciergeEngine
    private(set) var giftLedgerRepository: GiftLedgerRepository
    private(set) var financialHealthEngine: FinancialHealthEngine
    private(set) var lifeAdminRepository: LifeAdminRepository
    private(set) var safeSQLAnalyticsEngine: SafeSQLAnalyticsEngine
    private(set) var cashflowSimulatorService: CashflowSimulatorService
    private(set) var companionEngine: CompanionCommentaryEngine
    private(set) var smartEntryCoordinator: SmartEntryCoordinator

    private nonisolated static let activeDatabaseBox = ActiveDatabaseBox()

    nonisolated static func activeDatabaseManager() -> DatabaseManager? {
        activeDatabaseBox.get()
    }

    nonisolated static func sharedDatabasePaths() throws -> (databaseURL: URL, backupsDirectoryURL: URL) {
        let appSupportURL = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dataRootURL = appSupportURL.appendingPathComponent("JiZhang", isDirectory: true)
        return (
            databaseURL: dataRootURL.appendingPathComponent("ledger.sqlite"),
            backupsDirectoryURL: dataRootURL.appendingPathComponent("Backups", isDirectory: true)
        )
    }

    init(
        userDefaults: UserDefaults = .standard,
        secretStore: any SecretStore = KeychainSecretStore(),
        syncSecretStore: any SecretStore = KeychainSecretStore(
            service: "com.local.jizhang.sync",
            account: "sync_token"
        ),
        syncE2EESecretStore: any SecretStore = KeychainSecretStore(
            service: "com.local.jizhang.sync",
            account: "e2ee_passphrase"
        )
    ) throws {
        self.userDefaults = userDefaults
        self.secretStore = secretStore
        self.syncSecretStore = syncSecretStore
        self.syncE2EESecretStore = syncE2EESecretStore

        let paths = try Self.sharedDatabasePaths()
        self.databaseURL = paths.databaseURL
        self.backupsDirectoryURL = paths.backupsDirectoryURL
        self.attachmentsDirectoryURL = paths.databaseURL
            .deletingLastPathComponent()
            .appendingPathComponent("Attachments", isDirectory: true)

        let storedUserID = userDefaults.string(forKey: Keys.localUserID).flatMap(UUID.init(uuidString:))
        let resolvedUserID = storedUserID ?? UUID()
        if storedUserID == nil {
            userDefaults.set(resolvedUserID.uuidString, forKey: Keys.localUserID)
        }

        let storedMutationAtMs = userDefaults.object(forKey: Keys.lastMutationAtMs) as? Int64
            ?? (userDefaults.object(forKey: Keys.lastMutationAtMs) as? NSNumber)?.int64Value
            ?? 0
        self.launchToQuickEntry = userDefaults.bool(forKey: Keys.launchToQuickEntry)
        self.themeAccent = userDefaults.string(forKey: Keys.themeAccent)
            .flatMap(AppThemeAccent.init(rawValue:)) ?? .glacier
        self.appearanceMode = userDefaults.string(forKey: Keys.appearanceMode)
            .flatMap(AppAppearanceMode.init(rawValue:)) ?? .system
        self.useOnDeviceAI = Self.readUseOnDeviceAI(from: userDefaults)
        self.byokConfiguration = Self.readBYOKConfiguration(from: userDefaults)
        let loadedSyncConfig = Self.readCloudSyncConfiguration(from: userDefaults)
        self.cloudSyncConfiguration = loadedSyncConfig
        if let wsData = userDefaults.data(forKey: Keys.workspaceConfig),
           let decodedWS = try? JSONDecoder().decode(DashboardWorkspaceConfig.self, from: wsData) {
            self.workspaceConfig = decodedWS
        } else {
            self.workspaceConfig = DashboardWorkspaceConfig()
        }
        if userDefaults.data(forKey: Keys.cloudSyncConfiguration) == nil,
           let encoded = try? JSONEncoder().encode(loadedSyncConfig) {
            userDefaults.set(encoded, forKey: Keys.cloudSyncConfiguration)
        }
        self.workReminderEnabled = userDefaults.bool(forKey: Keys.workReminderEnabled)
        self.workReminderHour = Self.readClampedInt(
            from: userDefaults,
            key: Keys.workReminderHour,
            defaultValue: 21,
            range: 0...23
        )
        self.workReminderMinute = Self.readClampedInt(
            from: userDefaults,
            key: Keys.workReminderMinute,
            defaultValue: 0,
            range: 0...59
        )
        self.workReminderWeekdays = Self.readWorkReminderWeekdays(from: userDefaults)
        self.displayInLifeHours = userDefaults.bool(forKey: Keys.displayInLifeHours)
        let storedSavingsTarget = userDefaults.object(forKey: Keys.monthlySavingsTargetMinor) as? Int64
            ?? (userDefaults.object(forKey: Keys.monthlySavingsTargetMinor) as? NSNumber)?.int64Value
            ?? 0
        self.monthlySavingsTargetMinor = max(0, storedSavingsTarget)
        self.companionPersona = userDefaults.string(forKey: Keys.companionPersona)
            .flatMap(CompanionPersona.init(rawValue:)) ?? .sharpTongue
        if userDefaults.object(forKey: Keys.reflectionReminderEnabled) == nil {
            self.reflectionReminderEnabled = true
        } else {
            self.reflectionReminderEnabled = userDefaults.bool(forKey: Keys.reflectionReminderEnabled)
        }
        let storedThreshold = userDefaults.object(forKey: Keys.reflectionThresholdMinor) as? Int64
            ?? (userDefaults.object(forKey: Keys.reflectionThresholdMinor) as? NSNumber)?.int64Value
            ?? SpendReflectionRepository.defaultLargeExpenseThresholdMinor
        self.reflectionThresholdMinor = max(100, storedThreshold)
        self.lastUsedAccountID = userDefaults.string(forKey: Keys.lastUsedAccountID).flatMap(UUID.init(uuidString:))
        self.isPrivacyMaskEnabled = userDefaults.bool(forKey: Keys.isPrivacyMaskEnabled)
        self.isBiometricLockEnabled = userDefaults.bool(forKey: Keys.isBiometricLockEnabled)
        self.billReminderEnabled = userDefaults.bool(forKey: Keys.billReminderEnabled)
        self.billReminderDaysBefore = Self.readClampedInt(
            from: userDefaults,
            key: Keys.billReminderDaysBefore,
            defaultValue: 3,
            range: 1...7
        )
        if userDefaults.object(forKey: Keys.clipboardDetectionEnabled) == nil {
            self.clipboardDetectionEnabled = true
        } else {
            self.clipboardDetectionEnabled = userDefaults.bool(forKey: Keys.clipboardDetectionEnabled)
        }
        self.hasCompletedOnboarding = userDefaults.bool(forKey: Keys.hasCompletedOnboarding)
        StagedBillImportStore.pruneExpired(olderThanHours: 24, userDefaults: userDefaults)
        self.pendingStagedImportURL = StagedBillImportStore.loadPendingURL(userDefaults: userDefaults)
        self.lastMutationAtMs = storedMutationAtMs
        self.externalBackupCoordinator = ExternalBackupCoordinator(
            userDefaults: userDefaults,
            lastKnownMutationAtMs: storedMutationAtMs
        )

        let db = try DatabaseManager(
            path: databaseURL.path,
            backupsDirectory: backupsDirectoryURL
        )
        let bootstrap = try db.bootstrapDefaultPersonalLedger(localUserID: resolvedUserID)
        self.localUserID = bootstrap.userID
        if bootstrap.userID != resolvedUserID {
            userDefaults.set(bootstrap.userID.uuidString, forKey: Keys.localUserID)
        }

        let ledgerRepo = LedgerRepository(database: db)
        let existingLedgers = try ledgerRepo.listLedgers()
        let storedActiveID = userDefaults.string(forKey: Keys.activeLedgerID).flatMap(UUID.init(uuidString:))
        let initialLedgerID: UUID
        if let storedActiveID, existingLedgers.contains(where: { $0.id == storedActiveID }) {
            initialLedgerID = storedActiveID
        } else {
            initialLedgerID = bootstrap.ledgerID
            userDefaults.set(initialLedgerID.uuidString, forKey: Keys.activeLedgerID)
        }

        let merchantRuleRepo = MerchantRuleRepository(database: db)
        self.activeLedgerID = initialLedgerID
        self.databaseManager = db
        Self.activeDatabaseBox.set(db)
        self.ledgerRepository = ledgerRepo
        self.accountRepository = AccountRepository(database: db)
        self.transactionRepository = TransactionRepository(database: db)
        self.salaryRepository = SalaryRepository(database: db)
        self.budgetRepository = BudgetRepository(database: db)
        self.recurringRuleRepository = RecurringRuleRepository(database: db)
        self.syncEngine = SyncEngine(database: db)
        self.insightsService = InsightsService(database: db)
        self.merchantRuleRepository = merchantRuleRepo
        self.columnMappingTemplateRepository = ColumnMappingTemplateRepository(database: db)
        self.importPipeline = ImportPipeline(database: db)
        self.pendingInboxRepository = PendingInboxRepository(database: db)
        self.workLogRepository = WorkLogRepository(database: db)
        self.lifeHoursService = LifeHoursAndSafeSpendService(database: db)
        self.spendReflectionRepository = SpendReflectionRepository(database: db)
        self.coolingWishlistRepository = CoolingWishlistRepository(database: db)
        self.savingGoalRepository = SavingGoalRepository(database: db)
        self.attachmentRepository = AttachmentRepository(database: db)
        self.exchangeRateRepository = ExchangeRateRepository(database: db)
        self.installmentPlanRepository = InstallmentPlanRepository(database: db)
        self.wealthRepository = WealthRepository(database: db)
        self.coupleSplitRepository = CoupleSplitRepository(database: db)
        self.ownedItemRepository = OwnedItemRepository(database: db)
        self.geoSpendingService = GeoSpendingService(database: db)
        self.specialProjectRepository = SpecialProjectRepository(database: db)
        self.gamificationEngine = GamificationEngine(database: db)
        self.voiceConciergeEngine = VoiceConciergeEngine(database: db)
        self.giftLedgerRepository = GiftLedgerRepository(database: db)
        self.financialHealthEngine = FinancialHealthEngine(database: db)
        self.lifeAdminRepository = LifeAdminRepository(database: db)
        self.safeSQLAnalyticsEngine = SafeSQLAnalyticsEngine(database: db)
        self.cashflowSimulatorService = CashflowSimulatorService(database: db)
        self.companionEngine = CompanionCommentaryEngine()
        self.smartEntryCoordinator = Self.makeSmartEntryCoordinator(
            database: db,
            merchantRuleRepository: merchantRuleRepo,
            ledgerRepository: ledgerRepo,
            secretStore: secretStore,
            userDefaults: userDefaults
        )

        self.externalDataObserver.attach(
            NotificationCenter.default.addObserver(
                forName: .jizhangExternalDataDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.notifyMutation()
                }
            }
        )
        self.stagedImportObserver.attach(
            NotificationCenter.default.addObserver(
                forName: .jiZhangStagedImportReceived,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshPendingStagedImportURL()
                }
            }
        )
    }

    func refreshPendingStagedImportURL() {
        pendingStagedImportURL = StagedBillImportStore.loadPendingURL(userDefaults: userDefaults)
    }

    func consumeStagedImportURL() -> URL? {
        guard let url = pendingStagedImportURL else { return nil }
        pendingStagedImportURL = nil
        StagedBillImportStore.clearPendingURL(matching: url, userDefaults: userDefaults)
        return url
    }

    func consumeOpenWorkLogDate() -> String? {
        guard let date = pendingOpenWorkLogDate else { return nil }
        pendingOpenWorkLogDate = nil
        return date
    }

    func consumeOpenReflections() -> Bool {
        guard pendingOpenReflections else { return false }
        pendingOpenReflections = false
        return true
    }

    func maskedMoney(_ minorUnits: Int64, currencyCode: String, showSign: Bool = false) -> String {
        if isPrivacyMaskEnabled {
            return currencyCode == "CNY" ? "¥****" : "\(currencyCode) ****"
        }
        return Money.format(minorUnits, currencyCode: currencyCode, showSign: showSign)
    }

    func saveBYOKAPIKey(_ key: String) throws {
        try secretStore.saveAPIKey(key)
    }

    func hasBYOKAPIKey() -> Bool {
        (try? secretStore.loadAPIKey()) != nil
    }

    func clearBYOKAPIKey() throws {
        try secretStore.deleteAPIKey()
    }

    nonisolated static func recordExternalMutation(
        atMs timestampMs: Int64 = Int64((Date().timeIntervalSince1970 * 1000).rounded()),
        userDefaults: UserDefaults = .standard
    ) {
        let stored = userDefaults.object(forKey: Keys.lastMutationAtMs) as? Int64
            ?? (userDefaults.object(forKey: Keys.lastMutationAtMs) as? NSNumber)?.int64Value
            ?? 0
        userDefaults.set(max(stored, timestampMs), forKey: Keys.lastMutationAtMs)
    }

    func notifyMutation(triggerAutoSync: Bool = true) {
        refreshToken &+= 1
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        lastMutationAtMs = max(nowMs, lastMutationAtMs)
        if triggerAutoSync {
            scheduleAutoCloudSyncIfEnabled()
        }
    }

    func scheduleAutoCloudSyncIfEnabled() {
        guard cloudSyncConfiguration.isEnabled,
              !cloudSyncConfiguration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !cloudSyncConfiguration.roomCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        autoSyncDebounceTask?.cancel()
        let ledgerID = activeLedgerID
        let adapter = makeHTTPSyncAdapter()
        let engine = syncEngine
        autoSyncDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            if let summary = try? await engine.sync(ledgerID: ledgerID, adapter: adapter),
               summary.appliedCount > 0 {
                await MainActor.run {
                    self?.notifyMutation(triggerAutoSync: false)
                }
            }
        }
    }

    func retryOpenDatabase() throws {
        do {
            try reloadDatabase(preferredLedgerID: activeLedgerID)
            isDatabaseUnavailable = false
            refreshToken &+= 1
        } catch {
            isDatabaseUnavailable = true
            Self.activeDatabaseBox.set(nil)
            throw error
        }
    }

    @discardableResult
    func restoreDatabase(from bundleURL: URL) throws -> BackupManifest {
        guard !externalBackupCoordinator.isBackingUp else {
            throw ExternalBackupError.backupInProgress
        }

        let didStartAccessing = bundleURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                bundleURL.stopAccessingSecurityScopedResource()
            }
        }

        // Pre-verify before closing the live SQLite handle so corrupt backups fail fast without disruption.
        _ = try BackupService.verifyBackup(at: bundleURL)

        let previousLedgerID = activeLedgerID
        if !isDatabaseUnavailable {
            Self.activeDatabaseBox.set(nil)
            try databaseManager.writer.close()
        }

        do {
            let manifest = try BackupService.restoreBackup(
                from: bundleURL,
                to: databaseURL,
                backupsDirectory: backupsDirectoryURL
            )
            try reloadDatabase(preferredLedgerID: previousLedgerID)
            isDatabaseUnavailable = false
            refreshToken &+= 1
            return manifest
        } catch {
            do {
                try reloadDatabase(preferredLedgerID: previousLedgerID)
                isDatabaseUnavailable = false
            } catch {
                isDatabaseUnavailable = true
            }
            throw error
        }
    }

    private func reloadDatabase(preferredLedgerID: UUID) throws {
        let newDB = try DatabaseManager(
            path: databaseURL.path,
            backupsDirectory: backupsDirectoryURL
        )
        let bootstrap = try newDB.bootstrapDefaultPersonalLedger(localUserID: localUserID)
        let newLedgerRepo = LedgerRepository(database: newDB)
        let ledgers = try newLedgerRepo.listLedgers()

        let newMerchantRuleRepo = MerchantRuleRepository(database: newDB)
        databaseManager = newDB
        Self.activeDatabaseBox.set(newDB)
        ledgerRepository = newLedgerRepo
        accountRepository = AccountRepository(database: newDB)
        transactionRepository = TransactionRepository(database: newDB)
        salaryRepository = SalaryRepository(database: newDB)
        budgetRepository = BudgetRepository(database: newDB)
        recurringRuleRepository = RecurringRuleRepository(database: newDB)
        syncEngine = SyncEngine(database: newDB)
        insightsService = InsightsService(database: newDB)
        merchantRuleRepository = newMerchantRuleRepo
        columnMappingTemplateRepository = ColumnMappingTemplateRepository(database: newDB)
        importPipeline = ImportPipeline(database: newDB)
        pendingInboxRepository = PendingInboxRepository(database: newDB)
        workLogRepository = WorkLogRepository(database: newDB)
        lifeHoursService = LifeHoursAndSafeSpendService(database: newDB)
        spendReflectionRepository = SpendReflectionRepository(database: newDB)
        coolingWishlistRepository = CoolingWishlistRepository(database: newDB)
        savingGoalRepository = SavingGoalRepository(database: newDB)
        attachmentRepository = AttachmentRepository(database: newDB)
        exchangeRateRepository = ExchangeRateRepository(database: newDB)
        installmentPlanRepository = InstallmentPlanRepository(database: newDB)
        wealthRepository = WealthRepository(database: newDB)
        coupleSplitRepository = CoupleSplitRepository(database: newDB)
        ownedItemRepository = OwnedItemRepository(database: newDB)
        geoSpendingService = GeoSpendingService(database: newDB)
        specialProjectRepository = SpecialProjectRepository(database: newDB)
        gamificationEngine = GamificationEngine(database: newDB)
        voiceConciergeEngine = VoiceConciergeEngine(database: newDB)
        giftLedgerRepository = GiftLedgerRepository(database: newDB)
        financialHealthEngine = FinancialHealthEngine(database: newDB)
        lifeAdminRepository = LifeAdminRepository(database: newDB)
        safeSQLAnalyticsEngine = SafeSQLAnalyticsEngine(database: newDB)
        cashflowSimulatorService = CashflowSimulatorService(database: newDB)
        companionEngine = CompanionCommentaryEngine()
        smartEntryCoordinator = Self.makeSmartEntryCoordinator(
            database: newDB,
            merchantRuleRepository: newMerchantRuleRepo,
            ledgerRepository: newLedgerRepo,
            secretStore: secretStore,
            userDefaults: userDefaults
        )

        localUserID = bootstrap.userID
        userDefaults.set(bootstrap.userID.uuidString, forKey: Keys.localUserID)

        if ledgers.contains(where: { $0.id == preferredLedgerID }) {
            activeLedgerID = preferredLedgerID
        } else {
            activeLedgerID = bootstrap.ledgerID
        }
    }

    nonisolated private static func readUseOnDeviceAI(from userDefaults: UserDefaults) -> Bool {
        userDefaults.bool(forKey: Keys.useOnDeviceAI)
    }

    nonisolated private static func readBYOKConfiguration(from userDefaults: UserDefaults) -> BYOKConfiguration {
        guard let data = userDefaults.data(forKey: Keys.byokConfiguration),
              let decoded = try? JSONDecoder().decode(BYOKConfiguration.self, from: data) else {
            return .defaultValue
        }
        return decoded
    }

    nonisolated private static func readCloudSyncConfiguration(from userDefaults: UserDefaults) -> CloudSyncConfiguration {
        guard let data = userDefaults.data(forKey: Keys.cloudSyncConfiguration),
              let decoded = try? JSONDecoder().decode(CloudSyncConfiguration.self, from: data) else {
            return CloudSyncConfiguration(deviceID: UUID().uuidString)
        }
        return decoded
    }

    func saveSyncAuthToken(_ token: String) throws {
        try syncSecretStore.saveAPIKey(token)
    }

    func hasSyncAuthToken() -> Bool {
        guard let existing = try? syncSecretStore.loadAPIKey() else { return false }
        return !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func clearSyncAuthToken() throws {
        try syncSecretStore.deleteAPIKey()
    }

    func saveSyncE2EEPassphrase(_ passphrase: String) throws {
        try syncE2EESecretStore.saveAPIKey(passphrase)
    }

    func hasSyncE2EEPassphrase() -> Bool {
        guard let existing = try? syncE2EESecretStore.loadAPIKey() else { return false }
        return !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func clearSyncE2EEPassphrase() throws {
        try syncE2EESecretStore.deleteAPIKey()
    }

    func makeHTTPSyncAdapter(configuration override: CloudSyncConfiguration? = nil) -> HTTPSyncAdapter {
        HTTPSyncAdapter(
            configuration: override ?? cloudSyncConfiguration,
            secretStore: syncSecretStore,
            e2eeSecretStore: syncE2EESecretStore,
            httpTransport: URLSessionHTTPTransport()
        )
    }

    func makeBYOKVisionReceiptParser() -> BYOKVisionReceiptParser {
        BYOKVisionReceiptParser(
            configuration: byokConfiguration,
            secretStore: secretStore,
            httpTransport: URLSessionHTTPTransport()
        )
    }

    nonisolated private static func readClampedInt(
        from userDefaults: UserDefaults,
        key: String,
        defaultValue: Int,
        range: ClosedRange<Int>
    ) -> Int {
        guard let raw = userDefaults.object(forKey: key) as? NSNumber else {
            return defaultValue
        }
        return min(max(raw.intValue, range.lowerBound), range.upperBound)
    }

    nonisolated private static func readWorkReminderWeekdays(from userDefaults: UserDefaults) -> Set<Int> {
        guard let stored = userDefaults.array(forKey: Keys.workReminderWeekdays) as? [Int] else {
            return [2, 3, 4, 5, 6]
        }
        return Set(stored.filter { (1...7).contains($0) })
    }

    nonisolated private static func makeSmartEntryCoordinator(
        database: DatabaseManager,
        merchantRuleRepository: MerchantRuleRepository,
        ledgerRepository: LedgerRepository,
        secretStore: any SecretStore,
        userDefaults: UserDefaults
    ) -> SmartEntryCoordinator {
        // UserDefaults is thread-safe for key reads/writes per Foundation docs.
        let defaultsBox = SendableUserDefaults(storage: userDefaults)
        return SmartEntryCoordinator(
            database: database,
            merchantRuleRepository: merchantRuleRepository,
            ledgerRepository: ledgerRepository,
            secretStore: secretStore,
            httpTransport: URLSessionHTTPTransport(),
            useOnDeviceAI: {
                Self.readUseOnDeviceAI(from: defaultsBox.storage)
            },
            byokConfig: {
                Self.readBYOKConfiguration(from: defaultsBox.storage)
            }
        )
    }
}

private final class ActiveDatabaseBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var database: DatabaseManager?

    func get() -> DatabaseManager? {
        lock.withLock { database }
    }

    func set(_ newValue: DatabaseManager?) {
        lock.withLock { database = newValue }
    }
}

private struct SendableUserDefaults: @unchecked Sendable {
    let storage: UserDefaults
}

private final class ExternalDataObserver: @unchecked Sendable {
    private let lock = NSLock()
    private var token: (any NSObjectProtocol)?

    func attach(_ newToken: any NSObjectProtocol) {
        let previous = lock.withLock {
            let old = token
            token = newToken
            return old
        }
        if let previous {
            NotificationCenter.default.removeObserver(previous)
        }
    }

    deinit {
        let existing = lock.withLock { token }
        if let existing {
            NotificationCenter.default.removeObserver(existing)
        }
    }
}
