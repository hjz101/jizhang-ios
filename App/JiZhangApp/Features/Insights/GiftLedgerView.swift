import LedgerCore
import SwiftUI
import UIKit

struct GiftLedgerView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var overview: GiftLedgerOverview?
    @State private var selectedRelation: GiftRelation? = nil
    @State private var searchText = ""
    @State private var selectedContact: GiftContactSummary?
    @State private var showAddRecord = false
    @State private var prefillContactName = ""
    @State private var prefillRelation: GiftRelation = .friend
    @State private var prefillDirection: GiftDirection = .given
    @State private var prefillAmountText = ""
    @State private var exportedPDFURL: URL?
    @State private var currencyCode = "CNY"
    @State private var errorMessage: String?

    private var filteredContacts: [GiftContactSummary] {
        let all = overview?.contacts ?? []
        return all.filter { item in
            if let rel = selectedRelation, item.contact.relation != rel { return false }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty && !item.contact.name.localizedCaseInsensitiveContains(q) {
                return false
            }
            return true
        }
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let ov = overview {
                        heroCard(ov)

                        if !ov.pendingReciprocateContacts.isEmpty {
                            pendingReciprocateStrip(ov.pendingReciprocateContacts, accent: accent)
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }

                    filterBar(accent: accent)

                    if filteredContacts.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "gift.circle.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(.red)
                            Text("人情往来 · 随礼回礼独立礼簿")
                                .font(.headline.weight(.semibold))
                            Text("记清每一笔婚礼份子钱、满月酒、乔迁与压岁钱，三年后一眼查清对方当初随了多少、该回多少。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button {
                                openAddSheet()
                            } label: {
                                Label("记第一笔人情往来", systemImage: "plus")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 10)
                                    .background(Capsule().fill(Color.red.gradient))
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                        .cardContainerStyle(padding: 24, cornerRadius: 22)
                    } else {
                        ForEach(filteredContacts) { summary in
                            Button {
                                selectedContact = summary
                            } label: {
                                contactCard(summary, accent: accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("人情往来 & 随礼账簿")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索亲友姓名")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let url = exportedPDFURL {
                    ShareLink(item: url) {
                        Image(systemName: "square.and.arrow.up")
                    }
                } else {
                    Button {
                        exportGiftBookPDF()
                    } label: {
                        Image(systemName: "doc.richtext")
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    openAddSheet()
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
        .sheet(isPresented: $showAddRecord) {
            AddGiftRecordSheet(
                currencyCode: currencyCode,
                initialName: prefillContactName,
                initialRelation: prefillRelation,
                initialDirection: prefillDirection,
                initialAmountText: prefillAmountText
            ) {
                reloadData()
            }
        }
        .sheet(item: $selectedContact) { contactSummary in
            GiftContactDetailSheet(
                summary: contactSummary,
                currencyCode: currencyCode,
                onQuickReciprocate: { target in
                    selectedContact = nil
                    openAddSheet(
                        name: target.contact.name,
                        relation: target.contact.relation,
                        direction: .given,
                        amountMinor: target.suggestedReturnMinor
                    )
                },
                onMutated: {
                    reloadData()
                }
            )
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            reloadData()
        }
    }

    private func heroCard(_ ov: GiftLedgerOverview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("人情礼金总览 · \(ov.contacts.count) 位往来亲友")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.84))
                Spacer()
                if !ov.pendingReciprocateContacts.isEmpty {
                    Text("待回礼 \(ov.pendingReciprocateContacts.count) 人")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.orange.opacity(0.8)))
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(ov.netBalanceMinor >= 0 ? "人情净收" : "人情净随")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.8))
                Text(environment.maskedMoney(abs(ov.netBalanceMinor), currencyCode: currencyCode))
                    .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("累计随出").font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                    Text(environment.maskedMoney(ov.totalGivenMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("累计收到").font(.caption2).foregroundStyle(Color.white.opacity(0.75))
                    Text(environment.maskedMoney(ov.totalReceivedMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
                }
            }
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 24)
    }

    private func pendingReciprocateStrip(_ list: [GiftContactSummary], accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "待回礼提醒（对方随多于我）", trailing: "\(list.count) 位")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(list) { item in
                        Button {
                            selectedContact = item
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 4) {
                                    Text(item.contact.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                    Text(item.contact.relation.displayName).font(.caption2).foregroundStyle(.secondary)
                                }
                                Text("建议回礼 \(environment.maskedMoney(item.suggestedReturnMinor, currencyCode: currencyCode))")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.red)
                            }
                            .padding(12)
                            .liquidGlassTintedCard(tint: .red, padding: 0, cornerRadius: 16)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func filterBar(accent: Color) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                pill("全部", selected: selectedRelation == nil, accent: accent) { selectedRelation = nil }
                ForEach(GiftRelation.allCases, id: \.self) { rel in
                    pill(rel.displayName, selected: selectedRelation == rel, accent: accent) { selectedRelation = rel }
                }
            }
        }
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

    private func contactCard(_ s: GiftContactSummary, accent: Color) -> some View {
        HStack(spacing: 12) {
            Text(String(s.contact.name.prefix(1)))
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.red.opacity(0.8)))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(s.contact.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(s.contact.relation.displayName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                }
                Text("随出 \(environment.maskedMoney(s.totalGivenMinor, currencyCode: currencyCode)) · 收到 \(environment.maskedMoney(s.totalReceivedMinor, currencyCode: currencyCode)) · \(s.recordCount) 笔")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(s.netReceivedMinusGivenMinor >= 0 ? "净收 \(environment.maskedMoney(s.netReceivedMinusGivenMinor, currencyCode: currencyCode))" : "净随 \(environment.maskedMoney(abs(s.netReceivedMinusGivenMinor), currencyCode: currencyCode))")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(s.netReceivedMinusGivenMinor > 0 ? Color.orange : accent)
                Text("参考回礼 \(environment.maskedMoney(s.suggestedReturnMinor, currencyCode: currencyCode))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 18)
    }

    private func openAddSheet(
        name: String = "",
        relation: GiftRelation = .friend,
        direction: GiftDirection = .given,
        amountMinor: Int64? = nil
    ) {
        prefillContactName = name
        prefillRelation = relation
        prefillDirection = direction
        prefillAmountText = amountMinor.map { plainMinorString($0) } ?? ""
        showAddRecord = true
    }

    private func reloadData() {
        do {
            let ledgerID = environment.activeLedgerID
            if let ledger = try environment.ledgerRepository.listLedgers().first(where: { $0.id == ledgerID }) {
                currencyCode = ledger.currencyCode
            }
            overview = try environment.giftLedgerRepository.overview(ledgerID: ledgerID)
            exportedPDFURL = nil
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func exportGiftBookPDF() {
        guard let ov = overview else { return }
        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let data = renderer.pdfData { ctx in
            ctx.beginPage()
            var y: CGFloat = 44
            let titleAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 20)]
            let subAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.darkGray]
            let rowAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)]

            "JiZhang 人情往来礼金账簿".draw(at: CGPoint(x: 40, y: y), withAttributes: titleAttrs)
            y += 30
            "累计随出：\(Money.format(ov.totalGivenMinor, currencyCode: currencyCode))   累计收到：\(Money.format(ov.totalReceivedMinor, currencyCode: currencyCode))   往来人数：\(ov.contacts.count) 位".draw(at: CGPoint(x: 40, y: y), withAttributes: subAttrs)
            y += 28

            for contact in ov.contacts {
                if y > 770 {
                    ctx.beginPage()
                    y = 44
                }
                let header = "• \(contact.contact.name)（\(contact.contact.relation.displayName)） | 随出 \(Money.format(contact.totalGivenMinor, currencyCode: currencyCode)) / 收到 \(Money.format(contact.totalReceivedMinor, currencyCode: currencyCode)) | 建议回礼 \(Money.format(contact.suggestedReturnMinor, currencyCode: currencyCode))"
                header.draw(at: CGPoint(x: 40, y: y), withAttributes: rowAttrs)
                y += 20
            }
        }
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("JiZhang-礼金账簿.pdf")
        try? data.write(to: tmpURL)
        exportedPDFURL = tmpURL
    }
}

