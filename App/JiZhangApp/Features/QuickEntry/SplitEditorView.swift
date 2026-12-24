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

    @State private var validationMessage: String?

    private var allocatedMinor: Int64 {
        drafts.reduce(Int64(0)) { partial, draft in
            partial + (parseMinor(draft.amountText) ?? 0)
        }
    }

    private var totalReimbursableMinor: Int64 {
        drafts.reduce(Int64(0)) { partial, draft in
            partial + (parseMinor(draft.reimbursableText) ?? 0)
        }
    }

    private var remainingMinor: Int64 {
        totalAmountMinor - allocatedMinor
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        summaryMetric(title: "总金额", value: Money.format(totalAmountMinor, currencyCode: currencyCode), color: .primary)
                        Spacer()
                        summaryMetric(title: "已分配", value: Money.format(allocatedMinor, currencyCode: currencyCode), color: .secondary)
                        Spacer()
                        summaryMetric(
                            title: remainingMinor >= 0 ? "待分配" : "超出",
                            value: Money.format(remainingMinor.magnitude == 0 ? 0 : remainingMinor, currencyCode: currencyCode),
                            color: remainingMinor == 0 ? .green : (remainingMinor > 0 ? .orange : .red)
                        )
                    }
                    .padding(.vertical, 4)

                    if totalReimbursableMinor > 0 {
                        HStack {
                            Label("拆单待报销合计", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(Money.format(totalReimbursableMinor, currencyCode: currencyCode))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section("明细行") {
                    ForEach($drafts) { $draft in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Picker("分类", selection: $draft.categoryID) {
                                    Text("选择分类").tag(UUID?.none)
                                    ForEach(categories) { category in
                                        Text(category.name).tag(UUID?.some(category.id))
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)

                                Spacer()

                                if remainingMinor > 0 {
                                    Button("填入剩余") {
                                        let current = parseMinor(draft.amountText) ?? 0
                                        draft.amountText = plainAmountString(from: current + remainingMinor)
                                    }
                                    .font(.caption.weight(.medium))
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }

                                if drafts.count > 1 {
                                    Button(role: .destructive) {
                                        drafts.removeAll { $0.id == draft.id }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.borderless)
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
                        .padding(.vertical, 4)
                    }

                    Button {
                        drafts.append(
                            SplitDraft(
                                categoryID: categories.first?.id,
                                amountText: remainingMinor > 0 ? plainAmountString(from: remainingMinor) : ""
                            )
                        )
                    } label: {
                        Label("添加拆单行", systemImage: "plus.circle.fill")
                    }
                }

                if let validationMessage {
                    Section {
                        Text(validationMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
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
                            dismiss()
                        }
                    }
                }
            }
        }
        .onAppear {
            if drafts.isEmpty {
                drafts = [
                    SplitDraft(
                        categoryID: categories.first?.id,
                        amountText: totalAmountMinor > 0 ? plainAmountString(from: totalAmountMinor) : ""
                    ),
                    SplitDraft(categoryID: categories.dropFirst().first?.id ?? categories.first?.id)
                ]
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
        guard !drafts.isEmpty else { return nil }
        var sum: Int64 = 0
        for (index, draft) in drafts.enumerated() {
            guard draft.categoryID != nil else {
                return "第 \(index + 1) 行请选择分类"
            }
            guard let amount = parseMinor(draft.amountText), amount > 0 else {
                return "第 \(index + 1) 行金额须大于 0"
            }
            let reimbText = draft.reimbursableText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reimbText.isEmpty {
                guard let reimb = parseMinor(reimbText), reimb >= 0 else {
                    return "第 \(index + 1) 行待报销金额格式不正确"
                }
                guard reimb <= amount else {
                    return "第 \(index + 1) 行待报销金额不能大于该行金额"
                }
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

    private func parseMinor(_ raw: String) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try? Money.parseMinorUnits(trimmed)
    }

    private func plainAmountString(from minorUnits: Int64) -> String {
        let sign = minorUnits < 0 ? "-" : ""
        let magnitude = minorUnits.magnitude
        let major = magnitude / 100
        let minor = magnitude % 100
        return "\(sign)\(major).\(minor < 10 ? "0\(minor)" : "\(minor)")"
    }
}
