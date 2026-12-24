import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let jizhangBackup = UTType(exportedAs: "com.local.jizhang.backup", conformingTo: .package)
}

struct BackupCenterView: View {
    @Environment(AppEnvironment.self) private var environment

    @State private var showFolderImporter = false
    @State private var showRestoreImporter = false
    @State private var showUnbindConfirmation = false

    @State private var showBackupExporter = false
    @State private var backupExportDoc: BackupPackageDocument?
    @State private var backupExportTempDir: URL?
    @State private var backupExportName: String = "jizhang-backup"

    @State private var showDataExporter = false
    @State private var dataExportDoc: ExportDataDocument?
    @State private var dataExportType: UTType = .commaSeparatedText
    @State private var dataExportName: String = "jizhang-export"

    @State private var pendingRestorePreview: PendingRestorePreview?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var coordinator: ExternalBackupCoordinator {
        environment.externalBackupCoordinator
    }

    var body: some View {
        List {
            if coordinator.isBookmarkStale {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("备份目录授权已过期或不可写")
                                .font(.subheadline.weight(.semibold))
                            Text("请重新绑定「文件」App 中的外部文件夹（如 iCloud Drive 或本地目录），以确保自动备份正常工作。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }

            if coordinator.needsResignBackupReminder {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            if let days = coordinator.daysSinceLastBackup {
                                Text("已超过 \(days) 天未备份（注意免费签名 7 天续签）")
                                    .font(.subheadline.weight(.semibold))
                            } else {
                                Text("已有记账数据但尚未备份（注意免费签名 7 天续签）")
                                    .font(.subheadline.weight(.semibold))
                            }
                            Text("建议立即备份到外部文件夹或手动导出 .jizhangbackup 备份包。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "clock.badge.exclamationmark.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }

            if let statusMessage {
                Section {
                    Label(statusMessage, systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.green)
                }
            }

            if let errorMessage = errorMessage ?? coordinator.lastBackupError {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section {
                LabeledContent("绑定目录") {
                    Text(coordinator.hasBoundFolder ? (coordinator.boundFolderName ?? "已绑定外部目录") : "尚未绑定")
                        .foregroundStyle(coordinator.hasBoundFolder ? .primary : .secondary)
                }

                LabeledContent("上次备份时间") {
                    if let lastMs = coordinator.lastBackupAtMs {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(Self.formatDateTime(lastMs))
                                .monospacedDigit()
                            if let days = coordinator.daysSinceLastBackup {
                                Text(days == 0 ? "今天已备份" : "\(days) 天前")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("尚未备份")
                            .foregroundStyle(.orange)
                    }
                }

                Button {
                    showFolderImporter = true
                } label: {
                    Label(
                        coordinator.hasBoundFolder ? "重新绑定外部文件夹" : "绑定外部文件夹",
                        systemImage: "folder.badge.plus"
                    )
                }

                if coordinator.hasBoundFolder {
                    Button {
                        performBackupNow()
                    } label: {
                        HStack {
                            Label(
                                coordinator.isBackingUp ? "正在备份…" : "立即备份到绑定目录",
                                systemImage: "arrow.triangle.2.circlepath.circle.fill"
                            )
                            if coordinator.isBackingUp {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(coordinator.isBackingUp)

                    Button(role: .destructive) {
                        showUnbindConfirmation = true
                    } label: {
                        Label("解除绑定", systemImage: "link.badge.minus")
                    }
                }
            } header: {
                Text("自动备份目录（Files）")
            } footer: {
                Text("应用切入后台且存在新数据时，会自动向绑定目录写入经过 SHA-256 校验的 .jizhangbackup 完整快照，并最多保留最近 10 份。")
            }

            Section {
                Button {
                    prepareBackupExport()
                } label: {
                    Label("一键导出备份包（.jizhangbackup）", systemImage: "shippingbox.fill")
                }

                Button {
                    prepareDataExport(format: .csv)
                } label: {
                    Label("全量 CSV 导出（免费永久开放）", systemImage: "tablecells")
                }

                Button {
                    prepareDataExport(format: .json)
                } label: {
                    Label("全量 JSON 导出（免费永久开放）", systemImage: "curlybraces")
                }
            } header: {
                Text("手动导出（零锁定）")
            } footer: {
                Text("CSV 与 JSON 导出当前活动账本全部有效记录，含完整拆单、退款冲减与报销字段。")
            }

            Section {
                Button {
                    showRestoreImporter = true
                } label: {
                    Label("从 .jizhangbackup 恢复数据", systemImage: "arrow.uturn.backward.circle.fill")
                }
                .disabled(coordinator.isBackingUp)
            } header: {
                Text("恢复数据")
            } footer: {
                Text("恢复前将先执行 SHA-256 校验与 SQLite 完整性检查，并展示备份预览信息供您确认；覆盖前会自动留存一份本地安全备份。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showFolderImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            handleFolderSelection(result)
        }
        .fileImporter(
            isPresented: $showRestoreImporter,
            allowedContentTypes: [.jizhangBackup, .package, .folder],
            allowsMultipleSelection: false
        ) { result in
            handleRestoreSelection(result)
        }
        .fileExporter(
            isPresented: $showBackupExporter,
            document: backupExportDoc,
            contentType: .jizhangBackup,
            defaultFilename: backupExportName
        ) { result in
            cleanupBackupExportTemp()
            switch result {
            case .success:
                statusMessage = "备份包导出完成"
                errorMessage = nil
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    errorMessage = friendlyAppError(error)
                }
            }
        }
        .fileExporter(
            isPresented: $showDataExporter,
            document: dataExportDoc,
            contentType: dataExportType,
            defaultFilename: dataExportName
        ) { result in
            switch result {
            case .success:
                statusMessage = "文件导出完成"
                errorMessage = nil
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    errorMessage = friendlyAppError(error)
                }
            }
        }
        .alert("解除绑定", isPresented: $showUnbindConfirmation) {
            Button("取消", role: .cancel) {}
            Button("确认解除", role: .destructive) {
                coordinator.clearBoundFolder()
                statusMessage = "已解除外部备份目录绑定"
                errorMessage = nil
            }
        } message: {
            Text("解除绑定不会删除文件夹内已有的备份包，但应用将不再自动备份。")
        }
        .alert(
            "确认恢复备份",
            isPresented: Binding(
                get: { pendingRestorePreview != nil },
                set: { if !$0 { cancelRestorePreview() } }
            ),
            presenting: pendingRestorePreview
        ) { preview in
            Button("取消", role: .cancel) {
                cancelRestorePreview()
            }
            Button("确认覆盖恢复", role: .destructive) {
                confirmRestore(preview)
            }
        } message: { preview in
            Text(
                "校验通过，确定用以下备份覆盖当前数据库？\n备份时间：\(Self.formatDateTime(preview.manifest.createdAtMs))\n账本数：\(preview.manifest.ledgerCount)\n流水数：\(preview.manifest.transactionCount)\n数据结构版本：\(preview.manifest.appSchemaVersion)"
            )
        }
    }

    private func handleFolderSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                try coordinator.bindFolder(url: url)
                statusMessage = "已绑定外部备份目录：\(coordinator.boundFolderName ?? url.lastPathComponent)"
                errorMessage = nil
            } catch {
                errorMessage = friendlyAppError(error)
            }
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError {
                errorMessage = friendlyAppError(error)
            }
        }
    }

    private func performBackupNow() {
        do {
            let bundleURL = try coordinator.performBackupNow(db: environment.databaseManager)
            statusMessage = "备份成功：\(bundleURL.lastPathComponent)"
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func prepareBackupExport() {
        cleanupBackupExportTemp()
        do {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("jizhang-export-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let bundleURL = try BackupService.createSnapshot(
                db: environment.databaseManager,
                destinationFolder: tempDir
            )
            backupExportTempDir = tempDir
            backupExportName = bundleURL.deletingPathExtension().lastPathComponent
            backupExportDoc = try BackupPackageDocument(bundleURL: bundleURL)
            showBackupExporter = true
            errorMessage = nil
        } catch {
            cleanupBackupExportTemp()
            errorMessage = friendlyAppError(error)
        }
    }

    private func cleanupBackupExportTemp() {
        if let tempDir = backupExportTempDir {
            try? FileManager.default.removeItem(at: tempDir)
            backupExportTempDir = nil
        }
        backupExportDoc = nil
    }

    private enum PlainExportFormat {
        case csv
        case json
    }

    private func prepareDataExport(format: PlainExportFormat) {
        do {
            let ledgerID = environment.activeLedgerID
            let dateTag = Self.compactDateTag()
            switch format {
            case .csv:
                let data = try BackupService.exportCSV(db: environment.databaseManager, ledgerID: ledgerID)
                dataExportType = .commaSeparatedText
                dataExportName = "jizhang-\(dateTag)"
                dataExportDoc = ExportDataDocument(data: data, contentType: .commaSeparatedText)
            case .json:
                let data = try BackupService.exportJSON(db: environment.databaseManager, ledgerID: ledgerID)
                dataExportType = .json
                dataExportName = "jizhang-\(dateTag)"
                dataExportDoc = ExportDataDocument(data: data, contentType: .json)
            }
            showDataExporter = true
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func handleRestoreSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            stageAndVerifyBackup(from: url)
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError {
                errorMessage = friendlyAppError(error)
            }
        }
    }

    private func stageAndVerifyBackup(from sourceURL: URL) {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("jizhang-restore-\(UUID().uuidString)", isDirectory: true)
        let stagedBundleURL = stagingDir.appendingPathComponent(sourceURL.lastPathComponent, isDirectory: true)

        let didStartAccessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            try fm.copyItem(at: sourceURL, to: stagedBundleURL)
            let manifest = try BackupService.verifyBackup(at: stagedBundleURL)
            pendingRestorePreview = PendingRestorePreview(
                stagingDir: stagingDir,
                bundleURL: stagedBundleURL,
                manifest: manifest
            )
            errorMessage = nil
        } catch {
            try? fm.removeItem(at: stagingDir)
            errorMessage = friendlyAppError(error)
        }
    }

    private func cancelRestorePreview() {
        if let preview = pendingRestorePreview {
            try? FileManager.default.removeItem(at: preview.stagingDir)
            pendingRestorePreview = nil
        }
    }

    private func confirmRestore(_ preview: PendingRestorePreview) {
        pendingRestorePreview = nil
        defer {
            try? FileManager.default.removeItem(at: preview.stagingDir)
        }
        do {
            let manifest = try environment.restoreDatabase(from: preview.bundleURL)
            statusMessage = "恢复完成：共 \(manifest.ledgerCount) 个账本，\(manifest.transactionCount) 条流水"
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private static func formatDateTime(_ ms: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
    }

    private static func compactDateTag() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

private struct PendingRestorePreview: Identifiable {
    let id = UUID()
    let stagingDir: URL
    let bundleURL: URL
    let manifest: BackupManifest
}

private struct BackupPackageDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.jizhangBackup] }
    static var writableContentTypes: [UTType] { [.jizhangBackup] }

    private enum Node: Sendable {
        case file(Data)
        case directory([String: Node])

        init(fileWrapper: FileWrapper) throws {
            if fileWrapper.isDirectory, let children = fileWrapper.fileWrappers {
                var mapped: [String: Node] = [:]
                for (name, child) in children {
                    mapped[name] = try Node(fileWrapper: child)
                }
                self = .directory(mapped)
            } else if let contents = fileWrapper.regularFileContents {
                self = .file(contents)
            } else {
                throw BackupError.missingPayload
            }
        }

        func makeFileWrapper() -> FileWrapper {
            switch self {
            case .file(let data):
                return FileWrapper(regularFileWithContents: data)
            case .directory(let children):
                let wrappers = children.mapValues { $0.makeFileWrapper() }
                return FileWrapper(directoryWithFileWrappers: wrappers)
            }
        }
    }

    private let root: Node

    init(bundleURL: URL) throws {
        let wrapper = try FileWrapper(url: bundleURL, options: .immediate)
        self.root = try Node(fileWrapper: wrapper)
    }

    init(configuration: ReadConfiguration) throws {
        self.root = try Node(fileWrapper: configuration.file)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        root.makeFileWrapper()
    }
}

private struct ExportDataDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText, .json] }

    let data: Data
    let contentType: UTType

    init(data: Data, contentType: UTType) {
        self.data = data
        self.contentType = contentType
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
        self.contentType = configuration.contentType
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
