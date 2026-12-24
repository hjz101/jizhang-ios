import LedgerCore
import SwiftUI

struct SalaryProfileSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let onSaved: (() -> Void)?

    @State private var activeLedger: Ledger?
    @State private var existingProfileID: UUID?
    @State private var regularAccounts: [Account] = []

    @State private var paydayDay: Int = 15
    @State private var salaryAccountID: UUID?
    @State private var housingFundAccountID: UUID?

    @State private var baseSalaryText: String = ""
    @State private var fixedAllowanceText: String = ""
    @State private var pensionText: String = ""
    @State private var medicalText: String = ""
    @State private var unemploymentText: String = ""
    @State private var otherSocialText: String = ""
    @State private var housingFundPersonalText: String = ""
    @State private var housingFundCompanyText: String = ""
    @State private var estimatedTaxText: String = ""

    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if let ledger = activeLedger, ledger.kind != .personal {
                    Section {
                        Text("薪资配置属于私密数据，仅支持个人账本。")
                            .foregroundStyle(.red)
                    }
                } else {
                    Section("发薪日与入账账户") {
                        Stepper("发薪日：每月 \(paydayDay) 日", value: $paydayDay, in: 1...28)

                        if regularAccounts.isEmpty {
                            Text("请先在「资产」中创建一个收款账户。")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        } else {
                            Picker("工资卡账户", selection: $salaryAccountID) {
                                ForEach(regularAccounts) { account in
                                    Text(account.name).tag(Optional(account.id))
                                }
                            }

                            Picker("公积金账户（选填）", selection: $housingFundAccountID) {
                                Text("不关联").tag(UUID?.none)
                                ForEach(regularAccounts) { account in
                                    Text(account.name).tag(Optional(account.id))
                                }
                            }
                        }
                    }

                    Section("税前固定收入") {
                        amountField("基本工资", text: $baseSalaryText)
                        amountField("固定津贴/补贴", text: $fixedAllowanceText)
                    }

                    Section("个人社保与公积金扣缴") {
                        amountField("养老保险（个人）", text: $pensionText)
                        amountField("医疗保险（个人）", text: $medicalText)
                        amountField("失业保险（个人）", text: $unemploymentText)
                        amountField("其他社保扣款", text: $otherSocialText)
                        amountField("公积金（个人）", text: $housingFundPersonalText)
                        amountField("公积金（公司缴纳）", text: $housingFundCompanyText)
                        amountField("预估个税", text: $estimatedTaxText)
                    }

                    Section {
                        Text("薪资配置与工资单仅保存在本地私密表中，不会写入同步队列。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("薪资配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(activeLedger?.kind != .personal || salaryAccountID == nil)
                }
            }
            .onAppear {
                loadData()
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

    private func loadData() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            activeLedger = ledgers.first(where: { $0.id == ledgerID })
            let accounts = try environment.accountRepository.listAccountBalances(ledgerID: ledgerID)
                .map(\.account)
                .filter { !$0.isArchived && $0.type != .receivable }
            regularAccounts = accounts

            if let profile = try environment.salaryRepository.activeProfile(ledgerID: ledgerID) {
                existingProfileID = profile.id
                paydayDay = min(max(profile.paydayDay, 1), 28)
                if accounts.contains(where: { $0.id == profile.salaryAccountID }) {
                    salaryAccountID = profile.salaryAccountID
                } else {
                    salaryAccountID = accounts.first(where: { $0.type == .debitCard })?.id ?? accounts.first?.id
                }
                if let hfID = profile.housingFundAccountID, accounts.contains(where: { $0.id == hfID }) {
                    housingFundAccountID = hfID
                } else {
                    housingFundAccountID = nil
                }
                baseSalaryText = optionalMinorString(profile.baseSalaryMinor)
                fixedAllowanceText = optionalMinorString(profile.fixedAllowanceMinor)
                pensionText = optionalMinorString(profile.pensionPersonalMinor)
                medicalText = optionalMinorString(profile.medicalPersonalMinor)
                unemploymentText = optionalMinorString(profile.unemploymentPersonalMinor)
                otherSocialText = optionalMinorString(profile.otherSocialSecurityMinor)
                housingFundPersonalText = optionalMinorString(profile.housingFundPersonalMinor)
                housingFundCompanyText = optionalMinorString(profile.housingFundCompanyMinor)
                estimatedTaxText = optionalMinorString(profile.estimatedTaxMinor)
            } else {
                salaryAccountID = accounts.first(where: { $0.type == .debitCard })?.id ?? accounts.first?.id
                housingFundAccountID = accounts.first(where: { $0.type == .housingFund })?.id
            }
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func save() {
        do {
            guard activeLedger?.kind == .personal else {
                errorMessage = "发薪配置仅支持个人账本"
                return
            }
            guard let salaryAccountID, regularAccounts.contains(where: { $0.id == salaryAccountID }) else {
                errorMessage = "请选择有效的工资卡账户"
                return
            }
            if let hfID = housingFundAccountID, !regularAccounts.contains(where: { $0.id == hfID }) {
                errorMessage = "所选公积金账户已失效，请重新选择"
                return
            }

            let profile = SalaryProfile(
                id: existingProfileID ?? UUID(),
                ledgerID: ledgerID,
                paydayDay: paydayDay,
                salaryAccountID: salaryAccountID,
                housingFundAccountID: housingFundAccountID,
                baseSalaryMinor: try parseNonNegativeMinor(baseSalaryText),
                fixedAllowanceMinor: try parseNonNegativeMinor(fixedAllowanceText),
                pensionPersonalMinor: try parseNonNegativeMinor(pensionText),
                medicalPersonalMinor: try parseNonNegativeMinor(medicalText),
                unemploymentPersonalMinor: try parseNonNegativeMinor(unemploymentText),
                otherSocialSecurityMinor: try parseNonNegativeMinor(otherSocialText),
                housingFundPersonalMinor: try parseNonNegativeMinor(housingFundPersonalText),
                housingFundCompanyMinor: try parseNonNegativeMinor(housingFundCompanyText),
                estimatedTaxMinor: try parseNonNegativeMinor(estimatedTaxText),
                isActive: true
            )
            _ = try environment.salaryRepository.saveProfile(profile)
            environment.notifyMutation()
            onSaved?()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
