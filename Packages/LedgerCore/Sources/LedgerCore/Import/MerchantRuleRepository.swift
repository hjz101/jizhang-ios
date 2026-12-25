import Foundation
import GRDB

public enum MerchantRuleMatchType: String, Codable, Sendable, CaseIterable {
    case contains
    case regex
    case exact

    var priorityRank: Int {
        switch self {
        case .exact: return 0
        case .regex: return 1
        case .contains: return 2
        }
    }
}

public struct MerchantCategoryRule: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "merchant_category_rules"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var pattern: String
    public var matchType: MerchantRuleMatchType
    public var targetCategoryID: UUID
    public var defaultAccountID: UUID?
    public var defaultSpendIntent: SpendIntent?
    public var hitCount: Int
    public var manualWeight: Int
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        pattern: String,
        matchType: MerchantRuleMatchType,
        targetCategoryID: UUID,
        defaultAccountID: UUID? = nil,
        defaultSpendIntent: SpendIntent? = nil,
        hitCount: Int = 0,
        manualWeight: Int = 1,
        createdAt: Int64,
        updatedAt: Int64,
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.pattern = pattern
        self.matchType = matchType
        self.targetCategoryID = targetCategoryID
        self.defaultAccountID = defaultAccountID
        self.defaultSpendIntent = defaultSpendIntent
        self.hitCount = hitCount
        self.manualWeight = manualWeight
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case pattern
        case matchType = "match_type"
        case targetCategoryID = "target_category_id"
        case defaultAccountID = "default_account_id"
        case defaultSpendIntent = "default_spend_intent"
        case hitCount = "hit_count"
        case manualWeight = "manual_weight"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}

public struct MerchantRuleMatch: Sendable, Equatable {
    public let rule: MerchantCategoryRule
    public let categoryID: UUID
    public let defaultAccountID: UUID?
    public let defaultSpendIntent: SpendIntent?

    public init(
        rule: MerchantCategoryRule,
        categoryID: UUID,
        defaultAccountID: UUID?,
        defaultSpendIntent: SpendIntent? = nil
    ) {
        self.rule = rule
        self.categoryID = categoryID
        self.defaultAccountID = defaultAccountID
        self.defaultSpendIntent = defaultSpendIntent
    }
}

public enum MerchantRuleRepositoryError: Error, Sendable, Equatable {
    case invalidPattern
    case ledgerNotFound(UUID)
    case ruleNotFound(UUID)
    case categoryNotFound(UUID)
    case accountNotFound(UUID)
    case crossLedgerReference(expectedLedgerID: UUID, entityID: UUID)
    case receivableAccountNotAllowed(UUID)
}

