import LedgerCore
import SwiftUI

struct SplitDraft: Identifiable, Equatable {
    let id: UUID
    var categoryID: UUID?
    var amountText: String
    var reimbursableText: String
    var note: String

    init(
        id: UUID = UUID(),
        categoryID: UUID? = nil,
        amountText: String = "",
        reimbursableText: String = "",
        note: String = ""
    ) {
        self.id = id
        self.categoryID = categoryID
        self.amountText = amountText
        self.reimbursableText = reimbursableText
        self.note = note
    }
}

struct SplitEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let totalAmountMinor: Int64
    let categories: [LedgerCore.Category]
    let currencyCode: String
    @Binding var drafts: [SplitDraft]

    // Buffer edits locally so swipe-to-dismiss discards uncommitted changes.
    @State private var workingDrafts: [SplitDraft] = []
    @State private var validationMessage: String?

    private struct SplitTotals {
        let allocatedMinor: Int64
        let reimbursableMinor: Int64
        let remainingMinor: Int64
        let hasOverflow: Bool
    }

    private var totals: SplitTotals {
        var allocated: Int64 = 0
        var reimbursable: Int64 = 0
        var overflowed = false

        for draft in workingDrafts {
            if let amount = parseNonNegativeMinor(draft.amountText) {
                let (next, overflow) = allocated.addingReportingOverflow(amount)
                if overflow {
                    overflowed = true
                } else {
                    allocated = next
                }
            }
            if let reimb = parseNonNegativeMinor(draft.reimbursableText) {
                let (next, overflow) = reimbursable.addingReportingOverflow(reimb)
                if overflow {
                    overflowed = true
                } else {
                    reimbursable = next
                }
            }
        }

        let (remaining, remOverflow) = totalAmountMinor.subtractingReportingOverflow(allocated)
        if remOverflow {
            overflowed = true
        }

        return SplitTotals(
            allocatedMinor: allocated,
            reimbursableMinor: reimbursable,
            remainingMinor: remaining,
            hasOverflow: overflowed
        )
    }

    var body: some View {
        let currentTotals = totals

        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    LazyVStack(spacing: 14) {
                        VStack(spacing: 10) {
                            HStack {
                                summaryMetric(
                                    title: "总金额",
                                    value: Money.format(totalAmountMinor, currencyCode: currencyCode),
                                    color: .primary
                                )
                                Spacer()
                                summaryMetric(
                                    title: "已分配",
                                    value: currentTotals.hasOverflow
                                        ? "超出范围"
                                        : Money.format(currentTotals.allocatedMinor, currencyCode: currencyCode),
                                    color: currentTotals.hasOverflow ? .red : .secondary
                                )
                                Spacer()
                                if currentTotals.hasOverflow {
                                    summaryMetric(title: "待分配", value: "超出范围", color: .red)
                                } else if currentTotals.remainingMinor >= 0 {
                                    summaryMetric(
                                        title: "待分配",
                                        value: Money.format(currentTotals.remainingMinor, currencyCode: currencyCode),
                                        color: currentTotals.remainingMinor == 0 ? .green : .orange
                                    )
                                } else {
                                    summaryMetric(
                                        title: "超出",
                                        value: Money.format(Int64(clamping: currentTotals.remainingMinor.magnitude), currencyCode: currencyCode),
                                        color: .red
                                    )
                                }
                            }

                            if !currentTotals.hasOverflow && currentTotals.reimbursableMinor > 0 {
                                Divider().opacity(0.55)
                                HStack {
                                    Label("拆单待报销合计", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(Money.format(currentTotals.reimbursableMinor, currencyCode: currencyCode))
                                        .font(.caption.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        .cardContainerStyle(padding: 16, cornerRadius: 22)

                        VStack(alignment: .leading, spacing: 10) {
                            GlassSectionHeader(title: "明细行", trailing: "\(workingDrafts.count) 项")

                            ForEach($workingDrafts) { $draft in
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Picker("分类", selection: $draft.categoryID) {
                                            Text("选择分类").tag(UUID?.none)
                                            ForEach(categories) { category in
                                                Text(category.deletedAt == nil ? category.name : "\(category.name)（已删除）")
                                                    .tag(UUID?.some(category.id))
                                            }
                                        }
                                        .labelsHidden()
                                        .pickerStyle(.menu)

                                        Spacer()

                                        if !currentTotals.hasOverflow && currentTotals.remainingMinor > 0 {
                                            Button("填入剩余") {
                                                let current = parseNonNegativeMinor(draft.amountText) ?? 0
                                                let (filled, overflow) = current.addingReportingOverflow(currentTotals.remainingMinor)
                                                if !overflow {
                                                    draft.amountText = plainAmountString(from: filled)
                                                }
                                            }
                                            .font(.caption.weight(.medium))
                                            .buttonStyle(.bordered)
                                            .controlSize(.mini)
                                        }

                                        if workingDrafts.count > 1 {
                                            Button(role: .destructive) {
                                                workingDrafts.removeAll { $0.id == draft.id }
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.caption)
                                                    .foregroundStyle(.red)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }

                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("金额")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            TextField("0.00", text: $draft.amountText)
                                                .keyboardType(.decimalPad)
                                                .monospacedDigit()
                                                .textFieldStyle(.roundedBorder)
                                        }

                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("其中待报销/AA")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            TextField("可选", text: $draft.reimbursableText)
                                                .keyboardType(.decimalPad)
                                                .monospacedDigit()
                                                .textFieldStyle(.roundedBorder)
                                        }
                                    }

                                    TextField("备注（可选）", text: $draft.note)
                                        .font(.subheadline)
                                        .textFieldStyle(.roundedBorder)
                                }
                                .cardContainerStyle(padding: 14, cornerRadius: 20)
                            }

                            Button {
                                workingDrafts.append(
                                    SplitDraft(
                                        categoryID: categories.first?.id,
                                        amountText: !currentTotals.hasOverflow && currentTotals.remainingMinor > 0
                                            ? plainAmountString(from: currentTotals.remainingMinor)
                                            : ""
                                    )
                                )
                            } label: {
                                Label("添加拆单行", systemImage: "plus.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 46)
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .capsule)
                        }

                        if let validationMessage {
                            Text(validationMessage)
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
            .navigationTitle("拆单明细")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("清除拆单", role: .destructive) {
                        drafts = []
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") {
                        if let error = validateDrafts() {
                            validationMessage = error
                        } else {
                            validationMessage = nil
                            drafts = workingDrafts
                            dismiss()
                        }
                    }
                }
            }
        }
        .onAppear {
            if drafts.isEmpty {
                workingDrafts = [
                    SplitDraft(
                        categoryID: categories.first?.id,
                        amountText: totalAmountMinor > 0 ? plainAmountString(from: totalAmountMinor) : ""
                    ),
                    SplitDraft(categoryID: categories.dropFirst().first?.id ?? categories.first?.id)
                ]
            } else {
                workingDrafts = drafts
            }
        }
    }

    private func summaryMetric(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
        }
    }

    private func validateDrafts() -> String? {
        guard !workingDrafts.isEmpty else { return nil }
        var sum: Int64 = 0
        var reimbSum: Int64 = 0
        for (index, draft) in workingDrafts.enumerated() {
            guard draft.categoryID != nil else {
                return "第 \(index + 1) 行请选择分类"
            }
            guard let amount = parseNonNegativeMinor(draft.amountText), amount > 0 else {
                return "第 \(index + 1) 行金额须大于 0"
            }
            let reimbText = draft.reimbursableText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reimbText.isEmpty {
                guard let reimb = parseNonNegativeMinor(reimbText) else {
                    return "第 \(index + 1) 行待报销金额格式不正确"
                }
                guard reimb <= amount else {
                    return "第 \(index + 1) 行待报销金额不能大于该行金额"
                }
                let (nextReimb, reimbOverflow) = reimbSum.addingReportingOverflow(reimb)
                guard !reimbOverflow else {
                    return "拆单待报销合计超出范围"
                }
                reimbSum = nextReimb
            }
            let (next, overflow) = sum.addingReportingOverflow(amount)
            guard !overflow else {
                return "拆单金额合计超出范围"
            }
            sum = next
        }
        guard sum == totalAmountMinor else {
            return "拆单合计须等于总金额 \(Money.format(totalAmountMinor, currencyCode: currencyCode))"
        }
        return nil
    }

    private func parseNonNegativeMinor(_ raw: String) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let value = try? Money.parseMinorUnits(trimmed),
              value >= 0 else {
            return nil
        }
        return value
    }

    private func plainAmountString(from minorUnits: Int64) -> String {
        let sign = minorUnits < 0 ? "-" : ""
        let magnitude = minorUnits.magnitude
        let major = magnitude / 100
        let minor = magnitude % 100
        return "\(sign)\(major).\(minor < 10 ? "0\(minor)" : "\(minor)")"
    }
}
