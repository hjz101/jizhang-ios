import LedgerCore
import SwiftUI

struct SettingsTabView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeLedger: Ledger?
    @State private var pendingInboxCount: Int = 0
    @State private var unresolvedConflictCount: Int = 0
    @State private var showLedgerSwitcher = false
    @State private var showSalaryProfile = false
    @State private var showSalarySlip = false
    @State private var showWorkReminderSettings = false
    @State private var showSavingsTargetSheet = false

    private var backupStatusText: String {
        let coordinator = environment.externalBackupCoordinator
        if coordinator.isBookmarkStale {
            return "授权过期，需重新绑定"
        }
        if let days = coordinator.daysSinceLastBackup {
            if days >= ExternalBackupCoordinator.resignReminderThresholdDays {
                return "已超过 \(days) 天未备份"
            }
            return days == 0 ? "今日已备份" : "\(days) 天前已备份"
        }
        return "尚未备份"
    }

    private var workReminderStatusText: String {
        guard environment.workReminderEnabled else { return "未开启" }
        let timeText = String(format: "%02d:%02d", environment.workReminderHour, environment.workReminderMinute)
        let weekdays = environment.workReminderWeekdays
        if weekdays.isEmpty {
            return "未选星期"
        }
        if weekdays == Set(1...7) {
            return "每日 \(timeText)"
        }
        if weekdays == Set(2...6) {
            return "工作日 \(timeText)"
        }
        return "每周\(weekdays.count)天 \(timeText)"
    }

    private var appVersionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        @Bindable var env = environment

        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    LazyVStack(spacing: 16) {
                        ledgerCard

                        toolboxHubEntryCard

                        workspaceStudioEntryCard

                        appearanceAndThemeCard

                        companionAndCockpitCard($env)

                        privacyAndRemindersCard($env)

                        preferencesCard($env)

                        if activeLedger?.kind == .personal {
                            salaryCard
                        }

                        importAndRulesCard

                        automationCard

                        dataSecurityCard

                        aboutCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("我的")
            .sheet(isPresented: $showLedgerSwitcher) {
                LedgerSwitcherSheet()
            }
            .sheet(isPresented: $showSalaryProfile) {
                SalaryProfileSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    onSaved: nil
                )
            }
            .sheet(isPresented: $showSalarySlip) {
                SalarySlipConfirmationSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    currencyCode: activeLedger?.currencyCode ?? "CNY",
                    onMutated: nil
                )
            }
            .sheet(isPresented: $showWorkReminderSettings) {
                WorkReminderSettingsSheet()
            }
            .sheet(isPresented: $showSavingsTargetSheet) {
                SavingsTargetSheet(currencyCode: activeLedger?.currencyCode ?? "CNY") {
                    environment.notifyMutation()
                }
            }
            .onAppear {
                loadActiveLedger()
            }
            .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
                loadActiveLedger()
            }
        }
    }

    private var ledgerCard: some View {
        let tint: Color = activeLedger?.kind == .sharedReserved
            ? .pink
            : environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "账本与分类")

            VStack(spacing: 0) {
                Button {
                    showLedgerSwitcher = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: activeLedger?.icon ?? "book.closed.fill")
                            .font(.title3)
                            .foregroundStyle(tint)
                            .frame(width: 40, height: 40)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(tint.opacity(0.16))
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(activeLedger?.name ?? "个人账本")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(
                                activeLedger?.kind == .sharedReserved
                                    ? "情侣共享同步接口已就绪（本地占位）"
                                    : "个人账本 · \(activeLedger?.currencyCode ?? "CNY")"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Text("切换")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(environment.themeAccent.accentColor(for: colorScheme))
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 66).opacity(0.55)

                NavigationLink {
                    CategoryManagementView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "square.grid.2x2.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(environment.themeAccent.accentColor(for: colorScheme))
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(environment.themeAccent.accentColor(for: colorScheme).opacity(0.14))
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("分类管理")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("自定义一二级收支分类")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 60).opacity(0.55)

                NavigationLink {
                    SyncStatusView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(tint)
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(tint.opacity(0.14))
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("同步状态与冲突中心")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("本地 Outbox、冲突留档与契约自检")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if unresolvedConflictCount > 0 {
                            Text("\(unresolvedConflictCount)")
                                .font(.caption2.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.orange))
                        }

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 60).opacity(0.55)

                NavigationLink {
                    ExchangeRatesSettingsView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "globe")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.indigo)
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.indigo.opacity(0.14))
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("多币种离线汇率表")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("配置美元/港币/日元等离线折算汇率")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private var toolboxHubEntryCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let enabledCount = environment.workspaceConfig.enabledToolboxCardIDs.count
        return NavigationLink {
            ToolboxBentoHubView()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(accent.gradient))

                VStack(alignment: .leading, spacing: 3) {
                    Text("百宝箱 · 按需模块大卡中心")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.primary)
                    Text(
                        enabledCount == 0
                            ? "极简纯净模式 · 14 个扩展大卡待你按需挑选"
                            : "已启用 \(enabledCount) / \(ToolboxCardID.allCases.count) 张扩展大卡 · 随时自由开关"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .liquidGlassTintedCard(tint: accent, padding: 16, cornerRadius: 26)
        }
        .buttonStyle(.plain)
    }

    private var workspaceStudioEntryCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return NavigationLink {
            WorkspaceStudioView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.3.group.fill")
                    .font(.title3)
                    .foregroundStyle(accent)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(accent.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("工作台编排 · 极简 / 全能模式")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("当前：\(environment.workspaceConfig.preset.displayName) · 自由开关首页与洞察模块")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .liquidGlassTintedCard(tint: accent, padding: 14, cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }

    private var appearanceAndThemeCard: some View {
        let currentAccent = environment.themeAccent
        let activeColor = currentAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "外观与主题")

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("外观模式")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(AppAppearanceMode.allCases) { mode in
                                let isSelected = environment.appearanceMode == mode
                                Button {
                                    withAnimation(.snappy(duration: 0.22)) {
                                        environment.appearanceMode = mode
                                    }
                                } label: {
                                    Text(mode.displayName)
                                        .font(.caption.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? .white : .primary)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 34)
                                        .background(
                                            Capsule()
                                                .fill(isSelected ? activeColor.opacity(0.92) : .clear)
                                        )
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .glassEffect(
                                    isSelected ? .regular.tint(activeColor).interactive() : .regular.interactive(),
                                    in: .capsule
                                )
                            }
                        }
                    }
                }

                Divider()
                    .opacity(0.55)

                VStack(alignment: .leading, spacing: 8) {
                    Text("主题配色")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(AppThemeAccent.allCases) { accent in
                            let isSelected = currentAccent == accent
                            let accentColor = accent.accentColor(for: colorScheme)

                            Button {
                                withAnimation(.snappy(duration: 0.24)) {
                                    environment.themeAccent = accent
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(
                                            LinearGradient(
                                                colors: [accent.swatchColor, accentColor],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        .frame(width: 24, height: 24)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(Color.white.opacity(0.55), lineWidth: 1)
                                        )

                                    Text(accent.displayName)
                                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)

                                    Spacer(minLength: 0)

                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.subheadline)
                                            .foregroundStyle(accentColor)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(
                                            isSelected
                                                ? accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                                                : Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.035)
                                        )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(isSelected ? accentColor.opacity(0.65) : Color.primary.opacity(0.06), lineWidth: isSelected ? 1.2 : 0.75)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)
        }
    }

    private func companionAndCockpitCard(_ env: Bindable<AppEnvironment>) -> some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let currencyCode = activeLedger?.currencyCode ?? "CNY"

        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "消费搭子与驾驶舱")

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("AI 消费搭子人设（默认纯离线运行）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        ForEach(CompanionPersona.allCases) { persona in
                            let isSelected = environment.companionPersona == persona
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    environment.companionPersona = persona
                                }
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: persona.systemImage)
                                        .font(.subheadline)
                                    Text(persona.displayName)
                                        .font(.caption.weight(isSelected ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(isSelected ? .white : .primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(
                                            isSelected
                                                ? accent.opacity(0.92)
                                                : Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.04)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text(environment.companionPersona.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Divider().opacity(0.55)

                Button {
                    showSavingsTargetSheet = true
                } label: {
                    HStack {
                        Label("月度固定储蓄目标", systemImage: "shield.lefthalf.filled")
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(
                            environment.monthlySavingsTargetMinor > 0
                                ? Money.format(environment.monthlySavingsTargetMinor, currencyCode: currencyCode)
                                : "未设置"
                        )
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(environment.monthlySavingsTargetMinor > 0 ? accent : .secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().opacity(0.55)

                Toggle(isOn: env.displayInLifeHours) {
                    Label("以工时成本（⏱）显示支出", systemImage: "clock.arrow.circlepath")
                        .font(.subheadline)
                }
                .tint(accent)

                Divider().opacity(0.55)

                Toggle(isOn: env.reflectionReminderEnabled) {
                    Label("7 天消费回访本地提醒", systemImage: "bell.badge")
                        .font(.subheadline)
                }
                .tint(accent)
                .onChange(of: environment.reflectionReminderEnabled) { _, newValue in
                    Task {
                        if newValue {
                            _ = await WorkNotificationScheduler.shared.requestAuthorization()
                        }
                        await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: environment)
                    }
                }

                Divider().opacity(0.55)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("大额自动入队回访阈值")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("≥ \(Money.format(environment.reflectionThresholdMinor, currencyCode: currencyCode))")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(accent)
                    }
                    HStack(spacing: 8) {
                        ForEach([Int64(10_000), 30_000, 50_000, 100_000], id: \.self) { threshold in
                            let isSelected = environment.reflectionThresholdMinor == threshold
                            Button {
                                withAnimation(.snappy(duration: 0.18)) {
                                    environment.reflectionThresholdMinor = threshold
                                }
                            } label: {
                                Text("¥\(threshold / 100)")
                                    .font(.caption.weight(isSelected ? .semibold : .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? .white : .primary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 30)
                                    .background(
                                        Capsule()
                                            .fill(
                                                isSelected
                                                    ? accent.opacity(0.92)
                                                    : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05)
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)
        }
    }

    private func privacyAndRemindersCard(_ env: Bindable<AppEnvironment>) -> some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "隐私安全与账单提醒")

            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: env.isBiometricLockEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Face ID / 密码应用锁", systemImage: "lock.shield.fill")
                            .font(.subheadline)
                        Text("切入后台自动模糊并上锁，重新打开需验证身份")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(accent)

                Divider().opacity(0.55)

                Toggle(isOn: env.isPrivacyMaskEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("金额隐私打码（¥****）", systemImage: "eye.slash.fill")
                            .font(.subheadline)
                        Text("也可在明细/资产页右上角眼睛图标随时切换")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(accent)

                Divider().opacity(0.55)

                Toggle(isOn: env.clipboardDetectionEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("剪贴板账单智能感知", systemImage: "doc.on.clipboard.fill")
                            .font(.subheadline)
                        Text("复制银行短信或消费文本切回 App 时，顶部轻弹一键入账横幅")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(accent)

                Divider().opacity(0.55)

                Toggle(isOn: env.billReminderEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("固定账单与信用卡还款提醒", systemImage: "calendar.badge.clock")
                            .font(.subheadline)
                        Text("到期前于 09:30 发送本地提醒，防忘记续费或逾期")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(accent)
                .onChange(of: environment.billReminderEnabled) { _, newValue in
                    Task {
                        if newValue {
                            _ = await WorkNotificationScheduler.shared.requestAuthorization()
                        }
                        await WorkNotificationScheduler.shared.rescheduleBillReminders(environment: environment)
                    }
                }

                if environment.billReminderEnabled {
                    Stepper(
                        value: env.billReminderDaysBefore,
                        in: 1...7
                    ) {
                        HStack {
                            Text("提前提醒天数")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("提前 \(environment.billReminderDaysBefore) 天")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(accent)
                        }
                    }
                    .onChange(of: environment.billReminderDaysBefore) { _, _ in
                        Task {
                            await WorkNotificationScheduler.shared.rescheduleBillReminders(environment: environment)
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)
        }
    }

    private func preferencesCard(_ env: Bindable<AppEnvironment>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "偏好设置")

            Toggle(isOn: env.launchToQuickEntry) {
                Label("启动时直达记账键盘", systemImage: "keyboard.fill")
                    .font(.subheadline)
            }
            .tint(environment.themeAccent.accentColor(for: colorScheme))
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private var salaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "薪资管理（私密本地）")

            VStack(spacing: 0) {
                settingsButtonRow(title: "薪资模板配置", systemImage: "slider.horizontal.3") {
                    showSalaryProfile = true
                }
                Divider().padding(.leading, 46).opacity(0.55)
                settingsButtonRow(title: "工资条记录与核对", systemImage: "banknote.fill") {
                    showSalarySlip = true
                }
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private var importAndRulesCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "账单导入与规则")

            VStack(spacing: 0) {
                NavigationLink {
                    BillImportCenterView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "tray.and.arrow.down.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accent)
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(accent.opacity(0.14))
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("账单导入中心")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("导入微信、支付宝、建行及通用表格账单")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 60).opacity(0.55)

                NavigationLink {
                    MerchantRulesView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "wand.and.stars")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.indigo)
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.indigo.opacity(0.14))
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("商户归类规则")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("管理精确、正则与关键词自动分类规则")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private var automationCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "自动化与智能解析")

            VStack(spacing: 0) {
                NavigationLink {
                    PendingInboxView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "tray.full.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.orange.opacity(0.14))
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("待确认收件箱")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("核对 Apple Pay、短信与截图识别草稿")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if pendingInboxCount > 0 {
                            Text("\(pendingInboxCount)")
                                .font(.caption2.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.orange))
                        }

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 60).opacity(0.55)

                NavigationLink {
                    AutomationSetupView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accent)
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(accent.opacity(0.14))
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("自动化与智能解析")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("快捷指令指引、本地测试台、端侧 AI 与 BYOK")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 60).opacity(0.55)

                Button {
                    showWorkReminderSettings = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "bell.badge.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.teal)
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.teal.opacity(0.14))
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("工时打卡提醒")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("本地防打扰调度，当日打卡后自动跳过")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Text(workReminderStatusText)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(environment.workReminderEnabled ? accent : .secondary)

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private var dataSecurityCard: some View {
        let coordinator = environment.externalBackupCoordinator
        let statusColor: Color = coordinator.isBookmarkStale
            ? .red
            : (coordinator.needsResignBackupReminder ? .orange : .secondary)

        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "数据安全")

            NavigationLink {
                BackupCenterView()
            } label: {
                HStack(spacing: 10) {
                    Label("备份与导出中心", systemImage: "externaldrive.fill.badge.checkmark")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(backupStatusText)
                        .font(.caption)
                        .foregroundStyle(statusColor)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .cardContainerStyle(padding: 14, cornerRadius: 22)
            }
            .buttonStyle(.plain)
        }
    }

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "关于")

            VStack(spacing: 0) {
                HStack {
                    Text("版本")
                        .font(.subheadline)
                    Spacer()
                    Text(appVersionText)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 46)

                Divider().padding(.leading, 14).opacity(0.55)

                HStack {
                    Text("数据模式")
                        .font(.subheadline)
                    Spacer()
                    Text("本地离线优先 · 零网络依赖")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 46)
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private func settingsButtonRow(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func loadActiveLedger() {
        if let ledgers = try? environment.ledgerRepository.listLedgers() {
            activeLedger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
        }
        if let ledgerID = activeLedger?.id {
            pendingInboxCount = (try? environment.pendingInboxRepository.pendingCount(ledgerID: ledgerID)) ?? 0
            unresolvedConflictCount = (try? environment.syncEngine.listConflicts(ledgerID: ledgerID, includeResolved: false).count) ?? 0
        } else {
            pendingInboxCount = 0
            unresolvedConflictCount = 0
        }
    }
}
