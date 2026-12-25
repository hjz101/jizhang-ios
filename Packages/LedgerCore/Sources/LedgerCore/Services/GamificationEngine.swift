import Foundation
import GRDB

public enum IslandWeather: String, Sendable, Equatable {
    case sunny
    case breezy
    case cloudy
    case storm

    public var displayName: String {
        switch self {
        case .sunny: "晴空万里 · 财气盈岛"
        case .breezy: "微风和煦 · 稳健积累"
        case .cloudy: "多云警惕 · 支出偏快"
        case .storm: "消费预警 · 冲动雷阵雨"
        }
    }

    public var systemImage: String {
        switch self {
        case .sunny: "sun.max.fill"
        case .breezy: "cloud.sun.fill"
        case .cloudy: "cloud.fill"
        case .storm: "cloud.bolt.rain.fill"
        }
    }
}

public struct IslandBadge: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let icon: String
    public let isUnlocked: Bool

    public init(id: String, title: String, subtitle: String, icon: String, isUnlocked: Bool) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.isUnlocked = isUnlocked
    }
}

public struct IslandShopItem: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let icon: String
    public let costCoins: Int
    public let description: String

    public init(id: String, name: String, icon: String, costCoins: Int, description: String) {
        self.id = id
        self.name = name
        self.icon = icon
        self.costCoins = costCoins
        self.description = description
    }

    public static let catalog: [IslandShopItem] = [
        .init(id: "glass_tree", name: "琉璃许愿树", icon: "tree.fill", costCoins: 60, description: "在岛屿中央种下晶莹许愿树"),
        .init(id: "lighthouse", name: "翡翠灯塔", icon: "light.beacon.max.fill", costCoins: 120, description: "照亮长期储蓄航线"),
        .init(id: "coffee_hut", name: "自律咖啡屋", icon: "cup.and.saucer.fill", costCoins: 160, description: "提醒少喝一杯拿铁，多攒一桶金"),
        .init(id: "windmill", name: "复利风车", icon: "wind", costCoins: 220, description: "象征时间复利不停旋转"),
        .init(id: "aurora_dome", name: "液态玻璃穹顶", icon: "sparkles", costCoins: 350, description: "最高阶财务自由岛屿地标")
    ]
}

public struct FinanceChallenge: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "finance_challenges"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var code: String
    public var title: String
    public var description: String
    public var rewardXP: Int
    public var rewardCoins: Int
    public var targetValue: Int
    public var startDateMs: Int64
    public var durationDays: Int
    public var status: String
    public var createdAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        code: String,
        title: String,
        description: String,
        rewardXP: Int,
        rewardCoins: Int,
        targetValue: Int,
        startDateMs: Int64,
        durationDays: Int,
        status: String = "active",
        createdAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.code = code
        self.title = title
        self.description = description
        self.rewardXP = rewardXP
        self.rewardCoins = rewardCoins
        self.targetValue = targetValue
        self.startDateMs = startDateMs
        self.durationDays = durationDays
        self.status = status
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case code
        case title
        case description
        case rewardXP = "reward_xp"
        case rewardCoins = "reward_coins"
        case targetValue = "target_value"
        case startDateMs = "start_date_ms"
        case durationDays = "duration_days"
        case status
        case createdAt = "created_at"
    }
}

public struct ChallengeProgressItem: Sendable, Equatable, Identifiable {
    public var id: UUID { challenge.id }
    public let challenge: FinanceChallenge
    public let currentValue: Int
    public let isReadyToClaim: Bool

    public init(challenge: FinanceChallenge, currentValue: Int, isReadyToClaim: Bool) {
        self.challenge = challenge
        self.currentValue = currentValue
        self.isReadyToClaim = isReadyToClaim
    }
}

public struct GamificationSnapshot: Sendable, Equatable {
    public let petName: String
    public let level: Int
    public let stageTitle: String
    public let totalXP: Int
    public let xpInCurrentLevel: Int
    public let xpForNextLevel: Int
    public let availableCoins: Int
    public let weather: IslandWeather
    public let petMoodMessage: String
    public let unlockedShopItemIDs: Set<String>
    public let badges: [IslandBadge]
    public let challenges: [ChallengeProgressItem]

