import LedgerCore
import SwiftUI

struct RootTabView: View {
    @Environment(AppEnvironment.self) private var environment

    @State private var quickEntryContext: QuickEntryLaunchContext?
    @State private var didAutoLaunchQuickEntry = false
    @State private var showRecoveryBackupSheet = false
    @State private var recoveryErrorMessage: String?

    var body: some View {
        Group {
            if environment.isDatabaseUnavailable {
                databaseRecoveryView
            } else {
                mainTabView
            }
        }
        .onChange(of: environment.isDatabaseUnavailable) { _, unavailable in
            if !unavailable {
                showRecoveryBackupSheet = false
                recoveryErrorMessage = nil
            }
        }
    }

    private var databaseRecoveryView: some View {
        ContentUnavailableView {
            Label("数据库暂不可用", systemImage: "exclamationmark.triangle.fill")
        } description: {
            VStack(spacing: 8) {
                Text("本地账本未能正常重新打开。您可以尝试重新打开数据库，或直接从 .jizhangbackup 备份包恢复。")
                if let recoveryErrorMessage {
                    Text(recoveryErrorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        } actions: {
            VStack(spacing: 12) {
                Button("重试打开数据库") {
                    do {
                        try environment.retryOpenDatabase()
                        recoveryErrorMessage = nil
                    } catch {
                        recoveryErrorMessage = friendlyAppError(error)
                    }
                }
                .buttonStyle(.borderedProminent)

                Button("从备份恢复") {
                    showRecoveryBackupSheet = true
                }
                .buttonStyle(.bordered)
            }
        }
        .sheet(isPresented: $showRecoveryBackupSheet) {
            NavigationStack {
                BackupCenterView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") {
                                showRecoveryBackupSheet = false
                            }
                        }
                    }
            }
        }
    }

    private var mainTabView: some View {
        TabView {
            Tab("明细", systemImage: "list.bullet.rectangle.portrait") {
                ZStack(alignment: .bottomTrailing) {
                    LedgerTabView { mode, refundParent, reimbursementExpenseID in
                        quickEntryContext = QuickEntryLaunchContext(
                            mode: mode,
                            refundParent: refundParent,
                            reimbursementExpenseID: reimbursementExpenseID
                        )
                    }

                    Button {
                        quickEntryContext = QuickEntryLaunchContext(mode: .expense)
                    } label: {
                        Image(systemName: "plus")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 56, height: 56)
                            .background(Circle().fill(Color.accentColor))
                            .shadow(color: Color.accentColor.opacity(0.32), radius: 10, x: 0, y: 4)
                    }
                    .padding(.trailing, 20)
                    .padding(.bottom, 18)
                    .accessibilityLabel("记一笔")
                }
            }

            Tab("资产", systemImage: "creditcard.fill") {
                AssetsTabView { mode in
                    quickEntryContext = QuickEntryLaunchContext(mode: mode)
                }
            }

            Tab("洞察", systemImage: "chart.pie.fill") {
                InsightsTabView()
            }

            Tab("我的", systemImage: "person.crop.circle") {
                SettingsTabView()
            }
        }
        .sheet(item: $quickEntryContext) { context in
            QuickEntrySheet(
                initialMode: context.mode,
                initialRefundParent: context.refundParent,
                initialReimbursementExpenseID: context.reimbursementExpenseID
            )
        }
        .onAppear {
            if !didAutoLaunchQuickEntry && environment.launchToQuickEntry {
                didAutoLaunchQuickEntry = true
                quickEntryContext = QuickEntryLaunchContext(mode: .expense)
            }
        }
    }
}

private struct QuickEntryLaunchContext: Identifiable {
    let id = UUID()
    let mode: EntryMode
    let refundParent: TransactionDetail?
    let reimbursementExpenseID: UUID?

    init(
        mode: EntryMode,
        refundParent: TransactionDetail? = nil,
        reimbursementExpenseID: UUID? = nil
    ) {
        self.mode = mode
        self.refundParent = refundParent
        self.reimbursementExpenseID = reimbursementExpenseID
    }
}
