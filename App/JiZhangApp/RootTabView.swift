import SwiftUI

struct RootTabView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        TabView {
            Tab("明细", systemImage: "list.bullet.rectangle.portrait") {
                NavigationStack {
                    ContentUnavailableView(
                        "明细",
                        systemImage: "list.bullet.rectangle.portrait",
                        description: Text("流水与快速记账将在后续任务接入")
                    )
                    .navigationTitle("明细")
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
    }
}
