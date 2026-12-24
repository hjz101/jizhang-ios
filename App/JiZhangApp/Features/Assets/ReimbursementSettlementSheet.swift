import LedgerCore
import SwiftUI

struct ReimbursementSettlementSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let currencyCode: String
    let onMutated: (() -> Void)?

    @State private var pendingItems: [PendingReimbursementItem] = []
    @State private var regularAccounts: [Account] = []
    @State private var selectedIDs: Set<UUID> = []
    @State private var amountTexts: [UUID: String] = [:]
    @State private var targetAccountID: UUID?
    @State private var occurredAt: Date = Date()
    @State private var note: String = ""

    @State private var pendingWriteOffItem: PendingReimbursementItem?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var selectedTotalMinor: Int64 {
        var total: Int64 = 0
        for item in pendingItems where selectedIDs.contains(item.id) {
            if let text = amountTexts[item.id], let parsed = try? Money.parseMinorUnits(text), parsed > 0 {
                let (next, overflow) = total.addingReportingOverflow(parsed)
                if !overflow { total = next }
            }
        }
        return total
    }

    var body: some View {
        NavigationStack {
            List {
                if let statusMessage {
                    Section {
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.green)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if pendingItems.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "暂无待报销项目",
                            systemImage: "checkmark.seal",
                            description: Text("所有垫付/代付费用均已结清。")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                } else {
                    Section("入账设置") {
                        if regularAccounts.isEmpty {
                            Text("请先在「资产」中创建一个收款账户后再核销。")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        } else {
                            Picker("报销入账账户", selection: $targetAccountID) {
                                ForEach(regularAccounts) { account in
                                    Text(account.name).tag(Optional(account.id))
                                }
                            }
                        }

                        DatePicker("到账日期", selection: $occurredAt, displayedComponents: [.date])
                        TextField("备注（选填）", text: $note)
                    }

                    Section {
                        ForEach(pendingItems) { item in
                            pendingItemRow(item)
                        }
                    } header: {
                        HStack {
                            Text("选择核销项目（已选 \(selectedIDs.count) 笔）")
                            Spacer()
                            Button(selectedIDs.count == pendingItems.count ? "全不选" : "全选") {
                                if selectedIDs.count == pendingItems.count {
                                    selectedIDs.removeAll()
                                } else {
                                    selectedIDs = Set(pendingItems.map(\.id))
                                }
                            }
                            .font(.caption)
                            .textCase(nil)
                        }
                    }

                    Section {
                        LabeledContent("本次合计核销") {
                            Text(Money.format(selectedTotalMinor, currencyCode: currencyCode))
                                .font(.headline.weight(.semibold))
                                .monospacedDigit()
                        }

                        Button {
                            settleSelected()
                        } label: {
                            Text("确认批量核销")
                                .frame(maxWidth: .infinity)
                                .fontWeight(.semibold)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedIDs.isEmpty || targetAccountID == nil)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("待报销核销")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert(
                "剩余转个人支出",
                isPresented: Binding(
                    get: { pendingWriteOffItem != nil },
                    set: { if !$0 { pendingWriteOffItem = nil } }
                ),
                presenting: pendingWriteOffItem
            ) { item in
                Button("取消", role: .cancel) {
                    pendingWriteOffItem = nil
                }
                Button("确认转个人支出", role: .destructive) {
                    pendingWriteOffItem = nil
                    writeOff(item)
                }
            } message: { item in
                Text("将「\(item.expense.merchant ?? item.expense.note ?? "该笔垫付")」剩余待报销金额 \(Money.format(item.pendingMinor, currencyCode: currencyCode)) 转为个人实际支出，无法通过报销再核销。")
            }
            .onAppear {
                loadData()
            }
        }
    }

    private func pendingItemRow(_ item: PendingReimbursementItem) -> some View {
        let isSelected = selectedIDs.contains(item.id)
        let title = item.expense.merchant ?? item.expense.note ?? "垫付支出"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Button {
                    if isSelected {
                        selectedIDs.remove(item.id)
                    } else {
                        selectedIDs.insert(item.id)
                    }
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSelected ? "取消选择\(title)" : "选择\(title)")

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text("\(formatShortDateCN(item.expense.occurredAt)) · 待报销 \(Money.format(item.pendingMinor, currencyCode: currencyCode))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("转个人支出") {
                    pendingWriteOffItem = item
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.orange)
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            if isSelected {
                HStack {
                    Text("本次核销金额")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    TextField(
                        plainMinorString(item.pendingMinor),
                        text: Binding(
                            get: { amountTexts[item.id] ?? plainMinorString(item.pendingMinor) },
                            set: { amountTexts[item.id] = $0 }
                        )
                    )
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(maxWidth: 120)
                }
                .padding(.leading, 32)
            }
        }
        .padding(.vertical, 4)
    }

    private func loadData() {
        do {
            pendingItems = try environment.transactionRepository.listPendingReimbursements(ledgerID: ledgerID)
            let accounts = try environment.accountRepository.listAccountBalances(ledgerID: ledgerID)
                .map(\.account)
                .filter { !$0.isArchived && $0.type != .receivable }
            regularAccounts = accounts
            if let current = targetAccountID, accounts.contains(where: { $0.id == current }) {
                targetAccountID = current
            } else {
                targetAccountID = accounts.first(where: { $0.type == .debitCard })?.id ?? accounts.first?.id
            }

            let validIDs = Set(pendingItems.map(\.id))
            selectedIDs = selectedIDs.intersection(validIDs)
            var nextAmounts: [UUID: String] = [:]
            for item in pendingItems {
                nextAmounts[item.id] = amountTexts[item.id] ?? plainMinorString(item.pendingMinor)
            }
            amountTexts = nextAmounts
            errorMessage = nil
        } catch {
            statusMessage = nil
            errorMessage = friendlyAppError(error)
        }
    }

    private func settleSelected() {
        do {
            guard let targetAccountID else {
                statusMessage = nil
                errorMessage = "请选择报销入账账户"
                return
            }
            var allocations: [ReimbursementAllocationInput] = []
            for item in pendingItems where selectedIDs.contains(item.id) {
                let raw = amountTexts[item.id] ?? plainMinorString(item.pendingMinor)
                let minor = try Money.parseMinorUnits(raw)
                guard minor > 0 else {
                    statusMessage = nil
                    errorMessage = "核销金额必须大于 0"
                    return
                }
                guard minor <= item.pendingMinor else {
                    statusMessage = nil
                    errorMessage = "「\(item.expense.merchant ?? item.expense.note ?? "垫付")」核销金额超过待报销余额"
                    return
                }
                allocations.append(ReimbursementAllocationInput(expenseID: item.id, settledMinor: minor))
            }

            guard !allocations.isEmpty else {
                statusMessage = nil
                errorMessage = "请至少选择一笔待报销项目"
                return
            }

            let occurredAtMs = Int64((occurredAt.timeIntervalSince1970 * 1000).rounded())
            _ = try environment.transactionRepository.settleReimbursements(
                SettleReimbursementsInput(
                    ledgerID: ledgerID,
                    accountID: targetAccountID,
                    allocations: allocations,
                    occurredAtMs: occurredAtMs,
                    note: note.nonEmpty,
                    actorID: environment.localUserID
                )
            )
            environment.notifyMutation()
            onMutated?()
            statusMessage = "已成功核销 \(allocations.count) 笔报销"
            note = ""
            selectedIDs.removeAll()
            for allocation in allocations {
                amountTexts.removeValue(forKey: allocation.expenseID)
            }
            loadData()
        } catch {
            statusMessage = nil
            errorMessage = friendlyAppError(error)
        }
    }

    private func writeOff(_ item: PendingReimbursementItem) {
        do {
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
            let writtenOffAtMs = max(nowMs, item.expense.occurredAt)
            _ = try environment.transactionRepository.writeOffReimbursement(
                expenseID: item.id,
                amountMinor: nil,
                writtenOffAtMs: writtenOffAtMs,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            onMutated?()
            statusMessage = "已将剩余待报销金额转为个人支出"
            loadData()
        } catch {
            statusMessage = nil
            errorMessage = friendlyAppError(error)
        }
    }
}
