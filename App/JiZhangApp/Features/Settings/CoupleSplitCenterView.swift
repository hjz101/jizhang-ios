import LedgerCore
import SwiftUI

struct CoupleSplitCenterView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var summary: CoupleBalanceSummary?
    @State private var entries: [SharedSplitEntry] = []
    @State private var settlements: [SharedSettlementRecord] = []
    @State private var showSettledEntries = false
    @State private var showAddEntry = false
    @State private var showConfirmSettle = false
    @State private var currencyCode = "CNY"
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let summary {
                        settlementHeroCard(summary, accent: accent)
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

                    entriesSection(accent: accent)

                    if !settlements.isEmpty {
                        settlementsHistorySection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("情侣 / 共享分账中心")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showAddEntry = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
        .sheet(isPresented: $showAddEntry) {
            AddCoupleSplitSheet(currencyCode: currencyCode) {
                reloadData()
            }
        }
        .confirmationDialog("确认一键结清当前所有待平账明细？", isPresented: $showConfirmSettle, titleVisibility: .visible) {
            Button("确认结清并归档", role: .destructive) {
                performSettlement()
            }
            Button("取消", role: .cancel) {}
        } message: {
            if let s = summary {
                let absText = Money.format(abs(s.netPartnerOwesMeMinor), currencyCode: currencyCode)
                Text(
                    s.netPartnerOwesMeMinor > 0
                        ? "核销后将记录：伴侣向我转账 \(absText)，并归档 \(s.unsettledCount) 笔共同支出。"
                        : (s.netPartnerOwesMeMinor < 0
                            ? "核销后将记录：我向伴侣转账 \(absText)，并归档 \(s.unsettledCount) 笔共同支出。"
                            : "双方净额已平，将归档 \(s.unsettledCount) 笔共同支出。")
                )
            }
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            reloadData()
        }
        .onChange(of: showSettledEntries) { _, _ in
            reloadData()
        }
    }

    private func settlementHeroCard(_ s: CoupleBalanceSummary, accent: Color) -> some View {
        let headline: String = {
            if s.netPartnerOwesMeMinor > 0 {
                return "伴侣应转给你"
            } else if s.netPartnerOwesMeMinor < 0 {
                return "你应转给伴侣"
            } else {
                return "双方已两清"
            }
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("当前未结清 · \(s.unsettledCount) 笔共同消费")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.82))
                Spacer()
                if s.unsettledCount > 0 {
                    Button {
                        showConfirmSettle = true
                    } label: {
                        Label("一键平账", systemImage: "checkmark.seal.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.white.opacity(0.24)))
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
                Text(environment.maskedMoney(abs(s.netPartnerOwesMeMinor), currencyCode: currencyCode))
                    .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
            }

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("我已垫付 / 应承担")
                        .font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                    Text("\(environment.maskedMoney(s.myPaidMinor, currencyCode: currencyCode)) / \(environment.maskedMoney(s.myShouldBearMinor, currencyCode: currencyCode))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("伴侣垫付 / 应承担")
                        .font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                    Text("\(environment.maskedMoney(s.partnerPaidMinor, currencyCode: currencyCode)) / \(environment.maskedMoney(s.partnerShouldBearMinor, currencyCode: currencyCode))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                }
            }
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 24)
    }

    private func entriesSection(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                GlassSectionHeader(title: "共同消费分摊明细", trailing: "\(entries.count) 笔")
            }

            HStack {
                Toggle("包含已结清记录", isOn: $showSettledEntries)
                    .font(.caption)
                    .tint(accent)
                Spacer()
                Button {
                    showAddEntry = true
                } label: {
                    Label("记共同支出", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)
            }
            .cardContainerStyle(padding: 12, cornerRadius: 16)

            if entries.isEmpty {
                Text("暂无待分摊消费。点击「记共同支出」，支持 AA 均摊、按收入比例（如 60%/40%）或单方全额垫付。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .cardContainerStyle(padding: 18, cornerRadius: 20)
            } else {
                ForEach(entries) { entry in
                    entryRowCard(entry)
                }
            }
        }
    }

    private func entryRowCard(_ entry: SharedSplitEntry) -> some View {
        let myPct = entry.myShareBps / 100
        let partnerPct = 100 - myPct
        let delta = entry.partnerOwesMeDeltaMinor

        return HStack(spacing: 12) {
            Image(systemName: entry.paidBy == .me ? "person.fill.checkmark" : "person.2.fill")
                .foregroundStyle(entry.paidBy == .me ? Color.blue : Color.pink)
                .frame(width: 36, height: 36)
                .background(Circle().fill((entry.paidBy == .me ? Color.blue : Color.pink).opacity(0.14)))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.title)
                        .font(.subheadline.weight(.semibold))
                    if entry.isSettled {
                        Text("已平账")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.secondary.opacity(0.15)))
                    }
                }
                Text("\(entry.paidBy.displayName)垫付 · 我 \(myPct)% / 伴侣 \(partnerPct)% · \(formatShortDateCN(entry.occurredAt))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(environment.maskedMoney(entry.amountMinor, currencyCode: currencyCode))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                Text(delta >= 0 ? "伴侣欠 +\(environment.maskedMoney(delta, currencyCode: currencyCode))" : "我欠 \(environment.maskedMoney(abs(delta), currencyCode: currencyCode))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(delta >= 0 ? Color.green : Color.orange)
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 18)
        .contextMenu {
            Button(role: .destructive) {
                try? environment.coupleSplitRepository.deleteEntry(id: entry.id)
                reloadData()
            } label: {
                Label("删除记录", systemImage: "trash")
            }
        }
    }

    private var settlementsHistorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "历史平账记录", trailing: "\(settlements.count) 次")
            ForEach(settlements) { rec in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(rec.fromParty.displayName) → \(rec.toParty.displayName) 结清 \(rec.settledEntryCount) 笔")
                            .font(.subheadline.weight(.medium))
                        Text(formatShortDateCN(rec.settledAt) + (rec.note.map { " · \($0)" } ?? ""))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(environment.maskedMoney(rec.amountMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.green)
                }
                .cardContainerStyle(padding: 14, cornerRadius: 18)
            }
        }
    }

    private func reloadData() {
        do {
            let ledgerID = environment.activeLedgerID
            if let ledger = try environment.ledgerRepository.listLedgers().first(where: { $0.id == ledgerID }) {
                currencyCode = ledger.currencyCode
            }
            summary = try environment.coupleSplitRepository.balanceSummary(ledgerID: ledgerID)
            entries = try environment.coupleSplitRepository.listEntries(ledgerID: ledgerID, includeSettled: showSettledEntries)
            settlements = try environment.coupleSplitRepository.listSettlements(ledgerID: ledgerID)
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func performSettlement() {
        do {
            let rec = try environment.coupleSplitRepository.settleAllUnsettled(
                ledgerID: environment.activeLedgerID,
                currencyCode: currencyCode,
                note: "一键月结平账"
            )
            if let rec {
                statusMessage = "已平账：\(rec.fromParty.displayName)向\(rec.toParty.displayName)结算 \(Money.format(rec.amountMinor, currencyCode: currencyCode))"
            } else {
                statusMessage = "已结清并归档全部待分摊明细（净额为 0）。"
            }
            errorMessage = nil
            reloadData()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct AddCoupleSplitSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let currencyCode: String
    let onSaved: () -> Void

    @State private var title = ""
    @State private var amountText = ""
    @State private var paidBy: SplitParty = .me
    @State private var rule: CoupleSplitRule = .equal5050
    @State private var customMyPercent: Double = 60
    @State private var note = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("共同消费信息") {
                    TextField("事由（如 房租 / 山姆采购 / 火锅）", text: $title)
                    TextField("总金额（元）", text: $amountText).keyboardType(.decimalPad)
                    Picker("谁付的钱", selection: $paidBy) {
                        ForEach(SplitParty.allCases, id: \.self) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("分摊规则") {
                    Picker("方式", selection: $rule) {
                        ForEach(CoupleSplitRule.allCases, id: \.self) { r in
                            Text(r.displayName).tag(r)
                        }
                    }

                    if rule == .ratioCustom {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("我承担 \(Int(customMyPercent))%")
                                Spacer()
                                Text("伴侣承担 \(100 - Int(customMyPercent))%")
                            }
                            .font(.caption.monospacedDigit())
                            Slider(value: $customMyPercent, in: 0...100, step: 5)
                        }
                    }
                }

                Section("备注") {
                    TextField("可选备注", text: $note)
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("记一笔共同支出")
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
            let minor = try Money.parseMinorUnits(amountText.trimmingCharacters(in: .whitespacesAndNewlines))
            let bps: Int = rule == .ratioCustom ? Int(customMyPercent) * 100 : rule.defaultMyShareBps
            _ = try environment.coupleSplitRepository.addEntry(
                ledgerID: environment.activeLedgerID,
                title: title,
                amountMinor: minor,
                currencyCode: currencyCode,
                paidBy: paidBy,
                splitRule: rule,
                myShareBps: bps,
                note: note.isEmpty ? nil : note
            )
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
