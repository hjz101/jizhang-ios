import CoreSpotlight
import Foundation
import LedgerCore
import UniformTypeIdentifiers

enum SpotlightIndexManager {
    static let transactionDomainIdentifier = "com.local.jizhang.transactions"
    static let itemPrefix = "jizhang.tx."

    static func transactionID(from userActivity: NSUserActivity) -> UUID? {
        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              identifier.hasPrefix(itemPrefix) else {
            return nil
        }
        return UUID(uuidString: String(identifier.dropFirst(itemPrefix.count)))
    }

    @MainActor
    static func reindexRecentTransactions(environment: AppEnvironment, limit: Int = 250) {
        guard !environment.isDatabaseUnavailable, CSSearchableIndex.isIndexingAvailable() else { return }
        let ledgerID = environment.activeLedgerID
        let txRepo = environment.transactionRepository
        let ledgerRepo = environment.ledgerRepository
        let accountRepo = environment.accountRepository

        Task.detached(priority: .utility) {
            guard let details = try? txRepo.fetchLedgerTransactions(ledgerID: ledgerID, fromMs: nil, toMs: nil),
                  let categories = try? ledgerRepo.listCategories(ledgerID: ledgerID, direction: nil, includeDeleted: true),
                  let accounts = try? accountRepo.listAccountBalances(ledgerID: ledgerID, includeArchived: true) else {
                return
            }

            let categoryMap = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
            let accountMap = Dictionary(uniqueKeysWithValues: accounts.map { ($0.account.id, $0.account.name) })
            let recent = Array(details.prefix(max(1, limit)))

            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "yyyy/MM/dd"

            let items: [CSSearchableItem] = recent.map { detail in
                let tx = detail.transaction
                let catName = tx.categoryID.flatMap { categoryMap[$0] } ?? "未分类"
                let accName = accountMap[tx.accountID] ?? ""
                let amountText = Money.format(tx.amountMinor, currencyCode: tx.currencyCode)
                let title = (tx.merchant?.isEmpty == false ? tx.merchant! : catName) + " · " + amountText
                let dateText = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(tx.occurredAt) / 1000))

                var descParts = [dateText, catName]
                if !accName.isEmpty { descParts.append(accName) }
                if let intent = tx.spendIntent { descParts.append(intent.displayName) }
                if let note = tx.note, !note.isEmpty { descParts.append(note) }

                let attributes = CSSearchableItemAttributeSet(contentType: .text)
                attributes.title = title
                attributes.contentDescription = descParts.joined(separator: " · ")
                var keywords = [catName, accName, amountText]
                if let merchant = tx.merchant, !merchant.isEmpty { keywords.append(merchant) }
                if let note = tx.note, !note.isEmpty { keywords.append(note) }
                if let intent = tx.spendIntent { keywords.append(intent.displayName) }
                attributes.keywords = keywords

                return CSSearchableItem(
                    uniqueIdentifier: "\(itemPrefix)\(tx.id.uuidString)",
                    domainIdentifier: transactionDomainIdentifier,
                    attributeSet: attributes
                )
            }

            let index = CSSearchableIndex.default()
            try? await index.deleteSearchableItems(withDomainIdentifiers: [transactionDomainIdentifier])
            if !items.isEmpty {
                try? await index.indexSearchableItems(items)
            }
        }
    }
}
