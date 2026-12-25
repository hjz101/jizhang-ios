import LedgerCore
import SwiftUI
import UIKit

private struct CoupleSyncInvitePayload: Codable {
    let baseURL: String
    let roomCode: String
    let sharedLedgerID: String
}

struct SyncStatusView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeLedger: Ledger?
    @State private var pendingOutboxCount: Int = 0
    @State private var lastCursor: SyncCursor?
    @State private var unresolvedCount: Int = 0
    @State private var conflicts: [SyncConflict] = []
    @State private var showResolvedConflicts = false
    @State private var expandedConflictIDs: Set<UUID> = []
    @State private var resolvingConflictID: UUID?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    @State private var isRunningSelfCheck = false
    @State private var selfCheckResult: SyncContractSelfCheckReport?
    @State private var selfCheckGeneration: Int = 0
    @State private var selfCheckTask: Task<Void, Never>?

    @State private var cloudEnabled = false
    @State private var cloudBaseURL = ""
    @State private var cloudRoomCode = ""
    @State private var cloudSharedLedgerID = ""
    @State private var tokenInput = ""
    @State private var hasSavedToken = false
    @State private var e2eeEnabled = false
    @State private var e2eePassphraseInput = ""
    @State private var hasSavedE2EEPassphrase = false
    @State private var isCloudSyncing = false
    @State private var isTestingHealth = false
    @State private var lastSyncDetail: String?

    private var activeAdapterID: String {
        environment.cloudSyncConfiguration.isEnabled ? "http_cloud_relay" : LocalOnlySyncAdapter().adapterID
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    statusOverviewCard

                    coupleSplitEntryCard

                    cloudSyncCard

                    if let statusMessage {
                        feedbackBanner(text: statusMessage, icon: "checkmark.circle.fill", tint: environment.themeAccent.incomeColor(for: colorScheme))
                    }

                    if let errorMessage {
                        feedbackBanner(text: errorMessage, icon: "exclamationmark.triangle.fill", tint: .red)
                    }

                    conflictsSection

                    selfCheckCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("同步状态与冲突中心")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            loadCloudConfigDraft()
            reloadState()
        }
        .onChange(of: showResolvedConflicts) { _, _ in
            reloadState()
        }
        .onChange(of: environment.activeLedgerID) { _, _ in
            resetTransientStateForLedgerSwitch()
            reloadState()
        }
        .onDisappear {
            cancelSelfCheck()
        }
    }

    private var statusOverviewCard: some View {
        let isShared = activeLedger?.kind == .sharedReserved
        let accent = isShared ? Color.pink : environment.themeAccent.accentColor(for: colorScheme)
        let cursorText: String = {
            guard let cursor = lastCursor?.cursor, !cursor.isEmpty else {
                return "无远端游标（本地离线）"
            }
            return cursor
        }()

        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "当前账本与同步适配器")

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: activeLedger?.icon ?? "book.closed.fill")
                        .font(.title3)
                        .foregroundStyle(accent)
                        .frame(width: 42, height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(accent.opacity(0.16))
                        )

                    VStack(alignment: .leading, spacing: 4) {
                        Text(activeLedger?.name ?? "当前账本")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.primary)

                        Text(isShared ? "共享账本（同步接口就绪）" : "个人账本")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(accent.opacity(0.14)))
                    }

                    Spacer(minLength: 0)
                }

                Divider().opacity(0.55)

                VStack(spacing: 10) {
                    statusRow(
                        label: "同步适配器",
                        value: environment.cloudSyncConfiguration.isEnabled
                            ? (environment.cloudSyncConfiguration.isE2EEEnabled
                                ? "HTTPSyncAdapter · E2EE 零知识加密同步"
                                : "HTTPSyncAdapter · 自建云端中继（已开启）")
                            : "LocalOnlySyncAdapter · 100% 本地离线，零网络请求",
                        monospaced: false
                    )
                    statusRow(
                        label: "待同步 Outbox",
                        value: "\(pendingOutboxCount) 条",
                        valueColor: pendingOutboxCount > 0 ? environment.themeAccent.accentColor(for: colorScheme) : .secondary,
                        monospaced: true
                    )
                    statusRow(
                        label: "最近游标状态",
                        value: cursorText,
                        monospaced: lastCursor?.cursor != nil
                    )
                    if let updatedAt = lastCursor?.updatedAt {
                        statusRow(
                            label: "游标更新时间",
                            value: Self.formatTimestamp(updatedAt),
                            monospaced: true
                        )
                    }
                    statusRow(
                        label: "未处理冲突",
                        value: "\(unresolvedCount) 条",
                        valueColor: unresolvedCount > 0 ? .orange : .secondary,
                        monospaced: true
                    )
                }

                Text("当前构建未启用 CloudKit、iCloud 容器、App Groups 或 APNs；默认 100% 本地离线，开启下方自建云端中继后仅同步允许列表中的账本与交易表。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)
        }
    }

    private var coupleSplitEntryCard: some View {
        NavigationLink {
            CoupleSplitCenterView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "heart.text.square.fill")
                    .font(.title3)
                    .foregroundStyle(.pink)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.pink.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("情侣 / 合租共享分账结算中心")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("支持 AA 均摊、按收入比例分摊、单方垫付与月底一键结清平账")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .liquidGlassTintedCard(tint: .pink, padding: 14, cornerRadius: 22)
        }
        .buttonStyle(.plain)
    }

    private var cloudSyncCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(
                title: "云端同步与情侣共享",
                trailing: cloudEnabled ? "已开启" : "未开启"
            )

            VStack(alignment: .leading, spacing: 12) {
                Toggle("启用云端双向同步（Cloudflare Workers / 自建中继）", isOn: $cloudEnabled)
                    .font(.subheadline.weight(.medium))
                    .tint(accent)
                    .onChange(of: cloudEnabled) { _, _ in
                        persistCloudConfigDraft()
                        reloadState()
                    }

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 6) {
                    Text("中继服务地址（HTTPS 或局域网 HTTP）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("https://jizhang-sync.yourname.workers.dev", text: $cloudBaseURL)
                        .font(.subheadline.monospaced())
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
                        .onChange(of: cloudBaseURL) { _, _ in persistCloudConfigDraft() }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("同步空间 / 情侣邀请码")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("例如 COUPLE-8848", text: $cloudRoomCode)
                            .font(.subheadline.monospaced())
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
                            .onChange(of: cloudRoomCode) { _, _ in persistCloudConfigDraft() }

                        Button("随机生成") {
                            let suffix = String(UUID().uuidString.prefix(6)).uppercased()
                            cloudRoomCode = "JZ-\(suffix)"
                            persistCloudConfigDraft()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(accent.opacity(0.14)))
                        .buttonStyle(.plain)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("访问令牌 Token（加密存系统钥匙串）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if hasSavedToken {
                            Text("钥匙串已保存")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(incomeColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(incomeColor.opacity(0.14)))
                        }
                    }

                    HStack(spacing: 8) {
                        SecureField(hasSavedToken ? "输入新 Token 以覆盖" : "与后端 SYNC_AUTH_TOKEN 一致", text: $tokenInput)
                            .font(.subheadline.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))

                        Button("保存") {
                            saveToken()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(accent))
                        .buttonStyle(.plain)
                        .disabled(tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if hasSavedToken {
                            Button("清除") {
                                clearToken()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.12)))
                            .buttonStyle(.plain)
                        }
                    }
                }

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("端到端零知识加密（E2EE · AES-256-GCM）", isOn: $e2eeEnabled)
                        .font(.subheadline.weight(.medium))
                        .tint(.green)
                        .onChange(of: e2eeEnabled) { _, _ in
                            persistCloudConfigDraft()
                        }

                    if e2eeEnabled {
                        HStack {
                            Text("房间加密口令（双方一致，绝不上传服务器）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if hasSavedE2EEPassphrase {
                                Text("已加密保存")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.green.opacity(0.14)))
                            }
                        }

                        HStack(spacing: 8) {
                            SecureField(hasSavedE2EEPassphrase ? "输入新口令以覆盖" : "设置双方共享的加密口令", text: $e2eePassphraseInput)
                                .font(.subheadline.monospaced())
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))

                            Button("保存") {
                                saveE2EEPassphrase()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.green))
                            .buttonStyle(.plain)
                            .disabled(e2eePassphraseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            if hasSavedE2EEPassphrase {
                                Button("清除") {
                                    clearE2EEPassphrase()
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.12)))
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if !cloudSharedLedgerID.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "person.2.fill")
                            .font(.caption)
                            .foregroundStyle(.pink)
                        Text("伴侣共享账本 ID：\(cloudSharedLedgerID.prefix(8))…")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("清除") {
                            cloudSharedLedgerID = ""
                            persistCloudConfigDraft()
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        copyCoupleInvite()
                    } label: {
                        Label("复制邀请配置", systemImage: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(accent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        pasteCoupleInvite()
                    } label: {
                        Label("粘贴伴侣邀请", systemImage: "arrow.down.doc")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(accent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 10) {
                    Button {
                        runHealthCheck()
                    } label: {
                        HStack(spacing: 6) {
                            if isTestingHealth {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                            }
                            Text("测试连通")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Capsule().fill(accent.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .disabled(isTestingHealth || isCloudSyncing || cloudBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button {
                        runCloudSyncNow()
                    } label: {
                        HStack(spacing: 6) {
                            if isCloudSyncing {
                                ProgressView().tint(.white).controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text(cloudSharedLedgerID.isEmpty ? "立即双向同步" : "拉取并同步共享账本")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Capsule().fill(cloudEnabled ? accent : Color.secondary.opacity(0.35)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!cloudEnabled || isCloudSyncing || isTestingHealth)
                }

                if let lastSyncDetail {
                    Text(lastSyncDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("隐私边界：工资单、工时记录、愿望冷静期、存钱目标与凭证原图永不写入同步队列。后端免费部署脚本位于项目 sync-server/ 目录（Cloudflare Workers + D1）。邀请配置不含 Token，请单独告知伴侣。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)
        }
    }

    private var conflictsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(
                title: "冲突留档处理",
                trailing: unresolvedCount > 0 ? "待处理 \(unresolvedCount) 条" : "无待处理冲突",
                trailingMonospaced: true
            )

            HStack {
                Toggle("显示已处理记录", isOn: $showResolvedConflicts)
                    .font(.subheadline)
                    .tint(environment.themeAccent.accentColor(for: colorScheme))
            }
            .cardContainerStyle(padding: 14, cornerRadius: 18)

            if conflicts.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                    Text(showResolvedConflicts ? "当前账本暂无冲突记录" : "当前账本暂无待处理冲突")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("当多端并发编辑同一条记录并由 LWW 判定胜出方时，被覆盖的完整快照会归档在这里。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .cardContainerStyle(padding: 20, cornerRadius: 22)
            } else {
                ForEach(conflicts) { conflict in
                    conflictCard(conflict)
                }
            }
        }
    }

    private func conflictCard(_ conflict: SyncConflict) -> some View {
        let isExpanded = expandedConflictIDs.contains(conflict.id)
        let isBusy = resolvingConflictID != nil
        let isThisResolving = resolvingConflictID == conflict.id
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let tint: Color = conflict.resolved ? .secondary : .orange
        let actorLabel = conflict.winningUpdatedBy == environment.localUserID
            ? "本机成员 (\(conflict.winningUpdatedBy.uuidString.prefix(8)))"
            : "成员 \(conflict.winningUpdatedBy.uuidString.prefix(8))"

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(Self.entityDisplayName(for: conflict.entityType))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(tint.opacity(0.15)))

                Text(conflict.resolved ? "已处理" : "待处理")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(conflict.resolved ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.white))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(conflict.resolved ? Color.secondary.opacity(0.18) : Color.orange))

                Spacer(minLength: 0)

                Text("#\(conflict.entityID.uuidString.prefix(8))")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 6) {
                statusRow(
                    label: "胜出时间",
                    value: Self.formatTimestamp(conflict.winningUpdatedAt),
                    monospaced: true
                )
                statusRow(
                    label: "胜出成员",
                    value: actorLabel,
                    monospaced: true
                )
                statusRow(
                    label: "归档时间",
                    value: Self.formatTimestamp(conflict.createdAt),
                    monospaced: true
                )
            }

            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if isExpanded {
                        expandedConflictIDs.remove(conflict.id)
                    } else {
                        expandedConflictIDs.insert(conflict.id)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                    Text(isExpanded ? "收起被覆盖快照" : "展开被覆盖快照 (JSON)")
                        .font(.caption.weight(.medium))
                    Spacer()
                }
                .foregroundStyle(accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(Self.prettyPrintedJSON(conflict.discardedPayloadJSON))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
                )
            }

            if !conflict.resolved {
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            resolveConflict(conflict, choice: .keepCurrentWinner)
                        } label: {
                            HStack(spacing: 6) {
                                if isThisResolving {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text("保留当前版本")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 38)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .disabled(isBusy)

                        Button {
                            resolveConflict(conflict, choice: .restoreDiscardedSnapshot)
                        } label: {
                            HStack(spacing: 6) {
                                if isThisResolving {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text("恢复被覆盖版本")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 38)
                            .background(Capsule().fill(accent.opacity(isBusy ? 0.5 : 0.92)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.tint(accent).interactive(), in: .capsule)
                        .disabled(isBusy)
                    }
                }
            }
        }
        .liquidGlassTintedCard(tint: tint, padding: 14, cornerRadius: 22)
    }

    private var selfCheckCard: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let income = environment.themeAccent.incomeColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "双向同步契约本地自检")

            VStack(alignment: .leading, spacing: 12) {
                Text("在两台临时内存数据库与 InMemorySyncRelay 上完整验证共享账本推送/拉取、零回声 Outbox、并发离线编辑 LWW 收敛、冲突归档与恢复传播。绝不触碰本机账本数据库，也绝不发起任何网络请求。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    runSelfCheck()
                } label: {
                    HStack(spacing: 8) {
                        if isRunningSelfCheck {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                            Text("正在内存沙盒中执行自检…")
                        } else {
                            Image(systemName: "play.circle.fill")
                            Text(selfCheckResult == nil ? "运行双向同步契约自检" : "重新运行自检")
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(accent.opacity(isRunningSelfCheck ? 0.6 : 0.92)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(accent).interactive(), in: .capsule)
                .disabled(isRunningSelfCheck)

                if let report = selfCheckResult {
                    let resultTint = report.passed ? income : .red
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: report.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(resultTint)
                            Text(report.passed ? "契约自检通过" : "契约自检未通过")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(resultTint)
                            Spacer()
                            Text("\(report.durationMs) ms")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 8),
                                GridItem(.flexible(), spacing: 8)
                            ],
                            spacing: 8
                        ) {
                            metricTile(title: "推送变更", value: "\(report.totalPushed) 条")
                            metricTile(title: "拉取变更", value: "\(report.totalPulled) 条")
                            metricTile(title: "归档/已解冲突", value: "\(report.conflictsArchived) / \(report.conflictsResolved)")
                            metricTile(
                                title: "回声 Outbox",
                                value: "\(report.echoOutboxRows) 条",
                                tint: report.echoOutboxRows == 0 ? income : .red
                            )
                        }

                        if let failureReason = report.failureReason {
                            Text(failureReason)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Divider().opacity(0.45)

                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(report.steps) { step in
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: step.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(step.passed ? income : .red)
                                        .padding(.top, 2)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(step.title)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text(step.detail)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(resultTint.opacity(colorScheme == .dark ? 0.12 : 0.08))
                    )
                }
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)
        }
    }

    private func metricTile(title: String, value: String, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.04))
        )
    }

    private func statusRow(
        label: String,
        value: String,
        valueColor: Color = .primary,
        monospaced: Bool = false
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .layoutPriority(1)
            Spacer(minLength: 4)
            Text(value)
                .font(.caption.weight(.medium))
                .monospacedDigit(monospaced)
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
        }
    }

    private func feedbackBanner(text: String, icon: String, tint: Color) -> some View {
        Label {
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassTintedCard(tint: tint, padding: 12, cornerRadius: 16)
    }

    private func reloadState() {
        let targetLedgerID = environment.activeLedgerID
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            let ledger = ledgers.first(where: { $0.id == targetLedgerID })
            guard environment.activeLedgerID == targetLedgerID else { return }

            activeLedger = ledger
            guard let resolvedLedgerID = ledger?.id else {
                pendingOutboxCount = 0
                lastCursor = nil
                unresolvedCount = 0
                conflicts = []
                return
            }

            let outbox = try environment.syncEngine.pendingOutboxCount(ledgerID: resolvedLedgerID)
            let cursor = try environment.syncEngine.lastCursor(ledgerID: resolvedLedgerID, adapterID: activeAdapterID)
            let unresolved = try environment.syncEngine.listConflicts(ledgerID: resolvedLedgerID, includeResolved: false)
            let displayed = showResolvedConflicts
                ? try environment.syncEngine.listConflicts(ledgerID: resolvedLedgerID, includeResolved: true)
                : unresolved

            guard environment.activeLedgerID == targetLedgerID else { return }
            pendingOutboxCount = outbox
            lastCursor = cursor
            unresolvedCount = unresolved.count
            conflicts = displayed
        } catch {
            guard environment.activeLedgerID == targetLedgerID else { return }
            errorMessage = Self.friendlySyncError(error)
        }
    }

    private func resolveConflict(_ conflict: SyncConflict, choice: SyncConflictResolutionChoice) {
        guard resolvingConflictID == nil else { return }
        let targetLedgerID = environment.activeLedgerID
        guard conflict.ledgerID == targetLedgerID else {
            errorMessage = "当前账本已切换，请刷新后重试。"
            reloadState()
            return
        }

        resolvingConflictID = conflict.id
        statusMessage = nil
        errorMessage = nil
        defer {
            if environment.activeLedgerID == targetLedgerID {
                resolvingConflictID = nil
            }
        }

        do {
            try environment.syncEngine.resolveConflict(
                id: conflict.id,
                choice: choice,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            guard environment.activeLedgerID == targetLedgerID else { return }
            statusMessage = choice == .keepCurrentWinner
                ? "已保留当前版本并归档该冲突。"
                : "已恢复被覆盖版本，并重新写入 sync_outbox 等待后续同步。"
            expandedConflictIDs.remove(conflict.id)
            reloadState()
        } catch {
            guard environment.activeLedgerID == targetLedgerID else { return }
            errorMessage = Self.friendlySyncError(error)
            reloadState()
        }
    }

    private func runSelfCheck() {
        guard !isRunningSelfCheck else { return }
        selfCheckTask?.cancel()
        selfCheckGeneration &+= 1
        let generation = selfCheckGeneration
        let startedLedgerID = environment.activeLedgerID

        isRunningSelfCheck = true
        selfCheckResult = nil
        errorMessage = nil

        selfCheckTask = Task {
            let report = await Task.detached(priority: .userInitiated) {
                await SyncContractSelfCheck.run()
            }.value

            await MainActor.run {
                guard !Task.isCancelled,
                      selfCheckGeneration == generation,
                      environment.activeLedgerID == startedLedgerID else {
                    return
                }
                selfCheckResult = report
                isRunningSelfCheck = false
                selfCheckTask = nil
            }
        }
    }

    private func cancelSelfCheck() {
        selfCheckTask?.cancel()
        selfCheckTask = nil
        selfCheckGeneration &+= 1
        isRunningSelfCheck = false
    }

    private func loadCloudConfigDraft() {
        let cfg = environment.cloudSyncConfiguration
        cloudEnabled = cfg.isEnabled
        cloudBaseURL = cfg.baseURL
        cloudRoomCode = cfg.roomCode
        cloudSharedLedgerID = cfg.sharedLedgerID
        e2eeEnabled = cfg.isE2EEEnabled
        hasSavedToken = environment.hasSyncAuthToken()
        hasSavedE2EEPassphrase = environment.hasSyncE2EEPassphrase()
    }

    private func persistCloudConfigDraft() {
        var updated = environment.cloudSyncConfiguration
        updated.isEnabled = cloudEnabled
        updated.baseURL = cloudBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.roomCode = cloudRoomCode.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.sharedLedgerID = cloudSharedLedgerID.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.isE2EEEnabled = e2eeEnabled
        environment.cloudSyncConfiguration = updated
    }

    private func saveE2EEPassphrase() {
        let trimmed = e2eePassphraseInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try environment.saveSyncE2EEPassphrase(trimmed)
            e2eePassphraseInput = ""
            hasSavedE2EEPassphrase = true
            errorMessage = nil
            statusMessage = "端到端加密口令已写入系统钥匙串（云端全程仅见密文）。"
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func clearE2EEPassphrase() {
        do {
            try environment.clearSyncE2EEPassphrase()
            e2eePassphraseInput = ""
            hasSavedE2EEPassphrase = false
            statusMessage = "已清除本地端到端加密口令。"
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func saveToken() {
        let trimmed = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try environment.saveSyncAuthToken(trimmed)
            tokenInput = ""
            hasSavedToken = true
            errorMessage = nil
            statusMessage = "同步令牌已加密写入系统钥匙串。"
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func clearToken() {
        do {
            try environment.clearSyncAuthToken()
            tokenInput = ""
            hasSavedToken = false
            statusMessage = "已从系统钥匙串清除同步令牌。"
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func copyCoupleInvite() {
        persistCloudConfigDraft()
        let base = cloudBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let room = cloudRoomCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !room.isEmpty else {
            errorMessage = "请先填写中继服务地址和共享空间邀请码。"
            return
        }
        let payload = CoupleSyncInvitePayload(
            baseURL: base,
            roomCode: room,
            sharedLedgerID: environment.activeLedgerID.uuidString
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(payload),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        UIPasteboard.general.string = text
        errorMessage = nil
        statusMessage = "已复制当前账本邀请配置（不含 Token）。伴侣点击「粘贴伴侣邀请」并填入同一 Token 即可共享。"
    }

    private func pasteCoupleInvite() {
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              let data = raw.data(using: .utf8),
              let payload = try? JSONDecoder().decode(CoupleSyncInvitePayload.self, from: data) else {
            errorMessage = "剪贴板中未检测到有效的邀请配置 JSON。"
            return
        }
        cloudBaseURL = payload.baseURL
        cloudRoomCode = payload.roomCode
        cloudSharedLedgerID = payload.sharedLedgerID
        cloudEnabled = true
        persistCloudConfigDraft()
        errorMessage = nil
        statusMessage = "已导入伴侣邀请配置，请保存同一访问 Token 后点击「拉取并同步共享账本」。"
        reloadState()
    }

    private func runHealthCheck() {
        persistCloudConfigDraft()
        isTestingHealth = true
        errorMessage = nil
        statusMessage = nil
        let adapter = environment.makeHTTPSyncAdapter()
        Task {
            do {
                let reply = try await adapter.healthCheck()
                isTestingHealth = false
                statusMessage = "中继连通正常：\(reply)"
            } catch {
                isTestingHealth = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func runCloudSyncNow() {
        persistCloudConfigDraft()
        isCloudSyncing = true
        errorMessage = nil
        statusMessage = nil
        let adapter = environment.makeHTTPSyncAdapter()
        let syncEngine = environment.syncEngine
        let inviteUUID = UUID(uuidString: cloudSharedLedgerID.trimmingCharacters(in: .whitespacesAndNewlines))
        let targetLedgerID = inviteUUID ?? environment.activeLedgerID

        Task {
            do {
                let summary = try await syncEngine.sync(ledgerID: targetLedgerID, adapter: adapter)
                if let inviteUUID,
                   let ledgers = try? environment.ledgerRepository.listLedgers(),
                   ledgers.contains(where: { $0.id == inviteUUID }) {
                    environment.activeLedgerID = inviteUUID
                    cloudSharedLedgerID = ""
                    persistCloudConfigDraft()
                }
                environment.notifyMutation()
                isCloudSyncing = false
                let detail = "推送 \(summary.pushedCount) 条 · 拉取 \(summary.pulledCount) 条 · 应用 \(summary.appliedCount) 条 · 冲突 \(summary.conflictCount) 条"
                lastSyncDetail = "上次云同步（\(Self.formatTimestamp(summary.syncedAt))）：\(detail)"
                statusMessage = "云端双向同步完成：\(detail)"
                reloadState()
            } catch {
                isCloudSyncing = false
                errorMessage = error.localizedDescription
                reloadState()
            }
        }
    }

    private func resetTransientStateForLedgerSwitch() {
        cancelSelfCheck()
        selfCheckResult = nil
        expandedConflictIDs = []
        resolvingConflictID = nil
        statusMessage = nil
        errorMessage = nil
    }

    private static func formatTimestamp(_ ms: Int64) -> String {
        timestampFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0))
    }

    private static func prettyPrintedJSON(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(object),
              let prettyData = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .sortedKeys]
              ),
              let formatted = String(data: prettyData, encoding: .utf8) else {
            return raw
        }
        return formatted
    }

    private static func entityDisplayName(for rawType: String) -> String {
        switch SyncableEntityType(rawValue: rawType) {
        case .ledger: "账本"
        case .ledgerMember: "账本成员"
        case .account: "账户"
        case .category: "分类"
        case .transaction: "交易"
        case .transactionSplit: "拆分明细"
        case .reimbursementLink: "报销关联"
        case .budget: "预算"
        case .recurringRule: "周期规则"
        case nil: rawType
        }
    }

    private static func friendlySyncError(_ error: Error) -> String {
        if let syncError = error as? SyncEngineError {
            switch syncError {
            case .conflictNotFound:
                return "未找到该冲突记录，可能已被移除。"
            case .conflictAlreadyResolved:
                return "该冲突已经处理过了。"
            case .invalidPayload(let entityType, _):
                return "冲突快照格式无效（\(entityDisplayName(for: entityType))）。"
            case .crossLedgerMismatch:
                return "检测到跨账本数据不匹配，已拒绝操作。"
            case .unsupportedEntityType(let entityType):
                return "不支持的同步实体类型：\(entityType)。"
            }
        }
        return friendlyAppError(error)
    }
}

private struct SelfCheckStep: Identifiable, Sendable {
    let id = UUID()
    let title: String
    let detail: String
    let passed: Bool
}

private struct SyncContractSelfCheckReport: Sendable {
    let passed: Bool
    let durationMs: Int64
    let totalPushed: Int
    let totalPulled: Int
    let conflictsArchived: Int
    let conflictsResolved: Int
    let echoOutboxRows: Int
    let steps: [SelfCheckStep]
    let failureReason: String?
}

private enum SyncContractSelfCheck {
    static func run() async -> SyncContractSelfCheckReport {
        let clock = ContinuousClock()
        let start = clock.now
        var steps: [SelfCheckStep] = []
        var totalPushed = 0
        var totalPulled = 0
        var conflictsArchived = 0
        var conflictsResolved = 0
        var echoOutboxRows = 0

        func makeReport(passed: Bool, failureReason: String? = nil) -> SyncContractSelfCheckReport {
            let elapsed = start.duration(to: clock.now)
            let durationMs = elapsed.components.seconds * 1000
                + elapsed.components.attoseconds / 1_000_000_000_000_000
            return SyncContractSelfCheckReport(
                passed: passed,
                durationMs: max(0, durationMs),
                totalPushed: totalPushed,
                totalPulled: totalPulled,
                conflictsArchived: conflictsArchived,
                conflictsResolved: conflictsResolved,
                echoOutboxRows: echoOutboxRows,
                steps: steps,
                failureReason: failureReason
            )
        }

        do {
            let dbA = try DatabaseManager.inMemory()
            let dbB = try DatabaseManager.inMemory()
            let relay = InMemorySyncRelay()
            let syncA = SyncEngine(database: dbA)
            let syncB = SyncEngine(database: dbB)
            let adapterA = MockSyncAdapter(relay: relay, deviceID: "selfcheck-device-a", adapterID: "in_memory_relay")
            let adapterB = MockSyncAdapter(relay: relay, deviceID: "selfcheck-device-b", adapterID: "in_memory_relay")

            // Deterministic UUIDs guarantee stable LWW tie-break even if two edits share the same millisecond.
            let userA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
            let userB = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

            let ledgerRepoA = LedgerRepository(database: dbA)
            let accountRepoA = AccountRepository(database: dbA)
            let txRepoA = TransactionRepository(database: dbA)
            let accountRepoB = AccountRepository(database: dbB)
            let txRepoB = TransactionRepository(database: dbB)

            // 1. Seed shared ledger + debit card + expense on Device A, push to relay, pull onto Device B.
            let sharedLedger = try ledgerRepoA.createLedger(
                name: "自检共享账本",
                kind: .sharedReserved,
                currencyCode: "CNY",
                ownerID: userA
            )
            let foodCategory = try ledgerRepoA.listCategories(ledgerID: sharedLedger.id)
                .first { $0.direction == .expense && $0.name == "餐饮" }
            let bankCard = try accountRepoA.createAccount(
                CreateAccountInput(
                    ledgerID: sharedLedger.id,
                    name: "联名借记卡",
                    type: .debitCard,
                    initialBalanceMinor: 50_000,
                    actorID: userA
                )
            )
            let occurredAtMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
            let createdExpense = try txRepoA.createExpense(
                CreateExpenseInput(
                    ledgerID: sharedLedger.id,
                    accountID: bankCard.id,
                    categoryID: foodCategory?.id,
                    amountMinor: 10_000,
                    occurredAtMs: occurredAtMs,
                    merchant: "自检商户",
                    note: "初始消费",
                    actorID: userA
                )
            ).transaction

            let pushInitial = try await syncA.sync(ledgerID: sharedLedger.id, adapter: adapterA)
            totalPushed += pushInitial.pushedCount
            let pullInitial = try await syncB.sync(ledgerID: sharedLedger.id, adapter: adapterB)
            totalPulled += pullInitial.pulledCount

            let outboxAfterPullB = try syncB.pendingOutboxCount(ledgerID: sharedLedger.id)
            echoOutboxRows += outboxAfterPullB
            let pulledExpenseB = try txRepoB.fetchLedgerTransactions(ledgerID: sharedLedger.id, fromMs: nil, toMs: nil)
                .first { $0.transaction.id == createdExpense.id }?.transaction

            let step1Passed = pushInitial.pushedCount > 0
                && pullInitial.appliedCount == pushInitial.pushedCount
                && pulledExpenseB?.amountMinor == 10_000
                && outboxAfterPullB == 0
            steps.append(
                SelfCheckStep(
                    title: "1. 初始推送/拉取与零回声检查",
                    detail: "推送 \(pushInitial.pushedCount) 条，拉取应用 \(pullInitial.appliedCount) 条，B 端回声 Outbox \(outboxAfterPullB) 条",
                    passed: step1Passed
                )
            )
            if !step1Passed {
                return makeReport(passed: false, failureReason: "初始同步校验未通过：数据未完整到达 B 端或产生回声 Outbox。")
            }

            // 2. Concurrent offline edits on Device A (120.00) and Device B (180.00, later timestamp & higher actor tie-break).
            _ = try txRepoA.updateTransaction(
                UpdateTransactionInput(
                    transactionID: createdExpense.id,
                    amountMinor: 12_000,
                    occurredAtMs: occurredAtMs,
                    accountID: bankCard.id,
                    categoryID: foodCategory?.id,
                    merchant: "自检商户",
                    note: "设备 A 修改",
                    actorID: userA
                )
            )
            try await Task.sleep(for: .milliseconds(5))
            _ = try txRepoB.updateTransaction(
                UpdateTransactionInput(
                    transactionID: createdExpense.id,
                    amountMinor: 18_000,
                    occurredAtMs: occurredAtMs,
                    accountID: bankCard.id,
                    categoryID: foodCategory?.id,
                    merchant: "自检商户",
                    note: "设备 B 修改",
                    actorID: userB
                )
            )

            let pushAEdit = try await syncA.sync(ledgerID: sharedLedger.id, adapter: adapterA)
            totalPushed += pushAEdit.pushedCount
            let syncBConverge = try await syncB.sync(ledgerID: sharedLedger.id, adapter: adapterB)
            totalPushed += syncBConverge.pushedCount
            totalPulled += syncBConverge.pulledCount
            let syncAConverge = try await syncA.sync(ledgerID: sharedLedger.id, adapter: adapterA)
            totalPushed += syncAConverge.pushedCount
            totalPulled += syncAConverge.pulledCount

            let txAAfterConverge = try txRepoA.fetchLedgerTransactions(ledgerID: sharedLedger.id, fromMs: nil, toMs: nil)
                .first { $0.transaction.id == createdExpense.id }?.transaction
            let txBAfterConverge = try txRepoB.fetchLedgerTransactions(ledgerID: sharedLedger.id, fromMs: nil, toMs: nil)
                .first { $0.transaction.id == createdExpense.id }?.transaction
            let conflictsA = try syncA.listConflicts(ledgerID: sharedLedger.id, includeResolved: false)
            let conflictsB = try syncB.listConflicts(ledgerID: sharedLedger.id, includeResolved: false)
            let outboxConvergeA = try syncA.pendingOutboxCount(ledgerID: sharedLedger.id)
            let outboxConvergeB = try syncB.pendingOutboxCount(ledgerID: sharedLedger.id)
            echoOutboxRows += outboxConvergeA + outboxConvergeB
            conflictsArchived = conflictsA.count + conflictsB.count

            let step2Passed = txAAfterConverge?.amountMinor == 18_000
                && txBAfterConverge?.amountMinor == 18_000
                && txAAfterConverge?.note == "设备 B 修改"
                && txBAfterConverge?.note == "设备 B 修改"
                && conflictsA.count == 1
                && conflictsB.count == 1
                && outboxConvergeA == 0
                && outboxConvergeB == 0
            steps.append(
                SelfCheckStep(
                    title: "2. 并发离线编辑 LWW 收敛与冲突留档",
                    detail: "双端收敛为 \(Money.format(txAAfterConverge?.amountMinor ?? 0, currencyCode: "CNY"))，冲突归档 A:\(conflictsA.count) / B:\(conflictsB.count)",
                    passed: step2Passed
                )
            )
            if !step2Passed || conflictsA.isEmpty {
                return makeReport(passed: false, failureReason: "并发编辑未按 LWW 一致收敛，或未归档被覆盖快照。")
            }

            // 3. Restore discarded snapshot on Device A and propagate back to Device B.
            try syncA.resolveConflict(
                id: conflictsA[0].id,
                choice: .restoreDiscardedSnapshot,
                actorID: userA
            )
            let unresolvedAfterRestoreA = try syncA.listConflicts(ledgerID: sharedLedger.id, includeResolved: false).count
            let resolvedAfterRestoreA = try syncA.listConflicts(ledgerID: sharedLedger.id, includeResolved: true)
                .filter(\.resolved)
                .count
            conflictsResolved = resolvedAfterRestoreA

            let pushRestoreA = try await syncA.sync(ledgerID: sharedLedger.id, adapter: adapterA)
            totalPushed += pushRestoreA.pushedCount
            let pullRestoreB = try await syncB.sync(ledgerID: sharedLedger.id, adapter: adapterB)
            totalPulled += pullRestoreB.pulledCount

            let txARestored = try txRepoA.fetchLedgerTransactions(ledgerID: sharedLedger.id, fromMs: nil, toMs: nil)
                .first { $0.transaction.id == createdExpense.id }?.transaction
            let txBRestored = try txRepoB.fetchLedgerTransactions(ledgerID: sharedLedger.id, fromMs: nil, toMs: nil)
                .first { $0.transaction.id == createdExpense.id }?.transaction
            let balanceA = try accountRepoA.listAccountBalances(ledgerID: sharedLedger.id, includeArchived: true)
                .first { $0.account.id == bankCard.id }?.balanceMinor
            let balanceB = try accountRepoB.listAccountBalances(ledgerID: sharedLedger.id, includeArchived: true)
                .first { $0.account.id == bankCard.id }?.balanceMinor
            let outboxRestoreA = try syncA.pendingOutboxCount(ledgerID: sharedLedger.id)
            let outboxRestoreB = try syncB.pendingOutboxCount(ledgerID: sharedLedger.id)
            echoOutboxRows += outboxRestoreA + outboxRestoreB

            let step3Passed = unresolvedAfterRestoreA == 0
                && resolvedAfterRestoreA == 1
                && txARestored?.amountMinor == 12_000
                && txBRestored?.amountMinor == 12_000
                && txARestored?.note == "设备 A 修改"
                && txBRestored?.note == "设备 A 修改"
                && balanceA == 38_000
                && balanceB == 38_000
                && outboxRestoreA == 0
                && outboxRestoreB == 0
            steps.append(
                SelfCheckStep(
                    title: "3. 恢复被覆盖版本传播与余额核对",
                    detail: "双端恢复为 \(Money.format(txBRestored?.amountMinor ?? 0, currencyCode: "CNY"))，余额一致 \(Money.format(balanceB ?? 0, currencyCode: "CNY"))，回声 Outbox \(outboxRestoreA + outboxRestoreB) 条",
                    passed: step3Passed
                )
            )
            if !step3Passed {
                return makeReport(passed: false, failureReason: "恢复快照传播或余额一致性校验未通过。")
            }

            return makeReport(passed: true)
        } catch {
            steps.append(
                SelfCheckStep(
                    title: "执行中断",
                    detail: error.localizedDescription,
                    passed: false
                )
            )
            return makeReport(passed: false, failureReason: "自检过程中抛出异常：\(error)")
        }
    }
}
