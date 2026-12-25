import LedgerCore
import SwiftUI

struct InstallmentsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeLedger: Ledger?
    @State private var plans: [InstallmentPlan] = []
    @State private var accounts: [Account] = []
    @State private var categories: [LedgerCore.Category] = []
    @State private var summary = InstallmentSummary(
        activePlanCount: 0,
        monthlyLockedOutflowMinor: 0,
        totalRemainingDebtMinor: 0,
        totalRemainingLentMinor: 0
    )
    @State private var showArchived = false
    @State private var showAddSheet = false
    @State private var editingPlan: InstallmentPlan?
    @State private var payingPlan: InstallmentPlan?
    @State private var statusBanner: String?
    @State private var errorMessage: String?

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
                        let income = environment.themeAccent.incomeColor(for: colorScheme)
                        Label(statusBanner, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(income)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: income, padding: 12, cornerRadius: 18)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if plans.isEmpty {
                        ContentUnavailableView(
                            "暂无分期或借贷计划",
                            systemImage: "calendar.badge.clock",
                            description: Text("记录信用卡分期、车贷房贷或亲友借还，一眼看清每月已被锁死的固定现金流。")
                        )
                        .cardContainerStyle(padding: 20, cornerRadius: 22)
                    } else {
                        ForEach(plans) { plan in
                            planCard(plan)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("分期与借贷进度")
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
                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .fontWeight(.semibold)
                    }
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            InstallmentPlanEditorSheet(
                ledgerID: environment.activeLedgerID,
                currencyCode: currencyCode,
                accounts: accounts,
                categories: categories,
                editingPlan: nil
            ) {
                loadData()
            }
        }
        .sheet(item: $editingPlan) { plan in
            InstallmentPlanEditorSheet(
                ledgerID: environment.activeLedgerID,
                currencyCode: currencyCode,
                accounts: accounts,
                categories: categories,
                editingPlan: plan
            ) {
                loadData()
            }
        }
        .confirmationDialog(
            payingPlan.map { "确认记录「\($0.title)」第 \($0.paidPeriods + 1)/\($0.totalPeriods) 期？" } ?? "记录本期还款",
            isPresented: Binding(
                get: { payingPlan != nil },
                set: { if !$0 { payingPlan = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let plan = payingPlan {
                let targetAccount = plan.accountID ?? accounts.first?.id
                if let targetAccount {
                    Button("记录本期并同步入账 (\(Money.format(plan.monthlyPaymentMinor, currencyCode: plan.currencyCode)))") {
                        recordPayment(plan: plan, accountID: targetAccount, alsoCreateTx: true)
                    }
                }
                Button("仅推进期数（不重复入账）") {
                    recordPayment(plan: plan, accountID: nil, alsoCreateTx: false)
                }
            }
            Button("取消", role: .cancel) { payingPlan = nil }
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)-\(showArchived)") {
            loadData()
        }
    }

    private var heroSummaryCard: some View {
        let tint: Color = summary.monthlyLockedOutflowMinor > 0 ? .indigo : environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("每月已锁死固定还款", systemImage: "lock.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                Spacer()
                Text("\(summary.activePlanCount) 项进行中")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Text(environment.maskedMoney(summary.monthlyLockedOutflowMinor, currencyCode: currencyCode))
                .font(.system(size: 32, weight: .bold, design: .rounded))
                .monospacedDigit()

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("剩余待还总额")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(environment.maskedMoney(summary.totalRemainingDebtMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(summary.totalRemainingDebtMinor > 0 ? Color.orange : Color.secondary)
                }
                Spacer()
                if summary.totalRemainingLentMinor > 0 {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("待收回借出")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(environment.maskedMoney(summary.totalRemainingLentMinor, currencyCode: currencyCode))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                    }
                }
            }
        }
        .liquidGlassTintedCard(tint: tint, padding: 18, cornerRadius: 24)
    }

    private func planCard(_ plan: InstallmentPlan) -> some View {
        let tint: Color = plan.kind.isDebtOutflow ? .indigo : environment.themeAccent.incomeColor(for: colorScheme)
        let frac = min(1, max(0, NSDecimalNumber(decimal: plan.progressRatio).doubleValue))

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(plan.kind.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(tint.opacity(0.14)))

                Text(plan.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Spacer()

                Text("已还 \(plan.paidPeriods)/\(plan.totalPeriods) 期")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(plan.isCompleted ? Color.green : Color.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)).frame(height: 8)
                    Capsule()
                        .fill(plan.isCompleted ? Color.green : tint)
                        .frame(width: max(geo.size.width * frac, frac > 0 ? 8 : 0), height: 8)
                }
            }
            .frame(height: 8)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("每期 \(environment.maskedMoney(plan.monthlyPaymentMinor, currencyCode: plan.currencyCode)) · 每月 \(plan.dueDay) 日")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if plan.remainingPeriods > 0 {
                        Text("还剩 \(plan.remainingPeriods) 期 · 合计 \(environment.maskedMoney(plan.remainingTotalMinor, currencyCode: plan.currencyCode))")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !plan.isCompleted && !plan.isArchived {
                    Button {
                        payingPlan = plan
                    } label: {
                        Text(plan.kind.isDebtOutflow ? "记本期还款" : "记本期收回")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(tint))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 20)
        .contextMenu {
            Button {
                editingPlan = plan
            } label: {
                Label("编辑计划", systemImage: "pencil")
            }
            Button {
                toggleArchive(plan)
            } label: {
                Label(plan.isArchived ? "取消归档" : "归档", systemImage: "archivebox")
            }
            Button(role: .destructive) {
                deletePlan(plan)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func recordPayment(plan: InstallmentPlan, accountID: UUID?, alsoCreateTx: Bool) {
        do {
            let res = try environment.installmentPlanRepository.recordNextPeriodPayment(
                planID: plan.id,
                accountID: accountID,
                actorID: environment.localUserID,
                alsoCreateTransaction: alsoCreateTx
            )
            statusBanner = "已记录「\(plan.title)」第 \(res.plan.paidPeriods)/\(res.plan.totalPeriods) 期" + (alsoCreateTx ? "并入账" : "")
            payingPlan = nil
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func toggleArchive(_ plan: InstallmentPlan) {
        do {
            _ = try environment.installmentPlanRepository.setArchived(id: plan.id, isArchived: !plan.isArchived)
            loadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func deletePlan(_ plan: InstallmentPlan) {
        do {
            try environment.installmentPlanRepository.deletePlan(id: plan.id)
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
            plans = try environment.installmentPlanRepository.listPlans(ledgerID: ledgerID, includeArchived: showArchived)
            summary = try environment.installmentPlanRepository.summary(ledgerID: ledgerID)
            accounts = try environment.accountRepository
                .listAccountBalances(ledgerID: ledgerID, includeArchived: false)
                .map(\.account)
                .filter { $0.type != .receivable }
            categories = try environment.ledgerRepository.listCategories(ledgerID: ledgerID, direction: nil, includeDeleted: false)
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}

private struct InstallmentPlanEditorSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let currencyCode: String
    let accounts: [Account]
    let categories: [LedgerCore.Category]
    let editingPlan: InstallmentPlan?
    let onSaved: () -> Void

    @State private var title: String
    @State private var kind: InstallmentPlanKind
    @State private var totalPrincipalText: String
    @State private var totalPeriods: Int
    @State private var paidPeriods: Int
    @State private var perPeriodText: String
    @State private var feePerPeriodText: String
    @State private var dueDay: Int
    @State private var selectedAccountID: UUID?
    @State private var selectedCategoryID: UUID?
    @State private var note: String
    @State private var errorMessage: String?

    init(
        ledgerID: UUID,
        currencyCode: String,
        accounts: [Account],
        categories: [LedgerCore.Category],
        editingPlan: InstallmentPlan?,
        onSaved: @escaping () -> Void
    ) {
        self.ledgerID = ledgerID
        self.currencyCode = currencyCode
        self.accounts = accounts
        self.categories = categories
        self.editingPlan = editingPlan
        self.onSaved = onSaved

        _title = State(initialValue: editingPlan?.title ?? "")
        _kind = State(initialValue: editingPlan?.kind ?? .installment)
        _totalPrincipalText = State(initialValue: editingPlan.map { plainMinorString($0.totalPrincipalMinor) } ?? "")
        _totalPeriods = State(initialValue: editingPlan?.totalPeriods ?? 12)
        _paidPeriods = State(initialValue: editingPlan?.paidPeriods ?? 0)
        _perPeriodText = State(initialValue: editingPlan.map { plainMinorString($0.perPeriodMinor) } ?? "")
        _feePerPeriodText = State(initialValue: editingPlan.map { plainMinorString($0.feePerPeriodMinor) } ?? "0")
        _dueDay = State(initialValue: editingPlan?.dueDay ?? 15)
        _selectedAccountID = State(initialValue: editingPlan?.accountID ?? accounts.first?.id)
        _selectedCategoryID = State(initialValue: editingPlan?.categoryID)
        _note = State(initialValue: editingPlan?.note ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("名称（如：iPhone 12期 / 车贷 / 朋友借款）", text: $title)
                    Picker("类型", selection: $kind) {
                        ForEach(InstallmentPlanKind.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    TextField("总本金（元）", text: $totalPrincipalText)
                        .keyboardType(.decimalPad)
                    TextField("每期本金（元，留空自动按总本金÷期数算）", text: $perPeriodText)
                        .keyboardType(.decimalPad)
                    TextField("每期手续费/利息（元，免息填 0）", text: $feePerPeriodText)
                        .keyboardType(.decimalPad)
                }

                Section("期数与还款日") {
                    Stepper("总期数：\(totalPeriods) 期", value: $totalPeriods, in: 1...360)
                    Stepper("已还期数：\(paidPeriods) 期", value: $paidPeriods, in: 0...totalPeriods)
                    Stepper("每月还款日：\(dueDay) 日", value: $dueDay, in: 1...28)
                }

                Section("关联账户与备注") {
                    Picker("默认账户", selection: $selectedAccountID) {
                        Text("暂不指定").tag(UUID?.none)
                        ForEach(accounts) { acc in
                            Text(acc.name).tag(UUID?.some(acc.id))
                        }
                    }
                    let dir: CategoryDirection = kind.isDebtOutflow ? .expense : .income
                    Picker("默认分类", selection: $selectedCategoryID) {
                        Text("未分类").tag(UUID?.none)
                        ForEach(categories.filter { $0.direction == dir }) { cat in
                            Text(cat.name).tag(UUID?.some(cat.id))
                        }
                    }
                    TextField("备注（可选）", text: $note)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(editingPlan == nil ? "新增分期/借贷" : "编辑分期/借贷")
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
            guard let principal = try? Money.parseMinorUnits(totalPrincipalText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  principal > 0 else {
                errorMessage = "请输入大于 0 的总本金。"
                return
            }
            let perPeriod: Int64
            let rawPer = perPeriodText.trimmingCharacters(in: .whitespacesAndNewlines)
            if rawPer.isEmpty {
                var raw = Decimal(principal) / Decimal(max(1, totalPeriods))
                var rounded = Decimal()
                NSDecimalRound(&rounded, &raw, 0, .plain)
                perPeriod = max(1, NSDecimalNumber(decimal: rounded).int64Value)
            } else if let parsed = try? Money.parseMinorUnits(rawPer), parsed > 0 {
                perPeriod = parsed
            } else {
                errorMessage = "每期金额格式无效。"
                return
            }
            let fee = (try? parseNonNegativeMinor(feePerPeriodText)) ?? 0
            let ym = WorkHoursFormat.currentYearMonth()
            let ymStr = String(format: "%04d-%02d", ym.year, ym.month)

            if let editingPlan {
                _ = try environment.installmentPlanRepository.updatePlan(
                    id: editingPlan.id,
                    title: title,
                    kind: kind,
                    totalPrincipalMinor: principal,
                    totalPeriods: totalPeriods,
                    paidPeriods: min(paidPeriods, totalPeriods),
                    perPeriodMinor: perPeriod,
                    feePerPeriodMinor: fee,
                    accountID: selectedAccountID,
                    categoryID: selectedCategoryID,
                    dueDay: dueDay,
                    note: note
                )
            } else {
                _ = try environment.installmentPlanRepository.createPlan(
                    ledgerID: ledgerID,
                    title: title,
                    kind: kind,
                    totalPrincipalMinor: principal,
                    totalPeriods: totalPeriods,
                    paidPeriods: min(paidPeriods, totalPeriods),
                    perPeriodMinor: perPeriod,
                    feePerPeriodMinor: fee,
                    currencyCode: currencyCode,
                    accountID: selectedAccountID,
                    categoryID: selectedCategoryID,
                    dueDay: dueDay,
                    startYearMonth: ymStr,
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
