import LedgerCore
import SwiftUI
import UIKit

struct FinancialHealthView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var report: FinancialHealthReport?
    @State private var currencyCode = "CNY"
    @State private var unemploymentMonths: Double = 6
    @State private var incomeDropPct: Double = 100
    @State private var emergencyShockYuan: Double = 30_000
    @State private var cutDiscretionaryPct: Double = 40
    @State private var exportedPDFURL: URL?
    @State private var errorMessage: String?

    private var stressResult: StressTestResult? {
        guard let r = report else { return nil }
        let disc = max(0, r.monthlyExpenseMinor - r.monthlyFixedOutflowMinor)
        let input = StressTestInput(
            liquidAssetsMinor: r.liquidAssetsMinor,
            monthlyIncomeMinor: r.monthlyIncomeMinor,
            monthlyFixedOutflowMinor: r.monthlyFixedOutflowMinor,
            monthlyDiscretionaryMinor: disc,
            unemploymentMonths: Int(unemploymentMonths),
            incomeDropPercent: Int(incomeDropPct),
            emergencyShockMinor: Int64((emergencyShockYuan * 100).rounded()),
            cutDiscretionaryPercent: Int(cutDiscretionaryPct)
        )
        return FinancialHealthEngine.runStressTest(input)
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let report {
                        healthScoreHero(report)
                        dimensionsGrid(report, accent: accent)
                        stressTestSection(report, accent: accent)
                    }
                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("财务健康体检 & 压力测试")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let url = exportedPDFURL {
                    ShareLink(item: url) {
                        Label("分享 PDF", systemImage: "square.and.arrow.up")
                    }
                } else {
                    Button {
                        exportHealthPDF()
                    } label: {
                        Image(systemName: "doc.richtext.fill")
                    }
                    .accessibilityLabel("生成体检 PDF 报告书")
                }
            }
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            reload()
        }
    }

    private func healthScoreHero(_ r: FinancialHealthReport) -> some View {
        let gradeColor: Color = {
            switch r.grade {
            case "S", "A": Color(hex: 0x4ADE80)
            case "B": Color(hex: 0x38BDF8)
            case "C": Color(hex: 0xFBBF24)
            default: Color(hex: 0xF87171)
            }
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("6 维个人财务健康体检分")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.84))
                Spacer()
                Text("评级 \(r.grade)")
                    .font(.caption.weight(.black))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(gradeColor))
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(r.overallScore)")
                    .font(.system(size: 46, weight: .black, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                Text("/ 100")
                    .font(.headline)
                    .foregroundStyle(Color.white.opacity(0.75))
            }

            Text(r.summaryHeadline)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)

            HStack {
                Text("可用流动资金 \(environment.maskedMoney(r.liquidAssetsMinor, currencyCode: currencyCode))")
                Spacer()
                Text("固定月供/分期 \(environment.maskedMoney(r.monthlyFixedOutflowMinor, currencyCode: currencyCode))")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.82))
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 24)
    }

    private func dimensionsGrid(_ r: FinancialHealthReport, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "6 维财务深度诊断")
            ForEach(r.dimensions) { dim in
                let barColor: Color = dim.score >= 80 ? .green : (dim.score >= 60 ? accent : .orange)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(dim.title).font(.subheadline.weight(.semibold))
                        Text("· \(dim.metricText)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(dim.score) 分")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(barColor)
                    }
                    ProgressView(value: Double(dim.score), total: 100)
                        .tint(barColor)
                    Text(dim.advice)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .cardContainerStyle(padding: 14, cornerRadius: 18)
            }
        }
    }

    private func stressTestSection(_ r: FinancialHealthReport, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            GlassSectionHeader(title: "极端风险压力测试沙盒（失业 / 突发大额支出）")

            if let res = stressResult {
                let tint: Color = res.isSurvivable ? .green : .red
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(res.isSurvivable ? "通过压力测试" : "现金流承压预警", systemImage: res.isSurvivable ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(tint)
                        Spacer()
                        Text(res.survivalDays >= 9999 ? "长期可持续" : "可撑 \(res.survivalDays) 天")
                            .font(.headline.weight(.bold).monospacedDigit())
                            .foregroundStyle(tint)
                    }
                    Text(res.verdict)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text("危机月耗 \(environment.maskedMoney(res.crisisMonthlyBurnMinor, currencyCode: currencyCode))")
                        Spacer()
                        Text("期末余额 \(environment.maskedMoney(res.endingBalanceAfterCrisisMinor, currencyCode: currencyCode))")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .liquidGlassTintedCard(tint: tint, padding: 14, cornerRadius: 18)
            }

            VStack(alignment: .leading, spacing: 12) {
                sliderRow("冲击持续时长（失业/降薪）", value: $unemploymentMonths, range: 1...12, step: 1, text: "\(Int(unemploymentMonths)) 个月")
                sliderRow("收入下降幅度（100%=完全停薪）", value: $incomeDropPct, range: 20...100, step: 10, text: "-\(Int(incomeDropPct))%")
                sliderRow("突发一次性大额支出（医疗/应急）", value: $emergencyShockYuan, range: 0...200_000, step: 5_000, text: "¥\(Int(emergencyShockYuan))")
                sliderRow("主动压缩弹性非刚性消费", value: $cutDiscretionaryPct, range: 0...80, step: 10, text: "削减 \(Int(cutDiscretionaryPct))%")
            }
            .cardContainerStyle(padding: 16, cornerRadius: 20)
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(text).font(.caption.weight(.semibold).monospacedDigit())
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private func reload() {
        do {
            let ledgerID = environment.activeLedgerID
            if let ledger = try environment.ledgerRepository.listLedgers().first(where: { $0.id == ledgerID }) {
                currencyCode = ledger.currencyCode
            }
            report = try environment.financialHealthEngine.evaluateHealth(ledgerID: ledgerID)
            exportedPDFURL = nil
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func exportHealthPDF() {
        guard let r = report else { return }
        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let data = renderer.pdfData { ctx in
            ctx.beginPage()
            var y: CGFloat = 44
            let h1: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 20)]
            let h2: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 14)]
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11)]

            "JiZhang 个人财务健康体检报告书".draw(at: CGPoint(x: 40, y: y), withAttributes: h1)
            y += 32
            "综合体检得分：\(r.overallScore) / 100（评级 \(r.grade)） — \(r.summaryHeadline)".draw(at: CGPoint(x: 40, y: y), withAttributes: h2)
            y += 28
            "可用流动资金：\(Money.format(r.liquidAssetsMinor, currencyCode: currencyCode))   月均收入：\(Money.format(r.monthlyIncomeMinor, currencyCode: currencyCode))   月均支出：\(Money.format(r.monthlyExpenseMinor, currencyCode: currencyCode))".draw(at: CGPoint(x: 40, y: y), withAttributes: body)
            y += 30

            "一、六维财务诊断".draw(at: CGPoint(x: 40, y: y), withAttributes: h2)
            y += 22
            for dim in r.dimensions {
                "• \(dim.title)：\(dim.score) 分（\(dim.metricText)）— \(dim.advice)".draw(at: CGPoint(x: 48, y: y), withAttributes: body)
                y += 20
            }

            if let stress = stressResult {
                y += 18
                "二、极端压力测试结果（\(Int(unemploymentMonths)) 个月 / 收入 -\(Int(incomeDropPct))% / 突发 ¥\(Int(emergencyShockYuan))）".draw(at: CGPoint(x: 40, y: y), withAttributes: h2)
                y += 22
                "生存跑道：\(stress.survivalDays >= 9999 ? "长期可持续" : "\(stress.survivalDays) 天")   危机月净消耗：\(Money.format(stress.crisisMonthlyBurnMinor, currencyCode: currencyCode))".draw(at: CGPoint(x: 48, y: y), withAttributes: body)
                y += 20
                stress.verdict.draw(at: CGPoint(x: 48, y: y), withAttributes: body)
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("JiZhang-财务健康体检报告.pdf")
        try? data.write(to: url)
        exportedPDFURL = url
    }
}
