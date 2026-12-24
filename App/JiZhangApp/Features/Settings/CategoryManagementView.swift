import LedgerCore
import SwiftUI

struct CategoryManagementView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var direction: CategoryDirection = .expense
    @State private var categories: [LedgerCore.Category] = []
    @State private var formContext: CategoryFormContext?
    @State private var pendingDeleteCategory: LedgerCore.Category?
    @State private var deleteBlockedMessage: String?
    @State private var errorMessage: String?

    private struct CategoryFormContext: Identifiable {
        let id = UUID()
        let direction: CategoryDirection
        let initialParentID: UUID?
        let editingCategory: LedgerCore.Category?
        let editingHasChildren: Bool
    }

    private var rootCategories: [LedgerCore.Category] {
        categories.filter { $0.parentID == nil }
    }

    private func children(of parentID: UUID) -> [LedgerCore.Category] {
        categories.filter { $0.parentID == parentID }
    }

    private var orphanedCategories: [LedgerCore.Category] {
        let rootIDs = Set(rootCategories.map(\.id))
        return categories.filter { category in
            guard let parentID = category.parentID else { return false }
            return !rootIDs.contains(parentID)
        }
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    directionToggle

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if rootCategories.isEmpty && orphanedCategories.isEmpty {
                        ContentUnavailableView(
                            "暂无分类",
                            systemImage: "square.grid.2x2",
                            description: Text("轻点右上角「+」新增自定义分类。")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .cardContainerStyle(padding: 12, cornerRadius: 24)
                    } else {
                        ForEach(rootCategories) { root in
                            parentCategoryCard(root)
                        }

                        if !orphanedCategories.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                GlassSectionHeader(title: "其他子分类")
                                VStack(spacing: 0) {
                                    ForEach(Array(orphanedCategories.enumerated()), id: \.element.id) { index, child in
                                        categoryRow(child, isChild: false)
                                        if index < orphanedCategories.count - 1 {
                                            Divider().padding(.leading, 56).opacity(0.55)
                                        }
                                    }
                                }
                                .cardContainerStyle(padding: 0, cornerRadius: 22)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("分类管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    formContext = CategoryFormContext(
                        direction: direction,
                        initialParentID: nil,
                        editingCategory: nil,
                        editingHasChildren: false
                    )
                } label: {
                    Label("新增分类", systemImage: "plus")
                }
            }
        }
        .sheet(item: $formContext) { context in
            CategoryFormSheet(
                ledgerID: environment.activeLedgerID,
                direction: context.direction,
                parentCandidates: rootCategories.filter { $0.id != context.editingCategory?.id },
                initialParentID: context.initialParentID,
                editingCategory: context.editingCategory,
                editingHasChildren: context.editingHasChildren
            ) {
                loadCategories()
            }
        }
        .alert(
            "无法删除分类",
            isPresented: Binding(
                get: { deleteBlockedMessage != nil },
                set: { if !$0 { deleteBlockedMessage = nil } }
            )
        ) {
            Button("知道了", role: .cancel) {
                deleteBlockedMessage = nil
            }
        } message: {
            Text(deleteBlockedMessage ?? "")
        }
        .alert(
            "确认删除分类",
            isPresented: Binding(
                get: { pendingDeleteCategory != nil },
                set: { if !$0 { pendingDeleteCategory = nil } }
            ),
            presenting: pendingDeleteCategory
        ) { category in
            Button("取消", role: .cancel) {
                pendingDeleteCategory = nil
            }
            Button("删除", role: .destructive) {
                pendingDeleteCategory = nil
                deleteCategory(category)
            }
        } message: { category in
            Text("删除「\(category.name)」后，新增账单将不再显示该分类；历史账单仍保留原有名称。")
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)-\(direction.rawValue)") {
            loadCategories()
        }
    }

    private var directionToggle: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let options: [(CategoryDirection, String)] = [
            (.expense, "支出分类"),
            (.income, "收入分类")
        ]

        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(options, id: \.0) { item, title in
                    let isSelected = direction == item
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            direction = item
                        }
                    } label: {
                        Text(title)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(
                                Capsule()
                                    .fill(isSelected ? accent.opacity(0.92) : .clear)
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

    private func parentCategoryCard(_ parent: LedgerCore.Category) -> some View {
        let subItems = children(of: parent.id)
        return VStack(spacing: 0) {
            categoryRow(parent, isChild: false)

            ForEach(subItems) { child in
                Divider().padding(.leading, 56).opacity(0.5)
                categoryRow(child, isChild: true)
            }

            Divider().opacity(0.45)

            Button {
                formContext = CategoryFormContext(
                    direction: direction,
                    initialParentID: parent.id,
                    editingCategory: nil,
                    editingHasChildren: false
                )
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus.circle")
                        .font(.caption.weight(.semibold))
                    Text("添加子分类")
                        .font(.caption.weight(.semibold))
                    Spacer()
                }
                .foregroundStyle(environment.themeAccent.accentColor(for: colorScheme))
                .padding(.horizontal, 14)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .cardContainerStyle(padding: 0, cornerRadius: 22)
    }

    private func categoryRow(_ category: LedgerCore.Category, isChild: Bool) -> some View {
        let tint = LedgerTheme.color(for: category.colorToken)
        let hasChildren = !children(of: category.id).isEmpty

        return HStack(spacing: 12) {
            if isChild {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 10)
            }

            Image(systemName: category.icon)
                .font(.system(size: isChild ? 13 : 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: isChild ? 30 : 34, height: isChild ? 30 : 34)
                .background(
                    Circle().fill(tint.opacity(0.15))
                )

            HStack(spacing: 6) {
                Text(category.name)
                    .font(isChild ? .subheadline : .subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if category.isSystem {
                    Text("系统")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))
                }
            }

            Spacer()

            Button {
                formContext = CategoryFormContext(
                    direction: category.direction,
                    initialParentID: category.parentID,
                    editingCategory: category,
                    editingHasChildren: hasChildren
                )
            } label: {
                Image(systemName: "pencil")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑 \(category.name)")

            if !category.isSystem {
                Button {
                    if hasChildren {
                        deleteBlockedMessage = "「\(category.name)」下还有子分类，请先删除或移出所有子分类后再删除。"
                    } else {
                        pendingDeleteCategory = category
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除 \(category.name)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, isChild ? 9 : 11)
    }

    private func loadCategories() {
        do {
            categories = try environment.ledgerRepository.listCategories(
                ledgerID: environment.activeLedgerID,
                direction: direction
            )
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func deleteCategory(_ category: LedgerCore.Category) {
        do {
            try environment.ledgerRepository.softDeleteCategory(
                id: category.id,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            loadCategories()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}

private struct CategoryFormSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let direction: CategoryDirection
    let parentCandidates: [LedgerCore.Category]
    let editingCategory: LedgerCore.Category?
    let editingHasChildren: Bool
    let onSaved: () -> Void

    @State private var name: String
    @State private var parentID: UUID?
    @State private var selectedIcon: String
    @State private var selectedColorToken: String
    @State private var errorMessage: String?

    private static let curatedIcons: [String] = [
        "fork.knife", "cup.and.saucer.fill", "car.fill", "tram.fill",
        "bag.fill", "cart.fill", "house.fill", "bolt.fill",
        "wifi", "phone.fill", "cross.case.fill", "pills.fill",
        "gamecontroller.fill", "film.fill", "airplane", "gift.fill",
        "book.fill", "graduationcap.fill", "pawprint.fill", "dumbbell.fill",
        "banknote.fill", "star.fill", "briefcase.fill", "chart.line.uptrend.xyaxis"
    ]

    init(
        ledgerID: UUID,
        direction: CategoryDirection,
        parentCandidates: [LedgerCore.Category],
        initialParentID: UUID?,
        editingCategory: LedgerCore.Category?,
        editingHasChildren: Bool,
        onSaved: @escaping () -> Void
    ) {
        self.ledgerID = ledgerID
        self.direction = direction
        self.parentCandidates = parentCandidates
        self.editingCategory = editingCategory
        self.editingHasChildren = editingHasChildren
        self.onSaved = onSaved

        _name = State(initialValue: editingCategory?.name ?? "")
        _parentID = State(initialValue: editingCategory?.parentID ?? initialParentID)
        _selectedIcon = State(initialValue: editingCategory?.icon ?? (direction == .expense ? "tag.fill" : "banknote.fill"))
        _selectedColorToken = State(initialValue: editingCategory?.colorToken ?? (direction == .expense ? "orange" : "green"))
    }

    private var iconOptions: [String] {
        var icons = Self.curatedIcons
        if !icons.contains(selectedIcon) {
            icons.insert(selectedIcon, at: 0)
        }
        return icons
    }

    var body: some View {
        let previewColor = LedgerTheme.color(for: selectedColorToken)
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    VStack(spacing: 14) {
                        VStack(spacing: 10) {
                            Image(systemName: selectedIcon)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 56, height: 56)
                                .background(Circle().fill(previewColor))
                            Text(name.nonEmpty ?? (direction == .expense ? "新支出分类" : "新收入分类"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity)
                        .cardContainerStyle(padding: 16, cornerRadius: 22)

                        VStack(spacing: 0) {
                            HStack {
                                Text("名称")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                TextField("如：咖啡、通勤、宠物", text: $name)
                                    .multilineTextAlignment(.trailing)
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 46)

                            Divider().padding(.leading, 14)

                            if editingHasChildren {
                                HStack {
                                    Text("上级分类")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("已有子分类，不可降级")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 46)
                            } else {
                                HStack {
                                    Text("上级分类")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Picker("上级分类", selection: $parentID) {
                                        Text("无（一级分类）").tag(UUID?.none)
                                        ForEach(parentCandidates) { candidate in
                                            Text(candidate.name).tag(UUID?.some(candidate.id))
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.menu)
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 46)
                            }
                        }
                        .cardContainerStyle(padding: 0, cornerRadius: 22)

                        VStack(alignment: .leading, spacing: 10) {
                            Text("颜色")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)

                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
                                ForEach(LedgerTheme.colorTokens, id: \.self) { token in
                                    let swatch = LedgerTheme.color(for: token)
                                    let isSelected = selectedColorToken == token
                                    Button {
                                        selectedColorToken = token
                                    } label: {
                                        Circle()
                                            .fill(swatch)
                                            .frame(width: 30, height: 30)
                                            .overlay(
                                                Circle()
                                                    .strokeBorder(Color.white, lineWidth: isSelected ? 2.5 : 0)
                                            )
                                            .overlay(
                                                Circle()
                                                    .strokeBorder(swatch.opacity(isSelected ? 0.9 : 0), lineWidth: isSelected ? 1.5 : 0)
                                                    .padding(-3)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .cardContainerStyle(padding: 16, cornerRadius: 22)

                        VStack(alignment: .leading, spacing: 10) {
                            Text("图标")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)

                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
                                ForEach(iconOptions, id: \.self) { symbol in
                                    let isSelected = selectedIcon == symbol
                                    Button {
                                        selectedIcon = symbol
                                    } label: {
                                        Image(systemName: symbol)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(isSelected ? .white : previewColor)
                                            .frame(width: 40, height: 40)
                                            .background(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .fill(isSelected ? accent : previewColor.opacity(0.12))
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .cardContainerStyle(padding: 16, cornerRadius: 22)

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle(editingCategory == nil ? "新增分类" : "编辑分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func save() {
        do {
            if let existing = editingCategory {
                _ = try environment.ledgerRepository.updateCategory(
                    id: existing.id,
                    name: name,
                    icon: selectedIcon,
                    colorToken: selectedColorToken,
                    parentID: editingHasChildren ? nil : parentID,
                    actorID: environment.localUserID
                )
            } else {
                _ = try environment.ledgerRepository.createCategory(
                    ledgerID: ledgerID,
                    parentID: parentID,
                    name: name,
                    icon: selectedIcon,
                    colorToken: selectedColorToken,
                    direction: direction,
                    actorID: environment.localUserID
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
