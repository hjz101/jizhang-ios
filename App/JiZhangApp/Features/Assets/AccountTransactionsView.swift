import LedgerCore
import SwiftUI

struct AccountTransactionsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let initialSnapshot: AccountBalanceSnapshot
    let initialCreditCycle: CreditCardCycleSummary?

    private enum Scope: String, CaseIterable, Identifiable {
        case currentMonth
        case allTime

        var id: String { rawValue }
        var label: String {
            switch self {
            case .currentMonth: "按月查看"
            case .allTime: "全部流水"
            }
        }
    }

    @State private var snapshot: AccountBalanceSnapshot
    @State private var creditCycle: CreditCardCycleSummary?
    @State private var scope: Scope = .currentMonth
    @State private var selectedYear: Int
    @State private var selectedMonth: Int
    @State private var transactions: [TransactionDetail] = []
    @State private var categoriesByID: [UUID: LedgerCore.Category] = [:]
    @State private var accountsByID: [UUID: Account] = [:]
    @State private var lifeRate: LifeHoursReferenceRate?
    private struct QuickEntryLaunch: Identifiable {
        let id = UUID()
        let mode: EntryMode
        let refundParent: TransactionDetail?
        let reimbursementExpenseID: UUID?
        let editingDetail: TransactionDetail?
    }

    private struct SalaryEditLaunch: Identifiable {
        let id = UUID()
        let recordID: UUID
    }

    @State private var inspectedDetail: TransactionDetail?
    @State private var pendingQuickEntry: QuickEntryLaunch?
    @State private var activeQuickEntry: QuickEntryLaunch?
    @State private var pendingSalaryRecordID: UUID?
    @State private var activeSalaryEdit: SalaryEditLaunch?
    @State private var showCalibrationSheet = false
    @State private var showEditAccountSheet = false
    @State private var errorMessage: String?

    private static let gregorianCalendar = Calendar(identifier: .gregorian)

    init(snapshot: AccountBalanceSnapshot, creditCycle: CreditCardCycleSummary? = nil) {
        self.initialSnapshot = snapshot
        self.initialCreditCycle = creditCycle
        _snapshot = State(initialValue: snapshot)
        _creditCycle = State(initialValue: creditCycle)
        let comps = Self.gregorianCalendar.dateComponents([.year, .month], from: Date())
        _selectedYear = State(initialValue: comps.year ?? 2026)
        _selectedMonth = State(initialValue: comps.month ?? 1)
    }

    private var account: Account { snapshot.account }
    private var currencyCode: String { account.currencyCode }

    private var inflowOutflowTotals: (inflowMinor: Int64, outflowMinor: Int64) {
        var inflow: Int64 = 0
        var outflow: Int64 = 0
        for detail in transactions {
            let tx = detail.transaction
            switch tx.kind {
            case .expense:
                if tx.accountID == account.id { outflow += tx.amountMinor }
            case .income, .refund, .reimbursementSettlement, .salaryCredit:
                if tx.accountID == account.id { inflow += tx.amountMinor }
            case .transfer:
                if tx.accountID == account.id {
                    outflow += tx.amountMinor + tx.feeMinor
                }
                if tx.counterpartyAccountID == account.id {
                    inflow += tx.amountMinor
                }
            case .balanceAdjustment:
                let delta = tx.signedDeltaMinor ?? 0
                if delta >= 0 { inflow += delta } else { outflow += -delta }
            }
        }
        return (inflow, outflow)
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    accountHeroCard

                    scopeBar

                    if scope == .currentMonth {
                        LiquidGlassMonthSwitcher(year: selectedYear, month: selectedMonth) { delta in
                            shiftMonth(by: delta)
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if transactions.isEmpty {
                        ContentUnavailableView(
                            scope == .currentMonth ? "本月暂无流水" : "暂无流水记录",
                            systemImage: "tray",
                            description: Text("该账户在当前范围内没有收支或转账记录。")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .cardContainerStyle(padding: 12, cornerRadius: 24)
                    } else {
                        VStack(spacing: 0) {
                            HStack {
                                Text("共 \(transactions.count) 笔流水")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)

                            Divider().opacity(0.55)

                            ForEach(Array(transactions.enumerated()), id: \.element.id) { index, detail in
                                TransactionRowView(
                                    detail: detail,
                                    categoriesByID: categoriesByID,
                                    accountsByID: accountsByID,
                                    lifeRate: lifeRate,
                                    displayInLifeHours: environment.displayInLifeHours
                                )
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    inspectedDetail = detail
                                }

                                if index < transactions.count - 1 {
                                    Divider().padding(.leading, 66).opacity(0.55)
                                }
                            }
                        }
                        .cardContainerStyle(padding: 0, cornerRadius: 22)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle(account.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        showCalibrationSheet = true
                    } label: {
                        Label(account.type == .investmentManual ? "更新估值" : "余额校准", systemImage: "slider.horizontal.3")
                    }
                    Button {
                        showEditAccountSheet = true
                    } label: {
                        Label("编辑账户", systemImage: "pencil")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showCalibrationSheet) {
            BalanceCalibrationSheet(snapshot: snapshot) {
                loadData()
            }
        }
        .sheet(isPresented: $showEditAccountSheet) {
            AccountFormSheet(
                ledgerID: account.ledgerID,
                currencyCode: account.currencyCode,
                nextSortOrder: account.sortOrder,
                editingAccount: account
            ) {
                loadData()
            }
        }
        .sheet(item: $inspectedDetail, onDismiss: {
            if let next = pendingQuickEntry {
                pendingQuickEntry = nil
                activeQuickEntry = next
            } else if let recordID = pendingSalaryRecordID {
                pendingSalaryRecordID = nil
                activeSalaryEdit = SalaryEditLaunch(recordID: recordID)
            }
        }) { detail in
            TransactionDetailSheet(
                detail: detail,
                categoriesByID: categoriesByID,
                accountsByID: accountsByID,
                lifeRate: lifeRate,
                onRequestEdit: { target in
                    pendingQuickEntry = QuickEntryLaunch(
                        mode: Self.entryMode(for: target.transaction.kind),
                        refundParent: nil,
                        reimbursementExpenseID: nil,
                        editingDetail: target
                    )
                    inspectedDetail = nil
                },
                onRequestEditSalary: { recordID in
                    pendingSalaryRecordID = recordID
                    inspectedDetail = nil
                },
                onRequestRefund: { parent in
                    pendingQuickEntry = QuickEntryLaunch(
                        mode: .refund,
                        refundParent: parent,
                        reimbursementExpenseID: nil,
                        editingDetail: nil
                    )
                    inspectedDetail = nil
                },
                onRequestReimbursement: { expenseID in
                    pendingQuickEntry = QuickEntryLaunch(
                        mode: .reimbursement,
                        refundParent: nil,
                        reimbursementExpenseID: expenseID,
                        editingDetail: nil
                    )
                    inspectedDetail = nil
                },
                onMutated: { loadData() }
            )
        }
        .sheet(item: $activeQuickEntry) { launch in
            QuickEntrySheet(
                initialMode: launch.mode,
                initialRefundParent: launch.refundParent,
                initialReimbursementExpenseID: launch.reimbursementExpenseID,
                editingDetail: launch.editingDetail
            ) {
                loadData()
            }
        }
        .sheet(item: $activeSalaryEdit) { launch in
            SalarySlipConfirmationSheet(
                ledgerID: account.ledgerID,
                currencyCode: currencyCode,
                initialEditingRecordID: launch.recordID
            ) {
                loadData()
            }
        }
        .task(id: "\(environment.refreshToken)-\(scope.rawValue)-\(selectedYear)-\(selectedMonth)") {
            loadData()
        }
    }

    private var accountHeroCard: some View {
        let totals = inflowOutflowTotals
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.type.displayName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.80))
                    Text(environment.maskedMoney(snapshot.balanceMinor, currencyCode: currencyCode))
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
                Spacer()
                Button {
                    showCalibrationSheet = true
                } label: {
                    Label(account.type == .investmentManual ? "估值" : "校准", systemImage: "slider.horizontal.3")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.20)))
                }
                .buttonStyle(.plain)
            }

            if let cycle = creditCycle {
                HStack(spacing: 8) {
                    Text("已出账单 \(environment.maskedMoney(cycle.statementBalanceMinor, currencyCode: currencyCode))")
                    Text("·")
                    Text(cycle.daysUntilDue == 0 ? "今日还款" : "距还款 \(cycle.daysUntilDue) 天")
                    Text("·")
                    Text("免息 \(cycle.interestFreeDaysIfSpentToday) 天")
                }
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.86))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }

            Rectangle().fill(Color.white.opacity(0.22)).frame(height: 0.75)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(scope == .currentMonth ? "本月流出" : "累计流出")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.75))
                    Text(environment.maskedMoney(totals.outflowMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(scope == .currentMonth ? "本月流入" : "累计流入")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.75))
                    Text(environment.maskedMoney(totals.inflowMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: 0xBBF7D0))
                }
            }
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 24)
    }

    private var scopeBar: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(Scope.allCases) { item in
                    let isSelected = scope == item
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            scope = item
                        }
                    } label: {
                        Text(item.label)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .background(Capsule().fill(isSelected ? accent.opacity(0.92) : .clear))
                    }
                    .buttonStyle(.plain)
                    .glassEffect(isSelected ? .regular.tint(accent).interactive() : .regular.interactive(), in: .capsule)
                }
            }
        }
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
            let ledgerID = account.ledgerID
            let snapshots = try environment.accountRepository.listAccountBalances(
                ledgerID: ledgerID,
                asOfMs: nil,
                includeArchived: true
            )
            accountsByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.account.id, $0.account) })
            if let fresh = snapshots.first(where: { $0.account.id == account.id }) {
                snapshot = fresh
                if fresh.account.type == .creditCard {
                    let allTxs = try environment.transactionRepository
                        .fetchLedgerTransactions(ledgerID: ledgerID, fromMs: nil, toMs: nil)
                        .map(\.transaction)
                    creditCycle = try? CreditCardCycleCalculator.summarize(
                        account: fresh.account,
                        transactions: allTxs,
                        referenceDate: Date(),
                        calendar: Self.gregorianCalendar
                    )
                }
            }

            let allCategories = try environment.ledgerRepository.listCategories(
                ledgerID: ledgerID,
                includeDeleted: true
            )
            categoriesByID = Dictionary(uniqueKeysWithValues: allCategories.map { ($0.id, $0) })

            let range = scope == .currentMonth ? Self.monthRangeMs(year: selectedYear, month: selectedMonth) : nil
            transactions = try environment.transactionRepository.searchTransactions(
                ledgerID: ledgerID,
                filter: TransactionSearchFilter(
                    accountID: account.id,
                    fromMs: range?.fromMs,
                    toMs: range?.toMs,
                    limit: 300
                )
            )

            let now = Date()
            let nowComps = Self.gregorianCalendar.dateComponents([.year, .month], from: now)
            if let y = nowComps.year, let m = nowComps.month {
                let dashboard = try? environment.lifeHoursService.computeDashboard(
                    ledgerID: ledgerID,
                    year: y,
                    month: m,
                    referenceDate: now,
                    savingsTargetMinor: environment.monthlySavingsTargetMinor
                )
                lifeRate = dashboard?.lifeRate
            }
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private static func entryMode(for kind: TransactionKind) -> EntryMode {
        switch kind {
        case .expense: .expense
        case .income: .income
        case .transfer: .transfer
        case .refund: .refund
        case .reimbursementSettlement: .reimbursement
        case .salaryCredit: .salary
        case .balanceAdjustment: .expense
        }
    }

    private static func monthRangeMs(year: Int, month: Int) -> (fromMs: Int64, toMs: Int64) {
        let start = gregorianCalendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? Date()
        let next = gregorianCalendar.date(byAdding: .month, value: 1, to: start) ?? start
        let fromMs = Int64((start.timeIntervalSince1970 * 1000).rounded())
        let endExclusive = Int64((next.timeIntervalSince1970 * 1000).rounded())
        return (fromMs, max(fromMs, endExclusive - 1))
    }
}
