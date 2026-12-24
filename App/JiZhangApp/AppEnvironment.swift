import Foundation
import LedgerCore
import Observation

@Observable
@MainActor
final class AppEnvironment {
    private enum Keys {
        static let localUserID = "jizhang.app.localUserID"
        static let activeLedgerID = "jizhang.app.activeLedgerID"
        static let launchToQuickEntry = "jizhang.app.launchToQuickEntry"
        static let lastMutationAtMs = "jizhang.app.lastMutationAtMs"
        static let themeAccent = "jizhang.app.themeAccent"
        static let appearanceMode = "jizhang.app.appearanceMode"
    }

    private let userDefaults: UserDefaults

    let databaseURL: URL
    let backupsDirectoryURL: URL
    let externalBackupCoordinator: ExternalBackupCoordinator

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
    private(set) var insightsService: InsightsService

    init(userDefaults: UserDefaults = .standard) throws {
        self.userDefaults = userDefaults

        let appSupportURL = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dataRootURL = appSupportURL.appendingPathComponent("JiZhang", isDirectory: true)
        self.databaseURL = dataRootURL.appendingPathComponent("ledger.sqlite")
        self.backupsDirectoryURL = dataRootURL.appendingPathComponent("Backups", isDirectory: true)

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

        self.activeLedgerID = initialLedgerID
        self.databaseManager = db
        self.ledgerRepository = ledgerRepo
        self.accountRepository = AccountRepository(database: db)
        self.transactionRepository = TransactionRepository(database: db)
        self.salaryRepository = SalaryRepository(database: db)
        self.budgetRepository = BudgetRepository(database: db)
        self.insightsService = InsightsService(database: db)
    }

    func notifyMutation() {
        refreshToken &+= 1
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        lastMutationAtMs = max(nowMs, lastMutationAtMs)
    }

    func retryOpenDatabase() throws {
        do {
            try reloadDatabase(preferredLedgerID: activeLedgerID)
            isDatabaseUnavailable = false
            refreshToken &+= 1
        } catch {
            isDatabaseUnavailable = true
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

        databaseManager = newDB
        ledgerRepository = newLedgerRepo
        accountRepository = AccountRepository(database: newDB)
        transactionRepository = TransactionRepository(database: newDB)
        salaryRepository = SalaryRepository(database: newDB)
        budgetRepository = BudgetRepository(database: newDB)
        insightsService = InsightsService(database: newDB)

        localUserID = bootstrap.userID
        userDefaults.set(bootstrap.userID.uuidString, forKey: Keys.localUserID)

        if ledgers.contains(where: { $0.id == preferredLedgerID }) {
            activeLedgerID = preferredLedgerID
        } else {
            activeLedgerID = bootstrap.ledgerID
        }
    }
}
