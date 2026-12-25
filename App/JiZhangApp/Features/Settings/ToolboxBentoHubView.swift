import LedgerCore
import SwiftUI

struct ToolboxBentoHubView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var isManaging = false
    @State private var liveBadges: [ToolboxCardID: String] = [:]
    @State private var currencyCode = "CNY"

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    private var enabledCards: [ToolboxCardID] {
        ToolboxCardID.allCases.filter { environment.workspaceConfig.isToolboxCardEnabled($0) }
    }

    private var groupedAllCards: [(title: String, items: [ToolboxCardID])] {
        let order = [
            "日常效率与生活资产",
            "财富进阶与决策",
            "情侣、人情与专项",
            "足迹、趣味与年度故事"
        ]
        return order.map { group in
            (group, ToolboxCardID.allCases.filter { $0.groupTitle == group })
        }
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 18) {
                    if isManaging {
                        managementBanner(accent: accent)

                        ForEach(groupedAllCards, id: \.title) { group in
                            VStack(alignment: .leading, spacing: 10) {
                                GlassSectionHeader(title: group.title)
                                LazyVGrid(columns: columns, spacing: 14) {
                                    ForEach(group.items) { card in
                                        manageBentoCard(card)
                                    }
                                }
                            }
                        }
                    } else if enabledCards.isEmpty {
                        minimalEmptyHeroCard(accent: accent)
                    } else {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(enabledCards) { card in
                                NavigationLink {
                                    destinationView(for: card)
                                } label: {
                                    activeBentoCard(card)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                isManaging = true
                            }
                        } label: {
                            Label("添加或管理更多功能大卡（已开 \(enabledCards.count) / \(ToolboxCardID.allCases.count)）", systemImage: "plus.circle")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(accent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .cardContainerStyle(padding: 0, cornerRadius: 22)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 32)
            }
        }
        .navigationTitle(isManaging ? "挑选功能大卡" : "百宝箱")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        isManaging.toggle()
                    }
                } label: {
                    Text(isManaging ? "完成" : "管理大卡")
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            loadLiveBadges()
        }
    }

    private func minimalEmptyHeroCard(accent: Color) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 44))
                .foregroundStyle(accent.gradient)
                .padding(.top, 8)

            VStack(spacing: 6) {
                Text("当前处于「极简纯净模式」")
                    .font(.title3.weight(.bold))
                Text("全部 14 个扩展大模块已默认隐藏，让首页、洞察与资产保持极致清爽。用哪个再点亮哪个，关掉即隐身且数据不丢失。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 10) {
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        isManaging = true
                    }
                } label: {
                    Label("自由挑选我需要的功能大卡", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        environment.workspaceConfig = DashboardWorkspaceConfig.forPreset(.balanced)
                    }
                } label: {
                    Text("一键启用「打工人清醒版」常用 4 大卡")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Capsule().fill(accent.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }
        }
        .cardContainerStyle(padding: 24, cornerRadius: 28)
    }

    private func managementBanner(accent: Color) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("轻点任意大卡即可启用或隐藏")
                    .font(.subheadline.weight(.semibold))
                Text("已点亮 \(enabledCards.count) / \(ToolboxCardID.allCases.count) 张大卡")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("全关极简") {
                withAnimation(.snappy(duration: 0.2)) {
                    environment.workspaceConfig = DashboardWorkspaceConfig.forPreset(.minimal)
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .buttonStyle(.plain)

            Button("全选") {
                withAnimation(.snappy(duration: 0.2)) {
                    environment.workspaceConfig = DashboardWorkspaceConfig.forPreset(.pro)
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(accent))
            .buttonStyle(.plain)
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func activeBentoCard(_ card: ToolboxCardID) -> some View {
        let badge = liveBadges[card]
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                Image(systemName: card.systemImage)
                    .font(.title2)
                    .foregroundStyle(card.tintColor)
                    .frame(width: 42, height: 42)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(card.tintColor.opacity(0.16))
                    )
                Spacer(minLength: 4)
                if let badge, !badge.isEmpty {
                    Text(badge)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(card.tintColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(card.tintColor.opacity(0.14)))
                        .lineLimit(1)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(card.title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(card.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .liquidGlassTintedCard(tint: card.tintColor, padding: 16, cornerRadius: 24)
    }

    private func manageBentoCard(_ card: ToolboxCardID) -> some View {
        let enabled = environment.workspaceConfig.isToolboxCardEnabled(card)
        return Button {
            withAnimation(.snappy(duration: 0.18)) {
                environment.workspaceConfig.toggleToolboxCard(card)
            }
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    Image(systemName: card.systemImage)
                        .font(.title2)
                        .foregroundStyle(enabled ? card.tintColor : .secondary)
                        .frame(width: 40, height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill((enabled ? card.tintColor : Color.secondary).opacity(0.15))
                        )
                    Spacer()
                    Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(enabled ? Color.green : Color.secondary.opacity(0.45))
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(card.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(enabled ? .primary : .secondary)
                    Text(card.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 124, alignment: .topLeading)
            .liquidGlassTintedCard(
                tint: enabled ? card.tintColor : .secondary,
                padding: 15,
                cornerRadius: 24
            )
            .opacity(enabled ? 1.0 : 0.62)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: enabled)
    }

    @ViewBuilder
    private func destinationView(for card: ToolboxCardID) -> some View {
        switch card {
        case .wealth: WealthPanoramaView()
        case .ownedItems: OwnedItemsView()
        case .aiAnalyst: FinanceAnalystView()
        case .coupleSync: SyncStatusView()
        case .giftLedger: GiftLedgerView()
        case .healthStress: FinancialHealthView()
        case .specialProjects: SpecialProjectsView()
        case .spendingMap: SpendingMapView()
        case .financeIsland: FinanceIslandView()
        case .insuranceVault: InsuranceVaultView()
        case .lifeAdmin: LifeAdminVaultView()
        case .priceBook: PriceBookPantryView()
        case .moodWrapped: MoodWrappedView()
        case .workHours: WorkHoursHomeView()
        }
    }

    private func loadLiveBadges() {
        let lid = environment.activeLedgerID
        if let ledger = try? environment.ledgerRepository.listLedgers().first(where: { $0.id == lid }) {
            currencyCode = ledger.currencyCode
        }
        var badges: [ToolboxCardID: String] = [:]

        if let p = try? environment.wealthRepository.wealthPanorama(ledgerID: lid),
           (p.investmentMarketMinor > 0 || p.loanLiabilityMinor > 0) {
            badges[.wealth] = environment.maskedMoney(p.investmentMarketMinor, currencyCode: currencyCode)
        }
        if let items = try? environment.ownedItemRepository.summary(ledgerID: lid), items.activeCount > 0 {
            badges[.ownedItems] = "\(items.activeCount) 件"
        }
        if let gifts = try? environment.giftLedgerRepository.overview(ledgerID: lid), !gifts.pendingReciprocateContacts.isEmpty {
            badges[.giftLedger] = "待回 \(gifts.pendingReciprocateContacts.count)"
        }
        if let health = try? environment.financialHealthEngine.evaluateHealth(ledgerID: lid) {
            badges[.healthStress] = "\(health.overallScore)分·\(health.grade)"
        }
        if let projects = try? environment.specialProjectRepository.listProjects(ledgerID: lid), !projects.isEmpty {
            badges[.specialProjects] = "\(projects.count) 个"
        }
        if let clusters = try? environment.geoSpendingService.hotspotClusters(ledgerID: lid), !clusters.isEmpty {
            badges[.spendingMap] = "\(clusters.count) 地标"
        }
        if let island = try? environment.gamificationEngine.loadSnapshot(ledgerID: lid) {
            badges[.financeIsland] = "Lv.\(island.level)"
        }
        if let ins = try? environment.lifeAdminRepository.insuranceOverview(ledgerID: lid), !ins.policies.isEmpty {
            badges[.insuranceVault] = "\(ins.policies.count) 份"
        }
        if let admin = try? environment.lifeAdminRepository.listAdminMetrics(ledgerID: lid), !admin.isEmpty {
            badges[.lifeAdmin] = "\(admin.count) 项"
        }
        if let prices = try? environment.lifeAdminRepository.listPriceBookSummaries(ledgerID: lid), !prices.isEmpty {
            badges[.priceBook] = "\(prices.count) 种"
        }
        if let split = try? environment.coupleSplitRepository.balanceSummary(ledgerID: lid), split.unsettledCount > 0 {
            badges[.coupleSync] = "\(split.unsettledCount) 笔待平"
        } else if environment.cloudSyncConfiguration.isE2EEEnabled {
            badges[.coupleSync] = "E2EE"
        }
        liveBadges = badges
    }
}
