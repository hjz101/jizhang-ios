import LedgerCore
import SwiftUI

struct WorkLogCheckInSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let profiles: [WorkProfile]
    let initialProfileID: UUID?
    let initialWorkDate: String
    let existingLog: WorkLog?
    let onSaved: ((WorkLog) -> Void)?
    let onDeleted: (() -> Void)?

    @State private var selectedProfileID: UUID
    @State private var selectedDate: Date
    @State private var isRestDay: Bool
    @State private var regularHoursText: String
    @State private var overtimeHoursText: String
    @State private var overtimeMultiplierBps: Int
    @State private var note: String
    @State private var currentExistingLog: WorkLog?
    @State private var lastLoadedLookupKey: String?

    @State private var showDeleteAlert = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(
        ledgerID: UUID,
        profiles: [WorkProfile],
        initialProfileID: UUID? = nil,
        initialWorkDate: String,
        existingLog: WorkLog? = nil,
        onSaved: ((WorkLog) -> Void)? = nil,
        onDeleted: (() -> Void)? = nil
    ) {
        self.ledgerID = ledgerID
        self.profiles = profiles
        self.initialProfileID = initialProfileID
        self.initialWorkDate = initialWorkDate
        self.existingLog = existingLog
        self.onSaved = onSaved
        self.onDeleted = onDeleted

        let resolvedProfile = profiles.first(where: { $0.id == existingLog?.profileID })
            ?? profiles.first(where: { $0.id == initialProfileID })
            ?? profiles.first
        let resolvedProfileID = resolvedProfile?.id ?? existingLog?.profileID ?? UUID()
        let resolvedDateString = existingLog?.workDate ?? initialWorkDate
        let resolvedDate = WorkHoursFormat.date(fromWorkDate: resolvedDateString) ?? Date()

        _selectedProfileID = State(initialValue: resolvedProfileID)
        _selectedDate = State(initialValue: resolvedDate)
        _currentExistingLog = State(initialValue: existingLog)

        if let existingLog {
            _isRestDay = State(initialValue: existingLog.isRestDay)
            _regularHoursText = State(initialValue: WorkHoursFormat.formatHoursInput(minutes: existingLog.regularMinutes))
            _overtimeHoursText = State(initialValue: WorkHoursFormat.formatHoursInput(minutes: existingLog.overtimeMinutes))
            _overtimeMultiplierBps = State(initialValue: existingLog.overtimeMultiplierBps)
            _note = State(initialValue: existingLog.note ?? "")
            _lastLoadedLookupKey = State(initialValue: "\(resolvedProfileID.uuidString)|\(resolvedDateString)")
        } else {
            let defaultMinutes = resolvedProfile?.defaultRegularMinutes ?? 480
            let defaultMultiplier = resolvedProfile?.defaultOvertimeMultiplierBps ?? 0
            _isRestDay = State(initialValue: false)
            _regularHoursText = State(initialValue: WorkHoursFormat.formatHoursInput(minutes: defaultMinutes))
            _overtimeHoursText = State(initialValue: "0")
            _overtimeMultiplierBps = State(initialValue: defaultMultiplier)
            _note = State(initialValue: "")
            _lastLoadedLookupKey = State(initialValue: nil)
        }
    }

    private var selectedProfile: WorkProfile? {
        profiles.first(where: { $0.id == selectedProfileID }) ?? profiles.first
    }

    private var workDateString: String {
        WorkHoursFormat.dateString(from: selectedDate)
    }

    private var isSettled: Bool {
        currentExistingLog?.settledTransactionID != nil
    }

    private var parsedRegularMinutes: Int? {
        if isRestDay { return 0 }
        return WorkHoursFormat.parseHoursToMinutes(regularHoursText)
    }

    private var parsedOvertimeMinutes: Int? {
        if isRestDay { return 0 }
        let trimmed = overtimeHoursText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        return WorkHoursFormat.parseHoursToMinutes(trimmed)
    }

    private var previewEarnedMinor: Int64? {
        guard let profile = selectedProfile else { return nil }
        if isRestDay { return 0 }
        guard let regular = parsedRegularMinutes,
              let overtime = parsedOvertimeMinutes,
              regular >= 0, overtime >= 0,
              regular + overtime <= 1_440 else {
            return nil
        }
        return WorkHoursFormat.computePreviewEarnedMinor(
            profile: profile,
            regularMinutes: regular,
            overtimeMinutes: overtime,
            overtimeMultiplierBps: overtimeMultiplierBps
        )
    }

    private var showProfileSelector: Bool {
        existingLog == nil && profiles.count > 1
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    VStack(spacing: 14) {
                        if isSettled {
                            settledBanner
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

                        dateAndProfileCard
                        quickPresetStrip
                        durationAndMultiplierCard
                        previewCard
                        noteCard

                        if currentExistingLog != nil && !isSettled {
                            Button(role: .destructive) {
                                showDeleteAlert = true
                            } label: {
                                Label("删除此条工时记录", systemImage: "trash")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.red)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 46)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.tint(.red.opacity(0.18)).interactive(), in: .capsule)
                            .disabled(isSaving)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle(currentExistingLog == nil ? "每日工时打卡" : "编辑工时记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(isSaving || isSettled || selectedProfile == nil || environment.isDatabaseUnavailable)
                }
            }
            .alert("确认删除工时记录", isPresented: $showDeleteAlert) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    deleteLog()
                }
            } message: {
                Text("将删除 \(workDateString) 的工时记录，并同步刷新本地打卡提醒。")
            }
            .task {
                syncExistingLogIfNeeded()
            }
            .onChange(of: selectedProfileID) { _, _ in
                syncExistingLogIfNeeded()
            }
            .onChange(of: selectedDate) { _, _ in
                syncExistingLogIfNeeded()
            }
        }
    }

    private var settledBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .foregroundStyle(.orange)
            Text("该工时已结薪入账，如需修改请先在明细页删除对应结薪收入")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .liquidGlassTintedCard(tint: .orange, padding: 12, cornerRadius: 18)
    }

    private var dateAndProfileCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(
                title: "项目与日期",
                trailing: workDateString,
                trailingMonospaced: true
            )

            VStack(alignment: .leading, spacing: 12) {
                if showProfileSelector {
                    ScrollView(.horizontal, showsIndicators: false) {
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                ForEach(profiles) { profile in
                                    let isSelected = profile.id == selectedProfileID
                                    Button {
                                        selectedProfileID = profile.id
                                    } label: {
                                        HStack(spacing: 5) {
                                            Text(profile.name)
                                                .font(.subheadline.weight(.semibold))
                                            Text(profile.payMode == .monthly ? "月薪" : "小时工")
                                                .font(.caption2)
                                                .opacity(0.85)
                                        }
                                        .foregroundStyle(isSelected ? .white : .primary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(Capsule().fill(isSelected ? accent : Color.clear))
                                    }
                                    .buttonStyle(.plain)
                                    .glassEffect(
                                        isSelected ? .regular.tint(accent).interactive() : .regular.interactive(),
                                        in: .capsule
                                    )
                                    .disabled(isSaving)
                                }
                            }
                        }
                    }
                } else if let profile = selectedProfile {
                    HStack {
                        Text("工作项目")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(profile.name)
                            .font(.subheadline.weight(.semibold))
                        Text(profile.payMode == .monthly ? "月薪制" : "小时工制")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(accent.opacity(colorScheme == .dark ? 0.22 : 0.12)))
                    }
                }

                HStack {
                    DatePicker(
                        "打卡日期",
                        selection: $selectedDate,
                        displayedComponents: .date
                    )
                    .environment(\.calendar, WorkHoursFormat.gregorianCalendar)
                    .disabled(isSettled || isSaving || existingLog != nil)
                }

                if currentExistingLog != nil && existingLog == nil && !isSettled {
                    Text("该日期已有记录，保存将更新当天工时。")
                        .font(.caption2)
                        .foregroundStyle(accent)
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private var quickPresetStrip: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let defaultMinutes = selectedProfile?.defaultRegularMinutes ?? 480

        return GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    isRestDay = false
                    regularHoursText = WorkHoursFormat.formatHoursInput(minutes: defaultMinutes)
                    overtimeHoursText = "0"
                    overtimeMultiplierBps = selectedProfile?.defaultOvertimeMultiplierBps ?? 0
                    errorMessage = nil
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.badge.checkmark")
                        Text("默认工时")
                            .font(.subheadline.weight(.semibold))
                        Text(WorkHoursFormat.formatDurationDisplay(minutes: defaultMinutes))
                            .font(.caption2)
                            .opacity(0.85)
                    }
                    .foregroundStyle(!isRestDay ? .white : .primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(Capsule().fill(!isRestDay ? accent : Color.clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(
                    !isRestDay ? .regular.tint(accent).interactive() : .regular.interactive(),
                    in: .capsule
                )
                .disabled(isSettled || isSaving)

                Button {
                    isRestDay = true
                    regularHoursText = "0"
                    overtimeHoursText = "0"
                    errorMessage = nil
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "moon.zzz.fill")
                        Text("今天休息")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(isRestDay ? .white : .primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(Capsule().fill(isRestDay ? Color.teal : Color.clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(
                    isRestDay ? .regular.tint(.teal).interactive() : .regular.interactive(),
                    in: .capsule
                )
                .disabled(isSettled || isSaving)
            }
        }
    }

    private var durationAndMultiplierCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let projectDefaultBps = selectedProfile?.defaultOvertimeMultiplierBps ?? 0

        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "工时与加班倍率")

            VStack(alignment: .leading, spacing: 14) {
                if isRestDay {
                    HStack(spacing: 8) {
                        Image(systemName: "cup.and.saucer.fill")
                            .foregroundStyle(.teal)
                        Text("已标记为休息日，记 0 小时并自动撤销当日提醒。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 6)
                } else {
                    hoursField(title: "正常工时（小时）", placeholder: "8", text: $regularHoursText)
                    hoursField(title: "加班工时（小时）", placeholder: "0", text: $overtimeHoursText)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("加班倍率")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if overtimeMultiplierBps != projectDefaultBps {
                                Text("已单日微调（项目默认：\(WorkHoursFormat.overtimeLabel(for: projectDefaultBps))）")
                                    .font(.caption2)
                                    .foregroundStyle(accent)
                            } else {
                                Text("沿用项目默认")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        GlassEffectContainer(spacing: 6) {
                            HStack(spacing: 6) {
                                ForEach(OvertimeMultiplierOption.allCases) { option in
                                    let isSelected = overtimeMultiplierBps == option.bps
                                    Button {
                                        overtimeMultiplierBps = option.bps
                                    } label: {
                                        Text(WorkHoursFormat.overtimeLabel(for: option.bps))
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(isSelected ? .white : .primary)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 34)
                                            .background(Capsule().fill(isSelected ? accent : Color.clear))
                                            .contentShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .glassEffect(
                                        isSelected ? .regular.tint(accent).interactive() : .regular.interactive(),
                                        in: .capsule
                                    )
                                    .disabled(isSettled || isSaving)
                                }
                            }
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private var previewCard: some View {
        let profile = selectedProfile
        let currency = profile?.currencyCode ?? "CNY"
        let isMonthly = profile?.payMode == .monthly
        let title = isRestDay
            ? "当日记录"
            : (isMonthly ? "预估当日加班费" : "预估当日应得")
        let tint = isRestDay ? Color.teal : environment.themeAccent.incomeColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let previewEarnedMinor {
                    Text(Money.format(previewEarnedMinor, currencyCode: currency))
                        .font(.title2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                } else {
                    Text("—")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }

            if !isRestDay,
               let overtime = parsedOvertimeMinutes,
               overtime > 0,
               overtimeMultiplierBps == 0 {
                Text(
                    isMonthly
                        ? "当前倍率为「无」，不计额外加班费；加班 \(WorkHoursFormat.formatDurationDisplay(minutes: overtime)) 将计入本月实际时薪分母。"
                        : "当前倍率为「无」，加班 \(WorkHoursFormat.formatDurationDisplay(minutes: overtime)) 计 0 元。"
                )
                .font(.caption2)
                .foregroundStyle(.orange)
            }

            Text("仅记录在本地私有工时台账，不会直接变动银行卡或钱包余额。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .liquidGlassTintedCard(tint: tint, padding: 14, cornerRadius: 22)
    }

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "备注（选填）")

            TextField("如 线上发布值班 / 周末排班", text: $note, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.plain)
                .disabled(isSettled || isSaving)
                .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private func hoursField(title: String, placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.subheadline)
            Spacer(minLength: 8)
            TextField(placeholder, text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: 120)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.045))
                )
                .disabled(isSettled || isSaving)
        }
    }

    private func syncExistingLogIfNeeded() {
        let lookupKey = "\(selectedProfileID.uuidString)|\(workDateString)"
        guard lookupKey != lastLoadedLookupKey else { return }
        lastLoadedLookupKey = lookupKey

        guard let profile = selectedProfile else { return }
        do {
            let matches = try environment.workLogRepository.listLogs(
                profileID: profile.id,
                fromDate: workDateString,
                toDate: workDateString
            )
            if let existing = matches.first {
                currentExistingLog = existing
                isRestDay = existing.isRestDay
                regularHoursText = WorkHoursFormat.formatHoursInput(minutes: existing.regularMinutes)
                overtimeHoursText = WorkHoursFormat.formatHoursInput(minutes: existing.overtimeMinutes)
                overtimeMultiplierBps = existing.overtimeMultiplierBps
                note = existing.note ?? ""
            } else {
                currentExistingLog = nil
                isRestDay = false
                regularHoursText = WorkHoursFormat.formatHoursInput(minutes: profile.defaultRegularMinutes)
                overtimeHoursText = "0"
                overtimeMultiplierBps = profile.defaultOvertimeMultiplierBps
                note = ""
            }
            errorMessage = nil
        } catch {
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }

    private func save() {
        guard !isSaving, !isSettled, !environment.isDatabaseUnavailable, let profile = selectedProfile else {
            return
        }

        let regularMinutes: Int
        let overtimeMinutes: Int
        if isRestDay {
            regularMinutes = 0
            overtimeMinutes = 0
        } else {
            guard let regular = parsedRegularMinutes, regular >= 0, regular <= 1_440 else {
                errorMessage = "正常工时格式无效（须为 0 至 24 小时）"
                return
            }
            guard let overtime = parsedOvertimeMinutes, overtime >= 0, overtime <= 1_440 else {
                errorMessage = "加班工时格式无效（须为 0 至 24 小时）"
                return
            }
            guard regular + overtime > 0 else {
                errorMessage = "总工时必须大于 0；若今天休息请点击「今天休息」"
                return
            }
            guard regular + overtime <= 1_440 else {
                errorMessage = "单日正常与加班工时合计不能超过 24 小时"
                return
            }
            regularMinutes = regular
            overtimeMinutes = overtime
        }

        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNote = trimmedNote.isEmpty ? nil : trimmedNote

        isSaving = true
        defer { isSaving = false }

        do {
            let saved = try environment.workLogRepository.upsertLog(
                UpsertWorkLogInput(
                    profileID: profile.id,
                    workDate: workDateString,
                    isRestDay: isRestDay,
                    regularMinutes: regularMinutes,
                    overtimeMinutes: overtimeMinutes,
                    overtimeMultiplierBps: overtimeMultiplierBps,
                    note: normalizedNote
                )
            )
            environment.notifyMutation()
            let env = environment
            Task {
                await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: env)
            }
            onSaved?(saved)
            dismiss()
        } catch {
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }

    private func deleteLog() {
        guard !isSaving, !isSettled, !environment.isDatabaseUnavailable, let target = currentExistingLog else {
            return
        }

        isSaving = true
        defer { isSaving = false }

        do {
            try environment.workLogRepository.softDeleteLog(id: target.id)
            environment.notifyMutation()
            let env = environment
            Task {
                await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: env)
            }
            onDeleted?()
            dismiss()
        } catch {
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }
}
