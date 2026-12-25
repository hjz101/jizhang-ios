import CoreSpotlight
import LedgerCore
import SwiftUI

struct RootTabView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var quickEntryContext: QuickEntryLaunchContext?
    @State private var stagedImportContext: StagedImportContext?
    @State private var workLogLaunchContext: WorkLogLaunchContext?
    @State private var showReflectionsSheet = false
    @State private var showCoolingWishlistSheet = false
    @State private var showSavingGoalsSheet = false
    @State private var showNaturalLanguageSheet = false
    @State private var showVoiceEntrySheet = false
    @State private var showReceiptScannerSheet = false
    @State private var showPendingInboxSheet = false
    @State private var showOnboardingSheet = false
    @State private var activeStagedImportURL: URL?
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
        ZStack {
            LiquidGlassBackground()

            VStack(spacing: 18) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(Color.orange.opacity(0.16)))

                VStack(spacing: 8) {
                    Text("数据库暂不可用")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)

                    Text("本地账本未能正常重新打开。您可以尝试重新打开数据库，或直接从 .jizhangbackup 备份包恢复。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    if let recoveryErrorMessage {
                        Text(recoveryErrorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.top, 2)
                    }
                }

                VStack(spacing: 10) {
                    Button {
                        do {
                            try environment.retryOpenDatabase()
                            recoveryErrorMessage = nil
                        } catch {
                            recoveryErrorMessage = friendlyAppError(error)
                        }
                    } label: {
                        Text("重试打开数据库")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(
                                Capsule().fill(environment.themeAccent.accentColor(for: colorScheme))
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        showRecoveryBackupSheet = true
                    } label: {
                        Text("从备份恢复")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
            .cardContainerStyle(padding: 24, cornerRadius: 28)
            .padding(.horizontal, 24)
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
                    LedgerTabView { mode, refundParent, reimbursementExpenseID, editingDetail in
                        quickEntryContext = QuickEntryLaunchContext(
                            mode: mode,
                            refundParent: refundParent,
                            reimbursementExpenseID: reimbursementExpenseID,
                            editingDetail: editingDetail
                        )
                    }

                    GlassEffectContainer {
                        Button {
                            quickEntryContext = QuickEntryLaunchContext(mode: .expense)
                        } label: {
                            Image(systemName: "plus")
                                .font(.title2.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 58, height: 58)
                                .background(
                                    Circle().fill(environment.themeAccent.swatchColor.opacity(0.94))
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            .regular.tint(environment.themeAccent.swatchColor).interactive(),
                            in: .circle
                        )
                        .contextMenu {
                            Button {
                                quickEntryContext = QuickEntryLaunchContext(mode: .expense)
                            } label: {
                                Label("手动记一笔", systemImage: "plus.circle")
                            }
                            Button {
                                showVoiceEntrySheet = true
                            } label: {
                                Label("语音一句记账", systemImage: "mic.fill")
                            }
                            Button {
                                showReceiptScannerSheet = true
                            } label: {
                                Label("拍小票 / 识图记账", systemImage: "doc.text.viewfinder")
                            }
                            Button {
                                showNaturalLanguageSheet = true
                            } label: {
                                Label("自然语言一句记账", systemImage: "text.bubble")
                            }
                            Button {
                                showPendingInboxSheet = true
                            } label: {
                                Label("待确认收件箱", systemImage: "tray.full")
                            }
                            Button {
                                environment.pendingOpenWorkLogDate = WorkHoursFormat.todayWorkDate()
                            } label: {
                                Label("今日打卡工时", systemImage: "clock.fill")
                            }
                            Button {
                                showSavingGoalsSheet = true
                            } label: {
                                Label("攒钱罐", systemImage: "banknote.fill")
                            }
                            Button {
                                showReflectionsSheet = true
                            } label: {
                                Label("7 天消费回访", systemImage: "arrow.uturn.left.circle")
                            }
                            Button {
                                showCoolingWishlistSheet = true
                            } label: {
                                Label("72h 冷静心愿单", systemImage: "snowflake")
                            }
                        }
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
        .sheet(item: $quickEntryContext, onDismiss: {
            guard quickEntryContext == nil else { return }
            consumePendingStagedImport()
            presentPendingWorkLogIfReady()
            presentPendingReflectionsIfReady()
        }) { context in
            QuickEntrySheet(
                initialMode: context.mode,
                initialRefundParent: context.refundParent,
                initialReimbursementExpenseID: context.reimbursementExpenseID,
                editingDetail: context.editingDetail
            )
        }
        .sheet(item: $stagedImportContext, onDismiss: {
            guard stagedImportContext == nil else { return }
            if let url = activeStagedImportURL {
                activeStagedImportURL = nil
                StagedBillImportStore.removeStagedItem(at: url)
            }
            consumePendingStagedImport()
            presentPendingWorkLogIfReady()
            presentPendingReflectionsIfReady()
        }) { context in
            NavigationStack {
                BillImportCenterView(initialStagedFileURL: context.url)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") {
                                stagedImportContext = nil
                            }
                        }
                    }
            }
        }
        .sheet(item: $workLogLaunchContext, onDismiss: {
            guard workLogLaunchContext == nil else { return }
            consumePendingStagedImport()
            presentPendingWorkLogIfReady()
            presentPendingReflectionsIfReady()
        }) { context in
            switch context {
            case .checkIn(let ledgerID, let profiles, let initialProfileID, let workDate, let existingLog):
                WorkLogCheckInSheet(
                    ledgerID: ledgerID,
                    profiles: profiles,
                    initialProfileID: initialProfileID,
                    initialWorkDate: workDate,
                    existingLog: existingLog
                )
            case .home(let initialWorkDate):
                NavigationStack {
                    WorkHoursHomeView(initialWorkDate: initialWorkDate)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") {
                                    workLogLaunchContext = nil
                                }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $showReflectionsSheet, onDismiss: {
            consumePendingStagedImport()
            presentPendingWorkLogIfReady()
        }) {
            NavigationStack {
                SpendReflectionView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") {
                                showReflectionsSheet = false
                            }
                        }
                    }
            }
        }
        .sheet(isPresented: $showCoolingWishlistSheet) {
            NavigationStack {
                CoolingWishlistView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") {
                                showCoolingWishlistSheet = false
                            }
                        }
                    }
            }
        }
        .sheet(isPresented: $showNaturalLanguageSheet) {
            NaturalLanguageEntrySheet(onSaved: nil)
        }
        .sheet(isPresented: $showVoiceEntrySheet) {
            NaturalLanguageEntrySheet(autoStartVoice: true, onSaved: nil)
        }
        .sheet(isPresented: $showReceiptScannerSheet) {
            ReceiptScannerSheet(onSaved: nil)
        }
        .sheet(isPresented: $showOnboardingSheet) {
            OnboardingGuideSheet()
        }
        .sheet(isPresented: $showSavingGoalsSheet) {
            NavigationStack {
                SavingGoalsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") {
                                showSavingGoalsSheet = false
                            }
                        }
                    }
            }
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let txID = SpotlightIndexManager.transactionID(from: activity) {
                environment.pendingSpotlightTransactionID = txID
            }
        }
        .sheet(isPresented: $showPendingInboxSheet) {
            NavigationStack {
                PendingInboxView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") {
                                showPendingInboxSheet = false
                            }
                        }
                    }
            }
        }
        .onAppear {
            consumePendingStagedImport()
            consumePendingOpenWorkLogDate()
            consumePendingOpenReflections()
            presentPendingWorkLogIfReady()
            presentPendingReflectionsIfReady()
            if !environment.hasCompletedOnboarding {
                let regularAccounts = (try? environment.accountRepository.listAccountBalances(
                    ledgerID: environment.activeLedgerID,
                    includeArchived: false
                ))?.map(\.account).filter { $0.type != .receivable } ?? []
                if regularAccounts.isEmpty {
                    showOnboardingSheet = true
                } else {
                    environment.hasCompletedOnboarding = true
                }
            }
            if !didAutoLaunchQuickEntry && environment.launchToQuickEntry {
                didAutoLaunchQuickEntry = true
                if stagedImportContext == nil && workLogLaunchContext == nil && !showReflectionsSheet {
                    quickEntryContext = QuickEntryLaunchContext(mode: .expense)
                }
            }
        }
        .onChange(of: environment.pendingStagedImportURL) { _, _ in
            consumePendingStagedImport()
        }
        .onChange(of: environment.pendingOpenWorkLogDate) { _, _ in
            presentPendingWorkLogIfReady()
        }
        .onChange(of: environment.pendingOpenReflections) { _, _ in
            presentPendingReflectionsIfReady()
        }
        .onReceive(NotificationCenter.default.publisher(for: .jiZhangOpenWorkLogRequested)) { notification in
            guard !environment.isDatabaseUnavailable else { return }
            let workDate = WorkNotificationScheduler.consumeStoredPendingOpenWorkLogDate()
                ?? (notification.userInfo?["work_date"] as? String)
            if let workDate {
                environment.pendingOpenWorkLogDate = workDate
                presentPendingWorkLogIfReady()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jiZhangOpenReflectionsRequested)) { _ in
            guard !environment.isDatabaseUnavailable else { return }
            _ = WorkNotificationScheduler.consumeStoredPendingOpenReflections()
            environment.pendingOpenReflections = true
            presentPendingReflectionsIfReady()
        }
    }

    private func consumePendingStagedImport() {
        guard !environment.isDatabaseUnavailable,
              stagedImportContext == nil,
              quickEntryContext == nil,
              workLogLaunchContext == nil,
              !showReflectionsSheet,
              let url = environment.consumeStagedImportURL() else {
            return
        }
        activeStagedImportURL = url
        stagedImportContext = StagedImportContext(url: url)
    }

    private func consumePendingOpenWorkLogDate() {
        guard let workDate = WorkNotificationScheduler.consumeStoredPendingOpenWorkLogDate() else {
            return
        }
        environment.pendingOpenWorkLogDate = workDate
    }

    private func consumePendingOpenReflections() {
        if WorkNotificationScheduler.consumeStoredPendingOpenReflections() {
            environment.pendingOpenReflections = true
        }
    }

    private func presentPendingReflectionsIfReady() {
        guard !environment.isDatabaseUnavailable,
              !showReflectionsSheet,
              stagedImportContext == nil,
              quickEntryContext == nil,
              workLogLaunchContext == nil else {
            return
        }
        guard environment.consumeOpenReflections() else { return }
        showReflectionsSheet = true
    }

    private func presentPendingWorkLogIfReady() {
        guard !environment.isDatabaseUnavailable,
              workLogLaunchContext == nil,
              stagedImportContext == nil,
              quickEntryContext == nil else {
            return
        }
        guard let workDate = environment.consumeOpenWorkLogDate() else { return }

        guard let ledgerID = try? environment.workLogRepository.resolvePersonalWorkLedgerID(
            preferredLedgerID: environment.activeLedgerID
        ) else {
            workLogLaunchContext = .home(initialWorkDate: workDate)
            return
        }

        let activeProfiles = (try? environment.workLogRepository.listProfiles(
            ledgerID: ledgerID,
            includeInactive: false
        )) ?? []

        guard !activeProfiles.isEmpty else {
            workLogLaunchContext = .home(initialWorkDate: workDate)
            return
        }

        let unlogged = (try? environment.workLogRepository.unloggedActiveProfiles(
            ledgerID: ledgerID,
            workDate: workDate
        )) ?? []
        let targetProfile = unlogged.first ?? activeProfiles[0]
        let existingLog = (try? environment.workLogRepository.listLogs(
            profileID: targetProfile.id,
            fromDate: workDate,
            toDate: workDate
        ))?.first

        workLogLaunchContext = .checkIn(
            ledgerID: ledgerID,
            profiles: activeProfiles,
            initialProfileID: targetProfile.id,
            workDate: workDate,
            existingLog: existingLog
        )
    }
}

