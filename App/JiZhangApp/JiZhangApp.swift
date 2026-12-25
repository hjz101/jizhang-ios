import SwiftUI

@main
struct JiZhangApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var environment: AppEnvironment?
    @State private var startupError: String?
    @State private var isAppLocked: Bool = false

    init() {
        WorkNotificationScheduler.shared.registerCategoriesAndDelegate()
        do {
            let env = try AppEnvironment()
            _environment = State(initialValue: env)
            _isAppLocked = State(initialValue: env.isBiometricLockEnabled)
        } catch {
            _environment = State(initialValue: nil)
            _startupError = State(initialValue: error.localizedDescription)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let environment {
                ZStack {
                    RootTabView()
                        .environment(environment)
                        .preferredColorScheme(environment.appearanceMode.colorScheme)
                        .tint(environment.themeAccent.dynamicTintColor)
                        .blur(radius: shouldPrivacyBlur(environment: environment) ? 18 : 0)

                    if isAppLocked && environment.isBiometricLockEnabled {
                        BiometricLockOverlay {
                            withAnimation(.easeOut(duration: 0.2)) {
                                isAppLocked = false
                            }
                        }
                        .environment(environment)
                        .transition(.opacity)
                    }
                }
                .task(id: environment.refreshToken) {
                    await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: environment)
                    await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: environment)
                    await WorkNotificationScheduler.shared.rescheduleBillReminders(environment: environment)
                    SpotlightIndexManager.reindexRecentTransactions(environment: environment)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        if !environment.isDatabaseUnavailable {
                            if let batch = try? environment.recurringRuleRepository.autoPostDueRules(
                                ledgerID: environment.activeLedgerID,
                                actorID: environment.localUserID
                            ), batch.postedCount > 0 {
                                let titles = batch.postedTitles.prefix(2).joined(separator: "、")
                                environment.latestAutoPostSummary = "已自动入账 \(batch.postedCount) 笔周期账单（\(titles)）"
                                environment.notifyMutation()
                            }
                        }
                        Task {
                            await WorkNotificationScheduler.shared.rescheduleRollingWeek(environment: environment)
                            await WorkNotificationScheduler.shared.rescheduleReflectionReminders(environment: environment)
                            await WorkNotificationScheduler.shared.rescheduleBillReminders(environment: environment)
                        }
                    } else if newPhase == .background {
                        if environment.isBiometricLockEnabled {
                            isAppLocked = true
                        }
                        if !environment.isDatabaseUnavailable {
                            environment.externalBackupCoordinator.performBackupIfNeeded(
                                db: environment.databaseManager,
                                lastMutationAtMs: environment.lastMutationAtMs
                            )
                        }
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

    private func shouldPrivacyBlur(environment: AppEnvironment) -> Bool {
        if isAppLocked && environment.isBiometricLockEnabled {
            return true
        }
        return scenePhase != .active && (environment.isBiometricLockEnabled || environment.isPrivacyMaskEnabled)
    }
}
