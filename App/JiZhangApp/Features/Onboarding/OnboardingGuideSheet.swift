import LedgerCore
import SwiftUI

struct OnboardingGuideSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    private struct AccountPreset: Identifiable {
        let id = UUID()
        let name: String
        let type: AccountType
        let icon: String
        var isSelected: Bool
    }

    @State private var step: Int = 0
    @State private var presets: [AccountPreset] = [
        AccountPreset(name: "微信零钱", type: .digitalWallet, icon: "message.fill", isSelected: true),
        AccountPreset(name: "支付宝", type: .digitalWallet, icon: "qrcode", isSelected: true),
        AccountPreset(name: "储蓄卡", type: .debitCard, icon: "creditcard.fill", isSelected: true),
        AccountPreset(name: "信用卡", type: .creditCard, icon: "creditcard", isSelected: false),
        AccountPreset(name: "现金", type: .cash, icon: "banknote.fill", isSelected: false)
    ]

    @State private var payMode: WorkPayMode = .monthly
    @State private var salaryText: String = ""
    @State private var budgetText: String = ""
    @State private var isFinishing = false
    @State private var errorMessage: String?

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                VStack(spacing: 18) {
                    progressHeader(accent: accent)

                    ScrollView {
                        VStack(spacing: 16) {
                            if step == 0 {
                                accountsStep(accent: accent)
                            } else if step == 1 {
                                workProfileStep(accent: accent)
                            } else {
                                budgetStep(accent: accent)
                            }

                            if let errorMessage {
                                Text(errorMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 20)
                    }
                    .scrollDismissesKeyboard(.interactively)

                    footerButtons(accent: accent)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 16)
                }
            }
            .navigationTitle("3 步开启清醒记账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("跳过") {
                        environment.hasCompletedOnboarding = true
                        dismiss()
                    }
                    .disabled(isFinishing)
                }
            }
        }
        .interactiveDismissDisabled(isFinishing)
    }

    private func progressHeader(accent: Color) -> some View {
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { idx in
                Capsule()
                    .fill(idx <= step ? accent : Color.primary.opacity(0.12))
                    .frame(height: 5)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private func accountsStep(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("第 1 步 · 勾选常用收支账户")
                    .font(.title3.weight(.bold))
                Text("先建好日常付款账户，记账与自动识别才能一键入账（后续可随时增删改余额）。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 0) {
                ForEach($presets) { $preset in
                    Button {
                        preset.isSelected.toggle()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: preset.icon)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(preset.isSelected ? accent : .secondary)
                                .frame(width: 34, height: 34)
                                .background(Circle().fill((preset.isSelected ? accent : Color.secondary).opacity(0.14)))

                            VStack(alignment: .leading, spacing: 1) {
                                Text(preset.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(preset.type.displayName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Image(systemName: preset.isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(preset.isSelected ? accent : .secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if preset.id != presets.last?.id {
                        Divider().padding(.leading, 60).opacity(0.45)
                    }
                }
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private func workProfileStep(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("第 2 步 · 设薪资基准（可选）")
                    .font(.title3.weight(.bold))
                Text("填完立刻解锁「这笔消费等于我白干几小时」与每日安心花额度，所有数据 100% 仅存在本机。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 14) {
                Picker("计薪方式", selection: $payMode) {
                    Text("月薪制").tag(WorkPayMode.monthly)
                    Text("时薪制").tag(WorkPayMode.hourly)
                }
                .pickerStyle(.segmented)

                HStack {
                    Text(payMode == .monthly ? "税后月薪" : "标准时薪")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    TextField(payMode == .monthly ? "例如 10000" : "例如 50", text: $salaryText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .font(.title3.weight(.bold).monospacedDigit())
                    Text(payMode == .monthly ? "元/月" : "元/小时")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                let quickValues = payMode == .monthly ? ["6000", "10000", "15000", "20000"] : ["30", "50", "80", "120"]
                HStack(spacing: 8) {
                    ForEach(quickValues, id: \.self) { val in
                        Button("¥\(val)") {
                            salaryText = val
                        }
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(salaryText == val ? .white : accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(Capsule().fill(salaryText == val ? accent : accent.opacity(0.14)))
                        .buttonStyle(.plain)
                    }
                }
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)
        }
    }

    private func budgetStep(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("第 3 步 · 设本月消费预算（可选）")
                    .font(.title3.weight(.bold))
                Text("系统会按剩余天数自动算出「今天还能安心花多少钱」，不超支不焦虑。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("月度总预算")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    TextField("例如 3500", text: $budgetText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .font(.title3.weight(.bold).monospacedDigit())
                    Text("元/月")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    ForEach(["2000", "3000", "5000", "8000"], id: \.self) { val in
                        Button("¥\(val)") {
                            budgetText = val
                        }
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(budgetText == val ? .white : accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(Capsule().fill(budgetText == val ? accent : accent.opacity(0.14)))
                        .buttonStyle(.plain)
                    }
                }
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)
        }
    }

    private func footerButtons(accent: Color) -> some View {
        HStack(spacing: 10) {
            if step > 0 {
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        step -= 1
                    }
                } label: {
                    Text("上一步")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 96, height: 48)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
            }

            Button {
                if step < 2 {
                    withAnimation(.snappy(duration: 0.22)) {
                        step += 1
                    }
                } else {
                    completeOnboarding()
                }
            } label: {
                Text(step < 2 ? "下一步" : (isFinishing ? "配置中…" : "完成并开始记账"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(Capsule().fill(accent))
            }
            .buttonStyle(.plain)
            .disabled(isFinishing)
        }
    }

    private func completeOnboarding() {
        isFinishing = true
        defer { isFinishing = false }

        do {
            let ledgerID = environment.activeLedgerID
            let existingRegular = try environment.accountRepository
                .listAccountBalances(ledgerID: ledgerID, includeArchived: false)
                .map(\.account)
                .filter { $0.type != .receivable }

            var firstAccountID: UUID? = existingRegular.first?.id
            if existingRegular.isEmpty {
                let chosen = presets.filter(\.isSelected)
                let toCreate = chosen.isEmpty ? Array(presets.prefix(1)) : chosen
                for (idx, preset) in toCreate.enumerated() {
                    let created = try environment.accountRepository.createAccount(
                        CreateAccountInput(
                            ledgerID: ledgerID,
                            name: preset.name,
                            type: preset.type,
                            initialBalanceMinor: 0,
                            icon: preset.icon,
                            sortOrder: idx,
                            actorID: environment.localUserID
                        )
                    )
                    if firstAccountID == nil {
                        firstAccountID = created.id
                    }
                }
            }

            let trimmedSalary = salaryText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let salaryMinor = try? Money.parseMinorUnits(trimmedSalary), salaryMinor > 0 {
                _ = try environment.workLogRepository.createProfile(
                    CreateWorkProfileInput(
                        ledgerID: ledgerID,
                        name: "主业",
                        payMode: payMode,
                        monthlySalaryMinor: payMode == .monthly ? salaryMinor : nil,
                        standardMonthlyMinutes: 10_440,
                        hourlyRateMinor: payMode == .hourly ? salaryMinor : nil,
                        defaultRegularMinutes: 480,
                        defaultOvertimeMultiplierBps: 150,
                        defaultAccountID: firstAccountID
                    )
                )
            }

            let trimmedBudget = budgetText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let budgetMinor = try? Money.parseMinorUnits(trimmedBudget), budgetMinor > 0 {
                let ym = WorkHoursFormat.currentYearMonth()
                let ymStr = String(format: "%04d-%02d", ym.year, ym.month)
                let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
                let budget = Budget(
                    ledgerID: ledgerID,
                    categoryID: nil,
                    period: .monthly,
                    yearMonth: ymStr,
                    limitMinor: budgetMinor,
                    createdBy: environment.localUserID,
                    updatedBy: environment.localUserID,
                    createdAt: nowMs,
                    updatedAt: nowMs
                )
                try environment.budgetRepository.upsertBudget(budget, actorID: environment.localUserID)
            }

            environment.hasCompletedOnboarding = true
            environment.notifyMutation()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
