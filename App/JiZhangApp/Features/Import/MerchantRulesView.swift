import LedgerCore
import SwiftUI

struct MerchantRulesView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    private enum DirectionFilter: String, CaseIterable, Identifiable {
        case all
        case expense
        case income

        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "全部"
            case .expense: "支出"
            case .income: "收入"
            }
        }
    }

    private struct RuleFormContext: Identifiable {
        let id = UUID()
        let editingRule: MerchantCategoryRule?
    }

    @State private var rules: [MerchantCategoryRule] = []
    @State private var categoriesByID: [UUID: LedgerCore.Category] = [:]
    @State private var categories: [LedgerCore.Category] = []
    @State private var accounts: [Account] = []
    @State private var accountsByID: [UUID: Account] = [:]

    @State private var searchText = ""
    @State private var directionFilter: DirectionFilter = .all
    @State private var formContext: RuleFormContext?
    @State private var pendingDeleteRule: MerchantCategoryRule?
    @State private var errorMessage: String?

    private var filteredRules: [MerchantCategoryRule] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rules.filter { rule in
            let category = categoriesByID[rule.targetCategoryID]
            switch directionFilter {
            case .all:
                break
            case .expense:
                if category?.direction != .expense { return false }
            case .income:
                if category?.direction != .income { return false }
            }
            guard !query.isEmpty else { return true }
            if rule.pattern.lowercased().contains(query) { return true }
            if category?.name.lowercased().contains(query) == true { return true }
            if let accountID = rule.defaultAccountID,
               accountsByID[accountID]?.name.lowercased().contains(query) == true {
                return true
            }
            return false
        }
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 12) {
                    directionFilterBar

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if filteredRules.isEmpty {
                        ContentUnavailableView(
                            rules.isEmpty ? "暂无归类规则" : "没有匹配的规则",
                            systemImage: "wand.and.stars",
                            description: Text(rules.isEmpty ? "点击右上角「+」新增规则，或在导入账单时自动学习。" : "请尝试调整搜索词或收支筛选条件。")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .cardContainerStyle(padding: 12, cornerRadius: 24)
                    } else {
                        GlassSectionHeader(
                            title: "优先级：精确 > 正则 > 包含 · 按权重与命中排序",
                            trailing: "\(filteredRules.count) 条",
                            trailingMonospaced: true
                        )

                        ForEach(filteredRules) { rule in
                            ruleCard(rule)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("商户归类规则")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索关键词、分类或账户")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    formContext = RuleFormContext(editingRule: nil)
                } label: {
                    Label("新增规则", systemImage: "plus")
                }
            }
        }
        .sheet(item: $formContext) { context in
            MerchantRuleFormSheet(
                ledgerID: environment.activeLedgerID,
                categories: categories,
                accounts: accounts,
                editingRule: context.editingRule
            ) {
                loadData()
            }
        }
        .alert(
            "确认删除规则",
            isPresented: Binding(
                get: { pendingDeleteRule != nil },
                set: { if !$0 { pendingDeleteRule = nil } }
            ),
            presenting: pendingDeleteRule
        ) { rule in
            Button("取消", role: .cancel) {
                pendingDeleteRule = nil
            }
            Button("删除", role: .destructive) {
                pendingDeleteRule = nil
                deleteRule(rule)
            }
        } message: { rule in
            Text("删除匹配规则「\(rule.pattern)」后，后续导入将不再自动套用此分类。")
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            loadData()
        }
    }

    private var directionFilterBar: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(DirectionFilter.allCases) { filter in
                    let isSelected = directionFilter == filter
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            directionFilter = filter
                        }
                    } label: {
                        Text(filter.title)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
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

    private func ruleCard(_ rule: MerchantCategoryRule) -> some View {
        let category = categoriesByID[rule.targetCategoryID]
        let categoryTint = LedgerTheme.color(for: category?.colorToken)
        let matchTint = rule.matchType.tintColor

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(rule.matchType.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(matchTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(matchTint.opacity(0.14)))

                Text(rule.pattern)
                    .font(rule.matchType == .regex ? .system(.subheadline, design: .monospaced).weight(.semibold) : .subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Spacer(minLength: 4)

                Button {
                    formContext = RuleFormContext(editingRule: rule)
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("编辑规则 \(rule.pattern)")

                Button {
                    pendingDeleteRule = rule
                } label: {
                    Image(systemName: "trash")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除规则 \(rule.pattern)")
            }

            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: category?.icon ?? "tag.fill")
                        .font(.caption2)
                        .foregroundStyle(categoryTint)
                    Text(category?.name ?? "已删除分类")
                        .font(.caption.weight(.medium))
                    if let dir = category?.direction {
                        Text(dir == .expense ? "支出" : "收入")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(categoryTint.opacity(0.12)))

                if let defaultAccountID = rule.defaultAccountID,
                   let account = accountsByID[defaultAccountID] {
                    Label(account.name, systemImage: account.icon)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))
                }

                if let defaultIntent = rule.defaultSpendIntent {
                    Text(defaultIntent.displayName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                }

                Spacer(minLength: 0)

                Text("权重 \(rule.manualWeight) · 命中 \(rule.hitCount)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 20)
    }

    private func loadData() {
        do {
            let ledgerID = environment.activeLedgerID
            rules = try environment.merchantRuleRepository.listRules(ledgerID: ledgerID)
            categories = try environment.ledgerRepository.listCategories(ledgerID: ledgerID)
            categoriesByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
            let balances = try environment.accountRepository.listAccountBalances(ledgerID: ledgerID)
            accounts = balances.map(\.account).filter { $0.type != .receivable }
            accountsByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
            errorMessage = nil
        } catch {
            errorMessage = friendlyImportError(error)
        }
    }

    private func deleteRule(_ rule: MerchantCategoryRule) {
        do {
            try environment.merchantRuleRepository.softDeleteRule(id: rule.id)
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = friendlyImportError(error)
        }
    }
}

private struct MerchantRuleFormSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let categories: [LedgerCore.Category]
    let accounts: [Account]
    let editingRule: MerchantCategoryRule?
    let onSaved: () -> Void

    @State private var pattern: String
    @State private var matchType: MerchantRuleMatchType
    @State private var direction: CategoryDirection
    @State private var targetCategoryID: UUID?
    @State private var defaultAccountID: UUID?
    @State private var defaultSpendIntent: SpendIntent?
    @State private var manualWeight: Int
    @State private var errorMessage: String?

    init(
        ledgerID: UUID,
        categories: [LedgerCore.Category],
        accounts: [Account],
        editingRule: MerchantCategoryRule?,
        onSaved: @escaping () -> Void
    ) {
        self.ledgerID = ledgerID
        self.categories = categories
        self.accounts = accounts
        self.editingRule = editingRule
        self.onSaved = onSaved

        let initialDirection = editingRule.flatMap { rule in
            categories.first(where: { $0.id == rule.targetCategoryID })?.direction
        } ?? .expense
        let initialCategory = editingRule?.targetCategoryID
            ?? categories.first(where: { $0.direction == initialDirection })?.id

        _pattern = State(initialValue: editingRule?.pattern ?? "")
        _matchType = State(initialValue: editingRule?.matchType ?? .contains)
        _direction = State(initialValue: initialDirection)
        _targetCategoryID = State(initialValue: initialCategory)
        _defaultAccountID = State(initialValue: editingRule?.defaultAccountID)
        _defaultSpendIntent = State(initialValue: editingRule?.defaultSpendIntent)
        _manualWeight = State(initialValue: max(1, editingRule?.manualWeight ?? 1))
    }

    private var orderedCategories: [LedgerCore.Category] {
        orderedLedgerCategories(categories.filter { $0.direction == direction })
    }

    private var isRegexInvalid: Bool {
        guard matchType == .regex else { return false }
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return (try? NSRegularExpression(pattern: trimmed, options: [.caseInsensitive])) == nil
    }

    private var canSave: Bool {
        !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && targetCategoryID != nil
            && !isRegexInvalid
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    VStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("匹配方式")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)

                            GlassEffectContainer(spacing: 8) {
                                HStack(spacing: 8) {
                                    ForEach([MerchantRuleMatchType.exact, .regex, .contains], id: \.self) { type in
                                        let isSelected = matchType == type
                                        Button {
                                            withAnimation(.snappy(duration: 0.2)) {
                                                matchType = type
                                            }
                                        } label: {
                                            Text(type.displayName)
                                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                                .foregroundStyle(isSelected ? .white : .primary)
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 32)
                                                .background(
                                                    Capsule().fill(isSelected ? type.tintColor.opacity(0.92) : .clear)
                                                )
                                                .contentShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .glassEffect(
                                            isSelected ? .regular.tint(type.tintColor).interactive() : .regular.interactive(),
                                            in: .capsule
                                        )
                                    }
                                }
                            }

                            TextField(
                                matchType == .regex ? "正则示例：^(星巴克|瑞幸)" : "输入商户名或关键词，如：星巴克",
                                text: $pattern
                            )
                            .font(matchType == .regex ? .system(.subheadline, design: .monospaced) : .subheadline)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
                            )

                            if isRegexInvalid {
                                Text("正则表达式语法无效，请检查括号或转义字符。")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                        .cardContainerStyle(padding: 16, cornerRadius: 22)

                        VStack(spacing: 0) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("收支方向")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                GlassEffectContainer(spacing: 8) {
                                    HStack(spacing: 8) {
                                        ForEach([CategoryDirection.expense, .income], id: \.self) { dir in
                                            let isSelected = direction == dir
                                            Button {
                                                direction = dir
                                                if !orderedCategories.contains(where: { $0.id == targetCategoryID }) {
                                                    targetCategoryID = orderedCategories.first?.id
                                                }
                                            } label: {
                                                Text(dir == .expense ? "支出" : "收入")
                                                    .font(.caption.weight(isSelected ? .semibold : .medium))
                                                    .foregroundStyle(isSelected ? .white : .primary)
                                                    .frame(maxWidth: .infinity)
                                                    .frame(height: 32)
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
                            .padding(14)

                            Divider().padding(.leading, 14).opacity(0.55)

                            HStack {
                                Text("目标分类 *")
                                    .font(.subheadline)
                                Spacer()
                                Picker("目标分类", selection: $targetCategoryID) {
                                    Text("请选择").tag(UUID?.none)
                                    ForEach(orderedCategories) { cat in
                                        Text(cat.parentID == nil ? cat.name : "  └ \(cat.name)")
                                            .tag(UUID?.some(cat.id))
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 46)

                            Divider().padding(.leading, 14).opacity(0.55)

                            HStack {
                                Text("默认账户")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker("默认账户", selection: $defaultAccountID) {
                                    Text("不指定").tag(UUID?.none)
                                    ForEach(accounts) { account in
                                        Text(account.name).tag(UUID?.some(account.id))
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 46)

                            if direction == .expense {
                                Divider().padding(.leading, 14).opacity(0.55)

                                HStack {
                                    Text("默认消费意图")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Picker("默认消费意图", selection: $defaultSpendIntent) {
                                        Text("不指定").tag(SpendIntent?.none)
                                        ForEach(SpendIntent.allCases, id: \.self) { intent in
                                            Text(intent.displayName).tag(SpendIntent?.some(intent))
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.menu)
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 46)
                            }

                            Divider().padding(.leading, 14).opacity(0.55)

                            Stepper(value: $manualWeight, in: 1...99) {
                                HStack {
                                    Text("优先级权重")
                                        .font(.subheadline)
                                    Spacer()
                                    Text("\(manualWeight)")
                                        .font(.subheadline.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 46)
                        }
                        .cardContainerStyle(padding: 0, cornerRadius: 22)

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                        }

                        Text("规则仅保存在本机，不会上传或写入共享账本同步队列。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle(editingRule == nil ? "新增归类规则" : "编辑归类规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
        }
    }

    private func save() {
        guard let targetCategoryID else { return }
        do {
            _ = try environment.merchantRuleRepository.upsertRule(
                id: editingRule?.id,
                ledgerID: ledgerID,
                pattern: pattern,
                matchType: matchType,
                targetCategoryID: targetCategoryID,
                defaultAccountID: defaultAccountID,
                defaultSpendIntent: direction == .expense ? defaultSpendIntent : nil,
                manualWeight: manualWeight
            )
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = friendlyImportError(error)
        }
    }
}

private extension MerchantRuleMatchType {
    var displayName: String {
        switch self {
        case .exact: "精确"
        case .regex: "正则"
        case .contains: "包含"
        }
    }

    var tintColor: Color {
        switch self {
        case .exact: .blue
        case .regex: .indigo
        case .contains: .teal
        }
    }
}