/// Device-local merchant categorization rules. Intentionally never written to `sync_outbox`.
public struct MerchantRuleRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    @discardableResult
    public func upsertRule(
        id: UUID? = nil,
        ledgerID: UUID,
        pattern: String,
        matchType: MerchantRuleMatchType,
        targetCategoryID: UUID,
        defaultAccountID: UUID? = nil,
        defaultSpendIntent: SpendIntent? = nil,
        manualWeight: Int? = nil
    ) throws -> MerchantCategoryRule {
        let trimmedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPattern.isEmpty else {
            throw MerchantRuleRepositoryError.invalidPattern
        }
        if matchType == .regex {
            guard (try? NSRegularExpression(pattern: trimmedPattern, options: [.caseInsensitive])) != nil else {
                throw MerchantRuleRepositoryError.invalidPattern
            }
        }

        return try database.writer.write { db in
            try Self.ensureLedgerExists(in: db, ledgerID: ledgerID)
            let targetCategory = try Self.ensureActiveCategory(in: db, ledgerID: ledgerID, categoryID: targetCategoryID)
            if let defaultAccountID {
                try Self.ensureActiveRegularAccount(in: db, ledgerID: ledgerID, accountID: defaultAccountID)
            }

            let nowMs = currentTimestampMs()
            let resolvedWeight = manualWeight.map { max(1, $0) }

            if let id,
               var existingByID = try MerchantCategoryRule
                .filter(Column("id") == id.uuidString)
                .fetchOne(db) {
                guard existingByID.ledgerID == ledgerID else {
                    throw MerchantRuleRepositoryError.crossLedgerReference(
                        expectedLedgerID: ledgerID,
                        entityID: id
                    )
                }
                guard existingByID.deletedAt == nil else {
                    throw MerchantRuleRepositoryError.ruleNotFound(id)
                }
                existingByID.pattern = trimmedPattern
                existingByID.matchType = matchType
                existingByID.targetCategoryID = targetCategoryID
                existingByID.defaultAccountID = defaultAccountID
                existingByID.defaultSpendIntent = targetCategory.direction == .expense ? defaultSpendIntent : nil
                if let resolvedWeight {
                    existingByID.manualWeight = resolvedWeight
                }
                existingByID.updatedAt = nowMs
                try existingByID.update(db)
                return existingByID
            }

            let activeRules = try Self.fetchOrderedRules(in: db, ledgerID: ledgerID)
            let categoryDirections = try Self.fetchCategoryDirections(in: db, ledgerID: ledgerID)
            if var existing = activeRules.first(where: {
                $0.matchType == matchType
                    && categoryDirections[$0.targetCategoryID] == targetCategory.direction
                    && $0.pattern.compare(trimmedPattern, options: .caseInsensitive) == .orderedSame
            }) {
                existing.pattern = trimmedPattern
                existing.targetCategoryID = targetCategoryID
                existing.defaultAccountID = defaultAccountID
                existing.defaultSpendIntent = targetCategory.direction == .expense ? defaultSpendIntent : nil
                if let resolvedWeight {
                    existing.manualWeight = resolvedWeight
                }
                existing.updatedAt = nowMs
                try existing.update(db)
                return existing
            }

            let rule = MerchantCategoryRule(
                id: id ?? UUID(),
                ledgerID: ledgerID,
                pattern: trimmedPattern,
                matchType: matchType,
                targetCategoryID: targetCategoryID,
                defaultAccountID: defaultAccountID,
                defaultSpendIntent: targetCategory.direction == .expense ? defaultSpendIntent : nil,
                hitCount: 0,
                manualWeight: resolvedWeight ?? 1,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try rule.insert(db)
            return rule
        }
    }

    public func listRules(ledgerID: UUID) throws -> [MerchantCategoryRule] {
        try database.reader.read { db in
            try Self.fetchOrderedRules(in: db, ledgerID: ledgerID)
        }
    }

    public func softDeleteRule(id: UUID) throws {
        try database.writer.write { db in
            guard var rule = try MerchantCategoryRule
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw MerchantRuleRepositoryError.ruleNotFound(id)
            }
            let nowMs = currentTimestampMs()
            rule.deletedAt = nowMs
            rule.updatedAt = nowMs
            try rule.update(db)
        }
    }

    public func match(
        ledgerID: UUID,
        merchant: String,
        itemDescription: String,
        direction: CategoryDirection? = nil
    ) throws -> MerchantRuleMatch? {
        try database.reader.read { db in
            let rules = try Self.fetchOrderedRules(in: db, ledgerID: ledgerID)
            let activeCategories = try LedgerCore.Category
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
                .fetchAll(db)
            let activeCategoryIDs = Set(activeCategories.map(\.id))
            let allowedCategoryIDs: Set<UUID>? = direction.map { targetDirection in
                Set(activeCategories.filter { $0.direction == targetDirection }.map(\.id))
            }
            let activeAccountIDs = Set(
                try Account
                    .filter(
                        Column("ledger_id") == ledgerID.uuidString
                            && Column("deleted_at") == nil
                            && Column("is_archived") == 0
                            && Column("account_type") != AccountType.receivable.rawValue
                    )
                    .fetchAll(db)
                    .map(\.id)
            )
            return Self.match(
                rules: rules,
                activeCategoryIDs: activeCategoryIDs,
                activeAccountIDs: activeAccountIDs,
                merchant: merchant,
                itemDescription: itemDescription,
                allowedCategoryIDs: allowedCategoryIDs
            )
        }
    }

    @discardableResult
    public func learnRule(
        ledgerID: UUID,
        merchant: String,
        categoryID: UUID,
        defaultAccountID: UUID? = nil
    ) throws -> MerchantCategoryRule {
        try database.writer.write { db in
            try Self.learnRule(
                in: db,
                ledgerID: ledgerID,
                merchant: merchant,
                categoryID: categoryID,
                defaultAccountID: defaultAccountID,
                nowMs: currentTimestampMs()
            )
        }
    }

    // MARK: - Internal Helpers (shared with ImportPipeline)

    @discardableResult
    static func learnRule(
        in db: Database,
        ledgerID: UUID,
        merchant: String,
        categoryID: UUID,
        defaultAccountID: UUID?,
        nowMs: Int64
    ) throws -> MerchantCategoryRule {
        let trimmed = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MerchantRuleRepositoryError.invalidPattern
        }
        try ensureLedgerExists(in: db, ledgerID: ledgerID)
        let targetCategory = try ensureActiveCategory(in: db, ledgerID: ledgerID, categoryID: categoryID)
        if let defaultAccountID {
            try ensureActiveRegularAccount(in: db, ledgerID: ledgerID, accountID: defaultAccountID)
        }

        let activeRules = try fetchOrderedRules(in: db, ledgerID: ledgerID)
        let categoryDirections = try fetchCategoryDirections(in: db, ledgerID: ledgerID)
        // Always persist learned overrides as .exact scoped by direction so they beat .regex/.contains and never clobber opposite-direction rules.
        if var existing = activeRules.first(where: {
            $0.matchType == .exact
                && categoryDirections[$0.targetCategoryID] == targetCategory.direction
                && $0.pattern.compare(trimmed, options: .caseInsensitive) == .orderedSame
        }) {
            existing.targetCategoryID = categoryID
            if let defaultAccountID {
                existing.defaultAccountID = defaultAccountID
            }
            existing.manualWeight += 1
            existing.updatedAt = nowMs
            try existing.update(db)
            return existing
        }

        let rule = MerchantCategoryRule(
            ledgerID: ledgerID,
            pattern: trimmed,
            matchType: .exact,
            targetCategoryID: categoryID,
            defaultAccountID: defaultAccountID,
            hitCount: 0,
            manualWeight: 1,
            createdAt: nowMs,
            updatedAt: nowMs
        )
        try rule.insert(db)
        return rule
    }

    static func fetchOrderedRules(in db: Database, ledgerID: UUID) throws -> [MerchantCategoryRule] {
        let rules = try MerchantCategoryRule
            .filter(Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
            .fetchAll(db)
        return rules.sorted { lhs, rhs in
            if lhs.matchType.priorityRank != rhs.matchType.priorityRank {
                return lhs.matchType.priorityRank < rhs.matchType.priorityRank
            }
            if lhs.manualWeight != rhs.manualWeight {
                return lhs.manualWeight > rhs.manualWeight
            }
            if lhs.hitCount != rhs.hitCount {
                return lhs.hitCount > rhs.hitCount
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    static func match(
        rules: [MerchantCategoryRule],
        activeCategoryIDs: Set<UUID>,
        activeAccountIDs: Set<UUID>,
        merchant: String,
        itemDescription: String,
        allowedCategoryIDs: Set<UUID>? = nil
    ) -> MerchantRuleMatch? {
        let trimmedMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedItem = itemDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMerchant.isEmpty || !trimmedItem.isEmpty else {
            return nil
        }
        let combined = [trimmedMerchant, trimmedItem]
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        for rule in rules {
            guard activeCategoryIDs.contains(rule.targetCategoryID) else { continue }
            if let allowedCategoryIDs, !allowedCategoryIDs.contains(rule.targetCategoryID) {
                continue
            }
            let pattern = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty else { continue }

            let matched: Bool
            switch rule.matchType {
            case .exact:
                matched = (!trimmedMerchant.isEmpty
                    && trimmedMerchant.compare(pattern, options: .caseInsensitive) == .orderedSame)
                    || (!trimmedItem.isEmpty
                        && trimmedItem.compare(pattern, options: .caseInsensitive) == .orderedSame)
            case .regex:
                guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                    continue
                }
                let range = NSRange(combined.startIndex..<combined.endIndex, in: combined)
                matched = regex.firstMatch(in: combined, options: [], range: range) != nil
            case .contains:
                matched = trimmedMerchant.range(of: pattern, options: [.caseInsensitive]) != nil
                    || trimmedItem.range(of: pattern, options: [.caseInsensitive]) != nil
            }

            if matched {
                let resolvedAccountID = rule.defaultAccountID.flatMap {
                    activeAccountIDs.contains($0) ? $0 : nil
                }
                return MerchantRuleMatch(
                    rule: rule,
                    categoryID: rule.targetCategoryID,
                    defaultAccountID: resolvedAccountID,
                    defaultSpendIntent: rule.defaultSpendIntent
                )
            }
        }
        return nil
    }

    private static func fetchCategoryDirections(in db: Database, ledgerID: UUID) throws -> [UUID: CategoryDirection] {
        let categories = try LedgerCore.Category
            .filter(Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
            .fetchAll(db)
        return Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.direction) })
    }

    private static func ensureLedgerExists(in db: Database, ledgerID: UUID) throws {
        let exists = try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM ledgers WHERE id = ? AND deleted_at IS NULL)",
            arguments: [ledgerID.uuidString]
        ) ?? false
        guard exists else {
            throw MerchantRuleRepositoryError.ledgerNotFound(ledgerID)
        }
    }

    @discardableResult
    private static func ensureActiveCategory(in db: Database, ledgerID: UUID, categoryID: UUID) throws -> LedgerCore.Category {
        guard let category = try LedgerCore.Category
            .filter(Column("id") == categoryID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw MerchantRuleRepositoryError.categoryNotFound(categoryID)
        }
        guard category.ledgerID == ledgerID else {
            throw MerchantRuleRepositoryError.crossLedgerReference(
                expectedLedgerID: ledgerID,
                entityID: categoryID
            )
        }
        return category
    }

    private static func ensureActiveRegularAccount(in db: Database, ledgerID: UUID, accountID: UUID) throws {
        guard let account = try Account
            .filter(
                Column("id") == accountID.uuidString
                    && Column("deleted_at") == nil
                    && Column("is_archived") == 0
            )
            .fetchOne(db) else {
            throw MerchantRuleRepositoryError.accountNotFound(accountID)
        }
        guard account.ledgerID == ledgerID else {
            throw MerchantRuleRepositoryError.crossLedgerReference(
                expectedLedgerID: ledgerID,
                entityID: accountID
            )
        }
        guard account.type != .receivable else {
            throw MerchantRuleRepositoryError.receivableAccountNotAllowed(accountID)
        }
    }
}
