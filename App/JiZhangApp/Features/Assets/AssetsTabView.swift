import Charts
import LedgerCore
import SwiftUI

struct AssetsTabView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let onOpenQuickEntry: (EntryMode) -> Void

    @State private var activeLedger: Ledger?
    @State private var netWorthSummary: NetWorthSummary?
    @State private var netWorthTrend: [NetWorthTrendPoint] = []
    @State private var accountSnapshots: [AccountBalanceSnapshot] = []
    @State private var creditCardSummaries: [UUID: CreditCardCycleSummary] = [:]
    @State private var pendingReimbursementCount: Int = 0
    @State private var installmentSummary: InstallmentSummary?
    @State private var wealthPanorama: WealthPanoramaSummary?
    @State private var ownedItemsSummary: OwnedItemsSummary?
    @State private var errorMessage: String?

    @State private var showAccountForm = false
    @State private var editingAccount: Account?
    @State private var showArchivedAccounts = false
    @State private var showReimbursements = false
    @State private var showSalarySlip = false
    @State private var showSalaryProfile = false
    @State private var calibratedSnapshot: AccountBalanceSnapshot?
    @State private var activeWorkProfileCount: Int = 0
    @State private var workUnloggedTodayCount: Int = 0
    @State private var primaryWorkProfile: WorkProfile?
    @State private var primaryWorkSummary: MonthlyWorkSummary?
    @State private var primaryWorkTodayLog: WorkLog?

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

    private var archivedSnapshots: [AccountBalanceSnapshot] {
        accountSnapshots.filter { $0.account.isArchived && $0.account.type != .receivable }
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
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    LazyVStack(spacing: 16) {
                        if let netWorthSummary {
                            netWorthHeroCard(netWorthSummary)
                            if netWorthTrend.count >= 2 {
                                netWorthTrendCard
                            }
                            if netWorthSummary.pendingReceivableMinor > 0 || pendingReimbursementCount > 0 {
                                pendingReceivablesCard(netWorthSummary.pendingReceivableMinor)
                            }
                            if environment.workspaceConfig.isToolboxCardEnabled(.wealth)
                                || (wealthPanorama?.investmentMarketMinor ?? 0) > 0
                                || (wealthPanorama?.loanLiabilityMinor ?? 0) > 0 {
                                wealthPanoramaEntryCard
                            }
                            if environment.workspaceConfig.isToolboxCardEnabled(.ownedItems)
                                || (ownedItemsSummary?.activeCount ?? 0) > 0 {
                                ownedItemsEntryCard
                            }
                            if (installmentSummary?.activePlanCount ?? 0) > 0 {
                                installmentsEntryCard
                            }
                        }

                        quickActionsRow

                        if activeLedger?.kind == .personal,
                           (environment.workspaceConfig.isToolboxCardEnabled(.workHours) || activeWorkProfileCount > 0) {
                            workHoursCard
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                        }

                        if accountGroups.isEmpty {
                            ContentUnavailableView(
                                "暂无账户",
                                systemImage: "creditcard",
                                description: Text("轻点右上角「+」或「新建账户」添加银行卡、信用卡、现金或投资账户。")
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .cardContainerStyle(padding: 12, cornerRadius: 24)
                        } else {
                            ForEach(accountGroups) { group in
                                accountGroupView(group)
                            }
                        }

                        if !archivedSnapshots.isEmpty {
                            archivedAccountsSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("资产")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            environment.isPrivacyMaskEnabled.toggle()
                        }
                    } label: {
                        Image(systemName: environment.isPrivacyMaskEnabled ? "eye.slash.fill" : "eye.fill")
                    }
                    .sensoryFeedback(.selection, trigger: environment.isPrivacyMaskEnabled)
                    .accessibilityLabel(environment.isPrivacyMaskEnabled ? "显示金额" : "隐藏金额")
                }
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
            .sheet(item: $editingAccount) { account in
                AccountFormSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    currencyCode: currencyCode,
                    editingAccount: account
                ) {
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

    private func accountGroupView(_ group: AccountGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: group.title, trailing: "\(group.items.count) 个")

            if group.id == "credit" {
                VStack(spacing: 12) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, snapshot in
                        NavigationLink {
                            AccountTransactionsView(
                                snapshot: snapshot,
                                creditCycle: creditCardSummaries[snapshot.account.id]
                            )
                        } label: {
                            creditCardHeroTile(snapshot, variant: index)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            accountContextMenu(snapshot)
                        }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, snapshot in
                        NavigationLink {
                            AccountTransactionsView(
                                snapshot: snapshot,
                                creditCycle: creditCardSummaries[snapshot.account.id]
                            )
                        } label: {
                            accountRow(snapshot)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            accountContextMenu(snapshot)
                        }

                        if index < group.items.count - 1 {
                            Divider()
                                .padding(.leading, 62)
                                .opacity(0.55)
                        }
                    }
                }
                .cardContainerStyle(padding: 0, cornerRadius: 22)
            }
        }
    }

    @ViewBuilder
    private func accountContextMenu(_ snapshot: AccountBalanceSnapshot) -> some View {
        Button {
            calibratedSnapshot = snapshot
        } label: {
            Label("余额校准", systemImage: "slider.horizontal.3")
        }

        Button {
            editingAccount = snapshot.account
        } label: {
            Label("编辑账户", systemImage: "pencil")
        }

        if snapshot.account.isArchived {
            Button {
                setArchived(snapshot.account, archived: false)
            } label: {
                Label("恢复账户", systemImage: "arrow.uturn.backward.circle")
            }
        } else {
            Button {
                setArchived(snapshot.account, archived: true)
            } label: {
                Label("归档账户", systemImage: "archivebox")
            }
        }
    }

    private var archivedAccountsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    showArchivedAccounts.toggle()
                }
            } label: {
                HStack {
                    Text("已归档账户（\(archivedSnapshots.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: showArchivedAccounts ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showArchivedAccounts {
                VStack(spacing: 0) {
                    ForEach(Array(archivedSnapshots.enumerated()), id: \.element.id) { index, snapshot in
                        let account = snapshot.account
                        HStack(spacing: 12) {
                            Image(systemName: account.icon.isEmpty ? account.type.defaultIcon : account.icon)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 34, height: 34)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                                )

                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Text("\(account.type.displayName) · \(Money.format(snapshot.balanceMinor, currencyCode: account.currencyCode))")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                            }

                            Spacer()

                            Button("恢复") {
                                setArchived(account, archived: false)
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                        .contextMenu {
                            accountContextMenu(snapshot)
                        }

                        if index < archivedSnapshots.count - 1 {
                            Divider().padding(.leading, 60).opacity(0.5)
                        }
                    }
                }
                .cardContainerStyle(padding: 0, cornerRadius: 22)
            }
        }
    }

    private func setArchived(_ account: Account, archived: Bool) {
        do {
            _ = try environment.accountRepository.setAccountArchived(
                id: account.id,
                isArchived: archived,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private var netWorthTrendCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)
        let firstVal = netWorthTrend.first?.netWorthMinor ?? 0
        let lastVal = netWorthTrend.last?.netWorthMinor ?? 0
        let deltaMinor = lastVal - firstVal

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("近 6 个月净资产走势", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(
                    environment.isPrivacyMaskEnabled
                        ? "¥****"
                        : Money.format(deltaMinor, currencyCode: currencyCode, showSign: true)
                )
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(deltaMinor >= 0 ? incomeColor : expenseColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill((deltaMinor >= 0 ? incomeColor : expenseColor).opacity(colorScheme == .dark ? 0.20 : 0.12))
                )
            }

            if environment.isPrivacyMaskEnabled {
                HStack(spacing: 8) {
                    Image(systemName: "eye.slash.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("已开启金额隐私打码，点击右上角眼睛图标可查看净资产曲线。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 10)
            } else {
                Chart(netWorthTrend) { point in
                    let amountDouble = NSDecimalNumber(decimal: Decimal(point.netWorthMinor) / Decimal(100)).doubleValue
                    let label = "\(point.month)月"
                    AreaMark(
                        x: .value("月份", label),
                        y: .value("净资产", amountDouble)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [accent.opacity(0.28), accent.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("月份", label),
                        y: .value("净资产", amountDouble)
                    )
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .foregroundStyle(accent)

                    PointMark(
                        x: .value("月份", label),
                        y: .value("净资产", amountDouble)
                    )
                    .symbolSize(24)
                    .foregroundStyle(accent)
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel {
                            if let num = value.as(Double.self) {
                                Text(Self.compactAxisAmount(num))
                                    .font(.caption2)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .frame(height: 130)
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private static func compactAxisAmount(_ value: Double) -> String {
        let absVal = abs(value)
        if absVal >= 10_000 {
            return String(format: "%.1fw", value / 10_000)
        }
        return String(format: "%.0f", value)
    }

    private func netWorthHeroCard(_ summary: NetWorthSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("净资产")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.80))
                Text(environment.maskedMoney(summary.netWorthMinor, currencyCode: currencyCode))
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }

            Rectangle()
                .fill(Color.white.opacity(0.22))
                .frame(height: 0.75)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("总资产")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.74))
                    Text(environment.maskedMoney(summary.totalAssetsMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text("总负债")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.74))
                    Text(environment.maskedMoney(summary.totalLiabilitiesMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(summary.totalLiabilitiesMinor > 0 ? Color(hex: 0xFFB4B4) : Color.white.opacity(0.90))
                }
            }
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 26)
    }

    private func pendingReceivablesCard(_ amountMinor: Int64) -> some View {
        let tint: Color = amountMinor > 0 ? .orange : .secondary
        return NavigationLink {
            ReceivablesLedgerView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(tint.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("应收 / 报销 / AA 台账")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(
                        pendingReimbursementCount > 0
                            ? "\(pendingReimbursementCount) 笔待核销 · 查看明细、登记回款或转个人支出"
                            : "暂无待报销垫付 · 查看历史台账"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Text(environment.maskedMoney(amountMinor, currencyCode: currencyCode))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(amountMinor > 0 ? .orange : .secondary)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .liquidGlassTintedCard(tint: tint, padding: 14, cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }

    private var wealthPanoramaEntryCard: some View {
        let market = wealthPanorama?.investmentMarketMinor ?? 0
        let loanDebt = wealthPanorama?.loanLiabilityMinor ?? 0
        let tint: Color = (market > 0 || loanDebt > 0) ? .teal : .secondary

        return NavigationLink {
            WealthPanoramaView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "chart.line.uptrend.xyaxis.circle.fill")
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(tint.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("财富全景 · 持仓 / 房贷 / 净资产")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(
                        (market > 0 || loanDebt > 0)
                            ? "持仓 \(environment.maskedMoney(market, currencyCode: currencyCode)) · 贷款 \(environment.maskedMoney(loanDebt, currencyCode: currencyCode))"
                            : "管理股票/ETF/基金/黄金定投、房贷提前还款模拟与净资产曲线"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .liquidGlassTintedCard(tint: tint, padding: 14, cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }

    private var ownedItemsEntryCard: some View {
        let count = ownedItemsSummary?.activeCount ?? 0
        let daily = ownedItemsSummary?.totalDailyCostMinor ?? 0
        let tint: Color = count > 0 ? .cyan : .secondary

        return NavigationLink {
            OwnedItemsView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "shippingbox.circle.fill")
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(tint.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("我的物品 · 日均回本成本库")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(
                        count > 0
                            ? "\(count) 件服役中 · 综合日均成本 \(environment.maskedMoney(daily, currencyCode: currencyCode))/天"
                            : "追踪数码/家电/年卡的日均成本、单次成本、质保与二手回血"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .liquidGlassTintedCard(tint: tint, padding: 14, cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }

    private var installmentsEntryCard: some View {
        let locked = installmentSummary?.monthlyLockedOutflowMinor ?? 0
        let count = installmentSummary?.activePlanCount ?? 0
        let tint: Color = count > 0 ? .indigo : .secondary

        return NavigationLink {
            InstallmentsView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "calendar.badge.clock")
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(tint.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("分期与借贷进度")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(
                        count > 0
                            ? "\(count) 项进行中 · 每月锁死 \(environment.maskedMoney(locked, currencyCode: currencyCode))"
                            : "管理消费分期、车贷房贷或亲友借还"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if let debt = installmentSummary?.totalRemainingDebtMinor, debt > 0 {
                    Text("剩 \(environment.maskedMoney(debt, currencyCode: currencyCode))")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.indigo)
                }

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }

    private var quickActionsRow: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let income = environment.themeAccent.incomeColor(for: colorScheme)
        return ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    quickActionButton("新建账户", systemImage: "plus.circle.fill", tint: accent) {
                        showAccountForm = true
                    }
                    quickActionButton("转账/还款", systemImage: "arrow.left.arrow.right.circle.fill", tint: .teal) {
                        onOpenQuickEntry(.transfer)
                    }
                    if activeLedger?.kind == .personal {
                        quickActionButton("工资条", systemImage: "banknote.fill", tint: income) {
                            showSalarySlip = true
                        }
                        quickActionButton("薪资设置", systemImage: "slider.horizontal.3", tint: .indigo) {
                            showSalaryProfile = true
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var workHoursCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)

        return NavigationLink {
            WorkHoursHomeView()
        } label: {
            if let profile = primaryWorkProfile {
                let statusBadge: (text: String, color: Color) = {
                    if activeWorkProfileCount > 1 && workUnloggedTodayCount > 0 {
                        return ("待打卡 \(workUnloggedTodayCount) 项", .orange)
                    }
                    guard let todayLog = primaryWorkTodayLog else {
                        return ("今日未打卡", .orange)
                    }
                    return todayLog.isRestDay ? ("今日休息", .teal) : ("今日已打卡", incomeColor)
                }()

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Image(systemName: "clock.badge.checkmark.fill")
                            .font(.title3)
                            .foregroundStyle(accent)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(accent.opacity(0.16)))

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("工时与计薪")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(statusBadge.text)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(statusBadge.color)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(statusBadge.color.opacity(0.15)))
                            }
                            Text(
                                activeWorkProfileCount > 1
                                    ? "\(profile.name) 等 \(activeWorkProfileCount) 个项目"
                                    : profile.name
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }

                    if let summary = primaryWorkSummary {
                        Divider().opacity(0.55)

                        switch profile.payMode {
                        case .monthly:
                            let actualColor: Color = {
                                guard let actual = summary.actualHourlyByProfileMinor else { return .secondary }
                                return actual < summary.standardHourlyRateMinor ? expenseColor : incomeColor
                            }()
                            HStack(spacing: 10) {
                                workHoursMetric(
                                    title: "本月工时",
                                    value: WorkHoursFormat.formatDurationDisplay(minutes: summary.totalLoggedMinutes),
                                    valueColor: .primary
                                )
                                workHoursMetric(
                                    title: "标准时薪",
                                    value: Money.format(summary.standardHourlyRateMinor, currencyCode: profile.currencyCode),
                                    valueColor: accent
                                )
                                workHoursMetric(
                                    title: "实际时薪",
                                    value: summary.actualHourlyByProfileMinor.map {
                                        Money.format($0, currencyCode: profile.currencyCode)
                                    } ?? "暂无打卡",
                                    valueColor: actualColor
                                )
                            }
                        case .hourly:
                            HStack(spacing: 10) {
                                workHoursMetric(
                                    title: "本月工时",
                                    value: WorkHoursFormat.formatDurationDisplay(minutes: summary.totalLoggedMinutes),
                                    valueColor: .primary
                                )
                                workHoursMetric(
                                    title: "本月应得",
                                    value: Money.format(summary.totalEarnedMinor, currencyCode: profile.currencyCode),
                                    valueColor: incomeColor
                                )
                                workHoursMetric(
                                    title: "待结金额",
                                    value: Money.format(summary.unsettledEarnedMinor, currencyCode: profile.currencyCode),
                                    valueColor: summary.unsettledEarnedMinor > 0 ? .orange : .secondary
                                )
                            }
                        }
                    }
                }
                .liquidGlassTintedCard(tint: accent, padding: 14, cornerRadius: 22)
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "clock.fill")
                        .font(.title3)
                        .foregroundStyle(accent)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(accent.opacity(0.16)))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("工时与计薪")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("设置月薪或小时工项目，每日打卡自动算时薪与结薪")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text("去设置")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(accent)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .liquidGlassTintedCard(tint: accent, padding: 14, cornerRadius: 22)
            }
        }
        .buttonStyle(.plain)
    }

    private func workHoursMetric(title: String, value: String, valueColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(tint.opacity(colorScheme == .dark ? 0.20 : 0.12)).interactive(), in: .capsule)
    }

    private func creditCardHeroTile(_ snapshot: AccountBalanceSnapshot, variant: Int) -> some View {
        let account = snapshot.account
        let accent = environment.themeAccent
        let gradient = accent.creditCardGradient(for: colorScheme, variant: variant)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: account.icon.isEmpty ? account.type.defaultIcon : account.icon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.white.opacity(0.90))
                        Text(account.name)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white)
                        if !account.includeInNetWorth {
                            Text("不计入净资产")
                                .font(.caption2)
                                .foregroundStyle(Color.white.opacity(0.85))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.18)))
                        }
                    }
                    Text("信用卡 · 查看流水")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.72))
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(environment.maskedMoney(snapshot.balanceMinor, currencyCode: account.currencyCode))
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Text(account.currencyCode)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.68))
                }
            }

            if let cycle = creditCardSummaries[account.id] {
                creditCardBadges(cycle, account: account)
            }
        }
        .liquidGlassCreditCard(
            gradient: gradient,
            tint: accent.accentColor(for: colorScheme).opacity(0.22),
            padding: 16,
            cornerRadius: 22
        )
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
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
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(iconColor.opacity(0.15)))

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
                    Text(environment.maskedMoney(snapshot.balanceMinor, currencyCode: account.currencyCode))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(snapshot.balanceMinor < 0 ? environment.themeAccent.expenseColor(for: colorScheme) : .primary)
                    Text("查看流水")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .contentShape(Rectangle())
    }

    private func creditCardBadges(_ cycle: CreditCardCycleSummary, account: Account) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                cycleBadge(
                    title: "本期已出账单",
                    value: Money.format(cycle.statementBalanceMinor, currencyCode: account.currencyCode),
                    tint: cycle.statementBalanceMinor > 0 ? Color(hex: 0xFFB4B4) : Color(hex: 0xA7F3D0)
                )
                cycleBadge(
                    title: "未出账单",
                    value: Money.format(cycle.unbilledBalanceMinor, currencyCode: account.currencyCode),
                    tint: .white
                )
            }

            HStack(spacing: 8) {
                Label("今日消费免息 \(cycle.interestFreeDaysIfSpentToday) 天", systemImage: "sparkles")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.18)))

                Label(
                    cycle.daysUntilDue == 0 ? "今日还款" : "距还款日 \(cycle.daysUntilDue) 天",
                    systemImage: "calendar.badge.clock"
                )
                .font(.caption2.weight(.medium))
                .foregroundStyle(cycle.daysUntilDue <= 3 ? Color(hex: 0xFECACA) : Color.white.opacity(0.90))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(cycle.daysUntilDue <= 3 ? Color.red.opacity(0.32) : Color.white.opacity(0.14))
                )
            }

            if let limit = account.creditLimitMinor, limit > 0, let ratio = cycle.utilizationRatio {
                let pct = roundedPercent(ratio)
                let fraction = min(max(NSDecimalNumber(decimal: ratio).doubleValue, 0), 1)
                VStack(alignment: .leading, spacing: 4) {
                    GeometryReader { geometry in
                        let width = geometry.size.width
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.20))
                                .frame(height: 6)
                            Capsule()
                                .fill(pct >= 80 ? Color(hex: 0xFF6B6B) : (pct >= 50 ? Color(hex: 0xFCD34D) : Color(hex: 0x93C5FD)))
                                .frame(width: max(width * fraction, fraction > 0 ? 6 : 0), height: 6)
                        }
                    }
                    .frame(height: 6)

                    Text("额度使用 \(pct)%（总额度 \(Money.format(limit, currencyCode: account.currencyCode))）")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.76))
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(0.16))
        )
    }

    private func cycleBadge(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(Color.white.opacity(0.72))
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

            let snapshots = try environment.accountRepository.listAccountBalances(
                ledgerID: ledgerID,
                asOfMs: nil,
                includeArchived: true
            )
            accountSnapshots = snapshots
            netWorthSummary = try environment.accountRepository.netWorth(ledgerID: ledgerID)
            netWorthTrend = (try? environment.insightsService.netWorthTrend(
                ledgerID: ledgerID,
                months: 6,
                referenceDate: Date()
            )) ?? []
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
            if ledger?.kind == .personal {
                let activeProfiles = try environment.workLogRepository.listProfiles(
                    ledgerID: ledgerID,
                    includeInactive: false
                )
                activeWorkProfileCount = activeProfiles.count
                let today = WorkHoursFormat.todayWorkDate()
                workUnloggedTodayCount = try environment.workLogRepository.unloggedActiveProfiles(
                    ledgerID: ledgerID,
                    workDate: today
                ).count
                if let profile = activeProfiles.first {
                    primaryWorkProfile = profile
                    let currentYM = WorkHoursFormat.currentYearMonth()
                    primaryWorkSummary = try environment.workLogRepository.monthlySummary(
                        profileID: profile.id,
                        year: currentYM.year,
                        month: currentYM.month
                    )
                    primaryWorkTodayLog = try environment.workLogRepository.listLogs(
                        profileID: profile.id,
                        fromDate: today,
                        toDate: today
                    ).first
                } else {
                    primaryWorkProfile = nil
                    primaryWorkSummary = nil
                    primaryWorkTodayLog = nil
                }
            } else {
                activeWorkProfileCount = 0
                workUnloggedTodayCount = 0
                primaryWorkProfile = nil
                primaryWorkSummary = nil
                primaryWorkTodayLog = nil
            }
            installmentSummary = try? environment.installmentPlanRepository.summary(ledgerID: ledgerID)
            wealthPanorama = try? environment.wealthRepository.wealthPanorama(ledgerID: ledgerID)
            ownedItemsSummary = try? environment.ownedItemRepository.summary(ledgerID: ledgerID)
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
        case .invalidCreditLimit: return "信用额度不能为负数"
        case .cannotCreateSystemReceivableAccount: return "不能手动创建系统待报销账户"
        case .cannotModifyReceivableAccount: return "系统待报销账户不支持修改或归档"
        case .cannotAdjustReceivableAccount: return "系统待报销账户不支持手动调整"
        case .balanceOverflow: return "调整差额超出计算范围"
        default: return "账户操作失败（\(accountError)）"
        }
    }
    if let ledgerError = error as? LedgerRepositoryError {
        switch ledgerError {
        case .invalidName: return "请输入名称"
        case .invalidCurrencyCode: return "货币代码须为 3 位英文字母"
        case .ledgerNotFound: return "未找到指定账本"
        case .categoryNotFound: return "未找到指定分类"
        case .cannotDeleteSystemCategory: return "系统默认分类不可删除"
        case .cannotDeleteCategoryWithChildren: return "请先删除子分类后再删除此分类"
        case .invalidCategoryHierarchy: return "分类最多支持两级且不可循环引用"
        default: return "账本或分类操作失败（\(ledgerError)）"
        }
    }
    if let budgetError = error as? BudgetRepositoryError {
        switch budgetError {
        case .invalidAmount: return "预算金额不能为负数"
        case .invalidYearMonth: return "预算月份格式无效"
        case .budgetNotFound: return "未找到指定预算"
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
