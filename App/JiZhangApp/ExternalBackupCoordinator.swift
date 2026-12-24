import Foundation
import LedgerCore
import Observation
import UIKit

enum ExternalBackupError: LocalizedError, Sendable {
    case noBoundFolder
    case invalidFolder
    case backupInProgress
    case bookmarkAccessFailed(String)

    var errorDescription: String? {
        switch self {
        case .noBoundFolder:
            "尚未绑定外部备份文件夹。"
        case .invalidFolder:
            "所选位置不是有效文件夹，请重新选择。"
        case .backupInProgress:
            "正在执行备份，请稍候再试。"
        case .bookmarkAccessFailed(let message):
            "无法访问备份文件夹（可能需要重新绑定）：\(message)"
        }
    }
}

@Observable
@MainActor
final class ExternalBackupCoordinator {
    nonisolated static let maxRetainedSnapshots = 10
    static let resignReminderThresholdDays = 6

    private enum Keys {
        static let folderBookmark = "jizhang.backup.folderBookmark"
        static let folderName = "jizhang.backup.folderName"
        static let lastBackupAtMs = "jizhang.backup.lastBackupAtMs"
    }

    private struct BackupExecutionResult: Sendable {
        let bundleURL: URL?
        let backupTimestampMs: Int64?
        let refreshedBookmark: Data?
        let isStale: Bool
        let errorMessage: String?
    }

    private static let msPerDay: Int64 = 86_400_000

    private let userDefaults: UserDefaults

    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private(set) var hasBoundFolder: Bool
    private(set) var boundFolderName: String?
    private(set) var isBookmarkStale: Bool = false
    private(set) var lastBackupAtMs: Int64?
    private(set) var lastBackupError: String?
    private(set) var isBackingUp: Bool = false
    private(set) var lastKnownMutationAtMs: Int64

    var daysSinceLastBackup: Int? {
        guard let lastBackupAtMs else { return nil }
        let nowMs = Self.currentTimestampMs()
        return Int(max(0, nowMs - lastBackupAtMs) / Self.msPerDay)
    }

    var needsResignBackupReminder: Bool {
        if let days = daysSinceLastBackup {
            return days >= Self.resignReminderThresholdDays
        }
        return lastKnownMutationAtMs > 0
    }

    init(userDefaults: UserDefaults = .standard, lastKnownMutationAtMs: Int64 = 0) {
        self.userDefaults = userDefaults
        self.hasBoundFolder = userDefaults.data(forKey: Keys.folderBookmark) != nil
        self.boundFolderName = userDefaults.string(forKey: Keys.folderName)
        let storedLastBackup = userDefaults.object(forKey: Keys.lastBackupAtMs) as? Int64
            ?? (userDefaults.object(forKey: Keys.lastBackupAtMs) as? NSNumber)?.int64Value
        self.lastBackupAtMs = storedLastBackup
        self.lastKnownMutationAtMs = lastKnownMutationAtMs
    }

    func recordMutation(atMs timestampMs: Int64) {
        lastKnownMutationAtMs = max(lastKnownMutationAtMs, timestampMs)
    }

    func bindFolder(url: URL) throws {
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        if let isDirectory = try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory,
           !isDirectory {
            throw ExternalBackupError.invalidFolder
        }

        // On iOS, bookmarkData(options: []) creates a security-scoped bookmark when the URL is scoped.
        let bookmark = try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let displayName = url.lastPathComponent.isEmpty ? "外部文件夹" : url.lastPathComponent

        userDefaults.set(bookmark, forKey: Keys.folderBookmark)
        userDefaults.set(displayName, forKey: Keys.folderName)

        hasBoundFolder = true
        boundFolderName = displayName
        isBookmarkStale = false
        lastBackupError = nil
    }

    func clearBoundFolder() {
        userDefaults.removeObject(forKey: Keys.folderBookmark)
        userDefaults.removeObject(forKey: Keys.folderName)

        hasBoundFolder = false
        boundFolderName = nil
        isBookmarkStale = false
        lastBackupError = nil
    }