private enum WorkLogLaunchContext: Identifiable {
    case checkIn(
        ledgerID: UUID,
        profiles: [WorkProfile],
        initialProfileID: UUID,
        workDate: String,
        existingLog: WorkLog?
    )
    case home(initialWorkDate: String)

    var id: String {
        switch self {
        case .checkIn(_, _, let profileID, let workDate, let existingLog):
            "checkin-\(profileID.uuidString)-\(workDate)-\(existingLog?.id.uuidString ?? "new")"
        case .home(let initialWorkDate):
            "home-\(initialWorkDate)"
        }
    }
}

private struct StagedImportContext: Identifiable {
    let id = UUID()
    let url: URL
}

private struct QuickEntryLaunchContext: Identifiable {
    let id = UUID()
    let mode: EntryMode
    let refundParent: TransactionDetail?
    let reimbursementExpenseID: UUID?
    let editingDetail: TransactionDetail?

    init(
        mode: EntryMode,
        refundParent: TransactionDetail? = nil,
        reimbursementExpenseID: UUID? = nil,
        editingDetail: TransactionDetail? = nil
    ) {
        self.mode = mode
        self.refundParent = refundParent
        self.reimbursementExpenseID = reimbursementExpenseID
        self.editingDetail = editingDetail
    }
}
