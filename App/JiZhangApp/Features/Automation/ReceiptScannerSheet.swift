import LedgerCore
import PhotosUI
import SwiftUI
import UIKit

private struct VisionSplitDraft: Identifiable, Equatable {
    let id: UUID
    var itemName: String
    var amountText: String
    var categoryID: UUID?

    init(id: UUID = UUID(), itemName: String, amountText: String, categoryID: UUID?) {
        self.id = id
        self.itemName = itemName
        self.amountText = amountText
        self.categoryID = categoryID
    }
}

struct ReceiptScannerSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let onSaved: (() -> Void)?

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showCameraPicker = false
    @State private var capturedImage: UIImage?
    @State private var isRunningOCR = false
    @State private var isRunningVisionAI = false
    @State private var ocrLines: [String] = []
    @State private var showRawLines = false
    @State private var splitLines: [VisionSplitDraft] = []

    @State private var accounts: [Account] = []
    @State private var expenseCategories: [LedgerCore.Category] = []
    @State private var incomeCategories: [LedgerCore.Category] = []

    @State private var kind: TransactionKind = .expense
    @State private var amountText: String = ""
    @State private var merchant: String = ""
    @State private var note: String = ""
    @State private var selectedAccountID: UUID?
    @State private var selectedCategoryID: UUID?
    @State private var spendIntent: SpendIntent?
    @State private var occurredAt: Date = Date()
    @State private var saveImageAsAttachment: Bool = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(onSaved: (() -> Void)? = nil) {
        self.onSaved = onSaved
    }

    private var canSave: Bool {
        guard !isSaving, !isRunningOCR, !isRunningVisionAI, selectedAccountID != nil else { return false }
        let trimmed = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let minor = try? Money.parseMinorUnits(trimmed), minor > 0 else { return false }
        return true
    }

    private var splitDraftSumMinor: Int64 {
        splitLines.reduce(Int64(0)) { partial, line in
            let minor = (try? Money.parseMinorUnits(line.amountText.trimmingCharacters(in: .whitespacesAndNewlines))) ?? 0
            return partial + max(0, minor)
        }
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    VStack(spacing: 14) {
                        captureSourceCard(accent: accent)

                        if let errorMessage {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                        }

                        if isRunningOCR || isRunningVisionAI {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text(isRunningVisionAI ? "BYOK 多模态视觉解析长小票并自动拆单中…" : "本地 Vision OCR 识别小票中…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .cardContainerStyle(padding: 16, cornerRadius: 20)
                        }

                        if capturedImage != nil || !amountText.isEmpty {
                            draftEditorCard(accent: accent)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("拍小票 / 识图记账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("入账") { saveTransaction() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .sheet(isPresented: $showCameraPicker) {
                CameraImagePicker { image in
                    handlePickedImage(image)
                }
                .ignoresSafeArea()
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        handlePickedImage(image)
                    }
                }
            }
            .task {
                loadContext()
            }
        }
    }

    private func captureSourceCard(accent: Color) -> some View {
        VStack(spacing: 12) {
            if let capturedImage {
                Image(uiImage: capturedImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "doc.text.viewfinder")
                        .font(.system(size: 36))
                        .foregroundStyle(accent)
                    Text("拍摄购物小票，或从相册选择微信/支付宝支付截图")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 12)
            }

            let hasCamera = CameraImagePicker.isCameraAvailable
            let hasImage = capturedImage != nil
            HStack(spacing: 10) {
                if hasCamera {
                    Button {
                        showCameraPicker = true
                    } label: {
                        Label("拍照识小票", systemImage: "camera.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Capsule().fill(accent))
                    }
                    .buttonStyle(.plain)
                }

                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Label(hasImage ? "重选图片" : "相册选截图", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(hasCamera ? accent : .white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(
                            Capsule().fill(hasCamera ? accent.opacity(0.14) : accent)
                        )
                }
                .buttonStyle(.plain)
            }

            if hasImage {
                if environment.byokConfiguration.isEnabled {
                    Button {
                        runBYOKVisionAnalysis()
                    } label: {
                        Label("AI 多模态深度识图 & 自动拆单", systemImage: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(Capsule().fill(Color.purple.gradient))
                    }
                    .buttonStyle(.plain)
                    .disabled(isRunningOCR || isRunningVisionAI)
                } else {
                    Text("提示：在「设置 → AI 智能解析（BYOK）」配置多模态模型（如 gpt-4o-mini / Gemini）后，可一键拆分超市长小票。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if !ocrLines.isEmpty {
                DisclosureGroup("查看 OCR 识别原文（\(ocrLines.count) 行）", isExpanded: $showRawLines) {
                    Text(ocrLines.joined(separator: "\n"))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func draftEditorCard(accent: Color) -> some View {
        let categories = kind == .income ? incomeCategories : expenseCategories

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("识别结果确认")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Picker("类型", selection: $kind) {
                    Text("支出").tag(TransactionKind.expense)
                    Text("收入").tag(TransactionKind.income)
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
            }

            HStack {
                Text("金额")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                TextField("0.00", text: $amountText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .font(.title3.weight(.bold).monospacedDigit())
            }

            Divider().opacity(0.45)

            HStack {
                Text("商户")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                TextField("商户或小票抬头", text: $merchant)
                    .multilineTextAlignment(.trailing)
            }

            Divider().opacity(0.45)

            HStack {
                Text("账户")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("账户", selection: $selectedAccountID) {
                    ForEach(accounts) { account in
                        Text(account.name).tag(UUID?.some(account.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Divider().opacity(0.45)

            HStack {
                Text("分类")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("分类", selection: $selectedCategoryID) {
                    Text("未分类").tag(UUID?.none)
                    ForEach(categories) { category in
                        Text(category.name).tag(UUID?.some(category.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            if kind == .expense {
                Divider().opacity(0.45)
                splitLinesEditorSection(accent: accent)

                Divider().opacity(0.45)
                VStack(alignment: .leading, spacing: 8) {
                    Text("消费意图")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        ForEach(SpendIntent.allCases, id: \.self) { intent in
                            let selected = spendIntent == intent
                            Button {
                                spendIntent = selected ? nil : intent
                            } label: {
                                Text(intent.displayName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(selected ? .white : .primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(selected ? accent : Color.primary.opacity(0.08)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider().opacity(0.45)

            DatePicker("时间", selection: $occurredAt, displayedComponents: [.date, .hourAndMinute])
                .font(.subheadline)

            Divider().opacity(0.45)

            TextField("备注（可选）", text: $note)
                .font(.subheadline)

            if capturedImage != nil {
                Divider().opacity(0.45)
                Toggle("保存此小票为账单图片凭证", isOn: $saveImageAsAttachment)
                    .font(.subheadline)
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func splitLinesEditorSection(accent: Color) -> some View {
        let totalMinor = (try? Money.parseMinorUnits(amountText.trimmingCharacters(in: .whitespacesAndNewlines))) ?? 0
        let sumMinor = splitDraftSumMinor
        let hasMismatch = splitLines.count >= 2 && totalMinor > 0 && sumMinor != totalMinor

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("长小票多分类拆单（可选）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    splitLines.append(
                        VisionSplitDraft(
                            itemName: "子项 \(splitLines.count + 1)",
                            amountText: "",
                            categoryID: selectedCategoryID ?? expenseCategories.first?.id
                        )
                    )
                } label: {
                    Label("添加拆单行", systemImage: "plus.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
            }

            if !splitLines.isEmpty {
                ForEach($splitLines) { $line in
                    HStack(spacing: 8) {
                        TextField("商品名", text: $line.itemName)
                            .font(.caption)
                            .frame(maxWidth: .infinity)

                        Picker("分类", selection: $line.categoryID) {
                            ForEach(expenseCategories) { category in
                                Text(category.name).tag(UUID?.some(category.id))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)

                        TextField("0.00", text: $line.amountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .frame(width: 68)

                        Button {
                            splitLines.removeAll { $0.id == line.id }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.red.opacity(0.8))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
                }

                HStack {
                    Text("已拆明细合计：\(Money.format(sumMinor, currencyCode: "CNY"))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(hasMismatch ? .orange : .secondary)
                    Spacer()
                    if hasMismatch && sumMinor > 0 {
                        Button("按明细更新总额") {
                            amountText = plainMinorString(sumMinor)
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                    }
                }
            }
        }
    }

    private func runBYOKVisionAnalysis() {
        guard let image = capturedImage else { return }
        isRunningVisionAI = true
        errorMessage = nil
        let parser = environment.makeBYOKVisionReceiptParser()
        let categories = expenseCategories

        Task {
            let jpegData = await Task.detached(priority: .userInitiated) {
                Self.downscaleJPEGForVision(image)
            }.value

            guard let jpegData else {
                isRunningVisionAI = false
                errorMessage = "无法编码图片数据。"
                return
            }

            let parsed = await parser.parseReceipt(
                jpegData: jpegData,
                availableCategories: categories
            )
            isRunningVisionAI = false

            guard let parsed else {
                errorMessage = "AI 视觉解析未返回有效结果，请检查 BYOK 地址、模型是否支持多模态图像输入及 API Key。"
                return
            }

            kind = .expense
            amountText = plainMinorString(parsed.totalAmountMinor)
            if let m = parsed.merchant, !m.isEmpty {
                merchant = m
            }
            occurredAt = Date(timeIntervalSince1970: TimeInterval(parsed.occurredAtMs) / 1000)
            if let parsedNote = parsed.note, !parsedNote.isEmpty {
                note = parsedNote
            }

            if parsed.splits.count >= 2 {
                let fallbackCategory = selectedCategoryID ?? expenseCategories.first?.id
                splitLines = parsed.splits.map { line in
                    VisionSplitDraft(
                        itemName: line.itemName,
                        amountText: plainMinorString(line.amountMinor),
                        categoryID: line.matchedCategoryID ?? fallbackCategory
                    )
                }
            } else {
                splitLines = []
                if let firstCat = parsed.splits.first?.matchedCategoryID {
                    selectedCategoryID = firstCat
                }
            }
        }
    }

    private nonisolated static func downscaleJPEGForVision(_ image: UIImage) -> Data? {
        let maxSide: CGFloat = 1280
        let size = image.size
        let longest = max(size.width, size.height)
        let targetImage: UIImage
        if longest > maxSide, longest > 0 {
            let scale = maxSide / longest
            let newSize = CGSize(width: size.width * scale, height: size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: newSize)
            targetImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: newSize))
            }
        } else {
            targetImage = image
        }
        return targetImage.jpegData(compressionQuality: 0.72)
    }

    private func loadContext() {
        do {
            let ledgerID = environment.activeLedgerID
            accounts = try environment.accountRepository
                .listAccountBalances(ledgerID: ledgerID, includeArchived: false)
                .map(\.account)
                .filter { $0.type != .receivable }
            expenseCategories = try environment.ledgerRepository.listCategories(ledgerID: ledgerID, direction: .expense)
            incomeCategories = try environment.ledgerRepository.listCategories(ledgerID: ledgerID, direction: .income)
            if selectedAccountID == nil {
                if let last = environment.lastUsedAccountID, accounts.contains(where: { $0.id == last }) {
                    selectedAccountID = last
                } else {
                    selectedAccountID = accounts.first?.id
                }
            }
            if selectedCategoryID == nil {
                selectedCategoryID = expenseCategories.first?.id
            }
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func handlePickedImage(_ image: UIImage) {
        capturedImage = image
        isRunningOCR = true
        errorMessage = nil

        Task {
            do {
                guard let jpegData = image.jpegData(compressionQuality: 0.85) else {
                    throw NSError(domain: "ReceiptOCR", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法读取图片数据"])
                }
                let lines = try await VisionOCRService.recognizeTextLines(from: jpegData)
                ocrLines = lines

                if let parsed = PaymentScreenshotParser.parse(lines: lines) {
                    kind = parsed.kind == .income ? .income : .expense
                    amountText = plainMinorString(parsed.amountMinor)
                    merchant = parsed.merchant ?? ""
                    occurredAt = Date(timeIntervalSince1970: TimeInterval(parsed.occurredAtMs) / 1000)
                    applyMerchantRule(merchant: merchant, note: parsed.note ?? "")
                } else {
                    let joined = lines.joined(separator: " ")
                    let nl = RuleBasedNaturalLanguageParser.parse(joined)
                    if let first = nl.first {
                        kind = first.kind == .income ? .income : .expense
                        amountText = plainMinorString(first.amountMinor)
                        merchant = first.merchant
                        applyMerchantRule(merchant: merchant, note: first.note ?? "")
                    } else {
                        errorMessage = "未自动提取到金额，请查看识别原文后手动填写金额。"
                    }
                }
            } catch {
                errorMessage = "识图失败：\(error.localizedDescription)"
            }
            isRunningOCR = false
        }
    }

    private func applyMerchantRule(merchant: String, note: String) {
        let direction: CategoryDirection = kind == .income ? .income : .expense
        if let match = try? environment.merchantRuleRepository.match(
            ledgerID: environment.activeLedgerID,
            merchant: merchant,
            itemDescription: note,
            direction: direction
        ) {
            selectedCategoryID = match.categoryID
            if let accID = match.defaultAccountID, accounts.contains(where: { $0.id == accID }) {
                selectedAccountID = accID
            }
            if kind == .expense, let intent = match.defaultSpendIntent {
                spendIntent = intent
            }
        }
    }

    private func saveTransaction() {
        guard let accountID = selectedAccountID else { return }
        guard let amountMinor = try? Money.parseMinorUnits(amountText.trimmingCharacters(in: .whitespacesAndNewlines)),
              amountMinor > 0 else {
            errorMessage = "请输入大于 0 的有效金额。"
            return
        }
        isSaving = true
        defer { isSaving = false }

        do {
            let occurredMs = Int64((occurredAt.timeIntervalSince1970 * 1000).rounded())
            let cleanMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
            let txID: UUID

            if kind == .income {
                let tx = try environment.transactionRepository.createIncome(
                    CreateIncomeInput(
                        ledgerID: environment.activeLedgerID,
                        accountID: accountID,
                        categoryID: selectedCategoryID,
                        amountMinor: amountMinor,
                        occurredAtMs: occurredMs,
                        merchant: cleanMerchant.isEmpty ? nil : cleanMerchant,
                        note: cleanNote.isEmpty ? nil : cleanNote,
                        actorID: environment.localUserID
                    )
                )
                txID = tx.id
            } else {
                var builtSplits: [SplitInput] = []
                if splitLines.count >= 2 {
                    let fallbackCategory = selectedCategoryID ?? expenseCategories.first?.id
                    guard let fallbackCategory else {
                        errorMessage = "拆单入账需要至少一个支出分类。"
                        return
                    }
                    var splitTotal: Int64 = 0
                    for line in splitLines {
                        guard let lineMinor = try? Money.parseMinorUnits(line.amountText.trimmingCharacters(in: .whitespacesAndNewlines)),
                              lineMinor > 0 else {
                            errorMessage = "请检查拆单明细中的每项金额是否大于 0。"
                            return
                        }
                        let cleanItem = line.itemName.trimmingCharacters(in: .whitespacesAndNewlines)
                        builtSplits.append(
                            SplitInput(
                                categoryID: line.categoryID ?? fallbackCategory,
                                amountMinor: lineMinor,
                                note: cleanItem.isEmpty ? nil : cleanItem
                            )
                        )
                        splitTotal += lineMinor
                    }
                    guard splitTotal == amountMinor else {
                        errorMessage = "拆单明细合计（\(Money.format(splitTotal, currencyCode: "CNY"))）与总金额不一致，请点击「按明细更新总额」或调整金额。"
                        return
                    }
                }

                let created = try environment.transactionRepository.createExpense(
                    CreateExpenseInput(
                        ledgerID: environment.activeLedgerID,
                        accountID: accountID,
                        categoryID: builtSplits.isEmpty ? selectedCategoryID : nil,
                        amountMinor: amountMinor,
                        splits: builtSplits,
                        occurredAtMs: occurredMs,
                        merchant: cleanMerchant.isEmpty ? nil : cleanMerchant,
                        note: cleanNote.isEmpty ? nil : cleanNote,
                        spendIntent: spendIntent,
                        actorID: environment.localUserID
                    )
                )
                txID = created.id
                environment.lastUsedAccountID = accountID
                _ = try? environment.spendReflectionRepository.enqueueIfEligible(
                    transactionID: created.id,
                    thresholdMinor: environment.reflectionThresholdMinor
                )
            }

            if saveImageAsAttachment, let capturedImage {
                let saved = try AttachmentStorage.saveCompressedJPEG(
                    image: capturedImage,
                    in: environment.attachmentsDirectoryURL
                )
                _ = try environment.attachmentRepository.addAttachment(
                    ledgerID: environment.activeLedgerID,
                    transactionID: txID,
                    fileName: saved.fileName,
                    byteSize: saved.byteSize
                )
            }

            environment.notifyMutation()
            onSaved?()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
