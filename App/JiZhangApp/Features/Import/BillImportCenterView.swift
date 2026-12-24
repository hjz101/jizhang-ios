import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

struct BillImportCenterView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let initialStagedFileURL: URL?

    init(initialStagedFileURL: URL? = nil) {
        self.initialStagedFileURL = initialStagedFileURL
    }

    private enum PreviewFilter: String, CaseIterable, Identifiable {
        case all
        case selected
        case suspected
        case exact
        case transferOrRefund

        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "全部"
            case .selected: "待导入"
            case .suspected: "疑似重复"
            case .exact: "精确重复"
            case .transferOrRefund: "转账/退款"
            }
        }
    }

    private struct RowDraft: Equatable {
        var shouldImport: Bool
        var action: ImportSuggestedAction
        var accountID: UUID?
        var counterpartyAccountID: UUID?
        var categoryID: UUID?
        var refundParentID: UUID?
    }

    private struct MappingSheetContext: Identifiable {
        let id = UUID()
        let fileURL: URL
        let originalFileName: String
    }

    private struct ExtractedFileItem: Identifiable {
        let id = UUID()
        let url: URL
        let displayName: String
        let relativePath: String
        let sizeBytes: Int64
    }

    private struct ZipSelectionContext: Identifiable {
        let id = UUID()
        let files: [ExtractedFileItem]
    }

    private struct RefundCandidateOption: Identifiable {
        let id: UUID
        let label: String
        let amountMinor: Int64
        let isIntraBatch: Bool
    }

    private static let xlsxContentType = UTType("org.openxmlformats.spreadsheetml.sheet")
        ?? UTType(filenameExtension: "xlsx")
        ?? .data
    private static let supportedContentTypes: [UTType] = [
        .zip,
        xlsxContentType,
        .commaSeparatedText,
        .pdf
    ]

    @State private var tempSession = ImportTempSession()
    @State private var sessionGeneration = UUID()
    @State private var showFileImporter = false
    @State private var isBusy = false
    @State private var busyMessage = "正在处理账单…"

    @State private var loadedLedgerID: UUID?
    @State private var activeLedger: Ledger?
    @State private var accounts: [Account] = []
    @State private var categories: [LedgerCore.Category] = []
    @State private var defaultAccountID: UUID?

    @State private var currentBillFileURL: URL?
    @State private var currentBillFileName: String?

    @State private var preview: ImportPreview?
    @State private var previewLedgerID: UUID?
    @State private var drafts: [UUID: RowDraft] = [:]
    @State private var historicalExpenses: [LedgerCore.Transaction] = []
    @State private var previewFilter: PreviewFilter = .all

    @State private var pendingZipURL: URL?
    @State private var showZipPasswordSheet = false
    @State private var zipPassword = ""
    @State private var zipPasswordError: String?
    @State private var pendingZipSelectionContext: ZipSelectionContext?
    @State private var pendingZipFileSelection: ExtractedFileItem?
    @State private var zipSelectionContext: ZipSelectionContext?
    @State private var didSelectZipFile = false
    @State private var mappingSheetContext: MappingSheetContext?

    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var didConsumeInitialStagedFile = false
    @State private var uncopiedExternalStagedURL: URL?

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    private var expenseCategories: [LedgerCore.Category] {
        orderedLedgerCategories(categories.filter { $0.direction == .expense })
    }

    private var incomeCategories: [LedgerCore.Category] {
        orderedLedgerCategories(categories.filter { $0.direction == .income })
    }

    private var canOpenManualMapping: Bool {
        guard let url = currentBillFileURL else { return false }
        let ext = url.pathExtension.lowercased()
        return ext == "csv" || ext == "xlsx"
    }

    private var selectedImportCount: Int {
        guard let preview else { return 0 }
        return preview.rows.reduce(0) { count, row in
            guard row.duplicateStatus != .exactDuplicate, row.raw.amountMinor > 0 else { return count }
            let draft = drafts[row.id]
            let shouldImport = draft?.shouldImport ?? row.shouldImport
            let action = draft?.action ?? row.suggestedAction
            return (shouldImport && action != .skip) ? count + 1 : count
        }
    }

    private var validationErrorMessage: String? {
        guard let preview else { return nil }
        let allBatchRowIDs = Set(preview.rows.map(\.id))
        let activeExpenseIDs = Set(preview.rows.compactMap { row -> UUID? in
            guard row.duplicateStatus != .exactDuplicate, row.raw.amountMinor > 0 else { return nil }
            let draft = drafts[row.id]
            let shouldImport = draft?.shouldImport ?? row.shouldImport
            let action = draft?.action ?? row.suggestedAction
            return (shouldImport && action == .expense) ? row.id : nil
        })

        for row in preview.rows where row.duplicateStatus != .exactDuplicate && row.raw.amountMinor > 0 {
            guard let draft = drafts[row.id], draft.shouldImport, draft.action != .skip else { continue }
            if draft.accountID == nil {
                return "存在待导入流水未指定账户，请补全后再提交。"
            }
            if draft.action == .transfer {
                guard let toID = draft.counterpartyAccountID, toID != draft.accountID else {
                    return "存在转账流水未指定有效的转入账户（不能与转出账户相同）。"
                }
            }
            if draft.action == .refund, let parentID = draft.refundParentID,
               allBatchRowIDs.contains(parentID),
               !activeExpenseIDs.contains(parentID) {
                return "存在退款关联了已跳过或非支出类型的同批流水，请重新选择关联原支出。"
            }
        }
        return nil
    }

    private var filteredRows: [ImportPreviewRow] {
        guard let preview else { return [] }
        return preview.rows.filter { row in
            let draft = drafts[row.id]
            let action = draft?.action ?? row.suggestedAction
            let shouldImport = (row.duplicateStatus != .exactDuplicate) && (draft?.shouldImport ?? row.shouldImport)
            switch previewFilter {
            case .all:
                return true
            case .selected:
                return shouldImport && action != .skip && row.raw.amountMinor > 0
            case .suspected:
                return row.duplicateStatus == .suspectedDuplicate
            case .exact:
                return row.duplicateStatus == .exactDuplicate
            case .transferOrRefund:
                return action == .transfer || action == .refund
            }
        }
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let income = environment.themeAccent.incomeColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let statusMessage {
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(income)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: income, padding: 12, cornerRadius: 18)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if isBusy {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(busyMessage)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .cardContainerStyle(padding: 14, cornerRadius: 20)
                    }

                    if let preview {
                        previewSummaryCard(preview)
                        previewFilterBar
                        if let validationErrorMessage {
                            Label(validationErrorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .liquidGlassTintedCard(tint: .orange, padding: 12, cornerRadius: 18)
                        }
                        previewRowsSection(preview)
                    } else {
                        pickerLandingCard(accent: accent)
                        shortcutsCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, preview == nil ? 28 : 96)
            }
            .safeAreaInset(edge: .bottom) {
                if preview != nil {
                    commitBar(accent: accent)
                }
            }
        }
        .navigationTitle("账单导入中心")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    ImportBatchHistoryView()
                } label: {
                    Label("导入历史", systemImage: "clock.arrow.circlepath")
                }
            }
        }
        // Keep exactly one .fileImporter modifier on this view node.
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: Self.supportedContentTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFileSelection(result)
        }
        .sheet(isPresented: $showZipPasswordSheet, onDismiss: {
            if let nextSelection = pendingZipSelectionContext {
                pendingZipSelectionContext = nil
                didSelectZipFile = false
                zipSelectionContext = nextSelection
            } else if let selectedFile = pendingZipFileSelection {
                pendingZipFileSelection = nil
                processBillFile(at: selectedFile.url, displayName: selectedFile.displayName)
            } else if pendingZipURL != nil {
                cancelPendingZipSession()
            }
        }) {
            zipPasswordSheet
        }
        .sheet(item: $zipSelectionContext, onDismiss: {
            if let selectedFile = pendingZipFileSelection {
                pendingZipFileSelection = nil
                didSelectZipFile = false
                processBillFile(at: selectedFile.url, displayName: selectedFile.displayName)
            } else if !didSelectZipFile {
                cancelPendingZipSession()
            } else {
                didSelectZipFile = false
            }
        }) { context in
            zipFileSelectionSheet(context)
        }
        .sheet(item: $mappingSheetContext) { context in
            ColumnMappingSheet(
                fileURL: context.fileURL,
                originalFileName: context.originalFileName,
                onParsed: { result in
                    mappingSheetContext = nil
                    buildPreview(from: result, fileName: context.originalFileName)
                },
                onCancel: {
                    mappingSheetContext = nil
                }
            )
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            loadReferenceData()
        }
        .task {
            guard !didConsumeInitialStagedFile, let stagedURL = initialStagedFileURL else { return }
            didConsumeInitialStagedFile = true
            uncopiedExternalStagedURL = stagedURL
            if loadedLedgerID != environment.activeLedgerID {
                loadReferenceData()
            }
            stagePickedFile(stagedURL, cleanupExternalStagedURL: stagedURL)
        }
        .onDisappear {
            if !didConsumeInitialStagedFile, let stagedURL = initialStagedFileURL {
                didConsumeInitialStagedFile = true
                StagedBillImportStore.removeStagedItem(at: stagedURL)
            } else if let pendingExternal = uncopiedExternalStagedURL, !isBusy {
                uncopiedExternalStagedURL = nil
                StagedBillImportStore.removeStagedItem(at: pendingExternal)
            }
        }
    }

    private func pickerLandingCard(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(accent)
                    .frame(width: 46, height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(accent.opacity(0.14))
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text("本地安全账单导入")
                        .font(.headline.weight(.semibold))
                    Text("全程离线解析，自动去重、识别转账与退款")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("支持格式")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    formatBadge("微信支付", detail: "XLSX/CSV")
                    formatBadge("支付宝", detail: "CSV")
                    formatBadge("建行", detail: "PDF/CSV/XLSX")
                }
                Text("支持加密 .zip 解压与任意银行表格列映射。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Divider().opacity(0.55)

            HStack {
                Text("默认入账账户")
                    .font(.subheadline)
                Spacer()
                Picker("默认入账账户", selection: $defaultAccountID) {
                    Text("自动匹配").tag(UUID?.none)
                    ForEach(accounts) { account in
                        Text(account.name).tag(UUID?.some(account.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Button {
                showFileImporter = true
            } label: {
                Label("选择账单文件", systemImage: "folder.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(Capsule().fill(accent))
            }
            .buttonStyle(.plain)
            .disabled(isBusy)

            if canOpenManualMapping, let url = currentBillFileURL, let name = currentBillFileName {
                Button {
                    mappingSheetContext = MappingSheetContext(fileURL: url, originalFileName: name)
                } label: {
                    Label("使用通用列映射重新解析「\(name)」", systemImage: "tablecells")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(Capsule().fill(accent.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 24)
    }

    private func formatBadge(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption2.weight(.semibold))
            Text(detail)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
        )
    }

    private var shortcutsCard: some View {
        VStack(spacing: 0) {
            NavigationLink {
                ImportBatchHistoryView()
            } label: {
                HStack(spacing: 10) {
                    Label("导入历史与一键撤销", systemImage: "clock.arrow.circlepath")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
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

            Divider().padding(.leading, 46).opacity(0.55)

            NavigationLink {
                MerchantRulesView()
            } label: {
                HStack(spacing: 10) {
                    Label("商户归类规则", systemImage: "wand.and.stars")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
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
        .cardContainerStyle(padding: 0, cornerRadius: 22)
    }

    private func previewSummaryCard(_ preview: ImportPreview) -> some View {
        let source = preview.source
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: source.symbolName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(source.tintColor)
                    .frame(width: 36, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(source.tintColor.opacity(0.14))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(preview.fileName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(source.displayName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(source.tintColor)
                        if let startMs = preview.periodStartMs, let endMs = preview.periodEndMs {
                            Text("· \(importFormatDate(startMs)) – \(importFormatDate(endMs))")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()
            }

            // Summary badge strictly matching brief wording.
            Text("新增 \(selectedImportCount) 笔 · 跳过重复 \(preview.exactDuplicateCount) 笔 · 疑似重复 \(preview.suspectedDuplicateCount) 笔")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(accent.opacity(colorScheme == .dark ? 0.18 : 0.10))
                )

            HStack(spacing: 8) {
                if canOpenManualMapping, let url = currentBillFileURL, let name = currentBillFileName {
                    Button {
                        mappingSheetContext = MappingSheetContext(fileURL: url, originalFileName: name)
                    } label: {
                        Label("手动列映射", systemImage: "tablecells")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(accent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }

                Button {
                    showFileImporter = true
                } label: {
                    Label("重选文件", systemImage: "folder")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))
                }
                .buttonStyle(.plain)
                .disabled(isBusy)

                Spacer()

                Button("取消预览", role: .destructive) {
                    resetImportSession()
                }
                .font(.caption.weight(.semibold))
                .disabled(isBusy)
            }

            Text("提交时将自动学习您修改的商户分类，可在「商户归类规则」中管理。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .cardContainerStyle(padding: 14, cornerRadius: 22)
    }

    private var previewFilterBar: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(PreviewFilter.allCases) { filter in
                        let isSelected = previewFilter == filter
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                previewFilter = filter
                            }
                        } label: {
                            Text(filter.title)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .white : .primary)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(Capsule().fill(isSelected ? accent.opacity(0.92) : .clear))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            isSelected ? .regular.tint(accent).interactive() : .regular.interactive(),
                            in: .capsule
                        )
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func previewRowsSection(_ preview: ImportPreview) -> some View {
        let rows = filteredRows
        return Group {
            if rows.isEmpty {
                ContentUnavailableView(
                    "当前筛选无流水",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("请切换筛选标签查看其他账单条目。")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .cardContainerStyle(padding: 12, cornerRadius: 22)
            } else {
                ForEach(rows) { row in
                    previewRowCard(row, in: preview)
                }
            }
        }
    }

    private func previewRowCard(_ row: ImportPreviewRow, in preview: ImportPreview) -> some View {
        let draft = drafts[row.id] ?? makeInitialDraft(for: row)
        let isLockedExact = row.duplicateStatus == .exactDuplicate
        let isNonPositive = row.raw.amountMinor <= 0
        let isEnabled = !isLockedExact && !isNonPositive && draft.shouldImport && draft.action != .skip
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let amountColor: Color = switch draft.action {
        case .expense: expenseColor
        case .income, .refund: incomeColor
        case .transfer: accent
        case .skip: .secondary
        }
        let merchantTitle = row.raw.counterparty.nonEmpty ?? row.raw.itemDescription.nonEmpty ?? "未命名交易"
        let subtitle = row.raw.itemDescription.nonEmpty.flatMap { $0 == merchantTitle ? nil : $0 }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    guard !isLockedExact, !isNonPositive else { return }
                    var updated = draft
                    updated.shouldImport.toggle()
                    if updated.shouldImport && updated.action == .skip {
                        updated.action = row.suggestedAction == .skip ? .expense : row.suggestedAction
                    }
                    drafts[row.id] = updated
                } label: {
                    Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isLockedExact ? Color.secondary.opacity(0.4) : (isEnabled ? accent : .secondary))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(isLockedExact || isNonPositive)
                .accessibilityLabel(isEnabled ? "取消导入此笔" : "导入此笔")

                VStack(alignment: .leading, spacing: 3) {
                    Text(merchantTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isEnabled ? .primary : .secondary)
                        .lineLimit(1)

                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        Text(importFormatDateTime(row.raw.occurredAtMs))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        if let payment = row.raw.paymentMethod?.nonEmpty {
                            Text("· \(payment)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 4) {
                    Text(Money.format(row.raw.amountMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(isEnabled ? amountColor : .secondary)

                    duplicateBadge(row.duplicateStatus)
                }
            }

            if !isLockedExact && !isNonPositive {
                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Menu {
                            ForEach([ImportSuggestedAction.expense, .income, .transfer, .refund, .skip], id: \.self) { action in
                                Button(action.displayName) {
                                    applyActionChange(action, to: row, currentDraft: draft)
                                }
                            }
                        } label: {
                            chipLabel(title: draft.action.displayName, systemImage: "arrow.triangle.branch", tint: draft.action.tintColor(accent: accent, expense: expenseColor, income: incomeColor))
                        }

                        if draft.action != .skip {
                            Menu {
                                ForEach(accounts) { account in
                                    Button(account.name) {
                                        var updated = draft
                                        updated.accountID = account.id
                                        if updated.action == .transfer, updated.counterpartyAccountID == account.id {
                                            updated.counterpartyAccountID = nil
                                        }
                                        updated.shouldImport = true
                                        drafts[row.id] = updated
                                    }
                                }
                            } label: {
                                let name = draft.accountID.flatMap { id in accounts.first { $0.id == id }?.name } ?? "选账户*"
                                chipLabel(
                                    title: draft.action == .transfer ? "转出:\(name)" : name,
                                    systemImage: "creditcard",
                                    tint: draft.accountID == nil ? .orange : .secondary
                                )
                            }
                        }
                    }

                    if draft.action == .expense || draft.action == .income {
                        let pool = draft.action == .expense ? expenseCategories : incomeCategories
                        Menu {
                            Button("未分类") {
                                var updated = draft
                                updated.categoryID = nil
                                drafts[row.id] = updated
                            }
                            ForEach(pool) { cat in
                                Button(cat.parentID == nil ? cat.name : "  └ \(cat.name)") {
                                    var updated = draft
                                    updated.categoryID = cat.id
                                    updated.shouldImport = true
                                    drafts[row.id] = updated
                                }
                            }
                        } label: {
                            let categoryName = draft.categoryID.flatMap { id in categories.first { $0.id == id }?.name } ?? "未分类"
                            chipLabel(title: "分类：\(categoryName)", systemImage: "tag", tint: draft.categoryID == nil ? .secondary : accent)
                        }
                    } else if draft.action == .transfer {
                        Menu {
                            ForEach(accounts.filter { $0.id != draft.accountID }) { account in
                                Button(account.name) {
                                    var updated = draft
                                    updated.counterpartyAccountID = account.id
                                    updated.shouldImport = true
                                    drafts[row.id] = updated
                                }
                            }
                        } label: {
                            let toName = draft.counterpartyAccountID.flatMap { id in accounts.first { $0.id == id }?.name } ?? "选转入账户*"
                            let isInvalid = draft.counterpartyAccountID == nil || draft.counterpartyAccountID == draft.accountID
                            chipLabel(title: "转入：\(toName)", systemImage: "arrow.right.circle", tint: isInvalid ? .orange : accent)
                        }
                    } else if draft.action == .refund {
                        let options = refundCandidateOptions(for: row, in: preview)
                        Menu {
                            Button("不关联（按收入记录）") {
                                var updated = draft
                                updated.refundParentID = nil
                                if let catID = updated.categoryID,
                                   categories.first(where: { $0.id == catID })?.direction != .income {
                                    updated.categoryID = nil
                                }
                                drafts[row.id] = updated
                            }
                            ForEach(options) { option in
                                Button(option.label) {
                                    var updated = draft
                                    updated.refundParentID = option.id
                                    updated.categoryID = nil
                                    updated.shouldImport = true
                                    drafts[row.id] = updated
                                }
                            }
                        } label: {
                            let selectedLabel = draft.refundParentID.flatMap { id in
                                options.first(where: { $0.id == id })?.label
                                    ?? historicalExpenses.first(where: { $0.id == id }).map {
                                        "\($0.merchant ?? "原支出") \(Money.format($0.amountMinor, currencyCode: currencyCode))"
                                    }
                            } ?? "不关联（按收入）"
                            chipLabel(title: "关联原支出：\(selectedLabel)", systemImage: "arrow.uturn.left.circle", tint: draft.refundParentID == nil ? .secondary : incomeColor)
                        }

                        if draft.refundParentID == nil {
                            Menu {
                                Button("未分类") {
                                    var updated = draft
                                    updated.categoryID = nil
                                    drafts[row.id] = updated
                                }
                                ForEach(incomeCategories) { cat in
                                    Button(cat.parentID == nil ? cat.name : "  └ \(cat.name)") {
                                        var updated = draft
                                        updated.categoryID = cat.id
                                        updated.shouldImport = true
                                        drafts[row.id] = updated
                                    }
                                }
                            } label: {
                                let categoryName = draft.categoryID.flatMap { id in categories.first { $0.id == id }?.name } ?? "未分类"
                                chipLabel(title: "收入分类：\(categoryName)", systemImage: "tag", tint: draft.categoryID == nil ? .secondary : incomeColor)
                            }
                        }
                    }
                }
            }
        }
        .cardContainerStyle(padding: 13, cornerRadius: 20)
        .opacity(isLockedExact ? 0.72 : 1.0)
    }

    private func duplicateBadge(_ status: ImportDuplicateStatus) -> some View {
        switch status {
        case .unique:
            Text("可导入")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))
        case .exactDuplicate:
            Text("精确重复 · 跳过")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.red)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.red.opacity(0.12)))
        case .suspectedDuplicate:
            Text("疑似重复")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.orange.opacity(0.14)))
        }
    }

    private func chipLabel(title: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption2)
            Text(title)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(tint.opacity(0.12)))
    }

    private func commitBar(accent: Color) -> some View {
        let disabled = isBusy || selectedImportCount == 0 || validationErrorMessage != nil
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("待确认导入")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("\(selectedImportCount) 笔")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }

            Button {
                commitCurrentPreview()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                    Text("确认导入 \(selectedImportCount) 笔")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Capsule().fill(disabled ? Color.secondary.opacity(0.4) : accent))
            }
            .buttonStyle(.plain)
            .disabled(disabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: Rectangle())
    }

    private var zipPasswordSheet: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return NavigationStack {
            ZStack {
                LiquidGlassBackground()

                VStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("压缩包已加密", systemImage: "lock.fill")
                            .font(.headline.weight(.semibold))
                        Text("微信、支付宝或银行导出的账单压缩包需要输入解压密码（密码仅在内存中用于本次解压，不会保存）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        SecureField("输入解压密码", text: $zipPassword)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
                            )
                            .submitLabel(.done)
                            .onSubmit {
                                guard !isBusy, !zipPassword.isEmpty else { return }
                                attemptZipExtraction()
                            }

                        if let zipPasswordError {
                            Text(zipPasswordError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .cardContainerStyle(padding: 16, cornerRadius: 22)

                    Button {
                        attemptZipExtraction()
                    } label: {
                        Text(isBusy ? "正在验证密码…" : "解压并继续")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Capsule().fill(zipPassword.isEmpty || isBusy ? Color.secondary.opacity(0.4) : accent))
                    }
                    .buttonStyle(.plain)
                    .disabled(zipPassword.isEmpty || isBusy)

                    Spacer()
                }
                .padding(16)
            }
            .navigationTitle("输入 ZIP 密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        showZipPasswordSheet = false
                        cancelPendingZipSession()
                    }
                    .disabled(isBusy)
                }
            }
            .interactiveDismissDisabled(isBusy)
        }
        .presentationDetents([.medium])
    }

    private func zipFileSelectionSheet(_ context: ZipSelectionContext) -> some View {
        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    LazyVStack(spacing: 10) {
                        Text("压缩包内包含多个账单文件，请选择本次要导入的一个：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)

                        ForEach(context.files) { item in
                            Button {
                                didSelectZipFile = true
                                pendingZipFileSelection = item
                                zipSelectionContext = nil
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: item.url.pathExtension.lowercased() == "pdf" ? "doc.richtext.fill" : "tablecells.fill")
                                        .font(.title3)
                                        .foregroundStyle(environment.themeAccent.accentColor(for: colorScheme))
                                        .frame(width: 36, height: 36)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(environment.themeAccent.accentColor(for: colorScheme).opacity(0.14))
                                        )

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.displayName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(item.relativePath) · \(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .cardContainerStyle(padding: 12, cornerRadius: 18)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("选择要导入的账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        didSelectZipFile = false
                        pendingZipFileSelection = nil
                        zipSelectionContext = nil
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Actions

    private func loadReferenceData() {
        do {
            let ledgerID = environment.activeLedgerID
            if let previousLedgerID = loadedLedgerID, previousLedgerID != ledgerID {
                resetImportSession()
                statusMessage = nil
            } else if let existingPreviewLedgerID = previewLedgerID, existingPreviewLedgerID != ledgerID {
                resetImportSession()
                statusMessage = nil
            }
            loadedLedgerID = ledgerID

            let ledgers = try environment.ledgerRepository.listLedgers()
            activeLedger = ledgers.first(where: { $0.id == ledgerID }) ?? ledgers.first
            categories = try environment.ledgerRepository.listCategories(ledgerID: ledgerID)
            let balances = try environment.accountRepository.listAccountBalances(ledgerID: ledgerID)
            accounts = balances.map(\.account).filter { $0.type != .receivable }
            if let currentDefault = defaultAccountID, !accounts.contains(where: { $0.id == currentDefault }) {
                defaultAccountID = accounts.first?.id
            } else if defaultAccountID == nil {
                defaultAccountID = accounts.first?.id
            }
        } catch {
            errorMessage = friendlyImportError(error)
        }
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let sourceURL = urls.first else { return }
            stagePickedFile(sourceURL)
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError {
                statusMessage = nil
                errorMessage = friendlyImportError(error)
            }
        }
    }

    private func stagePickedFile(_ sourceURL: URL, cleanupExternalStagedURL: URL? = nil) {
        statusMessage = nil
        errorMessage = nil
        preview = nil
        previewLedgerID = nil
        drafts = [:]
        historicalExpenses = []
        currentBillFileURL = nil
        currentBillFileName = nil
        pendingZipURL = nil
        pendingZipSelectionContext = nil
        pendingZipFileSelection = nil
        zipPassword = ""
        zipPasswordError = nil
        isBusy = true
        busyMessage = "正在安全读取文件…"

        let generation = UUID()
        sessionGeneration = generation
        let newSessionDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jizhang-import-\(UUID().uuidString)", isDirectory: true)
        tempSession.replace(with: newSessionDir)

        Task {
            do {
                let stagedURL = try await Task.detached(priority: .userInitiated) {
                    defer {
                        if let cleanupExternalStagedURL {
                            StagedBillImportStore.removeStagedItem(at: cleanupExternalStagedURL)
                        }
                    }
                    return try Self.copyWithSecurityScope(from: sourceURL, into: newSessionDir)
                }.value
                if let cleanupExternalStagedURL, uncopiedExternalStagedURL == cleanupExternalStagedURL {
                    uncopiedExternalStagedURL = nil
                }
                guard generation == sessionGeneration else { return }

                if stagedURL.pathExtension.lowercased() == "zip" {
                    pendingZipURL = stagedURL
                    extractZip(at: stagedURL, password: nil, sessionDir: newSessionDir, generation: generation)
                } else {
                    processBillFile(at: stagedURL, displayName: sourceURL.lastPathComponent, generation: generation)
                }
            } catch {
                if let cleanupExternalStagedURL, uncopiedExternalStagedURL == cleanupExternalStagedURL {
                    uncopiedExternalStagedURL = nil
                }
                guard generation == sessionGeneration else { return }
                isBusy = false
                tempSession.clear()
                errorMessage = friendlyImportError(error)
            }
        }
    }

    private func attemptZipExtraction() {
        guard let zipURL = pendingZipURL, let sessionDir = tempSession.directoryURL else { return }
        isBusy = true
        zipPasswordError = nil
        busyMessage = "正在解压账单压缩包…"
        let password = zipPassword
        extractZip(at: zipURL, password: password, sessionDir: sessionDir, generation: sessionGeneration)
    }

    private func extractZip(at zipURL: URL, password: String?, sessionDir: URL, generation: UUID) {
        let extractDir = sessionDir.appendingPathComponent("extracted-\(UUID().uuidString)", isDirectory: true)
        Task {
            do {
                let items = try await Task.detached(priority: .userInitiated) { () throws -> [ExtractedFileItem] in
                    let urls = try ArchiveAndEncodingHelper.extractSupportedBillFiles(
                        from: zipURL,
                        password: password,
                        into: extractDir
                    )
                    let basePath = extractDir.standardizedFileURL.resolvingSymlinksInPath().path
                    let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
                    return urls.map { url in
                        let canonical = url.standardizedFileURL.resolvingSymlinksInPath().path
                        let rel = canonical.hasPrefix(prefix) ? String(canonical.dropFirst(prefix.count)) : url.lastPathComponent
                        let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                        return ExtractedFileItem(url: url, displayName: url.lastPathComponent, relativePath: rel, sizeBytes: size)
                    }
                }.value
                guard generation == sessionGeneration else { return }

                isBusy = false
                pendingZipURL = nil
                zipPassword = ""
                zipPasswordError = nil

                let wasPasswordSheetOpen = showZipPasswordSheet
                if items.count == 1, let first = items.first {
                    if wasPasswordSheetOpen {
                        pendingZipFileSelection = first
                        showZipPasswordSheet = false
                    } else {
                        processBillFile(at: first.url, displayName: first.displayName, generation: generation)
                    }
                } else {
                    let context = ZipSelectionContext(files: items)
                    if wasPasswordSheetOpen {
                        pendingZipSelectionContext = context
                        showZipPasswordSheet = false
                    } else {
                        didSelectZipFile = false
                        zipSelectionContext = context
                    }
                }
            } catch let archiveError as ArchiveError {
                guard generation == sessionGeneration else { return }
                isBusy = false
                switch archiveError {
                case .passwordRequired:
                    zipPasswordError = nil
                    if !showZipPasswordSheet {
                        showZipPasswordSheet = true
                    }
                case .invalidZipPassword:
                    zipPasswordError = "解压密码错误，请重试。"
                    if !showZipPasswordSheet {
                        showZipPasswordSheet = true
                    }
                default:
                    pendingZipURL = nil
                    zipPassword = ""
                    zipPasswordError = nil
                    showZipPasswordSheet = false
                    tempSession.clear()
                    errorMessage = friendlyImportError(archiveError)
                }
            } catch {
                guard generation == sessionGeneration else { return }
                isBusy = false
                pendingZipURL = nil
                zipPassword = ""
                zipPasswordError = nil
                showZipPasswordSheet = false
                tempSession.clear()
                errorMessage = friendlyImportError(error)
            }
        }
    }

    private func processBillFile(at fileURL: URL, displayName: String, generation: UUID? = nil) {
        let activeGeneration = generation ?? sessionGeneration
        currentBillFileURL = fileURL
        currentBillFileName = displayName
        isBusy = true
        busyMessage = "正在识别账单格式…"
        errorMessage = nil

        let ext = fileURL.pathExtension.lowercased()
        Task {
            do {
                let detected = try await Task.detached(priority: .userInitiated) {
                    try BillAutoDetector.detectAndParse(fileURL: fileURL)
                }.value
                guard activeGeneration == sessionGeneration else { return }

                if let parsed = detected {
                    buildPreview(from: parsed, fileName: displayName, generation: activeGeneration)
                } else {
                    isBusy = false
                    if ext == "csv" || ext == "xlsx" {
                        mappingSheetContext = MappingSheetContext(fileURL: fileURL, originalFileName: displayName)
                    } else {
                        errorMessage = "未识别该 PDF 账单格式，目前 PDF 仅支持中国建设银行储蓄卡/信用卡账单。"
                    }
                }
            } catch {
                guard activeGeneration == sessionGeneration else { return }
                isBusy = false
                if ext == "csv" || ext == "xlsx" {
                    errorMessage = "自动解析失败，请尝试手动列映射（\(friendlyImportError(error))）"
                    mappingSheetContext = MappingSheetContext(fileURL: fileURL, originalFileName: displayName)
                } else {
                    errorMessage = friendlyImportError(error)
                }
            }
        }
    }

    private func buildPreview(from parseResult: BillParseResult, fileName: String, generation: UUID? = nil) {
        let activeGeneration = generation ?? sessionGeneration
        isBusy = true
        busyMessage = "正在执行去重与规则匹配…"
        let pipeline = environment.importPipeline
        let ledgerID = environment.activeLedgerID
        let defaultAccID = defaultAccountID
        let txRepo = environment.transactionRepository

        Task {
            do {
                let payload = try await Task.detached(priority: .userInitiated) { () throws -> (ImportPreview, [LedgerCore.Transaction]) in
                    let preview = try pipeline.preparePreview(
                        ledgerID: ledgerID,
                        parseResult: parseResult,
                        defaultAccountID: defaultAccID,
                        fileName: fileName
                    )
                    let lookbackMs: Int64 = 65 * 86_400 * 1_000
                    let fromMs = preview.periodStartMs.map { $0 > Int64.min + lookbackMs ? $0 - lookbackMs : Int64.min }
                    let filter = TransactionSearchFilter(
                        kind: .expense,
                        fromMs: fromMs,
                        toMs: preview.periodEndMs,
                        limit: 300
                    )
                    let expenses = (try? txRepo.searchTransactions(ledgerID: ledgerID, filter: filter).map(\.transaction)) ?? []
                    return (preview, expenses)
                }.value
                guard activeGeneration == sessionGeneration, ledgerID == environment.activeLedgerID else { return }

                historicalExpenses = payload.1
                preview = payload.0
                previewLedgerID = ledgerID
                previewFilter = .all
                var initialDrafts: [UUID: RowDraft] = [:]
                for row in payload.0.rows {
                    initialDrafts[row.id] = makeInitialDraft(for: row)
                }
                drafts = initialDrafts
                errorMessage = nil
            } catch {
                guard activeGeneration == sessionGeneration else { return }
                errorMessage = friendlyImportError(error)
            }
            if activeGeneration == sessionGeneration {
                isBusy = false
            }
        }
    }

    private func makeInitialDraft(for row: ImportPreviewRow) -> RowDraft {
        let isLinkedRefund = row.suggestedAction == .refund && row.suggestedRefundParentID != nil
        return RowDraft(
            shouldImport: row.duplicateStatus != .exactDuplicate && row.raw.amountMinor > 0 && row.shouldImport,
            action: row.suggestedAction,
            accountID: row.suggestedAccountID ?? defaultAccountID ?? accounts.first?.id,
            counterpartyAccountID: row.suggestedCounterpartyAccountID,
            categoryID: isLinkedRefund ? nil : row.suggestedCategoryID,
            refundParentID: row.suggestedRefundParentID
        )
    }

    private func applyActionChange(_ action: ImportSuggestedAction, to row: ImportPreviewRow, currentDraft: RowDraft) {
        var updated = currentDraft
        updated.action = action
        updated.shouldImport = (action != .skip)
        if updated.accountID == nil && action != .skip {
            updated.accountID = defaultAccountID ?? accounts.first?.id
        }
        switch action {
        case .expense:
            if let catID = updated.categoryID,
               categories.first(where: { $0.id == catID })?.direction != .expense {
                updated.categoryID = nil
            }
            updated.counterpartyAccountID = nil
            updated.refundParentID = nil
        case .income:
            if let catID = updated.categoryID,
               categories.first(where: { $0.id == catID })?.direction != .income {
                updated.categoryID = nil
            }
            updated.counterpartyAccountID = nil
            updated.refundParentID = nil
        case .transfer:
            updated.categoryID = nil
            updated.refundParentID = nil
            if updated.counterpartyAccountID == updated.accountID {
                updated.counterpartyAccountID = nil
            }
        case .refund:
            updated.counterpartyAccountID = nil
            if updated.refundParentID != nil {
                updated.categoryID = nil
            } else if let catID = updated.categoryID,
                      categories.first(where: { $0.id == catID })?.direction != .income {
                updated.categoryID = nil
            }
        case .skip:
            updated.shouldImport = false
        }
        drafts[row.id] = updated
    }

    private func refundCandidateOptions(for row: ImportPreviewRow, in preview: ImportPreview) -> [RefundCandidateOption] {
        var options: [RefundCandidateOption] = []
        var seen = Set<UUID>()

        // Intra-batch expense rows occurring on/before this refund.
        for candidate in preview.rows where candidate.id != row.id && candidate.duplicateStatus != .exactDuplicate {
            let candidateDraft = drafts[candidate.id]
            let action = candidateDraft?.action ?? candidate.suggestedAction
            let shouldImport = candidateDraft?.shouldImport ?? candidate.shouldImport
            guard action == .expense,
                  shouldImport,
                  candidate.raw.occurredAtMs <= row.raw.occurredAtMs,
                  candidate.raw.amountMinor >= row.raw.amountMinor else {
                continue
            }
            let title = candidate.raw.counterparty.nonEmpty ?? candidate.raw.itemDescription.nonEmpty ?? "同批支出"
            let label = "[同批] \(title) · \(Money.format(candidate.raw.amountMinor, currencyCode: currencyCode))"
            if seen.insert(candidate.id).inserted {
                options.append(RefundCandidateOption(id: candidate.id, label: label, amountMinor: candidate.raw.amountMinor, isIntraBatch: true))
            }
        }

        for expense in historicalExpenses where expense.occurredAt <= row.raw.occurredAtMs && expense.amountMinor >= row.raw.amountMinor {
            guard seen.insert(expense.id).inserted else { continue }
            let title = expense.merchant?.nonEmpty ?? expense.note?.nonEmpty ?? "历史支出"
            let label = "\(importFormatDate(expense.occurredAt)) \(title) · \(Money.format(expense.amountMinor, currencyCode: currencyCode))"
            options.append(RefundCandidateOption(id: expense.id, label: label, amountMinor: expense.amountMinor, isIntraBatch: false))
        }
        return options
    }

    private func commitCurrentPreview() {
        guard let preview else { return }
        guard previewLedgerID == environment.activeLedgerID else {
            resetImportSession()
            errorMessage = "当前账本已切换，请重新导入账单。"
            return
        }
        if let validationError = validationErrorMessage {
            errorMessage = validationError
            return
        }

        let decisions: [ImportRowDecision] = preview.rows.map { row in
            let draft = drafts[row.id] ?? makeInitialDraft(for: row)
            let isLockedExact = row.duplicateStatus == .exactDuplicate || row.raw.amountMinor <= 0
            return ImportRowDecision(
                rowID: row.id,
                shouldImport: !isLockedExact && draft.shouldImport && draft.action != .skip,
                action: isLockedExact ? .skip : draft.action,
                accountID: draft.accountID,
                counterpartyAccountID: draft.action == .transfer ? draft.counterpartyAccountID : nil,
                categoryID: (draft.action == .expense || draft.action == .income || (draft.action == .refund && draft.refundParentID == nil)) ? draft.categoryID : nil,
                refundParentID: draft.action == .refund ? draft.refundParentID : nil
            )
        }

        isBusy = true
        busyMessage = "正在写入账本…"
        errorMessage = nil
        let generation = sessionGeneration
        let pipeline = environment.importPipeline
        let ledgerID = environment.activeLedgerID
        let actorID = environment.localUserID

        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try pipeline.commitImport(
                        ledgerID: ledgerID,
                        preview: preview,
                        decisions: decisions,
                        actorID: actorID
                    )
                }.value

                environment.notifyMutation()
                guard generation == sessionGeneration else { return }

                statusMessage = "导入完成：新增 \(result.importedCount) 笔，跳过 \(result.skippedCount) 笔。"
                errorMessage = nil
                self.preview = nil
                self.previewLedgerID = nil
                self.drafts = [:]
                self.historicalExpenses = []
                self.currentBillFileURL = nil
                self.currentBillFileName = nil
                self.tempSession.clear()
            } catch {
                guard generation == sessionGeneration else { return }
                errorMessage = friendlyImportError(error)
            }
            if generation == sessionGeneration {
                isBusy = false
            }
        }
    }

    private func cancelPendingZipSession() {
        sessionGeneration = UUID()
        isBusy = false
        pendingZipURL = nil
        pendingZipSelectionContext = nil
        pendingZipFileSelection = nil
        zipPassword = ""
        zipPasswordError = nil
        didSelectZipFile = false
        tempSession.clear()
    }

    private func resetImportSession() {
        sessionGeneration = UUID()
        isBusy = false
        preview = nil
        previewLedgerID = nil
        drafts = [:]
        historicalExpenses = []
        currentBillFileURL = nil
        currentBillFileName = nil
        pendingZipURL = nil
        pendingZipSelectionContext = nil
        pendingZipFileSelection = nil
        showZipPasswordSheet = false
        zipPassword = ""
        zipPasswordError = nil
        zipSelectionContext = nil
        didSelectZipFile = false
        mappingSheetContext = nil
        errorMessage = nil
        tempSession.clear()
    }

    private nonisolated static func copyWithSecurityScope(from sourceURL: URL, into destinationDir: URL) throws -> URL {
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        let stagedURL = destinationDir.appendingPathComponent(sourceURL.lastPathComponent)

        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: sourceURL, options: [], error: &coordinationError) { coordinatedURL in
            do {
                if fm.fileExists(atPath: stagedURL.path) {
                    try fm.removeItem(at: stagedURL)
                }
                try fm.copyItem(at: coordinatedURL, to: stagedURL)
            } catch {
                copyError = error
            }
        }
        if let error = coordinationError ?? copyError {
            throw error
        }
        return stagedURL
    }
}

