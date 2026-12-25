import LedgerCore
import SwiftUI

struct CockpitHeroCard: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let summary: MonthlySummary
    let dashboard: CockpitDashboardSummary
    let budgetPace: BudgetPace?
    let currencyCode: String
    let isCurrentMonth: Bool
    let canQuickCheckInWork: Bool
    let hasUnloggedWorkToday: Bool
    let onTapSavingsTarget: () -> Void
    let onTapWorkCheckIn: () -> Void
    let onTapConfigureBudget: () -> Void
    let onTapConfigureWorkProfile: () -> Void

    private var safe: SafeToSpendSummary { dashboard.safeToSpend }
    private var rate: LifeHoursReferenceRate? { dashboard.lifeRate }

    private var daysInMonth: Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let comps = DateComponents(year: safe.year, month: safe.month, day: 1)
        if let date = cal.date(from: comps), let range = cal.range(of: .day, in: .month, for: date) {
            return max(1, range.count)
        }
        return 30
    }

    private var historicalDailyAverageMinor: Int64 {
        guard summary.netExpenseMinor > 0 else { return 0 }
        var raw = Decimal(summary.netExpenseMinor) / Decimal(daysInMonth)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &raw, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            topHeaderRow

            heroValueSection

            formulaChipsRow

            if safe.breakevenTargetMinor > 0 && safe.monthlyIncomeBaseMinor > 0 {
                breakevenProgressSection
            } else if let pace = budgetPace {
                compactBudgetProgress(pace)
            }

            Rectangle()
                .fill(Color.white.opacity(0.20))
                .frame(height: 0.75)

            monthlyTotalsFooter
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 26)
    }

    private var topHeaderRow: some View {
        let titleText: String = {
            if !isCurrentMonth {
                return "当月日均消费"
            }
            return safe.status == .unconfigured ? "本月净支出" : "今天还能安心花"
        }()

        return HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                Text(titleText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.86))

                statusBadgePill
            }

            Spacer(minLength: 6)

            displayUnitToggle
        }
    }

    private var statusBadgePill: some View {
        let (label, color): (String, Color) = {
            if !isCurrentMonth {
                if safe.isBreakevenReached {
                    return ("当月已回本", Color(hex: 0x86EFAC))
                }
                return ("历史月复盘", Color.white.opacity(0.78))
            }
            switch safe.status {
            case .comfortable: return ("安心", Color(hex: 0x86EFAC))
            case .tight: return ("需收紧", Color(hex: 0xFCD34D))
            case .overspent: return ("今日超支", Color(hex: 0xFCA5A5))
            case .unconfigured: return ("待配基准", Color.white.opacity(0.75))
            }
        }()

        return HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(Color.white.opacity(0.18))
        )
    }

    private var displayUnitToggle: some View {
        let isLifeHours = environment.displayInLifeHours
        return Button {
            withAnimation(.snappy(duration: 0.22)) {
                environment.displayInLifeHours.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isLifeHours ? "clock.fill" : "yensign.circle.fill")
                    .font(.caption2.weight(.semibold))
                Text(isLifeHours ? "工时" : "金额")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isLifeHours ? Color.white.opacity(0.32) : Color.white.opacity(0.18))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.30), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: environment.displayInLifeHours)
        .accessibilityLabel(isLifeHours ? "切换为金额显示" : "切换为工时成本显示")
    }

    private var heroValueSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !isCurrentMonth {
                heroAmountView(
                    amountMinor: historicalDailyAverageMinor,
                    isNegativeHighlight: false,
                    prefix: ""
                )

                HStack(spacing: 8) {
                    Text("\(safe.year)年\(safe.month)月共 \(daysInMonth) 天")
                    Text("·")
                    Text("净支出 \(Money.format(summary.netExpenseMinor, currencyCode: currencyCode))")
                    if let savedMins = safe.savedLifeMinutesThisMonth, savedMins > 0 {
                        Text("·")
                        Text("留给自己 \(LifeHoursFormatter.formatCompact(minutes: savedMins, dailyStandardMinutes: rate?.dailyStandardMinutes ?? 480))")
                    }
                }
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.84))
                .lineLimit(1)
                .minimumScaleFactor(0.78)
            } else if safe.status == .unconfigured {
                heroAmountView(
                    amountMinor: summary.netExpenseMinor,
                    isNegativeHighlight: false,
                    prefix: ""
                )
                Text("配好任意一项基准，立即解锁「今天还能安心花」与工时换算：")
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.82))

                HStack(spacing: 8) {
                    Button(action: onTapConfigureBudget) {
                        Label("设月度预算", systemImage: "chart.bar.xaxis")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.white.opacity(0.24)))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.32), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)

                    Button(action: onTapConfigureWorkProfile) {
                        Label("配工时薪资", systemImage: "clock.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.white.opacity(0.24)))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.32), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            } else {
                let isOver = safe.todayRemainingMinor < 0
                let absMinor = Int64(clamping: safe.todayRemainingMinor.magnitude)
                heroAmountView(
                    amountMinor: absMinor,
                    isNegativeHighlight: isOver,
                    prefix: isOver ? "超支 " : ""
                )

                HStack(spacing: 8) {
                    Text("今日基准 \(Money.format(safe.dailyBudgetFromStartOfTodayMinor, currencyCode: currencyCode))")
                    Text("·")
                    Text("今日已花 \(Money.format(safe.todaySpentMinor, currencyCode: currencyCode))")
                    Text("·")
                    Text("余 \(safe.daysRemainingIncludingToday) 天")
                }
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.82))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
        }
    }

    @ViewBuilder
    private func heroAmountView(amountMinor: Int64, isNegativeHighlight: Bool, prefix: String) -> some View {
        let primaryColor: Color = isNegativeHighlight ? Color(hex: 0xFFD0D0) : .white
        if environment.isPrivacyMaskEnabled {
            Text(environment.maskedMoney(amountMinor, currencyCode: currencyCode))
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(primaryColor)
                .lineLimit(1)
        } else if environment.displayInLifeHours,
           let rate,
           let mins = LifeHoursFormatter.minutes(forAmountMinor: amountMinor, hourlyRateMinor: rate.hourlyRateMinor) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(prefix)\(LifeHoursFormatter.format(minutes: mins, dailyStandardMinutes: rate.dailyStandardMinutes))")
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(primaryColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text(Money.format(amountMinor, currencyCode: currencyCode))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.76))
                    .lineLimit(1)
            }
        } else {
            Text("\(prefix)\(Money.format(amountMinor, currencyCode: currencyCode))")
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(primaryColor)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
    }

    private var formulaChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                Button(action: onTapSavingsTarget) {
                    HStack(spacing: 4) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.caption2)
                        Text(
                            safe.savingsTargetMinor > 0
                                ? "储蓄目标 \(Money.format(safe.savingsTargetMinor, currencyCode: currencyCode))"
                                : "设储蓄目标"
                        )
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.18)))
                }
                .buttonStyle(.plain)

                if safe.upcomingFixedBillsMinor > 0 {
                    infoChip(
                        icon: "calendar.badge.clock",
                        text: "预留固定 \(Money.format(safe.upcomingFixedBillsMinor, currencyCode: currencyCode))"
                    )
                }

                if let rate {
                    infoChip(
                        icon: "clock.arrow.circlepath",
                        text: "\(rate.sourceLabel) \(Money.format(rate.hourlyRateMinor, currencyCode: rate.currencyCode))/h"
                    )
                } else if environment.displayInLifeHours {
                    infoChip(
                        icon: "exclamationmark.circle",
                        text: "配置工时后可换算寿命时间"
                    )
                }
            }
        }
    }

    private func infoChip(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
            Text(text)
                .font(.caption2.weight(.medium))
                .monospacedDigit()
        }
        .foregroundStyle(Color.white.opacity(0.92))
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.white.opacity(0.14)))
    }

    private var breakevenProgressSection: some View {
        let ratio = safe.breakevenProgressRatio ?? 0
        let fraction = clampedFraction(ratio)
        let pct = integerPercent(ratio)
        let barColor: Color = safe.isBreakevenReached ? Color(hex: 0x86EFAC) : Color(hex: 0x93C5FD)

        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: safe.isBreakevenReached ? "checkmark.seal.fill" : "bolt.fill")
                        .font(.caption)
                        .foregroundStyle(barColor)
                    Text("本月打工回本进度")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                }

                Spacer(minLength: 4)

                if canQuickCheckInWork {
                    Button(action: onTapWorkCheckIn) {
                        HStack(spacing: 3) {
                            Image(systemName: hasUnloggedWorkToday ? "clock.badge.exclamationmark" : "clock.badge.checkmark")
                                .font(.caption2.weight(.semibold))
                            Text(hasUnloggedWorkToday ? "今日打卡" : "记工时")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(hasUnloggedWorkToday ? 0.30 : 0.18)))
                    }
                    .buttonStyle(.plain)
                }
            }

            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.20))
                        .frame(height: 8)
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(width * fraction, fraction > 0 ? 8 : 0), height: 8)
                }
            }
            .frame(height: 8)

            HStack {
                if safe.isBreakevenReached {
                    Text("已回本 \(pct)% · 接下来挣的都是纯储蓄")
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: 0xBBF7D0))
                } else if let estDay = safe.estimatedBreakevenDay {
                    Text("已覆盖 \(pct)% · 预计本月 \(estDay) 日回本")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.84))
                } else {
                    Text("已覆盖 \(pct)%（目标 \(Money.format(safe.breakevenTargetMinor, currencyCode: currencyCode))）")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.84))
                }
                Spacer()
                if let savedMins = safe.savedLifeMinutesThisMonth, savedMins > 0 {
                    Text("留给自己 \(LifeHoursFormatter.formatCompact(minutes: savedMins, dailyStandardMinutes: rate?.dailyStandardMinutes ?? 480))")
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.86))
                }
            }
        }
    }

    private func compactBudgetProgress(_ pace: BudgetPace) -> some View {
        let spentFraction = clampedFraction(pace.spentRatio)
        let spentPercent = integerPercent(pace.spentRatio)
        let barColor: Color = pace.remainingMinor < 0 ? Color(hex: 0xFF6B6B) : Color(hex: 0x86EFAC)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("月度预算进度 \(spentPercent)%")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.90))
                Spacer()
                Text(
                    pace.remainingMinor >= 0
                        ? "剩 \(Money.format(pace.remainingMinor, currencyCode: currencyCode))"
                        : "超支 \(Money.format(Int64(clamping: pace.remainingMinor.magnitude), currencyCode: currencyCode))"
                )
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(pace.remainingMinor >= 0 ? .white : Color(hex: 0xFFB4B4))
            }
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.20)).frame(height: 8)
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(width * spentFraction, spentFraction > 0 ? 8 : 0), height: 8)
                }
            }
            .frame(height: 8)
        }
    }

    private var monthlyTotalsFooter: some View {
        HStack(spacing: 10) {
            footerMetric(
                title: "本月净支出",
                value: environment.isPrivacyMaskEnabled
                    ? environment.maskedMoney(summary.netExpenseMinor, currencyCode: currencyCode)
                    : formattedMetric(summary.netExpenseMinor, isExpense: true),
                color: .white
            )
            Spacer(minLength: 4)
            footerMetric(
                title: "可支配收入",
                value: environment.maskedMoney(summary.disposableIncomeMinor, currencyCode: currencyCode),
                color: Color.white.opacity(0.95)
            )
            Spacer(minLength: 4)
            footerMetric(
                title: "本月结余",
                value: environment.maskedMoney(summary.netCashFlowMinor, currencyCode: currencyCode, showSign: true),
                color: summary.netCashFlowMinor >= 0 ? Color(hex: 0xBBF7D0) : Color(hex: 0xFFB4B4),
                alignment: .trailing
            )
        }
    }

    private func formattedMetric(_ minor: Int64, isExpense: Bool) -> String {
        if isExpense,
           environment.displayInLifeHours,
           let rate,
           let label = LifeHoursFormatter.compactLabel(
               amountMinor: minor,
               hourlyRateMinor: rate.hourlyRateMinor,
               dailyStandardMinutes: rate.dailyStandardMinutes
           ) {
            return "⏱ \(label)"
        }
        return Money.format(minor, currencyCode: currencyCode)
    }

    private func footerMetric(
        title: String,
        value: String,
        color: Color,
        alignment: HorizontalAlignment = .leading
    ) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(Color.white.opacity(0.72))
            Text(value)
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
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
}

struct SavingsTargetSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let currencyCode: String
    let onSaved: () -> Void

    @State private var targetText: String = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("每月固定储蓄目标（\(currencyCode)）")
                        Spacer()
                        TextField("如 3000", text: $targetText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 130)
                    }
                } header: {
                    Text("先存后花")
                } footer: {
                    Text("设置后，「今天还能安心花」会先扣除本月固定账单与该储蓄目标，再平摊到本月剩余每一天。留空或填 0 表示暂不预留。")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("月度储蓄目标")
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
            .onAppear {
                if environment.monthlySavingsTargetMinor > 0 {
                    targetText = plainMinorString(environment.monthlySavingsTargetMinor)
                }
            }
        }
    }

    private func save() {
        let trimmed = targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            environment.monthlySavingsTargetMinor = 0
            onSaved()
            dismiss()
            return
        }
        do {
            let minor = try Money.parseMinorUnits(trimmed)
            guard minor >= 0 else {
                errorMessage = "储蓄目标不能为负数"
                return
            }
            environment.monthlySavingsTargetMinor = minor
            onSaved()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
