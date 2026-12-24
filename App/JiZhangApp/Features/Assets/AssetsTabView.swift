import LedgerCore
import SwiftUI

struct AssetsTabView: View {
    @Environment(AppEnvironment.self) private var environment

    let onOpenQuickEntry: (EntryMode) -> Void

    @State private var activeLedger: Ledger?
    @State private var netWorthSummary: NetWorthSummary?
    @State private var accountSnapshots: [AccountBalanceSnapshot] = []
    @State private var creditCardSummaries: [UUID: CreditCardCycleSummary] = [:]
    @State private var pendingReimbursementCount: Int = 0
    @State private var errorMessage: String?

    @State private var showAccountForm = false
    @State private var showReimbursements = false
    @State private var showSalarySlip = false
    @State private var showSalaryProfile = false
    @State private var calibratedSnapshot: AccountBalanceSnapshot?

    private static let gregorianCalendar = Calendar(identifier: .gregorian)

    private struct AccountGroup: Identifiable {
        let id: String
        let title: String
        let items: [AccountBalanceSnapshot]
    }

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    private var regularSnapshots: [AccountBalanceSnapshot] {
        accountSnapshots.filter { !$0.account.isArchived && $0.account.type != .receivable }
    }

    private var accountGroups: [AccountGroup] {
        let defs: [(String, String, Set<AccountType>)] = [
            ("debit", "借记卡 / 工资卡", [.debitCard]),
            ("cash", "现金 / 电子钱包", [.cash, .digitalWallet]),
            ("credit", "信用卡", [.creditCard]),
            ("housing", "公积金", [.housingFund]),
            ("investment", "投资资产", [.investmentManual])
        ]
        return defs.compactMap { id, title, types in
            let items = regularSnapshots.filter { types.contains($0.account.type) }
            guard !items.isEmpty else { return nil }
            return AccountGroup(id: id, title: title, items: items)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let netWorthSummary {
                        netWorthHeroCard(netWorthSummary)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)

                        pendingReceivablesCard(netWorthSummary.pendingReceivableMinor)
                            .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 6, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    quickActionsRow
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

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

                if accountGroups.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "暂无账户",
                            systemImage: "creditcard",
                            description: Text("轻点右上角「+」或「新建账户」添加银行卡、信用卡、现金或投资账户。")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                } else {
                    ForEach(accountGroups) { group in
                        Section(group.title) {
                            ForEach(group.items) { snapshot in
                                Button {
                                    calibratedSnapshot = snapshot
                                } label: {
                                    accountRow(snapshot)
                                }
                                .buttonStyle(.plain)
                                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                                .listRowBackground(Color(.secondarySystemGroupedBackground))
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("资产")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAccountForm = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建账户")
                }
            }
            .sheet(isPresented: $showAccountForm) {
                if let ledgerID = activeLedger?.id ?? Optional(environment.activeLedgerID) {
                    AccountFormSheet(
                        ledgerID: ledgerID,
                        currencyCode: currencyCode,
                        nextSortOrder: regularSnapshots.count + 1
                    ) {
                        loadData()
                    }
                }
            }
            .sheet(isPresented: $showReimbursements) {
                ReimbursementSettlementSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    currencyCode: currencyCode
                ) {
                    loadData()
                }
            }
            .sheet(isPresented: $showSalarySlip) {
                SalarySlipConfirmationSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    currencyCode: currencyCode
                ) {
                    loadData()
                }
            }
            .sheet(isPresented: $showSalaryProfile) {
                SalaryProfileSheet(ledgerID: activeLedger?.id ?? environment.activeLedgerID) {
                    loadData()
                }
            }
            .sheet(item: $calibratedSnapshot) { snapshot in
                BalanceCalibrationSheet(snapshot: snapshot) {
                    loadData()
                }
            }
            .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
                loadData()
            }
        }
    }

    private func netWorthHeroCard(_ summary: NetWorthSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("净资产")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(Money.format(summary.netWorthMinor, currencyCode: currencyCode))
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("总资产")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(Money.format(summary.totalAssetsMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.green)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text("总负债")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(Money.format(summary.totalLiabilitiesMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(summary.totalLiabilitiesMinor > 0 ? .red : .secondary)
                }
            }
        }
        .cardContainerStyle(padding: 16)
    }

    private func pendingReceivablesCard(_ amountMinor: Int64) -> some View {
        Button {
            showReimbursements = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                    .font(.title3)
                    .foregroundStyle(amountMinor > 0 ? .orange : .secondary)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill((amountMinor > 0 ? Color.orange : Color.secondary).opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("待报销 / 应收")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(
                        pendingReimbursementCount > 0
                            ? "\(pendingReimbursementCount) 笔待核销 · 轻点批量结算或转个人支出"
                            : "暂无待报销垫付"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Text(Money.format(amountMinor, currencyCode: currencyCode))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(amountMinor > 0 ? .orange : .secondary)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .cardContainerStyle(padding: 14)
        }
        .buttonStyle(.plain)
    }

    private var quickActionsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                quickActionButton("新建账户", systemImage: "plus.circle.fill", tint: .blue) {
                    showAccountForm = true
                }
                quickActionButton("转账/还款", systemImage: "arrow.left.arrow.right.circle.fill", tint: .teal) {
                    onOpenQuickEntry(.transfer)
                }
                if activeLedger?.kind == .personal {
                    quickActionButton("工资条", systemImage: "banknote.fill", tint: .green) {
                        showSalarySlip = true
                    }
                    quickActionButton("薪资设置", systemImage: "slider.horizontal.3", tint: .indigo) {
                        showSalaryProfile = true
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func quickActionButton(
        _ title: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(tint.opacity(0.12))
                )
        }
        .buttonStyle(.plain)
    }

    private func accountRow(_ snapshot: AccountBalanceSnapshot) -> some View {
        let account = snapshot.account
        let iconColor = LedgerTheme.color(for: account.colorToken ?? account.type.defaultColorToken)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: account.icon.isEmpty ? account.type.defaultIcon : account.icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(iconColor)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(iconColor.opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(account.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if !account.includeInNetWorth {
                            Text("不计入净资产")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                        }
                    }
                    Text(account.type.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(Money.format(snapshot.balanceMinor, currencyCode: account.currencyCode))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(snapshot.balanceMinor < 0 ? .red : .primary)
                    Text(account.type == .investmentManual ? "轻点更新估值" : "轻点校准")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            if account.type == .creditCard, let cycle = creditCardSummaries[account.id] {
                creditCardBadges(cycle, account: account)
            }
        }
        .contentShape(Rectangle())
    }

    private func creditCardBadges(_ cycle: CreditCardCycleSummary, account: Account) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                cycleBadge(
                    title: "本期已出账单",
                    value: Money.format(cycle.statementBalanceMinor, currencyCode: account.currencyCode),
                    tint: cycle.statementBalanceMinor > 0 ? .red : .green
                )
                cycleBadge(
                    title: "未出账单",
                    value: Money.format(cycle.unbilledBalanceMinor, currencyCode: account.currencyCode),
                    tint: .orange
                )
            }

            HStack(spacing: 8) {
                Label("今日消费免息 \(cycle.interestFreeDaysIfSpentToday) 天", systemImage: "sparkles")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.teal)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.teal.opacity(0.12)))

                Label(
                    cycle.daysUntilDue == 0 ? "今日还款" : "距还款日 \(cycle.daysUntilDue) 天",
                    systemImage: "calendar.badge.clock"
                )
                .font(.caption2.weight(.medium))
                .foregroundStyle(cycle.daysUntilDue <= 3 ? .red : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill((cycle.daysUntilDue <= 3 ? Color.red : Color.primary).opacity(0.08))
                )
            }

            if let limit = account.creditLimitMinor, limit > 0, let ratio = cycle.utilizationRatio {
                let pct = roundedPercent(ratio)
                VStack(alignment: .leading, spacing: 3) {
                    ProgressView(value: min(max(NSDecimalNumber(decimal: ratio).doubleValue, 0), 1))
                        .tint(pct >= 80 ? .red : (pct >= 50 ? .orange : .blue))
                    Text("额度使用 \(pct)%（总额度 \(Money.format(limit, currencyCode: account.currencyCode))）")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    private func cycleBadge(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func loadData() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            let ledger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
            activeLedger = ledger
            guard let ledgerID = ledger?.id else { return }

            let snapshots = try environment.accountRepository.listAccountBalances(ledgerID: ledgerID)
            accountSnapshots = snapshots
            netWorthSummary = try environment.accountRepository.netWorth(ledgerID: ledgerID)
            pendingReimbursementCount = try environment.transactionRepository
                .listPendingReimbursements(ledgerID: ledgerID).count

            let configuredCards = snapshots.compactMap { snapshot -> Account? in
                let account = snapshot.account
                guard !account.isArchived,
                      account.type == .creditCard,
                      account.statementDay != nil,
                      account.repaymentRuleType != nil,
                      account.repaymentDayValue != nil else {
                    return nil
                }
                return account
            }
            if !configuredCards.isEmpty {
                let allTx = try environment.transactionRepository
                    .fetchLedgerTransactions(ledgerID: ledgerID, fromMs: nil, toMs: nil)
                    .map(\.transaction)
                var summaries: [UUID: CreditCardCycleSummary] = [:]
                let now = Date()
                for card in configuredCards {
                    if let summary = try? CreditCardCycleCalculator.summarize(
                        account: card,
                        transactions: allTx,
                        referenceDate: now,
                        calendar: Self.gregorianCalendar
                    ) {
                        summaries[card.id] = summary
                    }
                }
                creditCardSummaries = summaries
            } else {
                creditCardSummaries = [:]
            }
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}

// MARK: - Shared App Helpers

extension AccountType {
    var displayName: String {
        switch self {
        case .debitCard: "借记卡 / 工资卡"
        case .cash: "现金"
        case .digitalWallet: "电子钱包"
        case .creditCard: "信用卡"
        case .housingFund: "公积金"
        case .receivable: "待报销 / 应收"
        case .investmentManual: "投资资产"
        }
    }

    var defaultIcon: String {
        switch self {
        case .debitCard: "building.columns.fill"
        case .cash: "banknote.fill"
        case .digitalWallet: "wallet.bifold.fill"
        case .creditCard: "creditcard.fill"
        case .housingFund: "house.fill"
        case .receivable: "arrow.trianglehead.2.clockwise.rotate.90"
        case .investmentManual: "chart.line.uptrend.xyaxis"
        }
    }

    var defaultColorToken: String {
        switch self {
        case .debitCard: "blue"
        case .cash: "green"
        case .digitalWallet: "teal"
        case .creditCard: "red"
        case .housingFund: "indigo"
        case .receivable: "orange"
        case .investmentManual: "purple"
        }
    }
}

func plainMinorString(_ minorUnits: Int64) -> String {
    let magnitude = minorUnits.magnitude
    let major = magnitude / 100
    let minor = magnitude % 100
    let sign = minorUnits < 0 ? "-" : ""
    return "\(sign)\(major).\(minor < 10 ? "0\(minor)" : "\(minor)")"
}

func optionalMinorString(_ minorUnits: Int64) -> String {
    minorUnits == 0 ? "" : plainMinorString(minorUnits)
}

func parseNonNegativeMinor(_ raw: String) throws -> Int64 {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return 0 }
    let value = try Money.parseMinorUnits(trimmed)
    guard value >= 0 else {
        throw MoneyError.invalidFormat
    }
    return value
}

func roundedPercent(_ ratio: Decimal) -> Int {
    var copy = ratio
    var scaled = Decimal()
    let err = NSDecimalMultiplyByPowerOf10(&scaled, &copy, 2, .plain)
    guard err == .noError || err == .lossOfPrecision, !scaled.isNaN else { return 0 }
    var rounded = Decimal()
    NSDecimalRound(&rounded, &scaled, 0, .plain)
    let bounded = min(max(rounded, Decimal(-999)), Decimal(9999))
    return NSDecimalNumber(decimal: bounded).intValue
}

func formatShortDateCN(_ ms: Int64) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
    return "\(comps.year ?? 2026)/\(comps.month ?? 1)/\(comps.day ?? 1)"
}

