import LedgerCore
import SwiftUI
import UIKit

struct ShareableReportCardSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let ledgerName: String
    let year: Int
    let month: Int
    let currencyCode: String
    let monthlySummary: MonthlySummary?
    let annualReview: AnnualReviewSummary?
    let noSpendSummary: NoSpendStreakSummary?
    let wishlistSummary: CoolingWishlistSummary?
    let workAllocation: WorkHoursAllocationSummary?

    private enum Period: String, CaseIterable, Identifiable {
        case monthly
        case annual

        var id: String { rawValue }
        var label: String {
            switch self {
            case .monthly: "本月战报"
            case .annual: "年度战报"
            }
        }
    }

    @State private var period: Period = .monthly
    @State private var hideExactAmounts: Bool = true
    @State private var renderedImage: UIImage?
    @State private var savedBanner: String?

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    VStack(spacing: 16) {
                        Picker("战报周期", selection: $period) {
                            ForEach(Period.allCases) { item in
                                Text(item.label).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)

                        Toggle("隐私模式（隐藏具体金额，只展示比例与工时）", isOn: $hideExactAmounts)
                            .font(.subheadline)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .cardContainerStyle(padding: 0, cornerRadius: 18)

                        posterCard
                            .shadow(color: accent.opacity(0.22), radius: 18, y: 10)

                        if let savedBanner {
                            Label(savedBanner, systemImage: "checkmark.circle.fill")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                        }

                        if let renderedImage {
                            let shareImage = Image(uiImage: renderedImage)
                            ShareLink(
                                item: shareImage,
                                preview: SharePreview("\(ledgerName) 清醒消费战报", image: shareImage)
                            ) {
                                Label("保存 / 分享高清战报长图", systemImage: "square.and.arrow.up")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 48)
                                    .background(Capsule().fill(accent))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("清醒战报长图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { renderPoster() }
            .onChange(of: period) { _, _ in renderPoster() }
            .onChange(of: hideExactAmounts) { _, _ in renderPoster() }
        }
    }

    private var posterCard: some View {
        let theme = environment.themeAccent
        let titleText = period == .monthly ? "\(year) 年 \(month) 月 · 清醒消费战报" : "\(year) 年度 · 清醒消费战报"

        let savingRateText: String = {
            if period == .monthly, let s = monthlySummary, s.disposableIncomeMinor > 0 {
                let saved = s.disposableIncomeMinor - s.netExpenseMinor
                let pct = roundedPercent(Decimal(saved) / Decimal(s.disposableIncomeMinor))
                return "\(pct)%"
            }
            if period == .annual, let a = annualReview, a.totalDisposableIncomeMinor > 0 {
                let saved = a.totalDisposableIncomeMinor - a.totalNetExpenseMinor
                let pct = roundedPercent(Decimal(saved) / Decimal(a.totalDisposableIncomeMinor))
                return "\(pct)%"
            }
            return "—"
        }()

        let expenseDisplay: String = {
            let minor = period == .monthly
                ? (monthlySummary?.netExpenseMinor ?? 0)
                : (annualReview?.totalNetExpenseMinor ?? 0)
            return hideExactAmounts ? "¥****" : Money.format(minor, currencyCode: currencyCode)
        }()

        let incomeDisplay: String = {
            let minor = period == .monthly
                ? (monthlySummary?.disposableIncomeMinor ?? 0)
                : (annualReview?.totalDisposableIncomeMinor ?? 0)
            return hideExactAmounts ? "¥****" : Money.format(minor, currencyCode: currencyCode)
        }()

        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(titleText)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                    Text("\(ledgerName) · 打工人清醒仪表盘")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.78))
                }
                Spacer()
                Image(systemName: "sparkles")
                    .font(.title2)
                    .foregroundStyle(.white)
            }

            HStack(spacing: 12) {
                posterMetricBox(title: "储蓄率", value: savingRateText)
                posterMetricBox(
                    title: "零消费日",
                    value: noSpendSummary.map { "\($0.noSpendDaysCount) 天" } ?? "—"
                )
                posterMetricBox(
                    title: "拔草次数",
                    value: wishlistSummary.map { "\($0.avoidedCount) 次" } ?? "0 次"
                )
            }

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(period == .monthly ? "本月净支出" : "全年净支出")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.75))
                    Text(expenseDisplay)
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(period == .monthly ? "本月可支配收入" : "全年可支配收入")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.75))
                    Text(incomeDisplay)
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.14)))

            if let allocation = workAllocation, !allocation.items.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("工时去向 TOP 3")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.85))
                    ForEach(allocation.items.prefix(3)) { item in
                        HStack {
                            Text(item.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white)
                            Spacer()
                            Text(LifeHoursFormatter.formatCompact(minutes: item.lifeMinutes, dailyStandardMinutes: allocation.dailyStandardMinutes))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.12)))
            }

            HStack {
                Text("记账 · 用生命时间丈量每一笔消费")
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.72))
                Spacer()
                Text(hideExactAmounts ? "隐私脱敏版" : "完整数据版")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.85))
            }
        }
        .padding(22)
        .frame(width: 340)
        .background(
            LinearGradient(
                colors: [theme.swatchColor, theme.swatchColor.opacity(0.75), Color.indigo.opacity(0.9)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private func posterMetricBox(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.headline.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
            Text(title)
                .font(.caption2)
                .foregroundStyle(Color.white.opacity(0.78))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.16)))
    }

    @MainActor
    private func renderPoster() {
        let renderer = ImageRenderer(content: posterCard.padding(12).background(Color.clear))
        renderer.scale = 3.0
        renderedImage = renderer.uiImage
    }
}
