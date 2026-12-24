import LedgerCore
import SwiftUI

struct LedgerTabView: View {
    @Environment(AppEnvironment.self) private var environment

    let onOpenQuickEntry: (EntryMode, TransactionDetail?, UUID?) -> Void

    @State private var selectedYear: Int
    @State private var selectedMonth: Int

    @State private var activeLedger: Ledger?
    @State private var summary: MonthlySummary?
    @State private var budgetPace: BudgetPace?
    @State private var needsSalarySlip: Bool = false
    @State private var transactions: [TransactionDetail] = []
    @State private var categoriesByID: [UUID: LedgerCore.Category] = [:]
    @State private var accountsByID: [UUID: Account] = [:]

    @State private var inspectedDetail: TransactionDetail?
    @State private var pendingQuickEntry: (EntryMode, TransactionDetail?, UUID?)?
    @State private var pendingSalaryDeleteDetail: TransactionDetail?
    @State private var errorMessage: String?

    private static let gregorianCalendar = Calendar(identifier: .gregorian)

    init(onOpenQuickEntry: @escaping (EntryMode, TransactionDetail?, UUID?) -> Void) {
        self.onOpenQuickEntry = onOpenQuickEntry
        let comps = Self.gregorianCalendar.dateComponents([.year, .month], from: Date())
        _selectedYear = State(initialValue: comps.year ?? 2026)
        _selectedMonth = State(initialValue: comps.month ?? 1)
    }

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    private struct DayGroup: Identifiable {
        let id: String
        let title: String
        let items: [TransactionDetail]
        let netExpenseMinor: Int64
    }

