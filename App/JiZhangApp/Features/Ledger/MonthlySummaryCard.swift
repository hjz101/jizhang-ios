import LedgerCore
import SwiftUI

struct MonthlySummaryCard: View {
    let summary: MonthlySummary
    let budgetPace: BudgetPace?
    let currencyCode: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("本月净支出")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(Money.format(summary.netExpenseMinor, currencyCode: currencyCode))
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }

                Spacer(minLength: 12)

                VStack(alignment: .trailing, spacing: 6) {
                    compactMetric(
                        title: "可支配收入",
                        value: Money.format(summary.disposableIncomeMinor, currencyCode: currencyCode),
                        color: .green
                    )
                    compactMetric(
                        title: "本月结余",
                        value: Money.format(summary.netCashFlowMinor, currencyCode: currencyCode, showSign: true),
                        color: summary.netCashFlowMinor >= 0 ? .primary : .red
                    )
                }
            }

            Divider()

            if let pace = budgetPace {
                budgetSection(pace)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text("尚未设置月度预算，可在「洞察」中配置")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .cardContainerStyle(padding: 16)
    }

    private func compactMetric(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
        }
    }

    private func budgetSection(_ pace: BudgetPace) -> some View {
        let spentFraction = clampedFraction(pace.spentRatio)
        let elapsedFraction = clampedFraction(pace.elapsedMonthRatio)
        let spentPercent = integerPercent(pace.spentRatio)
        let elapsedPercent = integerPercent(pace.elapsedMonthRatio)
        let barColor = paceColor(
            isOverspent: pace.remainingMinor < 0,
            spentPercent: spentPercent,
            elapsedPercent: elapsedPercent
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("预算进度")
                    .font(.caption.weight(.semibold))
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
                        .frame(height: 10)

                    Capsule()
                        .fill(barColor)
                        .frame(width: max(width * spentFraction, spentFraction > 0 ? 8 : 0), height: 10)

                    // Vertical reference marker for elapsed month ratio.
                    Rectangle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(width: 2, height: 16)
                        .offset(x: max(0, min(width - 2, width * elapsedFraction - 1)))
                }
                .frame(height: 16)
            }
            .frame(height: 16)

            HStack {
                Text("已用 \(spentPercent)%（预算 \(Money.format(pace.limitMinor, currencyCode: currencyCode))）")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Text("时间进度 \(elapsedPercent)%")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func clampedFraction(_ ratio: Decimal) -> CGFloat {
        guard !ratio.isNaN else { return 0 }
        let value = NSDecimalNumber(decimal: ratio).doubleValue
        return CGFloat(min(max(value, 0), 1))
    }

    private func integerPercent(_ ratio: Decimal) -> Int {
        var copy = ratio
        var scaled = Decimal()
        let error = NSDecimalMultiplyByPowerOf10(&scaled, &copy, 2, .plain)
        guard error == .noError || error == .lossOfPrecision, !scaled.isNaN else { return 0 }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        let bounded = min(max(rounded, Decimal(-999)), Decimal(9999))
        return NSDecimalNumber(decimal: bounded).intValue
    }

    private func paceColor(isOverspent: Bool, spentPercent: Int, elapsedPercent: Int) -> Color {
        if isOverspent { return .red }
        if spentPercent > elapsedPercent + 10 { return .orange }
        return .green
    }
}
