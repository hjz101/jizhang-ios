import LedgerCore
import SwiftUI

struct BalanceCalibrationSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let snapshot: AccountBalanceSnapshot
    let onSaved: (() -> Void)?

    @State private var targetBalanceText: String
    @State private var subtype: AdjustmentSubtype
    @State private var occurredAt: Date = Date()
    @State private var note: String = ""
    @State private var balanceAtSelectedTimeMinor: Int64
    @State private var errorMessage: String?

    init(snapshot: AccountBalanceSnapshot, onSaved: (() -> Void)? = nil) {
        self.snapshot = snapshot
        self.onSaved = onSaved
        _targetBalanceText = State(initialValue: plainMinorString(snapshot.balanceMinor))
        _subtype = State(initialValue: snapshot.account.type == .investmentManual ? .valuationChange : .calibration)
        _balanceAtSelectedTimeMinor = State(initialValue: snapshot.balanceMinor)
    }

    private var currencyCode: String {
        snapshot.account.currencyCode
    }

    private var parsedDeltaMinor: Int64? {
        let trimmed = targetBalanceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let target = try? Money.parseMinorUnits(trimmed) else { return nil }
        let (delta, overflow) = target.subtractingReportingOverflow(balanceAtSelectedTimeMinor)
        guard !overflow, delta != Int64.min else { return nil }
        return delta
    }

    var body: some View {
        NavigationStack {
            Form {
                if snapshot.account.type == .receivable {
                    Section {
                        Text("系统待报销/应收账户不支持手动余额校准，请通过报销核销或转为个人支出管理。")
                            .foregroundStyle(.red)
                    }
                } else {
                    Section("账户信息") {
                        LabeledContent("账户") {
                            Label(snapshot.account.name, systemImage: snapshot.account.icon)
                        }
                        LabeledContent("所选时间账面余额") {
                            Text(Money.format(balanceAtSelectedTimeMinor, currencyCode: currencyCode))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section {
                        HStack {
                            Text("实际目标余额")
                            Spacer()
                            TextField("0.00", text: $targetBalanceText)
                                .keyboardType(.numbersAndPunctuation)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .frame(maxWidth: 160)
                        }

                        if let delta = parsedDeltaMinor {
                            LabeledContent("预计差额") {
                                Text(Money.format(delta, currencyCode: currencyCode, showSign: true))
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                                    .foregroundStyle(deltaColor(delta))
                            }
                        }

                        Picker("调整类型", selection: $subtype) {
                            Text("余额校准").tag(AdjustmentSubtype.calibration)
                            Text("估值盈亏").tag(AdjustmentSubtype.valuationChange)
                        }
                        .pickerStyle(.segmented)

                        DatePicker("生效时间", selection: $occurredAt)

                        TextField("备注（选填）", text: $note)
                    } footer: {
                        Text(
                            subtype == .valuationChange
                                ? "估值盈亏将计入「洞察」中的投资盈亏统计，不污染收支消费报表。"
                                : "余额校准会生成一条平衡调整流水，不计入日常收支与消费统计。"
                        )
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
            .navigationTitle("余额校准")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认调整") { save() }
                        .fontWeight(.semibold)
                        .disabled(snapshot.account.type == .receivable)
                }
            }
            .onChange(of: occurredAt) { _, newDate in
                refreshBalanceAsOf(newDate)
            }
        }
    }

    private func deltaColor(_ delta: Int64) -> Color {
        if delta > 0 { return .green }
        if delta < 0 { return .red }
        return .secondary
    }

    private func refreshBalanceAsOf(_ date: Date) {
        let asOfMs = Int64((date.timeIntervalSince1970 * 1000).rounded())
        if let snapshots = try? environment.accountRepository.listAccountBalances(
            ledgerID: snapshot.account.ledgerID,
            asOfMs: asOfMs
        ),
           let current = snapshots.first(where: { $0.account.id == snapshot.account.id }) {
            balanceAtSelectedTimeMinor = current.balanceMinor
        }
    }

    private func save() {
        do {
            guard snapshot.account.type != .receivable else {
                errorMessage = "系统待报销/应收账户不支持手动调整"
                return
            }
            let targetMinor = try Money.parseMinorUnits(targetBalanceText)
            let occurredAtMs = Int64((occurredAt.timeIntervalSince1970 * 1000).rounded())
            _ = try environment.accountRepository.recordBalanceAdjustment(
                ledgerID: snapshot.account.ledgerID,
                accountID: snapshot.account.id,
                targetBalanceMinor: targetMinor,
                subtype: subtype,
                occurredAtMs: occurredAtMs,
                note: note.nonEmpty,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            onSaved?()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
