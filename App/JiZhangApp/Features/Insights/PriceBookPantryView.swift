import LedgerCore
import SwiftUI

struct PriceBookPantryView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var summaries: [PriceBookItemSummary] = []
    @State private var showAddEntry = false
    @State private var prefillName = ""
    @State private var prefillUnit = "kg"
    @State private var currencyCode = "CNY"
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let statusMessage {
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .green, padding: 12, cornerRadius: 16)
                    }
                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }

                    if summaries.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "tag.circle.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(.orange)
                            Text("日用品底价小本本 & 囤货消耗管家")
                                .font(.headline.weight(.semibold))
                            Text("自动折算每公斤 / 每100抽 / 每升标准单价，标出历史最低神价，同时记录囤货余量与断货补货天数。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button {
                                prefillName = ""
                                prefillUnit = "kg"
                                showAddEntry = true
                            } label: {
                                Label("记第一个日用品底价", systemImage: "plus")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 10)
                                    .background(Capsule().fill(accent))
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                        .cardContainerStyle(padding: 24, cornerRadius: 22)
                    } else {
                        ForEach(summaries) { sum in
                            itemCard(sum, accent: accent)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("底价小本本 & 囤货管家")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    prefillName = ""
                    prefillUnit = "kg"
                    showAddEntry = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
        .sheet(isPresented: $showAddEntry) {
            AddPriceBookEntrySheet(initialName: prefillName, initialUnit: prefillUnit) {
                reload()
            }
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            reload()
        }
    }

    private func itemCard(_ sum: PriceBookItemSummary, accent: Color) -> some View {
        let item = sum.item
        let lowStock = item.stockRemainingCount <= 1

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.headline.weight(.semibold))
                    Text("\(item.category) · 换算单位：每 \(item.standardUnit) · 已记录 \(sum.entries.count) 次比价")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if let low = sum.historicalLowUnitMinor {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("历史神价 \(environment.maskedMoney(low, currencyCode: currencyCode))/\(item.standardUnit)")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.red)
                        if let store = sum.historicalLowStore {
                            Text("渠道：\(store)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            HStack {
                Label("余量 \(item.stockRemainingCount) 份", systemImage: "shippingbox.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(lowStock ? .orange : .primary)
                Spacer()
                Text(item.stockRemainingCount == 0 ? "已断货，建议盯神价补货" : "预计可撑 \(sum.predictedDaysUntilOut) 天")
                    .font(.caption2)
                    .foregroundStyle(lowStock ? .orange : .secondary)
            }

            HStack(spacing: 8) {
                Button {
                    openPack(item)
                } label: {
                    Label("开封一包 (-1)", systemImage: "minus.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(accent.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .disabled(item.stockRemainingCount == 0)

                Button {
                    prefillName = item.name
                    prefillUnit = item.standardUnit
                    showAddEntry = true
                } label: {
                    Label("记新价格 / 补货", systemImage: "plus.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 20)
        .contextMenu {
            Button(role: .destructive) {
                try? environment.lifeAdminRepository.deletePriceItem(id: item.id)
                reload()
            } label: {
                Label("删除商品", systemImage: "trash")
            }
        }
    }

    private func reload() {
        do {
            let ledgerID = environment.activeLedgerID
            if let ledger = try environment.ledgerRepository.listLedgers().first(where: { $0.id == ledgerID }) {
                currencyCode = ledger.currencyCode
            }
            summaries = try environment.lifeAdminRepository.listPriceBookSummaries(ledgerID: ledgerID)
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func openPack(_ item: PriceBookItem) {
        do {
            let updated = try environment.lifeAdminRepository.openOnePack(itemID: item.id)
            statusMessage = "已开封 1 份「\(updated.name)」，剩余库存 \(updated.stockRemainingCount) 份。"
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct AddPriceBookEntrySheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let onSaved: () -> Void

    @State private var name: String
    @State private var standardUnit: String
    @State private var category = "日用"
    @State private var storeName = "京东自营"
    @State private var paidText = ""
    @State private var packQtyText = "1"
    @State private var addedStock = 1
    @State private var avgDays = 30
    @State private var errorMessage: String?

    private let unitOptions = ["kg", "L", "100抽", "件", "500g", "100ml"]

    init(initialName: String, initialUnit: String, onSaved: @escaping () -> Void) {
        self.onSaved = onSaved
        _name = State(initialValue: initialName)
        _standardUnit = State(initialValue: initialUnit)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("商品与换算标准") {
                    TextField("商品名（如 蓝月亮洗衣液 / 维达抽纸 / 猫粮）", text: $name)
                    TextField("渠道（京东 / 山姆 / 拼多多 / 盒马）", text: $storeName)
                    Picker("比价标准单位", selection: $standardUnit) {
                        ForEach(unitOptions, id: \.self) { u in Text("每 \(u)").tag(u) }
                    }
                }
                Section("实付与规格（自动折算单价）") {
                    TextField("实付总价（元，如 39.9）", text: $paidText).keyboardType(.decimalPad)
                    TextField("含多少标准单位（如 2.5 代表 2.5\(standardUnit)）", text: $packQtyText).keyboardType(.decimalPad)
                    Stepper("入库囤货份数：+\(addedStock) 份", value: $addedStock, in: 0...50)
                    Stepper("单份消耗周期：约 \(avgDays) 天", value: $avgDays, in: 3...365, step: 5)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("记录价格 & 补货")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.fontWeight(.semibold) }
            }
        }
    }

    private func save() {
        do {
            let paid = try Money.parseMinorUnits(paidText.trimmingCharacters(in: .whitespacesAndNewlines))
            guard let qtyMicros = WealthScale.parseMicros(packQtyText), qtyMicros > 0 else {
                errorMessage = "请输入大于 0 的规格数量。"
                return
            }
            _ = try environment.lifeAdminRepository.upsertPriceEntry(
                ledgerID: environment.activeLedgerID,
                itemName: name,
                category: category,
                standardUnit: standardUnit,
                storeName: storeName,
                paidMinor: paid,
                packQuantityMicros: qtyMicros,
                addedPacksToStock: addedStock,
                avgDaysPerPack: avgDays
            )
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
