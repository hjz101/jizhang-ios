import LedgerCore
import SwiftUI

struct ColumnMappingSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let fileURL: URL
    let originalFileName: String
    let onParsed: (BillParseResult) -> Void
    let onCancel: () -> Void

    private enum AmountMode: String, CaseIterable, Identifiable {
        case single
        case split

        var id: String { rawValue }
        var title: String {
            switch self {
            case .single: "单列金额"
            case .split: "收支双列"
            }
        }
    }

    @State private var isLoading = true
    @State private var isParsing = false
    @State private var loadError: String?
    @State private var errorMessage: String?

    @State private var headers: [String] = []
    @State private var sampleRows: [[String]] = []
    @State private var headerRowIndex: Int = 0
    @State private var didAutoDetectHeaderRow = false

    @State private var templates: [BankMappingTemplate] = []
    @State private var selectedTemplateID: UUID?

    @State private var dateColumn: String = ""
    @State private var timeColumn: String = ""
    @State private var amountMode: AmountMode = .single
    @State private var amountColumn: String = ""
    @State private var directionColumn: String = ""
    @State private var expenseKeywordsText: String = "支出, 借, 消费, 转出, 扣款"
    @State private var incomeKeywordsText: String = "收入, 贷, 存入, 转入, 入账"
    @State private var expenseAmountColumn: String = ""
    @State private var incomeAmountColumn: String = ""
    @State private var counterpartyColumn: String = ""
    @State private var descriptionColumn: String = ""
    @State private var externalTxIDColumn: String = ""
    @State private var paymentMethodColumn: String = ""

    @State private var saveAsTemplate = false
    @State private var templateName = ""
    @State private var didComplete = false

    private var fileFormat: String {
        fileURL.pathExtension.lowercased() == "xlsx" ? "xlsx" : "csv"
    }

    private var availableHeaders: [String] {
        var seen = Set<String>()
        var unique: [String] = []
        for raw in headers {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            unique.append(trimmed)
        }
        return unique
    }

    private var canParse: Bool {
        guard !isLoading, !isParsing, !dateColumn.isEmpty else { return false }
        switch amountMode {
        case .single:
            return !amountColumn.isEmpty
        case .split:
            return !expenseAmountColumn.isEmpty || !incomeAmountColumn.isEmpty
        }
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在读取表头与示例数据…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .cardContainerStyle(padding: 24, cornerRadius: 24)
                } else if let loadError {
                    ContentUnavailableView {
                        Label("无法读取表格", systemImage: "tablecells.badge.ellipsis")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("关闭") {
                            cancelAndDismiss()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .cardContainerStyle(padding: 16, cornerRadius: 24)
                    .padding(.horizontal, 16)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            fileInfoCard

                            if !templates.isEmpty {
                                templatesCard
                            }

                            samplePreviewCard

                            columnMappingCard

                            saveTemplateCard

                            if let errorMessage {
                                Text(errorMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 28)
                    }
                    .safeAreaInset(edge: .bottom) {
                        bottomBar(accent: accent)
                    }
                }
            }
            .navigationTitle("通用列映射")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        cancelAndDismiss()
                    }
                }
            }
            .interactiveDismissDisabled(isParsing)
            .task {
                await loadTableMetadata()
            }
        }
    }

    private var fileInfoCard: some View {
        HStack(spacing: 12) {
            Image(systemName: fileFormat == "xlsx" ? "tablecells.fill" : "doc.text.fill")
                .font(.title3)
                .foregroundStyle(environment.themeAccent.accentColor(for: colorScheme))
                .frame(width: 40, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(environment.themeAccent.accentColor(for: colorScheme).opacity(0.14))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(originalFileName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text("格式：.\(fileFormat.uppercased()) · 检测到 \(availableHeaders.count) 列")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .cardContainerStyle(padding: 14, cornerRadius: 22)
    }

    private var templatesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "复用已保存模板")

            VStack(spacing: 0) {
                ForEach(Array(templates.enumerated()), id: \.element.id) { index, template in
                    let isSelected = selectedTemplateID == template.id
                    HStack(spacing: 10) {
                        Button {
                            applyTemplate(template)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "doc.on.doc")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(isSelected ? environment.themeAccent.accentColor(for: colorScheme) : .secondary)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(template.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(".\(template.fileFormat.uppercased()) · 表头第 \(template.mapping.headerRowIndex) 行 · 日期「\(template.mapping.dateColumn)」")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            deleteTemplate(template)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
                                .frame(width: 28, height: 28)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除模板 \(template.name)")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    if index < templates.count - 1 {
                        Divider().padding(.leading, 42).opacity(0.55)
                    }
                }
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private var samplePreviewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "表头与前 \(sampleRows.count) 行预览")

            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                            Text(header.isEmpty ? "（空）" : header)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 112, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 8)
                                .lineLimit(1)
                        }
                    }
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06))

                    ForEach(Array(sampleRows.enumerated()), id: \.offset) { rowIndex, row in
                        HStack(spacing: 0) {
                            ForEach(0..<headers.count, id: \.self) { colIndex in
                                let value = row.indices.contains(colIndex) ? row[colIndex] : ""
                                Text(value.isEmpty ? "—" : value)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 112, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .lineLimit(1)
                            }
                        }
                        if rowIndex < sampleRows.count - 1 {
                            Divider().opacity(0.45)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .cardContainerStyle(padding: 10, cornerRadius: 22)
        }
    }

    private var columnMappingCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "字段映射设置")

            VStack(spacing: 0) {
                Stepper(value: $headerRowIndex, in: 0...50) {
                    HStack {
                        Text("表头行序号")
                            .font(.subheadline)
                        Spacer()
                        Text("第 \(headerRowIndex) 行")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: headerRowIndex) { _, _ in
                    didAutoDetectHeaderRow = false
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 46)

                Divider().padding(.leading, 14).opacity(0.55)

                requiredColumnPicker(title: "日期列 *", selection: $dateColumn)

                Divider().padding(.leading, 14).opacity(0.55)

                optionalColumnPicker(title: "时间列", selection: $timeColumn)

                Divider().padding(.leading, 14).opacity(0.55)

                VStack(alignment: .leading, spacing: 10) {
                    Text("金额模式")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(AmountMode.allCases) { mode in
                                let isSelected = amountMode == mode
                                Button {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        amountMode = mode
                                    }
                                } label: {
                                    Text(mode.title)
                                        .font(.caption.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? .white : .primary)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 32)
                                        .background(
                                            Capsule().fill(isSelected ? accent.opacity(0.92) : .clear)
                                        )
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .glassEffect(
                                    isSelected ? .regular.tint(accent).interactive() : .regular.interactive(),
                                    in: .capsule
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Divider().padding(.leading, 14).opacity(0.55)

                if amountMode == .single {
                    requiredColumnPicker(title: "金额列 *", selection: $amountColumn)
                    Divider().padding(.leading, 14).opacity(0.55)
                    optionalColumnPicker(title: "收支方向列", selection: $directionColumn)
                    if !directionColumn.isEmpty {
                        Divider().padding(.leading, 14).opacity(0.55)
                        keywordFieldRow(title: "支出关键词", placeholder: "逗号分隔", text: $expenseKeywordsText)
                        Divider().padding(.leading, 14).opacity(0.55)
                        keywordFieldRow(title: "收入关键词", placeholder: "逗号分隔", text: $incomeKeywordsText)
                    }
                } else {
                    optionalColumnPicker(title: "支出金额列", selection: $expenseAmountColumn)
                    Divider().padding(.leading, 14).opacity(0.55)
                    optionalColumnPicker(title: "收入金额列", selection: $incomeAmountColumn)
                }

                Divider().padding(.leading, 14).opacity(0.55)
                optionalColumnPicker(title: "交易对方 / 商户列", selection: $counterpartyColumn)
                Divider().padding(.leading, 14).opacity(0.55)
                optionalColumnPicker(title: "摘要 / 商品描述列", selection: $descriptionColumn)
                Divider().padding(.leading, 14).opacity(0.55)
                optionalColumnPicker(title: "外部流水号列", selection: $externalTxIDColumn)
                Divider().padding(.leading, 14).opacity(0.55)
                optionalColumnPicker(title: "支付方式 / 账户列", selection: $paymentMethodColumn)
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)

            Text("单列金额模式下，若未指定收支方向列，将按金额正负号判断（负数记为支出）。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
        }
    }

    private var saveTemplateCard: some View {
        VStack(spacing: 0) {
            Toggle(isOn: $saveAsTemplate) {
                Label("保存为银行模板以便下次复用", systemImage: "bookmark.fill")
                    .font(.subheadline)
            }
            .tint(environment.themeAccent.accentColor(for: colorScheme))
            .padding(.horizontal, 14)
            .frame(minHeight: 46)

            if saveAsTemplate {
                Divider().padding(.leading, 14).opacity(0.55)
                HStack {
                    Text("模板名称")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    TextField("如：招商银行储蓄卡", text: $templateName)
                        .multilineTextAlignment(.trailing)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 46)
            }
        }
        .cardContainerStyle(padding: 0, cornerRadius: 22)
    }

    private func bottomBar(accent: Color) -> some View {
        HStack {
            Button {
                parseAndContinue()
            } label: {
                HStack(spacing: 8) {
                    if isParsing {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "wand.and.stars")
                    }
                    Text(isParsing ? "正在解析…" : "解析并预览")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(
                    Capsule()
                        .fill(canParse ? accent : Color.secondary.opacity(0.4))
                )
            }
            .buttonStyle(.plain)
            .disabled(!canParse)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: Rectangle())
    }

    private func requiredColumnPicker(title: String, selection: Binding<String>) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            Picker(title, selection: selection) {
                Text("请选择").tag("")
                ForEach(availableHeaders, id: \.self) { header in
                    Text(header).tag(header)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
    }

    private func optionalColumnPicker(title: String, selection: Binding<String>) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Picker(title, selection: selection) {
                Text("不使用").tag("")
                ForEach(availableHeaders, id: \.self) { header in
                    Text(header).tag(header)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
    }

    private func keywordFieldRow(title: String, placeholder: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
            TextField(placeholder, text: text)
                .font(.caption)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 42)
    }

    private func loadTableMetadata() async {
        let url = fileURL
        let format = fileFormat
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                let inspected = try GenericCSVXLSXParser.inspectHeaders(fileURL: url)
                let detectedIndex = format == "csv"
                    ? Self.detectCSVHeaderRowIndex(fileURL: url, headers: inspected.headers)
                    : nil
                return (inspected.headers, inspected.sampleRows, detectedIndex)
            }.value

            headers = loaded.0
            sampleRows = loaded.1
            if let detectedIndex = loaded.2 {
                headerRowIndex = detectedIndex
                didAutoDetectHeaderRow = true
            } else {
                headerRowIndex = 0
                didAutoDetectHeaderRow = false
            }

            templates = (try? environment.columnMappingTemplateRepository.listTemplates()) ?? []
            autoGuessColumns()
            loadError = nil
        } catch {
            loadError = friendlyImportError(error)
        }
        isLoading = false
    }

    private func autoGuessColumns() {
        func findColumn(_ hints: [String]) -> String {
            for hint in hints {
                if let exact = availableHeaders.first(where: { $0.localizedCaseInsensitiveCompare(hint) == .orderedSame }) {
                    return exact
                }
            }
            for hint in hints {
                if let partial = availableHeaders.first(where: { $0.localizedCaseInsensitiveContains(hint) }) {
                    return partial
                }
            }
            return ""
        }

        if dateColumn.isEmpty {
            dateColumn = findColumn(["交易日期", "交易时间", "记账日期", "日期", "date"])
        }
        if timeColumn.isEmpty {
            let guessed = findColumn(["交易时间", "时间", "time"])
            if guessed != dateColumn {
                timeColumn = guessed
            }
        }
        let guessedExpense = findColumn(["支出金额", "借方金额", "支出"])
        let guessedIncome = findColumn(["收入金额", "贷方金额", "收入"])
        if !guessedExpense.isEmpty || !guessedIncome.isEmpty {
            amountMode = .split
            expenseAmountColumn = guessedExpense
            incomeAmountColumn = guessedIncome
        } else {
            amountMode = .single
            amountColumn = findColumn(["交易金额", "发生额", "金额", "amount"])
            directionColumn = findColumn(["收/支", "借贷", "方向", "类型", "direction"])
        }
        counterpartyColumn = findColumn(["交易对方", "对方户名", "对方名称", "商户", "counterparty", "merchant"])
        descriptionColumn = findColumn(["摘要", "商品", "说明", "描述", "备注", "description", "memo"])
        externalTxIDColumn = findColumn(["交易单号", "订单号", "流水号", "凭证号", "reference", "id"])
        paymentMethodColumn = findColumn(["支付方式", "交易方式", "卡号", "账户", "account"])
    }

    private func applyTemplate(_ template: BankMappingTemplate) {
        let m = template.mapping
        let headerSet = Set(availableHeaders)
        func keepIfPresent(_ col: String?) -> String {
            guard let col, headerSet.contains(col) else { return "" }
            return col
        }

        selectedTemplateID = template.id
        headerRowIndex = m.headerRowIndex
        didAutoDetectHeaderRow = false
        dateColumn = keepIfPresent(m.dateColumn)
        timeColumn = keepIfPresent(m.timeColumn)
        if m.expenseAmountColumn != nil || m.incomeAmountColumn != nil {
            amountMode = .split
            expenseAmountColumn = keepIfPresent(m.expenseAmountColumn)
            incomeAmountColumn = keepIfPresent(m.incomeAmountColumn)
            amountColumn = ""
            directionColumn = ""
        } else {
            amountMode = .single
            amountColumn = keepIfPresent(m.amountColumn)
            directionColumn = keepIfPresent(m.directionColumn)
            expenseAmountColumn = ""
            incomeAmountColumn = ""
        }
        expenseKeywordsText = m.expenseKeywords.joined(separator: ", ")
        incomeKeywordsText = m.incomeKeywords.joined(separator: ", ")
        counterpartyColumn = keepIfPresent(m.counterpartyColumn)
        descriptionColumn = keepIfPresent(m.descriptionColumn)
        externalTxIDColumn = keepIfPresent(m.externalTxIDColumn)
        paymentMethodColumn = keepIfPresent(m.paymentMethodColumn)
        templateName = template.name
        errorMessage = nil
    }

    private func deleteTemplate(_ template: BankMappingTemplate) {
        do {
            try environment.columnMappingTemplateRepository.deleteTemplate(id: template.id)
            templates.removeAll { $0.id == template.id }
            if selectedTemplateID == template.id {
                selectedTemplateID = nil
            }
        } catch {
            errorMessage = friendlyImportError(error)
        }
    }

    private func buildMapping() -> GenericColumnMapping {
        let expenseKeywords = Self.parseKeywords(expenseKeywordsText, fallback: ["支出", "借", "消费", "转出", "扣款"])
        let incomeKeywords = Self.parseKeywords(incomeKeywordsText, fallback: ["收入", "贷", "存入", "转入", "入账"])
        return GenericColumnMapping(
            headerRowIndex: headerRowIndex,
            dateColumn: dateColumn,
            timeColumn: timeColumn.nonEmpty,
            amountColumn: amountMode == .single ? amountColumn.nonEmpty : nil,
            expenseAmountColumn: amountMode == .split ? expenseAmountColumn.nonEmpty : nil,
            incomeAmountColumn: amountMode == .split ? incomeAmountColumn.nonEmpty : nil,
            directionColumn: amountMode == .single ? directionColumn.nonEmpty : nil,
            expenseKeywords: expenseKeywords,
            incomeKeywords: incomeKeywords,
            counterpartyColumn: counterpartyColumn.nonEmpty,
            descriptionColumn: descriptionColumn.nonEmpty,
            externalTxIDColumn: externalTxIDColumn.nonEmpty,
            paymentMethodColumn: paymentMethodColumn.nonEmpty
        )
    }

    private func parseAndContinue() {
        if saveAsTemplate && templateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorMessage = "请输入要保存的模板名称"
            return
        }

        isParsing = true
        errorMessage = nil
        let url = fileURL
        let baseMapping = buildMapping()
        let shouldProbeHeaderRows = didAutoDetectHeaderRow || baseMapping.headerRowIndex == 0
        let shouldSave = saveAsTemplate
        let savedName = templateName
        let existingTemplateID = selectedTemplateID
        let format = fileFormat

        Task {
            do {
                let outcome = try await Task.detached(priority: .userInitiated) { () throws -> (BillParseResult, GenericColumnMapping) in
                    do {
                        let result = try GenericCSVXLSXParser.parse(fileURL: url, mapping: baseMapping)
                        return (result, baseMapping)
                    } catch let error as BillParserError {
                        // inspectHeaders() does not return headerRowIndex, so probe preamble rows for XLSX/CSV when row 0 misses headers.
                        guard shouldProbeHeaderRows,
                              case .invalidMapping(let message) = error,
                              message.hasPrefix("Missing ") else {
                            throw error
                        }
                        for candidateRow in 0...30 where candidateRow != baseMapping.headerRowIndex {
                            var candidate = baseMapping
                            candidate.headerRowIndex = candidateRow
                            if let result = try? GenericCSVXLSXParser.parse(fileURL: url, mapping: candidate) {
                                return (result, candidate)
                            }
                        }
                        throw error
                    }
                }.value

                if shouldSave {
                    let templateID = existingTemplateID.flatMap { id in
                        templates.first(where: { $0.id == id && $0.name == savedName.trimmingCharacters(in: .whitespacesAndNewlines) })?.id
                    } ?? UUID()
                    _ = try environment.columnMappingTemplateRepository.saveTemplate(
                        id: templateID,
                        name: savedName,
                        fileFormat: format,
                        mapping: outcome.1
                    )
                }

                isParsing = false
                didComplete = true
                onParsed(outcome.0)
                dismiss()
            } catch {
                isParsing = false
                errorMessage = friendlyImportError(error)
            }
        }
    }

    private func cancelAndDismiss() {
        if !didComplete {
            onCancel()
        }
        dismiss()
    }

    private static func parseKeywords(_ raw: String, fallback: [String]) -> [String] {
        let items = raw
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "、" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return items.isEmpty ? fallback : items
    }

    private nonisolated static func detectCSVHeaderRowIndex(fileURL: URL, headers: [String]) -> Int? {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? ArchiveAndEncodingHelper.decodeText(from: data) else {
            return nil
        }
        let targetTokens = headers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !targetTokens.isEmpty else { return nil }

        let lines = decoded.text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        for index in 0..<min(lines.count, 40) {
            let line = lines[index]
            if line.contains(",") && targetTokens.allSatisfy({ line.contains($0) }) {
                return index
            }
        }
        return nil
    }
}
