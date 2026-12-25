import AppIntents
import LedgerCore
import PhotosUI
import SwiftUI

struct AutomationSetupView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    private enum TestBenchMode: String, CaseIterable, Identifiable {
        case bankSMS
        case screenshotOCR

        var id: String { rawValue }
        var title: String {
            switch self {
            case .bankSMS: "银行短信"
            case .screenshotOCR: "支付截图 OCR"
            }
        }
    }

    @State private var testMode: TestBenchMode = .bankSMS
    @State private var smsTestText: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var ocrLines: [String] = []
    @State private var parsedDraft: ParsedAutomationDraft?
    @State private var testStatusMessage: String?
    @State private var testErrorMessage: String?
    @State private var isRunningOCR: Bool = false
    @State private var isEnqueuing: Bool = false
    @State private var ocrGeneration: UUID = UUID()
    @State private var didEnqueueDraft: Bool = false
    @State private var showOCRLines: Bool = false

    @State private var baseURLDraft: String = ""
    @State private var modelDraft: String = ""
    @State private var apiKeyInput: String = ""
    @State private var hasSavedAPIKey: Bool = false
    @State private var aiStatusMessage: String?
    @State private var aiErrorMessage: String?
    @State private var isUpdatingKeychain: Bool = false
    @State private var bundledShortcuts: [URL] = []
    @State private var shortcutActionMessage: String?

    private static let sampleCCBSMS = "【建设银行】您尾号1234的龙卡储蓄卡4月12日12:30消费支出人民币38.50元（星巴克），活期余额9876.50元。"

    var body: some View {
        @Bindable var env = environment

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    shortcutsQuickLaunchSection

                    shortcutsGuideSection

                    testBenchSection

                    smartParsingSettingsSection($env)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("自动化与智能解析")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            syncSettingsState()
            bundledShortcuts = StagedBillImportStore.bundledSignedShortcuts()
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            runScreenshotOCR(for: newItem)
        }
        .onChange(of: testMode) { _, _ in
            ocrGeneration = UUID()
            isRunningOCR = false
            selectedPhotoItem = nil
            ocrLines = []
            parsedDraft = nil
            testStatusMessage = nil
            testErrorMessage = nil
            didEnqueueDraft = false
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
    }

    // MARK: - Quick Launch Shortcuts Card

    private var shortcutsQuickLaunchSection: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(
                title: "一键打开苹果快捷指令",
                trailing: "iOS 26 原生直达"
            )

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.title3)
                        .foregroundStyle(accent)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(accent.opacity(0.15)))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("快捷指令动作集合")
                            .font(.subheadline.weight(.semibold))
                        Text("免签名、100% 离线可用，直达记账全部 4 个快捷指令。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                ShortcutsLink()
                    .frame(maxWidth: .infinity)

                Divider().opacity(0.5)

                if !bundledShortcuts.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("已内置签名快捷指令模板")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        ForEach(bundledShortcuts, id: \.path) { shortcutURL in
                            HStack(spacing: 10) {
                                Label(
                                    shortcutURL.deletingPathExtension().lastPathComponent,
                                    systemImage: "sparkles"
                                )
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)

                                Spacer()

                                ShareLink(item: shortcutURL) {
                                    Text("导入 / 分享")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(accent)
                                        .padding(.horizontal, 12)
                                        .frame(height: 30)
                                }
                                .buttonStyle(.plain)
                                .glassEffect(.regular.interactive(), in: .capsule)
                            }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("未内置已签名 .shortcut 模板（iOS 15+ 拒绝未签名文件）。可在已登录 iCloud 的 Mac 上运行：")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("scripts/build_signed_shortcuts.sh")
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
                            )
                    }
                }

                Divider().opacity(0.5)

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            openShortcutsAutomation()
                        } label: {
                            Label("打开快捷指令自动化", systemImage: "arrow.up.forward.app.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 38)
                                .background(Capsule().fill(accent))
                        }
                        .buttonStyle(.plain)

                        Button {
                            UIPasteboard.general.string = "95533"
                            shortcutActionMessage = "已复制建行短信发件人号码 95533"
                        } label: {
                            Label("复制 95533", systemImage: "doc.on.doc")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 14)
                                .frame(height: 38)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                }

                if let shortcutActionMessage {
                    Label(shortcutActionMessage, systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                }
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)
        }
    }

    // MARK: - Step-by-step Shortcuts Guide

    private var shortcutsGuideSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(
                title: "快捷指令配置指引（全程本机进程内运行）",
                trailing: "免 App Group"
            )

            guideCard(
                step: "1",
                title: "Apple Pay 钱包「交易」自动化",
                icon: "wave.3.right.circle.fill",
                tint: .blue,
                intentTitle: "快速记账",
                steps: [
                    "打开系统「快捷指令」→「自动化」→「+」→ 选择「交易」。",
                    "勾选需要追踪的银行卡或交通卡，建议选择「立即运行」。",
                    "添加动作「快速记账」，分别传入「金额」「商户」「账户名称」。",
                    "若希望先核对再入账，保持「直接入账」关闭，草稿会自动进入待确认收件箱。"
                ]
            )

            guideCard(
                step: "2",
                title: "建行 95533 短信自动化",
                icon: "message.badge.filled.fill",
                tint: .orange,
                intentTitle: "解析银行动账短信",
                steps: [
                    "打开「快捷指令」→「自动化」→「+」→ 选择「信息」。",
                    "发件人填 95533（或其他银行号码），内容包含填「消费」或「支出」。",
                    "添加动作「解析银行动账短信」，将「短信内容」设为「快捷指令输入」。",
                    "验证码与非动账营销短信会自动过滤；开启「高置信度自动入账」可在唯一匹配账户时直接记账。"
                ]
            )

            guideCard(
                step: "3",
                title: "控制中心 / 轻点背面 / 操作按钮 · 自动记账",
                icon: "doc.text.viewfinder",
                tint: .purple,
                intentTitle: "识别支付截图记账",
                steps: [
                    "在「快捷指令」新建「记账-自动记账」，按顺序添加 5 个动作：",
                    "① 显示控制中心（改为「隐藏」）→ ② 等待 1 秒（避免截到控制中心画面）。",
                    "③ 截屏 → ④ 从输入获取图像（输入选「截屏」）。",
                    "⑤ 添加记账动作「识别支付截图记账」，「支付截图」选「图像」，开启「高置信度自动入账」。",
                    "绑定到「控制中心 / 轻点背面 / 操作按钮」后，微信支付宝付款页一键触发，顶部直接弹出入账结果！"
                ]
            )

            guideCard(
                step: "4",
                title: "快捷指令智能导入账单文件",
                icon: "tray.and.arrow.down.fill",
                tint: .teal,
                intentTitle: "智能导入账单文件",
                steps: [
                    "在「快捷指令」新建快捷指令，添加「选择文件」或开启「在共享表单中显示」接收微信/支付宝/建行账单。",
                    "添加动作「智能导入账单文件」，将「账单文件」参数连接为上一步的文件（支持 ZIP/CSV/XLSX/PDF）。",
                    "运行后将自动暂存至本机沙盒并打开「账单导入中心」，无需手动再选文件。",
                    "加密 ZIP 会自动弹出解压密码输入框，未知表格自动进入通用列映射，已知账单直接去重预览。"
                ]
            )
        }
    }

    private func guideCard(
        step: String,
        title: String,
        icon: String,
        tint: Color,
        intentTitle: String,
        steps: [String]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(tint.opacity(0.15)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("步骤 \(step) · \(title)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("动作名称：\(intentTitle)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(tint)
                }

                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, line in
                    HStack(alignment: .top, spacing: 6) {
                        Text("\(index + 1).")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 22)
    }

    // MARK: - Local Parser Test Bench

    private var testBenchSection: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "本地解析测试台", trailing: "100% 离线")

            VStack(alignment: .leading, spacing: 12) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(TestBenchMode.allCases) { mode in
                            let isSelected = testMode == mode
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    testMode = mode
                                }
                            } label: {
                                Text(mode.title)
                                    .font(.caption.weight(isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? .white : .primary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 34)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? accent.opacity(0.92) : .clear)
                                    )
                            }
                            .buttonStyle(.plain)
                            .glassEffect(
                                isSelected ? .regular.tint(accent).interactive() : .regular.interactive(),
                                in: .capsule
                            )
                        }
                    }
                }

                if testMode == .bankSMS {
                    smsTestBench(accent: accent)
                } else {
                    screenshotOCRTestBench(accent: accent)
                }

                if let testErrorMessage {
                    Label(testErrorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.red.opacity(0.10))
                        )
                }

                if let draft = parsedDraft {
                    parsedDraftPreview(draft, accent: accent)
                }

                if let testStatusMessage {
                    HStack {
                        Label(testStatusMessage, systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                        Spacer()
                        if didEnqueueDraft {
                            NavigationLink("去查看") {
                                PendingInboxView()
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    private func smsTestBench(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(
                "粘贴建行 95533 或其他银行动账短信进行离线测试…",
                text: $smsTestText,
                axis: .vertical
            )
            .font(.subheadline)
            .lineLimit(3...6)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
            )

            HStack(spacing: 10) {
                Button {
                    smsTestText = Self.sampleCCBSMS
                    testErrorMessage = nil
                    testStatusMessage = nil
                    didEnqueueDraft = false
                } label: {
                    Text("填入建行示例")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)

                Spacer()

                Button {
                    runSMSTestParse()
                } label: {
                    Text("立即解析")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 36)
                        .background(
                            Capsule().fill(
                                smsTestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? Color.gray.opacity(0.45)
                                    : accent
                            )
                        )
                }
                .buttonStyle(.plain)
                .disabled(smsTestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isEnqueuing)
            }
        }
    }

    private func screenshotOCRTestBench(accent: Color) -> some View {
        let runningOCR = isRunningOCR
        return VStack(alignment: .leading, spacing: 10) {
            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                HStack(spacing: 8) {
                    if runningOCR {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text("正在执行本地 Vision OCR…")
                            .font(.subheadline.weight(.semibold))
                    } else {
                        Image(systemName: "photo.badge.plus")
                            .font(.subheadline.weight(.semibold))
                        Text("选择支付截图进行测试")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(Capsule().fill(accent))
            }
            .buttonStyle(.plain)
            .disabled(runningOCR || isEnqueuing)

            if !ocrLines.isEmpty {
                DisclosureGroup(isExpanded: $showOCRLines) {
                    Text(ocrLines.joined(separator: "\n"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
                        )
                        .padding(.top, 4)
                } label: {
                    Text("已识别 \(ocrLines.count) 行文本（点此展开）")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func parsedDraftPreview(_ draft: ParsedAutomationDraft, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("解析结果")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("置信度 \(draft.confidence)%")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(draft.confidence >= 85 ? environment.themeAccent.incomeColor(for: colorScheme) : .orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill((draft.confidence >= 85 ? environment.themeAccent.incomeColor(for: colorScheme) : Color.orange).opacity(0.14)))
            }

            HStack {
                Text(Self.kindLabel(draft.kind))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text(Money.format(draft.amountMinor, currencyCode: "CNY"))
                    .font(.headline.weight(.bold))
                    .monospacedDigit()
            }

            if let merchant = draft.merchant {
                previewRow(label: "商户", value: merchant)
            }
            if let hint = draft.accountHint {
                previewRow(label: "账户提示", value: hint)
            }
            if let last4 = draft.cardLast4 {
                previewRow(label: "卡号尾号", value: last4)
            }

            Button {
                enqueueTestDraft(draft)
            } label: {
                HStack(spacing: 6) {
                    if isEnqueuing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(accent)
                    }
                    Image(systemName: "tray.and.arrow.down")
                    Text("加入待确认收件箱测试")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .disabled(isEnqueuing || isRunningOCR)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.04))
        )
    }

    private func previewRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
        }
    }

    // MARK: - Tier 2 Smart Parsing Settings

    private func smartParsingSettingsSection(_ env: Bindable<AppEnvironment>) -> some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let hardwareAvailable = FoundationModelsParser.isHardwareAvailable
        let isURLWarningVisible = !baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !BYOKLLMParser.isAllowedEndpointString(baseURLDraft)

        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "Tier 2 智能解析设置", trailing: "默认纯本地规则")

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: env.useOnDeviceAI) {
                        Label("启用端侧 Apple Intelligence", systemImage: "cpu")
                            .font(.subheadline.weight(.medium))
                    }
                    .tint(accent)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(hardwareAvailable ? environment.themeAccent.incomeColor(for: colorScheme) : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(
                            hardwareAvailable
                                ? "当前设备支持 iOS 26 端侧 FoundationModels"
                                : "当前设备或模拟器暂不支持端侧模型（自动回退本地规则）"
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }

                Divider().opacity(0.55)

                VStack(alignment: .leading, spacing: 10) {
                    Toggle(
                        isOn: Binding(
                            get: { environment.byokConfiguration.isEnabled },
                            set: { enabled in
                                var next = environment.byokConfiguration
                                next.isEnabled = enabled
                                environment.byokConfiguration = next
                                aiStatusMessage = enabled ? "已开启 BYOK 云端解析（仅复杂语句按需调用）" : "已关闭 BYOK，当前零网络请求"
                                aiErrorMessage = nil
                            }
                        )
                    ) {
                        Label("启用 BYOK（自带 API Key）", systemImage: "key.fill")
                            .font(.subheadline.weight(.medium))
                    }
                    .tint(accent)

                    Text("默认关闭。开启前零网络请求；仅在复杂自然语言语句需要时调用。API Key 仅保存在系统钥匙串（Keychain），绝不写入数据库、UserDefaults 或备份包。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Base URL（OpenAI 兼容）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField(BYOKConfiguration.defaultBaseURL, text: $baseURLDraft)
                            .font(.subheadline)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
                            )
                            .onSubmit {
                                saveBYOKConfiguration()
                            }

                        if isURLWarningVisible {
                            Text("仅允许 HTTPS，或本机/局域网私有地址的 HTTP（如 localhost / 192.168.x.x），且不可包含账号密码。")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("模型名称")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField(BYOKConfiguration.defaultModel, text: $modelDraft)
                            .font(.subheadline)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
                            )
                            .onSubmit {
                                saveBYOKConfiguration()
                            }
                    }

                    Button {
                        saveBYOKConfiguration()
                    } label: {
                        Text("保存端点与模型配置")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)

                    Divider().opacity(0.4)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("API Key")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(hasSavedAPIKey ? "已保存至钥匙串" : "未设置 Key")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(hasSavedAPIKey ? environment.themeAccent.incomeColor(for: colorScheme) : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(
                                        (hasSavedAPIKey ? environment.themeAccent.incomeColor(for: colorScheme) : Color.secondary)
                                            .opacity(0.14)
                                    )
                                )
                        }

                        SecureField(hasSavedAPIKey ? "输入新 Key 以覆盖保存…" : "sk-…", text: $apiKeyInput)
                            .font(.subheadline)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
                            )

                        if environment.byokConfiguration.isEnabled && !hasSavedAPIKey {
                            Text("云端 HTTPS 端点需要设置 API Key；本机/局域网服务（如 Ollama）可留空。")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }

                        HStack(spacing: 10) {
                            Button {
                                saveAPIKey()
                            } label: {
                                Text("保存 Key")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .background(
                                        Capsule().fill(
                                            apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                                ? Color.gray.opacity(0.45)
                                                : accent
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(isUpdatingKeychain || apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            Button(role: .destructive) {
                                clearAPIKey()
                            } label: {
                                Text("清除 Key")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(hasSavedAPIKey ? .red : .secondary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .disabled(isUpdatingKeychain || !hasSavedAPIKey)
                        }
                    }

                    if let aiStatusMessage {
                        Label(aiStatusMessage, systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(environment.themeAccent.incomeColor(for: colorScheme))
                    }

                    if let aiErrorMessage {
                        Label(aiErrorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
            }
            .cardContainerStyle(padding: 14, cornerRadius: 22)
        }
    }

    // MARK: - Actions

    private func openShortcutsAutomation() {
        guard let automationURL = URL(string: "shortcuts://create-automation") else { return }
        openURL(automationURL) { accepted in
            if !accepted, let fallbackURL = URL(string: "shortcuts://") {
                openURL(fallbackURL)
            }
        }
    }

    private func syncSettingsState() {
        let config = environment.byokConfiguration
        baseURLDraft = config.baseURL
        modelDraft = config.model
        hasSavedAPIKey = environment.hasBYOKAPIKey()
    }

    private func runSMSTestParse() {
        testStatusMessage = nil
        didEnqueueDraft = false
        guard let draft = BankSMSParser.parse(smsTestText) else {
            parsedDraft = nil
            testErrorMessage = "未识别为有效的银行动账短信（验证码或营销短信会被过滤）。"
            return
        }
        parsedDraft = draft
        testErrorMessage = nil
    }

    private func runScreenshotOCR(for item: PhotosPickerItem) {
        let generation = UUID()
        ocrGeneration = generation
        isRunningOCR = true
        parsedDraft = nil
        ocrLines = []
        testStatusMessage = nil
        testErrorMessage = nil
        didEnqueueDraft = false

        Task {
            defer {
                if ocrGeneration == generation {
                    isRunningOCR = false
                    selectedPhotoItem = nil
                }
            }

            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    guard ocrGeneration == generation else { return }
                    testErrorMessage = "无法读取所选图片数据。"
                    return
                }
                let lines = try await VisionOCRService.recognizeTextLines(from: data)
                guard !Task.isCancelled, ocrGeneration == generation else { return }
                ocrLines = lines

                if let draft = PaymentScreenshotParser.parse(lines: lines) {
                    parsedDraft = draft
                } else {
                    testErrorMessage = "已完成 OCR（\(lines.count) 行），但未识别出有效支付金额。"
                }
            } catch {
                guard !Task.isCancelled, ocrGeneration == generation else { return }
                testErrorMessage = error.localizedDescription
            }
        }
    }

    private func enqueueTestDraft(_ draft: ParsedAutomationDraft) {
        guard !isEnqueuing else { return }
        isEnqueuing = true
        defer { isEnqueuing = false }

        let targetLedgerID = environment.activeLedgerID
        do {
            let accounts = try environment.accountRepository
                .listAccountBalances(ledgerID: targetLedgerID, asOfMs: nil, includeArchived: false)
                .map(\.account)
                .filter { $0.type != .receivable }

            let expectedDirection: CategoryDirection? = switch draft.kind {
            case .expense, .refund: .expense
            case .income: .income
            default: nil
            }
            let ruleMatch = try environment.merchantRuleRepository.match(
                ledgerID: targetLedgerID,
                merchant: draft.merchant ?? "",
                itemDescription: draft.note ?? "",
                direction: expectedDirection
            )

            let matchedAccountID = Self.matchAccountID(
                cardLast4: draft.cardLast4,
                accountHint: draft.accountHint,
                ruleDefaultAccountID: ruleMatch?.defaultAccountID,
                in: accounts
            )
            let matchedCategoryID = try Self.resolveCategoryID(
                ruleMatch: ruleMatch,
                for: draft.kind,
                ledgerID: targetLedgerID,
                ledgerRepository: environment.ledgerRepository
            )

            try environment.pendingInboxRepository.enqueue(
                ledgerID: targetLedgerID,
                draft: draft,
                matchedAccountID: matchedAccountID,
                matchedCategoryID: matchedCategoryID
            )
            environment.notifyMutation()
            didEnqueueDraft = true
            testErrorMessage = nil
            testStatusMessage = "已加入待确认收件箱"
        } catch {
            testErrorMessage = error.localizedDescription
            testStatusMessage = nil
        }
    }

    private func saveBYOKConfiguration() {
        let trimmedURL = baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = modelDraft.trimmingCharacters(in: .whitespacesAndNewlines)

        let resolvedURL = trimmedURL.isEmpty ? BYOKConfiguration.defaultBaseURL : trimmedURL
        let resolvedModel = trimmedModel.isEmpty ? BYOKConfiguration.defaultModel : trimmedModel

        guard BYOKLLMParser.isAllowedEndpointString(resolvedURL) else {
            aiErrorMessage = "Base URL 格式不合法，须为 HTTPS 或本机/局域网私有 HTTP 地址。"
            aiStatusMessage = nil
            return
        }

        var next = environment.byokConfiguration
        next.baseURL = resolvedURL
        next.model = resolvedModel
        environment.byokConfiguration = next
        baseURLDraft = resolvedURL
        modelDraft = resolvedModel
        aiErrorMessage = nil
        aiStatusMessage = "已保存端点与模型配置"
    }

    private func saveAPIKey() {
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isUpdatingKeychain else { return }
        isUpdatingKeychain = true
        defer { isUpdatingKeychain = false }

        do {
            try environment.saveBYOKAPIKey(trimmed)
            apiKeyInput = ""
            hasSavedAPIKey = environment.hasBYOKAPIKey()
            aiErrorMessage = nil
            aiStatusMessage = "API Key 已安全保存至系统钥匙串"
        } catch {
            aiErrorMessage = "保存 API Key 至钥匙串失败。"
            aiStatusMessage = nil
        }
    }

    private func clearAPIKey() {
        guard !isUpdatingKeychain else { return }
        isUpdatingKeychain = true
        defer { isUpdatingKeychain = false }

        do {
            try environment.clearBYOKAPIKey()
            apiKeyInput = ""
            hasSavedAPIKey = environment.hasBYOKAPIKey()
            aiErrorMessage = nil
            aiStatusMessage = "已从系统钥匙串清除 API Key"
        } catch {
            aiErrorMessage = "清除钥匙串 API Key 失败。"
            aiStatusMessage = nil
        }
    }

    // MARK: - Helpers

    private static func matchAccountID(
        cardLast4: String?,
        accountHint: String?,
        ruleDefaultAccountID: UUID?,
        in accounts: [Account]
    ) -> UUID? {
        if let last4 = cardLast4?.nonEmpty {
            let matches = accounts.filter { $0.name.contains(last4) }
            return matches.count == 1 ? matches[0].id : nil
        }
        if let hint = accountHint?.nonEmpty {
            let exact = accounts.filter { $0.name.compare(hint, options: .caseInsensitive) == .orderedSame }
            if exact.count == 1 { return exact[0].id }
            if exact.count > 1 { return nil }
            let contains = accounts.filter { $0.name.localizedCaseInsensitiveContains(hint) }
            return contains.count == 1 ? contains[0].id : nil
        }
        if let ruleDefaultAccountID, accounts.contains(where: { $0.id == ruleDefaultAccountID }) {
            return ruleDefaultAccountID
        }
        return nil
    }

    private static func resolveCategoryID(
        ruleMatch: MerchantRuleMatch?,
        for kind: TransactionKind,
        ledgerID: UUID,
        ledgerRepository: LedgerRepository
    ) throws -> UUID? {
        guard let candidateID = ruleMatch?.categoryID else { return nil }
        let direction: CategoryDirection? = switch kind {
        case .expense, .refund: .expense
        case .income: .income
        default: nil
        }
        guard let direction else { return nil }
        let categories = try ledgerRepository.listCategories(ledgerID: ledgerID, direction: direction)
        return categories.contains(where: { $0.id == candidateID }) ? candidateID : nil
    }

    private static func kindLabel(_ kind: TransactionKind) -> String {
        switch kind {
        case .expense: "支出"
        case .income: "收入"
        case .transfer: "转账"
        case .refund: "退款"
        case .reimbursementSettlement: "报销入账"
        case .salaryCredit: "工资入账"
        case .balanceAdjustment: "余额校准"
        }
    }
}
