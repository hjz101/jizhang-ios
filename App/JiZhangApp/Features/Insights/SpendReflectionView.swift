import LedgerCore
import SwiftUI

struct SpendReflectionView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    private enum ReviewScope: String, CaseIterable, Identifiable {
        case allTime
        case currentMonth

        var id: String { rawValue }
        var label: String {
            switch self {
            case .allTime: "全部历史"
            case .currentMonth: "本月"
            }
        }
    }

    @State private var scope: ReviewScope = .allTime
    @State private var activeLedger: Ledger?
    @State private var dueItems: [PendingReflectionItem] = []
    @State private var upcomingCount: Int = 0
    @State private var summary: SpendReflectionSummary = SpendReflectionSummary()
    @State private var lifeRate: LifeHoursReferenceRate?
    @State private var noteDrafts: [UUID: String] = [:]
    @State private var verdictHapticTrigger: Int = 0
    @State private var errorMessage: String?

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    dueDeckCard

                    scopePickerBar

                    overviewAndImpulseCard

                    if !summary.regretStatsByIntent.isEmpty {
                        intentRegretCard
                    }

                    if !summary.worthItTopItems.isEmpty || !summary.regretTopItems.isEmpty {
                        rankingCards
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("7 天消费回访")
        .navigationBarTitleDisplayMode(.large)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: verdictHapticTrigger)
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)-\(scope.rawValue)") {
            loadData()
        }
    }

    private var scopePickerBar: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(ReviewScope.allCases) { item in
                    let isSelected = scope == item
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            scope = item
                        }
                    } label: {
                        Text(item.label)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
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

    private var dueDeckCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("到期回访清单", systemImage: "arrow.uturn.left.circle.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(dueItems.isEmpty ? "已清空" : "待评价 \(dueItems.count) 笔")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(dueItems.isEmpty ? Color.secondary : Color.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill((dueItems.isEmpty ? Color.secondary : Color.orange).opacity(colorScheme == .dark ? 0.22 : 0.12))
                    )
            }

            if dueItems.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("目前没有到期回访的消费")
                        .font(.subheadline.weight(.semibold))
                    Text(
                        upcomingCount > 0
                            ? "未来队列中还有 \(upcomingCount) 笔冲动或大额消费，满 7 天后会自动提醒你回头打分。"
                            : "当你标记一笔「冲动」消费，或记录单笔 ≥ \(Money.format(environment.reflectionThresholdMinor, currencyCode: currencyCode)) 的个人支出时，7 天后会自动进入回访清单。"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.08))
                )
            } else {
                ForEach(dueItems) { item in
                    dueItemRow(item)
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func dueItemRow(_ item: PendingReflectionItem) -> some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)
        let lifeText: String? = lifeRate.flatMap {
            LifeHoursFormatter.compactLabel(
                amountMinor: item.amountMinor,
                hourlyRateMinor: $0.hourlyRateMinor,
                dailyStandardMinutes: $0.dailyStandardMinutes
            )
        }
        let noteBinding = Binding<String>(
            get: { noteDrafts[item.transactionID] ?? "" },
            set: { noteDrafts[item.transactionID] = $0 }
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let intent = item.spendIntent {
                            Text(intent.displayName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(intentColor(intent))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(intentColor(intent).opacity(0.14)))
                        }
                    }
                    Text("\(item.categoryName) · \(Self.formatDate(item.occurredAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(Money.format(item.amountMinor, currencyCode: item.currencyCode))
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                    if let lifeText {
                        Text("≈ \(lifeText)")
                            .font(.caption2.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.orange)
                    }
                }
            }

            TextField("7 天后的真实感受（可选）", text: noteBinding)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045))
                )

            HStack(spacing: 8) {
                verdictButton(
                    title: "值回票价",
                    systemImage: "hand.thumbsup.fill",
                    tint: incomeColor
                ) {
                    submit(item: item, verdict: .worthIt)
                }

                verdictButton(
                    title: "一般",
                    systemImage: "minus.circle",
                    tint: .secondary
                ) {
                    submit(item: item, verdict: .neutral)
                }

                verdictButton(
                    title: "后悔了",
                    systemImage: "hand.thumbsdown.fill",
                    tint: expenseColor
                ) {
                    submit(item: item, verdict: .regret)
                }

                Button {
                    dismissItem(item)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(
                            Circle().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("跳过此笔回访")
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.035))
        )
    }

    private func verdictButton(
        title: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(
                Capsule()
                    .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.12))
            )
        }
        .buttonStyle(.plain)
    }

    private var overviewAndImpulseCard: some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 12) {
            Label("消费清醒度总览", systemImage: "brain.head.profile")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 8) {
                metricBox(title: "值回票价", value: "\(summary.worthItCount) 笔", tint: incomeColor)
                metricBox(title: "后悔消费", value: "\(summary.regretCount) 笔", tint: expenseColor)
                metricBox(
                    title: "后悔总金额",
                    value: Money.format(summary.regretTotalMinor, currencyCode: currencyCode),
                    tint: summary.regretTotalMinor > 0 ? expenseColor : .secondary
                )
            }

            HStack(spacing: 10) {
                Image(systemName: "moon.stars.fill")
                    .font(.subheadline)
                    .foregroundStyle(summary.lateNightImpulseCount > 0 ? .orange : .secondary)
                    .frame(width: 32, height: 32)
                    .background(
                        Circle()
                            .fill((summary.lateNightImpulseCount > 0 ? Color.orange : Color.secondary).opacity(0.14))
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text("高危冲动时段（22:00 – 04:00）")
                        .font(.caption.weight(.semibold))
                    if summary.lateNightImpulseCount > 0 {
                        Text("累计 \(summary.lateNightImpulseCount) 笔深夜冲动消费，共 \(Money.format(summary.lateNightImpulseMinor, currencyCode: currencyCode))")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        Text("近期没有在深夜标记冲动消费，自控力在线！")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045))
            )
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func metricBox(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045))
        )
    }

    private var intentRegretCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("各消费意图后悔率", systemImage: "chart.bar.xaxis")
                .font(.subheadline.weight(.semibold))

            ForEach(summary.regretStatsByIntent) { stat in
                let pct = roundedPercent(stat.regretRatio)
                let color = intentColor(stat.intent)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label(stat.intent.displayName, systemImage: stat.intent.systemImage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(color)
                        Spacer()
                        Text("后悔 \(stat.regretCount)/\(stat.reviewedCount) 笔（\(pct)%）")
                            .font(.caption2.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    GeometryReader { geo in
                        let frac = CGFloat(min(max(NSDecimalNumber(decimal: stat.regretRatio).doubleValue, 0), 1))
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)).frame(height: 6)
                            Capsule().fill(color).frame(width: max(geo.size.width * frac, frac > 0 ? 6 : 0), height: 6)
                        }
                    }
                    .frame(height: 6)
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private var rankingCards: some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)

        return VStack(spacing: 14) {
            if !summary.worthItTopItems.isEmpty {
                rankingCard(
                    title: "值回票价榜",
                    systemImage: "sparkles",
                    tint: incomeColor,
                    items: summary.worthItTopItems
                )
            }

            if !summary.regretTopItems.isEmpty {
                rankingCard(
                    title: "后悔黑榜",
                    systemImage: "flame.fill",
                    tint: expenseColor,
                    items: summary.regretTopItems
                )
            }
        }
    }

    private func rankingCard(
        title: String,
        systemImage: String,
        tint: Color,
        items: [ReflectionRankedItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)

            ForEach(items) { item in
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text("\(item.categoryName) · \(Self.formatDate(item.occurredAt))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let note = item.reflectionNote, !note.isEmpty {
                            Text("“\(note)”")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 6)
                    Text(Money.format(item.amountMinor, currencyCode: item.currencyCode))
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                }
                .padding(.vertical, 4)
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func submit(item: PendingReflectionItem, verdict: ReflectionVerdict) {
        do {
            _ = try environment.spendReflectionRepository.submitVerdict(
                transactionID: item.transactionID,
                verdict: verdict,
                note: noteDrafts[item.transactionID]
            )
            verdictHapticTrigger &+= 1
            noteDrafts[item.transactionID] = nil
            environment.notifyMutation()
            loadData()
            Task {
                await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: environment)
            }
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func dismissItem(_ item: PendingReflectionItem) {
        do {
            try environment.spendReflectionRepository.dismissReflection(transactionID: item.transactionID)
            noteDrafts[item.transactionID] = nil
            environment.notifyMutation()
            loadData()
            Task {
                await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: environment)
            }
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func loadData() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            let ledger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
            activeLedger = ledger
            guard let ledgerID = ledger?.id else { return }

            let now = Date()
            let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: now)
            dueItems = try environment.spendReflectionRepository.listDueReflections(ledgerID: ledgerID)
            upcomingCount = try environment.spendReflectionRepository.listUpcomingReflections(ledgerID: ledgerID, limit: 50).count
            summary = try environment.spendReflectionRepository.summary(
                ledgerID: ledgerID,
                year: scope == .currentMonth ? comps.year : nil,
                month: scope == .currentMonth ? comps.month : nil
            )

            if let year = comps.year, let month = comps.month {
                let dashboard = try? environment.lifeHoursService.computeDashboard(
                    ledgerID: ledgerID,
                    year: year,
                    month: month,
                    referenceDate: now,
                    savingsTargetMinor: environment.monthlySavingsTargetMinor
                )
                lifeRate = dashboard?.lifeRate
            }
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func intentColor(_ intent: SpendIntent) -> Color {
        switch intent {
        case .essential: .blue
        case .joy: .purple
        case .impulse: .orange
        case .social: .pink
        }
    }

    private static func formatDate(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }
}
