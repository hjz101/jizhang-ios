import LedgerCore
import SwiftUI

struct ReceivablesLedgerView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    private enum FilterTab: String, CaseIterable, Identifiable {
        case pending
        case settled

        var id: String { rawValue }
        var title: String {
            switch self {
            case .pending: "待核销"
            case .settled: "已结清 / 放弃"
            }
        }
    }

    @State private var activeLedger: Ledger?
    @State private var filter: FilterTab = .pending
    @State private var pendingItems: [PendingReimbursementItem] = []
    @State private var settledExpenses: [TransactionDetail] = []
    @State private var categoriesByID: [UUID: LedgerCore.Category] = [:]
    @State private var lifeRate: LifeHoursReferenceRate?
    @State private var settlingExpenseID: UUID?
    @State private var showBatchSettlement = false
    @State private var writingOffItem: PendingReimbursementItem?
    @State private var exportedPDFURL: URL?
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    private var currencyCode: String {
        activeLedger?.currencyCode ?? "CNY"
    }

    private var totalPendingMinor: Int64 {
        pendingItems.reduce(0) { $0 + $1.pendingMinor }
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    heroCard

                    if let statusBanner {
                        let income = environment.themeAccent.incomeColor(for: colorScheme)
                        Label(statusBanner, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(income)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: income, padding: 12, cornerRadius: 18)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    Picker("状态", selection: $filter) {
                        ForEach(FilterTab.allCases) { tab in
                            Text(tab.title).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)

                    if filter == .pending {
                        pendingSection
                    } else {
                        settledSection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("应收 / 报销 / AA 台账")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !pendingItems.isEmpty {
                    if let exportedPDFURL {
                        ShareLink(item: exportedPDFURL) {
                            Label("分享 PDF", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Button {
                            exportReimbursementPDF()
                        } label: {
                            Label("导出 PDF", systemImage: "doc.richtext")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showBatchSettlement) {
            ReimbursementSettlementSheet(
                ledgerID: environment.activeLedgerID,
                currencyCode: currencyCode
            ) {
                settlingExpenseID = nil
                statusBanner = "已登记回款核销"
                loadData()
            }
        }
        .alert(
            "转为个人支出（放弃核销）",
            isPresented: Binding(
                get: { writingOffItem != nil },
                set: { if !$0 { writingOffItem = nil } }
            )
        ) {
            Button("取消", role: .cancel) { writingOffItem = nil }
            Button("确认放弃", role: .destructive) {
                if let item = writingOffItem {
                    writeOff(item)
                }
                writingOffItem = nil
            }
        } message: {
            if let item = writingOffItem {
                Text("将「\(item.expense.merchant ?? "垫付")」剩余待报销 \(Money.format(item.pendingMinor, currencyCode: currencyCode)) 转为个人承担支出？")
            }
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            loadData()
        }
    }

    private var heroCard: some View {
        let tint: Color = totalPendingMinor > 0 ? .orange : environment.themeAccent.incomeColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("待收回垫付总额", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                Spacer()
                Text("\(pendingItems.count) 笔未结清")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline) {
                Text(environment.maskedMoney(totalPendingMinor, currencyCode: currencyCode))
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Spacer()
                if totalPendingMinor > 0 {
                    Button {
                        settlingExpenseID = nil
                        showBatchSettlement = true
                    } label: {
                        Text("一键批量回款")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(Color.orange))
                    }
                    .buttonStyle(.plain)
                }
            }

            if totalPendingMinor > 0, let rate = lifeRate,
               let mins = LifeHoursFormatter.minutes(forAmountMinor: totalPendingMinor, hourlyRateMinor: rate.hourlyRateMinor) {
                Text("别人或公司还欠你约 \(LifeHoursFormatter.formatCompact(minutes: mins, dailyStandardMinutes: rate.dailyStandardMinutes)) 的工时")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if totalPendingMinor == 0 {
                Text("所有报销与 AA 垫付均已结清，账目清爽。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .liquidGlassTintedCard(tint: tint, padding: 18, cornerRadius: 24)
    }

    @ViewBuilder
    private var pendingSection: some View {
        if pendingItems.isEmpty {
            ContentUnavailableView(
                "暂无待收回垫付",
                systemImage: "checkmark.seal.fill",
                description: Text("记支出时填写「待报销 / AA」金额，就会自动汇总在这里等待核销。")
            )
            .cardContainerStyle(padding: 20, cornerRadius: 22)
        } else {
            ForEach(pendingItems) { item in
                let tx = item.expense
                let catName = tx.categoryID.flatMap { categoriesByID[$0]?.name } ?? "支出"
                let title = tx.merchant?.nonEmpty ?? tx.note?.nonEmpty ?? catName

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text("\(formatShortDateCN(tx.occurredAt)) · 原垫付 \(Money.format(tx.reimbursableMinor, currencyCode: tx.currencyCode))")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("待收 \(environment.maskedMoney(item.pendingMinor, currencyCode: tx.currencyCode))")
                                .font(.subheadline.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                            if tx.reimbursedMinor > 0 {
                                Text("已收 \(Money.format(tx.reimbursedMinor, currencyCode: tx.currencyCode))")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        Button {
                            settlingExpenseID = tx.id
                            showBatchSettlement = true
                        } label: {
                            Label("登记回款", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                                .background(Capsule().fill(environment.themeAccent.incomeColor(for: colorScheme)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            writingOffItem = item
                        } label: {
                            Label("放弃转个人", systemImage: "person.badge.minus")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                                .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .cardContainerStyle(padding: 14, cornerRadius: 20)
            }
        }
    }

    @ViewBuilder
    private var settledSection: some View {
        if settledExpenses.isEmpty {
            ContentUnavailableView(
                "暂无已结清记录",
                systemImage: "tray",
                description: Text("完成报销核销或转个人支出后的记录会归档在这里。")
            )
            .cardContainerStyle(padding: 20, cornerRadius: 22)
        } else {
            let visibleSettled = Array(settledExpenses.prefix(50))
            VStack(spacing: 0) {
                ForEach(visibleSettled, id: \.transaction.id) { detail in
                    let tx = detail.transaction
                    let catName = tx.categoryID.flatMap { categoriesByID[$0]?.name } ?? "支出"
                    let title = tx.merchant?.nonEmpty ?? tx.note?.nonEmpty ?? catName
                    let isWrittenOff = tx.reimbursementStatus == .writtenOff

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text("\(formatShortDateCN(tx.occurredAt)) · \(isWrittenOff ? "已转个人" : "已核销回款")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(environment.maskedMoney(tx.reimbursableMinor, currencyCode: tx.currencyCode))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(isWrittenOff ? Color.secondary : Color.green)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    if detail.id != visibleSettled.last?.id {
                        Divider().padding(.leading, 14).opacity(0.5)
                    }
                }
            }
            .cardContainerStyle(padding: 0, cornerRadius: 22)
        }
    }

    private func exportReimbursementPDF() {
        do {
            let entries: [ReimbursementPDFGenerator.Entry] = pendingItems.map { item in
                let tx = item.expense
                let catName = tx.categoryID.flatMap { categoriesByID[$0]?.name } ?? "支出"
                let title = tx.merchant?.nonEmpty ?? tx.note?.nonEmpty ?? catName
                let atts = (try? environment.attachmentRepository.listAttachments(transactionID: tx.id)) ?? []
                let imgs = atts.compactMap {
                    AttachmentStorage.loadImage(fileName: $0.fileName, in: environment.attachmentsDirectoryURL)
                }
                return ReimbursementPDFGenerator.Entry(
                    dateText: formatShortDateCN(tx.occurredAt),
                    title: title,
                    categoryName: catName,
                    reimbursableText: Money.format(tx.reimbursableMinor, currencyCode: tx.currencyCode),
                    pendingText: Money.format(item.pendingMinor, currencyCode: tx.currencyCode),
                    note: tx.note,
                    images: imgs
                )
            }
            let url = try ReimbursementPDFGenerator.generatePDF(
                ledgerName: activeLedger?.name ?? "个人账本",
                currencyCode: currencyCode,
                totalPendingText: Money.format(totalPendingMinor, currencyCode: currencyCode),
                entries: entries
            )
            exportedPDFURL = url
            statusBanner = "报销单 PDF（含小票附图）已就绪，点击右上角分享或打印。"
        } catch {
            errorMessage = "生成 PDF 失败：\(error.localizedDescription)"
        }
    }

    private func writeOff(_ item: PendingReimbursementItem) {
        do {
            _ = try environment.transactionRepository.writeOffReimbursement(
                expenseID: item.expense.id,
                amountMinor: nil,
                writtenOffAtMs: Int64((Date().timeIntervalSince1970 * 1000).rounded()),
                actorID: environment.localUserID
            )
            statusBanner = "已将剩余待报销金额转为个人支出"
            environment.notifyMutation()
            loadData()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func loadData() {
        do {
            let ledgers = try environment.ledgerRepository.listLedgers()
            activeLedger = ledgers.first(where: { $0.id == environment.activeLedgerID }) ?? ledgers.first
            guard let ledgerID = activeLedger?.id else { return }

            pendingItems = try environment.transactionRepository.listPendingReimbursements(ledgerID: ledgerID)
            let allTxs = try environment.transactionRepository.fetchLedgerTransactions(ledgerID: ledgerID, fromMs: nil, toMs: nil)
            settledExpenses = allTxs.filter {
                $0.transaction.kind == .expense
                    && $0.transaction.reimbursableMinor > 0
                    && $0.pendingReimbursableMinor == 0
            }
            let cats = try environment.ledgerRepository.listCategories(ledgerID: ledgerID, direction: nil, includeDeleted: true)
            categoriesByID = Dictionary(uniqueKeysWithValues: cats.map { ($0.id, $0) })
            let now = Date()
            let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: now)
            lifeRate = (try? environment.lifeHoursService.computeDashboard(
                ledgerID: ledgerID,
                year: comps.year ?? 2026,
                month: comps.month ?? 1,
                referenceDate: now,
                savingsTargetMinor: environment.monthlySavingsTargetMinor
            ))?.lifeRate
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
