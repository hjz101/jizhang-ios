import LedgerCore
import SwiftUI

struct RootTabView: View {
    @Environment(AppEnvironment.self) private var environment

    @State private var quickEntryContext: QuickEntryLaunchContext?
    @State private var didAutoLaunchQuickEntry = false

    var body: some View {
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
                NavigationStack {
                    ContentUnavailableView(
                        "资产",
                        systemImage: "creditcard.fill",
                        description: Text("账户、信用卡账期与待报销将在后续任务接入")
                    )
                    .navigationTitle("资产")
                }
            }

            Tab("洞察", systemImage: "chart.pie.fill") {
                NavigationStack {
                    ContentUnavailableView(
                        "洞察",
                        systemImage: "chart.pie.fill",
                        description: Text("月度报表、预算与薪资统计将在后续任务接入")
                    )
                    .navigationTitle("洞察")
                }
            }

            Tab("我的", systemImage: "person.crop.circle") {
                NavigationStack {
                    ContentUnavailableView(
                        "我的",
                        systemImage: "person.crop.circle",
                        description: Text(
                            environment.externalBackupCoordinator.hasBoundFolder
                                ? "已绑定外部备份目录"
                                : "备份、恢复与偏好设置将在后续任务接入"
                        )
                    )
                    .navigationTitle("我的")
                }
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
