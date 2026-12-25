import LedgerCore
import PhotosUI
import SwiftUI
import UIKit

struct TransactionDetailSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let detail: TransactionDetail
    let categoriesByID: [UUID: LedgerCore.Category]
    let accountsByID: [UUID: Account]
    var lifeRate: LifeHoursReferenceRate? = nil
    let onRequestEdit: (TransactionDetail) -> Void
    let onRequestEditSalary: (UUID) -> Void
    let onRequestRefund: (TransactionDetail) -> Void
    let onRequestReimbursement: (UUID) -> Void
    let onMutated: () -> Void

    @State private var isConfirmingDelete = false
    @State private var isConfirmingWriteOff = false
    @State private var reflection: SpendReflection?
    @State private var reflectionHapticTrigger: Int = 0
    @State private var attachments: [TransactionAttachment] = []
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showCameraPicker = false
    @State private var previewImage: UIImage?
    @State private var errorMessage: String?

    private var tx: LedgerCore.Transaction { detail.transaction }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    VStack(spacing: 14) {
                        heroCard

                        if tx.kind == .expense {
                            reflectionCard
                        }

                        infoCard

                        attachmentsCard

                        if !detail.splits.isEmpty {
                            splitsCard
                        }

                        if tx.kind == .expense && tx.reimbursableMinor > 0 {
                            reimbursementCard
                        }

                        if !detail.refunds.isEmpty {
                            refundsCard
                        }

                        actionsCard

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
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("流水详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("确认删除", isPresented: $isConfirmingDelete) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    deleteTransaction()
                }
            } message: {
                if tx.kind == .salaryCredit && tx.salaryRecordID != nil {
                    Text("删除后将移除本月整条工资单记录（含关联公积金入账），并同步更新账户余额。")
                } else {
                    Text("删除后将从账本统计中移除，并同步更新账户余额。")
                }
            }
            .alert("剩余待报销转个人支出", isPresented: $isConfirmingWriteOff) {
                Button("取消", role: .cancel) {}
                Button("确认转个人") {
                    writeOffRemaining()
                }
            } message: {
                Text("将剩余 \(Money.format(detail.pendingReimbursableMinor, currencyCode: tx.currencyCode)) 待报销金额计入个人支出。")
            }
            .onAppear {
                loadReflection()
                loadAttachments()
            }
            .sheet(isPresented: $showCameraPicker) {
                CameraImagePicker { image in
                    saveAttachmentImage(image)
                }
                .ignoresSafeArea()
            }
            .sheet(
                isPresented: Binding(
                    get: { previewImage != nil },
                    set: { if !$0 { previewImage = nil } }
                )
            ) {
                if let previewImage {
                    NavigationStack {
                        ZStack {
                            Color.black.ignoresSafeArea()
                            Image(uiImage: previewImage)
                                .resizable()
                                .scaledToFit()
                        }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { self.previewImage = nil }
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        saveAttachmentImage(image)
                    }
                    selectedPhotoItem = nil
                }
            }
            .sensoryFeedback(.impact(flexibility: .soft), trigger: reflectionHapticTrigger)
        }
    }

    private var heroLifeHoursText: String? {
        guard tx.kind == .expense, let rate = lifeRate else { return nil }
        let netMinor = max(0, detail.netPaidMinor)
        guard netMinor > 0,
              let mins = LifeHoursFormatter.minutes(forAmountMinor: netMinor, hourlyRateMinor: rate.hourlyRateMinor) else {
            return nil
        }
        return "折合工时 ≈ \(LifeHoursFormatter.format(minutes: mins, dailyStandardMinutes: rate.dailyStandardMinutes))"
    }

    private var heroCard: some View {
        VStack(spacing: 8) {
            Text(headerTitle)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.white.opacity(0.84))

            Text(heroAmountText)
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            if let lifeText = heroLifeHoursText {
                HStack(spacing: 4) {
                    Image(systemName: "clock.fill")
                        .font(.caption2)
                    Text(lifeText)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(Color.white.opacity(0.94))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.20)))
            }

            if detail.totalRefundedMinor > 0 {
                Text("已退 \(Money.format(detail.totalRefundedMinor, currencyCode: tx.currencyCode)) · 净付 \(Money.format(detail.netPaidMinor, currencyCode: tx.currencyCode))")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.18)))
            }
        }
        .frame(maxWidth: .infinity)
        .liquidGlassHeroCard(padding: 20, cornerRadius: 24)
    }

    private var reflectionCard: some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let currentVerdict = reflection?.verdict

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("7 天消费复盘", systemImage: "arrow.uturn.left.circle.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let verdict = currentVerdict {
                    Text("已评：\(verdict.displayName)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(verdict == .worthIt ? incomeColor : (verdict == .regret ? expenseColor : .secondary))
                } else if let reflection, !reflection.isDismissed {
                    Text("已加入回访提醒")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(accent)
                }
            }

            HStack(spacing: 8) {
                detailVerdictButton(title: "值回票价", systemImage: "hand.thumbsup.fill", verdict: .worthIt, tint: incomeColor, isSelected: currentVerdict == .worthIt)
                detailVerdictButton(title: "一般", systemImage: "minus.circle", verdict: .neutral, tint: .secondary, isSelected: currentVerdict == .neutral)
                detailVerdictButton(title: "后悔了", systemImage: "hand.thumbsdown.fill", verdict: .regret, tint: expenseColor, isSelected: currentVerdict == .regret)
            }

            if currentVerdict == nil && (reflection == nil || reflection?.isDismissed == true) {
                Button {
                    enqueueManualReflection()
                } label: {
                    Label("加入 7 天后提醒我复盘这笔消费", systemImage: "bell.badge")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            Capsule()
                                .fill(accent.opacity(colorScheme == .dark ? 0.20 : 0.10))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 22)
    }

    private func detailVerdictButton(
        title: String,
        systemImage: String,
        verdict: ReflectionVerdict,
        tint: Color,
        isSelected: Bool
    ) -> some View {
        Button {
            submitVerdict(verdict)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? .white : tint)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(
                Capsule()
                    .fill(isSelected ? tint : tint.opacity(colorScheme == .dark ? 0.20 : 0.11))
            )
        }
        .buttonStyle(.plain)
    }

    private func loadReflection() {
        guard tx.kind == .expense else { return }
        reflection = try? environment.spendReflectionRepository.fetchReflection(transactionID: tx.id)
    }

    private func submitVerdict(_ verdict: ReflectionVerdict) {
        do {
            reflection = try environment.spendReflectionRepository.submitVerdict(
                transactionID: tx.id,
                verdict: verdict,
                note: reflection?.note
            )
            reflectionHapticTrigger &+= 1
            environment.notifyMutation()
            onMutated()
            let env = environment
            Task {
                await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: env)
            }
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private func enqueueManualReflection() {
        do {
            reflection = try environment.spendReflectionRepository.enqueueManual(transactionID: tx.id)
            reflectionHapticTrigger &+= 1
            environment.notifyMutation()
            onMutated()
            let env = environment
            Task {
                await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: env)
            }
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "基本信息")
            VStack(spacing: 0) {
                infoRow("类型", value: kindLabel)
                Divider().padding(.leading, 14)
                infoRow("账户", value: accountsByID[tx.accountID]?.name ?? "账户")
                if let counterpartyID = tx.counterpartyAccountID {
                    Divider().padding(.leading, 14)
                    infoRow("对方账户", value: accountsByID[counterpartyID]?.name ?? "账户")
                }
                if tx.feeMinor > 0 {
                    Divider().padding(.leading, 14)
                    infoRow("手续费", value: Money.format(tx.feeMinor, currencyCode: tx.currencyCode))
                }
                Divider().padding(.leading, 14)
                infoRow("时间", value: Self.formatFullDate(tx.occurredAt))
                if let intent = tx.spendIntent {
                    Divider().padding(.leading, 14)
                    infoRow("消费意图", value: intent.displayName)
                }
                if let merchant = tx.merchant?.nonEmpty {
                    Divider().padding(.leading, 14)
                    infoRow("商户", value: merchant)
                }
                if let note = tx.note?.nonEmpty {
                    Divider().padding(.leading, 14)
                    infoRow("备注", value: note)
                }
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private var splitsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "拆单明细（\(detail.splits.count) 项）")
            VStack(spacing: 0) {
                ForEach(Array(detail.splits.enumerated()), id: \.element.id) { index, split in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(categoriesByID[split.categoryID]?.name ?? "分类")
                                .font(.subheadline.weight(.medium))
                            if let note = split.note?.nonEmpty {
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if split.reimbursableMinor > 0 {
                                Text("待报销 \(Money.format(split.reimbursableMinor, currencyCode: tx.currencyCode))")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Text(Money.format(split.amountMinor, currencyCode: tx.currencyCode))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    if index < detail.splits.count - 1 {
                        Divider().padding(.leading, 14)
                    }
                }
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private var reimbursementCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "报销状态")
            VStack(spacing: 0) {
                infoRow("状态", value: reimbursementStatusLabel)
                Divider().padding(.leading, 14)
                infoRow("应报销总额", value: Money.format(tx.reimbursableMinor, currencyCode: tx.currencyCode))
                Divider().padding(.leading, 14)
                infoRow("已核销", value: Money.format(tx.reimbursedMinor, currencyCode: tx.currencyCode))
                if detail.totalRefundReimbursableOffsetMinor > 0 {
                    Divider().padding(.leading, 14)
                    infoRow("退款抵扣", value: Money.format(detail.totalRefundReimbursableOffsetMinor, currencyCode: tx.currencyCode))
                }
                if tx.writtenOffMinor > 0 {
                    Divider().padding(.leading, 14)
                    infoRow("已转个人支出", value: Money.format(tx.writtenOffMinor, currencyCode: tx.currencyCode))
                }
                Divider().padding(.leading, 14)
                infoRow("剩余待报销", value: Money.format(detail.pendingReimbursableMinor, currencyCode: tx.currencyCode))
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private var refundsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "关联退款（\(detail.refunds.count) 笔）")
            VStack(spacing: 0) {
                ForEach(Array(detail.refunds.enumerated()), id: \.element.id) { index, refund in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.formatFullDate(refund.occurredAt))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let note = refund.note?.nonEmpty {
                                Text(note)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            if refund.refundReimbursableOffsetMinor > 0 {
                                Text("抵扣待报销 \(Money.format(refund.refundReimbursableOffsetMinor, currencyCode: refund.currencyCode))")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Text("+\(Money.format(refund.amountMinor, currencyCode: refund.currencyCode))")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.teal)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    if index < detail.refunds.count - 1 {
                        Divider().padding(.leading, 14)
                    }
                }
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private var actionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "操作")
            VStack(spacing: 0) {
                if tx.kind == .salaryCredit {
                    if let recordID = tx.salaryRecordID {
                        actionRow(title: "编辑工资条", systemImage: "pencil", tint: environment.themeAccent.accentColor(for: colorScheme)) {
                            onRequestEditSalary(recordID)
                        }
                        Divider().padding(.leading, 14)
                    }
                } else if tx.kind == .reimbursementSettlement {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("报销核销单不支持直接修改金额，如需调整请删除后重新核销")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    Divider().padding(.leading, 14)
                } else {
                    actionRow(title: "编辑记录", systemImage: "pencil", tint: environment.themeAccent.accentColor(for: colorScheme)) {
                        onRequestEdit(detail)
                    }
                    Divider().padding(.leading, 14)
                }

                if tx.kind == .expense || tx.kind == .income || tx.kind == .transfer {
                    actionRow(title: "再记一笔（复制为今日）", systemImage: "doc.on.doc", tint: environment.themeAccent.accentColor(for: colorScheme)) {
                        duplicateAsToday()
                    }
                    Divider().padding(.leading, 14)
                }

                if tx.kind == .expense {
                    actionRow(title: "发起退款", systemImage: "arrow.uturn.backward", tint: environment.themeAccent.accentColor(for: colorScheme)) {
                        onRequestRefund(detail)
                    }
                    Divider().padding(.leading, 14)

                    if detail.pendingReimbursableMinor > 0 {
                        actionRow(title: "核销报销", systemImage: "checkmark.seal", tint: environment.themeAccent.incomeColor(for: colorScheme)) {
                            onRequestReimbursement(tx.id)
                        }
                        Divider().padding(.leading, 14)

                        actionRow(title: "剩余转个人支出", systemImage: "person.badge.minus", tint: .orange) {
                            isConfirmingWriteOff = true
                        }
                        Divider().padding(.leading, 14)
                    }
                }

                actionRow(title: "删除记录", systemImage: "trash", tint: .red) {
                    isConfirmingDelete = true
                }
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private var attachmentsCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let canAddMore = attachments.count < AttachmentRepository.maxAttachmentsPerTransaction

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("小票 / 凭证附件（\(attachments.count)/\(AttachmentRepository.maxAttachmentsPerTransaction)）", systemImage: "photo.stack")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if canAddMore {
                    HStack(spacing: 8) {
                        if CameraImagePicker.isCameraAvailable {
                            Button {
                                showCameraPicker = true
                            } label: {
                                Label("拍照", systemImage: "camera")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(accent)
                            }
                            .buttonStyle(.plain)
                        }
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Label("相册", systemImage: "plus.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let origMinor = tx.originalAmountMinor, let origCode = tx.originalCurrencyCode {
                HStack {
                    Text("原币金额")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(origCode) \(Money.format(origMinor, currencyCode: origCode))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.indigo)
                }
                Divider().opacity(0.45)
            }

            if !tx.decodedTags.isEmpty {
                HStack(spacing: 6) {
                    Text("标签")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    ForEach(tx.decodedTags, id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.teal)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.teal.opacity(0.14)))
                    }
                }
                Divider().opacity(0.45)
            }

            if attachments.isEmpty {
                Text("可附加最多 3 张购物小票或发票照片，仅存在本机并随备份包导出。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(attachments) { att in
                            if let image = AttachmentStorage.loadImage(fileName: att.fileName, in: environment.attachmentsDirectoryURL) {
                                ZStack(alignment: .topTrailing) {
                                    Button {
                                        previewImage = image
                                    } label: {
                                        Image(uiImage: image)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 84, height: 84)
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        deleteAttachment(att)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.white, .black.opacity(0.65))
                                    }
                                    .offset(x: 4, y: -4)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 22)
    }

    private func loadAttachments() {
        attachments = (try? environment.attachmentRepository.listAttachments(transactionID: tx.id)) ?? []
    }

    private func saveAttachmentImage(_ image: UIImage) {
        do {
            let saved = try AttachmentStorage.saveCompressedJPEG(
                image: image,
                in: environment.attachmentsDirectoryURL
            )
            _ = try environment.attachmentRepository.addAttachment(
                ledgerID: tx.ledgerID,
                transactionID: tx.id,
                fileName: saved.fileName,
                byteSize: saved.byteSize
            )
            environment.notifyMutation()
            loadAttachments()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func deleteAttachment(_ attachment: TransactionAttachment) {
        do {
            let removed = try environment.attachmentRepository.deleteAttachment(id: attachment.id)
            AttachmentStorage.deleteFile(fileName: removed.fileName, in: environment.attachmentsDirectoryURL)
            environment.notifyMutation()
            loadAttachments()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func actionRow(title: String, systemImage: String, tint: Color, action: @escaping () -> Void) -> some View {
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

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
    }

    private var headerTitle: String {
        if let merchant = tx.merchant?.nonEmpty { return merchant }
        if tx.isSplit { return "多笔拆单" }
        if let catID = tx.categoryID, let cat = categoriesByID[catID] { return cat.name }
        return kindLabel
    }

    private var heroAmountText: String {
        switch tx.kind {
        case .expense: "-\(Money.format(tx.amountMinor, currencyCode: tx.currencyCode))"
        case .income, .refund, .reimbursementSettlement, .salaryCredit:
            "+\(Money.format(tx.amountMinor, currencyCode: tx.currencyCode))"
        case .transfer: Money.format(tx.amountMinor, currencyCode: tx.currencyCode)
        case .balanceAdjustment:
            Money.format(tx.signedDeltaMinor ?? 0, currencyCode: tx.currencyCode, showSign: true)
        }
    }

    private var kindLabel: String {
        switch tx.kind {
        case .expense: "支出"
        case .income: "收入"
        case .transfer: "转账"
        case .refund: "退款"
        case .reimbursementSettlement: "报销核销"
        case .salaryCredit: tx.salaryComponent == .housingFund ? "公积金入账" : "工资入账"
        case .balanceAdjustment: tx.adjustmentSubtype == .valuationChange ? "估值变动" : "余额校准"
        }
    }

    private var reimbursementStatusLabel: String {
        switch tx.reimbursementStatus {
        case .pending: "待报销"
        case .partial: "部分核销"
        case .settled: "已核销"
        case .writtenOff: "已转个人"
        case .some(.none), nil: "无需报销"
        }
    }

    private func duplicateAsToday() {
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        do {
            switch tx.kind {
            case .expense:
                let splits = detail.splits.map {
                    SplitInput(
                        categoryID: $0.categoryID,
                        amountMinor: $0.amountMinor,
                        reimbursableMinor: $0.reimbursableMinor,
                        note: $0.note
                    )
                }
                let created = try environment.transactionRepository.createExpense(
                    CreateExpenseInput(
                        ledgerID: tx.ledgerID,
                        accountID: tx.accountID,
                        categoryID: tx.categoryID,
                        amountMinor: tx.amountMinor,
                        reimbursableMinor: splits.isEmpty ? tx.reimbursableMinor : 0,
                        splits: splits,
                        occurredAtMs: nowMs,
                        merchant: tx.merchant,
                        note: tx.note,
                        spendIntent: tx.spendIntent,
                        actorID: environment.localUserID
                    )
                )
                _ = try? environment.spendReflectionRepository.enqueueIfEligible(
                    transactionID: created.id,
                    thresholdMinor: environment.reflectionThresholdMinor
                )
            case .income:
                _ = try environment.transactionRepository.createIncome(
                    CreateIncomeInput(
                        ledgerID: tx.ledgerID,
                        accountID: tx.accountID,
                        categoryID: tx.categoryID,
                        amountMinor: tx.amountMinor,
                        occurredAtMs: nowMs,
                        merchant: tx.merchant,
                        note: tx.note,
                        actorID: environment.localUserID
                    )
                )
            case .transfer:
                guard let toID = tx.counterpartyAccountID else { return }
                _ = try environment.transactionRepository.createTransfer(
                    CreateTransferInput(
                        ledgerID: tx.ledgerID,
                        fromAccountID: tx.accountID,
                        toAccountID: toID,
                        amountMinor: tx.amountMinor,
                        feeMinor: tx.feeMinor,
                        occurredAtMs: nowMs,
                        note: tx.note,
                        actorID: environment.localUserID
                    )
                )
            default:
                return
            }
            reflectionHapticTrigger &+= 1
            environment.notifyMutation()
            onMutated()
            dismiss()
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private func writeOffRemaining() {
        do {
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
            _ = try environment.transactionRepository.writeOffReimbursement(
                expenseID: tx.id,
                amountMinor: nil,
                writtenOffAtMs: max(nowMs, tx.occurredAt),
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            onMutated()
            dismiss()
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private func deleteTransaction() {
        do {
            if tx.kind == .salaryCredit, let recordID = tx.salaryRecordID {
                try environment.salaryRepository.softDeleteSalarySlip(
                    recordID: recordID,
                    actorID: environment.localUserID
                )
            } else {
                try environment.transactionRepository.softDeleteTransaction(
                    id: tx.id,
                    actorID: environment.localUserID
                )
            }
            environment.notifyMutation()
            onMutated()
            dismiss()
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private static func formatFullDate(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter.string(from: date)
    }
}
