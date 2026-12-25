import Foundation
import GRDB

/// Coordinates Tier 1 offline rules, optional Tier 2 Apple Intelligence, and opt-in Tier 2 BYOK parsing.
public struct SmartEntryCoordinator: Sendable {
    private static let highConfidenceThreshold = 80

    private let database: DatabaseManager
    private let merchantRuleRepository: MerchantRuleRepository
    private let ledgerRepository: LedgerRepository
    private let secretStore: any SecretStore
    private let httpTransport: any HTTPTransport
    private let useOnDeviceAI: @Sendable () -> Bool
    private let byokConfig: @Sendable () -> BYOKConfiguration
    private let onDeviceParser: FoundationModelsParser

    public init(
        database: DatabaseManager,
        merchantRuleRepository: MerchantRuleRepository,
        ledgerRepository: LedgerRepository,
        secretStore: any SecretStore,
        httpTransport: any HTTPTransport,
        useOnDeviceAI: @escaping @Sendable () -> Bool = { false },
        byokConfig: @escaping @Sendable () -> BYOKConfiguration = { .defaultValue }
    ) {
        self.database = database
        self.merchantRuleRepository = merchantRuleRepository
        self.ledgerRepository = ledgerRepository
        self.secretStore = secretStore
        self.httpTransport = httpTransport
        self.useOnDeviceAI = useOnDeviceAI
        self.byokConfig = byokConfig
        self.onDeviceParser = FoundationModelsParser()
    }

    public func parseNaturalLanguage(
        _ text: String,
        ledgerID: UUID,
        referenceDate: Date = Date(),
        preferCloudBYOK: Bool = false
    ) async -> [ParsedEntryDraft] {
        let tier1 = RuleBasedNaturalLanguageParser.parse(text, referenceDate: referenceDate)
        var drafts = tier1

        let needsTier2 = tier1.isEmpty
            || RuleBasedNaturalLanguageParser.looksComplexOrAmbiguous(text, parsedCount: tier1.count)
            || averageConfidence(of: tier1) < Self.highConfidenceThreshold

        if !preferCloudBYOK && useOnDeviceAI() && needsTier2 {
            if let onDevice = await onDeviceParser.parse(text, referenceDate: referenceDate),
               !onDevice.isEmpty {
                drafts = onDevice
            }
        }

        let config = byokConfig()
        if config.isEnabled {
            let stillNeedsBYOK = preferCloudBYOK
                || drafts.isEmpty
                || (drafts.first?.tierUsed == .tier1Rules
                    && (RuleBasedNaturalLanguageParser.looksComplexOrAmbiguous(text, parsedCount: drafts.count)
                        || averageConfidence(of: drafts) < Self.highConfidenceThreshold))

            if stillNeedsBYOK {
                let byokParser = BYOKLLMParser(
                    configuration: config,
                    secretStore: secretStore,
                    httpTransport: httpTransport
                )
                if let cloudDrafts = await byokParser.parse(text, referenceDate: referenceDate),
                   !cloudDrafts.isEmpty {
                    drafts = cloudDrafts
                }
            }
        }

        return enrichCategories(for: drafts, ledgerID: ledgerID)
    }

    private func averageConfidence(of drafts: [ParsedEntryDraft]) -> Int {
        guard !drafts.isEmpty else { return 0 }
        return drafts.map(\.confidence).reduce(0, +) / drafts.count
    }

    private func enrichCategories(
        for drafts: [ParsedEntryDraft],
        ledgerID: UUID
    ) -> [ParsedEntryDraft] {
        guard !drafts.isEmpty,
              let snapshot = try? loadCategoryMatchingSnapshot(ledgerID: ledgerID) else {
            return drafts
        }

        return drafts.map { draft in
            var copy = draft
            guard let direction = targetDirection(for: draft.kind) else {
                copy.matchedCategoryID = nil
                return copy
            }
            let allowedIDs = Set(snapshot.categories.filter { $0.direction == direction }.map(\.id))

            if let ruleMatch = MerchantRuleRepository.match(
                rules: snapshot.rules,
                activeCategoryIDs: snapshot.activeCategoryIDs,
                activeAccountIDs: snapshot.activeAccountIDs,
                merchant: draft.merchant,
                itemDescription: draft.note ?? "",
                allowedCategoryIDs: allowedIDs
            ) {
                copy.matchedCategoryID = ruleMatch.categoryID
                copy.matchedAccountID = ruleMatch.defaultAccountID
                if draft.kind == .expense {
                    copy.matchedSpendIntent = ruleMatch.defaultSpendIntent
                }
                return copy
            }

            if let hint = draft.categoryHint {
                copy.matchedCategoryID = matchCategoryByName(
                    hint: hint,
                    categories: snapshot.categories,
                    direction: direction
                )
            }
            return copy
        }
    }

    private struct CategoryMatchingSnapshot {
        let categories: [LedgerCore.Category]
        let activeCategoryIDs: Set<UUID>
        let activeAccountIDs: Set<UUID>
        let rules: [MerchantCategoryRule]
    }

    private func loadCategoryMatchingSnapshot(ledgerID: UUID) throws -> CategoryMatchingSnapshot {
        try database.reader.read { db in
            let categories = try LedgerCore.Category
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
                .order(Column("sort_order").asc, Column("id").asc)
                .fetchAll(db)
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
            let rules = try MerchantRuleRepository.fetchOrderedRules(in: db, ledgerID: ledgerID)
            return CategoryMatchingSnapshot(
                categories: categories,
                activeCategoryIDs: Set(categories.map(\.id)),
                activeAccountIDs: activeAccountIDs,
                rules: rules
            )
        }
    }

    private func targetDirection(for kind: TransactionKind) -> CategoryDirection? {
        switch kind {
        case .income:
            return .income
        case .expense, .refund:
            return .expense
        case .transfer, .reimbursementSettlement, .salaryCredit, .balanceAdjustment:
            return nil
        }
    }

    private func matchCategoryByName(
        hint: String,
        categories: [LedgerCore.Category],
        direction: CategoryDirection?
    ) -> UUID? {
        let trimmed = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let scoped = direction.map { dir in categories.filter { $0.direction == dir } } ?? categories
        if let exact = scoped.first(where: {
            $0.name.compare(trimmed, options: .caseInsensitive) == .orderedSame
        }) {
            return exact.id
        }
        return scoped.first(where: {
            $0.name.range(of: trimmed, options: .caseInsensitive) != nil
                || trimmed.range(of: $0.name, options: .caseInsensitive) != nil
        })?.id
    }
}
