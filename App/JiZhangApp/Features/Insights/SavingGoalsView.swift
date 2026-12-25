import LedgerCore
import SwiftUI

struct SavingGoalsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeLedger: Ledger?
    @State private var goals: [SavingGoal] = []
    @State private var summary = SavingGoalsSummary(activeCount: 0, completedCount: 0, totalTargetMinor: 0, totalSavedMinor: 0)
    @State private var lifeRate: LifeHoursReferenceRate?
    @State private var showArchived = false
    @State private var showAddSheet = false
    @State private var editingGoal: SavingGoal?
    @State private var contributingGoal: SavingGoal?
    @State private var detailHistoryGoal: SavingGoal?
    @State private var statusBanner: String?
    @State private var errorMessage: String?
    @State private var hapticTrigger = 0

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    heroSummaryCard

                    if let statusBanner {
                        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
                        Label(statusBanner, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(incomeColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: incomeColor, padding: 12, cornerRadius: 18)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if goals.isEmpty {
                        ContentUnavailableView(
                            "还没有攒钱目标",
                            systemImage: "banknote.fill",
                            description: Text("建一个应急金、旅行或换机目标，还可把冷静心愿单拔草省下的钱一键转入攒钱罐。")
                        )
                        .cardContainerStyle(padding: 20, cornerRadius: 22)
                    } else {
                        ForEach(goals) { goal in
                            goalCard(goal)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("攒钱罐")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    Button {
                        showArchived.toggle()
                        loadData()
                    } label: {
                        Image(systemName: showArchived ? "archivebox.fill" : "archivebox")
                    }
                    .accessibilityLabel(showArchived ? "隐藏已归档" : "显示已归档")

                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .fontWeight(.semibold)
                    }
                    .accessibilityLabel("新建攒钱目标")
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            SavingGoalEditorSheet(ledgerID: environment.activeLedgerID, currencyCode: currencyCode, editingGoal: nil) {
                loadData()
            }
        }
        .sheet(item: $editingGoal) { goal in
            SavingGoalEditorSheet(ledgerID: environment.activeLedgerID, currencyCode: currencyCode, editingGoal: goal) {
                loadData()
            }
        }
        .sheet(item: $contributingGoal) { goal in
            SavingGoalContributionSheet(goal: goal) { message in
                statusBanner = message
                hapticTrigger &+= 1
                loadData()
            }
        }
        .sheet(item: $detailHistoryGoal) { goal in
            SavingGoalHistorySheet(goal: goal)
        }
        .sensoryFeedback(.success, trigger: hapticTrigger)
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)-\(showArchived)") {
            loadData()
        }
    }

    private var heroSummaryCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let pct = roundedPercent(summary.overallProgressRatio)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("已攒金额", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent)
                Spacer()
                Text("进行中 \(summary.activeCount) · 已达成 \(summary.completedCount)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline) {
                Text(environment.maskedMoney(summary.totalSavedMinor, currencyCode: currencyCode))
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Spacer()
                Text("\(pct)%")
                    .font(.headline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(incomeColor)
            }

            if summary.totalTargetMinor > 0 {
                let frac = min(1, max(0, NSDecimalNumber(decimal: summary.overallProgressRatio).doubleValue))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08)).frame(height: 8)
                        Capsule().fill(incomeColor).frame(width: max(geo.size.width * frac, frac > 0 ? 8 : 0), height: 8)
                    }
                }
                .frame(height: 8)

                HStack {
                    Text("总目标 \(environment.maskedMoney(summary.totalTargetMinor, currencyCode: currencyCode))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if summary.totalRemainingMinor > 0, let rate = lifeRate,
                       let mins = LifeHoursFormatter.minutes(forAmountMinor: summary.totalRemainingMinor, hourlyRateMinor: rate.hourlyRateMinor) {
                        Text("还差约 \(LifeHoursFormatter.formatCompact(minutes: mins, dailyStandardMinutes: rate.dailyStandardMinutes)) 工时")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                    } else if summary.totalRemainingMinor == 0 {
                        Text("全部目标已达成")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(incomeColor)
                    }
                }
            }
        }
        .liquidGlassTintedCard(tint: accent, padding: 18, cornerRadius: 24)
    }

    private func goalCard(_ goal: SavingGoal) -> some View {
        let tint = LedgerTheme.color(for: goal.colorToken)
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let pct = roundedPercent(goal.progressRatio)
        let frac = min(1, max(0, NSDecimalNumber(decimal: goal.progressRatio).doubleValue))

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: goal.icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(tint.opacity(0.15)))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(goal.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if goal.isCompleted {
                            Text("已达成")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(incomeColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(incomeColor.opacity(0.15)))
                        }
                        if goal.isArchived {
                            Text("已归档")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if goal.remainingMinor > 0, let rate = lifeRate,
                       let mins = LifeHoursFormatter.minutes(forAmountMinor: goal.remainingMinor, hourlyRateMinor: rate.hourlyRateMinor) {
                        Text("还差 \(environment.maskedMoney(goal.remainingMinor, currencyCode: goal.currencyCode)) · 约 \(LifeHoursFormatter.formatCompact(minutes: mins, dailyStandardMinutes: rate.dailyStandardMinutes)) 工时")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else if let note = goal.note, !note.isEmpty {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(environment.maskedMoney(goal.savedMinor, currencyCode: goal.currencyCode))
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                    Text("/ \(environment.maskedMoney(goal.targetMinor, currencyCode: goal.currencyCode))")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)).frame(height: 8)
                    Capsule()
                        .fill(goal.isCompleted ? incomeColor : tint)
                        .frame(width: max(geo.size.width * frac, frac > 0 ? 8 : 0), height: 8)
                }
            }
            .frame(height: 8)

            HStack(spacing: 8) {
                Text("\(pct)%")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Spacer()

                if !goal.isArchived {
                    quickDepositPill(goal: goal, amountMinor: 10_000, label: "+¥100", tint: tint)
                    quickDepositPill(goal: goal, amountMinor: 50_000, label: "+¥500", tint: tint)
                    Button {
                        contributingGoal = goal
                    } label: {
                        Text("存/取")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(tint))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
        .contextMenu {
            Button {
                detailHistoryGoal = goal
            } label: {
                Label("存取记录", systemImage: "list.bullet")
            }
            Button {
                editingGoal = goal
            } label: {
                Label("编辑目标", systemImage: "pencil")
            }
            Button {
                toggleArchive(goal)
            } label: {
                Label(goal.isArchived ? "取消归档" : "归档目标", systemImage: "archivebox")
            }
            Button(role: .destructive) {
                deleteGoal(goal)
            } label: {
                Label("删除目标", systemImage: "trash")
            }
        }
    }

    private func quickDepositPill(goal: SavingGoal, amountMinor: Int64, label: String, tint: Color) -> some View {
        Button {
            quickDeposit(goal: goal, amountMinor: amountMinor)
        } label: {
            Text(label)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(tint.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }

    private func quickDeposit(goal: SavingGoal, amountMinor: Int64) {
        do {
            _ = try environment.savingGoalRepository.recordContribution(
                goalID: goal.id,
                amountMinor: amountMinor,
                note: "快捷存入"
            )
            statusBanner = "已向「\(goal.title)」存入 \(Money.format(amountMinor, currencyCode: goal.currencyCode))"
            hapticTrigger &+= 1
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func toggleArchive(_ goal: SavingGoal) {
        do {
            _ = try environment.savingGoalRepository.setArchived(id: goal.id, isArchived: !goal.isArchived)
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func deleteGoal(_ goal: SavingGoal) {
        do {
            try environment.savingGoalRepository.deleteGoal(id: goal.id)
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func loadData() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            activeLedger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
            guard let ledgerID = activeLedger?.id else { return }
            goals = try environment.savingGoalRepository.listGoals(ledgerID: ledgerID, includeArchived: showArchived)
            summary = try environment.savingGoalRepository.summary(ledgerID: ledgerID)
            let now = Date()
            let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: now)
            lifeRate = (try? environment.lifeHoursService.computeDashboard(
                ledgerID: ledgerID,
                year: comps.year ?? 2026,
                month: comps.month ?? 1,
                referenceDate: now,
                savingsTargetMinor: environment.monthlySavingsTargetMinor
            ))?.lifeRate
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}

private struct SavingGoalEditorSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let currencyCode: String
    let editingGoal: SavingGoal?
    let onSaved: () -> Void

    @State private var title: String
    @State private var targetText: String
    @State private var initialSavedText: String
    @State private var icon: String
    @State private var colorToken: String
    @State private var note: String
    @State private var errorMessage: String?

    private static let icons = ["banknote.fill", "airplane", "iphone", "house.fill", "car.fill", "shield.fill", "graduationcap.fill", "heart.fill"]
    private static let colors = ["teal", "blue", "indigo", "green", "orange", "pink", "purple"]

    init(ledgerID: UUID, currencyCode: String, editingGoal: SavingGoal?, onSaved: @escaping () -> Void) {
        self.ledgerID = ledgerID
        self.currencyCode = currencyCode
        self.editingGoal = editingGoal
        self.onSaved = onSaved
        _title = State(initialValue: editingGoal?.title ?? "")
        _targetText = State(initialValue: editingGoal.map { plainMinorString($0.targetMinor) } ?? "")
        _initialSavedText = State(initialValue: "0")
        _icon = State(initialValue: editingGoal?.icon ?? "banknote.fill")
        _colorToken = State(initialValue: editingGoal?.colorToken ?? "teal")
        _note = State(initialValue: editingGoal?.note ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("目标信息") {
                    TextField("目标名称（如：应急备用金 / 换新手机）", text: $title)
                    TextField("目标金额（元）", text: $targetText)
                        .keyboardType(.decimalPad)
                    if editingGoal == nil {
                        TextField("已有初始存款（元，可填 0）", text: $initialSavedText)
                            .keyboardType(.decimalPad)
                    }
                    TextField("备注（可选）", text: $note)
                }

                Section("图标与颜色") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Self.icons, id: \.self) { symbol in
                                Button {
                                    icon = symbol
                                } label: {
                                    Image(systemName: symbol)
                                        .font(.headline)
                                        .foregroundStyle(icon == symbol ? .white : LedgerTheme.color(for: colorToken))
                                        .frame(width: 38, height: 38)
                                        .background(Circle().fill(icon == symbol ? LedgerTheme.color(for: colorToken) : LedgerTheme.color(for: colorToken).opacity(0.15)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    HStack(spacing: 12) {
                        ForEach(Self.colors, id: \.self) { token in
                            Button {
                                colorToken = token
                            } label: {
                                Circle()
                                    .fill(LedgerTheme.color(for: token))
                                    .frame(width: 28, height: 28)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: colorToken == token ? 3 : 0))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(editingGoal == nil ? "新建攒钱目标" : "编辑攒钱目标")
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
        }
    }

    private func save() {
        do {
            guard let targetMinor = try? Money.parseMinorUnits(targetText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  targetMinor > 0 else {
                errorMessage = "请输入大于 0 的目标金额。"
                return
            }
            if let editingGoal {
                _ = try environment.savingGoalRepository.updateGoal(
                    id: editingGoal.id,
                    title: title,
                    targetMinor: targetMinor,
                    icon: icon,
                    colorToken: colorToken,
                    deadlineAt: editingGoal.deadlineAt,
                    note: note
                )
            } else {
                let initialMinor = (try? parseNonNegativeMinor(initialSavedText)) ?? 0
                _ = try environment.savingGoalRepository.createGoal(
                    ledgerID: ledgerID,
                    title: title,
                    targetMinor: targetMinor,
                    initialSavedMinor: initialMinor,
                    currencyCode: currencyCode,
                    icon: icon,
                    colorToken: colorToken,
                    note: note
                )
            }
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}

private struct SavingGoalContributionSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let goal: SavingGoal
    let onSaved: (String) -> Void

    @State private var isWithdraw = false
    @State private var amountText = ""
    @State private var note = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("操作类型") {
                    Picker("类型", selection: $isWithdraw) {
                        Text("存入攒钱罐").tag(false)
                        Text("取出").tag(true)
                    }
                    .pickerStyle(.segmented)
                }

                Section("金额与备注") {
                    TextField("金额（元）", text: $amountText)
                        .keyboardType(.decimalPad)
                    TextField("备注（例如：本月结余转入）", text: $note)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(goal.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") { submit() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func submit() {
        guard let minor = try? Money.parseMinorUnits(amountText.trimmingCharacters(in: .whitespacesAndNewlines)),
              minor > 0 else {
            errorMessage = "请输入大于 0 的金额。"
            return
        }
        let signed = isWithdraw ? -minor : minor
        do {
            _ = try environment.savingGoalRepository.recordContribution(
                goalID: goal.id,
                amountMinor: signed,
                note: note.isEmpty ? (isWithdraw ? "手动取出" : "手动存入") : note
            )
            environment.notifyMutation()
            let verb = isWithdraw ? "取出" : "存入"
            onSaved("已从「\(goal.title)」\(verb) \(Money.format(minor, currencyCode: goal.currencyCode))")
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}

private struct SavingGoalHistorySheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let goal: SavingGoal
    @State private var contributions: [SavingGoalContribution] = []

    var body: some View {
        NavigationStack {
            List {
                if contributions.isEmpty {
                    ContentUnavailableView("暂无存取记录", systemImage: "clock")
                } else {
                    ForEach(contributions) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.note ?? (item.amountMinor >= 0 ? "存入" : "取出"))
                                    .font(.subheadline.weight(.medium))
                                Text(formatShortDateCN(item.createdAt))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Money.format(item.amountMinor, currencyCode: goal.currencyCode, showSign: true))
                                .font(.subheadline.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(item.amountMinor >= 0 ? .green : .orange)
                        }
                    }
                }
            }
            .navigationTitle("\(goal.title) · 记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                contributions = (try? environment.savingGoalRepository.listContributions(goalID: goal.id)) ?? []
            }
        }
    }
}
