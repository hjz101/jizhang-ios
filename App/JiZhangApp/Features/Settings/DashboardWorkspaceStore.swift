import Foundation
import SwiftUI

enum WorkspacePreset: String, Codable, CaseIterable, Identifiable {
    case minimal
    case balanced
    case pro

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .minimal: "极简记账"
        case .balanced: "均衡模式"
        case .pro: "全能财务官"
        }
    }
    var subtitle: String {
        switch self {
        case .minimal: "只留核心收支与流水，清爽零干扰"
        case .balanced: "保留安全额度、预算与高频洞察"
        case .pro: "全部 30+ 财务/地图/岛屿/推演模块展开"
        }
    }
}

struct DashboardWorkspaceConfig: Codable, Equatable {
    var preset: WorkspacePreset = .pro

    // Home LedgerTabView modules
    var showCockpitHero: Bool = true
    var showWorkReminder: Bool = true
    var showCompanionBanner: Bool = true
    var showRecurringReminder: Bool = true
    var showReflectionAlert: Bool = true

    // InsightsTabView modules
    var showAIAnalystBanner: Bool = true
    var showLifestyleHub: Bool = true
    var showGiftAndHealthHub: Bool = true
    var showLifeAdminHub: Bool = true
    var showBudgetPace: Bool = true
    var showTrendChart: Bool = true

    static func forPreset(_ preset: WorkspacePreset) -> DashboardWorkspaceConfig {
        switch preset {
        case .minimal:
            return DashboardWorkspaceConfig(
                preset: .minimal,
                showCockpitHero: false,
                showWorkReminder: false,
                showCompanionBanner: false,
                showRecurringReminder: false,
                showReflectionAlert: false,
                showAIAnalystBanner: false,
                showLifestyleHub: false,
                showGiftAndHealthHub: false,
                showLifeAdminHub: false,
                showBudgetPace: true,
                showTrendChart: true
            )
        case .balanced:
            return DashboardWorkspaceConfig(
                preset: .balanced,
                showCockpitHero: true,
                showWorkReminder: true,
                showCompanionBanner: true,
                showRecurringReminder: true,
                showReflectionAlert: false,
                showAIAnalystBanner: true,
                showLifestyleHub: false,
                showGiftAndHealthHub: true,
                showLifeAdminHub: false,
                showBudgetPace: true,
                showTrendChart: true
            )
        case .pro:
            return DashboardWorkspaceConfig(preset: .pro)
        }
    }
}