// Cleans up staged/extracted temporary directories automatically when the view session ends.
private final class ImportTempSession {
    private(set) var directoryURL: URL?

    func replace(with newURL: URL) {
        if let old = directoryURL, old != newURL {
            try? FileManager.default.removeItem(at: old)
        }
        directoryURL = newURL
    }

    func clear() {
        if let existing = directoryURL {
            try? FileManager.default.removeItem(at: existing)
            directoryURL = nil
        }
    }

    deinit {
        clear()
    }
}

// MARK: - Shared Import Module Helpers

extension BillSource {
    var displayName: String {
        switch self {
        case .wechat: "微信支付"
        case .alipay: "支付宝"
        case .ccbDebit: "建行储蓄卡"
        case .ccbCredit: "建行信用卡"
        case .genericBank: "通用银行表格"
        }
    }

    var symbolName: String {
        switch self {
        case .wechat: "message.fill"
        case .alipay: "qrcode"
        case .ccbDebit, .ccbCredit: "building.columns.fill"
        case .genericBank: "tablecells.fill"
        }
    }

    var tintColor: Color {
        switch self {
        case .wechat: .green
        case .alipay: .blue
        case .ccbDebit, .ccbCredit: .indigo
        case .genericBank: .teal
        }
    }
}

extension ImportSuggestedAction {
    var displayName: String {
        switch self {
        case .expense: "支出"
        case .income: "收入"
        case .transfer: "转账"
        case .refund: "退款"
        case .skip: "跳过"
        }
    }

