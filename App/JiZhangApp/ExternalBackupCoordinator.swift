import Foundation
import LedgerCore
import Observation
import UIKit

enum ExternalBackupError: LocalizedError, Sendable {
    case noBoundFolder
    case invalidFolder
    case backupInProgress
    case bookmarkAccessFailed(String)
    case backupFailed(String)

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
        case .backupFailed(let message):
            "备份失败：\(message)"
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
        static let currentFolderNeedsBackup = "jizhang.backup.currentFolderNeedsBackup"
    }

    private struct BackupExecutionResult: Sendable {
        let bundleURL: URL?
        let backupTimestampMs: Int64?
        let refreshedBookmark: Data?
        let isStale: Bool
        let accessRevoked: Bool
        let isWarning: Bool
        let errorMessage: String?
    }

    private static let msPerDay: Int64 = 86_400_000

    private let userDefaults: UserDefaults

    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var bindingGeneration: Int = 0
    private var activeBackupID: UUID?

    private(set) var hasBoundFolder: Bool
    private(set) var boundFolderName: String?
    private(set) var currentFolderNeedsBackup: Bool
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
        let bound = userDefaults.data(forKey: Keys.folderBookmark) != nil
        self.hasBoundFolder = bound
        self.boundFolderName = userDefaults.string(forKey: Keys.folderName)
        self.currentFolderNeedsBackup = bound
            ? userDefaults.bool(forKey: Keys.currentFolderNeedsBackup)
            : false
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
        userDefaults.set(true, forKey: Keys.currentFolderNeedsBackup)

        bindingGeneration &+= 1
        hasBoundFolder = true
        boundFolderName = displayName
        currentFolderNeedsBackup = true
        isBookmarkStale = false
        lastBackupError = nil
    }

    func clearBoundFolder() {
        userDefaults.removeObject(forKey: Keys.folderBookmark)
        userDefaults.removeObject(forKey: Keys.folderName)
        userDefaults.removeObject(forKey: Keys.lastBackupAtMs)
        userDefaults.set(false, forKey: Keys.currentFolderNeedsBackup)

        bindingGeneration &+= 1
        hasBoundFolder = false
        boundFolderName = nil
        currentFolderNeedsBackup = false
        lastBackupAtMs = nil
        isBookmarkStale = false
        lastBackupError = nil
    }

    func performBackupIfNeeded(db: DatabaseManager, lastMutationAtMs: Int64) {
        recordMutation(atMs: lastMutationAtMs)
        let needsBackup = currentFolderNeedsBackup ||
            (lastMutationAtMs > 0 && lastMutationAtMs > (lastBackupAtMs ?? 0))
        guard !isBackingUp,
              let bookmarkData = userDefaults.data(forKey: Keys.folderBookmark),
              needsBackup else {
            return
        }

        let generation = bindingGeneration
        let taskID = UUID()
        activeBackupID = taskID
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
                guard let self else { return }
                if generation == self.bindingGeneration {
                    self.apply(result, expectedGeneration: generation)
                }
                if self.activeBackupID == taskID {
                    self.activeBackupID = nil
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

        let generation = bindingGeneration
        isBackingUp = true
        defer { isBackingUp = false }

        let result = Self.executeCoordinatedBackup(
            bookmarkData: bookmarkData,
            db: db,
            keepNewest: Self.maxRetainedSnapshots
        )
        apply(result, expectedGeneration: generation)

        if !result.isWarning, let errorMessage = result.errorMessage {
            if result.accessRevoked {
                throw ExternalBackupError.bookmarkAccessFailed(errorMessage)
            }
            throw ExternalBackupError.backupFailed(errorMessage)
        }
        guard let bundleURL = result.bundleURL else {
            throw ExternalBackupError.backupFailed("备份包未生成。")
        }
        return bundleURL
    }

    private func apply(_ result: BackupExecutionResult, expectedGeneration: Int) {
        guard expectedGeneration == bindingGeneration else { return }
        if let refreshedBookmark = result.refreshedBookmark {
            userDefaults.set(refreshedBookmark, forKey: Keys.folderBookmark)
        }
        if let backupTimestampMs = result.backupTimestampMs {
            lastBackupAtMs = backupTimestampMs
            userDefaults.set(backupTimestampMs, forKey: Keys.lastBackupAtMs)
            currentFolderNeedsBackup = false
            userDefaults.set(false, forKey: Keys.currentFolderNeedsBackup)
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
                accessRevoked: true,
                isWarning: false,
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
        var accessRevoked = false
        var actionErrorMessage: String?
        var rotationErrorMessage: String?

        NSFileCoordinator().coordinate(
            writingItemAt: folderURL,
            options: .forMerging,
            error: &coordinationError
        ) { coordinatedURL in
            let fm = FileManager.default
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: coordinatedURL.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                accessRevoked = true
                actionErrorMessage = "备份文件夹不存在或已被移动。"
                return
            }

            // Probe actual create/rename permission before BackupService wraps I/O errors as BackupError.ioFailure.
            let probeURL = coordinatedURL.appendingPathComponent(".jizhang-write-probe-\(UUID().uuidString)")
            do {
                try Data().write(to: probeURL, options: .atomic)
                try? fm.removeItem(at: probeURL)
            } catch {
                accessRevoked = isAccessOrMissingError(error as NSError)
                actionErrorMessage = error.localizedDescription
                return
            }

            do {
                let bundleURL = try BackupService.createSnapshot(
                    db: db,
                    destinationFolder: coordinatedURL
                )
                createdBundleURL = bundleURL
                snapshotSucceeded = true
            } catch {
                actionErrorMessage = error.localizedDescription
                return
            }

            do {
                try BackupService.rotateSnapshots(in: coordinatedURL, keepNewest: keepNewest)
            } catch {
                rotationErrorMessage = error.localizedDescription
            }
        }

        if let coordinationError, isAccessOrMissingError(coordinationError) {
            accessRevoked = true
        }

        if snapshotSucceeded {
            let warningMessage = rotationErrorMessage.map { "备份已完成，但清理旧备份失败：\($0)" }
                ?? coordinationError.map { "备份已完成，但目录协调提示异常：\($0.localizedDescription)" }
            return BackupExecutionResult(
                bundleURL: createdBundleURL,
                backupTimestampMs: snapshotStartedAtMs,
                refreshedBookmark: refreshedBookmark,
                isStale: remainingStale || accessRevoked,
                accessRevoked: accessRevoked,
                isWarning: warningMessage != nil,
                errorMessage: warningMessage
            )
        }

        if let errorMessage = coordinationError?.localizedDescription ?? actionErrorMessage {
            return BackupExecutionResult(
                bundleURL: nil,
                backupTimestampMs: nil,
                refreshedBookmark: refreshedBookmark,
                isStale: remainingStale || accessRevoked,
                accessRevoked: accessRevoked,
                isWarning: false,
                errorMessage: errorMessage
            )
        }

        return BackupExecutionResult(
            bundleURL: nil,
            backupTimestampMs: nil,
            refreshedBookmark: refreshedBookmark,
            isStale: remainingStale,
            accessRevoked: false,
            isWarning: false,
            errorMessage: nil
        )
    }

    nonisolated private static func isAccessOrMissingError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain {
            if error.code == NSFileReadNoPermissionError ||
                error.code == NSFileWriteNoPermissionError ||
                error.code == NSFileNoSuchFileError ||
                error.code == NSFileReadNoSuchFileError ||
                error.code == NSFileWriteVolumeReadOnlyError {
                return true
            }
        } else if error.domain == NSPOSIXErrorDomain {
            if error.code == Int(EACCES) ||
                error.code == Int(EPERM) ||
                error.code == Int(ENOENT) ||
                error.code == Int(EROFS) {
                return true
            }
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isAccessOrMissingError(underlying)
        }
        return false
    }

    nonisolated private static func currentTimestampMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }
}