private struct GiftContactDetailSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let summary: GiftContactSummary
    let currencyCode: String
    let onQuickReciprocate: (GiftContactSummary) -> Void
    let onMutated: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("智能回礼参考") {
                    HStack {
                        Text("建议回礼金额")
                        Spacer()
                        Text(Money.format(summary.suggestedReturnMinor, currencyCode: currencyCode))
                            .font(.headline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.red)
                    }
                    Text(summary.suggestionReason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("按建议金额登记回礼") {
                        onQuickReciprocate(summary)
                    }
                }

                Section("双向往来时间轴（\(summary.records.count) 笔）") {
                    ForEach(summary.records) { rec in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(rec.direction.displayName) · \(rec.eventType.displayName)")
                                    .font(.subheadline.weight(.medium))
                                Text(formatShortDateCN(rec.occurredAtMs) + (rec.note.map { " · \($0)" } ?? ""))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text((rec.direction == .received ? "+" : "-") + Money.format(rec.amountMinor, currencyCode: currencyCode))
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(rec.direction == .received ? .green : .red)
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            try? environment.giftLedgerRepository.deleteRecord(id: summary.records[idx].id)
                        }
                        onMutated()
                        dismiss()
                    }
                }
            }
            .navigationTitle("\(summary.contact.name)（\(summary.contact.relation.displayName)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }
}

