import Foundation
import LedgerCore

struct QuickEntryTemplate: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var title: String
    var amountMinor: Int64
    var merchant: String
    var categoryID: UUID?
    var categoryHint: String?
    var accountID: UUID?
    var spendIntent: SpendIntent?

    init(
        id: UUID = UUID(),
        title: String,
        amountMinor: Int64,
        merchant: String,
        categoryID: UUID? = nil,
        categoryHint: String? = nil,
        accountID: UUID? = nil,
        spendIntent: SpendIntent? = nil
    ) {
        self.id = id
        self.title = title
        self.amountMinor = amountMinor
        self.merchant = merchant
        self.categoryID = categoryID
        self.categoryHint = categoryHint
        self.accountID = accountID
        self.spendIntent = spendIntent
    }
}

enum QuickEntryTemplateStore {
    private static let storageKey = "jizhang.app.quickEntryTemplates.v1"

    static let defaults: [QuickEntryTemplate] = [
        QuickEntryTemplate(title: "地铁", amountMinor: 400, merchant: "地铁", categoryHint: "交通", spendIntent: .essential),
        QuickEntryTemplate(title: "咖啡", amountMinor: 1_800, merchant: "咖啡", categoryHint: "餐饮", spendIntent: .joy),
        QuickEntryTemplate(title: "午饭", amountMinor: 2_800, merchant: "午餐", categoryHint: "餐饮", spendIntent: .essential),
        QuickEntryTemplate(title: "打车", amountMinor: 2_500, merchant: "打车", categoryHint: "交通", spendIntent: .essential)
    ]

    static func load(userDefaults: UserDefaults = .standard) -> [QuickEntryTemplate] {
        guard let data = userDefaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([QuickEntryTemplate].self, from: data) else {
            return defaults
        }
        return decoded
    }

    static func save(_ templates: [QuickEntryTemplate], userDefaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(templates) {
            userDefaults.set(data, forKey: storageKey)
        }
    }
}
