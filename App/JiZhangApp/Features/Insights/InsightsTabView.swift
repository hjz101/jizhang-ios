import Charts
import LedgerCore
import SwiftUI

struct InsightsTabView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    private enum InsightsSection: String, CaseIterable, Identifiable {
        case overview
        case habits
        case planning

        var id: String { rawValue }
        var title: String {
            switch self {
            case .overview: "收支总览"
            case .habits: "习惯与工时"
            case .planning: "规划与资产"
            }
        }
    }

    @State private var selectedSection: InsightsSection = .overview
    @State private var selectedYear: Int
    @State private var selectedMonth: Int
    @State private var refundMode: RefundAttributionMode = .byOccurrenceMonth

    @State private var activeLedger: Ledger?
    @State private var monthlySummary: MonthlySummary?
    @State private var monthlyTrend: [MonthlySummary] = []
    @State private var categoryBreakdown: [CategorySpendItem] = []
    @State private var dailyHeatmap: [DailySpendPoint] = []
    @State private var budgetPace: BudgetPace?
    @State private var categoryBudgetPaces: [CategoryBudgetPace] = []
    @State private var expenseCategories: [LedgerCore.Category] = []
    @State private var intentBreakdown: [SpendIntentBreakdownItem] = []
    @State private var investmentPnL: InvestmentPnLSummary?
    @State private var annualCompensation: AnnualCompensationSummary?
    @State private var upcomingBills: [UpcomingRecurringBill] = []
    @State private var subscriptionCandidates: [DetectedSubscriptionCandidate] = []
    @State private var monthlyReview: MonthlyReviewSummary?
    @State private var annualReview: AnnualReviewSummary?
    @State private var workAllocation: WorkHoursAllocationSummary?
    @State private var reflectionSummary: SpendReflectionSummary?
    @State private var wishlistSummary: CoolingWishlistSummary?
    @State private var savingGoalsSummary: SavingGoalsSummary?
    @State private var noSpendSummary: NoSpendStreakSummary?
    @State private var selectedDayTransactions: [TransactionDetail] = []
    @State private var selectedDayWorkMinutes: Int = 0
    @State private var categoriesByID: [UUID: LedgerCore.Category] = [:]

    @State private var selectedDay: DailySpendPoint?
    @State private var showBudgetEditor = false
    @State private var showSharePoster = false
    @State private var editingCategoryBudget: CategoryBudgetEditorContext?
    @State private var errorMessage: String?

    private struct CategoryBudgetEditorContext: Identifiable {
        let id = UUID()
        let existingBudget: Budget?
        let preselectedCategoryID: UUID?
    }

    private static let gregorianCalendar = Calendar(identifier: .gregorian)
    private static let weekdayHeaders = ["日", "一", "二", "三", "四", "五", "六"]
    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy/MM/dd"
        return formatter
    }()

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

                        insightsSectionSwitcher

                        if environment.workspaceConfig.showAIAnalystBanner {
                            aiAnalystEntryBanner
                        }

                        if environment.workspaceConfig.showLifestyleHub {
                            lifestyleSuperHubRow
                        }

                        if environment.workspaceConfig.showGiftAndHealthHub {
                            giftAndHealthHubRow
                        }

                        if environment.workspaceConfig.showLifeAdminHub {
                            lifeAdminHubRow
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                        }

                        switch selectedSection {
                        case .overview:
                            if let monthlySummary {
                                summaryCard(monthlySummary)
                            }

                            if environment.workspaceConfig.showBudgetPace {
                                budgetPaceCard
                            }

                            if environment.workspaceConfig.showTrendChart {
                                trendChartCard
                            }

                            categoryBreakdownCard

                            if let monthlyReview {
                                monthlyReviewCard(monthlyReview)
                            }

                            if let annualReview {
                                annualReviewCard(annualReview)
                            }

                            refundModeBar

                        case .habits:
                            workHoursAllocationCard

                            deepDiveShortcutsRow

                            if !intentBreakdown.isEmpty {
                                spendIntentBreakdownCard
                            }

                            dailyHeatmapCard

                            spendReflectionOverviewCard

                        case .planning:
                            savingGoalsOverviewCard

                            coolingWishlistOverviewCard

                            recurringRadarCard

                            if let investmentPnL {
                                investmentPnLCard(investmentPnL)
                            }

                            if activeLedger?.kind == .personal, let annualCompensation {
                                annualCompensationCard(annualCompensation)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("洞察")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSharePoster = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("生成清醒战报长图")
                }
            }
            .sheet(isPresented: $showSharePoster) {
                ShareableReportCardSheet(
                    ledgerName: activeLedger?.name ?? "个人账本",
                    year: selectedYear,
                    month: selectedMonth,
                    currencyCode: currencyCode,
                    monthlySummary: monthlySummary,
                    annualReview: annualReview,
                    noSpendSummary: noSpendSummary,
                    wishlistSummary: wishlistSummary,
                    workAllocation: workAllocation
                )
            }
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
            .sheet(item: $editingCategoryBudget) { ctx in
                CategoryBudgetEditorSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    yearMonth: selectedYearMonth,
                    currencyCode: currencyCode,
                    categories: expenseCategories,
                    existingBudget: ctx.existingBudget,
                    preselectedCategoryID: ctx.preselectedCategoryID
                ) {
                    loadData()
                }
            }
            .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)-\(environment.monthlySavingsTargetMinor)-\(selectedYear)-\(selectedMonth)-\(refundMode.rawValue)") {
                loadData()
            }
        }
    }

    private var aiAnalystEntryBanner: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return NavigationLink {
            FinanceAnalystView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "waveform.path.ecg.text.page.fill")
                    .font(.title3)
                    .foregroundStyle(Color.purple)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.purple.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("AI 财务问数 (SQL) & 未来现金流推演")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("自然语言只读查库画图 · 1~5 年储蓄与大额消费推演沙盒")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
            }
            .liquidGlassTintedCard(tint: .purple, padding: 13, cornerRadius: 20)
        }
        .buttonStyle(.plain)
    }

    private var lifestyleSuperHubRow: some View {
        HStack(spacing: 10) {
            NavigationLink {
                SpendingMapView()
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: "map.fill")
                        .font(.title3)
                        .foregroundStyle(.blue)
                    Text("3D 足迹地图")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .liquidGlassTintedCard(tint: .blue, padding: 12, cornerRadius: 18)
            }
            .buttonStyle(.plain)

            NavigationLink {
                SpecialProjectsView()
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: "airplane.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    Text("专项项目账")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .liquidGlassTintedCard(tint: .orange, padding: 12, cornerRadius: 18)
            }
            .buttonStyle(.plain)

            NavigationLink {
                FinanceIslandView()
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.title3)
                        .foregroundStyle(.cyan)
                    Text("玻璃财务岛")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .liquidGlassTintedCard(tint: .cyan, padding: 12, cornerRadius: 18)
            }
            .buttonStyle(.plain)
        }
    }

    private var giftAndHealthHubRow: some View {
        HStack(spacing: 10) {
            NavigationLink {
                GiftLedgerView()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "gift.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("人情随礼账簿")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("随礼/回礼参考")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
            }
            .buttonStyle(.plain)

            NavigationLink {
                FinancialHealthView()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "heart.text.clipboard.fill")
                        .font(.title3)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("财务健康体检")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("6维评分/压力测试")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .liquidGlassTintedCard(tint: .green, padding: 12, cornerRadius: 18)
            }
            .buttonStyle(.plain)
        }
    }

    private var lifeAdminHubRow: some View {
        HStack(spacing: 8) {
            NavigationLink {
                InsuranceVaultView()
            } label: {
                VStack(spacing: 5) {
                    Image(systemName: "cross.case.fill")
                        .font(.subheadline)
                        .foregroundStyle(.teal)
                    Text("保单库")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .liquidGlassTintedCard(tint: .teal, padding: 10, cornerRadius: 16)
            }
            .buttonStyle(.plain)

            NavigationLink {
                LifeAdminVaultView()
            } label: {
                VStack(spacing: 5) {
                    Image(systemName: "crown.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                    Text("会员合约")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .liquidGlassTintedCard(tint: .orange, padding: 10, cornerRadius: 16)
            }
            .buttonStyle(.plain)

            NavigationLink {
                PriceBookPantryView()
            } label: {
                VStack(spacing: 5) {
                    Image(systemName: "tag.fill")
                        .font(.subheadline)
                        .foregroundStyle(.indigo)
                    Text("底价囤货")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .liquidGlassTintedCard(tint: .indigo, padding: 10, cornerRadius: 16)
            }
            .buttonStyle(.plain)

            NavigationLink {
                MoodWrappedView()
            } label: {
                VStack(spacing: 5) {
                    Image(systemName: "book.pages.fill")
                        .font(.subheadline)
                        .foregroundStyle(.pink)
                    Text("情绪故事")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .liquidGlassTintedCard(tint: .pink, padding: 10, cornerRadius: 16)
            }
            .buttonStyle(.plain)
        }
    }

    private var insightsSectionSwitcher: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(InsightsSection.allCases) { section in
                    let isSelected = selectedSection == section
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            selectedSection = section
                        }
                    } label: {
                        Text(section.title)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(
                                Capsule().fill(isSelected ? accent.opacity(0.92) : .clear)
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

    private var workHoursAllocationCard: some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Label("本月工时去哪了", systemImage: "hourglass.bottomhalf.filled")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                if let allocation = workAllocation {
                    Text(
                        allocation.isEstimatedBaseline
                            ? "按标准工时 · \(Money.format(allocation.hourlyRateMinor, currencyCode: currencyCode))/h"
                            : "已打卡 \(LifeHoursFormatter.formatCompact(minutes: allocation.totalReferenceMinutes, dailyStandardMinutes: allocation.dailyStandardMinutes)) · \(Money.format(allocation.hourlyRateMinor, currencyCode: currencyCode))/h"
                    )
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))
                }
            }

            if let allocation = workAllocation, !allocation.items.isEmpty {
                GeometryReader { geometry in
                    let totalWidth = max(1, geometry.size.width)
                    HStack(spacing: 2) {
                        ForEach(allocation.items) { item in
                            let frac = max(0.02, clampedFraction(item.shareRatio))
                            let segColor: Color = item.isSavings
                                ? incomeColor
                                : LedgerTheme.color(for: item.colorToken ?? "blue")
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(segColor)
                                .frame(width: max(4, totalWidth * frac))
                        }
                    }
                }
                .frame(height: 12)
                .clipShape(Capsule())

                VStack(spacing: 8) {
                    ForEach(allocation.items) { item in
                        let rowColor: Color = item.isSavings
                            ? incomeColor
                            : LedgerTheme.color(for: item.colorToken ?? "blue")
                        HStack(spacing: 10) {
                            Image(systemName: item.icon ?? (item.isSavings ? "sparkles" : "tag.fill"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(rowColor)
                                .frame(width: 26, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(rowColor.opacity(0.14))
                                )

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.caption.weight(item.isSavings ? .semibold : .medium))
                                    .foregroundStyle(item.isSavings ? incomeColor : .primary)
                                    .lineLimit(1)
                                Text("\(Money.format(item.amountMinor, currencyCode: currencyCode)) · 占 \(roundedPercent(item.shareRatio))%")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 4)

                            Text(LifeHoursFormatter.format(minutes: item.lifeMinutes, dailyStandardMinutes: allocation.dailyStandardMinutes))
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(item.isSavings ? incomeColor : .primary)
                        }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "clock.badge.questionmark")
                        .font(.title3)
                        .foregroundStyle(accent)
                    Text("在「资产 → 工时与时薪」配置岗位薪资或记录本月工资后，这里会直观展示你每个月的工作时间都花在了哪些分类、以及真正留给自己的储蓄时间。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private var spendReflectionOverviewCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)
        let stats = reflectionSummary ?? SpendReflectionSummary()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("消费价值与后悔度复盘", systemImage: "arrow.uturn.left.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                GlassEffectContainer(spacing: 4) {
                    NavigationLink {
                        SpendReflectionView()
                    } label: {
                        HStack(spacing: 3) {
                            Text(stats.pendingDueCount > 0 ? "回访 (\(stats.pendingDueCount))" : "查看榜单")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(stats.pendingDueCount > 0 ? .orange : accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }

            HStack(spacing: 10) {
                radarMetric(
                    title: "值回票价",
                    valueText: "\(stats.worthItCount) 笔",
                    subtitle: stats.worthItTopItems.first?.title ?? "暂无上榜",
                    tint: incomeColor
                )

                radarMetric(
                    title: "后悔消费",
                    valueText: "\(stats.regretCount) 笔",
                    subtitle: stats.regretTotalMinor > 0
                        ? Money.format(stats.regretTotalMinor, currencyCode: currencyCode)
                        : "零后悔",
                    tint: stats.regretCount > 0 ? expenseColor : .secondary
                )

                radarMetric(
                    title: "深夜冲动",
                    valueText: "\(stats.lateNightImpulseCount) 笔",
                    subtitle: "22:00 – 04:00",
                    tint: stats.lateNightImpulseCount > 0 ? .orange : .secondary
                )
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private var coolingWishlistOverviewCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let stats = wishlistSummary ?? CoolingWishlistSummary()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("72h 冷静心愿单", systemImage: "snowflake")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                GlassEffectContainer(spacing: 4) {
                    NavigationLink {
                        CoolingWishlistView()
                    } label: {
                        HStack(spacing: 3) {
                            Text(stats.readyCount > 0 ? "到期 \(stats.readyCount) 件" : "去冷静")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(stats.readyCount > 0 ? incomeColor : accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }

            HStack(spacing: 10) {
                radarMetric(
                    title: "冷静中",
                    valueText: "\(stats.coolingCount) 件",
                    subtitle: stats.readyCount > 0 ? "\(stats.readyCount) 件冷静期已满" : "先放 72h 再决定",
                    tint: accent
                )

                radarMetric(
                    title: "累计拔草省下",
                    valueText: environment.maskedMoney(stats.avoidedTotalMinor, currencyCode: currencyCode),
                    subtitle: "成功省下 \(stats.avoidedCount) 笔",
                    tint: stats.avoidedTotalMinor > 0 ? incomeColor : .secondary
                )
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private var spendIntentBreakdownCard: some View {
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("本月消费意图占比", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("共 \(intentBreakdown.reduce(0) { $0 + $1.count }) 笔")
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geometry in
                let totalWidth = max(1, geometry.size.width)
                HStack(spacing: 2) {
                    ForEach(intentBreakdown) { item in
                        let frac = max(0.02, clampedFraction(item.shareRatio))
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(intentColor(item.intent))
                            .frame(width: max(4, totalWidth * frac))
                    }
                }
            }
            .frame(height: 10)
            .clipShape(Capsule())

            VStack(spacing: 7) {
                ForEach(intentBreakdown) { item in
                    let tint = intentColor(item.intent)
                    let pct = roundedPercent(item.shareRatio)
                    let lifeLabel: String? = workAllocation.flatMap { alloc in
                        LifeHoursFormatter.compactLabel(
                            amountMinor: item.amountMinor,
                            hourlyRateMinor: alloc.hourlyRateMinor,
                            dailyStandardMinutes: alloc.dailyStandardMinutes
                        )
                    }
                    HStack(spacing: 8) {
                        Circle()
                            .fill(tint)
                            .frame(width: 8, height: 8)
                        Text(item.label)
                            .font(.caption.weight(.semibold))
                        Text("\(item.count) 笔 · \(pct)%")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(Money.format(item.amountMinor, currencyCode: currencyCode))
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                            if let lifeLabel {
                                Text("⏱ \(lifeLabel)")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func intentColor(_ intent: SpendIntent?) -> Color {
        switch intent {
        case .essential: .blue
        case .joy: .purple
        case .impulse: .orange
        case .social: .pink
        case nil: .secondary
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

    private var recurringRadarCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let expenseBills = upcomingBills.filter { $0.rule.kind == .expense }
        let sameCurrencyExpenseBills = expenseBills.filter { $0.rule.currencyCode == currencyCode }
        let upcomingExpenseMinor = sameCurrencyExpenseBills.reduce(Int64(0)) { $0 + $1.rule.amountMinor }
        let hasOtherCurrency = expenseBills.contains { $0.rule.currencyCode != currencyCode }
        let overdueCount = upcomingBills.filter(\.isOverdue).count

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("固定支出与订阅雷达", systemImage: "repeat.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                GlassEffectContainer(spacing: 4) {
                    NavigationLink {
                        RecurringRulesView()
                    } label: {
                        HStack(spacing: 3) {
                            Text("管理规则")
                                .font(.caption.weight(.semibold))
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }

            HStack(spacing: 10) {
                radarMetric(
                    title: "未来 30 天待处理",
                    valueText: "\(upcomingBills.count) 笔",
                    subtitle: overdueCount > 0 ? "含 \(overdueCount) 笔已逾期" : "按期提醒",
                    tint: overdueCount > 0 ? .red : .primary
                )

                radarMetric(
                    title: "预计固定支出",
                    valueText: Money.format(upcomingExpenseMinor, currencyCode: currencyCode),
                    subtitle: hasOtherCurrency ? "含其他币种未折算" : "\(expenseBills.count) 笔支出规则",
                    tint: environment.themeAccent.expenseColor(for: colorScheme)
                )

                radarMetric(
                    title: "疑似订阅",
                    valueText: "\(subscriptionCandidates.count) 项",
                    subtitle: subscriptionCandidates.isEmpty ? "暂无新发现" : "可一键转规则",
                    tint: subscriptionCandidates.isEmpty ? .secondary : .orange
                )
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func radarMetric(title: String, valueText: String, subtitle: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(valueText)
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045))
        )
    }

    private func monthlyReviewCard(_ review: MonthlyReviewSummary) -> some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)
        let savingRateText = review.savingRate.map { "\(roundedPercent($0))%" } ?? "—"
        let savingRateColor: Color = {
            guard let rate = review.savingRate else { return .secondary }
            return rate >= 0 ? incomeColor : expenseColor
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("月度复盘与异常消费")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(review.anomalies.isEmpty ? "无异常消费" : "异常 \(review.anomalies.count) 笔")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(review.anomalies.isEmpty ? incomeColor : .orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill((review.anomalies.isEmpty ? incomeColor : .orange).opacity(colorScheme == .dark ? 0.20 : 0.12))
                    )
            }

            HStack(spacing: 8) {
                deltaBadge(
                    title: "支出环比",
                    deltaMinor: review.momExpenseDeltaMinor,
                    deltaRatio: review.momExpenseDeltaRatio
                )
                deltaBadge(
                    title: "支出同比",
                    deltaMinor: review.yoyExpenseDeltaMinor,
                    deltaRatio: review.yoyExpenseDeltaRatio
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text("储蓄率")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(savingRateText)
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(savingRateColor)
                        .lineLimit(1)
                    Text(review.savingRate == nil ? "无可用收入" : "结余/可支配")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045))
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("分类变动 Top 5")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if review.topCategoryChanges.isEmpty {
                    Text("与上月相比暂无分类净支出变化。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(review.topCategoryChanges.prefix(5))) { item in
                        let deltaColor: Color = item.deltaMinor > 0 ? expenseColor : (item.deltaMinor < 0 ? incomeColor : .secondary)
                        HStack(spacing: 10) {
                            Image(systemName: item.icon ?? "tag.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(LedgerTheme.color(for: item.colorToken))
                                .frame(width: 26, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(LedgerTheme.color(for: item.colorToken).opacity(0.14))
                                )

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.categoryName)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Text("上月 \(Money.format(item.previousMinor, currencyCode: currencyCode)) → 本月 \(Money.format(item.currentMinor, currencyCode: currencyCode))")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            VStack(alignment: .trailing, spacing: 2) {
                                Text(Money.format(item.deltaMinor, currencyCode: currencyCode, showSign: true))
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(deltaColor)
                                if let ratio = item.deltaRatio {
                                    Text(formatSignedPercent(ratio))
                                        .font(.caption2)
                                        .monospacedDigit()
                                        .foregroundStyle(deltaColor)
                                }
                            }
                        }
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: review.anomalies.isEmpty ? "checkmark.shield" : "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(review.anomalies.isEmpty ? incomeColor : .orange)
                    Text("异常高额消费提示")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                if review.anomalies.isEmpty {
                    Text("本月未检测到显著高于近 6 个月基线的高额消费。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(review.anomalies) { anomaly in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(anomaly.merchantOrNote)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Text(anomaly.categoryName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))
                                Spacer(minLength: 4)
                                Text(Money.format(anomaly.netAmountMinor, currencyCode: currencyCode))
                                    .font(.subheadline.weight(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(expenseColor)
                            }

                            HStack(spacing: 6) {
                                Text("基线 \(Money.format(anomaly.baselineMinor, currencyCode: currencyCode))")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Text("\(Self.formatMultiple(anomaly.multiple))x")
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.orange.opacity(colorScheme == .dark ? 0.22 : 0.14)))
                                Spacer(minLength: 4)
                                Text(Self.shortDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(anomaly.occurredAt) / 1000.0)))
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }

                            Text(anomaly.reason)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
                        )
                    }
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func deltaBadge(title: String, deltaMinor: Int64, deltaRatio: Decimal?) -> some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)
        // Spending increase is unfavorable (expenseColor); decrease is favorable (incomeColor).
        let tint: Color = deltaMinor > 0 ? expenseColor : (deltaMinor < 0 ? incomeColor : .secondary)
        let ratioText = deltaRatio.map(formatSignedPercent) ?? "无基期"

        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(Money.format(deltaMinor, currencyCode: currencyCode, showSign: true))
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Text(ratioText)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045))
        )
    }

    private func annualReviewCard(_ review: AnnualReviewSummary) -> some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)
        let savingRateText = review.savingRate.map { "\(roundedPercent($0))%" } ?? "—"
        let savingRateColor: Color = {
            guard let rate = review.savingRate else { return .secondary }
            return rate >= 0 ? incomeColor : expenseColor
        }()
        let yoyColor: Color = review.yoyExpenseDeltaMinor > 0 ? expenseColor : (review.yoyExpenseDeltaMinor < 0 ? incomeColor : .secondary)
        let topThree = Array(review.topCategories.prefix(3))
        let positiveTotal = review.topCategories.filter { $0.netAmountMinor > 0 }.reduce(Int64(0)) { $0 + $1.netAmountMinor }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(String(review.year)) 年度复盘")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(review.yoyExpenseDeltaRatio.map { "同比 \(formatSignedPercent($0))" } ?? "无去年基期")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(yoyColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(yoyColor.opacity(colorScheme == .dark ? 0.20 : 0.12)))
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                summaryMetric(title: "全年净支出", value: review.totalNetExpenseMinor, tint: .primary)
                summaryMetric(title: "全年可支配收入", value: review.totalDisposableIncomeMinor, tint: incomeColor)
                summaryMetric(
                    title: "全年净结余",
                    value: review.netSavingsMinor,
                    tint: review.netSavingsMinor >= 0 ? incomeColor : expenseColor,
                    showSign: true
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text("全年储蓄率")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(savingRateText)
                        .font(.headline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(savingRateColor)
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

            HStack {
                Text("支出同比变动")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(Money.format(review.yoyExpenseDeltaMinor, currencyCode: currencyCode, showSign: true))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(yoyColor)
                Text("（去年 \(Money.format(review.previousYearNetExpenseMinor, currencyCode: currencyCode))）")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("最高支出月份")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let peak = review.peakExpenseMonth {
                    Text("\(peak.month) 月 · \(Money.format(peak.netExpenseMinor, currencyCode: currencyCode))")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                } else {
                    Text("暂无数据")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("年度支出 Top 3 分类")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if topThree.isEmpty {
                    Text("本年度暂无分类支出记录。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(topThree.enumerated()), id: \.element.id) { index, item in
                        let sharePct: Int = (positiveTotal > 0 && item.netAmountMinor > 0)
                            ? roundedPercent(Decimal(item.netAmountMinor) / Decimal(positiveTotal))
                            : 0
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(.caption2.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))

                            Image(systemName: item.icon ?? "tag.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(LedgerTheme.color(for: item.colorToken))
                                .frame(width: 24, height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(LedgerTheme.color(for: item.colorToken).opacity(0.14))
                                )

                            Text(item.categoryName)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)

                            Spacer()

                            if positiveTotal > 0 && item.netAmountMinor > 0 {
                                Text("\(sharePct)%")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }

                            Text(Money.format(item.netAmountMinor, currencyCode: currencyCode))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                        }
                    }
                }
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
                Text("每日消费热力图与零消费打卡")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let selectedDay {
                    Text("\(selectedDay.dateString)：\(Money.format(selectedDay.netExpenseMinor, currencyCode: currencyCode))")
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                } else {
                    Text("轻点日期看当天明细")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if let noSpendSummary, noSpendSummary.elapsedDaysCount > 0 {
                let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
                HStack(spacing: 8) {
                    Label("零消费 \(noSpendSummary.noSpendDaysCount)/\(noSpendSummary.elapsedDaysCount) 天", systemImage: "leaf.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(incomeColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(incomeColor.opacity(0.14)))

                    if noSpendSummary.currentStreakDays > 0 {
                        Text("连打卡 \(noSpendSummary.currentStreakDays) 天")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.teal)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.teal.opacity(0.14)))
                    }

                    Spacer()

                    Text("最长连续 \(noSpendSummary.longestStreakDays) 天")
                        .font(.caption2)
                        .monospacedDigit()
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
                    let isElapsedNoSpend = point.netExpenseMinor <= 0 && (noSpendSummary?.elapsedDaysCount ?? 0) >= point.day
                    Button {
                        selectedDay = point
                        loadSelectedDayDetails(point)
                    } label: {
                        ZStack(alignment: .bottom) {
                            Text("\(point.day)")
                                .font(.caption2.weight(point.netExpenseMinor > 0 ? .semibold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(intensity > 0.55 ? .white : .primary)
                            if isElapsedNoSpend {
                                Circle()
                                    .fill(environment.themeAccent.incomeColor(for: colorScheme))
                                    .frame(width: 4, height: 4)
                                    .offset(y: 7)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(
                                    point.netExpenseMinor > 0
                                        ? Color.orange.opacity(0.18 + intensity * 0.82)
                                        : (isElapsedNoSpend ? Color.green.opacity(colorScheme == .dark ? 0.14 : 0.08) : Color.primary.opacity(0.04))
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

            if let selectedDay {
                Divider().opacity(0.45)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(selectedDay.dateString) 明细")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        if selectedDayWorkMinutes > 0 {
                            Label("当日工时 \(LifeHoursFormatter.formatCompact(minutes: Int64(selectedDayWorkMinutes)))", systemImage: "clock.fill")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.teal)
                        }
                    }

                    if selectedDayTransactions.isEmpty {
                        Text("这一天没有支出记录，妥妥的零消费日！")
                            .font(.caption2)
                            .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                    } else {
                        ForEach(Array(selectedDayTransactions.prefix(8)), id: \.transaction.id) { detail in
                            let tx = detail.transaction
                            let catName = tx.categoryID.flatMap { categoriesByID[$0]?.name } ?? "未分类"
                            HStack(spacing: 8) {
                                Text(tx.merchant?.isEmpty == false ? tx.merchant! : catName)
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer()
                                Text(Money.format(tx.amountMinor, currencyCode: tx.currencyCode))
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                            }
                        }
                    }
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
                HStack(spacing: 6) {
                    Button("+ 分类预算") {
                        editingCategoryBudget = CategoryBudgetEditorContext(
                            existingBudget: nil,
                            preselectedCategoryID: nil
                        )
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button(budgetPace == nil ? "设总预算" : "改总预算") {
                        showBudgetEditor = true
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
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

            if !categoryBudgetPaces.isEmpty {
                Divider().opacity(0.55)

                VStack(alignment: .leading, spacing: 10) {
                    Text("分类预算（\(categoryBudgetPaces.count) 项）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(categoryBudgetPaces) { item in
                        let spentPct = roundedPercent(item.spentRatio)
                        let elapsedPct = roundedPercent(item.elapsedMonthRatio)
                        let frac = clampedFraction(item.spentRatio)
                        let barColor: Color = item.remainingMinor < 0 ? .red : (spentPct > elapsedPct + 10 ? .orange : LedgerTheme.color(for: item.colorToken))
                        Button {
                            editingCategoryBudget = CategoryBudgetEditorContext(
                                existingBudget: item.budget,
                                preselectedCategoryID: item.categoryID
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 8) {
                                    Image(systemName: item.icon ?? "tag.fill")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(LedgerTheme.color(for: item.colorToken))
                                        .frame(width: 24, height: 24)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(LedgerTheme.color(for: item.colorToken).opacity(0.14))
                                        )
                                    Text(item.categoryName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text(
                                        item.remainingMinor >= 0
                                            ? "剩 \(Money.format(item.remainingMinor, currencyCode: currencyCode))"
                                            : "超 \(Money.format(Int64(clamping: item.remainingMinor.magnitude), currencyCode: currencyCode))"
                                    )
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(item.remainingMinor < 0 ? .red : .secondary)
                                }

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(0.08)).frame(height: 7)
                                        Capsule()
                                            .fill(barColor)
                                            .frame(width: max(geo.size.width * frac, frac > 0 ? 6 : 0), height: 7)
                                    }
                                }
                                .frame(height: 7)

                                HStack {
                                    Text("\(Money.format(item.spentMinor, currencyCode: currencyCode)) / \(Money.format(item.limitMinor, currencyCode: currencyCode))")
                                        .font(.caption2)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(spentPct)%")
                                        .font(.caption2.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(item.remainingMinor < 0 ? .red : .secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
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

    private var deepDiveShortcutsRow: some View {
        HStack(spacing: 10) {
            NavigationLink {
                HabitDiagnosticsView(year: selectedYear, month: selectedMonth)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "cup.and.saucer.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("商户与拿铁因子")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("排行 · 深夜 · 周末")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .cardContainerStyle(padding: 12, cornerRadius: 18)
            }
            .buttonStyle(.plain)

            NavigationLink {
                TagBreakdownView()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "number")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("#标签 专项账单")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("旅行 · 装修 · 项目")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .cardContainerStyle(padding: 12, cornerRadius: 18)
            }
            .buttonStyle(.plain)
        }
    }

    private var savingGoalsOverviewCard: some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let summary = savingGoalsSummary

        return NavigationLink {
            SavingGoalsView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "banknote.fill")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(incomeColor)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(incomeColor.opacity(0.14)))

                VStack(alignment: .leading, spacing: 3) {
                    Text("攒钱罐（储蓄目标）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    if let summary, summary.activeCount > 0 {
                        Text("已攒 \(environment.maskedMoney(summary.totalSavedMinor, currencyCode: currencyCode)) / \(environment.maskedMoney(summary.totalTargetMinor, currencyCode: currencyCode)) · \(summary.activeCount) 个目标")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        Text("设定应急金或心愿目标，把拔草省下的钱直接存进去")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }

    private func loadSelectedDayDetails(_ point: DailySpendPoint) {
        guard let ledgerID = activeLedger?.id else { return }
        let cal = Self.gregorianCalendar
        guard let dayStart = cal.date(from: DateComponents(year: selectedYear, month: selectedMonth, day: point.day)),
              let nextDay = cal.date(byAdding: .day, value: 1, to: dayStart) else {
            selectedDayTransactions = []
            selectedDayWorkMinutes = 0
            return
        }
        let fromMs = Int64((dayStart.timeIntervalSince1970 * 1000).rounded())
        let toMs = Int64((nextDay.timeIntervalSince1970 * 1000).rounded()) - 1
        let txs = (try? environment.transactionRepository.fetchLedgerTransactions(ledgerID: ledgerID, fromMs: fromMs, toMs: toMs)) ?? []
        selectedDayTransactions = txs.filter { $0.transaction.kind == .expense }
        let profiles = (try? environment.workLogRepository.listProfiles(ledgerID: ledgerID, includeInactive: true)) ?? []
        var totalMins = 0
        for profile in profiles {
            let logs = (try? environment.workLogRepository.listLogs(profileID: profile.id, fromDate: point.dateString, toDate: point.dateString)) ?? []
            totalMins += logs.reduce(0) { $0 + $1.regularMinutes + $1.overtimeMinutes }
        }
        selectedDayWorkMinutes = totalMins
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
            noSpendSummary = environment.insightsService.noSpendStreakSummary(
                from: dailyHeatmap,
                year: selectedYear,
                month: selectedMonth,
                referenceDate: Date()
            )
            if let currentDay = selectedDay {
                selectedDay = dailyHeatmap.first(where: { $0.id == currentDay.id })
                if let refreshed = selectedDay {
                    loadSelectedDayDetails(refreshed)
                } else {
                    selectedDayTransactions = []
                    selectedDayWorkMinutes = 0
                }
            }
            budgetPace = try environment.insightsService.budgetPace(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth,
                referenceDate: Date(),
                refundMode: refundMode
            )
            categoryBudgetPaces = try environment.insightsService.categoryBudgetPaces(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth,
                referenceDate: Date(),
                refundMode: refundMode
            )
            expenseCategories = try environment.ledgerRepository.listCategories(
                ledgerID: ledgerID,
                direction: .expense,
                includeDeleted: false
            )
            let allCats = (try? environment.ledgerRepository.listCategories(ledgerID: ledgerID, direction: nil, includeDeleted: true)) ?? []
            categoriesByID = Dictionary(uniqueKeysWithValues: allCats.map { ($0.id, $0) })
            intentBreakdown = try environment.insightsService.spendIntentBreakdown(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth,
                refundMode: refundMode
            )

            let range = Self.monthRangeMs(year: selectedYear, month: selectedMonth)
            investmentPnL = try environment.insightsService.investmentPnL(
                ledgerID: ledgerID,
                fromMs: range.fromMs,
                toMs: range.toMs
            )

            let now = Date()
            upcomingBills = try environment.recurringRuleRepository.upcomingBills(
                ledgerID: ledgerID,
                withinDays: 30,
                referenceDate: now
            )
            subscriptionCandidates = try environment.recurringRuleRepository.detectSubscriptionCandidates(
                ledgerID: ledgerID,
                referenceDate: now
            )
            monthlyReview = try environment.insightsService.monthlyReview(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth,
                refundMode: refundMode
            )
            annualReview = try environment.insightsService.annualReview(
                ledgerID: ledgerID,
                year: selectedYear,
                refundMode: refundMode
            )
            let cockpit = try environment.lifeHoursService.computeDashboard(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth,
                referenceDate: Date(),
                savingsTargetMinor: environment.monthlySavingsTargetMinor,
                refundMode: refundMode
            )
            workAllocation = cockpit.workAllocation
            reflectionSummary = try environment.spendReflectionRepository.summary(
                ledgerID: ledgerID,
                year: selectedYear,
                month: selectedMonth
            )
            wishlistSummary = try? environment.coolingWishlistRepository.summary(ledgerID: ledgerID)
            savingGoalsSummary = try? environment.savingGoalRepository.summary(ledgerID: ledgerID)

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

    private func formatSignedPercent(_ ratio: Decimal) -> String {
        let pct = roundedPercent(ratio)
        return pct > 0 ? "+\(pct)%" : "\(pct)%"
    }

    private static func formatMultiple(_ value: Decimal) -> String {
        var input = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &input, 1, .plain)
        return rounded.isNaN ? "0" : String(describing: rounded)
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

struct BudgetEditorSheet: View {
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

struct CategoryBudgetEditorSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let yearMonth: String
    let currencyCode: String
    let categories: [LedgerCore.Category]
    let existingBudget: Budget?
    let preselectedCategoryID: UUID?
    let onSaved: () -> Void

    @State private var selectedCategoryID: UUID?
    @State private var limitText: String
    @State private var isConfirmingDelete = false
    @State private var errorMessage: String?

    init(
        ledgerID: UUID,
        yearMonth: String,
        currencyCode: String,
        categories: [LedgerCore.Category],
        existingBudget: Budget?,
        preselectedCategoryID: UUID?,
        onSaved: @escaping () -> Void
    ) {
        self.ledgerID = ledgerID
        self.yearMonth = yearMonth
        self.currencyCode = currencyCode
        self.categories = categories
        self.existingBudget = existingBudget
        self.preselectedCategoryID = preselectedCategoryID
        self.onSaved = onSaved
        let initialCatID = preselectedCategoryID ?? existingBudget?.categoryID ?? categories.first?.id
        _selectedCategoryID = State(initialValue: initialCatID)
        _limitText = State(initialValue: existingBudget.map { plainMinorString($0.limitMinor) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("支出分类", selection: $selectedCategoryID) {
                        ForEach(categories) { category in
                            let prefix = category.parentID == nil ? "" : "└ "
                            Text("\(prefix)\(category.name)").tag(UUID?.some(category.id))
                        }
                    }
                    .disabled(existingBudget != nil)

                    HStack {
                        Text("月度上限（\(currencyCode)）")
                        Spacer()
                        TextField("如 1500.00", text: $limitText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 140)
                    }
                } header: {
                    Text("\(yearMonth) 分类月度预算")
                } footer: {
                    Text("设置一级分类预算时，会自动汇总其下所有二级子分类净支出，并在后续月份自动沿用。")
                }

                if existingBudget != nil {
                    Section {
                        Button(role: .destructive) {
                            isConfirmingDelete = true
                        } label: {
                            Text("删除该分类预算")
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
            .navigationTitle(existingBudget == nil ? "新增分类预算" : "编辑分类预算")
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
            .alert("确认删除分类预算", isPresented: $isConfirmingDelete) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { deleteExisting() }
            } message: {
                Text("删除后该分类不再进行月度超支预警。")
            }
        }
    }

    private func deleteExisting() {
        guard let existingBudget else { return }
        do {
            try environment.budgetRepository.deleteBudget(id: existingBudget.id, actorID: environment.localUserID)
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func save() {
        guard let categoryID = selectedCategoryID else {
            errorMessage = "请选择支出分类"
            return
        }
        let trimmed = limitText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let limitMinor = try? Money.parseMinorUnits(trimmed), limitMinor > 0 else {
            errorMessage = "请输入大于 0 的预算金额"
            return
        }
        do {
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
            let budget = Budget(
                ledgerID: ledgerID,
                categoryID: categoryID,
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