    public init(
        petName: String,
        level: Int,
        stageTitle: String,
        totalXP: Int,
        xpInCurrentLevel: Int,
        xpForNextLevel: Int,
        availableCoins: Int,
        weather: IslandWeather,
        petMoodMessage: String,
        unlockedShopItemIDs: Set<String>,
        badges: [IslandBadge],
        challenges: [ChallengeProgressItem]
    ) {
        self.petName = petName
        self.level = level
        self.stageTitle = stageTitle
        self.totalXP = totalXP
        self.xpInCurrentLevel = xpInCurrentLevel
        self.xpForNextLevel = xpForNextLevel
        self.availableCoins = availableCoins
        self.weather = weather
        self.petMoodMessage = petMoodMessage
        self.unlockedShopItemIDs = unlockedShopItemIDs
        self.badges = badges
        self.challenges = challenges
    }
}

public enum GamificationError: Error, LocalizedError, Sendable, Equatable {
    case insufficientCoins
    case alreadyUnlocked
    case challengeNotReady

    public var errorDescription: String? {
        switch self {
        case .insufficientCoins: "岛屿能量币不足，完成记账、冷静期忍住不买或副本任务即可赚取！"
        case .alreadyUnlocked: "该岛屿建筑已经解锁过了。"
        case .challengeNotReady: "该挑战副本尚未达到领奖条件。"
        }
    }
}

/// Real-data driven gamification island, pet companion mood, quest engine & badge hall.
public struct GamificationEngine: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    public func loadSnapshot(ledgerID: UUID) throws -> GamificationSnapshot {
        try seedDefaultChallengesIfNeeded(ledgerID: ledgerID)
        let lid = ledgerID.uuidString

