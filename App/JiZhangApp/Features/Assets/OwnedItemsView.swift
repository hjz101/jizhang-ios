import LedgerCore
import SwiftUI

struct OwnedItemsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var summary: OwnedItemsSummary?
    @State private var filterStatus: OwnedItemStatus? = nil
    @State private var currencyCode = "CNY"
    @State private var showCreateSheet = false
    @State private var sellTargetItem: OwnedItem?
    @State private var soldPriceText = ""
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var filteredItems: [OwnedItemMetrics] {
        let all = summary?.items ?? []
        guard let filterStatus else { return all }
        return all.filter { $0.item.status == filterStatus }
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let s = summary {
                        heroCard(s)
                    }

                    if let statusMessage {
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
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

                    filterBar(accent: accent)

                    if filteredItems.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "shippingbox")
                                .font(.title)
                                .foregroundStyle(accent)
                            Text("还没有登记持有物品")
                                .font(.subheadline.weight(.medium))
                            Text("把手机、电脑、耳机、相机或健身年卡录进来，看每天/每次使用成本一点点降到回本！")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button {
                                showCreateSheet = true
                            } label: {
                                Label("登记第一件物品", systemImage: "plus")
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
                        ForEach(filteredItems) { metrics in
                            itemCard(metrics, accent: accent)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("我的物品 · 回本追踪")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showCreateSheet = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
        .sheet(isPresented: $showCreateSheet) {
            CreateOwnedItemSheet(currencyCode: currencyCode) {
                reloadData()
            }
        }
        .alert("二手出掉回血", isPresented: Binding(
            get: { sellTargetItem != nil },
            set: { if !$0 { sellTargetItem = nil } }
        )) {
            TextField("回血成交价（元）", text: $soldPriceText)
                .keyboardType(.decimalPad)
            Button("取消", role: .cancel) { sellTargetItem = nil }
            Button("确认出掉") { commitSold() }
        } message: {
            Text("输入「\(sellTargetItem?.title ?? "")」二手卖出金额，系统将自动计算真实净拥有成本。")
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            reloadData()
        }
    }

    private func heroCard(_ s: OwnedItemsSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("服役中 \(s.activeCount) 件 · 综合使用成本")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.82))
                Spacer()
                if s.dustyCount > 0 {
                    Text("吃灰 \(s.dustyCount) 件")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.orange.opacity(0.75)))
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(environment.maskedMoney(s.totalDailyCostMinor, currencyCode: currencyCode))
                    .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                Text("/ 天·次合计")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.75))
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("累计购入总值")
                        .font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                    Text(environment.maskedMoney(s.totalPurchaseMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("扣除二手回血净投入")
                        .font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                    Text(environment.maskedMoney(s.totalNetCostMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                }
            }
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 24)
    }

    private func filterBar(accent: Color) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterPill(title: "全部", isSelected: filterStatus == nil, accent: accent) {
                    filterStatus = nil
                }
                ForEach(OwnedItemStatus.allCases, id: \.self) { st in
                    filterPill(title: st.displayName, isSelected: filterStatus == st, accent: accent) {
                        filterStatus = st
                    }
                }
            }
        }
    }

    private func filterPill(title: String, isSelected: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isSelected ? .white : .primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(isSelected ? accent : Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private func itemCard(_ m: OwnedItemMetrics, accent: Color) -> some View {
        let item = m.item
        let unitLabel = item.billingMode == .byUse ? "/次" : "/天"

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: item.category.systemImage)
                    .font(.title3)
                    .foregroundStyle(accent)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(accent.opacity(0.14)))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                        if m.hasHitTargetCost {
                            Text("已回本")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.green.opacity(0.16)))
                        }
                        if m.isDusty {
                            Text("吃灰预警")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.orange.opacity(0.16)))
                        }
                    }
                    Text("\(item.category.displayName) · \(item.status.displayName) · 购入 \(environment.maskedMoney(item.purchasePriceMinor, currencyCode: currencyCode))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(environment.maskedMoney(m.unitCostMinor, currencyCode: currencyCode))\(unitLabel)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(m.hasHitTargetCost ? Color.green : accent)
                    Text(item.billingMode == .byUse ? "已用 \(item.useCount) 次" : "已服役 \(m.daysOwned) 天")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let wDays = m.warrantyDaysRemaining {
                Text(wDays >= 0 ? "质保剩余 \(wDays) 天" : "已过保 \(-wDays) 天")
                    .font(.caption2)
                    .foregroundStyle(wDays >= 0 && wDays <= 30 ? Color.orange : Color.secondary)
            }

            if item.status == .sold, let sold = item.soldPriceMinor {
                Text("已二手回血 \(environment.maskedMoney(sold, currencyCode: currencyCode)) · 实际净成本 \(environment.maskedMoney(m.netCostMinor, currencyCode: currencyCode))")
                    .font(.caption2)
                    .foregroundStyle(.green)
            } else {
                HStack(spacing: 8) {
                    Button {
                        logOneUse(item)
                    } label: {
                        Label(item.billingMode == .byUse ? "用过一次 +1" : "今日使用打卡", systemImage: "hand.thumbsup.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(accent))
                    }
                    .buttonStyle(.plain)

                    Button {
                        soldPriceText = ""
                        sellTargetItem = item
                    } label: {
                        Text("二手回血")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.green.opacity(0.14)))
                    }
                    .buttonStyle(.plain)

                    if item.status != .idle {
                        Button {
                            markIdle(item)
                        } label: {
                            Text("标吃灰")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(Color.orange.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 20)
        .contextMenu {
            Button(role: .destructive) {
                try? environment.ownedItemRepository.deleteItem(id: item.id)
                reloadData()
            } label: {
                Label("删除物品", systemImage: "trash")
            }
        }
    }

    private func reloadData() {
        do {
            let ledgerID = environment.activeLedgerID
            if let ledger = try environment.ledgerRepository.listLedgers().first(where: { $0.id == ledgerID }) {
                currencyCode = ledger.currencyCode
            }
            summary = try environment.ownedItemRepository.summary(ledgerID: ledgerID)
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func logOneUse(_ item: OwnedItem) {
        do {
            let updated = try environment.ownedItemRepository.logUsage(itemID: item.id, delta: 1)
            statusMessage = "「\(updated.title)」使用次数 +1（累计 \(updated.useCount) 次）！"
            environment.notifyMutation()
            reloadData()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func markIdle(_ item: OwnedItem) {
        _ = try? environment.ownedItemRepository.updateStatus(itemID: item.id, status: .idle)
        reloadData()
    }

    private func commitSold() {
        guard let target = sellTargetItem else { return }
        guard let minor = try? Money.parseMinorUnits(soldPriceText.trimmingCharacters(in: .whitespacesAndNewlines)),
              minor >= 0 else {
            errorMessage = "请输入有效的回血金额。"
            return
        }
        do {
            _ = try environment.ownedItemRepository.updateStatus(itemID: target.id, status: .sold, soldPriceMinor: minor)
            sellTargetItem = nil
            statusMessage = "「\(target.title)」已标记二手出掉，回血 \(Money.format(minor, currencyCode: currencyCode))！"
            environment.notifyMutation()
            reloadData()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct CreateOwnedItemSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let currencyCode: String
    let onSaved: () -> Void

    @State private var title = ""
    @State private var category: OwnedItemCategory = .electronics
    @State private var priceText = ""
    @State private var billingMode: OwnedItemBillingMode = .byDay
    @State private var purchaseDate = Date()
    @State private var targetCostText = ""
    @State private var hasWarranty = false
    @State private var warrantyEndDate = Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date()
    @State private var note = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("物品信息") {
                    TextField("名称（如 MacBook Pro / 咖啡机 / 健身年卡）", text: $title)
                    Picker("类别", selection: $category) {
                        ForEach(OwnedItemCategory.allCases, id: \.self) { c in
                            Text(c.displayName).tag(c)
                        }
                    }
                    TextField("购入价格（元）", text: $priceText).keyboardType(.decimalPad)
                    DatePicker("购入日期", selection: $purchaseDate, displayedComponents: .date)
                }

                Section("回本摊销方式") {
                    Picker("计价方式", selection: $billingMode) {
                        ForEach(OwnedItemBillingMode.allCases, id: \.self) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    TextField(
                        billingMode == .byUse ? "回本目标单次成本（元，可选）" : "回本目标日均成本（元，可选，如 5）",
                        text: $targetCostText
                    )
                    .keyboardType(.decimalPad)
                }

                Section("质保与备注") {
                    Toggle("记录质保到期日", isOn: $hasWarranty)
                    if hasWarranty {
                        DatePicker("质保截止日", selection: $warrantyEndDate, displayedComponents: .date)
                    }
                    TextField("备注（可选）", text: $note)
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("登记持有物品")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.fontWeight(.semibold)
                }
            }
        }
    }

    private func save() {
        do {
            let price = try Money.parseMinorUnits(priceText.trimmingCharacters(in: .whitespacesAndNewlines))
            let target: Int64? = targetCostText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : try Money.parseMinorUnits(targetCostText.trimmingCharacters(in: .whitespacesAndNewlines))
            _ = try environment.ownedItemRepository.createItem(
                ledgerID: environment.activeLedgerID,
                title: title,
                category: category,
                purchasePriceMinor: price,
                currencyCode: currencyCode,
                purchaseDateMs: Int64((purchaseDate.timeIntervalSince1970 * 1000).rounded()),
                billingMode: billingMode,
                targetUnitCostMinor: target,
                warrantyEndMs: hasWarranty ? Int64((warrantyEndDate.timeIntervalSince1970 * 1000).rounded()) : nil,
                note: note.isEmpty ? nil : note
            )
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
