import LedgerCore
import SwiftUI

struct FinanceIslandView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var snapshot: GamificationSnapshot?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let snap = snapshot {
                        islandStageHero(snap, accent: accent)

                        if let statusMessage {
                            Label(statusMessage, systemImage: "sparkles")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.green)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .liquidGlassTintedCard(tint: .green, padding: 12, cornerRadius: 16)
                        }
                        if let errorMessage {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 16)
                        }

                        challengesSection(snap, accent: accent)
                        islandShopSection(snap, accent: accent)
                        badgesSection(snap, accent: accent)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("液态玻璃财务岛屿")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            reload()
        }
    }

    private func islandStageHero(_ snap: GamificationSnapshot, accent: Color) -> some View {
        let skyGradient: [Color] = {
            switch snap.weather {
            case .sunny: [Color(hex: 0x0EA5E9), Color(hex: 0x2563EB), Color(hex: 0x1E1B4B)]
            case .breezy: [Color(hex: 0x06B6D4), Color(hex: 0x3B82F6), Color(hex: 0x1E293B)]
            case .cloudy: [Color(hex: 0x64748B), Color(hex: 0x334155), Color(hex: 0x0F172A)]
            case .storm: [Color(hex: 0x4C1D95), Color(hex: 0x1E1B4B), Color(hex: 0x020617)]
            }
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(snap.weather.displayName, systemImage: snap.weather.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.18)))

                Spacer()

                Label("\(snap.availableCoins) 能量币", systemImage: "bolt.circle.fill")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color(hex: 0xFDE047))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(0.28)))
            }

            // Miniature Glass Island Visual Stage
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(LinearGradient(colors: skyGradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(height: 156)

                VStack(spacing: 8) {
                    HStack(spacing: 16) {
                        // Companion Pet Avatar
                        VStack(spacing: 4) {
                            Image(systemName: snap.weather == .storm ? "cloud.bolt.fill" : "bubbles.and.sparkles.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(.white)
                                .shadow(color: .cyan.opacity(0.7), radius: 8)
                            Text(snap.petName)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.9))
                        }

                        // Unlocked island landmarks
                        ForEach(IslandShopItem.catalog.filter { snap.unlockedShopItemIDs.contains($0.id) }) { item in
                            VStack(spacing: 4) {
                                Image(systemName: item.icon)
                                    .font(.title2)
                                    .foregroundStyle(Color(hex: 0xBAE6FD))
                                Text(item.name.prefix(4))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                        }
                    }

                    // Floating crystal island base
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.45), Color.cyan.opacity(0.30)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 220, height: 18)
                        .overlay(Capsule().stroke(Color.white.opacity(0.5), lineWidth: 1))
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lv.\(snap.level) · \(snap.stageTitle)")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                    Text("经验 \(snap.xpInCurrentLevel) / \(snap.xpForNextLevel) XP（总 \(snap.totalXP)）")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.8))
                }
                Spacer()
            }

            ProgressView(value: Double(snap.xpInCurrentLevel), total: Double(snap.xpForNextLevel))
                .tint(Color(hex: 0x38BDF8))

            Text(snap.petMoodMessage)
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 24)
    }

    private func challengesSection(_ snap: GamificationSnapshot, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "自律挑战副本")
            ForEach(snap.challenges) { item in
                let ch = item.challenge
                let claimed = ch.status == "claimed"
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ch.title).font(.subheadline.weight(.semibold))
                        Text(ch.description).font(.caption2).foregroundStyle(.secondary)
                        ProgressView(value: Double(item.currentValue), total: Double(max(1, ch.targetValue)))
                            .tint(claimed ? .green : accent)
                        Text("进度 \(item.currentValue) / \(ch.targetValue) · 奖励 +\(ch.rewardXP) XP")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if claimed {
                        Text("已领奖")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.green.opacity(0.15)))
                    } else if item.isReadyToClaim {
                        Button("领取奖励") {
                            claim(ch.id)
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.orange.gradient))
                        .buttonStyle(.plain)
                    }
                }
                .cardContainerStyle(padding: 14, cornerRadius: 18)
            }
        }
    }

    private func islandShopSection(_ snap: GamificationSnapshot, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "岛屿建筑工坊（能量币兑换）")
            ForEach(IslandShopItem.catalog) { item in
                let owned = snap.unlockedShopItemIDs.contains(item.id)
                HStack(spacing: 12) {
                    Image(systemName: item.icon)
                        .font(.title3)
                        .foregroundStyle(owned ? .green : accent)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill((owned ? Color.green : accent).opacity(0.14)))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.subheadline.weight(.semibold))
                        Text(item.description).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()

                    if owned {
                        Text("已建造")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                    } else {
                        Button("\(item.costCoins) 币解锁") {
                            unlock(item)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(snap.availableCoins >= item.costCoins ? accent : Color.secondary.opacity(0.35)))
                        .buttonStyle(.plain)
                        .disabled(snap.availableCoins < item.costCoins)
                    }
                }
                .cardContainerStyle(padding: 14, cornerRadius: 18)
            }
        }
    }

    private func badgesSection(_ snap: GamificationSnapshot, accent: Color) -> some View {
        let columns = [GridItem(.flexible()), GridItem(.flexible())]
        return VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(
                title: "成就勋章馆",
                trailing: "\(snap.badges.filter(\.isUnlocked).count)/\(snap.badges.count)"
            )
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(snap.badges) { badge in
                    VStack(spacing: 6) {
                        Image(systemName: badge.icon)
                            .font(.title2)
                            .foregroundStyle(badge.isUnlocked ? accent : .secondary.opacity(0.45))
                        Text(badge.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(badge.isUnlocked ? .primary : .secondary)
                        Text(badge.subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity)
                    .cardContainerStyle(padding: 12, cornerRadius: 18)
                    .opacity(badge.isUnlocked ? 1.0 : 0.6)
                }
            }
        }
    }

    private func reload() {
        do {
            snapshot = try environment.gamificationEngine.loadSnapshot(ledgerID: environment.activeLedgerID)
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func claim(_ id: UUID) {
        do {
            snapshot = try environment.gamificationEngine.claimChallengeReward(ledgerID: environment.activeLedgerID, challengeID: id)
            statusMessage = "挑战奖励已到账，岛屿经验与能量币增加！"
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func unlock(_ item: IslandShopItem) {
        do {
            snapshot = try environment.gamificationEngine.unlockShopItem(ledgerID: environment.activeLedgerID, itemID: item.id)
            statusMessage = "已成功在岛屿上建造「\(item.name)」！"
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
