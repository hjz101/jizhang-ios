import LedgerCore
import SwiftUI
import UIKit
import UserNotifications

struct WorkReminderSettingsSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var authStatus: UNAuthorizationStatus = .notDetermined
    @State private var isUpdatingToggle = false
    @State private var activeProfileCount: Int = 0
    @State private var completedDateStrings: Set<String> = []
    @State private var errorMessage: String?

    private static let workdaySet: Set<Int> = [2, 3, 4, 5, 6]
    private static let everydaySet: Set<Int> = [1, 2, 3, 4, 5, 6, 7]
    private static let orderedWeekdays: [(id: Int, shortLabel: String)] = [
        (1, "周日"),
        (2, "周一"),
        (3, "周二"),
        (4, "周三"),
        (5, "周四"),
        (6, "周五"),
        (7, "周六")
    ]

    private var reminderTimeBinding: Binding<Date> {
        Binding(
            get: {
                let gregorian = WorkHoursFormat.gregorianCalendar
                var comps = gregorian.dateComponents([.year, .month, .day], from: Date())
                comps.hour = environment.workReminderHour
                comps.minute = environment.workReminderMinute
                return gregorian.date(from: comps) ?? Date()
            },
            set: { newDate in
                let comps = WorkHoursFormat.gregorianCalendar.dateComponents([.hour, .minute], from: newDate)
                environment.workReminderHour = comps.hour ?? 21
                environment.workReminderMinute = comps.minute ?? 0
                triggerReschedule()
            }
        )
    }

    private var isNotificationAuthorized: Bool {
        Self.isAuthorized(authStatus)
    }

    private static func isAuthorized(_ status: UNAuthorizationStatus) -> Bool {
        status == .authorized || status == .provisional || status == .ephemeral
    }

    private var upcomingSchedules: [(dateString: String, components: DateComponents)] {
        guard environment.workReminderEnabled,
              activeProfileCount > 0,
              isNotificationAuthorized else {
            return []
        }
        return WorkNotificationScheduler.computeScheduleDates(
            now: Date(),
            hour: environment.workReminderHour,
            minute: environment.workReminderMinute,
            weekdays: environment.workReminderWeekdays,
            completedDateStrings: completedDateStrings,
            horizonDays: 7,
            calendar: WorkHoursFormat.gregorianCalendar
        )
    }

    private var todaySkippedAsCompleted: Bool {
        completedDateStrings.contains(WorkHoursFormat.todayWorkDate())
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    VStack(spacing: 14) {
                        if authStatus == .denied {
                            deniedBanner
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                        }

                        mainToggleCard
                        scheduleConfigCard
                        previewCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("打卡提醒设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await refreshState()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task {
                        await refreshState()
                        await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: environment)
                    }
                }
            }
        }
    }

    private var deniedBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "bell.slash.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("系统通知权限已关闭")
                        .font(.subheadline.weight(.semibold))
                    Text("请在系统设置中允许「记账」发送通知，以接收防打扰打卡提醒。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            Button {
                if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                    openURL(settingsURL)
                }
            } label: {
                Label("前往系统设置", systemImage: "arrow.up.right.square")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.orange))
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(.orange).interactive(), in: .capsule)
        }
        .liquidGlassTintedCard(tint: .orange, padding: 14, cornerRadius: 22)
    }

    private var mainToggleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "智能防打扰提醒")

            VStack(alignment: .leading, spacing: 10) {
                Toggle(
                    isOn: Binding(
                        get: { environment.workReminderEnabled },
                        set: { newValue in
                            handleToggle(newValue)
                        }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("每日工时打卡提醒")
                            .font(.subheadline.weight(.semibold))
                        Text("仅在本地滚动调度未来 7 天单日通知；当天全部项目打卡或休息后自动撤销提醒。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(isUpdatingToggle)

                HStack {
                    Text("通知权限状态")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(authStatusLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(authStatusColor)
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private var scheduleConfigCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let weekdays = environment.workReminderWeekdays

        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "提醒时间与星期")

            VStack(alignment: .leading, spacing: 14) {
                DatePicker(
                    "提醒时间",
                    selection: reminderTimeBinding,
                    displayedComponents: .hourAndMinute
                )
                .environment(\.calendar, WorkHoursFormat.gregorianCalendar)

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("提醒星期")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        GlassEffectContainer(spacing: 6) {
                            HStack(spacing: 6) {
                                presetChip(title: "工作日", isSelected: weekdays == Self.workdaySet, accent: accent) {
                                    environment.workReminderWeekdays = Self.workdaySet
                                    triggerReschedule()
                                }
                                presetChip(title: "每天", isSelected: weekdays == Self.everydaySet, accent: accent) {
                                    environment.workReminderWeekdays = Self.everydaySet
                                    triggerReschedule()
                                }
                            }
                        }
                    }

                    GlassEffectContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            ForEach(Self.orderedWeekdays, id: \.id) { day in
                                let isSelected = weekdays.contains(day.id)
                                Button {
                                    var updated = environment.workReminderWeekdays
                                    if updated.contains(day.id) {
                                        updated.remove(day.id)
                                    } else {
                                        updated.insert(day.id)
                                    }
                                    environment.workReminderWeekdays = updated
                                    triggerReschedule()
                                } label: {
                                    Text(day.shortLabel)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(isSelected ? .white : .primary)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 36)
                                        .background(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(isSelected ? accent : Color.clear)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .glassEffect(
                                    isSelected ? .regular.tint(accent).interactive() : .regular.interactive(),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                                .accessibilityLabel("\(day.shortLabel)\(isSelected ? "，已开启" : "，已关闭")")
                            }
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private var previewCard: some View {
        let timeText = String(format: "%02d:%02d", environment.workReminderHour, environment.workReminderMinute)

        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(
                title: "未来 7 天提醒预览",
                trailing: upcomingSchedules.isEmpty ? nil : "\(upcomingSchedules.count) 次",
                trailingMonospaced: true
            )

            VStack(alignment: .leading, spacing: 10) {
                if !environment.workReminderEnabled {
                    emptyPreviewRow(icon: "bell", text: "开启提醒后，将在此预览未来 7 天待触发日期。")
                } else if authStatus == .denied {
                    emptyPreviewRow(icon: "bell.slash", text: "系统通知权限未开启，当前不会调度提醒。")
                } else if !isNotificationAuthorized {
                    emptyPreviewRow(icon: "bell.badge.slash", text: "通知尚未授权，授权后才会调度未来 7 天提醒。")
                } else if activeProfileCount == 0 {
                    emptyPreviewRow(icon: "briefcase", text: "个人账本暂无活跃工作项目，新增项目后才会调度提醒。")
                } else if environment.workReminderWeekdays.isEmpty {
                    emptyPreviewRow(icon: "calendar.badge.exclamationmark", text: "请至少选择一个提醒星期。")
                } else if upcomingSchedules.isEmpty {
                    emptyPreviewRow(icon: "checkmark.circle", text: "未来 7 天内暂无待发送提醒。")
                } else {
                    if todaySkippedAsCompleted {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                            Text("今日所有活跃项目已打卡，已自动跳过今天提醒。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    ForEach(upcomingSchedules, id: \.dateString) { item in
                        HStack {
                            Image(systemName: "bell.fill")
                                .font(.caption)
                                .foregroundStyle(environment.themeAccent.accentColor(for: colorScheme))
                            Text(WorkHoursFormat.formatMonthDayWeekday(workDate: item.dateString))
                                .font(.subheadline)
                            Spacer()
                            Text(timeText)
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        if item.dateString != upcomingSchedules.last?.dateString {
                            Divider()
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private func presetChip(title: String, isSelected: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(isSelected ? .white : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(isSelected ? accent : Color.clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(
            isSelected ? .regular.tint(accent).interactive() : .regular.interactive(),
            in: .capsule
        )
    }

    private func emptyPreviewRow(icon: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private var authStatusLabel: String {
        switch authStatus {
        case .authorized: "已允许"
        case .provisional: "临时允许"
        case .ephemeral: "临时"
        case .denied: "已拒绝"
        case .notDetermined: "未授权"
        @unknown default: "未知"
        }
    }

    private var authStatusColor: Color {
        switch authStatus {
        case .authorized, .provisional, .ephemeral:
            environment.themeAccent.incomeColor(for: colorScheme)
        case .denied:
            .orange
        case .notDetermined:
            .secondary
        @unknown default:
            .secondary
        }
    }

    private func handleToggle(_ newValue: Bool) {
        guard !isUpdatingToggle else { return }
        if !newValue {
            environment.workReminderEnabled = false
            triggerReschedule()
            return
        }

        isUpdatingToggle = true
        Task {
            defer { isUpdatingToggle = false }
            let status = await WorkNotificationScheduler.shared.requestAuthorization()
            authStatus = status
            environment.workReminderEnabled = Self.isAuthorized(status)
            loadPreviewData()
            await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: environment)
        }
    }

    private func triggerReschedule() {
        loadPreviewData()
        let env = environment
        Task {
            await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: env)
        }
    }

    private func refreshState() async {
        authStatus = await WorkNotificationScheduler.shared.authorizationStatus()
        loadPreviewData()
    }

    private func loadPreviewData() {
        guard !environment.isDatabaseUnavailable else {
            activeProfileCount = 0
            completedDateStrings = []
            return
        }
        do {
            guard let personalLedgerID = try environment.workLogRepository.resolvePersonalWorkLedgerID(
                preferredLedgerID: environment.activeLedgerID
            ) else {
                activeProfileCount = 0
                completedDateStrings = []
                return
            }
            let activeProfiles = try environment.workLogRepository.listProfiles(
                ledgerID: personalLedgerID,
                includeInactive: false
            )
            activeProfileCount = activeProfiles.count
            let candidateDates = WorkHoursFormat.nextSevenDateStrings(from: Date())
            completedDateStrings = try environment.workLogRepository.loggedDateSet(
                ledgerID: personalLedgerID,
                dates: candidateDates
            )
            errorMessage = nil
        } catch {
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }
}
