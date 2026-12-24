import LedgerCore
import SwiftUI

struct SalarySlipConfirmationSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let currencyCode: String
    let initialEditingRecordID: UUID?
    let onMutated: (() -> Void)?

    @State private var didApplyInitialEditingRecord = false

    init(
        ledgerID: UUID,
        currencyCode: String,
        initialEditingRecordID: UUID? = nil,
        onMutated: (() -> Void)? = nil
    ) {
        self.ledgerID = ledgerID
        self.currencyCode = currencyCode
        self.initialEditingRecordID = initialEditingRecordID
        self.onMutated = onMutated
    }

    @State private var activeLedger: Ledger?
    @State private var profile: SalaryProfile?
    @State private var regularAccounts: [Account] = []
    @State private var recentRecords: [SalaryRecord] = []

    @State private var editingRecordID: UUID?
    @State private var yearMonth: String = formatCurrentYearMonth()
    @State private var payDate: Date = Date()
    @State private var salaryAccountID: UUID?
    @State private var housingFundAccountID: UUID?

    @State private var baseSalaryText: String = ""
    @State private var bonusText: String = ""
    @State private var allowanceText: String = ""
    @State private var taxText: String = ""
    @State private var socialSecurityText: String = ""
    @State private var housingFundPersonalText: String = ""
    @State private var housingFundCompanyText: String = ""
    @State private var otherDeductionText: String = ""
    @State private var note: String = ""

    @State private var pendingDeleteRecord: SalaryRecord?
    @State private var showProfileSheet: Bool = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private struct PreviewTotals {
        let gross: Int64
        let deductions: Int64
        let netPay: Int64
        let housingFundTotal: Int64
        let totalPackage: Int64
        let overflow: Bool
    }

    private var previewTotals: PreviewTotals {
        let base = (try? parseNonNegativeMinor(baseSalaryText)) ?? 0
        let bonus = (try? parseNonNegativeMinor(bonusText)) ?? 0
        let allowance = (try? parseNonNegativeMinor(allowanceText)) ?? 0
        let tax = (try? parseNonNegativeMinor(taxText)) ?? 0
        let social = (try? parseNonNegativeMinor(socialSecurityText)) ?? 0
        let hfPersonal = (try? parseNonNegativeMinor(housingFundPersonalText)) ?? 0
        let hfCompany = (try? parseNonNegativeMinor(housingFundCompanyText)) ?? 0
        let other = (try? parseNonNegativeMinor(otherDeductionText)) ?? 0

        var overflow = false
        func add(_ a: Int64, _ b: Int64) -> Int64 {
            let (sum, ov) = a.addingReportingOverflow(b)
            if ov { overflow = true }
            return sum
        }
        let gross = add(add(base, bonus), allowance)
        let deductions = add(add(add(tax, social), hfPersonal), other)
        let (netPay, netOv) = gross.subtractingReportingOverflow(deductions)
        if netOv { overflow = true }
        let hfTotal = add(hfPersonal, hfCompany)
        let package = add(gross, hfCompany)
        return PreviewTotals(
            gross: gross,
            deductions: deductions,
            netPay: netPay,
            housingFundTotal: hfTotal,
            totalPackage: package,
            overflow: overflow
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                if let ledger = activeLedger, ledger.kind != .personal {
                    Section {
                        Text("工资条记录属于私密数据，仅支持个人账本。")
                            .foregroundStyle(.red)
                    }
                } else {
                    if let statusMessage {
                        Section {
                            Label(statusMessage, systemImage: "checkmark.circle.fill")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.green)
                        }
                    }

                    if let errorMessage {
                        Section {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }

                    Section {
                        HStack {
                            Text("归属月份")
                            Spacer()
                            TextField("YYYY-MM", text: $yearMonth)
                                .keyboardType(.numbersAndPunctuation)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .frame(maxWidth: 120)
                        }

                        DatePicker("发薪日期", selection: $payDate, displayedComponents: [.date])

                        if regularAccounts.isEmpty {
                            Text("请先在「资产」中创建一个收款账户。")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        } else {
                            Picker("工资入账账户", selection: $salaryAccountID) {
                                ForEach(regularAccounts) { account in
                                    Text(account.name).tag(Optional(account.id))
                                }
                            }
                            Picker("公积金账户（选填）", selection: $housingFundAccountID) {
                                Text("不入账").tag(UUID?.none)
                                ForEach(regularAccounts) { account in
                                    Text(account.name).tag(Optional(account.id))
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text(editingRecordID == nil ? "新增工资条" : "编辑工资条")
                            Spacer()
                            Button("薪资模板") {
                                showProfileSheet = true
                            }
                            .font(.caption)
                            .textCase(nil)
                        }
                    }

                    Section("收入明细") {
                        amountField("基本工资", text: $baseSalaryText)
                        amountField("奖金/绩效", text: $bonusText)
                        amountField("津贴/补贴", text: $allowanceText)
                    }

                    Section("扣缴明细") {
                        amountField("个税", text: $taxText)
                        amountField("社保（个人）", text: $socialSecurityText)
                        amountField("公积金（个人）", text: $housingFundPersonalText)
                        amountField("公积金（公司缴纳）", text: $housingFundCompanyText)
                        amountField("其他扣款", text: $otherDeductionText)
                        TextField("备注（选填）", text: $note)
                    }

                    Section("入账预览") {
                        LabeledContent("税前合计") {
                            Text(Money.format(previewTotals.gross, currencyCode: currencyCode))
                                .monospacedDigit()
                        }
                        LabeledContent("实发到手") {
                            Text(Money.format(previewTotals.netPay, currencyCode: currencyCode))
                                .fontWeight(.semibold)
                                .monospacedDigit()
                                .foregroundStyle(previewTotals.netPay < 0 ? .red : .green)
                        }
                        if housingFundAccountID != nil {
                            LabeledContent("公积金入账（个人+公司）") {
                                Text(Money.format(previewTotals.housingFundTotal, currencyCode: currencyCode))
                                    .monospacedDigit()
                            }
                        }
                        LabeledContent("税前总包（含公司公积金）") {
                            Text(Money.format(previewTotals.totalPackage, currencyCode: currencyCode))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        if previewTotals.overflow {
                            Text("金额超出计算范围，请检查输入。")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        Button {
                            save()
                        } label: {
                            Text(editingRecordID == nil ? "确认并入账" : "保存修改")
                                .frame(maxWidth: .infinity)
                                .fontWeight(.semibold)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(salaryAccountID == nil || previewTotals.netPay < 0 || previewTotals.overflow)

                        if editingRecordID != nil {
                            Button("取消编辑并新建") {
                                resetToProfileDefaults()
                            }
                        }
                    }

                    if !recentRecords.isEmpty {
                        Section("已记录工资条") {
                            ForEach(recentRecords) { record in
                                Button {
                                    loadRecordForEdit(record)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(record.yearMonth)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text("税前 \(Money.format(record.grossMinor, currencyCode: currencyCode))")
                                                .font(.caption)
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("实发 \(Money.format(record.netPayMinor, currencyCode: currencyCode))")
                                            .font(.subheadline.weight(.medium))
                                            .monospacedDigit()
                                            .foregroundStyle(.green)
                                    }
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        pendingDeleteRecord = record
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("工资条")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showProfileSheet) {
                SalaryProfileSheet(ledgerID: ledgerID) {
                    loadData(applyProfileIfNew: editingRecordID == nil)
                }
            }
            .alert(
                "确认删除工资条",
                isPresented: Binding(
                    get: { pendingDeleteRecord != nil },
                    set: { if !$0 { pendingDeleteRecord = nil } }
                ),
                presenting: pendingDeleteRecord
            ) { record in
                Button("取消", role: .cancel) {
                    pendingDeleteRecord = nil
                }
                Button("删除", role: .destructive) {
                    pendingDeleteRecord = nil
                    deleteRecord(record)
                }
            } message: { record in
                Text("删除 \(record.yearMonth) 的工资条后，关联的实发工资与公积金入账流水也会一并移除。")
            }
            .onAppear {
                loadData(applyProfileIfNew: true)
            }
        }
    }

    private func amountField(_ label: String, text: Binding<String>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("0.00", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(maxWidth: 140)
        }
    }

    private func loadData(applyProfileIfNew: Bool) {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            activeLedger = ledgers.first(where: { $0.id == ledgerID })
            let accounts = try environment.accountRepository.listAccountBalances(ledgerID: ledgerID)
                .map(\.account)
                .filter { !$0.isArchived && $0.type != .receivable }
            regularAccounts = accounts

            guard activeLedger?.kind == .personal else { return }

            profile = try environment.salaryRepository.activeProfile(ledgerID: ledgerID)
            recentRecords = try environment.salaryRepository.listSalaryRecords(ledgerID: ledgerID)
                .sorted { $0.yearMonth > $1.yearMonth }

            errorMessage = nil
            if !didApplyInitialEditingRecord, let targetID = initialEditingRecordID {
                didApplyInitialEditingRecord = true
                if let target = recentRecords.first(where: { $0.id == targetID }) {
                    loadRecordForEdit(target)
                } else {
                    errorMessage = "未找到对应的工资条记录"
                }
            } else if applyProfileIfNew && editingRecordID == nil {
                resetToProfileDefaults()
            } else {
                ensureValidAccountSelection()
            }
        } catch {
            statusMessage = nil
            errorMessage = friendlyAppError(error)
        }
    }

    private func resetToProfileDefaults() {
        editingRecordID = nil
        yearMonth = Self.formatCurrentYearMonth()
        payDate = Date()
        bonusText = ""
        otherDeductionText = ""
        note = ""
        if let profile {
            baseSalaryText = optionalMinorString(profile.baseSalaryMinor)
            allowanceText = optionalMinorString(profile.fixedAllowanceMinor)
            taxText = optionalMinorString(profile.estimatedTaxMinor)
            let socialTotal = profile.pensionPersonalMinor
                + profile.medicalPersonalMinor
                + profile.unemploymentPersonalMinor
                + profile.otherSocialSecurityMinor
            socialSecurityText = optionalMinorString(socialTotal)
            housingFundPersonalText = optionalMinorString(profile.housingFundPersonalMinor)
            housingFundCompanyText = optionalMinorString(profile.housingFundCompanyMinor)
            salaryAccountID = regularAccounts.contains(where: { $0.id == profile.salaryAccountID })
                ? profile.salaryAccountID
                : (regularAccounts.first(where: { $0.type == .debitCard })?.id ?? regularAccounts.first?.id)
            if let hfID = profile.housingFundAccountID, regularAccounts.contains(where: { $0.id == hfID }) {
                housingFundAccountID = hfID
            } else {
                housingFundAccountID = regularAccounts.first(where: { $0.type == .housingFund })?.id
            }
        } else {
            baseSalaryText = ""
            allowanceText = ""
            taxText = ""
            socialSecurityText = ""
            housingFundPersonalText = ""
            housingFundCompanyText = ""
            ensureValidAccountSelection()
        }
    }

    private func loadRecordForEdit(_ record: SalaryRecord) {
        editingRecordID = record.id
        yearMonth = record.yearMonth
        payDate = Date(timeIntervalSince1970: TimeInterval(record.payDateMs) / 1000)
        salaryAccountID = regularAccounts.contains(where: { $0.id == record.salaryAccountID })
            ? record.salaryAccountID
            : (regularAccounts.first(where: { $0.type == .debitCard })?.id ?? regularAccounts.first?.id)
        if let hfID = record.housingFundAccountID, regularAccounts.contains(where: { $0.id == hfID }) {
            housingFundAccountID = hfID
        } else {
            housingFundAccountID = nil
        }
        baseSalaryText = optionalMinorString(record.baseSalaryMinor)
        bonusText = optionalMinorString(record.bonusMinor)
        allowanceText = optionalMinorString(record.allowanceMinor)
        taxText = optionalMinorString(record.taxMinor)
        socialSecurityText = optionalMinorString(record.socialSecurityMinor)
        housingFundPersonalText = optionalMinorString(record.housingFundPersonalMinor)
        housingFundCompanyText = optionalMinorString(record.housingFundCompanyMinor)
        otherDeductionText = optionalMinorString(record.otherDeductionMinor)
        note = record.note ?? ""
        statusMessage = nil
        errorMessage = nil
    }

    private func ensureValidAccountSelection() {
        if let salaryAccountID, regularAccounts.contains(where: { $0.id == salaryAccountID }) {
            // Keep existing selection
        } else {
            salaryAccountID = regularAccounts.first(where: { $0.type == .debitCard })?.id ?? regularAccounts.first?.id
        }
        if let hfID = housingFundAccountID, !regularAccounts.contains(where: { $0.id == hfID }) {
            housingFundAccountID = nil
        }
    }

    private func save() {
        do {
            guard activeLedger?.kind == .personal else {
                statusMessage = nil
                errorMessage = "工资条仅支持个人账本"
                return
            }
            guard let salaryAccountID, regularAccounts.contains(where: { $0.id == salaryAccountID }) else {
                statusMessage = nil
                errorMessage = "请选择有效的工资入账账户"
                return
            }
            if let hfID = housingFundAccountID, !regularAccounts.contains(where: { $0.id == hfID }) {
                statusMessage = nil
                errorMessage = "所选公积金账户已失效，请重新选择"
                return
            }

            let trimmedYM = yearMonth.trimmingCharacters(in: .whitespacesAndNewlines)
            let input = RecordSalarySlipInput(
                ledgerID: ledgerID,
                profileID: profile?.id,
                yearMonth: trimmedYM,
                payDateMs: Int64((payDate.timeIntervalSince1970 * 1000).rounded()),
                salaryAccountID: salaryAccountID,
                housingFundAccountID: housingFundAccountID,
                baseSalaryMinor: try parseNonNegativeMinor(baseSalaryText),
                bonusMinor: try parseNonNegativeMinor(bonusText),
                allowanceMinor: try parseNonNegativeMinor(allowanceText),
                taxMinor: try parseNonNegativeMinor(taxText),
                socialSecurityMinor: try parseNonNegativeMinor(socialSecurityText),
                housingFundPersonalMinor: try parseNonNegativeMinor(housingFundPersonalText),
                housingFundCompanyMinor: try parseNonNegativeMinor(housingFundCompanyText),
                otherDeductionMinor: try parseNonNegativeMinor(otherDeductionText),
                note: note.nonEmpty,
                actorID: environment.localUserID
            )

            if let recordID = editingRecordID {
                _ = try environment.salaryRepository.updateSalarySlip(recordID: recordID, input: input)
                statusMessage = "已更新 \(trimmedYM) 工资条"
            } else {
                _ = try environment.salaryRepository.recordSalarySlip(input)
                statusMessage = "已确认 \(trimmedYM) 工资条并入账"
            }
            environment.notifyMutation()
            onMutated?()
            editingRecordID = nil
            loadData(applyProfileIfNew: false)
        } catch {
            statusMessage = nil
            errorMessage = friendlyAppError(error)
        }
    }

    private func deleteRecord(_ record: SalaryRecord) {
        do {
            try environment.salaryRepository.softDeleteSalarySlip(
                recordID: record.id,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            onMutated?()
            if editingRecordID == record.id {
                editingRecordID = nil
            }
            statusMessage = "已删除 \(record.yearMonth) 工资条"
            loadData(applyProfileIfNew: true)
        } catch {
            statusMessage = nil
            errorMessage = friendlyAppError(error)
        }
    }

    private static func formatCurrentYearMonth() -> String {
        let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date())
        return String(format: "%04d-%02d", comps.year ?? 2026, comps.month ?? 1)
    }
}
