import LedgerCore
import SwiftUI

struct TagBreakdownView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeLedger: Ledger?
    @State private var items: [TagSpendSummary] = []
    @State private var selectedTag: String?
    @State private var tagTransactions: [TransactionDetail] = []
    @State private var categoriesByID: [UUID: LedgerCore.Category] = [:]
    @State private var accountsByID: [UUID: Account] = [:]
    @State private var lifeRate: LifeHoursReferenceRate?
    @State private var errorMessage: String?

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if items.isEmpty {
                        ContentUnavailableView(
                            "还没有 #标签 账单",
                            systemImage: "number",
                            description: Text("记一笔时展开更多选项添加 #日本游、#装修、#出差 等标签，或明细页多选批量打标签，即可跨分类汇总专项总花费。")
                        )
                        .cardContainerStyle(padding: 20, cornerRadius: 22)
                    } else {
                        ForEach(items) { item in
                            tagCard(item)
                        }

                        if let selectedTag {
                            VStack(alignment: .leading, spacing: 0) {
                                HStack {
                                    Text("#\(selectedTag) 关联流水（\(tagTransactions.count) 笔）")
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)

                                Divider().opacity(0.5)

                                ForEach(Array(tagTransactions.prefix(40)), id: \.transaction.id) { detail in
                                    TransactionRowView(
                                        detail: detail,
                                        categoriesByID: categoriesByID,
                                        accountsByID: accountsByID,
                                        lifeRate: lifeRate,
                                        displayInLifeHours: environment.displayInLifeHours
                                    )
                                    if detail.id != tagTransactions.prefix(40).last?.id {
                                        Divider().padding(.leading, 64).opacity(0.5)
                                    }
                                }
                            }
                            .cardContainerStyle(padding: 0, cornerRadius: 22)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("标签与项目账单")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            loadData()
        }
    }

    private func tagCard(_ item: TagSpendSummary) -> some View {
        let isSelected = selectedTag == item.tag
        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                selectedTag = isSelected ? nil : item.tag
                if let tag = selectedTag {
                    loadTagTransactions(tag)
                } else {
                    tagTransactions = []
                }
            }
        } label: {
            HStack(spacing: 12) {
                Text("#")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.teal)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.teal.opacity(0.15)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.tag)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    if let rate = lifeRate,
                       let mins = LifeHoursFormatter.minutes(forAmountMinor: item.totalNetMinor, hourlyRateMinor: rate.hourlyRateMinor) {
                        Text("\(item.count) 笔 · 折合 \(LifeHoursFormatter.formatCompact(minutes: mins, dailyStandardMinutes: rate.dailyStandardMinutes)) 工时")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(item.count) 笔支出")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Text(environment.maskedMoney(item.totalNetMinor, currencyCode: currencyCode))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            .cardContainerStyle(padding: 14, cornerRadius: 20)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(isSelected ? Color.teal : .clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
    }

    private func loadTagTransactions(_ tag: String) {
        guard let ledgerID = activeLedger?.id else { return }
        tagTransactions = (try? environment.transactionRepository.searchTransactions(
            ledgerID: ledgerID,
            filter: TransactionSearchFilter(tag: tag, limit: 100)
        )) ?? []
    }

    private func loadData() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            activeLedger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
            guard let ledgerID = activeLedger?.id else { return }

            items = try environment.insightsService.tagBreakdown(ledgerID: ledgerID)
            let cats = try environment.ledgerRepository.listCategories(ledgerID: ledgerID, direction: nil, includeDeleted: true)
            categoriesByID = Dictionary(uniqueKeysWithValues: cats.map { ($0.id, $0) })
            let accs = try environment.accountRepository.listAccountBalances(ledgerID: ledgerID, includeArchived: true).map(\.account)
            accountsByID = Dictionary(uniqueKeysWithValues: accs.map { ($0.id, $0) })

            let now = Date()
            let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: now)
            lifeRate = (try? environment.lifeHoursService.computeDashboard(
                ledgerID: ledgerID,
                year: comps.year ?? 2026,
                month: comps.month ?? 1,
                referenceDate: now,
                savingsTargetMinor: environment.monthlySavingsTargetMinor
            ))?.lifeRate

            if let selectedTag {
                loadTagTransactions(selectedTag)
            }
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
