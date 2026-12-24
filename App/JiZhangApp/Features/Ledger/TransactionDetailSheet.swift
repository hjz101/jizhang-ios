import LedgerCore
import SwiftUI

struct TransactionDetailSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let detail: TransactionDetail
    let categoriesByID: [UUID: LedgerCore.Category]
    let accountsByID: [UUID: Account]
    let onRequestRefund: (TransactionDetail) -> Void
    let onRequestReimbursement: (UUID) -> Void
    let onMutated: () -> Void

    @State private var isConfirmingDelete = false
    @State private var isConfirmingWriteOff = false
    @State private var errorMessage: String?

    private var tx: LedgerCore.Transaction { detail.transaction }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 8) {
                        Text(headerTitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)

                        Text(heroAmountText)
                            .font(.system(.largeTitle, design: .rounded).weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(tx.kind == .expense ? Color.primary : Color.green)

                        if detail.totalRefundedMinor > 0 {
                            Text("已退 \(Money.format(detail.totalRefundedMinor, currencyCode: tx.currencyCode)) · 净付 \(Money.format(detail.netPaidMinor, currencyCode: tx.currencyCode))")
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(.teal)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }

                Section("基本信息") {
                    infoRow("类型", value: kindLabel)
                    infoRow("账户", value: accountsByID[tx.accountID]?.name ?? "账户")
                    if let counterpartyID = tx.counterpartyAccountID {
                        infoRow("对方账户", value: accountsByID[counterpartyID]?.name ?? "账户")
                    }
                    if tx.feeMinor > 0 {
                        infoRow("手续费", value: Money.format(tx.feeMinor, currencyCode: tx.currencyCode))
                    }
                    infoRow("时间", value: Self.formatFullDate(tx.occurredAt))
                    if let merchant = tx.merchant?.nonEmpty {
                        infoRow("商户", value: merchant)
                    }
                    if let note = tx.note?.nonEmpty {
                        infoRow("备注", value: note)
                    }
                }

                if !detail.splits.isEmpty {
                    Section("拆单明细（\(detail.splits.count) 项）") {
                        ForEach(detail.splits) { split in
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
                        }
                    }
                }

                if tx.kind == .expense && tx.reimbursableMinor > 0 {
                    Section("报销状态") {
                        infoRow("状态", value: reimbursementStatusLabel)
                        infoRow("应报销总额", value: Money.format(tx.reimbursableMinor, currencyCode: tx.currencyCode))
                        infoRow("已核销", value: Money.format(tx.reimbursedMinor, currencyCode: tx.currencyCode))
                        if detail.totalRefundReimbursableOffsetMinor > 0 {
                            infoRow("退款抵扣", value: Money.format(detail.totalRefundReimbursableOffsetMinor, currencyCode: tx.currencyCode))
                        }
                        if tx.writtenOffMinor > 0 {
                            infoRow("已转个人支出", value: Money.format(tx.writtenOffMinor, currencyCode: tx.currencyCode))
                        }
                        infoRow("剩余待报销", value: Money.format(detail.pendingReimbursableMinor, currencyCode: tx.currencyCode))
                    }
                }

                if !detail.refunds.isEmpty {
                    Section("关联退款（\(detail.refunds.count) 笔）") {
                        ForEach(detail.refunds) { refund in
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
                        }
                    }
                }

                Section("操作") {
                    if tx.kind == .expense {
                        Button {
                            onRequestRefund(detail)
                        } label: {
                            Label("发起退款", systemImage: "arrow.uturn.backward")
                        }

                        if detail.pendingReimbursableMinor > 0 {
                            Button {
                                onRequestReimbursement(tx.id)
                            } label: {
                                Label("核销报销", systemImage: "checkmark.seal")
                            }

                            Button {
                                isConfirmingWriteOff = true
                            } label: {
                                Label("剩余转个人支出", systemImage: "person.badge.minus")
                                    .foregroundStyle(.orange)
                            }
                        }
                    }

                    Button(role: .destructive) {
                        isConfirmingDelete = true
                    } label: {
                        Label("删除记录", systemImage: "trash")
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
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
        }
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
        }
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