        return try database.reader.read { db in
            let txCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM transactions WHERE ledger_id = ? AND deleted_at IS NULL",
                arguments: [lid]
            ) ?? 0
            let distinctDays = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(DISTINCT strftime('%Y-%m-%d', occurred_at / 1000, 'unixepoch', 'localtime')) FROM transactions WHERE ledger_id = ? AND deleted_at IS NULL",
                arguments: [lid]
            ) ?? 0
            let avoidedWishlistCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM cooling_wishlist_items WHERE ledger_id = ? AND status = 'avoided'",
                arguments: [lid]
            ) ?? 0
            let workLogDays = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM work_logs WHERE ledger_id = ? AND deleted_at IS NULL",
                arguments: [lid]
            ) ?? 0
            let ownedItemCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM owned_items WHERE ledger_id = ?",
                arguments: [lid]
            ) ?? 0
            let recent30Ms = currentTimestampMs() - 30 * 86_400_000
            let impulse30Minor = try Int64.fetchOne(
                db,
                sql: "SELECT COALESCE(SUM(amount_minor), 0) FROM transactions WHERE ledger_id = ? AND kind = 'expense' AND spend_intent = 'impulse' AND occurred_at >= ? AND deleted_at IS NULL",
                arguments: [lid, recent30Ms]
            ) ?? 0
            let total30Minor = try Int64.fetchOne(
                db,
                sql: "SELECT COALESCE(SUM(amount_minor), 0) FROM transactions WHERE ledger_id = ? AND kind = 'expense' AND occurred_at >= ? AND deleted_at IS NULL",
                arguments: [lid, recent30Ms]
            ) ?? 0

            let profileRow = try Row.fetchOne(
                db,
                sql: "SELECT bonus_xp, coins_spent, unlocked_items_json, pet_name FROM gamification_profiles WHERE ledger_id = ?",
                arguments: [lid]
            )
            let bonusXP: Int = profileRow?["bonus_xp"] ?? 0
            let coinsSpent: Int = profileRow?["coins_spent"] ?? 0
            let petName: String = profileRow?["pet_name"] ?? "玻玻"
            let unlockedJSON: String = profileRow?["unlocked_items_json"] ?? "[]"
            let unlockedIDs = Set((try? JSONDecoder().decode([String].self, from: Data(unlockedJSON.utf8))) ?? [])

            // Base XP & Coins derived deterministically from real disciplined habits
            let earnedXP = txCount * 15 + distinctDays * 25 + avoidedWishlistCount * 80 + workLogDays * 20 + ownedItemCount * 30 + bonusXP
            let earnedCoins = distinctDays * 15 + avoidedWishlistCount * 60 + workLogDays * 10 + (bonusXP / 2)
            let availableCoins = max(0, earnedCoins - coinsSpent)

            let xpPerLevel = 200
            let level = max(1, (earnedXP / xpPerLevel) + 1)
            let xpInLevel = earnedXP % xpPerLevel
            let stageTitle: String = {
                switch level {
                case 1...2: "漂流玻璃筏"
                case 3...5: "晨露微光岛"
                case 6...9: "琉璃生态屿"
                case 10...15: "翡翠灯塔城"
                default: "浮空自由之境"
                }
            }()

            let impulseRatio: Double = total30Minor > 0 ? Double(impulse30Minor) / Double(total30Minor) : 0
            let weather: IslandWeather
            let moodMsg: String
            if impulseRatio >= 0.35 {
                weather = .storm
                moodMsg = "\(petName)正缩在屋檐下：近 30 天冲动消费占比达 \(Int(impulseRatio * 100))%，快把想买的东西丢进 72 小时冷静期吧！"
            } else if impulseRatio >= 0.18 {
                weather = .cloudy
                moodMsg = "\(petName)抬头看了看云层：最近有几笔冲动消费，守住今天的安全额度就能放晴！"
            } else if distinctDays >= 3 || avoidedWishlistCount > 0 {
                weather = .sunny
                moodMsg = "\(petName)开心地在玻璃岛上打滚：你的自律记账和理智消费让岛屿充满能量！"
            } else {
                weather = .breezy
                moodMsg = "\(petName)正在等你记下今天的账单，一起把小岛建起来吧～"
            }

            let badges: [IslandBadge] = [
                .init(id: "first_tx", title: "破冰首记", subtitle: "完成第一笔账单记录", icon: "sparkles", isUnlocked: txCount >= 1),
                .init(id: "days_7", title: "七日坚持", subtitle: "累计记账达到 7 天", icon: "flame.fill", isUnlocked: distinctDays >= 7),
                .init(id: "days_30", title: "月度自律者", subtitle: "累计记账达到 30 天", icon: "crown.fill", isUnlocked: distinctDays >= 30),
                .init(id: "cooler_master", title: "冷静期克星", subtitle: "忍住不买并拔草至少 1 件心愿", icon: "snowflake", isUnlocked: avoidedWishlistCount >= 1),
                .init(id: "work_warrior", title: "工时清醒派", subtitle: "完成 5 次每日工时打卡", icon: "clock.badge.checkmark.fill", isUnlocked: workLogDays >= 5),
                .init(id: "item_curator", title: "长期主义者", subtitle: "在我的物品库追踪至少 3 件物品", icon: "shippingbox.fill", isUnlocked: ownedItemCount >= 3),
                .init(id: "island_builder", title: "岛屿建筑师", subtitle: "解锁任意 2 座岛屿地标建筑", icon: "building.columns.fill", isUnlocked: unlockedIDs.count >= 2)
            ]

            let rawChallenges = try FinanceChallenge
                .filter(Column("ledger_id") == lid)
                .order(Column("created_at").asc)
                .fetchAll(db)

            let challengeItems: [ChallengeProgressItem] = rawChallenges.map { ch in
                let progress: Int
                switch ch.code {
                case "log_days_7": progress = distinctDays
                case "avoid_impulse_1": progress = avoidedWishlistCount
                case "work_checkin_3": progress = workLogDays
                case "track_items_2": progress = ownedItemCount
                default: progress = txCount
                }
                let ready = ch.status != "claimed" && progress >= ch.targetValue
                return ChallengeProgressItem(challenge: ch, currentValue: min(progress, ch.targetValue), isReadyToClaim: ready)
            }

            return GamificationSnapshot(
                petName: petName,
                level: level,
                stageTitle: stageTitle,
                totalXP: earnedXP,
                xpInCurrentLevel: xpInLevel,
                xpForNextLevel: xpPerLevel,
                availableCoins: availableCoins,
                weather: weather,
                petMoodMessage: moodMsg,
                unlockedShopItemIDs: unlockedIDs,
                badges: badges,
                challenges: challengeItems
            )
        }
    }

    public func claimChallengeReward(ledgerID: UUID, challengeID: UUID) throws -> GamificationSnapshot {
        let snap = try loadSnapshot(ledgerID: ledgerID)
        guard let target = snap.challenges.first(where: { $0.challenge.id == challengeID }),
              target.isReadyToClaim else {
            throw GamificationError.challengeNotReady
        }
        let nowMs = currentTimestampMs()
        try database.writer.write { db in
            try ensureProfileRow(in: db, ledgerID: ledgerID, nowMs: nowMs)
            try db.execute(
                sql: "UPDATE finance_challenges SET status = 'claimed' WHERE id = ?",
                arguments: [challengeID.uuidString]
            )
            try db.execute(
                sql: "UPDATE gamification_profiles SET bonus_xp = bonus_xp + ?, updated_at = ? WHERE ledger_id = ?",
                arguments: [target.challenge.rewardXP, nowMs, ledgerID.uuidString]
            )
        }
        return try loadSnapshot(ledgerID: ledgerID)
    }

    public func unlockShopItem(ledgerID: UUID, itemID: String) throws -> GamificationSnapshot {
        guard let item = IslandShopItem.catalog.first(where: { $0.id == itemID }) else {
            throw GamificationError.alreadyUnlocked
        }
        let snap = try loadSnapshot(ledgerID: ledgerID)
        guard !snap.unlockedShopItemIDs.contains(itemID) else {
            throw GamificationError.alreadyUnlocked
        }
        guard snap.availableCoins >= item.costCoins else {
            throw GamificationError.insufficientCoins
        }
        var nextUnlocked = Array(snap.unlockedShopItemIDs)
        nextUnlocked.append(itemID)
        let encoded = String(data: (try? JSONEncoder().encode(nextUnlocked)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        let nowMs = currentTimestampMs()

        try database.writer.write { db in
            try ensureProfileRow(in: db, ledgerID: ledgerID, nowMs: nowMs)
            try db.execute(
                sql: "UPDATE gamification_profiles SET coins_spent = coins_spent + ?, unlocked_items_json = ?, updated_at = ? WHERE ledger_id = ?",
                arguments: [item.costCoins, encoded, nowMs, ledgerID.uuidString]
            )
        }
        return try loadSnapshot(ledgerID: ledgerID)
    }

    private func seedDefaultChallengesIfNeeded(ledgerID: UUID) throws {
        let lid = ledgerID.uuidString
        let existing = try database.reader.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM finance_challenges WHERE ledger_id = ?", arguments: [lid]) ?? 0
        }
        guard existing == 0 else { return }
        let nowMs = currentTimestampMs()
        let defaults: [FinanceChallenge] = [
            .init(ledgerID: ledgerID, code: "log_days_7", title: "7 日记账副本", description: "累计记账满 7 天，养成清醒记账习惯", rewardXP: 180, rewardCoins: 90, targetValue: 7, startDateMs: nowMs, durationDays: 14, createdAt: nowMs),
            .init(ledgerID: ledgerID, code: "avoid_impulse_1", title: "冷静期拔草行动", description: "把想买的非刚需放进冷静期并成功忍住 1 次", rewardXP: 150, rewardCoins: 80, targetValue: 1, startDateMs: nowMs, durationDays: 14, createdAt: nowMs + 1),
            .init(ledgerID: ledgerID, code: "work_checkin_3", title: "工时清醒挑战", description: "完成 3 天每日工时打卡，算清生命时薪", rewardXP: 120, rewardCoins: 60, targetValue: 3, startDateMs: nowMs, durationDays: 7, createdAt: nowMs + 2),
            .init(ledgerID: ledgerID, code: "track_items_2", title: "长期主义盘点", description: "在「我的物品」中录入 2 件常用大件追踪回本", rewardXP: 120, rewardCoins: 60, targetValue: 2, startDateMs: nowMs, durationDays: 30, createdAt: nowMs + 3)
        ]
        try database.writer.write { db in
            try ensureProfileRow(in: db, ledgerID: ledgerID, nowMs: nowMs)
            for ch in defaults {
                try ch.insert(db)
            }
        }
    }

    private func ensureProfileRow(in db: Database, ledgerID: UUID, nowMs: Int64) throws {
        try db.execute(
            sql: """
            INSERT OR IGNORE INTO gamification_profiles (ledger_id, bonus_xp, coins_spent, unlocked_items_json, pet_name, updated_at)
            VALUES (?, 0, 0, '[]', '玻玻', ?)
            """,
            arguments: [ledgerID.uuidString, nowMs]
        )
    }
}
