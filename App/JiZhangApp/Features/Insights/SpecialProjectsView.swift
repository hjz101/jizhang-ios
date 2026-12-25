import LedgerCore
import SwiftUI

struct SpecialProjectsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var projects: [ProjectDetailSummary] = []
    @State private var showCreateProject = false
    @State private var errorMessage: String?

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 16)
                    }

                    if projects.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "airplane.departure")
                                .font(.system(size: 36))
                                .foregroundStyle(accent)
                            Text("人生大事 · 专项项目账本")
                                .font(.headline.weight(.semibold))
                            Text("把跨月、多阶段的旅行、装修、婚礼、养宠或搬家开销独立收口，按阶段控预算、算人均，收官一键出复盘海报。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button {
                                showCreateProject = true
                            } label: {
                                Label("新建专项账本", systemImage: "plus")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 10)
                                    .background(Capsule().fill(accent))
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                        .cardContainerStyle(padding: 24, cornerRadius: 24)
                    } else {
                        ForEach(projects) { summary in
                            NavigationLink {
                                SpecialProjectDetailView(projectID: summary.project.id)
                            } label: {
                                projectCard(summary, accent: accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("专项项目账本")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showCreateProject = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
        .sheet(isPresented: $showCreateProject) {
            CreateSpecialProjectSheet {
                reloadData()
            }
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            reloadData()
        }
    }

    private func projectCard(_ s: ProjectDetailSummary, accent: Color) -> some View {
        let p = s.project
        let progress = p.totalBudgetMinor > 0
            ? min(1.0, max(0.0, Double(s.totalSpentMinor) / Double(p.totalBudgetMinor)))
            : 0
        let over = p.totalBudgetMinor > 0 && s.totalSpentMinor > p.totalBudgetMinor

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: p.templateKind.systemImage)
                    .font(.title2)
                    .foregroundStyle(over ? .red : accent)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill((over ? Color.red : accent).opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(p.title)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if p.isCompleted {
                            Text("已结项")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.green.opacity(0.16)))
                        }
                    }
                    Text("\(p.templateKind.displayName) · \(p.participantCount) 人 · \(s.expenses.count) 笔开销")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(environment.maskedMoney(s.totalSpentMinor, currencyCode: p.currencyCode))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                    if p.participantCount > 1 {
                        Text("人均 \(environment.maskedMoney(s.perPersonMinor, currencyCode: p.currencyCode))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if p.totalBudgetMinor > 0 {
                ProgressView(value: progress)
                    .tint(over ? .red : accent)
                HStack {
                    Text("预算 \(environment.maskedMoney(p.totalBudgetMinor, currencyCode: p.currencyCode))")
                    Spacer()
                    Text(over
                         ? "已超支 \(environment.maskedMoney(s.totalSpentMinor - p.totalBudgetMinor, currencyCode: p.currencyCode))"
                         : "剩余 \(environment.maskedMoney(s.remainingBudgetMinor, currencyCode: p.currencyCode))")
                        .foregroundStyle(over ? Color.red : Color.secondary)
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func reloadData() {
        do {
            projects = try environment.specialProjectRepository.listProjects(ledgerID: environment.activeLedgerID)
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}

struct SpecialProjectDetailView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let projectID: UUID

    @State private var detail: ProjectDetailSummary?
    @State private var showAddExpense = false
    @State private var posterImage: UIImage?
    @State private var showPosterPreview = false
    @State private var errorMessage: String?

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let d = detail {
                        heroCard(d)
                        stagesCard(d, accent: accent)
                        expensesCard(d, accent: accent)
                    }
                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle(detail?.project.title ?? "项目详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    renderPoster()
                } label: {
                    Image(systemName: "photo.badge.arrow.down")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showAddExpense = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
        .sheet(isPresented: $showAddExpense) {
            if let d = detail {
                AddProjectExpenseSheet(project: d.project, stages: d.stages.map(\.stage)) {
                    reload()
                }
            }
        }
        .sheet(isPresented: $showPosterPreview) {
            if let posterImage {
                NavigationStack {
                    ScrollView {
                        Image(uiImage: posterImage)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .padding()
                    }
                    .navigationTitle("专题复盘长图")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showPosterPreview = false }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            ShareLink(
                                item: Image(uiImage: posterImage),
                                preview: SharePreview(detail?.project.title ?? "专项账单复盘", image: Image(uiImage: posterImage))
                            )
                        }
                    }
                }
            }
        }
        .task {
            reload()
        }
    }

    private func heroCard(_ d: ProjectDetailSummary) -> some View {
        let p = d.project
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(p.templateKind.displayName) · \(p.participantCount) 人参与")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.82))
                Spacer()
                Button {
                    try? environment.specialProjectRepository.toggleCompleted(projectID: p.id, isCompleted: !p.isCompleted)
                    reload()
                } label: {
                    Text(p.isCompleted ? "重新开启" : "标记结项")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.22)))
                }
                .buttonStyle(.plain)
            }

            Text(environment.maskedMoney(d.totalSpentMinor, currencyCode: p.currencyCode))
                .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("人均分摊").font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                    Text(environment.maskedMoney(d.perPersonMinor, currencyCode: p.currencyCode))
                        .font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("总预算剩余").font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                    Text(environment.maskedMoney(d.remainingBudgetMinor, currencyCode: p.currencyCode))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(d.remainingBudgetMinor < 0 ? Color(hex: 0xFFB4B4) : .white)
                }
            }
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 24)
    }

    private func stagesCard(_ d: ProjectDetailSummary, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "分阶段子预算进度")
            ForEach(d.stages) { item in
                let st = item.stage
                let pct = roundedPercent(item.shareRatio)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(st.name).font(.subheadline.weight(.medium))
                        if item.isOverBudget {
                            Text("超支").font(.caption2.weight(.bold)).foregroundStyle(.red)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(Color.red.opacity(0.14)))
                        }
                        Spacer()
                        Text("\(environment.maskedMoney(item.spentMinor, currencyCode: d.project.currencyCode)) (\(pct)%)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                    let ratio = st.budgetMinor > 0 ? min(1.0, Double(item.spentMinor) / Double(st.budgetMinor)) : (Double(pct) / 100.0)
                    ProgressView(value: ratio)
                        .tint(item.isOverBudget ? .red : accent)
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func expensesCard(_ d: ProjectDetailSummary, accent: Color) -> some View {
        let stageNames = Dictionary(uniqueKeysWithValues: d.stages.map { ($0.stage.id, $0.stage.name) })
        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "项目开销明细", trailing: "\(d.expenses.count) 笔")
            if d.expenses.isEmpty {
                Text("暂无开销，点右上角「+」记录第一笔项目支出。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(d.expenses) { exp in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(exp.title).font(.subheadline.weight(.medium))
                            Text("\(exp.stageID.flatMap { stageNames[$0] } ?? "未分阶段") · \(formatShortDateCN(exp.occurredAtMs))\(exp.paidByName.map { " · \($0)付" } ?? "")")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(environment.maskedMoney(exp.amountMinor, currencyCode: d.project.currencyCode))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            try? environment.specialProjectRepository.deleteExpense(id: exp.id)
                            reload()
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func renderPoster() {
        guard let d = detail else { return }
        let posterView = VStack(alignment: .leading, spacing: 14) {
            Text("JiZhang 专项账单复盘")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.75))
            Text(d.project.title)
                .font(.title.weight(.bold))
                .foregroundStyle(.white)
            HStack {
                VStack(alignment: .leading) {
                    Text("总计支出").font(.caption2).foregroundStyle(.white.opacity(0.75))
                    Text(Money.format(d.totalSpentMinor, currencyCode: d.project.currencyCode))
                        .font(.title2.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("人均（\(d.project.participantCount)人）").font(.caption2).foregroundStyle(.white.opacity(0.75))
                    Text(Money.format(d.perPersonMinor, currencyCode: d.project.currencyCode))
                        .font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                }
            }
            Divider().overlay(Color.white.opacity(0.25))
            ForEach(d.stages) { st in
                HStack {
                    Text(st.stage.name).foregroundStyle(.white)
                    Spacer()
                    Text("\(Money.format(st.spentMinor, currencyCode: d.project.currencyCode)) · \(roundedPercent(st.shareRatio))%")
                        .monospacedDigit().foregroundStyle(.white.opacity(0.9))
                }
                .font(.subheadline)
            }
        }
        .padding(24)
        .frame(width: 360)
        .background(
            LinearGradient(colors: [Color(hex: 0x1E3A8A), Color(hex: 0x312E81), Color(hex: 0x0F172A)], startPoint: .topLeading, endPoint: .bottomTrailing)
        )

        let renderer = ImageRenderer(content: posterView)
        renderer.scale = 3
        if let uiImage = renderer.uiImage {
            posterImage = uiImage
            showPosterPreview = true
        }
    }

    private func reload() {
        do {
            detail = try environment.specialProjectRepository.projectDetail(projectID: projectID)
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}

private struct CreateSpecialProjectSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let onSaved: () -> Void

    @State private var title = ""
    @State private var templateKind: ProjectTemplateKind = .travel
    @State private var budgetText = "10000"
    @State private var participantCount = 2
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("专项模板") {
                    TextField("项目名（如 川西5日游 / 新房装修）", text: $title)
                    Picker("场景模板", selection: $templateKind) {
                        ForEach(ProjectTemplateKind.allCases, id: \.self) { t in
                            Text(t.displayName).tag(t)
                        }
                    }
                    TextField("总预算（元）", text: $budgetText).keyboardType(.decimalPad)
                    Stepper("参与人数：\(participantCount) 人", value: $participantCount, in: 1...30)
                }
                Section("将自动生成的分阶段子预算") {
                    Text(templateKind.defaultStageNames.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("新建专项账本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") { save() }.fontWeight(.semibold)
                }
            }
        }
    }

    private func save() {
        do {
            let budget = try parseNonNegativeMinor(budgetText)
            _ = try environment.specialProjectRepository.createProject(
                ledgerID: environment.activeLedgerID,
                title: title,
                templateKind: templateKind,
                totalBudgetMinor: budget,
                participantCount: participantCount
            )
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct AddProjectExpenseSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let project: SpecialProject
    let stages: [ProjectStage]
    let onSaved: () -> Void

    @State private var title = ""
    @State private var amountText = ""
    @State private var selectedStageID: UUID?
    @State private var paidByName = ""
    @State private var note = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("开销明细") {
                    TextField("内容（如 往返机票 / 水电材料）", text: $title)
                    TextField("金额（元）", text: $amountText).keyboardType(.decimalPad)
                    Picker("所属阶段", selection: $selectedStageID) {
                        Text("未分阶段").tag(UUID?.none)
                        ForEach(stages) { st in
                            Text(st.name).tag(UUID?.some(st.id))
                        }
                    }
                    TextField("付款人（可选，如 我 / 伴侣）", text: $paidByName)
                    TextField("备注（可选）", text: $note)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("记一笔项目开销")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.fontWeight(.semibold)
                }
            }
            .onAppear {
                selectedStageID = stages.first?.id
            }
        }
    }

    private func save() {
        do {
            let minor = try Money.parseMinorUnits(amountText.trimmingCharacters(in: .whitespacesAndNewlines))
            _ = try environment.specialProjectRepository.addExpense(
                projectID: project.id,
                stageID: selectedStageID,
                title: title,
                amountMinor: minor,
                paidByName: paidByName.isEmpty ? nil : paidByName,
                note: note.isEmpty ? nil : note
            )
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
