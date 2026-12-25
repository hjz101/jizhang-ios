import LedgerCore
import SwiftUI

struct CoolingWishlistView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeLedger: Ledger?
    @State private var items: [CoolingWishlistItem] = []
    @State private var summary: CoolingWishlistSummary = CoolingWishlistSummary()
    @State private var accounts: [Account] = []
    @State private var categories: [LedgerCore.Category] = []
    @State private var lifeRate: LifeHoursReferenceRate?
    @State private var showAddSheet = false
    @State private var buyingItem: CoolingWishlistItem?
    @State private var transferToGoalItem: CoolingWishlistItem?
    @State private var activeSavingGoals: [SavingGoal] = []
    @State private var hapticTrigger: Int = 0
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    private var coolingItems: [CoolingWishlistItem] {
        items.filter { $0.status == .cooling }
    }

    private var resolvedItems: [CoolingWishlistItem] {
        items
            .filter { $0.status != .cooling }
            .sorted { ($0.resolvedAt ?? $0.updatedAt) > ($1.resolvedAt ?? $1.updatedAt) }
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    heroSavingsCard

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

                    coolingListCard

                    if !resolvedItems.isEmpty {
                        resolvedHistoryCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("72h 冷静心愿单")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新增冷静心愿")
            }
        }
        .sheet(isPresented: $showAddSheet) {
            AddCoolingWishSheet(
                ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                currencyCode: currencyCode,
                categories: categories
            ) {
                hapticTrigger &+= 1
                statusBanner = "已加入冷静倒计时，过几天再看还想不想要"
                loadData()
            }
        }
        .sheet(item: $buyingItem) { item in
            ConvertWishToExpenseSheet(
                item: item,
                accounts: accounts,
                categories: categories
            ) {
                hapticTrigger &+= 1
                statusBanner = "已转为真实支出：\(item.title)"
                loadData()
            }
        }
        .confirmationDialog(
            "把省下的钱转入哪个攒钱罐？",
            isPresented: Binding(
                get: { transferToGoalItem != nil },
                set: { if !$0 { transferToGoalItem = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let item = transferToGoalItem {
                ForEach(activeSavingGoals) { goal in
                    Button("转入「\(goal.title)」(+\(Money.format(item.amountMinor, currencyCode: item.currencyCode)))") {
                        transferAvoidedToGoal(item: item, goal: goal)
                    }
                }
            }
            Button("暂不转入", role: .cancel) {
                transferToGoalItem = nil
            }
        } message: {
            if let item = transferToGoalItem {
                Text("已成功拔草「\(item.title)」，省下 \(Money.format(item.amountMinor, currencyCode: item.currencyCode))。可立即记入你的攒钱罐作为正反馈。")
            }
        }
        .sensoryFeedback(.success, trigger: hapticTrigger)
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            loadData()
        }
    }

    private var heroSavingsCard: some View {
        let savedLifeText: String? = lifeRate.flatMap {
            guard summary.avoidedTotalMinor > 0 else { return nil }
            return LifeHoursFormatter.compactLabel(
                amountMinor: summary.avoidedTotalMinor,
                hourlyRateMinor: $0.hourlyRateMinor,
                dailyStandardMinutes: $0.dailyStandardMinutes
            )
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("累计拔草省下")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.84))
                Spacer()
                Button {
                    showAddSheet = true
                } label: {
                    Label("先冷静一下", systemImage: "snowflake")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.22)))
                }
                .buttonStyle(.plain)
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(environment.maskedMoney(summary.avoidedTotalMinor, currencyCode: currencyCode))
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if let savedLifeText, !environment.isPrivacyMaskEnabled {
                    Text("≈ 省下 \(savedLifeText)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(hex: 0xBBF7D0))
                }
            }

            Rectangle().fill(Color.white.opacity(0.22)).frame(height: 0.75)

            HStack {
                heroMiniMetric(title: "冷静中", value: "\(summary.coolingCount) 件")
                Spacer()
                heroMiniMetric(title: "已拔草", value: "\(summary.avoidedCount) 件")
                Spacer()
                heroMiniMetric(title: "最终购入", value: "\(summary.purchasedCount) 件", alignment: .trailing)
            }
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 24)
    }

    private func heroMiniMetric(title: String, value: String, alignment: HorizontalAlignment = .leading) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(Color.white.opacity(0.76))
            Text(value)
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
    }

    private var coolingListCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("冷静倒计时清单", systemImage: "hourglass")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(coolingItems.count) 件")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if coolingItems.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("想买非刚需大件前，先放这里冻 72 小时")
                        .font(.subheadline.weight(.semibold))
                    Text("三天后如果已经不想买了，点「拔草省下了」就会累计进你的省钱战绩；如果依然真香，一键转成支出流水。")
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
                ForEach(coolingItems) { item in
                    coolingItemRow(item, nowMs: nowMs)
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func coolingItemRow(_ item: CoolingWishlistItem, nowMs: Int64) -> some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let totalSpan = max(Int64(1), item.unlockAt - item.createdAt)
        let elapsed = max(Int64(0), min(totalSpan, nowMs - item.createdAt))
        let progress = CGFloat(Double(elapsed) / Double(totalSpan))
        let isReady = item.unlockAt <= nowMs
        let remainingHours = max(0, Int((item.unlockAt - nowMs + 3_599_999) / 3_600_000))
        let lifeLabel: String? = lifeRate.flatMap {
            LifeHoursFormatter.compactLabel(
                amountMinor: item.amountMinor,
                hourlyRateMinor: $0.hourlyRateMinor,
                dailyStandardMinutes: $0.dailyStandardMinutes
            )
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(isReady ? "冷静期已满 · 可做决定" : "还需冷静约 \(remainingHours) 小时")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isReady ? incomeColor : accent)
                        if let note = item.note, !note.isEmpty {
                            Text("· \(note)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(environment.maskedMoney(item.amountMinor, currencyCode: item.currencyCode))
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                    if let lifeLabel, !environment.isPrivacyMaskEnabled {
                        Text("≈ \(lifeLabel)")
                            .font(.caption2.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.orange)
                    }
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)).frame(height: 6)
                    Capsule()
                        .fill(isReady ? incomeColor : accent)
                        .frame(width: max(geo.size.width * progress, 6), height: 6)
                }
            }
            .frame(height: 6)

            HStack(spacing: 8) {
                Button {
                    markAvoided(item)
                } label: {
                    Label("拔草省下了", systemImage: "checkmark.shield.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(incomeColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(Capsule().fill(incomeColor.opacity(colorScheme == .dark ? 0.22 : 0.12)))
                }
                .buttonStyle(.plain)

                Button {
                    buyingItem = item
                } label: {
                    Label("还是买了", systemImage: "bag.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(Capsule().fill(accent.opacity(colorScheme == .dark ? 0.22 : 0.12)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.035))
        )
    }

    private var resolvedHistoryCard: some View {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            Label("历史决策记录", systemImage: "clock.arrow.circlepath")
                .font(.subheadline.weight(.semibold))

            ForEach(resolvedItems.prefix(20)) { item in
                let avoided = item.status == .avoided
                HStack(spacing: 10) {
                    Image(systemName: avoided ? "checkmark.seal.fill" : "bag.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(avoided ? incomeColor : .secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill((avoided ? incomeColor : Color.secondary).opacity(0.14)))

                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text(avoided ? "成功拔草 · 省下冲动支出" : "冷静后购入 · 已记入账本")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(environment.maskedMoney(item.amountMinor, currencyCode: item.currencyCode))
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(avoided ? incomeColor : .secondary)
                }
                .padding(.vertical, 2)
                .contextMenu {
                    if avoided && !activeSavingGoals.isEmpty {
                        Button {
                            transferToGoalItem = item
                        } label: {
                            Label("转入攒钱罐", systemImage: "banknote.fill")
                        }
                    }
                    Button(role: .destructive) {
                        deleteItem(item)
                    } label: {
                        Label("删除记录", systemImage: "trash")
                    }
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func markAvoided(_ item: CoolingWishlistItem) {
        do {
            _ = try environment.coolingWishlistRepository.markAvoided(id: item.id)
            hapticTrigger &+= 1
            statusBanner = "漂亮！成功拔草「\(item.title)」，省下 \(Money.format(item.amountMinor, currencyCode: item.currencyCode))"
            errorMessage = nil
            environment.notifyMutation()
            loadData()
            if !activeSavingGoals.isEmpty {
                transferToGoalItem = item
            }
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func transferAvoidedToGoal(item: CoolingWishlistItem, goal: SavingGoal) {
        do {
            _ = try environment.savingGoalRepository.recordContribution(
                goalID: goal.id,
                amountMinor: item.amountMinor,
                sourceWishlistItemID: item.id,
                note: "拔草「\(item.title)」转入"
            )
            hapticTrigger &+= 1
            statusBanner = "已将拔草省下的 \(Money.format(item.amountMinor, currencyCode: item.currencyCode)) 转入攒钱罐「\(goal.title)」！"
            transferToGoalItem = nil
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func deleteItem(_ item: CoolingWishlistItem) {
        do {
            try environment.coolingWishlistRepository.deleteItem(id: item.id)
            environment.notifyMutation()
            loadData()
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

            items = try environment.coolingWishlistRepository.listItems(ledgerID: ledgerID)
            summary = try environment.coolingWishlistRepository.summary(ledgerID: ledgerID)
            accounts = try environment.accountRepository
                .listAccountBalances(ledgerID: ledgerID, includeArchived: false)
                .map(\.account)
                .filter { $0.type != .receivable }
            categories = try environment.ledgerRepository.listCategories(
                ledgerID: ledgerID,
                direction: .expense,
                includeDeleted: false
            )
            activeSavingGoals = (try? environment.savingGoalRepository.listGoals(ledgerID: ledgerID, includeArchived: false)) ?? []

            let now = Date()
            let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: now)
            if let y = comps.year, let m = comps.month {
                let dashboard = try? environment.lifeHoursService.computeDashboard(
                    ledgerID: ledgerID,
                    year: y,
                    month: m,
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
}

private struct AddCoolingWishSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let currencyCode: String
    let categories: [LedgerCore.Category]
    let onAdded: () -> Void

    @State private var title: String = ""
    @State private var amountText: String = ""
    @State private var coolingHours: Int = 72
    @State private var selectedCategoryID: UUID?
    @State private var note: String = ""
    @State private var errorMessage: String?

    private let hourOptions: [(Int, String)] = [
        (24, "24 小时"),
        (48, "48 小时"),
        (72, "72 小时（推荐）"),
        (168, "7 天")
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("想买什么") {
                    TextField("商品或事项名称，如：降噪耳机", text: $title)
                    HStack {
                        Text("预估价格（\(currencyCode)）")
                        Spacer()
                        TextField("如 899", text: $amountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 130)
                    }
                    Picker("冷静时长", selection: $coolingHours) {
                        ForEach(hourOptions, id: \.0) { hours, label in
                            Text(label).tag(hours)
                        }
                    }
                    Picker("分类（可选）", selection: $selectedCategoryID) {
                        Text("暂不选").tag(UUID?.none)
                        ForEach(categories) { cat in
                            Text(cat.name).tag(UUID?.some(cat.id))
                        }
                    }
                    TextField("备注（为什么想买，可选）", text: $note)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("加入冷静心愿单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始冷静") { save() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func save() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "请输入商品名称"
            return
        }
        guard let amountMinor = try? Money.parseMinorUnits(amountText.trimmingCharacters(in: .whitespacesAndNewlines)),
              amountMinor > 0 else {
            errorMessage = "请输入大于 0 的预估价格"
            return
        }
        do {
            _ = try environment.coolingWishlistRepository.addItem(
                ledgerID: ledgerID,
                title: trimmed,
                amountMinor: amountMinor,
                currencyCode: currencyCode,
                categoryID: selectedCategoryID,
                note: note.nonEmpty,
                coolingHours: coolingHours
            )
            environment.notifyMutation()
            onAdded()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}

private struct ConvertWishToExpenseSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let item: CoolingWishlistItem
    let accounts: [Account]
    let categories: [LedgerCore.Category]
    let onConverted: () -> Void

    @State private var selectedAccountID: UUID?
    @State private var selectedCategoryID: UUID?
    @State private var selectedIntent: SpendIntent = .joy
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("确认转为支出流水") {
                    HStack {
                        Text("商品")
                        Spacer()
                        Text(item.title).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("金额")
                        Spacer()
                        Text(Money.format(item.amountMinor, currencyCode: item.currencyCode))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                    Picker("付款账户", selection: $selectedAccountID) {
                        ForEach(accounts) { acc in
                            Text(acc.name).tag(UUID?.some(acc.id))
                        }
                    }
                    Picker("支出分类", selection: $selectedCategoryID) {
                        Text("不分类").tag(UUID?.none)
                        ForEach(categories) { cat in
                            Text(cat.name).tag(UUID?.some(cat.id))
                        }
                    }
                    Picker("消费意图", selection: $selectedIntent) {
                        ForEach(SpendIntent.allCases) { intent in
                            Text(intent.displayName).tag(intent)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).font(.footnote).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("转为真实支出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认入账") { convert() }
                        .fontWeight(.semibold)
                        .disabled(accounts.isEmpty)
                }
            }
            .onAppear {
                selectedAccountID = environment.lastUsedAccountID.flatMap { last in
                    accounts.contains(where: { $0.id == last }) ? last : nil
                } ?? accounts.first?.id
                selectedCategoryID = item.categoryID ?? categories.first?.id
            }
        }
    }

    private func convert() {
        guard let accountID = selectedAccountID else {
            errorMessage = "请先在资产页创建并选择付款账户"
            return
        }
        do {
            let result = try environment.coolingWishlistRepository.convertToExpense(
                id: item.id,
                accountID: accountID,
                categoryID: selectedCategoryID,
                spendIntent: selectedIntent,
                actorID: environment.localUserID
            )
            environment.lastUsedAccountID = accountID
            if (try? environment.spendReflectionRepository.enqueueIfEligible(
                transactionID: result.transaction.id,
                thresholdMinor: environment.reflectionThresholdMinor
            )) != nil {
                let env = environment
                Task {
                    await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: env)
                }
            }
            environment.notifyMutation()
            onConverted()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
