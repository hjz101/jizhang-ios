import Charts
import LedgerCore
import SwiftUI

struct WealthPanoramaView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    private enum Segment: String, CaseIterable, Identifiable {
        case panorama
        case portfolio
        case loans

        var id: String { rawValue }
        var title: String {
            switch self {
            case .panorama: "净资产全景"
            case .portfolio: "投资持仓"
            case .loans: "房贷 / 车贷"
            }
        }
    }

    @State private var segment: Segment = .panorama
    @State private var panorama: WealthPanoramaSummary?
    @State private var snapshots: [NetWorthDailySnapshot] = []
    @State private var portfolio: PortfolioSummary?
    @State private var loans: [LoanMortgage] = []
    @State private var currencyCode = "CNY"
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    @State private var showCreateHolding = false
    @State private var tradeTargetHolding: InvestmentHolding?
    @State private var priceUpdateHolding: InvestmentHolding?
    @State private var priceUpdateText = ""

    @State private var showCreateLoan = false
    @State private var prepayTargetLoan: LoanMortgage?
    @State private var rateTargetLoan: LoanMortgage?
    @State private var rateUpdateText = ""

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    Picker("模块", selection: $segment) {
                        ForEach(Segment.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.vertical, 2)

                    if let statusMessage {
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: environment.themeAccent.incomeColor(for: colorScheme), padding: 12, cornerRadius: 16)
                    }

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 16)
                    }

                    switch segment {
                    case .panorama:
                        panoramaContent(accent: accent)
                    case .portfolio:
                        portfolioContent(accent: accent)
                    case .loans:
                        loansContent(accent: accent)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("财富全景引擎")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        showCreateHolding = true
                    } label: {
                        Label("新增投资持仓", systemImage: "chart.line.uptrend.xyaxis")
                    }
                    Button {
                        showCreateLoan = true
                    } label: {
                        Label("新增房贷 / 车贷", systemImage: "house.fill")
                    }
                    Button {
                        captureSnapshot()
                    } label: {
                        Label("记录今日净资产快照", systemImage: "camera.metering.center.weighted")
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
        .sheet(isPresented: $showCreateHolding) {
            CreateHoldingSheet(currencyCode: currencyCode) {
                reloadData()
            }
        }
        .sheet(item: $tradeTargetHolding) { holding in
            RecordInvestmentTradeSheet(holding: holding, currencyCode: currencyCode) {
                reloadData()
            }
        }
        .sheet(isPresented: $showCreateLoan) {
            CreateLoanSheet(currencyCode: currencyCode) {
                reloadData()
            }
        }
        .sheet(item: $prepayTargetLoan) { loan in
            LoanPrepaymentSimulatorSheet(loan: loan, currencyCode: currencyCode) {
                reloadData()
            }
        }
        .alert("更新最新净值 / 现价", isPresented: Binding(
            get: { priceUpdateHolding != nil },
            set: { if !$0 { priceUpdateHolding = nil } }
        )) {
            TextField("例如 4.1250", text: $priceUpdateText)
                .keyboardType(.decimalPad)
            Button("取消", role: .cancel) { priceUpdateHolding = nil }
            Button("保存") {
                commitPriceUpdate()
            }
        } message: {
            Text("输入「\(priceUpdateHolding?.name ?? "")」当前单价或基金净值（支持最多 4 位小数）。")
        }
        .alert("调整贷款年利率（LPR）", isPresented: Binding(
            get: { rateTargetLoan != nil },
            set: { if !$0 { rateTargetLoan = nil } }
        )) {
            TextField("例如 3.30（代表 3.30%）", text: $rateUpdateText)
                .keyboardType(.decimalPad)
            Button("取消", role: .cancel) { rateTargetLoan = nil }
            Button("保存") {
                commitRateUpdate()
            }
        } message: {
            Text("调整「\(rateTargetLoan?.title ?? "")」剩余期数执行年利率（%）。")
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            reloadData()
        }
    }

    // MARK: - Panorama Tab

    @ViewBuilder
    private func panoramaContent(accent: Color) -> some View {
        if let p = panorama {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("全景净资产（含持仓与贷款）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.8))
                    Spacer()
                    Button {
                        captureSnapshot()
                    } label: {
                        Label("记今日快照", systemImage: "camera.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.white.opacity(0.22)))
                    }
                    .buttonStyle(.plain)
                }

                Text(environment.maskedMoney(p.netWorthMinor, currencyCode: currencyCode))
                    .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("全景总资产")
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.75))
                        Text(environment.maskedMoney(p.totalAssetsMinor, currencyCode: currencyCode))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("全景总负债")
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.75))
                        Text(environment.maskedMoney(p.totalLiabilitiesMinor, currencyCode: currencyCode))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(p.totalLiabilitiesMinor > 0 ? Color(hex: 0xFFB4B4) : .white)
                    }
                }
            }
            .liquidGlassHeroCard(padding: 18, cornerRadius: 24)

            // Snapshot trend chart
            VStack(alignment: .leading, spacing: 10) {
                GlassSectionHeader(title: "历史净资产快照曲线", trailing: "\(snapshots.count) 个采样点")
                if snapshots.count >= 2 {
                    Chart(snapshots) { point in
                        let val = Double(point.netWorthMinor) / 100.0
                        AreaMark(
                            x: .value("日期", point.snapshotDate),
                            y: .value("净资产", val)
                        )
                        .foregroundStyle(accent.opacity(0.22))
                        LineMark(
                            x: .value("日期", point.snapshotDate),
                            y: .value("净资产", val)
                        )
                        .foregroundStyle(accent)
                        .lineStyle(StrokeStyle(lineWidth: 2.4))
                    }
                    .frame(height: 170)
                    .chartXAxis(.hidden)
                } else {
                    Text("每天点击「记今日快照」（或资产变动后自动留痕），满 2 天即可呈现完整净资产增长曲线。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                }
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)

            // Breakdown
            VStack(alignment: .leading, spacing: 10) {
                GlassSectionHeader(title: "资产与负债构成")
                panoramaRow("账户与现金", amount: p.cashAccountsMinor, color: .blue)
                panoramaRow("投资持仓市值", amount: p.investmentMarketMinor, color: .teal)
                panoramaRow("待报销 / 债权", amount: p.receivablesMinor, color: .orange)
                Divider().opacity(0.45)
                panoramaRow("信用卡账单负债", amount: -p.creditDebtMinor, color: .red)
                panoramaRow("房贷 / 车贷剩余本金", amount: -p.loanLiabilityMinor, color: .pink)
                if p.monthlyLoanPaymentMinor > 0 {
                    Divider().opacity(0.45)
                    panoramaRow("下月贷款应还月供", amount: p.monthlyLoanPaymentMinor, color: .indigo)
                }
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)
        }
    }

    private func panoramaRow(_ title: String, amount: Int64, color: Color) -> some View {
        HStack {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
            Text(environment.maskedMoney(amount, currencyCode: currencyCode))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(amount < 0 ? Color.red : Color.primary)
        }
    }

    // MARK: - Portfolio Tab

    @ViewBuilder
    private func portfolioContent(accent: Color) -> some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)

        if let portfolio {
            let totalPnL = portfolio.totalUnrealizedPnLMinor + portfolio.totalRealizedPnLMinor
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("投资组合总市值")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("综合收益率 \(roundedPercent(portfolio.overallReturnRatio))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(totalPnL >= 0 ? incomeColor : expenseColor)
                }
                Text(environment.maskedMoney(portfolio.totalMarketValueMinor, currencyCode: currencyCode))
                    .font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("持仓浮盈亏")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(environment.maskedMoney(portfolio.totalUnrealizedPnLMinor, currencyCode: currencyCode))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(portfolio.totalUnrealizedPnLMinor >= 0 ? incomeColor : expenseColor)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("已实现盈亏 + 分红")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(environment.maskedMoney(portfolio.totalRealizedPnLMinor, currencyCode: currencyCode))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(portfolio.totalRealizedPnLMinor >= 0 ? incomeColor : expenseColor)
                    }
                }
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)

            if portfolio.holdings.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "chart.pie")
                        .font(.title)
                        .foregroundStyle(accent)
                    Text("尚未添加股票、ETF、基金或黄金持仓")
                        .font(.subheadline.weight(.medium))
                    Button {
                        showCreateHolding = true
                    } label: {
                        Label("添加第一笔持仓", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(accent))
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .cardContainerStyle(padding: 24, cornerRadius: 22)
            } else {
                ForEach(portfolio.holdings) { val in
                    holdingCard(val, accent: accent, incomeColor: incomeColor, expenseColor: expenseColor)
                }
            }
        }
    }

    private func holdingCard(
        _ val: HoldingValuation,
        accent: Color,
        incomeColor: Color,
        expenseColor: Color
    ) -> some View {
        let h = val.holding
        let pnlColor = val.unrealizedPnLMinor >= 0 ? incomeColor : expenseColor

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: h.assetClass.systemImage)
                    .foregroundStyle(accent)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(accent.opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(h.name)
                        .font(.subheadline.weight(.semibold))
                    Text("\(h.symbol) · \(h.assetClass.displayName) · \(WealthScale.formatMicros(h.unitsMicros)) 份")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(environment.maskedMoney(val.marketValueMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                    Text("浮盈 \(environment.maskedMoney(val.unrealizedPnLMinor, currencyCode: currencyCode))")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(pnlColor)
                }
            }

            HStack(spacing: 12) {
                Text("成本均价 \(WealthScale.formatMicros(h.avgCostMicros))")
                Text("现价 \(WealthScale.formatMicros(h.latestPriceMicros))")
                Spacer()
                Text("分红 \(environment.maskedMoney(h.totalDividendsMinor, currencyCode: currencyCode))")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button {
                    tradeTargetHolding = h
                } label: {
                    Label("买卖 / 定投 / 分红", systemImage: "arrow.left.arrow.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)

                Button {
                    priceUpdateText = WealthScale.formatMicros(h.latestPriceMicros)
                    priceUpdateHolding = h
                } label: {
                    Label("更新净值", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(accent.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 20)
        .contextMenu {
            Button(role: .destructive) {
                deleteHolding(h)
            } label: {
                Label("删除持仓", systemImage: "trash")
            }
        }
    }

    // MARK: - Loans Tab

    @ViewBuilder
    private func loansContent(accent: Color) -> some View {
        let totalDebt = loans.reduce(Int64(0)) { $0 + $1.remainingPrincipalMinor }
        let monthlyTotal = loans.reduce(Int64(0)) { $0 + (LoanAmortizationEngine.nextPeriodPayment(for: $1)?.paymentMinor ?? 0) }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("在贷剩余总本金")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(environment.maskedMoney(totalDebt, currencyCode: currencyCode))
                        .font(.title2.weight(.bold).monospacedDigit())
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("本月合计月供")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(environment.maskedMoney(monthlyTotal, currencyCode: currencyCode))
                        .font(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.pink)
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)

        if loans.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "house.and.flag")
                    .font(.title)
                    .foregroundStyle(accent)
                Text("暂无房贷 / 车贷记录")
                    .font(.subheadline.weight(.medium))
                Button {
                    showCreateLoan = true
                } label: {
                    Label("添加房贷 / 车贷并测算省息", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .cardContainerStyle(padding: 24, cornerRadius: 22)
        } else {
            ForEach(loans) { loan in
                loanCard(loan, accent: accent)
            }
        }
    }

    private func loanCard(_ loan: LoanMortgage, accent: Color) -> some View {
        let next = LoanAmortizationEngine.nextPeriodPayment(for: loan)
        let ratePct = String(format: "%.2f%%", Double(loan.annualRateBps) / 100.0)
        let progress = loan.principalMinor > 0
            ? min(1.0, max(0.0, Double(loan.principalMinor - loan.remainingPrincipalMinor) / Double(loan.principalMinor)))
            : 1.0

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(loan.title)
                        .font(.subheadline.weight(.semibold))
                    Text("\(loan.loanType.displayName) · \(loan.repaymentMethod.displayName) · 年利率 \(ratePct)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("剩 \(loan.remainingMonths) 期")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.pink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.pink.opacity(0.14)))
            }

            ProgressView(value: progress)
                .tint(accent)

            HStack {
                Text("剩余本金 \(environment.maskedMoney(loan.remainingPrincipalMinor, currencyCode: currencyCode))")
                    .font(.caption.monospacedDigit())
                Spacer()
                if let next {
                    Text("下期月供 \(environment.maskedMoney(next.paymentMinor, currencyCode: currencyCode))（本 \(environment.maskedMoney(next.principalMinor, currencyCode: currencyCode)) / 息 \(environment.maskedMoney(next.interestMinor, currencyCode: currencyCode))）")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    prepayTargetLoan = loan
                } label: {
                    Label("提前还款模拟", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.indigo.gradient))
                }
                .buttonStyle(.plain)

                Button {
                    payOneMonth(loan)
                } label: {
                    Text("记本期已还")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(accent.opacity(0.14)))
                }
                .buttonStyle(.plain)

                Button {
                    rateUpdateText = String(format: "%.2f", Double(loan.annualRateBps) / 100.0)
                    rateTargetLoan = loan
                } label: {
                    Text("LPR 调息")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 20)
        .contextMenu {
            Button(role: .destructive) {
                deleteLoan(loan)
            } label: {
                Label("删除贷款", systemImage: "trash")
            }
        }
    }

    // MARK: - Actions

    private func reloadData() {
        do {
            let ledgerID = environment.activeLedgerID
            if let ledger = try environment.ledgerRepository.listLedgers().first(where: { $0.id == ledgerID }) {
                currencyCode = ledger.currencyCode
            }
            panorama = try environment.wealthRepository.wealthPanorama(ledgerID: ledgerID)
            snapshots = try environment.wealthRepository.listSnapshots(ledgerID: ledgerID)
            portfolio = try environment.wealthRepository.portfolioSummary(ledgerID: ledgerID)
            loans = try environment.wealthRepository.listLoans(ledgerID: ledgerID)
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func captureSnapshot() {
        do {
            let snap = try environment.wealthRepository.recordOrUpdateDailySnapshot(ledgerID: environment.activeLedgerID)
            statusMessage = "已记录 \(snap.snapshotDate) 净资产快照：\(Money.format(snap.netWorthMinor, currencyCode: currencyCode))"
            errorMessage = nil
            reloadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func commitPriceUpdate() {
        guard let target = priceUpdateHolding else { return }
        guard let micros = WealthScale.parseMicros(priceUpdateText) else {
            errorMessage = "请输入有效的净值/单价数字。"
            return
        }
        do {
            _ = try environment.wealthRepository.updateLatestPrice(holdingID: target.id, latestPriceMicros: micros)
            priceUpdateHolding = nil
            statusMessage = "已更新「\(target.name)」最新价为 \(WealthScale.formatMicros(micros))"
            environment.notifyMutation()
            reloadData()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func commitRateUpdate() {
        guard let target = rateTargetLoan else { return }
        let cleaned = rateUpdateText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dec = Decimal(string: cleaned), dec >= 0, dec <= 50 else {
            errorMessage = "请输入 0 ~ 50 之间的年利率百分比。"
            return
        }
        var scaled = dec * Decimal(100)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        let bps = NSDecimalNumber(decimal: rounded).intValue
        do {
            _ = try environment.wealthRepository.updateLoanRate(loanID: target.id, newAnnualRateBps: bps)
            rateTargetLoan = nil
            statusMessage = "已将「\(target.title)」年利率调整为 \(cleaned)%"
            environment.notifyMutation()
            reloadData()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func payOneMonth(_ loan: LoanMortgage) {
        do {
            let result = try environment.wealthRepository.recordMonthlyPayment(loanID: loan.id)
            statusMessage = "「\(loan.title)」已核销第 \(result.loan.paidMonths) 期（还本 \(Money.format(result.period.principalMinor, currencyCode: currencyCode))，利息 \(Money.format(result.period.interestMinor, currencyCode: currencyCode))）"
            environment.notifyMutation()
            reloadData()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteHolding(_ h: InvestmentHolding) {
        try? environment.wealthRepository.deleteHolding(id: h.id)
        environment.notifyMutation()
        reloadData()
    }

    private func deleteLoan(_ l: LoanMortgage) {
        try? environment.wealthRepository.deleteLoan(id: l.id)
        environment.notifyMutation()
        reloadData()
    }
}

// MARK: - Sub-sheets

private struct CreateHoldingSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let currencyCode: String
    let onSaved: () -> Void

    @State private var symbol = ""
    @State private var name = ""
    @State private var assetClass: InvestmentAssetClass = .etf
    @State private var unitsText = ""
    @State private var costText = ""
    @State private var priceText = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("标的信息") {
                    TextField("代码（如 510300 / AAPL / AU9999）", text: $symbol)
                        .textInputAutocapitalization(.characters)
                    TextField("名称（如 沪深300 ETF / 积存金）", text: $name)
                    Picker("资产类别", selection: $assetClass) {
                        ForEach(InvestmentAssetClass.allCases, id: \.self) { cls in
                            Text(cls.displayName).tag(cls)
                        }
                    }
                }
                Section("初始持仓（支持 4 位小数）") {
                    TextField("持有份额（如 1000 或 12.5）", text: $unitsText).keyboardType(.decimalPad)
                    TextField("成本均价（元）", text: $costText).keyboardType(.decimalPad)
                    TextField("最新净值/现价（留空同成本）", text: $priceText).keyboardType(.decimalPad)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("新增投资持仓")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.fontWeight(.semibold)
                }
            }
        }
    }

    private func save() {
        let units = unitsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : (WealthScale.parseMicros(unitsText) ?? -1)
        let cost = costText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : (WealthScale.parseMicros(costText) ?? -1)
        let price = priceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : WealthScale.parseMicros(priceText)
        guard units >= 0, cost >= 0 else {
            errorMessage = "份额或价格格式无效。"
            return
        }
        do {
            _ = try environment.wealthRepository.createHolding(
                ledgerID: environment.activeLedgerID,
                symbol: symbol,
                name: name,
                assetClass: assetClass,
                currencyCode: currencyCode,
                initialUnitsMicros: units,
                initialAvgCostMicros: cost,
                latestPriceMicros: price
            )
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct RecordInvestmentTradeSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let holding: InvestmentHolding
    let currencyCode: String
    let onSaved: () -> Void

    @State private var tradeType: InvestmentTradeType = .dca
    @State private var unitsText = ""
    @State private var priceText = ""
    @State private var dividendAmountText = ""
    @State private var feeText = ""
    @State private var note = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("交易方向 · \(holding.name)") {
                    Picker("类型", selection: $tradeType) {
                        ForEach(InvestmentTradeType.allCases, id: \.self) { t in
                            Text(t.displayName).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                if tradeType == .dividend {
                    Section("分红实收") {
                        TextField("分红金额（元）", text: $dividendAmountText).keyboardType(.decimalPad)
                    }
                } else {
                    Section("成交明细") {
                        TextField("成交份额（支持 4 位小数）", text: $unitsText).keyboardType(.decimalPad)
                        TextField("成交单价 / 净值（元）", text: $priceText).keyboardType(.decimalPad)
                        TextField("手续费（元，可选）", text: $feeText).keyboardType(.decimalPad)
                    }
                }
                Section("备注") {
                    TextField("例如 每周定投 / 止盈减仓", text: $note)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("记录交易")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("记账") { save() }.fontWeight(.semibold)
                }
            }
        }
    }

    private func save() {
        do {
            let fee = try parseNonNegativeMinor(feeText)
            if tradeType == .dividend {
                let amt = try Money.parseMinorUnits(dividendAmountText.trimmingCharacters(in: .whitespacesAndNewlines))
                _ = try environment.wealthRepository.recordTrade(
                    holdingID: holding.id,
                    tradeType: .dividend,
                    unitsMicros: 0,
                    priceMicros: 0,
                    totalAmountMinor: amt,
                    note: note.isEmpty ? nil : note
                )
            } else {
                guard let u = WealthScale.parseMicros(unitsText),
                      let p = WealthScale.parseMicros(priceText) else {
                    errorMessage = "请输入有效份额和单价。"
                    return
                }
                _ = try environment.wealthRepository.recordTrade(
                    holdingID: holding.id,
                    tradeType: tradeType,
                    unitsMicros: u,
                    priceMicros: p,
                    feeMinor: fee,
                    note: note.isEmpty ? nil : note
                )
            }
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct CreateLoanSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let currencyCode: String
    let onSaved: () -> Void

    @State private var title = ""
    @State private var loanType: LoanType = .mortgageCommercial
    @State private var method: LoanRepaymentMethod = .equalInstallment
    @State private var principalText = ""
    @State private var remainingText = ""
    @State private var rateText = "3.45"
    @State private var totalMonthsText = "360"
    @State private var paidMonthsText = "0"
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("贷款信息") {
                    TextField("贷款名称（如 首套房商贷 / 车贷）", text: $title)
                    Picker("类型", selection: $loanType) {
                        ForEach(LoanType.allCases, id: \.self) { t in Text(t.displayName).tag(t) }
                    }
                    Picker("还款方式", selection: $method) {
                        ForEach(LoanRepaymentMethod.allCases, id: \.self) { m in Text(m.displayName).tag(m) }
                    }
                }
                Section("金额与利率") {
                    TextField("贷款总本金（元，如 1000000）", text: $principalText).keyboardType(.decimalPad)
                    TextField("当前剩余本金（留空同总本金）", text: $remainingText).keyboardType(.decimalPad)
                    TextField("执行年利率（%，如 3.45）", text: $rateText).keyboardType(.decimalPad)
                    TextField("总期数（月，30年=360）", text: $totalMonthsText).keyboardType(.numberPad)
                    TextField("已还期数（月）", text: $paidMonthsText).keyboardType(.numberPad)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("新增房贷 / 车贷")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.fontWeight(.semibold)
                }
            }
        }
    }

    private func save() {
        do {
            let principal = try Money.parseMinorUnits(principalText.trimmingCharacters(in: .whitespacesAndNewlines))
            let remaining: Int64? = remainingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : try Money.parseMinorUnits(remainingText.trimmingCharacters(in: .whitespacesAndNewlines))
            guard let rateDec = Decimal(string: rateText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let totalM = Int(totalMonthsText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let paidM = Int(paidMonthsText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                errorMessage = "请检查利率与期数输入。"
                return
            }
            var scaled = rateDec * Decimal(100)
            var rounded = Decimal()
            NSDecimalRound(&rounded, &scaled, 0, .plain)
            let bps = NSDecimalNumber(decimal: rounded).intValue

            let nowComps = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date())
            let ym = String(format: "%04d-%02d", nowComps.year ?? 2026, nowComps.month ?? 1)

            _ = try environment.wealthRepository.createLoan(
                ledgerID: environment.activeLedgerID,
                title: title,
                loanType: loanType,
                repaymentMethod: method,
                principalMinor: principal,
                remainingPrincipalMinor: remaining,
                annualRateBps: bps,
                totalMonths: totalM,
                paidMonths: paidM,
                startYearMonth: ym
            )
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct LoanPrepaymentSimulatorSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let loan: LoanMortgage
    let currencyCode: String
    let onApplied: () -> Void

    @State private var extraText = "100000"
    @State private var selectedStrategy: PrepaymentStrategy = .shortenTerm
    @State private var errorMessage: String?

    private var extraMinor: Int64 {
        (try? Money.parseMinorUnits(extraText.trimmingCharacters(in: .whitespacesAndNewlines))) ?? 0
    }

    private var simShorten: PrepaymentSimulationResult {
        LoanAmortizationEngine.simulatePrepayment(
            remainingPrincipalMinor: loan.remainingPrincipalMinor,
            annualRateBps: loan.annualRateBps,
            remainingMonths: loan.remainingMonths,
            method: loan.repaymentMethod,
            extraPrepaymentMinor: extraMinor,
            strategy: .shortenTerm
        )
    }

    private var simReduce: PrepaymentSimulationResult {
        LoanAmortizationEngine.simulatePrepayment(
            remainingPrincipalMinor: loan.remainingPrincipalMinor,
            annualRateBps: loan.annualRateBps,
            remainingMonths: loan.remainingMonths,
            method: loan.repaymentMethod,
            extraPrepaymentMinor: extraMinor,
            strategy: .reduceMonthlyPayment
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("提前还款金额（元）") {
                    TextField("例如 100000", text: $extraText)
                        .keyboardType(.decimalPad)
                        .font(.title3.weight(.bold).monospacedDigit())
                    Text("当前剩余本金：\(Money.format(loan.remainingPrincipalMinor, currencyCode: currencyCode)) · 剩余 \(loan.remainingMonths) 期")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("方案 A · 缩短年限（月供基本不变）") {
                    LabeledContent("累计省息", value: Money.format(simShorten.savedInterestMinor, currencyCode: currencyCode))
                        .foregroundStyle(.green)
                    LabeledContent("缩短期限", value: "\(simShorten.monthsSaved) 个月（剩 \(simShorten.newRemainingMonths) 期）")
                    LabeledContent("新月供", value: Money.format(simShorten.newMonthlyPaymentMinor, currencyCode: currencyCode))
                }

                Section("方案 B · 年限不变（降低月供）") {
                    LabeledContent("累计省息", value: Money.format(simReduce.savedInterestMinor, currencyCode: currencyCode))
                        .foregroundStyle(.blue)
                    LabeledContent("月供下降", value: "\(Money.format(simReduce.oldMonthlyPaymentMinor, currencyCode: currencyCode)) → \(Money.format(simReduce.newMonthlyPaymentMinor, currencyCode: currencyCode))")
                    LabeledContent("剩余期数", value: "\(simReduce.newRemainingMonths) 期")
                }

                Section("确认实际执行提前还款") {
                    Picker("执行策略", selection: $selectedStrategy) {
                        ForEach(PrepaymentStrategy.allCases, id: \.self) { s in
                            Text(s.displayName).tag(s)
                        }
                    }
                    Button("按此方案扣减剩余本金") {
                        applyNow()
                    }
                    .disabled(extraMinor <= 0)
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("提前还款省息对比")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }

    private func applyNow() {
        do {
            _ = try environment.wealthRepository.applyPrepayment(
                loanID: loan.id,
                extraPrepaymentMinor: extraMinor,
                strategy: selectedStrategy
            )
            environment.notifyMutation()
            onApplied()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
