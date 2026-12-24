import LedgerCore
import SwiftUI

struct AccountFormSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let currencyCode: String
    let nextSortOrder: Int
    let onSaved: (() -> Void)?

    @State private var name: String = ""
    @State private var type: AccountType = .debitCard
    @State private var initialBalanceText: String = ""
    @State private var includeInNetWorth: Bool = true

    // Credit card billing cycle fields
    @State private var configureBillingCycle: Bool = true
    @State private var creditLimitText: String = ""
    @State private var statementDay: Int = 10
    @State private var repaymentRuleType: RepaymentRuleType = .fixedDay
    @State private var repaymentDayValue: Int = 28

    @State private var errorMessage: String?

    private static let creatableTypes: [AccountType] = [
        .debitCard,
        .cash,
        .digitalWallet,
        .creditCard,
        .housingFund,
        .investmentManual
    ]

    init(
        ledgerID: UUID,
        currencyCode: String,
        nextSortOrder: Int = 0,
        onSaved: (() -> Void)? = nil
    ) {
        self.ledgerID = ledgerID
        self.currencyCode = currencyCode
        self.nextSortOrder = nextSortOrder
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("账户名称（如：招商银行工资卡）", text: $name)

                    Picker("账户类型", selection: $type) {
                        ForEach(Self.creatableTypes, id: \.self) { accountType in
                            Label(accountType.displayName, systemImage: accountType.defaultIcon)
                                .tag(accountType)
                        }
                    }

                    HStack {
                        Text(type == .creditCard ? "初始余额（欠款填负数）" : "初始余额")
                        Spacer()
                        TextField("0.00", text: $initialBalanceText)
                            .keyboardType(type == .creditCard ? .numbersAndPunctuation : .decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 140)
                    }

                    Toggle("计入净资产", isOn: $includeInNetWorth)
                }

                if type == .creditCard {
                    Section {
                        HStack {
                            Text("信用额度（选填）")
                            Spacer()
                            TextField("如 30000", text: $creditLimitText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .frame(maxWidth: 140)
                        }

                        Toggle("设置账单日与还款日", isOn: $configureBillingCycle)

                        if configureBillingCycle {
                            Stepper("账单日：每月 \(statementDay) 日", value: $statementDay, in: 1...28)

                            Picker("还款日规则", selection: $repaymentRuleType) {
                                Text("每月固定日").tag(RepaymentRuleType.fixedDay)
                                Text("账单日后 N 天").tag(RepaymentRuleType.daysAfterStatement)
                            }
                            .onChange(of: repaymentRuleType) { _, newValue in
                                switch newValue {
                                case .fixedDay:
                                    repaymentDayValue = min(max(repaymentDayValue, 1), 28)
                                case .daysAfterStatement:
                                    repaymentDayValue = max(repaymentDayValue, 18)
                                }
                            }

                            if repaymentRuleType == .fixedDay {
                                Stepper("还款日：每月 \(repaymentDayValue) 日", value: $repaymentDayValue, in: 1...28)
                            } else {
                                Stepper("账单日后 \(repaymentDayValue) 天还款", value: $repaymentDayValue, in: 1...60)
                            }
                        }
                    } header: {
                        Text("信用卡账期")
                    } footer: {
                        Text("账单日与固定还款日支持 1–28 日，避免大小月与闰月歧义；启用后将自动计算已出/未出账单与免息期。")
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
            .navigationTitle("新建账户")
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
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                errorMessage = "请输入账户名称"
                return
            }

            let trimmedBalance = initialBalanceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let initialBalanceMinor: Int64
            if trimmedBalance.isEmpty {
                initialBalanceMinor = 0
            } else {
                initialBalanceMinor = try Money.parseMinorUnits(trimmedBalance)
            }

            var creditLimitMinor: Int64?
            var resolvedStatementDay: Int?
            var resolvedRuleType: RepaymentRuleType?
            var resolvedRepaymentValue: Int?

            if type == .creditCard {
                let trimmedLimit = creditLimitText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedLimit.isEmpty {
                    let parsed = try Money.parseMinorUnits(trimmedLimit)
                    guard parsed > 0 else {
                        errorMessage = "信用额度必须大于 0"
                        return
                    }
                    creditLimitMinor = parsed
                }
                if configureBillingCycle {
                    resolvedStatementDay = statementDay
                    resolvedRuleType = repaymentRuleType
                    resolvedRepaymentValue = repaymentDayValue
                }
            }

            _ = try environment.accountRepository.createAccount(
                CreateAccountInput(
                    ledgerID: ledgerID,
                    name: trimmedName,
                    type: type,
                    currencyCode: currencyCode,
                    initialBalanceMinor: initialBalanceMinor,
                    includeInNetWorth: includeInNetWorth,
                    creditLimitMinor: creditLimitMinor,
                    statementDay: resolvedStatementDay,
                    repaymentRuleType: resolvedRuleType,
                    repaymentDayValue: resolvedRepaymentValue,
                    icon: type.defaultIcon,
                    colorToken: type.defaultColorToken,
                    sortOrder: nextSortOrder,
                    actorID: environment.localUserID
                )
            )
            environment.notifyMutation()
            onSaved?()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