    func performBackupIfNeeded(db: DatabaseManager, lastMutationAtMs: Int64) {
        recordMutation(atMs: lastMutationAtMs)
        guard !isBackingUp,
              let bookmarkData = userDefaults.data(forKey: Keys.folderBookmark),
              lastMutationAtMs > 0,
              lastMutationAtMs > (lastBackupAtMs ?? 0) else {
            return
        }

        isBackingUp = true
        lastBackupError = nil

        endBackgroundTaskIfNeeded()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(
            withName: "com.local.jizhang.externalBackup"
        ) { [weak self] in
            self?.endBackgroundTaskIfNeeded()
        }

        Task.detached(priority: .utility) { [weak self] in
            let result = Self.executeCoordinatedBackup(
                bookmarkData: bookmarkData,
                db: db,
                keepNewest: Self.maxRetainedSnapshots
            )
            await MainActor.run {
                if let self {
                    self.apply(result)
                    self.isBackingUp = false
                    self.endBackgroundTaskIfNeeded()
                }
            }
        }
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    @discardableResult
    func performBackupNow(db: DatabaseManager) throws -> URL {
        guard !isBackingUp else {
            throw ExternalBackupError.backupInProgress
        }
        guard let bookmarkData = userDefaults.data(forKey: Keys.folderBookmark) else {
            lastBackupError = ExternalBackupError.noBoundFolder.localizedDescription
            throw ExternalBackupError.noBoundFolder
        }

        isBackingUp = true
        defer { isBackingUp = false }

        let result = Self.executeCoordinatedBackup(
            bookmarkData: bookmarkData,
            db: db,
            keepNewest: Self.maxRetainedSnapshots
        )
        apply(result)

        if let errorMessage = result.errorMessage {
            throw ExternalBackupError.bookmarkAccessFailed(errorMessage)
        }
        guard let bundleURL = result.bundleURL else {
            throw ExternalBackupError.bookmarkAccessFailed("备份包未生成。")
        }
        return bundleURL
    }

    private func apply(_ result: BackupExecutionResult) {
        if let refreshedBookmark = result.refreshedBookmark {
            userDefaults.set(refreshedBookmark, forKey: Keys.folderBookmark)
        }
        if let backupTimestampMs = result.backupTimestampMs {
            lastBackupAtMs = backupTimestampMs
            userDefaults.set(backupTimestampMs, forKey: Keys.lastBackupAtMs)
        }
        isBookmarkStale = result.isStale
        lastBackupError = result.errorMessage
    }

    nonisolated private static func executeCoordinatedBackup(
        bookmarkData: Data,
        db: DatabaseManager,
        keepNewest: Int
    ) -> BackupExecutionResult {
        var isStale = false
        let folderURL: URL
        do {
            folderURL = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            return BackupExecutionResult(
                bundleURL: nil,
                backupTimestampMs: nil,
                refreshedBookmark: nil,
                isStale: true,
                errorMessage: error.localizedDescription
            )
        }

        let didStartAccessing = folderURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }

        var refreshedBookmark: Data?
        var remainingStale = isStale
        if isStale {
            if let renewed = try? folderURL.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                refreshedBookmark = renewed
                remainingStale = false
            }
        }

        let snapshotStartedAtMs = currentTimestampMs()
        var coordinationError: NSError?
        var createdBundleURL: URL?
        var snapshotSucceeded = false
        var actionError: Error?

        NSFileCoordinator().coordinate(
            writingItemAt: folderURL,
            options: .forMerging,
            error: &coordinationError
        ) { coordinatedURL in
            do {
                let bundleURL = try BackupService.createSnapshot(
                    db: db,
                    destinationFolder: coordinatedURL
                )
                createdBundleURL = bundleURL
                snapshotSucceeded = true
                try BackupService.rotateSnapshots(in: coordinatedURL, keepNewest: keepNewest)
            } catch {
                actionError = error
            }
        }

        if let error = coordinationError ?? actionError {
            // Preserve access-failure signal so the UI prompts re-binding if permission was revoked.
            let nsError = error as NSError
            let accessRevoked = nsError.domain == NSCocoaErrorDomain && (
                nsError.code == NSFileReadNoPermissionError ||
                nsError.code == NSFileWriteNoPermissionError ||
                nsError.code == NSFileNoSuchFileError ||
                nsError.code == NSFileReadNoSuchFileError
            )
            return BackupExecutionResult(
                bundleURL: createdBundleURL,
                backupTimestampMs: snapshotSucceeded ? snapshotStartedAtMs : nil,
                refreshedBookmark: refreshedBookmark,
                isStale: remainingStale || accessRevoked,
                errorMessage: error.localizedDescription
            )
        }

        return BackupExecutionResult(
            bundleURL: createdBundleURL,
            backupTimestampMs: snapshotSucceeded ? snapshotStartedAtMs : nil,
            refreshedBookmark: refreshedBookmark,
            isStale: remainingStale,
            errorMessage: nil
        )
    }

    nonisolated private static func currentTimestampMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }
}
