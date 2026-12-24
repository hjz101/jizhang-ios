import LedgerCore
import SwiftUI

struct WorkProfileEditorSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let existingProfile: WorkProfile?
    let hasExistingLogs: Bool
    let defaultSortOrder: Int
    let onSaved: (WorkProfile) -> Void

    @State private var name: String
    @State private var payMode: WorkPayMode
    @State private var currencyCode: String
    @State private var monthlySalaryText: String
    @State private var standardMonthlyHoursText: String
    @State private var hourlyRateText: String
    @State private var defaultRegularHoursText: String
    @State private var defaultOvertimeMultiplierBps: Int
    @State private var selectedDefaultAccountID: UUID?
    @State private var didManuallySelectMultiplier: Bool

    @State private var activeAccounts: [Account] = []
    @State private var resolvedHasExistingLogs: Bool
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(
        ledgerID: UUID,
        existingProfile: WorkProfile? = nil,
        hasExistingLogs: Bool = false,
        defaultSortOrder: Int = 0,
        onSaved: @escaping (WorkProfile) -> Void
    ) {
        self.ledgerID = ledgerID
        self.existingProfile = existingProfile
        self.hasExistingLogs = hasExistingLogs
        self.defaultSortOrder = defaultSortOrder
        self.onSaved = onSaved

        if let existing = existingProfile {
            _name = State(initialValue: existing.name)
            _payMode = State(initialValue: existing.payMode)
            _currencyCode = State(initialValue: existing.currencyCode.uppercased())
            _monthlySalaryText = State(initialValue: existing.monthlySalaryMinor.map(plainMinorString) ?? "")
            _standardMonthlyHoursText = State(initialValue: WorkHoursFormat.formatHoursInput(minutes: existing.standardMonthlyMinutes))
            _hourlyRateText = State(initialValue: existing.hourlyRateMinor.map(plainMinorString) ?? "")
            _defaultRegularHoursText = State(initialValue: WorkHoursFormat.formatHoursInput(minutes: existing.defaultRegularMinutes))
            _defaultOvertimeMultiplierBps = State(initialValue: existing.defaultOvertimeMultiplierBps)
            _selectedDefaultAccountID = State(initialValue: existing.defaultAccountID)
            _didManuallySelectMultiplier = State(initialValue: true)
            _resolvedHasExistingLogs = State(initialValue: hasExistingLogs)
        } else {
            _name = State(initialValue: "")
            _payMode = State(initialValue: .monthly)
            _currencyCode = State(initialValue: "CNY")
            _monthlySalaryText = State(initialValue: "")
            _standardMonthlyHoursText = State(initialValue: "174")
            _hourlyRateText = State(initialValue: "")
            _defaultRegularHoursText = State(initialValue: "8")
            _defaultOvertimeMultiplierBps = State(initialValue: OvertimeMultiplierOption.none.bps)
            _selectedDefaultAccountID = State(initialValue: nil)
            _didManuallySelectMultiplier = State(initialValue: false)
            _resolvedHasExistingLogs = State(initialValue: false)
        }
    }

    private var isStructureLocked: Bool {
        existingProfile != nil && resolvedHasExistingLogs
    }

    private var currencyChoices: [String] {
        var options = WorkHoursFormat.commonCurrencies
        let normalized = currencyCode.uppercased()
        if !options.contains(normalized) {
            options.append(normalized)
        }
        return options
    }

    private var matchingAccounts: [Account] {
        let targetCurrency = currencyCode.uppercased()
        return activeAccounts.filter {
            !$0.isArchived && $0.type != .receivable && $0.currencyCode.uppercased() == targetCurrency
        }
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

                        basicInfoCard
                        compensationCard
                        scheduleAndOvertimeCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle(existingProfile == nil ? "新建工作项目" : "编辑工作项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(isSaving || environment.isDatabaseUnavailable)
                }
            }
            .task {
                loadSupportingData()
            }
        }
    }

    private var basicInfoCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "基本信息")

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("项目名称")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("如 主业开发 / 周末兼职", text: $name)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(inputBackgroundShape)
                        .disabled(isSaving)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("计薪模式")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if isStructureLocked {
                            Label("已锁定", systemImage: "lock.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                    }

                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            modePill(mode: .monthly, title: "月薪制", subtitle: "双口径时薪", accent: accent)
                            modePill(mode: .hourly, title: "小时工制", subtitle: "按日累加结薪", accent: accent)
                        }
                    }
                    .disabled(isStructureLocked || isSaving)
                    .opacity(isStructureLocked ? 0.65 : 1.0)
                }

                HStack {
                    Text("币种")
                        .font(.subheadline)
                    Spacer()
                    Picker("币种", selection: $currencyCode) {
                        ForEach(currencyChoices, id: \.self) { code in
                            Text(code).tag(code)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(isStructureLocked || isSaving)
                    .onChange(of: currencyCode) { _, newValue in
                        let normalized = newValue.uppercased()
                        if let selectedID = selectedDefaultAccountID,
                           !activeAccounts.contains(where: {
                               $0.id == selectedID
                                   && !$0.isArchived
                                   && $0.type != .receivable
                                   && $0.currencyCode.uppercased() == normalized
                           }) {
                            selectedDefaultAccountID = nil
                        }
                    }
                }

                if isStructureLocked {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text("该项目已有打卡记录，计薪模式与币种已锁定，避免历史应得快照混杂口径。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.10))
                    )
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private func modePill(mode: WorkPayMode, title: String, subtitle: String, accent: Color) -> some View {
        let isSelected = payMode == mode
        return Button {
            guard payMode != mode else { return }
            payMode = mode
            if !didManuallySelectMultiplier {
                defaultOvertimeMultiplierBps = mode == .monthly
                    ? OvertimeMultiplierOption.none.bps
                    : OvertimeMultiplierOption.oneX.bps
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSelected ? .white : .primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? accent : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .glassEffect(
            isSelected ? .regular.tint(accent).interactive() : .regular.interactive(),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var compensationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: payMode == .monthly ? "月薪参数" : "时薪与入账账户")

            VStack(alignment: .leading, spacing: 14) {
                if payMode == .monthly {
                    labeledField(
                        title: "月薪金额（\(currencyCode)）",
                        placeholder: "如 15000.00",
                        text: $monthlySalaryText
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        labeledField(
                            title: "标准月工时（小时）",
                            placeholder: "174",
                            text: $standardMonthlyHoursText
                        )
                        Text("默认 174 小时（法定 21.75 天 × 8 小时），用于计算标准折算时薪。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    labeledField(
                        title: "标准时薪（\(currencyCode)/小时）",
                        placeholder: "如 35.00",
                        text: $hourlyRateText
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("默认结薪账户")
                                .font(.subheadline)
                            Spacer()
                            Picker("默认结薪账户", selection: $selectedDefaultAccountID) {
                                Text("暂不指定").tag(UUID?.none)
                                ForEach(matchingAccounts) { account in
                                    Text(account.name).tag(UUID?.some(account.id))
                                }
                            }
                            .pickerStyle(.menu)
                            .disabled(isSaving)
                        }

                        if matchingAccounts.isEmpty {
                            Text("当前个人账本暂无 \(currencyCode) 币种的非归档非应收账户，仍可先保存项目，结薪前添加账户即可。")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        } else {
                            Text("仅展示同币种（\(currencyCode)）活跃非应收账户。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private var scheduleAndOvertimeCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "默认班次与加班倍率")

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    labeledField(
                        title: "默认单日工时（小时）",
                        placeholder: "8",
                        text: $defaultRegularHoursText
                    )
                    Text("快速打卡与通知栏「正常打卡」将沿用该时长。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("固定加班倍率（每日打卡默认沿用，可单日微调）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)

                    GlassEffectContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            ForEach(OvertimeMultiplierOption.allCases) { option in
                                let isSelected = defaultOvertimeMultiplierBps == option.bps
                                Button {
                                    didManuallySelectMultiplier = true
                                    defaultOvertimeMultiplierBps = option.bps
                                } label: {
                                    Text(WorkHoursFormat.overtimeLabel(for: option.bps))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isSelected ? .white : .primary)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 34)
                                        .background(
                                            Capsule().fill(isSelected ? accent : Color.clear)
                                        )
                                        .contentShape(Capsule())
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

                    Text(
                        payMode == .monthly
                            ? "选「无」时不计额外加班费，但加班时长仍计入本月实际时薪分母。"
                            : "小时工默认 1.0x 原时薪；若显式选「无」，加班时长计 0 元。"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private func labeledField(title: String, placeholder: String, text: Binding<String>) -> some View {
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
                .frame(maxWidth: 140)
                .background(inputBackgroundShape)
                .disabled(isSaving)
        }
    }

    private var inputBackgroundShape: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.045))
    }

    private func loadSupportingData() {
        do {
            let snapshots = try environment.accountRepository.listAccountBalances(
                ledgerID: ledgerID,
                includeArchived: false
            )
            activeAccounts = snapshots.map(\.account)

            if let existing = existingProfile {
                let logs = try environment.workLogRepository.listLogs(profileID: existing.id)
                resolvedHasExistingLogs = !logs.isEmpty
                // Clear stale default account selection if it was archived or mismatched after creation.
                if let selectedID = selectedDefaultAccountID,
                   !activeAccounts.contains(where: {
                       $0.id == selectedID
                           && !$0.isArchived
                           && $0.type != .receivable
                           && $0.currencyCode.uppercased() == currencyCode.uppercased()
                   }) {
                    selectedDefaultAccountID = nil
                }
            }
        } catch {
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }

    private func save() {
        guard !isSaving, !environment.isDatabaseUnavailable else { return }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "请输入工作项目名称"
            return
        }

        let normalizedCurrency = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let defaultRegularMinutes = WorkHoursFormat.parseHoursToMinutes(defaultRegularHoursText),
              (1...1_440).contains(defaultRegularMinutes) else {
            errorMessage = "默认单日工时须大于 0 且不超过 24 小时"
            return
        }

        let monthlySalaryMinor: Int64?
        let standardMonthlyMinutes: Int
        let hourlyRateMinor: Int64?
        let defaultAccountID: UUID?

        switch payMode {
        case .monthly:
            do {
                let parsed = try Money.parseMinorUnits(monthlySalaryText)
                guard parsed > 0 else {
                    errorMessage = "月薪金额必须大于 0"
                    return
                }
                monthlySalaryMinor = parsed
            } catch {
                errorMessage = WorkHoursFormat.errorMessage(for: error)
                return
            }
            guard let parsedStandard = WorkHoursFormat.parseHoursToMinutes(standardMonthlyHoursText),
                  parsedStandard > 0 else {
                errorMessage = "标准月工时必须大于 0 小时"
                return
            }
            standardMonthlyMinutes = parsedStandard
            hourlyRateMinor = nil
            defaultAccountID = nil

        case .hourly:
            do {
                let parsed = try Money.parseMinorUnits(hourlyRateText)
                guard parsed > 0 else {
                    errorMessage = "时薪必须大于 0"
                    return
                }
                hourlyRateMinor = parsed
            } catch {
                errorMessage = WorkHoursFormat.errorMessage(for: error)
                return
            }
            monthlySalaryMinor = nil
            standardMonthlyMinutes = existingProfile?.standardMonthlyMinutes ?? 10_440
            if let candidateID = selectedDefaultAccountID {
                guard matchingAccounts.contains(where: { $0.id == candidateID }) else {
                    errorMessage = "默认结薪账户须为同币种活跃非应收账户"
                    return
                }
                defaultAccountID = candidateID
            } else {
                defaultAccountID = nil
            }
        }

        isSaving = true
        defer { isSaving = false }

        do {
            let saved: WorkProfile
            if let existing = existingProfile {
                saved = try environment.workLogRepository.updateProfile(
                    UpdateWorkProfileInput(
                        id: existing.id,
                        name: trimmedName,
                        payMode: isStructureLocked ? existing.payMode : payMode,
                        currencyCode: isStructureLocked ? existing.currencyCode : normalizedCurrency,
                        monthlySalaryMinor: monthlySalaryMinor,
                        standardMonthlyMinutes: standardMonthlyMinutes,
                        hourlyRateMinor: hourlyRateMinor,
                        defaultRegularMinutes: defaultRegularMinutes,
                        defaultOvertimeMultiplierBps: defaultOvertimeMultiplierBps,
                        defaultAccountID: defaultAccountID,
                        sortOrder: existing.sortOrder
                    )
                )
            } else {
                saved = try environment.workLogRepository.createProfile(
                    CreateWorkProfileInput(
                        ledgerID: ledgerID,
                        name: trimmedName,
                        payMode: payMode,
                        currencyCode: normalizedCurrency,
                        monthlySalaryMinor: monthlySalaryMinor,
                        standardMonthlyMinutes: standardMonthlyMinutes,
                        hourlyRateMinor: hourlyRateMinor,
                        defaultRegularMinutes: defaultRegularMinutes,
                        defaultOvertimeMultiplierBps: defaultOvertimeMultiplierBps,
                        defaultAccountID: defaultAccountID,
                        isActive: true,
                        sortOrder: defaultSortOrder
                    )
                )
            }
            environment.notifyMutation()
            let env = environment
            Task {
                await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: env)
            }
            onSaved(saved)
            dismiss()
        } catch {
            errorMessage = WorkHoursFormat.errorMessage(for: error)
        }
    }
}
