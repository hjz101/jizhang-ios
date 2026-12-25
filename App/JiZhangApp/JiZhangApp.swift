import SwiftUI

@main
struct JiZhangApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var environment: AppEnvironment?
    @State private var startupError: String?

    init() {
        WorkNotificationScheduler.shared.registerCategoriesAndDelegate()
        do {
            _environment = State(initialValue: try AppEnvironment())
        } catch {
            _environment = State(initialValue: nil)
            _startupError = State(initialValue: error.localizedDescription)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let environment {
                RootTabView()
                    .environment(environment)
                    .preferredColorScheme(environment.appearanceMode.colorScheme)
                    .tint(environment.themeAccent.dynamicTintColor)
                    .task(id: environment.refreshToken) {
                        await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: environment)
                        await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: environment)
                    }
                    .onChange(of: scenePhase) { _, newPhase in
                        if newPhase == .active {
                            Task {
                                await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: environment)
                                await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: environment)
                            }
                        } else if newPhase == .background, !environment.isDatabaseUnavailable {
                            environment.externalBackupCoordinator.performBackupIfNeeded(
                                db: environment.databaseManager,
                                lastMutationAtMs: environment.lastMutationAtMs
                            )
                        }
                    }
            } else {
                ContentUnavailableView(
                    "数据库初始化失败",
                    systemImage: "exclamationmark.triangle.fill",
                    description: Text(startupError ?? "无法打开本地账本数据库，请重启应用重试。")
                )
            }
        }
    }
}
