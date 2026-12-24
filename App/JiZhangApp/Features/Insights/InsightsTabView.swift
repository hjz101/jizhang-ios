import Charts
import LedgerCore
import SwiftUI

struct InsightsTabView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedYear: Int
    @State private var selectedMonth: Int
    @State private var refundMode: RefundAttributionMode = .byOccurrenceMonth

    @State private var activeLedger: Ledger?
    @State private var monthlySummary: MonthlySummary?
    @State private var monthlyTrend: [MonthlySummary] = []
    @State private var categoryBreakdown: [CategorySpendItem] = []
    @State private var dailyHeatmap: [DailySpendPoint] = []
    @State private var budgetPace: BudgetPace?
    @State private var investmentPnL: InvestmentPnLSummary?
    @State private var annualCompensation: AnnualCompensationSummary?

    @State private var selectedDay: DailySpendPoint?
    @State private var showBudgetEditor = false
    @State private var errorMessage: String?

    private static let gregorianCalendar = Calendar(identifier: .gregorian)
    private static let weekdayHeaders = ["日", "一", "二", "三", "四", "五", "六"]

    init() {
        let comps = Self.gregorianCalendar.dateComponents([.year, .month], from: Date())
        _selectedYear = State(initialValue: comps.year ?? 2026)
        _selectedMonth = State(initialValue: comps.month ?? 1)
    }

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    private var selectedYearMonth: String {
        String(format: "%04d-%02d", selectedYear, selectedMonth)
    }

    private struct TrendSeriesPoint: Identifiable {
        let id: String
        let month: Int
        let series: String
        let amountDouble: Double
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    VStack(spacing: 14) {
                        LiquidGlassMonthSwitcher(year: selectedYear, month: selectedMonth) { delta in
                            shiftMonth(by: delta)
                        }

                        refundModeBar

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                        }

                        if let monthlySummary {
                            summaryCard(monthlySummary)
                        }

                        trendChartCard

                        categoryBreakdownCard

                        dailyHeatmapCard

                        budgetPaceCard

                        if let investmentPnL {
                            investmentPnLCard(investmentPnL)
                        }

                        if activeLedger?.kind == .personal, let annualCompensation {
                            annualCompensationCard(annualCompensation)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("洞察")
            .sheet(isPresented: $showBudgetEditor) {
                BudgetEditorSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    yearMonth: selectedYearMonth,
                    currencyCode: currencyCode,
                    existingBudget: budgetPace?.budget
                ) {
                    loadData()
                }
            }
            .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)-\(selectedYear)-\(selectedMonth)-\(refundMode.rawValue)") {
                loadData()
            }
        }
    }

    private var refundModeBar: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let options: [(RefundAttributionMode, String)] = [
            (.byOccurrenceMonth, "按发生月冲减"),
            (.byOriginalExpenseMonth, "归属原消费月")
        ]

        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(options, id: \.0) { mode, label in
                    let isSelected = refundMode == mode
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            refundMode = mode
                        }
                    } label: {
                        Text(label)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(
                                Capsule()
                                    .fill(isSelected ? accent.opacity(0.92) : .clear)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(
                        isSelected ? .regular.tint(accent).interactive() : .regular.interactive(),
                        in: .capsule
                    )
                }
            }
        }
    }

    private func summaryCard(_ summary: MonthlySummary) -> some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("月度收支概览")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(refundMode == .byOccurrenceMonth ? "按发生月冲减" : "归属原消费月")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                summaryMetric(title: "净支出", value: summary.netExpenseMinor, tint: .primary)
                summaryMetric(title: "可支配收入", value: summary.disposableIncomeMinor, tint: incomeColor)
                summaryMetric(title: "总薪酬（含公积金）", value: summary.totalCompensationIncomeMinor, tint: accent)
                summaryMetric(title: "净结余", value: summary.netCashFlowMinor, tint: summary.netCashFlowMinor >= 0 ? incomeColor : expenseColor, showSign: true)
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func summaryMetric(title: String, value: Int64, tint: Color, showSign: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(Money.format(value, currencyCode: currencyCode, showSign: showSign))
                .font(.headline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045))
        )
    }

    private var trendChartCard: some View {
        let points: [TrendSeriesPoint] = monthlyTrend.flatMap { item in
            [
                TrendSeriesPoint(
                    id: "exp-\(item.month)",
                    month: item.month,
                    series: "净支出",
                    amountDouble: chartDouble(item.netExpenseMinor)
                ),
                TrendSeriesPoint(
                    id: "inc-\(item.month)",
                    month: item.month,
                    series: "可支配收入",
                    amountDouble: chartDouble(item.disposableIncomeMinor)
                )
            ]
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(String(selectedYear)) 年收支趋势")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("单位：\(currencyCode)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if monthlyTrend.allSatisfy({ $0.netExpenseMinor == 0 && $0.disposableIncomeMinor == 0 }) {
                Text("本年度暂无收支数据")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart(points) { point in
                    BarMark(
                        x: .value("月份", "\(point.month)月"),
                        y: .value("金额", point.amountDouble)
                    )
                    .foregroundStyle(by: .value("类型", point.series))
                    .position(by: .value("类型", point.series))
                    .opacity(point.month == selectedMonth ? 1.0 : 0.6)
                    .cornerRadius(3)
                }
                .chartForegroundStyleScale([
                    "净支出": environment.themeAccent.expenseColor(for: colorScheme),
                    "可支配收入": environment.themeAccent.incomeColor(for: colorScheme)
                ])
                .chartXAxis {
                    AxisMarks(values: .automatic) { value in
                        AxisValueLabel {
                            if let label = value.as(String.self) {
                                Text(label)
                                    .font(.caption2)
                            }
                        }
                    }
                }
                .chartLegend(position: .top, alignment: .leading)
                .frame(height: 190)
            }
        }
        .cardContainerStyle(padding: 16)
    }

    private var categoryBreakdownCard: some View {
        let positiveItems = categoryBreakdown.filter { $0.netAmountMinor > 0 }
        let positiveTotal = positiveItems.reduce(Int64(0)) { $0 + $1.netAmountMinor }

        return VStack(alignment: .leading, spacing: 12) {
            Text("分类净支出占比")
                .font(.subheadline.weight(.semibold))

            if categoryBreakdown.isEmpty {
                Text("本月暂无分类支出")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                if !positiveItems.isEmpty {
                    Chart(positiveItems) { item in
                        SectorMark(
                            angle: .value("净支出", chartDouble(item.netAmountMinor)),
                            innerRadius: .ratio(0.58),
                            angularInset: 1.5
                        )
                        .foregroundStyle(LedgerTheme.color(for: item.colorToken))
                        .cornerRadius(3)
                    }
                    .frame(height: 180)
                }

                VStack(spacing: 8) {
                    ForEach(categoryBreakdown) { item in
                        let sharePercent: Int = (positiveTotal > 0 && item.netAmountMinor > 0)
                            ? roundedPercent(Decimal(item.netAmountMinor) / Decimal(positiveTotal))
                            : 0
                        HStack(spacing: 10) {
                            Image(systemName: item.icon ?? "tag.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(LedgerTheme.color(for: item.colorToken))
                                .frame(width: 28, height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(LedgerTheme.color(for: item.colorToken).opacity(0.14))
                                )

                            Text(item.categoryName)
                                .font(.subheadline)
                                .lineLimit(1)

                            Spacer()

                            if item.netAmountMinor > 0 && positiveTotal > 0 {
                                Text("\(sharePercent)%")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }

                            Text(Money.format(item.netAmountMinor, currencyCode: currencyCode, showSign: item.netAmountMinor < 0))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(item.netAmountMinor < 0 ? .green : .primary)
                        }
                    }
                }
            }
        }
        .cardContainerStyle(padding: 16)
    }

    private var dailyHeatmapCard: some View {
        let leadingBlankCount = firstWeekdayOffset(year: selectedYear, month: selectedMonth)
        let maxDaily = dailyHeatmap.map(\.netExpenseMinor).filter { $0 > 0 }.max() ?? 0
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("每日消费热力图")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let selectedDay {
                    Text("\(selectedDay.dateString)：\(Money.format(selectedDay.netExpenseMinor, currencyCode: currencyCode))")
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                } else {
                    Text("轻点日期查看金额")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(Self.weekdayHeaders, id: \.self) { label in
                    Text(label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }

                ForEach(0..<leadingBlankCount, id: \.self) { _ in
                    Color.clear
                        .frame(height: 34)
                }

                ForEach(dailyHeatmap) { point in
                    let intensity = heatIntensity(value: point.netExpenseMinor, maxValue: maxDaily)
                    let isSelected = selectedDay?.id == point.id
                    Button {
                        selectedDay = point
                    } label: {
                        Text("\(point.day)")
                            .font(.caption2.weight(point.netExpenseMinor > 0 ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(intensity > 0.55 ? .white : .primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        point.netExpenseMinor > 0
                                            ? Color.orange.opacity(0.18 + intensity * 0.82)
                                            : Color.primary.opacity(0.04)
                                    )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(point.dateString) 净支出 \(Money.format(point.netExpenseMinor, currencyCode: currencyCode))")
                }
            }
        }
        .cardContainerStyle(padding: 16)
    }

    private var budgetPaceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("月度预算节奏")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(budgetPace == nil ? "设置预算" : "修改预算") {
                    showBudgetEditor = true
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            if let pace = budgetPace {
                let spentPct = roundedPercent(pace.spentRatio)
                let elapsedPct = roundedPercent(pace.elapsedMonthRatio)
                let spentFraction = clampedFraction(pace.spentRatio)
                let elapsedFraction = clampedFraction(pace.elapsedMonthRatio)
                let barColor: Color = pace.remainingMinor < 0 ? .red : (spentPct > elapsedPct + 10 ? .orange : .green)

                HStack {
                    Text("已用 \(Money.format(pace.spentMinor, currencyCode: currencyCode)) / \(Money.format(pace.limitMinor, currencyCode: currencyCode))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    if pace.remainingMinor >= 0 {
                        Text("剩余 \(Money.format(pace.remainingMinor, currencyCode: currencyCode))")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(barColor)
                    } else {
                        Text("超支 \(Money.format(Int64(clamping: pace.remainingMinor.magnitude), currencyCode: currencyCode))")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.red)
                    }
                }

                GeometryReader { geometry in
                    let width = geometry.size.width
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 12)

                        Capsule()
                            .fill(barColor)
                            .frame(width: max(width * spentFraction, spentFraction > 0 ? 8 : 0), height: 12)

                        Rectangle()
                            .fill(Color.primary.opacity(0.6))
                            .frame(width: 2, height: 18)
                            .offset(x: max(0, min(width - 2, width * elapsedFraction - 1)))
                    }
                    .frame(height: 18)
                }
                .frame(height: 18)

                HStack {
                    Text("消耗进度 \(spentPct)%")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("本月时间进度 \(elapsedPct)%")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("尚未设置月度总预算，点击右上角即可配置。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .cardContainerStyle(padding: 16)
    }

    private func investmentPnLCard(_ pnl: InvestmentPnLSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("本月投资估值盈亏")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(Money.format(pnl.totalValuationDeltaMinor, currencyCode: currencyCode, showSign: true))
                    .font(.headline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(pnl.totalValuationDeltaMinor >= 0 ? .green : .red)
            }

            if pnl.byAccount.isEmpty {
                Text("本月暂无估值变动记录。在「资产」中轻点投资账户并选择「估值盈亏」即可记录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Divider()
                ForEach(pnl.byAccount) { item in
                    HStack {
                        Text(item.accountName.isEmpty ? "已删除账户" : item.accountName)
                            .font(.caption)
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(Money.format(item.valuationDeltaMinor, currencyCode: currencyCode, showSign: true))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(item.valuationDeltaMinor >= 0 ? .green : .red)
                    }
                }
            }
        }
        .cardContainerStyle(padding: 16)
    }

    private func annualCompensationCard(_ comp: AnnualCompensationSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(String(comp.year)) 年薪酬与税费汇总")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("已确认 \(comp.recordCount) 个月")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if comp.recordCount == 0 {
                Text("本年度暂无已确认工资条。可在「资产」中点击「工资条」补录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    compRow("全年税前总包", comp.totalPackageMinor, bold: true, tint: .indigo)
                    compRow("累计税前收入", comp.totalGrossMinor)
                    compRow("累计实发到手", comp.totalNetPayMinor, tint: .green)
                    Divider()
                    compRow("累计个税", comp.totalTaxMinor, tint: .secondary)
                    compRow("累计社保（个人）", comp.totalSocialSecurityMinor, tint: .secondary)
                    compRow(
                        "累计公积金（个人+公司）",
                        comp.totalHousingFundMinor,
                        subtitle: "个人 \(Money.format(comp.totalHousingFundPersonalMinor, currencyCode: currencyCode)) · 公司 \(Money.format(comp.totalHousingFundCompanyMinor, currencyCode: currencyCode))",
                        tint: .teal
                    )
                }
            }
        }
        .cardContainerStyle(padding: 16)
    }

    private func compRow(
        _ title: String,
        _ amountMinor: Int64,
        subtitle: String? = nil,
        bold: Bool = false,
        tint: Color = .primary
    ) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(bold ? .subheadline.weight(.semibold) : .caption)
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(Money.format(amountMinor, currencyCode: currencyCode))
                .font(bold ? .headline.weight(.bold) : .subheadline.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
    }

    private func shiftMonth(by delta: Int) {
        let comps = DateComponents(year: selectedYear, month: selectedMonth + delta, day: 1)
        if let date = Self.gregorianCalendar.date(from: comps) {
            let next = Self.gregorianCalendar.dateComponents([.year, .month], from: date)
            selectedYear = next.year ?? selectedYear
            selectedMonth = next.month ?? selectedMonth
            selectedDay = nil
        }
    }

    private func loadData() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            let ledger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
            activeLedger = ledger
            guard let ledgerID = ledger?.id else { return }

            monthlySummary = try environment.insightsService.monthlySummary(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth,
                refundMode: refundMode
            )
            monthlyTrend = try environment.insightsService.monthlyTrend(
                ledgerID: ledgerID,
                year: selectedYear,
                refundMode: refundMode
            )
            categoryBreakdown = try environment.insightsService.categoryBreakdown(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth,
                refundMode: refundMode
            )
            dailyHeatmap = try environment.insightsService.dailyHeatmap(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth,
                refundMode: refundMode
            )
            if let currentDay = selectedDay {
                selectedDay = dailyHeatmap.first(where: { $0.id == currentDay.id })
            }
            budgetPace = try environment.insightsService.budgetPace(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth,
                referenceDate: Date(),
                refundMode: refundMode
            )

            let range = Self.monthRangeMs(year: selectedYear, month: selectedMonth)
            investmentPnL = try environment.insightsService.investmentPnL(
                ledgerID: ledgerID,
                fromMs: range.fromMs,
                toMs: range.toMs
            )

            if ledger?.kind == .personal {
                annualCompensation = try environment.salaryRepository.annualSummary(
                    ledgerID: ledgerID,
                    year: selectedYear
                )
            } else {
                annualCompensation = nil
            }
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func chartDouble(_ minorUnits: Int64) -> Double {
        let decimal = Decimal(minorUnits) / Decimal(100)
        return NSDecimalNumber(decimal: decimal).doubleValue
    }

    private func clampedFraction(_ ratio: Decimal) -> CGFloat {
        guard !ratio.isNaN else { return 0 }
        let value = NSDecimalNumber(decimal: ratio).doubleValue
        return CGFloat(min(max(value, 0), 1))
    }

    private func heatIntensity(value: Int64, maxValue: Int64) -> Double {
        guard value > 0, maxValue > 0 else { return 0 }
        let ratio = Decimal(value) / Decimal(maxValue)
        return min(max(NSDecimalNumber(decimal: ratio).doubleValue, 0), 1)
    }

    private func firstWeekdayOffset(year: Int, month: Int) -> Int {
        guard let firstDate = Self.gregorianCalendar.date(from: DateComponents(year: year, month: month, day: 1)) else {
            return 0
        }
        // Gregorian weekday: 1 = Sunday ... 7 = Saturday
        return max(0, Self.gregorianCalendar.component(.weekday, from: firstDate) - 1)
    }

    private static func monthRangeMs(year: Int, month: Int) -> (fromMs: Int64, toMs: Int64) {
        let startDate = gregorianCalendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? Date()
        let nextMonth = gregorianCalendar.date(byAdding: .month, value: 1, to: startDate) ?? startDate
        let fromMs = Int64((startDate.timeIntervalSince1970 * 1000).rounded())
        let endExclusiveMs = Int64((nextMonth.timeIntervalSince1970 * 1000).rounded())
        return (fromMs, max(fromMs, endExclusiveMs - 1))
    }
}

private struct BudgetEditorSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let yearMonth: String
    let currencyCode: String
    let existingBudget: Budget?
    let onSaved: () -> Void

    @State private var limitText: String
    @State private var isConfirmingDelete = false
    @State private var errorMessage: String?

    init(
        ledgerID: UUID,
        yearMonth: String,
        currencyCode: String,
        existingBudget: Budget?,
        onSaved: @escaping () -> Void
    ) {
        self.ledgerID = ledgerID
        self.yearMonth = yearMonth
        self.currencyCode = currencyCode
        self.existingBudget = existingBudget
        self.onSaved = onSaved
        _limitText = State(initialValue: existingBudget.map { plainMinorString($0.limitMinor) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("月度总预算（\(currencyCode)）")
                        Spacer()
                        TextField("如 5000.00", text: $limitText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 140)
                    }
                } header: {
                    Text("\(yearMonth) 生效预算")
                } footer: {
                    Text("设置后将从 \(yearMonth) 起作为月度总预算基准，后续月份未单独覆盖时将自动沿用。")
                }

                if let existingBudget {
                    Section {
                        Button(role: .destructive) {
                            isConfirmingDelete = true
                        } label: {
                            Text(existingBudget.yearMonth != yearMonth ? "清除 \(existingBudget.yearMonth) 预算" : "清除本月预算")
                                .frame(maxWidth: .infinity)
                        }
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
            .navigationTitle("设置月度预算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                }
            }
            .alert("确认清除预算", isPresented: $isConfirmingDelete) {
                Button("取消", role: .cancel) {}
                Button("清除", role: .destructive) {
                    deleteExistingBudget()
                }
            } message: {
                if let existingBudget {
                    Text("将删除 \(existingBudget.yearMonth) 设置的月度总预算（\(Money.format(existingBudget.limitMinor, currencyCode: currencyCode))）。")
                }
            }
        }
    }

    private func deleteExistingBudget() {
        guard let existingBudget else { return }
        do {
            try environment.budgetRepository.deleteBudget(
                id: existingBudget.id,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func save() {
        do {
            let trimmed = limitText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                errorMessage = "请输入预算金额"
                return
            }
            let limitMinor = try Money.parseMinorUnits(trimmed)
            guard limitMinor > 0 else {
                errorMessage = "预算金额必须大于 0"
                return
            }
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
            let budget = Budget(
                ledgerID: ledgerID,
                categoryID: nil,
                period: .monthly,
                yearMonth: yearMonth,
                limitMinor: limitMinor,
                createdBy: environment.localUserID,
                updatedBy: environment.localUserID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try environment.budgetRepository.upsertBudget(budget, actorID: environment.localUserID)
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
