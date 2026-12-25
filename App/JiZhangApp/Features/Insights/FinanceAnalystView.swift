import Charts
import LedgerCore
import SwiftUI

struct FinanceAnalystView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    private enum Mode: String, CaseIterable, Identifiable {
        case sqlAnalyst
        case cashflowSim

        var id: String { rawValue }
        var title: String {
            switch self {
            case .sqlAnalyst: "AI 财务问数 (SQL)"
            case .cashflowSim: "未来现金流推演"
            }
        }
    }

    @State private var mode: Mode = .sqlAnalyst
    @State private var currencyCode = "CNY"

    // SQL Analyst state
    @State private var questionInput = ""
    @State private var isQuerying = false
    @State private var latestResult: SQLAnalyticsResult?
    @State private var showSQLCode = false
    @State private var analystError: String?

    // Cashflow Simulator state
    @State private var startingNetLiquidYuan: Double = 50_000
    @State private var baselineIncomeYuan: Double = 15_000
    @State private var baselineExpenseYuan: Double = 8_000
    @State private var incomeDeltaYuan: Double = 2_000
    @State private var expenseCutYuan: Double = 1_000
    @State private var annualYieldPct: Double = 2.5
    @State private var horizonMonths: Int = 24
    @State private var oneTimePurchaseYuan: Double = 0
    @State private var oneTimeMonth: Int = 6
    @State private var savingsTargetYuan: Double = 200_000
    @State private var hasLoadedBaseline = false

    private var simulationInput: CashflowSimulationInput {
        CashflowSimulationInput(
            startingNetLiquidMinor: Int64((startingNetLiquidYuan * 100).rounded()),
            baselineMonthlyIncomeMinor: Int64((baselineIncomeYuan * 100).rounded()),
            baselineMonthlyExpenseMinor: Int64((baselineExpenseYuan * 100).rounded()),
            monthlyIncomeDeltaMinor: Int64((incomeDeltaYuan * 100).rounded()),
            monthlyExpenseCutMinor: Int64((expenseCutYuan * 100).rounded()),
            annualYieldBps: Int((annualYieldPct * 100).rounded()),
            horizonMonths: horizonMonths,
            oneTimePurchaseMinor: Int64((oneTimePurchaseYuan * 100).rounded()),
            oneTimePurchaseMonth: oneTimeMonth,
            savingsTargetMinor: Int64((savingsTargetYuan * 100).rounded())
        )
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    Picker("分析模式", selection: $mode) {
                        ForEach(Mode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)

                    switch mode {
                    case .sqlAnalyst:
                        sqlAnalystContent(accent: accent)
                    case .cashflowSim:
                        cashflowSimContent(accent: accent)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("AI 财务分析师与推演")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            loadInitialContext()
        }
    }

    // MARK: - SQL Analyst

    @ViewBuilder
    private func sqlAnalystContent(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(
                title: "安全只读 SQL 财务问数",
                trailing: environment.byokConfiguration.isEnabled ? "BYOK 已就绪" : "纯离线模板"
            )

            HStack(spacing: 8) {
                TextField("问你的账本（如：22点后熬夜消费 / 最烧钱商户）", text: $questionInput)
                    .font(.subheadline)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
                    .submitLabel(.search)
                    .onSubmit { runNaturalQuestion() }

                Button {
                    runNaturalQuestion()
                } label: {
                    if isQuerying {
                        ProgressView().tint(.white).controlSize(.small)
                            .frame(width: 44, height: 40)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(accent))
                    } else {
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 40)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(accent))
                    }
                }
                .buttonStyle(.plain)
                .disabled(isQuerying || questionInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            // Quick offline presets
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PresetAnalyticsQuery.allCases) { preset in
                        Button {
                            runPreset(preset)
                        } label: {
                            Text(preset.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(accent.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Text("安全保障：所有查询均在 SQLite 只读快照中执行，严格拦截非 SELECT 语句与注入语法，默认仅查当前账本。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)

        if let analystError {
            Label(analystError, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 16)
        }

        if let res = latestResult {
            resultCard(res, accent: accent)
        }
    }

    private func resultCard(_ res: SQLAnalyticsResult, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(res.question)
                    .font(.headline.weight(.semibold))
                Spacer()
                Text(res.usedBYOK ? "BYOK SQL" : "本地引擎")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(res.usedBYOK ? .purple : accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill((res.usedBYOK ? Color.purple : accent).opacity(0.14)))
            }

            Text(res.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)

            if !res.chartPoints.isEmpty && res.chartType != .table {
                Chart(res.chartPoints.prefix(10)) { pt in
                    if res.chartType == .line {
                        LineMark(x: .value("项", pt.label), y: .value("数值", pt.value))
                            .foregroundStyle(accent)
                            .lineStyle(StrokeStyle(lineWidth: 2.5))
                        PointMark(x: .value("项", pt.label), y: .value("数值", pt.value))
                            .foregroundStyle(accent)
                    } else {
                        BarMark(x: .value("项", pt.label), y: .value("数值", pt.value))
                            .foregroundStyle(accent.gradient)
                            .cornerRadius(6)
                    }
                }
                .frame(height: 185)
            }

            if res.rows.isEmpty {
                Text("当前条件下暂无匹配数据。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 6) {
                    HStack {
                        ForEach(res.columns.indices, id: \.self) { idx in
                            Text(res.columns[idx])
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: idx == 0 ? .leading : .trailing)
                        }
                    }
                    Divider().opacity(0.45)
                    ForEach(res.rows.prefix(15).indices, id: \.self) { rIdx in
                        let row = res.rows[rIdx]
                        HStack {
                            ForEach(row.indices, id: \.self) { cIdx in
                                Text(row[cIdx])
                                    .font(.caption.monospacedDigit())
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: cIdx == 0 ? .leading : .trailing)
                            }
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
            }

            DisclosureGroup("审计执行的只读 SQL", isExpanded: $showSQLCode) {
                Text(res.sql)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    // MARK: - Cashflow Simulator

    private struct SimChartSeriesPoint: Identifiable {
        let id: String
        let month: Int
        let series: String
        let balanceYuan: Double
    }

    @ViewBuilder
    private func cashflowSimContent(accent: Color) -> some View {
        let report = CashflowSimulatorService.simulate(simulationInput)
        let chartData: [SimChartSeriesPoint] = report.points.flatMap { pt in
            [
                SimChartSeriesPoint(id: "b-\(pt.monthIndex)", month: pt.monthIndex, series: "当前轨迹", balanceYuan: Double(pt.baselineBalanceMinor) / 100.0),
                SimChartSeriesPoint(id: "s-\(pt.monthIndex)", month: pt.monthIndex, series: "调优方案", balanceYuan: Double(pt.scenarioBalanceMinor) / 100.0)
            ]
        }

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("未来 \(horizonMonths) 个月期末净流动资产")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.82))
                Spacer()
                if let hit = report.targetReachedMonth {
                    Text(hit == 0 ? "目标已达成" : "第 \(hit) 个月达标")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.green.opacity(0.65)))
                }
            }

            Text(environment.maskedMoney(report.scenarioEndingMinor, currencyCode: currencyCode))
                .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("相比维持现状多攒")
                        .font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                    Text(environment.maskedMoney(report.netGainVsBaselineMinor, currencyCode: currencyCode, showSign: true))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(report.netGainVsBaselineMinor >= 0 ? Color(hex: 0xB8FFD1) : Color(hex: 0xFFB4B4))
                }
                Spacer()
                if let neg = report.firstNegativeMonth {
                    Text("⚠️ 第 \(neg) 个月现金流见底")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(hex: 0xFFB4B4))
                } else {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("推演期最低余额")
                            .font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                        Text(environment.maskedMoney(report.lowestScenarioBalanceMinor, currencyCode: currencyCode))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 24)

        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "双轨余额推演曲线（元）", trailing: "\(horizonMonths) 个月")
            Chart(chartData) { item in
                LineMark(
                    x: .value("月份", item.month),
                    y: .value("余额", item.balanceYuan)
                )
                .foregroundStyle(by: .value("方案", item.series))
                .lineStyle(StrokeStyle(lineWidth: item.series == "调优方案" ? 2.8 : 1.8, dash: item.series == "当前轨迹" ? [4, 4] : []))
            }
            .chartForegroundStyleScale(["当前轨迹": Color.secondary, "调优方案": accent])
            .frame(height: 190)
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)

        VStack(alignment: .leading, spacing: 14) {
            GlassSectionHeader(title: "推演参数沙盒（自动带入账本基线）")

            Picker("推演周期", selection: $horizonMonths) {
                Text("1 年").tag(12)
                Text("2 年").tag(24)
                Text("3 年").tag(36)
                Text("5 年").tag(60)
            }
            .pickerStyle(.segmented)

            sliderRow("月均收入基线", value: $baselineIncomeYuan, range: 0...100_000, step: 500, format: "¥%.0f")
            sliderRow("月均支出基线（含月供）", value: $baselineExpenseYuan, range: 0...80_000, step: 500, format: "¥%.0f")
            Divider().opacity(0.45)
            sliderRow("预期涨薪 / 副业增收", value: $incomeDeltaYuan, range: -10_000...25_000, step: 500, format: "%+.0f 元/月")
            sliderRow("每月削减冲动消费", value: $expenseCutYuan, range: 0...10_000, step: 200, format: "-¥%.0f/月")
            sliderRow("大额消费模拟（第 \(oneTimeMonth) 月）", value: $oneTimePurchaseYuan, range: 0...300_000, step: 5_000, format: "¥%.0f")
            sliderRow("闲钱理财年化收益", value: $annualYieldPct, range: 0...10, step: 0.5, format: "%.1f%%")
            sliderRow("阶段储蓄 / FIRE 目标", value: $savingsTargetYuan, range: 0...2_000_000, step: 10_000, format: "¥%.0f")
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func sliderRow(
        _ label: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.caption.weight(.semibold).monospacedDigit())
            }
            Slider(value: value, in: range, step: step)
        }
    }

    // MARK: - Actions

    private func loadInitialContext() {
        let ledgerID = environment.activeLedgerID
        if let ledger = try? environment.ledgerRepository.listLedgers().first(where: { $0.id == ledgerID }) {
            currencyCode = ledger.currencyCode
        }
        if !hasLoadedBaseline,
           let base = try? environment.cashflowSimulatorService.baselineInput(ledgerID: ledgerID, horizonMonths: horizonMonths) {
            startingNetLiquidYuan = Double(base.startingNetLiquidMinor) / 100.0
            baselineIncomeYuan = max(0, Double(base.baselineMonthlyIncomeMinor) / 100.0)
            baselineExpenseYuan = max(0, Double(base.baselineMonthlyExpenseMinor) / 100.0)
            savingsTargetYuan = max(100_000, (startingNetLiquidYuan + 100_000).rounded())
            hasLoadedBaseline = true
        }
        if latestResult == nil {
            runPreset(.topMerchants)
        }
    }

    private func runPreset(_ preset: PresetAnalyticsQuery) {
        analystError = nil
        do {
            latestResult = try environment.safeSQLAnalyticsEngine.runPreset(preset, ledgerID: environment.activeLedgerID)
        } catch {
            analystError = error.localizedDescription
        }
    }

    private func runNaturalQuestion() {
        let q = questionInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isQuerying = true
        analystError = nil
        let engine = environment.safeSQLAnalyticsEngine
        let ledgerID = environment.activeLedgerID
        let cfg = environment.byokConfiguration
        let store = environment.secretStore

        Task {
            do {
                let res = try await engine.askNaturalLanguage(
                    question: q,
                    ledgerID: ledgerID,
                    byokConfig: cfg,
                    secretStore: store,
                    httpTransport: URLSessionHTTPTransport()
                )
                latestResult = res
                isQuerying = false
            } catch {
                analystError = error.localizedDescription
                isQuerying = false
            }
        }
    }
}