@MainActor
func friendlyAppError(_ error: Error) -> String {
    if let moneyError = error as? MoneyError {
        switch moneyError {
        case .invalidFormat: return "金额格式无效，请输入有效数字"
        case .tooManyFractionalDigits: return "金额最多支持两位小数"
        case .overflow: return "金额超出支持范围"
        }
    }
    if let accountError = error as? AccountRepositoryError {
        switch accountError {
        case .invalidName: return "请输入账户名称"
        case .invalidCurrencyCode: return "货币代码须为 3 位英文字母"
        case .invalidBillingCycle: return "账单日或还款日规则无效"
        case .cannotCreateSystemReceivableAccount: return "不能手动创建系统待报销账户"
        case .cannotAdjustReceivableAccount: return "系统待报销账户不支持手动调整"
        case .balanceOverflow: return "调整差额超出计算范围"
        default: return "账户操作失败（\(accountError)）"
        }
    }
    if let ledgerError = error as? LedgerRepositoryError {
        switch ledgerError {
        case .invalidName: return "请输入账本名称"
        case .invalidCurrencyCode: return "货币代码须为 3 位英文字母"
        }
    }
    if let budgetError = error as? BudgetRepositoryError {
        switch budgetError {
        case .invalidAmount: return "预算金额不能为负数"
        case .invalidYearMonth: return "预算月份格式无效"
        default: return "预算保存失败（\(budgetError)）"
        }
    }
    if let backupError = error as? BackupError {
        switch backupError {
        case .missingPayload: return "备份包缺少必要文件"
        case .invalidManifest: return "备份清单损坏或格式无效"
        case .checksumMismatch: return "备份校验失败（文件可能已篡改或损坏）"
        case .corruptSQLite: return "备份数据库完整性检查未通过"
        case .incompatibleFormatVersion: return "备份格式版本不兼容"
        case .ioFailure(let message): return "文件读写失败：\(message)"
        }
    }
    return QuickEntrySheet.friendlyError(error)
}
