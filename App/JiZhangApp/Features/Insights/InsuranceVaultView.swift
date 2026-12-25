import LedgerCore
import SwiftUI

struct InsuranceVaultView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    private enum ClaimScenario: String, CaseIterable, Identifiable {
        case all
        case hospital
        case accident
        case auto

        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "全部保单"
            case .hospital: "住院 / 疾病理赔"
            case .accident: "意外出险"
            case .auto: "车险出险"
            }
        }
        func matches(_ type: InsuranceCoverageType) -> Bool {
            switch self {
            case .all: true
            case .hospital: type == .medical || type == .criticalIllness || type == .life
            case .accident: type == .accident || type == .medical
            case .auto: type == .auto
            }
        }
    }

    @State private var overview: InsuranceVaultOverview?
    @State private var claimScenario: ClaimScenario = .all
    @State private var showAddPolicy = false
    @State private var currencyCode = "CNY"
    @State private var errorMessage: String?

    private var displayedPolicies: [InsurancePolicy] {
        (overview?.policies ?? []).filter { claimScenario.matches($0.coverageType) }
    }

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let ov = overview {
                        heroCard(ov)
                        if !ov.memberMatrix.isEmpty {
                            memberMatrixSection(ov.memberMatrix, accent: accent)
                        }
                    }

                    // Emergency claim quick-filter
                    VStack(alignment: .leading, spacing: 8) {
                        GlassSectionHeader(title: "紧急理赔场景速查")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(ClaimScenario.allCases) { sc in
                                    let active = claimScenario == sc
                                    Button {
                                        claimScenario = sc
                                    } label: {
                                        Text(sc.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(active ? .white : .primary)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 7)
                                            .background(Capsule().fill(active ? Color.red : Color.primary.opacity(0.08)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }

                    if displayedPolicies.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "cross.case.circle.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(.teal)
                            Text("家庭保单库 & 保障缺口矩阵")
                                .font(.headline.weight(.semibold))
                            Text("收拢散落在微信、支付宝与各家保司的医疗/重疾/意外/车险保单，关键时刻一秒查保单号与理赔电话。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button {
                                showAddPolicy = true
                            } label: {
                                Label("登记第一份保单", systemImage: "plus")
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
                        ForEach(displayedPolicies) { policy in
                            policyCard(policy, accent: accent)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("家庭保单与保障库")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showAddPolicy = true } label: { Image(systemName: "plus.circle.fill") }
            }
        }
        .sheet(isPresented: $showAddPolicy) {
            AddInsurancePolicySheet { reload() }
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            reload()
        }
    }

    private func heroCard(_ ov: InsuranceVaultOverview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("在保 \(ov.policies.count) 份 · 总风险保额")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.82))
                Spacer()
                if !ov.upcomingRenewals30d.isEmpty {
                    Text("30 天内续保 \(ov.upcomingRenewals30d.count) 份")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.orange.opacity(0.8)))
                }
            }
            Text(environment.maskedMoney(ov.totalCoverageMinor, currencyCode: currencyCode))
                .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
            HStack {
                Text("全年合计保费 \(environment.maskedMoney(ov.totalAnnualPremiumMinor, currencyCode: currencyCode))/年")
                Spacer()
                Text("折合月均 \(environment.maskedMoney(ov.totalAnnualPremiumMinor / 12, currencyCode: currencyCode))")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.84))
        }
        .liquidGlassHeroCard(padding: 18, cornerRadius: 24)
    }

    private func memberMatrixSection(_ rows: [MemberCoverageMatrixRow], accent: Color) -> some View {
        let pillars: [InsuranceCoverageType] = [.medical, .criticalIllness, .accident, .life]
        return VStack(alignment: .leading, spacing: 8) {
            GlassSectionHeader(title: "家庭成员四大基础保障矩阵")
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(row.insuredPerson).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("年缴 \(environment.maskedMoney(row.totalAnnualPremiumMinor, currencyCode: currencyCode))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        ForEach(pillars, id: \.self) { p in
                            let has = row.coveredTypes.contains(p)
                            HStack(spacing: 3) {
                                Image(systemName: has ? "checkmark.circle.fill" : "exclamationmark.circle")
                                Text(p.shortLabel)
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(has ? .green : .orange)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(Capsule().fill((has ? Color.green : Color.orange).opacity(0.14)))
                        }
                    }
                }
                .cardContainerStyle(padding: 14, cornerRadius: 18)
            }
        }
    }

    private func policyCard(_ p: InsurancePolicy, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.policyName).font(.subheadline.weight(.semibold))
                    Text("\(p.insuredPerson) · \(p.coverageType.displayName) · \(p.insurer)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("保额 \(environment.maskedMoney(p.coverageAmountMinor, currencyCode: currencyCode))")
                        .font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(accent)
                    Text("保费 \(environment.maskedMoney(p.annualPremiumMinor, currencyCode: currencyCode))/年")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                Text("续保日：\(formatShortDateCN(p.renewalDateMs))")
                if p.deductibleMinor > 0 {
                    Text("免赔额：\(environment.maskedMoney(p.deductibleMinor, currencyCode: currencyCode))")
                }
                Spacer()
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            if let no = p.policyNumber, !no.isEmpty {
                Text("保单号：\(no)").font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
            if let phone = p.claimPhone, !phone.isEmpty,
               let telURL = URL(string: "tel://\(phone.filter(\.isNumber))") {
                Link(destination: telURL) {
                    Label("紧急报案电话：\(phone)", systemImage: "phone.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.red.opacity(0.12)))
                }
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 18)
        .contextMenu {
            Button(role: .destructive) {
                try? environment.lifeAdminRepository.deletePolicy(id: p.id)
                reload()
            } label: {
                Label("删除保单", systemImage: "trash")
            }
        }
    }

    private func reload() {
        do {
            let ledgerID = environment.activeLedgerID
            if let ledger = try environment.ledgerRepository.listLedgers().first(where: { $0.id == ledgerID }) {
                currencyCode = ledger.currencyCode
            }
            overview = try environment.lifeAdminRepository.insuranceOverview(ledgerID: ledgerID)
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}

private struct AddInsurancePolicySheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let onSaved: () -> Void

    @State private var policyName = ""
    @State private var insurer = ""
    @State private var insuredPerson = "本人"
    @State private var coverageType: InsuranceCoverageType = .medical
    @State private var premiumText = ""
    @State private var coverageText = "4000000"
    @State private var deductibleText = "10000"
    @State private var policyNumber = ""
    @State private var claimPhone = ""
    @State private var renewalDate = Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date()
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("保单基础信息") {
                    TextField("保单名称（如 好医保·长期医疗）", text: $policyName)
                    TextField("承保公司（如 人保 / 平安 / 太平洋）", text: $insurer)
                    TextField("被保人（本人 / 配偶 / 父母 / 爱宠）", text: $insuredPerson)
                    Picker("保障类型", selection: $coverageType) {
                        ForEach(InsuranceCoverageType.allCases, id: \.self) { t in Text(t.displayName).tag(t) }
                    }
                }
                Section("保费与保额") {
                    TextField("年缴保费（元）", text: $premiumText).keyboardType(.decimalPad)
                    TextField("最高保额（元，如 4000000）", text: $coverageText).keyboardType(.decimalPad)
                    TextField("免赔额（元，可选）", text: $deductibleText).keyboardType(.decimalPad)
                    DatePicker("下次续保日", selection: $renewalDate, displayedComponents: .date)
                }
                Section("理赔速查") {
                    TextField("保单号（可选）", text: $policyNumber)
                    TextField("报案电话（如 95518）", text: $claimPhone).keyboardType(.phonePad)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("登记家庭保单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.fontWeight(.semibold) }
            }
        }
    }

    private func save() {
        do {
            let prem = try parseNonNegativeMinor(premiumText)
            let cov = try parseNonNegativeMinor(coverageText)
            let ded = try parseNonNegativeMinor(deductibleText)
            _ = try environment.lifeAdminRepository.addPolicy(
                ledgerID: environment.activeLedgerID,
                policyName: policyName,
                insurer: insurer,
                insuredPerson: insuredPerson,
                coverageType: coverageType,
                annualPremiumMinor: prem,
                coverageAmountMinor: cov,
                deductibleMinor: ded,
                policyNumber: policyNumber.isEmpty ? nil : policyNumber,
                claimPhone: claimPhone.isEmpty ? nil : claimPhone,
                renewalDateMs: Int64((renewalDate.timeIntervalSince1970 * 1000).rounded())
            )
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
