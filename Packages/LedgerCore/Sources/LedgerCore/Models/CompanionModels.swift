import Foundation
import GRDB

public enum SpendIntent: String, Codable, Sendable, CaseIterable, Identifiable {
    case essential
    case joy
    case impulse
    case social

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .essential: "刚需"
        case .joy: "悦己"
        case .impulse: "冲动"
        case .social: "社交"
        }
    }

    public var systemImage: String {
        switch self {
        case .essential: "checkmark.shield.fill"
        case .joy: "sparkles"
        case .impulse: "flame.fill"
        case .social: "person.2.fill"
        }
    }
}

public enum ReflectionVerdict: String, Codable, Sendable, CaseIterable, Identifiable {
    case worthIt = "worth_it"
    case neutral
    case regret

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .worthIt: "值回票价"
        case .neutral: "一般"
        case .regret: "后悔了"
        }
    }
}

public enum CompanionPersona: String, Codable, Sendable, CaseIterable, Identifiable {
    case sharpTongue = "sharp_tongue"
    case warmCoach = "warm_coach"
    case rationalCFO = "rational_cfo"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sharpTongue: "清醒毒舌"
        case .warmCoach: "温柔鼓励"
        case .rationalCFO: "理性财务官"
        }
    }

    public var subtitle: String {
        switch self {
        case .sharpTongue: "一针见血帮你捂住钱包"
        case .warmCoach: "肯定努力，轻声提醒边界"
        case .rationalCFO: "客观数据、复利与现金流视角"
        }
    }

    public var systemImage: String {
        switch self {
        case .sharpTongue: "bolt.bubble.fill"
        case .warmCoach: "heart.text.square.fill"
        case .rationalCFO: "chart.line.uptrend.xyaxis"
        }
    }
}

/// Strictly device-local private table (`spend_reflections`); NEVER written to `sync_outbox`.
public struct SpendReflection: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "spend_reflections"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var transactionID: UUID
    public var verdict: ReflectionVerdict?
    public var dueAt: Int64
    public var reviewedAt: Int64?
    public var isDismissed: Bool
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        transactionID: UUID,
        verdict: ReflectionVerdict? = nil,
        dueAt: Int64,
        reviewedAt: Int64? = nil,
        isDismissed: Bool = false,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.transactionID = transactionID
        self.verdict = verdict
        self.dueAt = dueAt
        self.reviewedAt = reviewedAt
        self.isDismissed = isDismissed
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case transactionID = "transaction_id"
        case verdict
        case dueAt = "due_at"
        case reviewedAt = "reviewed_at"
        case isDismissed = "is_dismissed"
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct PendingReflectionItem: Sendable, Equatable, Identifiable {
    public var id: UUID { reflection.id }
    public let reflection: SpendReflection
    public let transactionID: UUID
    public let title: String
    public let categoryName: String
    public let amountMinor: Int64
    public let currencyCode: String
    public let occurredAt: Int64
    public let spendIntent: SpendIntent?

    public init(
        reflection: SpendReflection,
        transactionID: UUID,
        title: String,
        categoryName: String,
        amountMinor: Int64,
        currencyCode: String,
        occurredAt: Int64,
        spendIntent: SpendIntent?
    ) {
        self.reflection = reflection
        self.transactionID = transactionID
        self.title = title
        self.categoryName = categoryName
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.occurredAt = occurredAt
        self.spendIntent = spendIntent
    }
}

public struct ReflectionRankedItem: Sendable, Equatable, Identifiable {
    public var id: UUID { transactionID }
    public let transactionID: UUID
    public let title: String
    public let categoryName: String
    public let amountMinor: Int64
    public let currencyCode: String
    public let occurredAt: Int64
    public let spendIntent: SpendIntent?
    public let verdict: ReflectionVerdict
    public let reflectionNote: String?

    public init(
        transactionID: UUID,
        title: String,
        categoryName: String,
        amountMinor: Int64,
        currencyCode: String,
        occurredAt: Int64,
        spendIntent: SpendIntent?,
        verdict: ReflectionVerdict,
        reflectionNote: String?
    ) {
        self.transactionID = transactionID
        self.title = title
        self.categoryName = categoryName
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.occurredAt = occurredAt
        self.spendIntent = spendIntent
        self.verdict = verdict
        self.reflectionNote = reflectionNote
    }
}

public struct IntentRegretStat: Sendable, Equatable, Identifiable {
    public var id: String { intent.rawValue }
    public let intent: SpendIntent
    public let reviewedCount: Int
    public let regretCount: Int
    public let regretRatio: Decimal

    public init(intent: SpendIntent, reviewedCount: Int, regretCount: Int, regretRatio: Decimal) {
        self.intent = intent
        self.reviewedCount = reviewedCount
        self.regretCount = regretCount
        self.regretRatio = regretRatio
    }
}

public struct SpendReflectionSummary: Sendable, Equatable {
    public let worthItCount: Int
    public let neutralCount: Int
    public let regretCount: Int
    public let pendingDueCount: Int
    public let regretTotalMinor: Int64
    public let worthItTopItems: [ReflectionRankedItem]
    public let regretTopItems: [ReflectionRankedItem]
    public let lateNightImpulseCount: Int
    public let lateNightImpulseMinor: Int64
    public let regretStatsByIntent: [IntentRegretStat]

    public init(
        worthItCount: Int = 0,
        neutralCount: Int = 0,
        regretCount: Int = 0,
        pendingDueCount: Int = 0,
        regretTotalMinor: Int64 = 0,
        worthItTopItems: [ReflectionRankedItem] = [],
        regretTopItems: [ReflectionRankedItem] = [],
        lateNightImpulseCount: Int = 0,
        lateNightImpulseMinor: Int64 = 0,
        regretStatsByIntent: [IntentRegretStat] = []
    ) {
        self.worthItCount = worthItCount
        self.neutralCount = neutralCount
        self.regretCount = regretCount
        self.pendingDueCount = pendingDueCount
        self.regretTotalMinor = regretTotalMinor
        self.worthItTopItems = worthItTopItems
        self.regretTopItems = regretTopItems
        self.lateNightImpulseCount = lateNightImpulseCount
        self.lateNightImpulseMinor = lateNightImpulseMinor
        self.regretStatsByIntent = regretStatsByIntent
    }
}

public struct CompanionCommentary: Sendable, Equatable {
    public let persona: CompanionPersona
    public let headline: String
    public let message: String
    public let tier: ParsingTier

    public init(
        persona: CompanionPersona,
        headline: String,
        message: String,
        tier: ParsingTier = .tier1Rules
    ) {
        self.persona = persona
        self.headline = headline
        self.message = message
        self.tier = tier
    }
}
