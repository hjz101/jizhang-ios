import LedgerCore
import SwiftUI

struct SettingsTabView: View {
    @Environment(AppEnvironment.self) private var environment

    @State private var activeLedger: Ledger?
    @State private var showLedgerSwitcher = false
    @State private var showSalaryProfile = false
    @State private var showSalarySlip = false

    private var backupStatusText: String {
        let coordinator = environment.externalBackupCoordinator
        if coordinator.isBookmarkStale {
            return "授权过期，需重新绑定"
        }
        if let days = coordinator.daysSinceLastBackup {
            if days >= ExternalBackupCoordinator.resignReminderThresholdDays {
                return "已超过 \(days) 天未备份"
            }
            return days == 0 ? "今日已备份" : "\(days) 天前已备份"
        }
        return "尚未备份"
    }

    private var appVersionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        @Bindable var env = environment

        NavigationStack {
            List {
                Section("当前账本") {
                    Button {
                        showLedgerSwitcher = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: activeLedger?.icon ?? "book.closed.fill")
                                .font(.title3)
                                .foregroundStyle(activeLedger?.kind == .sharedReserved ? .pink : .blue)
                                .frame(width: 36, height: 36)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill((activeLedger?.kind == .sharedReserved ? Color.pink : Color.blue).opacity(0.14))
                                )

                            VStack(alignment: .leading, spacing: 2) {
                                Text(activeLedger?.name ?? "个人账本")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(
                                    activeLedger?.kind == .sharedReserved
                                        ? "情侣共享同步接口已就绪（本地占位）"
                                        : "个人账本 · \(activeLedger?.currencyCode ?? "CNY")"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Text("切换")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                }

                Section("偏好设置") {
                    Toggle(isOn: $env.launchToQuickEntry) {
                        Label("启动时直达记账键盘", systemImage: "keyboard.fill")
                    }
                }

                if activeLedger?.kind == .personal {
                    Section("薪资管理（私密本地）") {
                        Button {
                            showSalaryProfile = true
                        } label: {
                            Label("薪资模板配置", systemImage: "slider.horizontal.3")
                        }
                        .foregroundStyle(.primary)

                        Button {
                            showSalarySlip = true
                        } label: {
                            Label("工资条记录与核对", systemImage: "banknote.fill")
                        }
                        .foregroundStyle(.primary)
                    }
                }

                Section("数据安全") {
                    NavigationLink {
                        BackupCenterView()
                    } label: {
                        HStack {
                            Label("备份与导出中心", systemImage: "externaldrive.fill.badge.checkmark")
                            Spacer()
                            Text(backupStatusText)
                                .font(.caption)
                                .foregroundStyle(
                                    environment.externalBackupCoordinator.isBookmarkStale
                                        ? .red
                                        : (environment.externalBackupCoordinator.needsResignBackupReminder ? .orange : .secondary)
                                )
                        }
                    }
                }

                Section("关于") {
                    LabeledContent("版本") {
                        Text(appVersionText)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("数据模式") {
                        Text("本地离线优先 · 零网络依赖")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("我的")
            .sheet(isPresented: $showLedgerSwitcher) {
                LedgerSwitcherSheet()
            }
            .sheet(isPresented: $showSalaryProfile) {
                SalaryProfileSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    onSaved: nil
                )
            }
            .sheet(isPresented: $showSalarySlip) {
                SalarySlipConfirmationSheet(
                    ledgerID: activeLedger?.id ?? environment.activeLedgerID,
                    currencyCode: activeLedger?.currencyCode ?? "CNY",
                    onMutated: nil
                )
            }
            .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
                loadActiveLedger()
            }
        }
    }

    private func loadActiveLedger() {
        if let ledgers = try? environment.ledgerRepository.listLedgers() {
            activeLedger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
        }
    }
}