    private var dayGroups: [DayGroup] {
        let calendar = Self.gregorianCalendar
        var grouped: [String: [TransactionDetail]] = [:]
        var orderedKeys: [String] = []

        for detail in transactions {
            let date = Date(timeIntervalSince1970: TimeInterval(detail.transaction.occurredAt) / 1000)
            let comps = calendar.dateComponents([.year, .month, .day], from: date)
            let key = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
            if grouped[key] == nil {
                orderedKeys.append(key)
            }
            grouped[key, default: []].append(detail)
        }

        return orderedKeys.map { key in
            let items = grouped[key] ?? []
            let title = Self.dayHeaderTitle(for: key, items: items)
            let expenseSum = items.reduce(Int64(0)) { partial, detail in
                guard detail.transaction.kind == .expense else { return partial }
                let personal = detail.netPaidMinor - detail.pendingReimbursableMinor - detail.transaction.reimbursedMinor
                return partial + max(0, personal)
            }
            return DayGroup(id: key, title: title, items: items, netExpenseMinor: expenseSum)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    monthSwitcher
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    if let summary {
                        MonthlySummaryCard(
                            summary: summary,
                            budgetPace: budgetPace,
                            currencyCode: currencyCode
                        )
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    if needsSalarySlip {
                        salaryBanner
                            .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 8, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .cardContainerStyle(padding: 12)
                            .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 8, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }

                if dayGroups.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "本月暂无记录",
                            systemImage: "tray",
                            description: Text("轻点右下角「+」开始记录第一笔收支。")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                } else {
                    ForEach(dayGroups) { group in
                        Section {
                            ForEach(group.items) { detail in
                                TransactionRowView(
                                    detail: detail,
                                    categoriesByID: categoriesByID,
                                    accountsByID: accountsByID
                                )
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color(.secondarySystemGroupedBackground))
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    inspectedDetail = detail
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        if detail.transaction.kind == .salaryCredit && detail.transaction.salaryRecordID != nil {
                                            pendingSalaryDeleteDetail = detail
                                        } else {
                                            deleteTransaction(detail)
                                        }
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }

                                    if detail.transaction.kind == .expense {
                                        Button {
                                            onOpenQuickEntry(.refund, detail, nil)
                                        } label: {
                                            Label("退款", systemImage: "arrow.uturn.backward")
                                        }
                                        .tint(.teal)
                                    }
                                }
                            }
                        } header: {
                            HStack {
                                Text(group.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if group.netExpenseMinor > 0 {
                                    Text("支 \(Money.format(group.netExpenseMinor, currencyCode: currencyCode))")
                                        .font(.caption2)
                                        .monospacedDigit()
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .textCase(nil)
                        }
                    }
                }

                // Clear space so the floating '+' button never hides the last transaction row.
                Section {
                    Color.clear
                        .frame(height: 76)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(activeLedger?.name ?? "明细")
            .sheet(item: $inspectedDetail, onDismiss: {
                if let request = pendingQuickEntry {
                    pendingQuickEntry = nil
                    onOpenQuickEntry(request.0, request.1, request.2)
                }
            }) { detail in
                TransactionDetailSheet(
                    detail: detail,
                    categoriesByID: categoriesByID,
                    accountsByID: accountsByID,
                    onRequestRefund: { parent in
                        pendingQuickEntry = (.refund, parent, nil)
                        inspectedDetail = nil
                    },
                    onRequestReimbursement: { expenseID in
                        pendingQuickEntry = (.reimbursement, nil, expenseID)
                        inspectedDetail = nil
                    },
                    onMutated: {
                        loadData()
                    }
                )
            }
            .alert(
                "确认删除工资单",
                isPresented: Binding(
                    get: { pendingSalaryDeleteDetail != nil },
                    set: { if !$0 { pendingSalaryDeleteDetail = nil } }
                ),
                presenting: pendingSalaryDeleteDetail
            ) { detail in
                Button("取消", role: .cancel) {
                    pendingSalaryDeleteDetail = nil
                }
                Button("删除整月工资单", role: .destructive) {
                    pendingSalaryDeleteDetail = nil
                    deleteTransaction(detail)
                }
            } message: { _ in
                Text("删除后将移除本月整条工资单记录（含关联公积金入账），并同步更新账户余额。")
            }
            .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)-\(selectedYear)-\(selectedMonth)") {
                loadData()
            }
        }
    }

    private var monthSwitcher: some View {
        HStack {
            Button {
                shiftMonth(by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color(.secondarySystemGroupedBackground)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上个月")

            Spacer()

            Text("\(String(selectedYear))年\(selectedMonth)月")
                .font(.headline.weight(.semibold))
                .monospacedDigit()

            Spacer()

            Button {
                shiftMonth(by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color(.secondarySystemGroupedBackground)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下个月")
        }
    }

    private var salaryBanner: some View {
        Button {
            onOpenQuickEntry(.salary, nil, nil)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "banknote.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.green.opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("本月工资待确认")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("已到发薪日，轻点确认本月工资单并自动入账")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .cardContainerStyle(padding: 12)
        }
        .buttonStyle(.plain)
    }

    private func shiftMonth(by delta: Int) {
        let comps = DateComponents(year: selectedYear, month: selectedMonth + delta, day: 1)
        if let date = Self.gregorianCalendar.date(from: comps) {
            let next = Self.gregorianCalendar.dateComponents([.year, .month], from: date)
            selectedYear = next.year ?? selectedYear
            selectedMonth = next.month ?? selectedMonth
        }
    }

    private func loadData() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            let ledger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
            activeLedger = ledger
            guard let ledgerID = ledger?.id else { return }

            let categories = try environment.ledgerRepository.listCategories(ledgerID: ledgerID)
            categoriesByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })

            let accountSnapshots = try environment.accountRepository.listAccountBalances(ledgerID: ledgerID)
            accountsByID = Dictionary(uniqueKeysWithValues: accountSnapshots.map { ($0.account.id, $0.account) })

            summary = try environment.insightsService.monthlySummary(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth,
                refundMode: .byOccurrenceMonth
            )
            budgetPace = try environment.insightsService.budgetPace(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth,
                referenceDate: Date(),
                refundMode: .byOccurrenceMonth
            )

            if ledger?.kind == .personal {
                needsSalarySlip = try environment.salaryRepository.needsCurrentMonthSlip(
                    ledgerID: ledgerID,
                    referenceDate: Date()
                )
            } else {
                needsSalarySlip = false
            }

            let range = Self.monthRangeMs(year: selectedYear, month: selectedMonth)
            transactions = try environment.transactionRepository.fetchLedgerTransactions(
                ledgerID: ledgerID,
                fromMs: range.fromMs,
                toMs: range.toMs
            )
            errorMessage = nil
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private func deleteTransaction(_ detail: TransactionDetail) {
        do {
            let tx = detail.transaction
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
            loadData()
        } catch {
            errorMessage = QuickEntrySheet.friendlyError(error)
        }
    }

    private static func monthRangeMs(year: Int, month: Int) -> (fromMs: Int64, toMs: Int64) {
        let startComponents = DateComponents(year: year, month: month, day: 1)
        let startDate = gregorianCalendar.date(from: startComponents) ?? Date()
        let nextMonthDate = gregorianCalendar.date(byAdding: .month, value: 1, to: startDate) ?? startDate
        let fromMs = Int64((startDate.timeIntervalSince1970 * 1000).rounded())
        let endExclusiveMs = Int64((nextMonthDate.timeIntervalSince1970 * 1000).rounded())
        return (fromMs, max(fromMs, endExclusiveMs - 1))
    }

    private static func dayHeaderTitle(for key: String, items: [TransactionDetail]) -> String {
        guard let first = items.first else { return key }
        let date = Date(timeIntervalSince1970: TimeInterval(first.transaction.occurredAt) / 1000)
        if gregorianCalendar.isDateInToday(date) {
            return "今天"
        }
        if gregorianCalendar.isDateInYesterday(date) {
            return "昨天"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: date)
    }
}
