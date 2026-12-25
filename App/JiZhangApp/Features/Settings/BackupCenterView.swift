import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let jizhangBackup = UTType(exportedAs: "com.local.jizhang.backup", conformingTo: .package)
}

struct BackupCenterView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    private enum ImportMode {
        case bindFolder
        case restoreBackup
    }

    private enum CSVExportScope: String, CaseIterable, Identifiable {
        case allTime
        case specificMonth

        var id: String { rawValue }
        var label: String {
            switch self {
            case .allTime: "全部历史"
            case .specificMonth: "按月导出"
            }
        }
    }

    @State private var csvScope: CSVExportScope = .allTime
    @State private var csvYear: Int = Calendar(identifier: .gregorian).component(.year, from: Date())
    @State private var csvMonth: Int = Calendar(identifier: .gregorian).component(.month, from: Date())
    @State private var showImporter = false
    @State private var importMode: ImportMode = .bindFolder
    @State private var showUnbindConfirmation = false

    @State private var showExporter = false
    @State private var exportDocument: ExportItemDocument?
    @State private var exportContentType: UTType = .jizhangBackup
    @State private var exportFilename: String = "jizhang-backup"
    @State private var exportSuccessMessage: String = "文件导出完成"

    @State private var pendingRestorePreview: PendingRestorePreview?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var coordinator: ExternalBackupCoordinator {
        environment.externalBackupCoordinator
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let income = environment.themeAccent.incomeColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if coordinator.isBookmarkStale {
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
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidGlassTintedCard(tint: .red, padding: 14, cornerRadius: 22)
                    }

                    if coordinator.needsResignBackupReminder {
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
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidGlassTintedCard(tint: .orange, padding: 14, cornerRadius: 22)
                    }

                    if let statusMessage {
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(income)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: income, padding: 12, cornerRadius: 18)
                    }

                    if let errorMessage = errorMessage ?? coordinator.lastBackupError {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        GlassSectionHeader(title: "自动备份目录（Files）")

                        VStack(spacing: 0) {
                            HStack {
                                Text("绑定目录")
                                    .font(.subheadline)
                                Spacer()
                                Text(coordinator.hasBoundFolder ? (coordinator.boundFolderName ?? "已绑定外部目录") : "尚未绑定")
                                    .font(.subheadline)
                                    .foregroundStyle(coordinator.hasBoundFolder ? .primary : .secondary)
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 46)

                            Divider().padding(.leading, 14).opacity(0.55)

                            HStack {
                                Text("上次备份时间")
                                    .font(.subheadline)
                                Spacer()
                                if let lastMs = coordinator.lastBackupAtMs {
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text(Self.formatDateTime(lastMs))
                                            .font(.subheadline)
                                            .monospacedDigit()
                                        if let days = coordinator.daysSinceLastBackup {
                                            Text(days == 0 ? "今天已备份" : "\(days) 天前")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                } else {
                                    Text("尚未备份")
                                        .font(.subheadline)
                                        .foregroundStyle(.orange)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)

                            Divider().padding(.leading, 14).opacity(0.55)

                            backupActionRow(
                                title: coordinator.hasBoundFolder ? "重新绑定外部文件夹" : "绑定外部文件夹",
                                systemImage: "folder.badge.plus",
                                tint: accent
                            ) {
                                importMode = .bindFolder
                                showImporter = true
                            }

                            if coordinator.hasBoundFolder {
                                Divider().padding(.leading, 14).opacity(0.55)

                                Button {
                                    performBackupNow()
                                } label: {
                                    HStack {
                                        Label(
                                            coordinator.isBackingUp ? "正在备份…" : "立即备份到绑定目录",
                                            systemImage: "arrow.triangle.2.circlepath.circle.fill"
                                        )
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(accent)
                                        Spacer()
                                        if coordinator.isBackingUp {
                                            ProgressView()
                                        } else {
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 48)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(coordinator.isBackingUp || environment.isDatabaseUnavailable)

                                Divider().padding(.leading, 14).opacity(0.55)

                                backupActionRow(
                                    title: "解除绑定",
                                    systemImage: "link.badge.minus",
                                    tint: .red
                                ) {
                                    showUnbindConfirmation = true
                                }
                            }
                        }
                        .cardContainerStyle(padding: 0, cornerRadius: 22)

                        Text("应用切入后台且存在新数据时，会自动向绑定目录写入经过 SHA-256 校验的 .jizhangbackup 完整快照，并最多保留最近 10 份。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        GlassSectionHeader(title: "手动导出（零锁定）")

                        VStack(spacing: 0) {
                            backupActionRow(
                                title: "一键导出备份包（.jizhangbackup）",
                                systemImage: "shippingbox.fill",
                                tint: accent
                            ) {
                                prepareBackupExport()
                            }
                            .disabled(environment.isDatabaseUnavailable)

                            Divider().padding(.leading, 14).opacity(0.55)

                            VStack(spacing: 8) {
                                HStack {
                                    Label("CSV 导出范围", systemImage: "calendar")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Picker("CSV 导出范围", selection: $csvScope) {
                                        ForEach(CSVExportScope.allCases) { item in
                                            Text(item.label).tag(item)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    .frame(width: 170)
                                }

                                if csvScope == .specificMonth {
                                    HStack {
                                        Button {
                                            shiftCSVMonth(by: -1)
                                        } label: {
                                            Image(systemName: "chevron.left")
                                                .font(.caption.weight(.semibold))
                                                .frame(width: 28, height: 28)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)

                                        Spacer()
                                        Text("\(String(csvYear))年\(csvMonth)月")
                                            .font(.subheadline.weight(.semibold))
                                            .monospacedDigit()
                                        Spacer()

                                        Button {
                                            shiftCSVMonth(by: 1)
                                        } label: {
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.semibold))
                                                .frame(width: 28, height: 28)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)

                            Divider().padding(.leading, 14).opacity(0.55)

                            backupActionRow(
                                title: csvScope == .allTime
                                    ? "全量 CSV 导出（含消费意图与复盘结论）"
                                    : "导出 \(String(csvYear))年\(csvMonth)月 CSV",
                                systemImage: "tablecells",
                                tint: income
                            ) {
                                prepareDataExport(format: .csv)
                            }
                            .disabled(environment.isDatabaseUnavailable)

                            Divider().padding(.leading, 14).opacity(0.55)

                            backupActionRow(
                                title: "全量 JSON 导出（免费永久开放）",
                                systemImage: "curlybraces",
                                tint: .indigo
                            ) {
                                prepareDataExport(format: .json)
                            }
                            .disabled(environment.isDatabaseUnavailable)
                        }
                        .cardContainerStyle(padding: 0, cornerRadius: 22)

                        Text("CSV 导出当前活动账本流水明细（含消费意图与 7 天复盘结论，UTF-8 BOM 兼容 Excel/Numbers）；JSON 完整导出拆单、退款冲减、报销关联与工资记录。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        GlassSectionHeader(title: "恢复数据")

                        backupActionRow(
                            title: "从 .jizhangbackup 恢复数据",
                            systemImage: "arrow.uturn.backward.circle.fill",
                            tint: .orange
                        ) {
                            importMode = .restoreBackup
                            showImporter = true
                        }
                        .disabled(coordinator.isBackingUp)
                        .cardContainerStyle(padding: 0, cornerRadius: 22)

                        Text("恢复前将先执行 SHA-256 校验与 SQLite 完整性检查，并展示备份预览信息供您确认；覆盖前会自动留存一份本地安全备份。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: importMode == .bindFolder ? [.folder] : [.jizhangBackup, .package, .folder],
            allowsMultipleSelection: false
        ) { result in
            switch importMode {
            case .bindFolder:
                handleFolderSelection(result)
            case .restoreBackup:
                handleRestoreSelection(result)
            }
        }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: exportContentType,
            defaultFilename: exportFilename
        ) { result in
            exportDocument = nil
            switch result {
            case .success:
                statusMessage = exportSuccessMessage
                errorMessage = nil
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    statusMessage = nil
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
                // Only clear presentation state here; deleting stagingDir in `set:` can race with confirmRestore.
                set: { if !$0 { pendingRestorePreview = nil } }
            ),
            presenting: pendingRestorePreview
        ) { preview in
            Button("取消", role: .cancel) {
                cancelRestorePreview(preview)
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

    private func backupActionRow(
        title: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(tint)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                statusMessage = nil
                errorMessage = friendlyAppError(error)
            }
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError {
                statusMessage = nil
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
            statusMessage = nil
            errorMessage = friendlyAppError(error)
        }
    }

    private func prepareBackupExport() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jizhang-export-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let bundleURL = try BackupService.createSnapshot(
                db: environment.databaseManager,
                destinationFolder: tempDir
            )
            exportDocument = try ExportItemDocument(bundleURL: bundleURL)
            exportContentType = .jizhangBackup
            exportFilename = bundleURL.deletingPathExtension().lastPathComponent
            exportSuccessMessage = "备份包导出完成"
            showExporter = true
            errorMessage = nil
        } catch {
            exportDocument = nil
            statusMessage = nil
            errorMessage = friendlyAppError(error)
        }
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
                let bounds: (fromMs: Int64, toMs: Int64)?
                if csvScope == .specificMonth {
                    let cal = Calendar(identifier: .gregorian)
                    let start = cal.date(from: DateComponents(year: csvYear, month: csvMonth, day: 1)) ?? Date()
                    let next = cal.date(byAdding: .month, value: 1, to: start) ?? start
                    let fromMs = Int64((start.timeIntervalSince1970 * 1000).rounded())
                    let endExclusive = Int64((next.timeIntervalSince1970 * 1000).rounded())
                    bounds = (fromMs, max(fromMs, endExclusive - 1))
                } else {
                    bounds = nil
                }
                let data = try BackupService.exportCSV(
                    db: environment.databaseManager,
                    ledgerID: ledgerID,
                    fromMs: bounds?.fromMs,
                    toMs: bounds?.toMs
                )
                exportContentType = .commaSeparatedText
                exportFilename = csvScope == .specificMonth
                    ? String(format: "jizhang-%04d-%02d", csvYear, csvMonth)
                    : "jizhang-\(dateTag)"
                exportDocument = ExportItemDocument(data: data)
            case .json:
                let data = try BackupService.exportJSON(db: environment.databaseManager, ledgerID: ledgerID)
                exportContentType = .json
                exportFilename = "jizhang-\(dateTag)"
                exportDocument = ExportItemDocument(data: data)
            }
            exportSuccessMessage = "文件导出完成"
            showExporter = true
            errorMessage = nil
        } catch {
            exportDocument = nil
            statusMessage = nil
            errorMessage = friendlyAppError(error)
        }
    }

    private func shiftCSVMonth(by delta: Int) {
        let cal = Calendar(identifier: .gregorian)
        if let date = cal.date(from: DateComponents(year: csvYear, month: csvMonth + delta, day: 1)) {
            let comps = cal.dateComponents([.year, .month], from: date)
            csvYear = comps.year ?? csvYear
            csvMonth = comps.month ?? csvMonth
        }
    }

    private func handleRestoreSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            stageAndVerifyBackup(from: url)
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError {
                statusMessage = nil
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
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: sourceURL, options: [], error: &coordinationError) { coordinatedURL in
                do {
                    try fm.copyItem(at: coordinatedURL, to: stagedBundleURL)
                } catch {
                    copyError = error
                }
            }
            if let error = coordinationError ?? copyError {
                throw error
            }
            let manifest = try BackupService.verifyBackup(at: stagedBundleURL)
            pendingRestorePreview = PendingRestorePreview(
                stagingDir: stagingDir,
                bundleURL: stagedBundleURL,
                manifest: manifest
            )
            errorMessage = nil
        } catch {
            try? fm.removeItem(at: stagingDir)
            statusMessage = nil
            errorMessage = friendlyAppError(error)
        }
    }

    private func cancelRestorePreview(_ preview: PendingRestorePreview) {
        pendingRestorePreview = nil
        try? FileManager.default.removeItem(at: preview.stagingDir)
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
            statusMessage = nil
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

private struct ExportItemDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.jizhangBackup, .commaSeparatedText, .json] }
    static var writableContentTypes: [UTType] { [.jizhangBackup, .commaSeparatedText, .json] }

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

    init(data: Data) {
        self.root = .file(data)
    }

    init(configuration: ReadConfiguration) throws {
        self.root = try Node(fileWrapper: configuration.file)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        root.makeFileWrapper()
    }
}
