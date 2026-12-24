import LedgerCore
import SwiftUI

struct LedgerSwitcherSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var ledgers: [Ledger] = []
    @State private var newLedgerName: String = ""
    @State private var newLedgerKind: LedgerKind = .sharedReserved
    @State private var newLedgerCurrency: String = "CNY"
    @State private var renamingLedger: Ledger?
    @State private var renameText: String = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section("已有账本") {
                    ForEach(ledgers) { ledger in
                        HStack(spacing: 12) {
                            Button {
                                environment.activeLedgerID = ledger.id
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: ledger.icon)
                                        .font(.title3)
                                        .foregroundStyle(ledger.kind == .personal ? .blue : .pink)
                                        .frame(width: 34, height: 34)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill((ledger.kind == .personal ? Color.blue : Color.pink).opacity(0.14))
                                        )

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(ledger.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)

                                            if ledger.kind == .sharedReserved {
                                                Text("同步接口就绪")
                                                    .font(.caption2.weight(.medium))
                                                    .foregroundStyle(.pink)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(
                                                        Capsule()
                                                            .fill(Color.pink.opacity(0.12))
                                                    )
                                                    .fixedSize()
                                            }
                                        }
                                        Text(
                                            ledger.kind == .personal
                                                ? "个人账本 · \(ledger.currencyCode)"
                                                : "共享账本（本地占位）· \(ledger.currencyCode)"
                                        )
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }

                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button("改名") {
                                renameText = ledger.name
                                renamingLedger = ledger
                            }
                            .font(.caption.weight(.medium))
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            if ledger.id == environment.activeLedgerID {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }

                Section {
                    TextField("账本名称（如：情侣共享账本）", text: $newLedgerName)

                    Picker("账本类型", selection: $newLedgerKind) {
                        Text("个人账本").tag(LedgerKind.personal)
                        Text("共享账本（本地占位）").tag(LedgerKind.sharedReserved)
                    }

                    TextField("币种代码（如 CNY）", text: $newLedgerCurrency)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()

                    Button {
                        createLedger()
                    } label: {
                        Text("创建并切换")
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newLedgerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("新建账本")
                } footer: {
                    Text("共享账本已预留 sync_outbox 与 SyncAdapter 接口，当前为纯本地占位模式，不产生任何网络请求。")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("切换账本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert(
                "重命名账本",
                isPresented: Binding(
                    get: { renamingLedger != nil },
                    set: { if !$0 { renamingLedger = nil } }
                ),
                presenting: renamingLedger
            ) { ledger in
                TextField("账本名称", text: $renameText)
                Button("取消", role: .cancel) {
                    renamingLedger = nil
                }
                Button("保存") {
                    renamingLedger = nil
                    renameLedger(ledger)
                }
            } message: { _ in
                Text("请输入新的账本名称。")
            }
            .onAppear {
                loadLedgers()
            }
        }
    }

    private func renameLedger(_ ledger: Ledger) {
        do {
            _ = try environment.ledgerRepository.renameLedger(
                id: ledger.id,
                name: renameText,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            loadLedgers()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func loadLedgers() {
        do {
            ledgers = try environment.ledgerRepository.listLedgers()
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func createLedger() {
        do {
            let created = try environment.ledgerRepository.createLedger(
                name: newLedgerName,
                kind: newLedgerKind,
                currencyCode: newLedgerCurrency,
                ownerID: environment.localUserID
            )
            environment.activeLedgerID = created.id
            environment.notifyMutation()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
