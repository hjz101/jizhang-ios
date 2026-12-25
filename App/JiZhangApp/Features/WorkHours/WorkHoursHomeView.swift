import Charts
import LedgerCore
import SwiftUI

struct WorkHoursHomeView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let initialWorkDate: String?

    @State private var personalLedger: Ledger?
    @State private var profiles: [WorkProfile] = []
    @State private var selectedProfileID: UUID?
    @State private var displayYear: Int
    @State private var displayMonth: Int
    @State private var summary: MonthlyWorkSummary?
    @State private var hourlyTrend: [WorkLogRepository.MonthlyTrendPoint] = []
    @State private var monthlyLogs: [WorkLog] = []
    @State private var todayLog: WorkLog?
    @State private var unsettledLogsCount: Int = 0
    @State private var selectedProfileHasAnyLogs: Bool = false

    @State private var activeSheet: WorkHoursSheet?
    @State private var pendingDeleteProfile: WorkProfile?
    @State private var pendingOverwriteQuickCheckIn: PendingQuickCheckInOverwrite?
    @State private var isMutating = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    init(initialWorkDate: String? = nil) {
        self.initialWorkDate = initialWorkDate
        let current = initialWorkDate
            .flatMap(WorkHoursFormat.yearMonth(fromWorkDate:))
            ?? WorkHoursFormat.currentYearMonth()
        _displayYear = State(initialValue: current.year)
        _displayMonth = State(initialValue: current.month)
    }

    private var selectedProfile: WorkProfile? {
        profiles.first(where: { $0.id == selectedProfileID }) ?? profiles.first
    }

    private var isUsingFallbackPersonalLedger: Bool {
        guard let personalLedger else { return false }
        return personalLedger.id != environment.activeLedgerID
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                VStack(spacing: 14) {
                    if isUsingFallbackPersonalLedger, let personalLedger {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(environment.themeAccent.accentColor(for: colorScheme))
                            Text("工时数据仅保存在个人账本「\(personalLedger.name)」，不会同步至共享账本。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .liquidGlassTintedCard(
                            tint: environment.themeAccent.accentColor(for: colorScheme),
                            padding: 10,
                            cornerRadius: 16
                        )
                    }

                    if let statusMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                            Text(statusMessage)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }
                        .liquidGlassTintedCard(
                            tint: environment.themeAccent.incomeColor(for: colorScheme),
                            padding: 12,
                            cornerRadius: 18
                        )
                    }

                    if let errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                            Spacer(minLength: 0)
                        }
                        .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if personalLedger == nil {
                        unavailableLedgerCard
                    } else if profiles.isEmpty {
                        emptyProfilesCard
                    } else {
                        profileSwitcherBar
                        LiquidGlassMonthSwitcher(year: displayYear, month: displayMonth) { delta in
                            shiftMonth(by: delta)
                        }
                        if let profile = selectedProfile {
                            selectedProfileActionsRow(profile)
                            if let summary {
                                summaryCard(summary: summary, profile: profile)
                            }
                            if hourlyTrend.contains(where: { $0.actualHourlyRateMinor != nil }) {
                                hourlyTrendCard(profile: profile)
                            }
                            todayActionStrip(profile: profile)
                            monthlyLogsSection(profile: profile)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("工时与计薪")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    activeSheet = .reminderSettings
                } label: {
                    Image(systemName: environment.workReminderEnabled ? "bell.badge.fill" : "bell")
                        .fontWeight(.semibold)
                }
                .accessibilityLabel("打卡提醒设置")
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .createProfile(let ledgerID):
                WorkProfileEditorSheet(
                    ledgerID: ledgerID,
                    defaultSortOrder: profiles.count
                ) { created in
                    selectedProfileID = created.id
                    statusMessage = "已创建工作项目「\(created.name)」"
                    loadData()
                }

            case .editProfile(let profile, let hasLogs):
                WorkProfileEditorSheet(
                    ledgerID: profile.ledgerID,
                    existingProfile: profile,
                    hasExistingLogs: hasLogs
                ) { updated in
                    selectedProfileID = updated.id
                    statusMessage = "已更新「\(updated.name)」"
                    loadData()
                }

            case .checkIn(let ledgerID, let profileID, let workDate, let existingLog):
                let availableProfiles = existingLog == nil
                    ? profiles.filter(\.isActive)
                    : profiles
                let sheetProfiles = availableProfiles.isEmpty ? profiles : availableProfiles
                WorkLogCheckInSheet(
                    ledgerID: ledgerID,
                    profiles: sheetProfiles,
                    initialProfileID: profileID,
                    initialWorkDate: workDate,
                    existingLog: existingLog,
                    onSaved: { saved in
                        let label = saved.isRestDay ? "已标记休息" : "已保存工时"
                        statusMessage = "\(label)（\(saved.workDate)）"
                        loadData()
                    },
                    onDeleted: {
                        statusMessage = "已删除工时记录"
                        loadData()
                    }
                )

            case .settlement(let profile):
                WorkLogSettlementSheet(
                    profile: profile,
                    preferredYear: displayYear,
                    preferredMonth: displayMonth
                ) { settledCount, totalMinor in
                    statusMessage = "已结薪 \(settledCount) 条工时，共入账 \(Money.format(totalMinor, currencyCode: profile.currencyCode))"
                    loadData()
                }

            case .reminderSettings:
                WorkReminderSettingsSheet()
            }
        }
        .alert(
            "确认删除工作项目",
            isPresented: Binding(
                get: { pendingDeleteProfile != nil },
                set: { if !$0 { pendingDeleteProfile = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingDeleteProfile = nil
            }
            Button("删除", role: .destructive) {
                if let profile = pendingDeleteProfile {
                    deleteProfile(profile)
                }
                pendingDeleteProfile = nil
            }
        } message: {
            if let profile = pendingDeleteProfile {
                Text("将删除项目「\(profile.name)」，该项目将不再出现在工时主页与提醒调度中；已入账的历史结薪收入不受影响。")
            }
        }
        .alert(
            "确认覆盖今日打卡",
            isPresented: Binding(
                get: { pendingOverwriteQuickCheckIn != nil },
                set: { if !$0 { pendingOverwriteQuickCheckIn = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingOverwriteQuickCheckIn = nil
            }
            Button("确认覆盖", role: .destructive) {
                if let pending = pendingOverwriteQuickCheckIn,
                   pending.existingLog.settledTransactionID == nil {
                    quickCheckIn(
                        profile: pending.profile,
                        workDate: pending.workDate,
                        isRestDay: pending.isRestDay
                    )
                }
                pendingOverwriteQuickCheckIn = nil
            }
        } message: {
            if let pending = pendingOverwriteQuickCheckIn {
                Text(overwriteAlertMessage(for: pending))
            }
        }
        .onChange(of: environment.activeLedgerID) { _, _ in
            pendingOverwriteQuickCheckIn = nil
            pendingDeleteProfile = nil
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)-\(displayYear)-\(displayMonth)") {
            loadData()
        }
    }

    // MARK: - Empty States

    private var unavailableLedgerCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder.badge.questionmark")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("未找到可用的个人账本")
                .font(.headline)
            Text("工时与计薪数据仅绑定个人账本，请先创建一个个人账本。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .cardContainerStyle(padding: 24, cornerRadius: 24)
    }

    private var emptyProfilesCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(spacing: 14) {
            Image(systemName: "clock.badge.checkmark")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 72, height: 72)
                .background(Circle().fill(accent.opacity(colorScheme == .dark ? 0.22 : 0.12)))

            VStack(spacing: 6) {
                Text("开始记录每日工时")
                    .font(.title3.weight(.bold))
                Text("支持月薪制（并列对比标准时薪与实际时薪）和小时工制（按日累加、一键结薪入账）。所有数据仅保存在本机，永不同步共享账本。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let ledgerID = personalLedger?.id {
                Button {
                    activeSheet = .createProfile(ledgerID: ledgerID)
                } label: {
                    Label("新建工作项目", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .frame(height: 44)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(accent).interactive(), in: .capsule)
            }
        }
        .frame(maxWidth: .infinity)
        .cardContainerStyle(padding: 24, cornerRadius: 26)
    }

    // MARK: - Profile Switcher

    private var profileSwitcherBar: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(profiles) { profile in
                        let isSelected = profile.id == selectedProfile?.id
                        Button {
                            selectedProfileID = profile.id
                            pendingOverwriteQuickCheckIn = nil
                            pendingDeleteProfile = nil
                            errorMessage = nil
                            loadProfileDetail()
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(profile.isActive ? (isSelected ? Color.white : environment.themeAccent.incomeColor(for: colorScheme)) : Color.secondary.opacity(0.6))
                                    .frame(width: 7, height: 7)
                                Text(profile.name)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(profile.payMode == .monthly ? "月薪" : "小时工")
                                    .font(.caption2)
                                    .opacity(isSelected ? 0.88 : 0.7)
                            }
                            .foregroundStyle(isSelected ? .white : (profile.isActive ? .primary : .secondary))
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(Capsule().fill(isSelected ? accent : Color.clear))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            isSelected ? .regular.tint(accent).interactive() : .regular.interactive(),
                            in: .capsule
                        )
                    }

                    if let ledgerID = personalLedger?.id {
                        Button {
                            activeSheet = .createProfile(ledgerID: ledgerID)
                        } label: {
                            Image(systemName: "plus")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(accent)
                                .frame(width: 36, height: 36)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("新建工作项目")
                    }
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private func selectedProfileActionsRow(_ profile: WorkProfile) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(profile.payMode == .monthly ? "月薪制" : "小时工制")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if !profile.isActive {
                        Text("已停用")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(colorScheme == .dark ? 0.20 : 0.12)))
                    }
                    Text("默认加班 \(WorkHoursFormat.overtimeLabel(for: profile.defaultOvertimeMultiplierBps))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Menu {
                Button {
                    activeSheet = .editProfile(profile: profile, hasLogs: selectedProfileHasAnyLogs)
                } label: {
                    Label("编辑项目", systemImage: "pencil")
                }

                Button {
                    toggleProfileActive(profile)
                } label: {
                    Label(profile.isActive ? "停用项目" : "启用项目", systemImage: profile.isActive ? "pause.circle" : "play.circle")
                }

                Divider()

                Button(role: .destructive) {
                    pendingDeleteProfile = profile
                } label: {
                    Label("删除项目", systemImage: "trash")
                }
            } label: {
                Label("管理", systemImage: "ellipsis.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            .glassEffect(.regular.interactive(), in: .capsule)
            .disabled(isMutating)
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Summary Card

    @ViewBuilder
    private func summaryCard(summary: MonthlyWorkSummary, profile: WorkProfile) -> some View {
        switch profile.payMode {
        case .monthly:
            monthlySalarySummaryCard(summary: summary, profile: profile)
        case .hourly:
            hourlySummaryCard(summary: summary, profile: profile)
        }
    }

    private func monthlySalarySummaryCard(summary: MonthlyWorkSummary, profile: WorkProfile) -> some View {
        let currency = profile.currencyCode
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)

        let actualColor: Color = {
            guard let actual = summary.actualHourlyByProfileMinor else { return .secondary }
            return actual < summary.standardHourlyRateMinor ? expenseColor : incomeColor
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("\(String(summary.year))年\(summary.month)月时薪折算")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("已打卡 \(summary.loggedDayCount) 天 · 休息 \(summary.restDayCount) 天")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("标准折算时薪")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(Money.format(summary.standardHourlyRateMinor, currencyCode: currency))
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("标准 \(WorkHoursFormat.formatDurationDisplay(minutes: profile.standardMonthlyMinutes))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(accent.opacity(colorScheme == .dark ? 0.16 : 0.08))
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text("实际折算时薪")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(summary.actualHourlyByProfileMinor.map { Money.format($0, currencyCode: currency) } ?? "暂无打卡")
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(actualColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("按配置月薪 + 加班费")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(actualColor.opacity(colorScheme == .dark ? 0.16 : 0.08))
                )
            }

            if let netHourly = summary.actualHourlyByNetPayMinor, let netPay = summary.matchedNetPayMinor {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("实发折算时薪")
                            .font(.caption.weight(.semibold))
                        Text("按账本月实发 \(Money.format(netPay, currencyCode: currency)) ÷ 本项目工时")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Money.format(netHourly, currencyCode: currency))
                        .font(.headline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(incomeColor)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(incomeColor.opacity(colorScheme == .dark ? 0.16 : 0.08))
                )
            }

            Divider()

            HStack(spacing: 8) {
                metricCell(title: "正常工时", value: WorkHoursFormat.formatDurationDisplay(minutes: summary.totalRegularMinutes))
                metricCell(title: "加班工时", value: WorkHoursFormat.formatDurationDisplay(minutes: summary.totalOvertimeMinutes))
                metricCell(title: "总工时", value: WorkHoursFormat.formatDurationDisplay(minutes: summary.totalLoggedMinutes))
                metricCell(title: "预估加班费", value: Money.format(summary.totalOvertimeEarnedMinor, currencyCode: currency))
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 24)
    }

    private func hourlySummaryCard(summary: MonthlyWorkSummary, profile: WorkProfile) -> some View {
        let currency = profile.currencyCode
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("本月未结金额")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(Money.format(summary.unsettledEarnedMinor, currencyCode: currency))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(summary.unsettledEarnedMinor > 0 ? .orange : .primary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("标准时薪")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("\(Money.format(summary.standardHourlyRateMinor, currencyCode: currency))/h")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                }
            }

            HStack(spacing: 8) {
                metricCell(title: "总工时", value: WorkHoursFormat.formatDurationDisplay(minutes: summary.totalLoggedMinutes))
                metricCell(title: "本月总应得", value: Money.format(summary.totalEarnedMinor, currencyCode: currency))
                metricCell(title: "已结金额", value: Money.format(summary.settledEarnedMinor, currencyCode: currency))
                metricCell(title: "预估加班费", value: Money.format(summary.totalOvertimeEarnedMinor, currencyCode: currency))
            }

            Text("正常 \(WorkHoursFormat.formatDurationDisplay(minutes: summary.totalRegularMinutes)) · 加班 \(WorkHoursFormat.formatDurationDisplay(minutes: summary.totalOvertimeMinutes)) · 已打卡 \(summary.loggedDayCount) 天 / 休息 \(summary.restDayCount) 天")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Button {
                activeSheet = .settlement(profile: profile)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "banknote.fill")
                    Text(unsettledLogsCount > 0 ? "一键结薪入账（全部未结共 \(unsettledLogsCount) 条）" : "一键结薪入账")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(unsettledLogsCount > 0 ? .white : .secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Capsule().fill(unsettledLogsCount > 0 ? incomeColor : Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .glassEffect(
                unsettledLogsCount > 0 ? .regular.tint(incomeColor).interactive() : .regular,
                in: .capsule
            )
            .disabled(unsettledLogsCount == 0 || isMutating)
        }
        .cardContainerStyle(padding: 16, cornerRadius: 24)
    }

    private func metricCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Today Quick Check-In Strip

    private func todayActionStrip(profile: WorkProfile) -> some View {
        let today = WorkHoursFormat.todayWorkDate()
        let isTodaySettled = todayLog?.settledTransactionID != nil
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        let todayStatusText: String = {
            if let todayLog {
                if todayLog.isRestDay {
                    return "今日已标记休息"
                }
                let total = WorkHoursFormat.formatDurationDisplay(minutes: todayLog.regularMinutes + todayLog.overtimeMinutes)
                return isTodaySettled ? "今日已结薪（\(total)）" : "今日已打卡 \(total)"
            }
            return "今日未打卡（默认 \(WorkHoursFormat.formatDurationDisplay(minutes: profile.defaultRegularMinutes))）"
        }()

        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(
                title: "今日快捷打卡",
                trailing: todayStatusText,
                trailingMonospaced: true
            )

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        requestQuickCheckIn(profile: profile, workDate: today, isRestDay: false)
                    } label: {
                        Label("正常打卡", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(Capsule().fill(accent))
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(accent).interactive(), in: .capsule)
                    .disabled(isMutating || isTodaySettled || !profile.isActive)
                    .opacity((isTodaySettled || !profile.isActive) ? 0.55 : 1.0)

                    Button {
                        requestQuickCheckIn(profile: profile, workDate: today, isRestDay: true)
                    } label: {
                        Label("今天休息", systemImage: "moon.zzz.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .disabled(isMutating || isTodaySettled || !profile.isActive)
                    .opacity((isTodaySettled || !profile.isActive) ? 0.55 : 1.0)

                    Button {
                        activeSheet = .checkIn(
                            ledgerID: profile.ledgerID,
                            profileID: profile.id,
                            workDate: today,
                            existingLog: todayLog
                        )
                    } label: {
                        Label("自定义打卡", systemImage: "slider.horizontal.3")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .disabled(isMutating || (!profile.isActive && todayLog == nil))
                }
            }
        }
    }

    // MARK: - Monthly Logs List

    private func monthlyLogsSection(profile: WorkProfile) -> some View {
        let defaultBackfillDate: String = {
            let current = WorkHoursFormat.currentYearMonth()
            if current.year == displayYear && current.month == displayMonth {
                return WorkHoursFormat.todayWorkDate()
            }
            return String(format: "%04d-%02d-01", displayYear, displayMonth)
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                GlassSectionHeader(
                    title: "本月打卡明细",
                    trailing: monthlyLogs.isEmpty ? nil : "\(monthlyLogs.count) 条",
                    trailingMonospaced: true
                )
                Button {
                    activeSheet = .checkIn(
                        ledgerID: profile.ledgerID,
                        profileID: profile.id,
                        workDate: defaultBackfillDate,
                        existingLog: nil
                    )
                } label: {
                    Label("补录", systemImage: "calendar.badge.plus")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .disabled(!profile.isActive)
            }

            VStack(spacing: 10) {
                if monthlyLogs.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "calendar")
                            .foregroundStyle(.secondary)
                        Text("本月还没有打卡记录，点击上方「正常打卡」或「补录」开始记录。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 8)
                } else {
                    ForEach(monthlyLogs) { log in
                        Button {
                            activeSheet = .checkIn(
                                ledgerID: profile.ledgerID,
                                profileID: profile.id,
                                workDate: log.workDate,
                                existingLog: log
                            )
                        } label: {
                            workLogRow(log: log, profile: profile)
                        }
                        .buttonStyle(.plain)

                        if log.id != monthlyLogs.last?.id {
                            Divider()
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private func workLogRow(log: WorkLog, profile: WorkProfile) -> some View {
        let currency = profile.currencyCode
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(WorkHoursFormat.formatMonthDayWeekday(workDate: log.workDate))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)

                    if log.isRestDay {
                        badgePill("休息日", color: .teal)
                    } else if log.overtimeMinutes > 0 {
                        badgePill("加班 \(WorkHoursFormat.overtimeLabel(for: log.overtimeMultiplierBps))", color: .orange)
                    }

                    if log.settledTransactionID != nil {
                        badgePill("已结薪", color: incomeColor)
                    }
                }

                if log.isRestDay {
                    Text("0 小时")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    let regularText = "正常 \(WorkHoursFormat.formatDurationDisplay(minutes: log.regularMinutes))"
                    let detail = log.overtimeMinutes > 0
                        ? "\(regularText) · 加班 \(WorkHoursFormat.formatDurationDisplay(minutes: log.overtimeMinutes))"
                        : regularText
                    Text(detail)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if let note = log.note, !note.isEmpty {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                if log.isRestDay {
                    Text(Money.format(0, currencyCode: currency))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else if profile.payMode == .monthly && log.computedEarnedMinor == 0 {
                    Text(log.overtimeMinutes > 0 ? "无加班费" : "计入月薪")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text(Money.format(log.computedEarnedMinor, currencyCode: currency))
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(log.settledTransactionID != nil ? incomeColor : .primary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(colorScheme == .dark ? 0.22 : 0.12)))
    }

    // MARK: - Data & Mutations

    private func shiftMonth(by delta: Int) {
        guard let next = WorkHoursFormat.shiftMonth(year: displayYear, month: displayMonth, by: delta) else {
            return
        }
        displayYear = next.year
        displayMonth = next.month
    }

    private func hourlyTrendCard(profile: WorkProfile) -> some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let standardRate = hourlyTrend.last?.standardHourlyRateMinor ?? 0
        let standardDouble = NSDecimalNumber(decimal: Decimal(standardRate) / Decimal(100)).doubleValue
        let loggedPoints = hourlyTrend.filter { $0.actualHourlyRateMinor != nil }
        let latestActual = loggedPoints.last?.actualHourlyRateMinor
        let isDiluted = latestActual.map { standardRate > 0 && $0 < standardRate } ?? false

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("近 6 个月实际时薪趋势", systemImage: "chart.xyaxis.line")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if isDiluted {
                    Text("加班拉低时薪")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.orange.opacity(colorScheme == .dark ? 0.22 : 0.12)))
                } else if standardRate > 0 {
                    Text("基准 \(Money.format(standardRate, currencyCode: profile.currencyCode))/h")
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Chart {
                if standardRate > 0 {
                    RuleMark(y: .value("标准时薪", standardDouble))
                        .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                        .foregroundStyle(Color.secondary.opacity(0.65))
                }
                ForEach(loggedPoints) { point in
                    if let actualMinor = point.actualHourlyRateMinor {
                        let actualDouble = NSDecimalNumber(decimal: Decimal(actualMinor) / Decimal(100)).doubleValue
                        let label = "\(point.month)月"
                        LineMark(
                            x: .value("月份", label),
                            y: .value("实际时薪", actualDouble)
                        )
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .foregroundStyle(accent)

                        PointMark(
                            x: .value("月份", label),
                            y: .value("实际时薪", actualDouble)
                        )
                        .symbolSize(28)
                        .foregroundStyle(actualMinor < standardRate ? Color.orange : accent)
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text("¥\(Int(v.rounded()))")
                                .font(.caption2)
                                .monospacedDigit()
                        }
                    }
                }
            }
            .frame(height: 120)

            Text("虚线为标准时薪基准，橙点表示当月因加班实际时薪低于基准。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func loadData() {
        guard !environment.isDatabaseUnavailable else { return }
        do {
            guard let personalLedgerID = try environment.workLogRepository.resolvePersonalWorkLedgerID(
                preferredLedgerID: environment.activeLedgerID
            ) else {
                personalLedger = nil
                profiles = []
                selectedProfileID = nil
                summary = nil
                monthlyLogs = []
                todayLog = nil
                unsettledLogsCount = 0
                selectedProfileHasAnyLogs = false
                errorMessage = nil
                return
            }

            let allLedgers = try environment.ledgerRepository.listLedgers()
            personalLedger = allLedgers.first(where: { $0.id == personalLedgerID })
            profiles = try environment.workLogRepository.listProfiles(ledgerID: personalLedgerID, includeInactive: true)

            if let currentID = selectedProfileID, profiles.contains(where: { $0.id == currentID }) {
                selectedProfileID = currentID
            } else {
                selectedProfileID = profiles.first(where: \.isActive)?.id ?? profiles.first?.id
            }

            loadProfileDetail()
            errorMessage = nil
        } catch {
            statusMessage = nil
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }

    private func loadProfileDetail() {
        guard let profile = selectedProfile else {
            summary = nil
            monthlyLogs = []
            todayLog = nil
            unsettledLogsCount = 0
            selectedProfileHasAnyLogs = false
            return
        }

        do {
            summary = try environment.workLogRepository.monthlySummary(
                profileID: profile.id,
                year: displayYear,
                month: displayMonth
            )
            hourlyTrend = (try? environment.workLogRepository.monthlyTrend(
                profileID: profile.id,
                months: 6,
                referenceYear: displayYear,
                referenceMonth: displayMonth
            )) ?? []
            let range = WorkHoursFormat.yearMonthRange(year: displayYear, month: displayMonth)
            monthlyLogs = try environment.workLogRepository.listLogs(
                profileID: profile.id,
                fromDate: range.fromDate,
                toDate: range.toDate
            )
            let today = WorkHoursFormat.todayWorkDate()
            todayLog = try environment.workLogRepository.listLogs(
                profileID: profile.id,
                fromDate: today,
                toDate: today
            ).first

            let allLogs = try environment.workLogRepository.listLogs(profileID: profile.id)
            selectedProfileHasAnyLogs = !allLogs.isEmpty
            unsettledLogsCount = profile.payMode == .hourly
                ? allLogs.filter { !$0.isRestDay && $0.computedEarnedMinor > 0 && $0.settledTransactionID == nil }.count
                : 0
            errorMessage = nil
        } catch {
            statusMessage = nil
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }

    private func requestQuickCheckIn(profile: WorkProfile, workDate: String, isRestDay: Bool) {
        guard !isMutating, !environment.isDatabaseUnavailable, profile.isActive else { return }
        if let existing = todayLog, existing.profileID == profile.id, existing.workDate == workDate {
            guard existing.settledTransactionID == nil else { return }
            pendingOverwriteQuickCheckIn = PendingQuickCheckInOverwrite(
                profile: profile,
                workDate: workDate,
                isRestDay: isRestDay,
                existingLog: existing
            )
            return
        }
        quickCheckIn(profile: profile, workDate: workDate, isRestDay: isRestDay)
    }

    private func overwriteAlertMessage(for pending: PendingQuickCheckInOverwrite) -> String {
        let existing = pending.existingLog
        let currentSummary: String
        if existing.isRestDay {
            currentSummary = "休息日"
        } else {
            var parts = ["正常 \(WorkHoursFormat.formatDurationDisplay(minutes: existing.regularMinutes))"]
            if existing.overtimeMinutes > 0 {
                parts.append(
                    "加班 \(WorkHoursFormat.formatDurationDisplay(minutes: existing.overtimeMinutes))（\(WorkHoursFormat.overtimeLabel(for: existing.overtimeMultiplierBps))）"
                )
            } else if existing.overtimeMultiplierBps != pending.profile.defaultOvertimeMultiplierBps {
                parts.append("倍率 \(WorkHoursFormat.overtimeLabel(for: existing.overtimeMultiplierBps))")
            }
            if let note = existing.note, !note.isEmpty {
                parts.append("备注「\(note)」")
            }
            currentSummary = parts.joined(separator: "、")
        }

        let replacementSummary = pending.isRestDay
            ? "休息日（0 小时）"
            : "默认工时（\(WorkHoursFormat.formatDurationDisplay(minutes: pending.profile.defaultRegularMinutes))、无加班、倍率 \(WorkHoursFormat.overtimeLabel(for: pending.profile.defaultOvertimeMultiplierBps))）"
        return "今日「\(pending.profile.name)」已记录：\(currentSummary)。确认覆盖为\(replacementSummary)吗？原有加班、倍率微调与备注将被替换。"
    }

    private func quickCheckIn(profile: WorkProfile, workDate: String, isRestDay: Bool) {
        guard !isMutating, !environment.isDatabaseUnavailable else { return }
        isMutating = true
        defer { isMutating = false }

        do {
            _ = try environment.workLogRepository.upsertLog(
                UpsertWorkLogInput(
                    profileID: profile.id,
                    workDate: workDate,
                    isRestDay: isRestDay,
                    regularMinutes: isRestDay ? 0 : profile.defaultRegularMinutes,
                    overtimeMinutes: 0,
                    overtimeMultiplierBps: profile.defaultOvertimeMultiplierBps
                )
            )
            environment.notifyMutation()
            let env = environment
            Task {
                await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: env)
            }
            statusMessage = isRestDay ? "已标记今日休息" : "已完成今日正常打卡"
            errorMessage = nil
            loadData()
        } catch {
            statusMessage = nil
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }

    private func toggleProfileActive(_ profile: WorkProfile) {
        guard !isMutating, !environment.isDatabaseUnavailable else { return }
        isMutating = true
        defer { isMutating = false }

        do {
            _ = try environment.workLogRepository.setProfileActive(id: profile.id, isActive: !profile.isActive)
            environment.notifyMutation()
            let env = environment
            Task {
                await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: env)
            }
            statusMessage = profile.isActive ? "已停用「\(profile.name)」" : "已启用「\(profile.name)」"
            errorMessage = nil
            loadData()
        } catch {
            statusMessage = nil
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }

    private func deleteProfile(_ profile: WorkProfile) {
        guard !isMutating, !environment.isDatabaseUnavailable else { return }
        isMutating = true
        defer { isMutating = false }

        do {
            try environment.workLogRepository.softDeleteProfile(id: profile.id)
            environment.notifyMutation()
            let env = environment
            Task {
                await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: env)
            }
            statusMessage = "已删除「\(profile.name)」"
            errorMessage = nil
            if selectedProfileID == profile.id {
                selectedProfileID = nil
            }
            loadData()
        } catch {
            statusMessage = nil
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }
}

// MARK: - Sheet Routing

private struct PendingQuickCheckInOverwrite: Identifiable {
    let id = UUID()
    let profile: WorkProfile
    let workDate: String
    let isRestDay: Bool
    let existingLog: WorkLog
}

private enum WorkHoursSheet: Identifiable {
    case createProfile(ledgerID: UUID)
    case editProfile(profile: WorkProfile, hasLogs: Bool)
    case checkIn(ledgerID: UUID, profileID: UUID, workDate: String, existingLog: WorkLog?)
    case settlement(profile: WorkProfile)
    case reminderSettings

    var id: String {
        switch self {
        case .createProfile(let ledgerID):
            "create-profile-\(ledgerID.uuidString)"
        case .editProfile(let profile, _):
            "edit-profile-\(profile.id.uuidString)"
        case .checkIn(_, let profileID, let workDate, let existingLog):
            "check-in-\(profileID.uuidString)-\(workDate)-\(existingLog?.id.uuidString ?? "new")"
        case .settlement(let profile):
            "settlement-\(profile.id.uuidString)"
        case .reminderSettings:
            "reminder-settings"
        }
    }
}

// MARK: - Hourly Settlement Sheet

private struct WorkLogSettlementSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let profile: WorkProfile
    let preferredYear: Int
    let preferredMonth: Int
    let onSettled: (_ count: Int, _ totalMinor: Int64) -> Void

    @State private var unsettledLogs: [WorkLog] = []
    @State private var selectedLogIDs: Set<UUID> = []
    @State private var eligibleAccounts: [Account] = []
    @State private var incomeCategories: [LedgerCore.Category] = []
    @State private var selectedAccountID: UUID?
    @State private var selectedCategoryID: UUID?
    @State private var settledDate: Date = Date()
    @State private var isSettling = false
    @State private var errorMessage: String?

    private var selectedTotal: (minor: Int64, overflowed: Bool) {
        var total: Int64 = 0
        for log in unsettledLogs where selectedLogIDs.contains(log.id) {
            let (next, overflow) = total.addingReportingOverflow(log.computedEarnedMinor)
            if overflow { return (0, true) }
            total = next
        }
        return (total, false)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    VStack(spacing: 14) {
                        if let errorMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                Text(errorMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                                Spacer(minLength: 0)
                            }
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                        }

                        if unsettledLogs.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.largeTitle)
                                    .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                                Text("暂无可结薪工时")
                                    .font(.headline)
                                Text("所有非休息日且金额大于 0 的工时记录均已结薪。")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .cardContainerStyle(padding: 24, cornerRadius: 22)
                        } else {
                            settlementConfigCard
                            selectableLogsCard
                            sanitizedPreviewCard
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("一键结薪入账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSettling)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认结薪") { confirmSettlement() }
                        .fontWeight(.semibold)
                        .disabled(
                            isSettling
                                || selectedLogIDs.isEmpty
                                || selectedAccountID == nil
                                || selectedTotal.overflowed
                                || environment.isDatabaseUnavailable
                        )
                }
            }
            .task {
                loadData()
            }
        }
    }

    private var settlementConfigCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "入账设置（\(profile.currencyCode)）")

            VStack(alignment: .leading, spacing: 12) {
                if eligibleAccounts.isEmpty {
                    Text("当前个人账本没有可用的 \(profile.currencyCode) 非归档非应收账户，请先在「资产」中创建后再结薪。")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else {
                    HStack {
                        Text("入账账户")
                            .font(.subheadline)
                        Spacer()
                        Picker("入账账户", selection: $selectedAccountID) {
                            ForEach(eligibleAccounts) { account in
                                Text(account.name).tag(UUID?.some(account.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(isSettling)
                    }
                }

                HStack {
                    Text("收入分类")
                        .font(.subheadline)
                    Spacer()
                    Picker("收入分类", selection: $selectedCategoryID) {
                        Text("未分类").tag(UUID?.none)
                        ForEach(incomeCategories) { category in
                            Text(category.name).tag(UUID?.some(category.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(isSettling)
                }

                DatePicker(
                    "入账日期",
                    selection: $settledDate,
                    displayedComponents: .date
                )
                .environment(\.calendar, WorkHoursFormat.gregorianCalendar)
                .disabled(isSettling)
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private var selectableLogsCard: some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                GlassSectionHeader(
                    title: "选择待结工时（已选 \(selectedLogIDs.count) / \(unsettledLogs.count)）"
                )
                Button(selectedLogIDs.count == unsettledLogs.count ? "全不选" : "全选") {
                    if selectedLogIDs.count == unsettledLogs.count {
                        selectedLogIDs.removeAll()
                    } else {
                        selectedLogIDs = Set(unsettledLogs.map(\.id))
                    }
                }
                .font(.caption.weight(.semibold))
                .disabled(isSettling)
            }

            VStack(spacing: 10) {
                ForEach(unsettledLogs) { log in
                    let isSelected = selectedLogIDs.contains(log.id)
                    Button {
                        if isSelected {
                            selectedLogIDs.remove(log.id)
                        } else {
                            selectedLogIDs.insert(log.id)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? incomeColor : .secondary)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(WorkHoursFormat.formatMonthDayWeekday(workDate: log.workDate))
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                                Text(
                                    log.overtimeMinutes > 0
                                        ? "正常 \(WorkHoursFormat.formatDurationDisplay(minutes: log.regularMinutes)) · 加班 \(WorkHoursFormat.formatDurationDisplay(minutes: log.overtimeMinutes))（\(WorkHoursFormat.overtimeLabel(for: log.overtimeMultiplierBps))）"
                                        : "正常 \(WorkHoursFormat.formatDurationDisplay(minutes: log.regularMinutes))"
                                )
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Text(Money.format(log.computedEarnedMinor, currencyCode: profile.currencyCode))
                                .font(.subheadline.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isSettling)

                    if log.id != unsettledLogs.last?.id {
                        Divider()
                    }
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private var sanitizedPreviewCard: some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let total = selectedTotal

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("本次结薪总额")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(total.overflowed ? "金额溢出" : Money.format(total.minor, currencyCode: profile.currencyCode))
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(total.overflowed ? .red : incomeColor)
            }

            Divider()

            HStack {
                Text("入账交易摘要")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("工时结算")
                    .font(.caption.weight(.semibold))
            }

            Text("为保护隐私，写入账本的收入交易固定使用脱敏摘要「工时结算」，不包含私人项目名与每日工时备注。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .liquidGlassTintedCard(tint: incomeColor, padding: 14, cornerRadius: 22)
    }

    private func loadData() {
        do {
            let allUnsettled = try environment.workLogRepository.listLogs(
                profileID: profile.id,
                unsettledOnly: true
            )
            unsettledLogs = allUnsettled.filter { !$0.isRestDay && $0.computedEarnedMinor > 0 }

            let preferredPrefix = String(format: "%04d-%02d-", preferredYear, preferredMonth)
            let monthMatches = unsettledLogs.filter { $0.workDate.hasPrefix(preferredPrefix) }
            selectedLogIDs = Set((monthMatches.isEmpty ? unsettledLogs : monthMatches).map(\.id))

            let snapshots = try environment.accountRepository.listAccountBalances(
                ledgerID: profile.ledgerID,
                includeArchived: false
            )
            eligibleAccounts = snapshots
                .map(\.account)
                .filter {
                    !$0.isArchived
                        && $0.type != .receivable
                        && $0.currencyCode.uppercased() == profile.currencyCode.uppercased()
                }
            if let defaultID = profile.defaultAccountID,
               eligibleAccounts.contains(where: { $0.id == defaultID }) {
                selectedAccountID = defaultID
            } else {
                selectedAccountID = eligibleAccounts.first?.id
            }

            incomeCategories = try environment.ledgerRepository.listCategories(
                ledgerID: profile.ledgerID,
                direction: .income
            )
            selectedCategoryID = incomeCategories
                .sorted { lhs, rhs in
                    if lhs.isSystem != rhs.isSystem { return lhs.isSystem && !rhs.isSystem }
                    if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
                .first(where: { $0.name == "工资" })?.id
            errorMessage = nil
        } catch {
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }

    private func confirmSettlement() {
        guard !isSettling,
              !environment.isDatabaseUnavailable,
              let accountID = selectedAccountID,
              !selectedLogIDs.isEmpty,
              !selectedTotal.overflowed else {
            return
        }

        let orderedLogIDs = unsettledLogs
            .filter { selectedLogIDs.contains($0.id) }
            .map(\.id)
        let occurredAtMs = Int64((settledDate.timeIntervalSince1970 * 1000).rounded())

        isSettling = true
        defer { isSettling = false }

        do {
            let result = try environment.workLogRepository.settleWorkLogs(
                SettleWorkLogsInput(
                    profileID: profile.id,
                    logIDs: orderedLogIDs,
                    accountID: accountID,
                    categoryID: selectedCategoryID,
                    defaultToSalaryCategory: false,
                    occurredAtMs: occurredAtMs,
                    actorID: environment.localUserID
                )
            )
            environment.notifyMutation()
            let env = environment
            Task {
                await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: env)
            }
            onSettled(result.settledLogs.count, result.transaction.amountMinor)
            dismiss()
        } catch {
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }
}

// MARK: - Shared Formatting & Exact Decimal Helpers

enum WorkHoursFormat {
    static let commonCurrencies: [String] = ["CNY", "USD", "HKD", "EUR", "GBP"]

    private static let weekdayLabels = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let minutesPerHour = Decimal(60)
    private static let bpsScale = Decimal(100)
    private static let hourlyBpsDivisor = Decimal(6_000)
    private static let maxSupportedMinutesDecimal = Decimal(1_000_000)

    static var gregorianCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        return calendar
    }

    static func todayWorkDate() -> String {
        dateString(from: Date())
    }

    static func currentYearMonth() -> (year: Int, month: Int) {
        let comps = gregorianCalendar.dateComponents([.year, .month], from: Date())
        return (comps.year ?? 2026, comps.month ?? 1)
    }

    static func dateString(from date: Date) -> String {
        let comps = gregorianCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    static func date(fromWorkDate value: String) -> Date? {
        guard let parts = parseWorkDateParts(value) else { return nil }
        let calendar = gregorianCalendar
        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        components.year = parts.year
        components.month = parts.month
        components.day = parts.day
        // Use local noon to avoid DST spring-forward midnight gaps.
        components.hour = 12
        guard let date = calendar.date(from: components) else { return nil }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
        guard roundTrip.year == parts.year,
              roundTrip.month == parts.month,
              roundTrip.day == parts.day else {
            return nil
        }
        return date
    }

    static func yearMonth(fromWorkDate value: String) -> (year: Int, month: Int)? {
        guard let parts = parseWorkDateParts(value) else { return nil }
        return (parts.year, parts.month)
    }

    static func shiftMonth(year: Int, month: Int, by delta: Int) -> (year: Int, month: Int)? {
        let calendar = gregorianCalendar
        guard let base = calendar.date(from: DateComponents(year: year, month: month, day: 15)),
              let shifted = calendar.date(byAdding: .month, value: delta, to: base) else {
            return nil
        }
        let comps = calendar.dateComponents([.year, .month], from: shifted)
        guard let nextYear = comps.year, let nextMonth = comps.month else { return nil }
        return (nextYear, nextMonth)
    }

    static func yearMonthRange(year: Int, month: Int) -> (fromDate: String, toDate: String) {
        let calendar = gregorianCalendar
        let lastDay: Int
        if let firstOfMonth = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
           let range = calendar.range(of: .day, in: .month, for: firstOfMonth) {
            lastDay = range.count
        } else {
            lastDay = 28
        }
        let prefix = String(format: "%04d-%02d", year, month)
        return ("\(prefix)-01", String(format: "%@-%02d", prefix, lastDay))
    }

    static func nextSevenDateStrings(from now: Date) -> [String] {
        let calendar = gregorianCalendar
        let start = calendar.startOfDay(for: now)
        return (0..<7).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: start).map(dateString(from:))
        }
    }

    static func formatMonthDayWeekday(workDate: String) -> String {
        guard let parts = parseWorkDateParts(workDate),
              let resolved = date(fromWorkDate: workDate) else {
            return workDate
        }
        let weekdayIndex = gregorianCalendar.component(.weekday, from: resolved) - 1
        let weekday = (0..<7).contains(weekdayIndex) ? weekdayLabels[weekdayIndex] : ""
        return "\(parts.month)月\(parts.day)日 \(weekday)"
    }

    /// Parses a decimal hour string (e.g. "8", "8.5", "1.25") via Decimal into exact rounded integer minutes.
    static func parseHoursToMinutes(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2,
              !parts[0].isEmpty,
              parts[0].allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        if parts.count == 2 {
            let frac = parts[1]
            guard !frac.isEmpty,
                  frac.allSatisfy({ $0.isASCII && $0.isNumber }),
                  frac.count <= 4 else {
                return nil
            }
        }

        guard let hours = Decimal(string: trimmed, locale: posixLocale),
              !hours.isNaN,
              hours >= Decimal(0) else {
            return nil
        }
        var scaled = hours * minutesPerHour
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard !rounded.isNaN,
              rounded >= Decimal(0),
              rounded <= maxSupportedMinutesDecimal else {
            return nil
        }
        return NSDecimalNumber(decimal: rounded).intValue
    }

    static func formatHoursInput(minutes: Int) -> String {
        let sign = minutes < 0 ? "-" : ""
        let absMinutes = abs(minutes)
        var value = Decimal(absMinutes) / minutesPerHour
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)

        var hundredthsDecimal = rounded * bpsScale
        var hundredthsRounded = Decimal()
        NSDecimalRound(&hundredthsRounded, &hundredthsDecimal, 0, .plain)
        let hundredths = NSDecimalNumber(decimal: hundredthsRounded).intValue
        let whole = hundredths / 100
        let frac = hundredths % 100
        if frac == 0 {
            return "\(sign)\(whole)"
        }
        if frac % 10 == 0 {
            return "\(sign)\(whole).\(frac / 10)"
        }
        return String(format: "%@%d.%02d", sign, whole, frac)
    }

    static func formatDurationDisplay(minutes: Int) -> String {
        let safeMinutes = max(0, minutes)
        if safeMinutes == 0 {
            return "0 小时"
        }
        let hours = safeMinutes / 60
        let remainder = safeMinutes % 60
        if remainder == 0 {
            return "\(hours) 小时"
        }
        if remainder == 30 {
            return "\(hours).5 小时"
        }
        if hours == 0 {
            return "\(remainder) 分钟"
        }
        return "\(hours) 小时 \(remainder) 分"
    }

    static func overtimeLabel(for bps: Int) -> String {
        switch bps {
        case 0: "无"
        case 100: "1.0x"
        case 150: "1.5x"
        case 200: "2.0x"
        case 300: "3.0x"
        default: "\(bps)%"
        }
    }

    static func computePreviewEarnedMinor(
        profile: WorkProfile,
        regularMinutes: Int,
        overtimeMinutes: Int,
        overtimeMultiplierBps: Int
    ) -> Int64? {
        switch profile.payMode {
        case .hourly:
            guard let rate = profile.hourlyRateMinor, rate > 0 else { return nil }
            let regularNumerator = Decimal(rate) * Decimal(regularMinutes) * bpsScale
            let overtimeNumerator = overtimeMultiplierBps > 0
                ? Decimal(rate) * Decimal(overtimeMinutes) * Decimal(overtimeMultiplierBps)
                : Decimal(0)
            return roundedMinorUnits((regularNumerator + overtimeNumerator) / hourlyBpsDivisor)

        case .monthly:
            guard overtimeMinutes > 0, overtimeMultiplierBps > 0 else { return 0 }
            guard let monthlySalary = profile.monthlySalaryMinor,
                  monthlySalary > 0,
                  profile.standardMonthlyMinutes > 0 else {
                return nil
            }
            let numerator = Decimal(monthlySalary) * Decimal(overtimeMinutes) * Decimal(overtimeMultiplierBps)
            let denominator = Decimal(profile.standardMonthlyMinutes) * bpsScale
            return roundedMinorUnits(numerator / denominator)
        }
    }

    @MainActor
    static func errorMessage(for error: Error) -> String {
        if let workError = error as? WorkLogRepositoryError {
            switch workError {
            case .ledgerNotFound: return "未找到指定账本"
            case .nonPersonalLedgerNotAllowed: return "工时台账仅支持绑定个人账本"
            case .profileNotFound: return "未找到该工作项目，可能已被删除"
            case .workLogNotFound: return "未找到该条工时记录，可能已被删除"
            case .accountNotFound: return "所选账户不存在"
            case .archivedAccountNotAllowed: return "已归档账户不可用于结薪"
            case .receivableAccountNotAllowed: return "系统待报销账户不可用于结薪"
            case .crossLedgerReference: return "不能跨账本引用账户"
            case .currencyMismatch(let expected, let actual): return "账户币种（\(actual)）与项目币种（\(expected)）不一致"
            case .invalidName: return "请输入工作项目名称"
            case .invalidCurrencyCode: return "货币代码无效"
            case .invalidAmount: return "金额必须大于 0"
            case .invalidDuration: return "工时数值无效"
            case .invalidOvertimeMultiplier: return "加班倍率无效"
            case .invalidWorkDate: return "打卡日期格式无效"
            case .invalidYearMonth: return "月份参数无效"
            case .cannotChangePayModeWithLogs: return "该项目已有打卡记录，不可修改计薪模式"
            case .cannotChangeCurrencyWithLogs: return "该项目已有打卡记录，不可修改币种"
            case .workLogAlreadySettled: return "该工时已结薪入账，请先在明细页删除对应结薪收入后再修改"
            case .settlementRequiresHourlyProfile: return "仅小时工项目支持一键结薪入账"
            case .emptySettlementLogs: return "请至少选择一条未结工时记录"
            case .duplicateSettlementLog: return "结算列表中包含重复记录"
            case .invalidSettlementLog: return "所选工时记录不符合结薪条件"
            case .amountOverflow: return "金额超出支持范围"
            }
        }
        return friendlyAppError(error)
    }

    private static func roundedMinorUnits(_ value: Decimal) -> Int64? {
        var source = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &source, 0, .plain)
        guard !rounded.isNaN,
              rounded >= Decimal(Int64.min),
              rounded <= Decimal(Int64.max) else {
            return nil
        }
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    private static func parseWorkDateParts(_ value: String) -> (year: Int, month: Int, day: Int)? {
        let bytes = Array(value.utf8)
        guard bytes.count == 10,
              bytes[4] == UInt8(ascii: "-"),
              bytes[7] == UInt8(ascii: "-") else {
            return nil
        }
        for index in [0, 1, 2, 3, 5, 6, 8, 9] where bytes[index] < UInt8(ascii: "0") || bytes[index] > UInt8(ascii: "9") {
            return nil
        }
        guard let year = Int(value.prefix(4)),
              let month = Int(value.dropFirst(5).prefix(2)),
              let day = Int(value.suffix(2)),
              (1...9999).contains(year),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        return (year, month, day)
    }
}
