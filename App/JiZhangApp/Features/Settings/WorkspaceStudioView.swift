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
                LazyVStack(spacing: 14) {
                    presetPickerCard($env, accent: accent)
                    homeModulesCard($env, accent: accent)
                    insightsModulesCard($env, accent: accent)
                    themeQuickPickerCard($env, accent: accent)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("工作台自定义与模式")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func presetPickerCard(_ env: Bindable<AppEnvironment>, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "一键工作台模式预设", trailing: environment.workspaceConfig.preset.displayName)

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
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(selected ? accent.opacity(0.14) : Color.primary.opacity(0.04))
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func homeModulesCard(_ env: Bindable<AppEnvironment>, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "首页「明细」模块开关")

            Toggle("安全可支配驾驶舱卡片（关闭则显示极简月度卡）", isOn: env.workspaceConfig.showCockpitHero)
            Divider().opacity(0.4)
            Toggle("每日工时未打卡提醒横幅", isOn: env.workspaceConfig.showWorkReminder)
            Divider().opacity(0.4)
            Toggle("毒舌 / 温柔陪伴点评卡片", isOn: env.workspaceConfig.showCompanionBanner)
            Divider().opacity(0.4)
            Toggle("即将到期固定账单横幅", isOn: env.workspaceConfig.showRecurringReminder)
            Divider().opacity(0.4)
            Toggle("7 天后大额消费后悔复盘提醒", isOn: env.workspaceConfig.showReflectionAlert)
        }
        .font(.subheadline)
        .tint(accent)
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func insightsModulesCard(_ env: Bindable<AppEnvironment>, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "「洞察」页模块开关")

            Toggle("AI 财务问数 (SQL) & 现金流推演入口", isOn: env.workspaceConfig.showAIAnalystBanner)
            Divider().opacity(0.4)
            Toggle("3D 足迹地图 / 专项账本 / 玻璃岛屿探索栏", isOn: env.workspaceConfig.showLifestyleHub)
            Divider().opacity(0.4)
            Toggle("人情随礼账簿 & 财务健康体检压力测试入口", isOn: env.workspaceConfig.showGiftAndHealthHub)
            Divider().opacity(0.4)
            Toggle("家庭保单 / 会员回本 / 底价囤货 / 情绪年度故事", isOn: env.workspaceConfig.showLifeAdminHub)
            Divider().opacity(0.4)
            Toggle("月度预算节奏卡片", isOn: env.workspaceConfig.showBudgetPace)
            Divider().opacity(0.4)
            Toggle("年度收支趋势图表", isOn: env.workspaceConfig.showTrendChart)
        }
        .font(.subheadline)
        .tint(accent)
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func themeQuickPickerCard(_ env: Bindable<AppEnvironment>, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "液态玻璃主题氛围")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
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
                                    .frame(width: 34, height: 34)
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
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }
}
