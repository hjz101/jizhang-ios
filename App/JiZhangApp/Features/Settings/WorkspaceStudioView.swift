import SwiftUI

struct WorkspaceStudioView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        @Bindable var env = environment
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 16) {
                    presetPickerCard(accent: accent)

                    NavigationLink {
                        ToolboxBentoHubView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "square.grid.2x2.fill")
                                .font(.title2)
                                .foregroundStyle(accent)
                                .frame(width: 44, height: 44)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(accent.opacity(0.15)))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("百宝箱 · 按需挑选功能大卡")
                                    .font(.headline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("当前已启用 \(environment.workspaceConfig.enabledToolboxCardIDs.count) / \(ToolboxCardID.allCases.count) 张大卡")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .liquidGlassTintedCard(tint: accent, padding: 16, cornerRadius: 24)
                    }
                    .buttonStyle(.plain)

                    homeModulesCard($env, accent: accent)
                    insightsModulesCard($env, accent: accent)
                    themeQuickPickerCard(accent: accent)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("大卡片布局与模式")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func presetPickerCard(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            GlassSectionHeader(title: "一键切换整套模式", trailing: environment.workspaceConfig.preset.displayName)

            ForEach(WorkspacePreset.allCases) { preset in
                let selected = environment.workspaceConfig.preset == preset
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        environment.workspaceConfig = DashboardWorkspaceConfig.forPreset(preset)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(selected ? accent : .secondary)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.displayName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(preset.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(selected ? accent.opacity(0.14) : Color.primary.opacity(0.04))
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .cardContainerStyle(padding: 18, cornerRadius: 26)
    }

    private func homeModulesCard(_ env: Bindable<AppEnvironment>, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            GlassSectionHeader(title: "首页「明细」大卡开关")

            Toggle("安全可支配驾驶舱大卡（关闭则显示极简月度大卡）", isOn: env.workspaceConfig.showCockpitHero)
            Divider().opacity(0.4)
            Toggle("每日工时未打卡提醒", isOn: env.workspaceConfig.showWorkReminder)
            Divider().opacity(0.4)
            Toggle("毒舌 / 温柔陪伴点评大卡", isOn: env.workspaceConfig.showCompanionBanner)
            Divider().opacity(0.4)
            Toggle("即将到期固定账单提醒", isOn: env.workspaceConfig.showRecurringReminder)
            Divider().opacity(0.4)
            Toggle("7 天后大额消费后悔复盘提醒", isOn: env.workspaceConfig.showReflectionAlert)
        }
        .font(.subheadline)
        .tint(accent)
        .cardContainerStyle(padding: 18, cornerRadius: 26)
    }

    private func insightsModulesCard(_ env: Bindable<AppEnvironment>, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            GlassSectionHeader(title: "「洞察」核心大卡开关")

            Toggle("月度预算节奏大卡", isOn: env.workspaceConfig.showBudgetPace)
            Divider().opacity(0.4)
            Toggle("年度收支趋势大图卡", isOn: env.workspaceConfig.showTrendChart)
        }
        .font(.subheadline)
        .tint(accent)
        .cardContainerStyle(padding: 18, cornerRadius: 26)
    }

    private func themeQuickPickerCard(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            GlassSectionHeader(title: "液态玻璃主题氛围")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(AppThemeAccent.allCases) { theme in
                        let selected = environment.themeAccent == theme
                        let color = theme.accentColor(for: colorScheme)
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                environment.themeAccent = theme
                            }
                        } label: {
                            VStack(spacing: 6) {
                                Circle()
                                    .fill(color.gradient)
                                    .frame(width: 36, height: 36)
                                    .overlay(
                                        Circle().stroke(selected ? Color.primary : Color.clear, lineWidth: 2.5)
                                    )
                                Text(theme.displayName)
                                    .font(.caption2.weight(selected ? .bold : .regular))
                                    .foregroundStyle(selected ? .primary : .secondary)
                            }
                            .padding(.vertical, 4)
                            .padding(.horizontal, 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .cardContainerStyle(padding: 18, cornerRadius: 26)
    }
}
