import LedgerCore
import SwiftUI

struct RecurringRulesView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeLedger: Ledger?
    @State private var accounts: [Account] = []
    @State private var categories: [LedgerCore.Category] = []
    @State private var upcomingBills: [UpcomingRecurringBill] = []
    @State private var subscriptionCandidates: [DetectedSubscriptionCandidate] = []
    @State private var allRules: [RecurringRule] = []
    @State private var radarSummary: SubscriptionRadarSummary?

    @State private var busyRuleIDs: Set<UUID> = []
    @State private var editorContext: RecurringRuleEditorContext?
    @State private var pendingEarlyPostBill: UpcomingRecurringBill?
    @State private var pendingDeleteRule: RecurringRule?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy/MM/dd"
        return formatter
    }()

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    private var accountsByID: [UUID: Account] {
        Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
    }

    private var categoriesByID: [UUID: LedgerCore.Category] {
        Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
    }

    private var eligibleAccounts: [Account] {
        accounts.filter { !$0.isArchived && $0.type != .receivable }
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                VStack(spacing: 14) {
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
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if let radarSummary, radarSummary.activeExpenseRuleCount > 0 {
                        subscriptionRadarHeroCard(radarSummary)
                    }

                    upcomingSection
                    candidatesSection
                    allRulesSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("固定账单与订阅")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editorContext = .create(
                        ledgerID: activeLedger?.id ?? environment.activeLedgerID
                    )
                } label: {
                    Image(systemName: "plus")
                        .fontWeight(.semibold)
                }
                .disabled(eligibleAccounts.isEmpty)
                .accessibilityLabel("新建固定账单规则")
            }
        }
        .sheet(item: $editorContext) { context in
            RecurringRuleEditorSheet(
                context: context,
                defaultCurrencyCode: currencyCode,
                eligibleAccounts: eligibleAccounts,
                categories: categories
            ) {
                statusMessage = context.successMessage
                loadData()
            }
        }
        .alert(
            "确认提前入账",
            isPresented: Binding(
                get: { pendingEarlyPostBill != nil },
                set: { if !$0 { pendingEarlyPostBill = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingEarlyPostBill = nil
            }
            Button("确认入账") {
                if let bill = pendingEarlyPostBill {
                    postDueRule(bill.rule)
                }
                pendingEarlyPostBill = nil
            }
        } message: {
            if let bill = pendingEarlyPostBill {
                Text("「\(bill.rule.title)」（\(Money.format(bill.rule.amountMinor, currencyCode: bill.rule.currencyCode))）尚未到期，确认后将按 \(Self.formatDate(bill.rule.nextDueAt)) 的日期提前生成交易，并将下次到期日顺延。")
            }
        }
        .alert(
            "确认删除固定账单规则",
            isPresented: Binding(
                get: { pendingDeleteRule != nil },
                set: { if !$0 { pendingDeleteRule = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingDeleteRule = nil
            }
            Button("删除", role: .destructive) {
                if let rule = pendingDeleteRule {
                    deleteRule(rule)
                }
                pendingDeleteRule = nil
            }
        } message: {
            if let rule = pendingDeleteRule {
                Text("将删除规则「\(rule.title)」（\(Money.format(rule.amountMinor, currencyCode: rule.currencyCode))），已入账的历史交易不受影响。")
            }
        }
        .onChange(of: environment.activeLedgerID) { _, _ in
            editorContext = nil
            pendingEarlyPostBill = nil
            pendingDeleteRule = nil
            statusMessage = nil
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            loadData()
        }
    }

    // MARK: - Section 0: Subscription Annualized Radar

    private func subscriptionRadarHeroCard(_ radar: SubscriptionRadarSummary) -> some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("固定订阅年化雷达", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent)
                Spacer()
                Text("共 \(radar.activeExpenseRuleCount) 项生效")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("年化固定支出")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(environment.maskedMoney(radar.annualizedMinor, currencyCode: currencyCode))
                        .font(.title2.weight(.bold).monospacedDigit())
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text("折合每月")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(environment.maskedMoney(radar.monthlyEquivalentMinor, currencyCode: currencyCode))
                        .font(.headline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                if let workDays = radar.annualizedWorkDays {
                    Label("相当于每年白干 \(String(describing: workDays)) 天", systemImage: "hourglass")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Spacer()
                if radar.renewingWithin7DaysCount > 0 {
                    Text("7 天内将扣费 \(radar.renewingWithin7DaysCount) 项")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.red.opacity(0.14)))
                }
            }
        }
        .liquidGlassTintedCard(tint: accent, padding: 16, cornerRadius: 22)
    }

    // MARK: - Section 1: Upcoming / Overdue

    private var upcomingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(
                title: "即将到期 / 已到期固定账单",
                trailing: upcomingBills.isEmpty ? nil : "\(upcomingBills.count) 笔",
                trailingMonospaced: true
            )

            VStack(spacing: 10) {
                if upcomingBills.isEmpty {
                    emptyHintRow(
                        icon: "calendar.badge.checkmark",
                        title: "未来 30 天内暂无待入账的固定账单"
                    )
                } else {
                    ForEach(upcomingBills) { bill in
                        upcomingBillRow(bill)
                        if bill.id != upcomingBills.last?.id {
                            Divider()
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private func upcomingBillRow(_ bill: UpcomingRecurringBill) -> some View {
        let rule = bill.rule
        let isBusy = busyRuleIDs.contains(rule.id)
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let dueColor: Color = bill.isOverdue ? .red : (bill.daysUntilDue == 0 ? .orange : accent)
        let dueText: String = {
            if bill.isOverdue {
                return "已逾期 \(max(1, abs(bill.daysUntilDue))) 天"
            } else if bill.daysUntilDue == 0 {
                return "今日到期"
            } else {
                return "剩余 \(bill.daysUntilDue) 天"
            }
        }()

        return HStack(alignment: .center, spacing: 10) {
            kindBadge(for: rule.kind)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(rule.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(dueText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(dueColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(dueColor.opacity(colorScheme == .dark ? 0.22 : 0.14)))
                }

                Text("\(Self.formatDate(rule.nextDueAt)) · \(accountSummary(for: rule))")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 6) {
                Text(formattedRuleAmount(rule))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(amountColor(for: rule.kind))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                if rule.kind == .salaryCredit {
                    Text("仅提醒")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))
                } else {
                    let isFuture = bill.daysUntilDue > 0
                    GlassEffectContainer(spacing: 4) {
                        Button {
                            if isFuture {
                                pendingEarlyPostBill = bill
                            } else {
                                postDueRule(rule)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if isBusy {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                                Text(isFuture ? "提前入账" : "立即入账")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(accent))
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.tint(accent).interactive(), in: .capsule)
                        .disabled(isBusy)
                        .opacity(isBusy ? 0.6 : 1.0)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Section 2: Auto-Detected Subscription Candidates

    private var candidatesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(
                title: "自动识别的疑似订阅",
                trailing: subscriptionCandidates.isEmpty ? nil : "\(subscriptionCandidates.count) 项",
                trailingMonospaced: true
            )

            VStack(spacing: 10) {
                if subscriptionCandidates.isEmpty {
                    emptyHintRow(
                        icon: "waveform.path.ecg.magnifyingglass",
                        title: "暂未识别到重复扣费的疑似订阅"
                    )
                } else {
                    ForEach(subscriptionCandidates) { candidate in
                        candidateRow(candidate)
                        if candidate.id != subscriptionCandidates.last?.id {
                            Divider()
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private func candidateRow(_ candidate: DetectedSubscriptionCandidate) -> some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let cadence = candidate.suggestedFrequency.shortCadenceLabel
        let suggestedAccount = accountsByID[candidate.suggestedAccountID]
        let accountName: String = {
            guard let suggestedAccount else { return "原账户不可用" }
            return suggestedAccount.isArchived ? "\(suggestedAccount.name)（已归档）" : suggestedAccount.name
        }()
        let amountCurrency = candidate.currencyCode.isEmpty
            ? (suggestedAccount?.currencyCode ?? currencyCode)
            : candidate.currencyCode

        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.orange.opacity(colorScheme == .dark ? 0.22 : 0.14))
                )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(candidate.merchantDisplay)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(cadence)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(colorScheme == .dark ? 0.22 : 0.14)))
                }

                Text("近半年 \(candidate.occurrenceCount) 次 · \(accountName)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text("预计下次：\(Self.formatDate(candidate.estimatedNextDueAt))")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 6) {
                Text(Money.format(candidate.medianAmountMinor, currencyCode: amountCurrency))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                GlassEffectContainer(spacing: 4) {
                    Button {
                        editorContext = .createFromCandidate(
                            ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                            candidate: candidate
                        )
                    } label: {
                        Text("转为固定账单")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .disabled(eligibleAccounts.isEmpty)
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Section 3: All Rules

    private var allRulesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(
                title: "全部固定账单规则",
                trailing: allRules.isEmpty ? nil : "\(allRules.count) 条",
                trailingMonospaced: true
            )

            VStack(spacing: 10) {
                if allRules.isEmpty {
                    VStack(spacing: 10) {
                        emptyHintRow(
                            icon: "repeat.circle",
                            title: "还没有固定账单规则"
                        )
                        Button {
                            editorContext = .create(
                                ledgerID: activeLedger?.id ?? environment.activeLedgerID
                            )
                        } label: {
                            Label("新建固定账单", systemImage: "plus")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .disabled(eligibleAccounts.isEmpty)
                    }
                } else {
                    ForEach(allRules) { rule in
                        ruleRow(rule)
                        if rule.id != allRules.last?.id {
                            Divider()
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private func ruleRow(_ rule: RecurringRule) -> some View {
        let isBusy = busyRuleIDs.contains(rule.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                kindBadge(for: rule.kind)
                    .opacity(rule.isActive ? 1.0 : 0.5)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(rule.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(rule.isActive ? .primary : .secondary)
                            .lineLimit(1)

                        Text(rule.frequency.intervalLabel(count: rule.intervalCount))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))

                        if !rule.isActive {
                            Text("已暂停")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05)))
                        }
                    }

                    Text(ruleMetaLine(rule))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let note = rule.note, !note.isEmpty {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Text(formattedRuleAmount(rule))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(rule.isActive ? amountColor(for: rule.kind) : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            HStack(spacing: 12) {
                Toggle(
                    rule.isActive ? "启用中" : "已暂停",
                    isOn: Binding(
                        get: { rule.isActive },
                        set: { newValue in
                            toggleRule(rule, isActive: newValue)
                        }
                    )
                )
                .labelsHidden()
                .controlSize(.mini)
                .disabled(isBusy)
                .accessibilityLabel("\(rule.title) 启用状态")

                Text(rule.isActive ? "已启用" : "已暂停")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    editorContext = .edit(rule: rule)
                } label: {
                    Label("编辑", systemImage: "pencil")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)
                .disabled(isBusy)

                Button(role: .destructive) {
                    pendingDeleteRule = rule
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)
                .disabled(isBusy)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Visual Helpers

    private func emptyHintRow(icon: String, title: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }

    private func kindBadge(for kind: RecurringRuleKind) -> some View {
        let color = amountColor(for: kind)
        let icon: String
        switch kind {
        case .expense: icon = "arrow.up.right"
        case .income: icon = "arrow.down.left"
        case .transfer: icon = "arrow.left.arrow.right"
        case .salaryCredit: icon = "banknote"
        }
        return Image(systemName: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .frame(width: 34, height: 34)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(color.opacity(colorScheme == .dark ? 0.20 : 0.12))
            )
    }

    private func amountColor(for kind: RecurringRuleKind) -> Color {
        switch kind {
        case .expense: environment.themeAccent.expenseColor(for: colorScheme)
        case .income, .salaryCredit: environment.themeAccent.incomeColor(for: colorScheme)
        case .transfer: environment.themeAccent.accentColor(for: colorScheme)
        }
    }

    private func formattedRuleAmount(_ rule: RecurringRule) -> String {
        let formatted = Money.format(rule.amountMinor, currencyCode: rule.currencyCode)
        switch rule.kind {
        case .expense: return "-\(formatted)"
        case .income, .salaryCredit: return "+\(formatted)"
        case .transfer: return formatted
        }
    }

    private func accountSummary(for rule: RecurringRule) -> String {
        let sourceName = accountsByID[rule.accountID]?.name ?? "账户不可用"
        if rule.kind == .transfer, let counterpartyID = rule.counterpartyAccountID {
            let targetName = accountsByID[counterpartyID]?.name ?? "目标账户不可用"
            return "\(sourceName) → \(targetName)"
        }
        if let categoryID = rule.categoryID, let categoryName = categoriesByID[categoryID]?.name {
            return "\(sourceName) · \(categoryName)"
        }
        return sourceName
    }

    private func ruleMetaLine(_ rule: RecurringRule) -> String {
        var parts = ["下次 \(Self.formatDate(rule.nextDueAt))", accountSummary(for: rule)]
        if rule.frequency == .monthly, let anchorDay = rule.anchorDay {
            parts.append("基准 \(anchorDay) 日")
        }
        return parts.joined(separator: " · ")
    }

    private static func formatDate(_ timestampMs: Int64) -> String {
        shortDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0))
    }

    // MARK: - Data & Mutations

    private func loadData() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            let ledger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
            activeLedger = ledger
            guard let ledgerID = ledger?.id else {
                accounts = []
                categories = []
                upcomingBills = []
                subscriptionCandidates = []
                allRules = []
                errorMessage = nil
                return
            }

            let snapshots = try environment.accountRepository.listAccountBalances(
                ledgerID: ledgerID,
                includeArchived: true
            )
            accounts = snapshots.map(\.account)
            categories = try environment.ledgerRepository.listCategories(ledgerID: ledgerID)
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
            allRules = try environment.recurringRuleRepository.listRules(
                ledgerID: ledgerID,
                includeInactive: true,
                includeDeleted: false
            )
            let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: now)
            let lifeRate = (try? environment.lifeHoursService.computeDashboard(
                ledgerID: ledgerID,
                year: comps.year ?? 2026,
                month: comps.month ?? 1,
                referenceDate: now,
                savingsTargetMinor: environment.monthlySavingsTargetMinor
            ))?.lifeRate
            radarSummary = try environment.recurringRuleRepository.subscriptionRadarSummary(
                ledgerID: ledgerID,
                hourlyRateMinor: lifeRate?.hourlyRateMinor,
                standardDayMinutes: lifeRate?.dailyStandardMinutes ?? 480,
                referenceDate: now
            )
            errorMessage = nil
        } catch {
            errorMessage = recurringErrorMessage(error)
        }
    }

    private func postDueRule(_ rule: RecurringRule) {
        guard !busyRuleIDs.contains(rule.id) else { return }
        guard rule.ledgerID == environment.activeLedgerID else {
            errorMessage = "当前账本已切换，请刷新后重试"
            return
        }
        busyRuleIDs.insert(rule.id)
        defer { busyRuleIDs.remove(rule.id) }

        do {
            let result = try environment.recurringRuleRepository.postDueRule(
                id: rule.id,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            statusMessage = "已入账「\(rule.title)」，下次到期：\(Self.formatDate(result.updatedRule.nextDueAt))"
            errorMessage = nil
            loadData()
        } catch {
            errorMessage = recurringErrorMessage(error)
        }
    }

    private func toggleRule(_ rule: RecurringRule, isActive: Bool) {
        guard !busyRuleIDs.contains(rule.id) else { return }
        guard rule.ledgerID == environment.activeLedgerID else {
            errorMessage = "当前账本已切换，请刷新后重试"
            return
        }
        busyRuleIDs.insert(rule.id)
        defer { busyRuleIDs.remove(rule.id) }

        do {
            _ = try environment.recurringRuleRepository.setRuleActive(
                id: rule.id,
                isActive: isActive,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            statusMessage = isActive ? "已启用「\(rule.title)」" : "已暂停「\(rule.title)」"
            errorMessage = nil
            loadData()
        } catch {
            errorMessage = recurringErrorMessage(error)
        }
    }

    private func deleteRule(_ rule: RecurringRule) {
        guard !busyRuleIDs.contains(rule.id) else { return }
        guard rule.ledgerID == environment.activeLedgerID else {
            errorMessage = "当前账本已切换，请刷新后重试"
            return
        }
        busyRuleIDs.insert(rule.id)
        defer { busyRuleIDs.remove(rule.id) }

        do {
            try environment.recurringRuleRepository.softDeleteRule(
                id: rule.id,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            statusMessage = "已删除「\(rule.title)」"
            errorMessage = nil
            loadData()
        } catch {
            errorMessage = recurringErrorMessage(error)
        }
    }
}

// MARK: - Editor Context & Sheet

private enum RecurringRuleEditorContext: Identifiable {
    case create(ledgerID: UUID)
    case createFromCandidate(ledgerID: UUID, candidate: DetectedSubscriptionCandidate)
    case edit(rule: RecurringRule)

    var id: String {
        switch self {
        case .create(let ledgerID): "create-\(ledgerID.uuidString)"
        case .createFromCandidate(let ledgerID, let candidate): "candidate-\(ledgerID.uuidString)-\(candidate.id)"
        case .edit(let rule): "edit-\(rule.id.uuidString)"
        }
    }

    var ledgerID: UUID {
        switch self {
        case .create(let ledgerID), .createFromCandidate(let ledgerID, _): ledgerID
        case .edit(let rule): rule.ledgerID
        }
    }

    var navigationTitle: String {
        switch self {
        case .create: "新建固定账单"
        case .createFromCandidate: "转为固定账单"
        case .edit: "编辑固定账单"
        }
    }

    var successMessage: String {
        switch self {
        case .create: "已创建固定账单规则"
        case .createFromCandidate: "已将疑似订阅转为固定账单"
        case .edit: "已更新固定账单规则"
        }
    }

    var existingRule: RecurringRule? {
        if case .edit(let rule) = self { return rule }
        return nil
    }
}

private struct RecurringRuleEditorSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let context: RecurringRuleEditorContext
    let defaultCurrencyCode: String
    let eligibleAccounts: [Account]
    let categories: [LedgerCore.Category]
    let onSaved: () -> Void

    @State private var title: String
    @State private var kind: RecurringRuleKind
    @State private var amountText: String
    @State private var frequency: RecurringFrequency
    @State private var intervalCount: Int
    @State private var nextDueDate: Date
    @State private var selectedAccountID: UUID?
    @State private var selectedCounterpartyAccountID: UUID?
    @State private var selectedCategoryID: UUID?
    @State private var isActive: Bool
    @State private var note: String
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(
        context: RecurringRuleEditorContext,
        defaultCurrencyCode: String,
        eligibleAccounts: [Account],
        categories: [LedgerCore.Category],
        onSaved: @escaping () -> Void
    ) {
        self.context = context
        self.defaultCurrencyCode = defaultCurrencyCode
        self.eligibleAccounts = eligibleAccounts
        self.categories = categories
        self.onSaved = onSaved

        let eligibleIDs = Set(eligibleAccounts.map(\.id))
        let expenseCategoryIDs = Set(categories.filter { $0.direction == .expense }.map(\.id))
        let calendar = Calendar(identifier: .gregorian)

        switch context {
        case .create:
            _title = State(initialValue: "")
            _kind = State(initialValue: .expense)
            _amountText = State(initialValue: "")
            _frequency = State(initialValue: .monthly)
            _intervalCount = State(initialValue: 1)
            _nextDueDate = State(initialValue: calendar.startOfDay(for: Date()))
            _selectedAccountID = State(initialValue: eligibleAccounts.first?.id)
            _selectedCounterpartyAccountID = State(initialValue: nil)
            _selectedCategoryID = State(initialValue: nil)
            _isActive = State(initialValue: true)
            _note = State(initialValue: "")

        case .createFromCandidate(_, let candidate):
            _title = State(initialValue: candidate.merchantDisplay)
            _kind = State(initialValue: .expense)
            _amountText = State(initialValue: plainMinorString(candidate.medianAmountMinor))
            _frequency = State(initialValue: candidate.suggestedFrequency)
            _intervalCount = State(initialValue: 1)
            _nextDueDate = State(initialValue: Date(timeIntervalSince1970: TimeInterval(candidate.estimatedNextDueAt) / 1000.0))
            let accountID = eligibleIDs.contains(candidate.suggestedAccountID)
                ? candidate.suggestedAccountID
                : nil
            _selectedAccountID = State(initialValue: accountID)
            _selectedCounterpartyAccountID = State(initialValue: nil)
            let categoryID = candidate.suggestedCategoryID.flatMap { expenseCategoryIDs.contains($0) ? $0 : nil }
            _selectedCategoryID = State(initialValue: categoryID)
            _isActive = State(initialValue: true)
            _note = State(initialValue: "")

        case .edit(let rule):
            _title = State(initialValue: rule.title)
            _kind = State(initialValue: rule.kind)
            _amountText = State(initialValue: plainMinorString(rule.amountMinor))
            _frequency = State(initialValue: rule.frequency)
            _intervalCount = State(initialValue: max(1, rule.intervalCount))
            _nextDueDate = State(initialValue: Date(timeIntervalSince1970: TimeInterval(rule.nextDueAt) / 1000.0))
            _selectedAccountID = State(initialValue: eligibleIDs.contains(rule.accountID) ? rule.accountID : nil)
            let counterparty = rule.counterpartyAccountID.flatMap { eligibleIDs.contains($0) ? $0 : nil }
            _selectedCounterpartyAccountID = State(initialValue: counterparty)
            _selectedCategoryID = State(initialValue: rule.categoryID)
            _isActive = State(initialValue: rule.isActive)
            _note = State(initialValue: rule.note ?? "")
        }
    }

    private var availableKinds: [RecurringRuleKind] {
        if context.existingRule?.kind == .salaryCredit {
            return [.expense, .income, .transfer, .salaryCredit]
        }
        return [.expense, .income, .transfer]
    }

    private var selectedAccountCurrencyCode: String {
        if let selectedAccountID,
           let account = eligibleAccounts.first(where: { $0.id == selectedAccountID }) {
            return account.currencyCode
        }
        return defaultCurrencyCode
    }

    private var filteredCategories: [LedgerCore.Category] {
        switch kind {
        case .expense:
            categories.filter { $0.direction == .expense }
        case .income, .salaryCredit:
            categories.filter { $0.direction == .income }
        case .transfer:
            []
        }
    }

    private var counterpartyCandidates: [Account] {
        eligibleAccounts.filter { $0.id != selectedAccountID }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("如 房租 / iCloud+ / 宽带费", text: $title)

                    Picker("类型", selection: $kind) {
                        ForEach(availableKinds, id: \.self) { option in
                            Text(option.displayLabel).tag(option)
                        }
                    }
                    .onChange(of: kind) { _, newKind in
                        handleKindChange(newKind)
                    }

                    HStack {
                        Text("金额（\(selectedAccountCurrencyCode)）")
                        Spacer()
                        TextField("如 199.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 140)
                    }
                } header: {
                    Text("基本信息")
                } footer: {
                    if kind == .salaryCredit {
                        Text("工资入账规则仅用于提醒，不支持「立即入账」自动生成交易。")
                    }
                }

                Section("周期与日期") {
                    Picker("重复频率", selection: $frequency) {
                        ForEach(RecurringFrequency.allCases, id: \.self) { freq in
                            Text(freq.displayLabel).tag(freq)
                        }
                    }

                    Stepper(value: $intervalCount, in: 1...365) {
                        HStack {
                            Text("间隔")
                            Spacer()
                            Text(frequency.intervalLabel(count: intervalCount))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }

                    DatePicker("下次到期日", selection: $nextDueDate, displayedComponents: .date)
                }

                Section {
                    if eligibleAccounts.isEmpty {
                        Text("当前账本没有可用的非归档账户，请先在「资产」中添加账户。")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    } else {
                        Picker(kind == .transfer ? "转出账户" : "账户", selection: $selectedAccountID) {
                            Text("请选择账户").tag(UUID?.none)
                            ForEach(eligibleAccounts) { account in
                                Text(account.name).tag(UUID?.some(account.id))
                            }
                        }
                        .onChange(of: selectedAccountID) { _, newAccountID in
                            if kind == .transfer, selectedCounterpartyAccountID == newAccountID {
                                selectedCounterpartyAccountID = eligibleAccounts.first(where: { $0.id != newAccountID })?.id
                            }
                        }

                        if kind == .transfer {
                            Picker("转入账户", selection: $selectedCounterpartyAccountID) {
                                Text("请选择转入账户").tag(UUID?.none)
                                ForEach(counterpartyCandidates) { account in
                                    Text(account.name).tag(UUID?.some(account.id))
                                }
                            }
                            if counterpartyCandidates.isEmpty {
                                Text("转账规则至少需要 2 个可用的非归档账户。")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        } else {
                            Picker("分类", selection: $selectedCategoryID) {
                                Text("未分类").tag(UUID?.none)
                                ForEach(filteredCategories) { category in
                                    Text(category.name).tag(UUID?.some(category.id))
                                }
                            }
                        }
                    }
                } header: {
                    Text(kind == .transfer ? "账户流转" : "账户与分类")
                } footer: {
                    if case .createFromCandidate = context, selectedAccountID == nil {
                        Text("原识别账户已归档或不可用，请重新选择一个可用账户并核对币种与金额。")
                    } else if context.existingRule != nil && selectedAccountID == nil {
                        Text("原关联账户已归档或不可用，请重新选择一个可用账户。")
                    }
                }

                Section("状态与备注") {
                    Toggle("启用此规则", isOn: $isActive)
                    TextField("备注（选填）", text: $note, axis: .vertical)
                        .lineLimit(1...3)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(context.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(isSaving || eligibleAccounts.isEmpty)
                }
            }
            .onChange(of: environment.activeLedgerID) { _, newLedgerID in
                if newLedgerID != context.ledgerID {
                    dismiss()
                }
            }
        }
    }

    private func handleKindChange(_ newKind: RecurringRuleKind) {
        if newKind == .transfer {
            selectedCategoryID = nil
            if selectedCounterpartyAccountID == nil || selectedCounterpartyAccountID == selectedAccountID {
                selectedCounterpartyAccountID = eligibleAccounts.first(where: { $0.id != selectedAccountID })?.id
            }
        } else {
            selectedCounterpartyAccountID = nil
            let validIDs = Set(filteredCategories.map(\.id))
            if let current = selectedCategoryID, !validIDs.contains(current) {
                selectedCategoryID = nil
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        guard environment.activeLedgerID == context.ledgerID else {
            errorMessage = "当前账本已切换，请关闭后重新操作"
            return
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            errorMessage = "请输入固定账单标题"
            return
        }

        let trimmedAmount = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAmount.isEmpty else {
            errorMessage = "请输入金额"
            return
        }

        let amountMinor: Int64
        do {
            amountMinor = try Money.parseMinorUnits(trimmedAmount)
        } catch {
            errorMessage = recurringErrorMessage(error)
            return
        }
        guard amountMinor > 0 else {
            errorMessage = "金额必须大于 0"
            return
        }

        guard let accountID = selectedAccountID,
              eligibleAccounts.contains(where: { $0.id == accountID }) else {
            errorMessage = "请选择一个可用的账户"
            return
        }

        let counterpartyID: UUID?
        let categoryID: UUID?
        if kind == .transfer {
            guard let targetID = selectedCounterpartyAccountID,
                  targetID != accountID,
                  eligibleAccounts.contains(where: { $0.id == targetID }) else {
                errorMessage = "转账规则必须选择与转出账户不同的转入账户"
                return
            }
            counterpartyID = targetID
            categoryID = nil
        } else {
            counterpartyID = nil
            if let selectedCategoryID {
                guard filteredCategories.contains(where: { $0.id == selectedCategoryID }) else {
                    errorMessage = "所选分类与规则方向不匹配，请重新选择"
                    return
                }
                categoryID = selectedCategoryID
            } else {
                categoryID = nil
            }
        }

        let nextDueAtMs = Int64((nextDueDate.timeIntervalSince1970 * 1000).rounded())
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNote = trimmedNote.isEmpty ? nil : trimmedNote

        isSaving = true
        defer { isSaving = false }

        do {
            if let existing = context.existingRule {
                _ = try environment.recurringRuleRepository.updateRule(
                    UpdateRecurringRuleInput(
                        id: existing.id,
                        title: trimmedTitle,
                        kind: kind,
                        frequency: frequency,
                        intervalCount: intervalCount,
                        nextDueAt: nextDueAtMs,
                        amountMinor: amountMinor,
                        accountID: accountID,
                        counterpartyAccountID: counterpartyID,
                        categoryID: categoryID,
                        autoPost: existing.autoPost,
                        isActive: isActive,
                        note: normalizedNote,
                        actorID: environment.localUserID
                    )
                )
            } else {
                _ = try environment.recurringRuleRepository.createRule(
                    CreateRecurringRuleInput(
                        ledgerID: context.ledgerID,
                        title: trimmedTitle,
                        kind: kind,
                        frequency: frequency,
                        intervalCount: intervalCount,
                        nextDueAt: nextDueAtMs,
                        amountMinor: amountMinor,
                        accountID: accountID,
                        counterpartyAccountID: counterpartyID,
                        categoryID: categoryID,
                        autoPost: false,
                        isActive: isActive,
                        note: normalizedNote,
                        actorID: environment.localUserID
                    )
                )
            }
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = recurringErrorMessage(error)
        }
    }
}

// MARK: - Formatting Helpers

private extension RecurringFrequency {
    var displayLabel: String {
        switch self {
        case .daily: "每天"
        case .weekly: "每周"
        case .monthly: "每月"
        case .yearly: "每年"
        }
    }

    var shortCadenceLabel: String {
        switch self {
        case .daily: "每日"
        case .weekly: "每周"
        case .monthly: "每月"
        case .yearly: "每年"
        }
    }

    func intervalLabel(count: Int) -> String {
        guard count > 1 else { return displayLabel }
        switch self {
        case .daily: return "每 \(count) 天"
        case .weekly: return "每 \(count) 周"
        case .monthly: return "每 \(count) 个月"
        case .yearly: return "每 \(count) 年"
        }
    }
}

private extension RecurringRuleKind {
    var displayLabel: String {
        switch self {
        case .expense: "支出"
        case .income: "收入"
        case .transfer: "转账"
        case .salaryCredit: "工资入账（仅提醒）"
        }
    }
}

@MainActor
private func recurringErrorMessage(_ error: Error) -> String {
    if let recurringError = error as? RecurringRepositoryError {
        switch recurringError {
        case .invalidTitle: return "请输入固定账单标题"
        case .invalidAmount: return "金额必须大于 0"
        case .invalidIntervalCount: return "重复间隔必须大于或等于 1"
        case .ledgerNotFound: return "未找到指定账本"
        case .ruleNotFound: return "未找到该固定账单规则，可能已被删除"
        case .ruleInactive: return "该规则已暂停，启用后再入账"
        case .accountNotFound: return "关联账户不存在"
        case .accountArchived: return "关联账户已归档，请先更换为可用账户"
        case .receivableAccountNotAllowed: return "系统待报销账户不能用于固定账单"
        case .categoryNotFound: return "关联分类不存在"
        case .categoryDirectionMismatch: return "分类方向与规则类型不匹配"
        case .crossLedgerReference: return "不能跨账本引用账户或分类"
        case .transferRequiresDistinctCounterparty: return "转账规则必须选择两个不同的账户"
        case .unexpectedCounterpartyAccount: return "非转账规则不能设置转入账户"
        case .unexpectedCategoryForTransfer: return "转账规则不能绑定收支分类"
        case .unsupportedAutoPostKind: return "该类型规则不支持自动入账"
        case .invalidCalendarCalculation: return "日期计算失败，请调整到期日或周期"
        }
    }
    return friendlyAppError(error)
}
