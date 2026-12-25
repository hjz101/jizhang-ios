import LedgerCore
import SwiftUI

struct HabitDiagnosticsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let year: Int
    let month: Int

    private enum Scope: String, CaseIterable, Identifiable {
        case month
        case year

        var id: String { rawValue }
        var label: String {
            switch self {
            case .month: "本月"
            case .year: "全年"
            }
        }
    }

    @State private var scope: Scope = .month
    @State private var activeLedger: Ledger?
    @State private var diagnostics: HabitDiagnosticsSummary?
    @State private var lifeRate: LifeHoursReferenceRate?
    @State private var errorMessage: String?

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    Picker("统计周期", selection: $scope) {
                        ForEach(Scope.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if let diag = diagnostics, diag.totalNetExpenseMinor > 0 {
                        latteFactorCard(diag)
                        rhythmCard(diag)
                        merchantLeaderboardCard(diag)
                    } else {
                        ContentUnavailableView(
                            "暂无消费习惯样本",
                            systemImage: "chart.bar.doc.horizontal",
                            description: Text("该周期暂无净支出记录，记账后自动生成商户排行与拿铁因子诊断。")
                        )
                        .cardContainerStyle(padding: 20, cornerRadius: 22)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("商户排行与习惯诊断")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)-\(scope.rawValue)") {
            loadData()
        }
    }

    private func latteFactorCard(_ diag: HabitDiagnosticsSummary) -> some View {
        let sharePct: Int = diag.totalNetExpenseMinor > 0
            ? roundedPercent(Decimal(diag.latteFactorTotalMinor) / Decimal(diag.totalNetExpenseMinor))
            : 0

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("拿铁因子（单笔 ≤ ¥30 小额累计）", systemImage: "cup.and.saucer.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Spacer()
                Text("\(diag.latteFactorCount) 笔")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline) {
                Text(environment.maskedMoney(diag.latteFactorTotalMinor, currencyCode: currencyCode))
                    .font(.title2.weight(.bold).monospacedDigit())
                Spacer()
                Text("占总支出 \(sharePct)%")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.orange.opacity(0.14)))
            }

            if let rate = lifeRate, diag.latteFactorTotalMinor > 0,
               let mins = LifeHoursFormatter.minutes(forAmountMinor: diag.latteFactorTotalMinor, hourlyRateMinor: rate.hourlyRateMinor) {
                Text("不知不觉的小额零食/咖啡/外卖，累计花掉你 \(LifeHoursFormatter.formatCompact(minutes: mins, dailyStandardMinutes: rate.dailyStandardMinutes)) 工时。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .liquidGlassTintedCard(tint: .orange, padding: 16, cornerRadius: 22)
    }

    private func rhythmCard(_ diag: HabitDiagnosticsSummary) -> some View {
        let total = max(Int64(1), diag.weekdaySpendMinor + diag.weekendSpendMinor)
        let weekdayFrac = Double(diag.weekdaySpendMinor) / Double(total)
        let lateNightPct = diag.totalNetExpenseMinor > 0
            ? roundedPercent(Decimal(diag.lateNightSpendMinor) / Decimal(diag.totalNetExpenseMinor))
            : 0

        return VStack(alignment: .leading, spacing: 12) {
            Label("消费时段分布", systemImage: "moon.stars.fill")
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("工作日 \(environment.maskedMoney(diag.weekdaySpendMinor, currencyCode: currencyCode))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.blue)
                    Spacer()
                    Text("周末 \(environment.maskedMoney(diag.weekendSpendMinor, currencyCode: currencyCode))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.purple)
                }

                GeometryReader { geo in
                    HStack(spacing: 2) {
                        Capsule()
                            .fill(Color.blue)
                            .frame(width: max(8, geo.size.width * weekdayFrac), height: 10)
                        Capsule()
                            .fill(Color.purple)
                            .frame(height: 10)
                    }
                }
                .frame(height: 10)
            }

            Divider().opacity(0.5)

            HStack {
                Label("深夜消费（22:00 - 05:00）", systemImage: "bed.double.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(diag.lateNightCount) 笔 · \(environment.maskedMoney(diag.lateNightSpendMinor, currencyCode: currencyCode)) (\(lateNightPct)%)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(diag.lateNightCount > 0 ? Color.indigo : Color.secondary)
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func merchantLeaderboardCard(_ diag: HabitDiagnosticsSummary) -> some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("商户消费排行榜 TOP \(diag.topMerchants.count)", systemImage: "storefront.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(scope == .month ? "\(year)年\(month)月" : "\(year)全年")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if diag.topMerchants.isEmpty {
                Text("当前流水未填写商户名称，记账或导入账单时保留商户名即可自动排行。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(diag.topMerchants.enumerated()), id: \.element.id) { idx, item in
                    let pct = roundedPercent(item.shareRatio)
                    HStack(spacing: 10) {
                        Text("\(idx + 1)")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(idx < 3 ? .white : .secondary)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(idx < 3 ? accent : Color.primary.opacity(0.08)))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.merchant)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text("\(item.count) 次 · 均单 \(environment.maskedMoney(item.averageMinor, currencyCode: currencyCode))")
                                if let rate = lifeRate,
                                   let mins = LifeHoursFormatter.minutes(forAmountMinor: item.totalNetMinor, hourlyRateMinor: rate.hourlyRateMinor) {
                                    Text("· ⏱ \(LifeHoursFormatter.formatCompact(minutes: mins, dailyStandardMinutes: rate.dailyStandardMinutes))")
                                }
                            }
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        }

                        Spacer()

                        VStack(alignment: .trailing, spacing: 2) {
                            Text(environment.maskedMoney(item.totalNetMinor, currencyCode: currencyCode))
                                .font(.subheadline.weight(.bold).monospacedDigit())
                            Text("\(pct)%")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    if idx < diag.topMerchants.count - 1 {
                        Divider().padding(.leading, 34).opacity(0.45)
                    }
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func loadData() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            activeLedger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
            guard let ledgerID = activeLedger?.id else { return }

            diagnostics = try environment.insightsService.habitDiagnostics(
                ledgerID: ledgerID,
                year: year,
                month: scope == .month ? month : nil
            )
            let now = Date()
            lifeRate = (try? environment.lifeHoursService.computeDashboard(
                ledgerID: ledgerID,
                year: year,
                month: month,
                referenceDate: now,
                savingsTargetMinor: environment.monthlySavingsTargetMinor
            ))?.lifeRate
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