private struct AddGiftRecordSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let currencyCode: String
    let onSaved: () -> Void

    @State private var name: String
    @State private var relation: GiftRelation
    @State private var direction: GiftDirection
    @State private var eventType: GiftEventType = .wedding
    @State private var amountText: String
    @State private var occurredAt = Date()
    @State private var note = ""
    @State private var errorMessage: String?

    init(
        currencyCode: String,
        initialName: String,
        initialRelation: GiftRelation,
        initialDirection: GiftDirection,
        initialAmountText: String,
        onSaved: @escaping () -> Void
    ) {
        self.currencyCode = currencyCode
        self.onSaved = onSaved
        _name = State(initialValue: initialName)
        _relation = State(initialValue: initialRelation)
        _direction = State(initialValue: initialDirection)
        _amountText = State(initialValue: initialAmountText)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("往来对象与方向") {
                    TextField("亲友姓名（自动归档到同一人档案）", text: $name)
                    Picker("关系", selection: $relation) {
                        ForEach(GiftRelation.allCases, id: \.self) { r in Text(r.displayName).tag(r) }
                    }
                    Picker("方向", selection: $direction) {
                        ForEach(GiftDirection.allCases, id: \.self) { d in Text(d.displayName).tag(d) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("礼金详情") {
                    Picker("事由", selection: $eventType) {
                        ForEach(GiftEventType.allCases, id: \.self) { e in Text(e.displayName).tag(e) }
                    }
                    TextField("金额（元，如 600 / 800 / 1000）", text: $amountText).keyboardType(.decimalPad)
                    DatePicker("日期", selection: $occurredAt, displayedComponents: .date)
                    TextField("备注（如 酒店/微信红包）", text: $note)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("登记人情往来")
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
            _ = try environment.giftLedgerRepository.addRecord(
                ledgerID: environment.activeLedgerID,
                contactName: name,
                relation: relation,
                direction: direction,
                eventType: eventType,
                amountMinor: minor,
                currencyCode: currencyCode,
                occurredAtMs: Int64((occurredAt.timeIntervalSince1970 * 1000).rounded()),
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
