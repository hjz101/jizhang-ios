import LedgerCore
import SwiftUI

struct AccountFormSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let ledgerID: UUID
    let currencyCode: String
    let nextSortOrder: Int
    let editingAccount: Account?
    let onSaved: (() -> Void)?

    @State private var name: String
    @State private var type: AccountType
    @State private var icon: String
    @State private var colorToken: String
    @State private var initialBalanceText: String = ""
    @State private var includeInNetWorth: Bool

    // Credit card billing cycle fields
    @State private var configureBillingCycle: Bool
    @State private var creditLimitText: String
    @State private var statementDay: Int
    @State private var repaymentRuleType: RepaymentRuleType
    @State private var repaymentDayValue: Int

    @State private var errorMessage: String?

    private static let creatableTypes: [AccountType] = [
        .debitCard,
        .cash,
        .digitalWallet,
        .creditCard,
        .housingFund,
        .investmentManual
    ]

    private static let curatedIcons: [String] = [
        "building.columns.fill", "creditcard.fill", "banknote.fill", "wallet.bifold.fill",
        "house.fill", "chart.line.uptrend.xyaxis", "dollarsign.circle.fill", "briefcase.fill",
        "qrcode", "iphone", "giftcard.fill", "lock.shield.fill"
    ]

    init(
        ledgerID: UUID,
        currencyCode: String,
        nextSortOrder: Int = 0,
        editingAccount: Account? = nil,
        onSaved: (() -> Void)? = nil
    ) {
        self.ledgerID = ledgerID
        self.currencyCode = currencyCode
        self.nextSortOrder = nextSortOrder
        self.editingAccount = editingAccount
        self.onSaved = onSaved

        let resolvedType = editingAccount?.type ?? .debitCard
        _name = State(initialValue: editingAccount?.name ?? "")
        _type = State(initialValue: resolvedType)
        _icon = State(initialValue: editingAccount?.icon ?? resolvedType.defaultIcon)
        _colorToken = State(initialValue: editingAccount?.colorToken ?? resolvedType.defaultColorToken)
        _includeInNetWorth = State(initialValue: editingAccount?.includeInNetWorth ?? true)
        let hasCycle = editingAccount.map {
            $0.statementDay != nil || $0.repaymentRuleType != nil || $0.repaymentDayValue != nil
        } ?? true
        _configureBillingCycle = State(initialValue: hasCycle)
        _creditLimitText = State(
            initialValue: editingAccount?.creditLimitMinor.flatMap { $0 > 0 ? plainMinorString($0) : nil } ?? ""
        )
        _statementDay = State(initialValue: editingAccount?.statementDay ?? 10)
        _repaymentRuleType = State(initialValue: editingAccount?.repaymentRuleType ?? .fixedDay)
        _repaymentDayValue = State(initialValue: editingAccount?.repaymentDayValue ?? 28)
    }

    private var iconOptions: [String] {
        var options = Self.curatedIcons
        if !options.contains(icon) {
            options.insert(icon, at: 0)
        }
        return options
    }

    private var isEditing: Bool { editingAccount != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("账户名称（如：招商银行工资卡）", text: $name)

                    if isEditing {
                        LabeledContent("账户类型") {
                            Label(type.displayName, systemImage: type.defaultIcon)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Picker("账户类型", selection: $type) {
                            ForEach(Self.creatableTypes, id: \.self) { accountType in
                                Label(accountType.displayName, systemImage: accountType.defaultIcon)
                                    .tag(accountType)
                            }
                        }
                        .onChange(of: type) { _, newType in
                            icon = newType.defaultIcon
                            colorToken = newType.defaultColorToken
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
                    }

                    Toggle("计入净资产", isOn: $includeInNetWorth)
                } header: {
                    Text("基本信息")
                } footer: {
                    if isEditing {
                        Text("账户余额请通过「余额校准」调整，以保持流水账实一致。")
                    }
                }

                Section("图标与配色") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(LedgerTheme.colorTokens, id: \.self) { token in
                                let swatch = LedgerTheme.color(for: token)
                                let isSelected = colorToken == token
                                Button {
                                    colorToken = token
                                } label: {
                                    Circle()
                                        .fill(swatch)
                                        .frame(width: 26, height: 26)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(Color.white, lineWidth: isSelected ? 2 : 0)
                                        )
                                        .overlay(
                                            Circle()
                                                .strokeBorder(swatch.opacity(isSelected ? 0.9 : 0), lineWidth: 1.5)
                                                .padding(-3)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 10) {
                        ForEach(iconOptions, id: \.self) { symbol in
                            let isSelected = icon == symbol
                            let tint = LedgerTheme.color(for: colorToken)
                            Button {
                                icon = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(isSelected ? .white : tint)
                                    .frame(width: 36, height: 36)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(isSelected ? tint : tint.opacity(0.14))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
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
            .navigationTitle(isEditing ? "编辑账户" : "新建账户")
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

            let resolvedIcon = icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? type.defaultIcon : icon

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

            if let existing = editingAccount {
                _ = try environment.accountRepository.updateAccount(
                    UpdateAccountInput(
                        accountID: existing.id,
                        name: trimmedName,
                        icon: resolvedIcon,
                        colorToken: colorToken,
                        includeInNetWorth: includeInNetWorth,
                        creditLimitMinor: creditLimitMinor,
                        statementDay: resolvedStatementDay,
                        repaymentRuleType: resolvedRuleType,
                        repaymentDayValue: resolvedRepaymentValue,
                        actorID: environment.localUserID
                    )
                )
            } else {
                let trimmedBalance = initialBalanceText.trimmingCharacters(in: .whitespacesAndNewlines)
                let initialBalanceMinor = trimmedBalance.isEmpty ? 0 : try Money.parseMinorUnits(trimmedBalance)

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
                        icon: resolvedIcon,
                        colorToken: colorToken,
                        sortOrder: nextSortOrder,
                        actorID: environment.localUserID
                    )
                )
            }
            environment.notifyMutation()
            onSaved?()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