    func tintColor(accent: Color, expense: Color, income: Color) -> Color {
        switch self {
        case .expense: expense
        case .income, .refund: income
        case .transfer: accent
        case .skip: .secondary
        }
    }
}

func orderedLedgerCategories(_ categories: [LedgerCore.Category]) -> [LedgerCore.Category] {
    let roots = categories.filter { $0.parentID == nil }
    let childrenByParent = Dictionary(grouping: categories.filter { $0.parentID != nil }, by: \.parentID)
    var ordered: [LedgerCore.Category] = []
    for root in roots {
        ordered.append(root)
        if let children = childrenByParent[root.id] {
            ordered.append(contentsOf: children)
        }
    }
    let seen = Set(ordered.map(\.id))
    ordered.append(contentsOf: categories.filter { !seen.contains($0.id) })
    return ordered
}

func importFormatDateTime(_ ms: Int64) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
}

func importFormatDate(_ ms: Int64) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = "yyyy/MM/dd"
    return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
}

@MainActor
func friendlyImportError(_ error: Error) -> String {
    if let archiveError = error as? ArchiveError {
        switch archiveError {
        case .passwordRequired: return "此压缩包需要解压密码"
        case .invalidZipPassword: return "压缩包解压密码错误"
        case .unsafeArchivePath: return "压缩包包含不安全的路径，已拒绝解压"
        case .emptyArchive: return "压缩包内未找到支持的账单文件（.csv / .xlsx / .pdf）"
        case .unsupportedEncoding: return "无法识别文件文本编码（支持 UTF-8 / UTF-16 / GB18030）"
        case .ioFailure(let message): return "压缩包读取失败：\(message)"
        }
    }
    if let parserError = error as? BillParserError {
        switch parserError {
        case .unsupportedFormat(let ext): return "不支持的文件格式：.\(ext)"
        case .headerNotFound: return "未在表格中找到有效表头行"
        case .invalidMapping(let message): return "列映射配置无效：\(message)"
        case .parseFailure(let message): return "账单解析失败：\(message)"
        case .templateNotFound: return "未找到指定的映射模板"
        }
    }
    if let pipelineError = error as? ImportPipelineError {
        switch pipelineError {
        case .ledgerNotFound: return "未找到当前账本"
        case .batchNotFound: return "未找到指定导入批次"
        case .batchAlreadyReverted: return "该导入批次已被撤销"
        case .invalidAccount: return "所选账户无效或已归档"
        case .invalidTransferAccounts: return "转账必须指定两个不同的有效账户"
        case .invalidCategory: return "所选分类与收支方向不匹配"
        case .invalidRefundParent: return "关联的原支出不存在或无效"
        case .overRefundNotAllowed(_, let existing, let requested, let limit):
            return "退款金额超出原支出可退上限（已退 \(Money.format(existing))，本次 \(Money.format(requested))，上限 \(Money.format(limit))）"
        case .missingAccountForRow: return "存在待导入流水缺少入账账户"
        }
    }
    if let ruleError = error as? MerchantRuleRepositoryError {
        switch ruleError {
        case .invalidPattern: return "匹配词不能为空，且正则语法必须有效"
        case .ledgerNotFound: return "未找到当前账本"
        case .ruleNotFound: return "未找到指定规则"
        case .categoryNotFound: return "目标分类不存在或已删除"
        case .accountNotFound: return "默认账户不存在或已归档"
        case .crossLedgerReference: return "不可引用其他账本的分类或账户"
        case .receivableAccountNotAllowed: return "不能将系统待报销账户设为默认账户"
        }
    }
    return friendlyAppError(error)
}
