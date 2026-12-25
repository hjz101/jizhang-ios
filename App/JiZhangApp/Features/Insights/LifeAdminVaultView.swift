import LedgerCore
import SwiftUI

struct LifeAdminVaultView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var items: [LifeAdminRecordMetrics] = []
    @State private var filterKind: LifeAdminRecordKind? = nil
    @State private var showAddSheet = false
    @State private var savingTarget: LifeAdminRecord?
    @State private var savingAmountText = ""
    @State private var currencyCode = "CNY"
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var filtered: [LifeAdminRecordMetrics] {
        guard let filterKind else { return items }
        return items.filter { $0.record.recordKind == filterKind }
    }

    private var expiringSoonCount: Int {
        items.filter { $0.daysUntilExpiry <= 30 }.count
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    heroCard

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

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            pill("全部", selected: filterKind == nil, accent: accent) { filterKind = nil }
                            ForEach(LifeAdminRecordKind.allCases, id: \.self) { k in
                                pill(k.displayName, selected: filterKind == k, accent: accent) { filterKind = k }
                            }
                        }
                    }

                    if filtered.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "crown.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(.orange)
                            Text("会员回本计算器 & 合约证件防忘")
                                .font(.headline.weight(.semibold))
                            Text("追踪 88VIP / 山姆 / AI 会员到底值不值续费，并盯紧租房合同、宽带与驾照护照到期日。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button { showAddSheet = true } label: {
                                Label("登记第一项", systemImage: "plus")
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
                        ForEach(filtered) { m in
                            recordCard(m, accent: accent)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("会员回本 & 合约证件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showAddSheet = true } label: { Image(systemName: "plus.circle.fill") }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            AddLifeAdminSheet { reload() }
        }
        .alert("记一笔会员省钱 / 权益回血", isPresented: Binding(
            get: { savingTarget != nil },
            set: { if !$0 { savingTarget = nil } }
        )) {
            TextField("本次省下金额（元，如免邮 8 / 满减 30）", text: $savingAmountText)
                .keyboardType(.decimalPad)
            Button("取消", role: .cancel) { savingTarget = nil }
            Button("记入回本") { commitSaving() }
        } message: {
            Text("累加「\(savingTarget?.title ?? "")」的实际权益收益，自动更新续费值不值评分。")
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            reload()
        }
    }

    private var heroCard: some View {
        let totalFees = items.filter { $0.record.recordKind == .membership }.reduce(Int64(0)) { $0 + $1.record.annualFeeMinor }
        let totalRecovered = items.filter { $0.record.recordKind == .membership }.reduce(Int64(0)) { $0 + $1.record.recoveredValueMinor }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("全局到期防忘雷达 · 共 \(items.count) 项")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.84))
                Spacer()
                if expiringSoonCount > 0 {
                    Text("30 天内到期 \(expiringSoonCount) 项")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.red.opacity(0.75)))
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("会员年费总投入").font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                    Text(environment.maskedMoney(totalFees, currencyCode: currencyCode))
                        .font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("累计权益回血").font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                    Text(environment.maskedMoney(totalRecovered, currencyCode: currencyCode))
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(totalRecovered >= totalFees ? Color(hex: 0x4ADE80) : .white)
                }
            }
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 24)
    }

    private func pill(_ title: String, selected: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? .white : .primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(selected ? accent : Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private func recordCard(_ m: LifeAdminRecordMetrics, accent: Color) -> some View {
        let r = m.record
        let urgent = m.daysUntilExpiry <= r.remindDaysBefore
        let badgeColor: Color = m.daysUntilExpiry < 0 ? .red : (urgent ? .orange : .secondary)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: r.recordKind.systemImage)
                    .font(.title3)
                    .foregroundStyle(accent)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(accent.opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(r.title).font(.subheadline.weight(.semibold))
                        if r.autoRenew {
                            Text("自动续费").font(.caption2.weight(.bold)).foregroundStyle(.red)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(Color.red.opacity(0.14)))
                        }
                    }
                    Text("\(r.recordKind.displayName) · 到期日 \(formatShortDateCN(r.expiryDateMs))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Text(m.daysUntilExpiry < 0 ? "已过期 \(-m.daysUntilExpiry) 天" : "剩 \(m.daysUntilExpiry) 天")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(badgeColor)
            }

            if r.recordKind == .membership && r.annualFeeMinor > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(m.roiVerdict)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(m.roiPercent >= 100 ? Color.green : Color.orange)
                        Spacer()
                        Text("回血 \(environment.maskedMoney(r.recoveredValueMinor, currencyCode: currencyCode)) / 年费 \(environment.maskedMoney(r.annualFeeMinor, currencyCode: currencyCode))")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    ProgressView(value: min(1.0, Double(r.recoveredValueMinor) / Double(r.annualFeeMinor)))
                        .tint(m.roiPercent >= 100 ? .green : accent)
                    Button {
                        savingAmountText = ""
                        savingTarget = r
                    } label: {
                        Label("用了一次权益 · 记省钱回血（已用 \(r.usageCount) 次）", systemImage: "plus.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(accent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 18)
        .contextMenu {
            Button(role: .destructive) {
                try? environment.lifeAdminRepository.deleteAdminRecord(id: r.id)
                reload()
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func reload() {
        do {
            let ledgerID = environment.activeLedgerID
            if let ledger = try environment.ledgerRepository.listLedgers().first(where: { $0.id == ledgerID }) {
                currencyCode = ledger.currencyCode
            }
            items = try environment.lifeAdminRepository.listAdminMetrics(ledgerID: ledgerID)
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func commitSaving() {
        guard let target = savingTarget else { return }
        guard let minor = try? parseNonNegativeMinor(savingAmountText) else {
            errorMessage = "请输入有效金额。"
            return
        }
        do {
            _ = try environment.lifeAdminRepository.recordMembershipSaving(recordID: target.id, savedMinor: minor)
            savingTarget = nil
            statusMessage = "已为「\(target.title)」记录省钱回血 \(Money.format(minor, currencyCode: currencyCode))！"
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct AddLifeAdminSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let onSaved: () -> Void

    @State private var title = ""
    @State private var kind: LifeAdminRecordKind = .membership
    @State private var annualFeeText = ""
    @State private var expiryDate = Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date()
    @State private var autoRenew = true
    @State private var note = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("项目信息") {
                    TextField("名称（如 山姆会员 / 租房合同 / 驾照换证）", text: $title)
                    Picker("类别", selection: $kind) {
                        ForEach(LifeAdminRecordKind.allCases, id: \.self) { k in Text(k.displayName).tag(k) }
                    }
                    .pickerStyle(.segmented)
                    if kind == .membership {
                        TextField("年费（元，如 260 / 88）", text: $annualFeeText).keyboardType(.decimalPad)
                    }
                    DatePicker("到期日", selection: $expiryDate, displayedComponents: .date)
                    Toggle("开启了自动续费（需提前取消预警）", isOn: $autoRenew)
                    TextField("备注（可选）", text: $note)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("新增会员 / 合约 / 证件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.fontWeight(.semibold) }
            }
        }
    }

    private func save() {
        do {
            let fee = try parseNonNegativeMinor(annualFeeText)
            _ = try environment.lifeAdminRepository.addAdminRecord(
                ledgerID: environment.activeLedgerID,
                title: title,
                recordKind: kind,
                annualFeeMinor: fee,
                expiryDateMs: Int64((expiryDate.timeIntervalSince1970 * 1000).rounded()),
                autoRenew: autoRenew,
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
