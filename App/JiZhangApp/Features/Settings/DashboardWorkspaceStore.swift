import Foundation
import SwiftUI

enum WorkspacePreset: String, Codable, CaseIterable, Identifiable {
    case minimal
    case balanced
    case pro

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .minimal: "极简纯净版"
        case .balanced: "打工人清醒版"
        case .pro: "全能大卡模式"
        }
    }
    var subtitle: String {
        switch self {
        case .minimal: "默认全关扩展，只留核心大卡与流水，需要啥自己挑"
        case .balanced: "开启安全额度驾驶舱、工时、物品与 AI 问数"
        case .pro: "百宝箱 14 张功能大卡全部点亮，主屏依旧清爽"
        }
    }
}

enum ToolboxCardID: String, Codable, CaseIterable, Identifiable, Hashable {
    case wealth
    case ownedItems
    case aiAnalyst
    case coupleSync
    case giftLedger
    case healthStress
    case specialProjects
    case spendingMap
    case financeIsland
    case insuranceVault
    case lifeAdmin
    case priceBook
    case moodWrapped
    case workHours

    var id: String { rawValue }

    var groupTitle: String {
        switch self {
        case .workHours, .ownedItems, .priceBook, .lifeAdmin:
            "日常效率与生活资产"
        case .wealth, .aiAnalyst, .healthStress, .insuranceVault:
            "财富进阶与决策"
        case .coupleSync, .giftLedger, .specialProjects:
            "情侣、人情与专项"
        case .spendingMap, .financeIsland, .moodWrapped:
            "足迹、趣味与年度故事"
        }
    }

    var title: String {
        switch self {
        case .wealth: "财富全景"
        case .ownedItems: "我的物品"
        case .aiAnalyst: "AI 问数推演"
        case .coupleSync: "情侣与云同步"
        case .giftLedger: "人情随礼"
        case .healthStress: "财务体检"
        case .specialProjects: "专项项目账"
        case .spendingMap: "3D 足迹地图"
        case .financeIsland: "玻璃财务岛"
        case .insuranceVault: "家庭保单库"
        case .lifeAdmin: "会员与合约"
        case .priceBook: "底价囤货本"
        case .moodWrapped: "情绪与故事"
        case .workHours: "工时打卡"
        }
    }

    var subtitle: String {
        switch self {
        case .wealth: "持仓 · 房贷 · 净资产"
        case .ownedItems: "日均 / 单次回本追踪"
        case .aiAnalyst: "SQL 查账 · 5年现金流"
        case .coupleSync: "E2EE 加密 · AA 平账"
        case .giftLedger: "份子钱 · 智能回礼"
        case .healthStress: "6 维评分 · 失业压测"
        case .specialProjects: "旅行 · 装修 · 婚礼"
        case .spendingMap: "城市商圈热力足迹"
        case .financeIsland: "养宠 · 副本 · 勋章"
        case .insuranceVault: "保障矩阵 · 紧急理赔"
        case .lifeAdmin: "会员回本 · 到期雷达"
        case .priceBook: "历史神价 · 补货预测"
        case .moodWrapped: "心情日记 · 年度报告"
        case .workHours: "时薪折算 · 加班打卡"
        }
    }

    var systemImage: String {
        switch self {
        case .wealth: "chart.line.uptrend.xyaxis.circle.fill"
        case .ownedItems: "shippingbox.circle.fill"
        case .aiAnalyst: "sparkles"
        case .coupleSync: "heart.text.square.fill"
        case .giftLedger: "gift.circle.fill"
        case .healthStress: "heart.text.clipboard.fill"
        case .specialProjects: "airplane.circle.fill"
        case .spendingMap: "map.fill"
        case .financeIsland: "sun.max.fill"
        case .insuranceVault: "cross.case.circle.fill"
        case .lifeAdmin: "crown.fill"
        case .priceBook: "tag.circle.fill"
        case .moodWrapped: "book.pages.fill"
        case .workHours: "clock.badge.checkmark.fill"
        }
    }

    var tintColor: Color {
        switch self {
        case .wealth: .teal
        case .ownedItems: .cyan
        case .aiAnalyst: .purple
        case .coupleSync: .pink
        case .giftLedger: .red
        case .healthStress: .green
        case .specialProjects: .orange
        case .spendingMap: .blue
        case .financeIsland: .mint
        case .insuranceVault: .teal
        case .lifeAdmin: .orange
        case .priceBook: .indigo
        case .moodWrapped: .pink
        case .workHours: .blue
        }
    }
}

struct DashboardWorkspaceConfig: Codable, Equatable {
    var preset: WorkspacePreset = .minimal

    // Enabled Bento Big Cards in Toolbox (default: empty — minimal opt-in)
    var enabledToolboxCardIDs: Set<String> = []

    // Home LedgerTabView modules (default: minimal clean big cards)
    var showCockpitHero: Bool = false
    var showWorkReminder: Bool = false
    var showCompanionBanner: Bool = false
    var showRecurringReminder: Bool = false
    var showReflectionAlert: Bool = false

    // InsightsTabView core modules
    var showBudgetPace: Bool = true
    var showTrendChart: Bool = true

    func isToolboxCardEnabled(_ id: ToolboxCardID) -> Bool {
        enabledToolboxCardIDs.contains(id.rawValue)
    }

    mutating func toggleToolboxCard(_ id: ToolboxCardID) {
        if enabledToolboxCardIDs.contains(id.rawValue) {
            enabledToolboxCardIDs.remove(id.rawValue)
        } else {
            enabledToolboxCardIDs.insert(id.rawValue)
        }
        if enabledToolboxCardIDs.isEmpty && !showCockpitHero {
            preset = .minimal
        } else if enabledToolboxCardIDs.count == ToolboxCardID.allCases.count {
            preset = .pro
        } else {
            preset = .balanced
        }
    }

    static func forPreset(_ preset: WorkspacePreset) -> DashboardWorkspaceConfig {
        switch preset {
        case .minimal:
            return DashboardWorkspaceConfig(
                preset: .minimal,
                enabledToolboxCardIDs: [],
                showCockpitHero: false,
                showWorkReminder: false,
                showCompanionBanner: false,
                showRecurringReminder: false,
                showReflectionAlert: false,
                showBudgetPace: true,
                showTrendChart: true
            )
        case .balanced:
            return DashboardWorkspaceConfig(
                preset: .balanced,
                enabledToolboxCardIDs: Set([
                    ToolboxCardID.workHours.rawValue,
                    ToolboxCardID.ownedItems.rawValue,
                    ToolboxCardID.aiAnalyst.rawValue,
                    ToolboxCardID.coupleSync.rawValue
                ]),
                showCockpitHero: true,
                showWorkReminder: true,
                showCompanionBanner: true,
                showRecurringReminder: true,
                showReflectionAlert: false,
                showBudgetPace: true,
                showTrendChart: true
            )
        case .pro:
            return DashboardWorkspaceConfig(
                preset: .pro,
                enabledToolboxCardIDs: Set(ToolboxCardID.allCases.map(\.rawValue)),
                showCockpitHero: true,
                showWorkReminder: true,
                showCompanionBanner: true,
                showRecurringReminder: true,
                showReflectionAlert: true,
                showBudgetPace: true,
                showTrendChart: true
            )
        }
    }
}
