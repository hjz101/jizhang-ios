import LedgerCore
import SwiftUI

struct TransactionRowView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let detail: TransactionDetail
    let categoriesByID: [UUID: LedgerCore.Category]
    let accountsByID: [UUID: Account]
    var lifeRate: LifeHoursReferenceRate? = nil
    var displayInLifeHours: Bool = false

    private var tx: LedgerCore.Transaction { detail.transaction }

    private var category: LedgerCore.Category? {
        tx.categoryID.flatMap { categoriesByID[$0] }
    }

    private var accountName: String {
        accountsByID[tx.accountID]?.name ?? "账户"
    }

    private var counterpartyName: String? {
        tx.counterpartyAccountID.flatMap { accountsByID[$0]?.name }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(iconColor.opacity(0.14))
                    .frame(width: 40, height: 40)
                Image(systemName: iconName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(iconColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(primaryTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let secondary = secondarySubtitle {
                        Text(secondary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Text(accountLine)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                if !badges.isEmpty {
                    BadgeFlowLayout(horizontalSpacing: 5, verticalSpacing: 4) {
                        ForEach(badges) { badge in
                            Text(badge.text)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(badge.color)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(badge.color.opacity(0.12))
                                )
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                if let lifePrimary = expenseLifeHoursLabel {
                    Text("⏱ \(lifePrimary)")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(isHeavyLifeExpense ? Color.orange : amountColor)

                    Text("\(amountText) · \(Self.formatTime(tx.occurredAt))")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                } else {
                    Text(amountText)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(amountColor)

                    Text(Self.formatTime(tx.occurredAt))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .contentShape(Rectangle())
    }

    private var primaryTitle: String {
        switch tx.kind {
        case .expense:
            if tx.isSplit { return "多笔拆单" }
            return category?.name ?? "支出"
        case .income:
            return category?.name ?? "收入"
        case .transfer:
            return "转账"
        case .refund:
            return "退款"
        case .reimbursementSettlement:
            return "报销核销"
        case .salaryCredit:
            return tx.salaryComponent == .housingFund ? "公积金入账" : "工资入账"
        case .balanceAdjustment:
            return tx.adjustmentSubtype == .valuationChange ? "估值变动" : "余额校准"
        }
    }

    private var secondarySubtitle: String? {
        tx.merchant?.nonEmpty ?? tx.note?.nonEmpty
    }

    private var accountLine: String {
        if tx.kind == .transfer, let counterpartyName {
            if tx.feeMinor > 0 {
                return "\(accountName) → \(counterpartyName) · 手续费 \(Money.format(tx.feeMinor, currencyCode: tx.currencyCode))"
            }
            return "\(accountName) → \(counterpartyName)"
        }
        if let origMinor = tx.originalAmountMinor, let origCode = tx.originalCurrencyCode {
            return "\(accountName) · 原币 \(Money.format(origMinor, currencyCode: origCode))"
        }
        return accountName
    }

    private var iconName: String {
        switch tx.kind {
        case .expense:
            if tx.isSplit { return "square.split.2x1" }
            return category?.icon ?? "minus.circle.fill"
        case .income:
            return category?.icon ?? "plus.circle.fill"
        case .transfer:
            return "arrow.left.arrow.right"
        case .refund:
            return "arrow.uturn.backward"
        case .reimbursementSettlement:
            return "arrow.trianglehead.2.clockwise.rotate.90"
        case .salaryCredit:
            return tx.salaryComponent == .housingFund ? "building.columns.fill" : "banknote.fill"
        case .balanceAdjustment:
            return tx.adjustmentSubtype == .valuationChange ? "chart.line.uptrend.xyaxis" : "slider.horizontal.3"
        }
    }

    private var iconColor: Color {
        switch tx.kind {
        case .expense:
            if tx.isSplit { return .indigo }
            return LedgerTheme.color(for: category?.colorToken)
        case .income:
            return LedgerTheme.color(for: category?.colorToken ?? "green")
        case .transfer:
            return .blue
        case .refund:
            return .teal
        case .reimbursementSettlement:
            return .orange
        case .salaryCredit:
            return .green
        case .balanceAdjustment:
            return .secondary
        }
    }

    private var expenseLifeMinutes: Int64? {
        guard tx.kind == .expense, displayInLifeHours, let lifeRate else { return nil }
        let netMinor = max(0, detail.netPaidMinor)
        guard netMinor > 0 else { return nil }
        return LifeHoursFormatter.minutes(forAmountMinor: netMinor, hourlyRateMinor: lifeRate.hourlyRateMinor)
    }

    private var expenseLifeHoursLabel: String? {
        guard let mins = expenseLifeMinutes, let lifeRate else { return nil }
        return LifeHoursFormatter.formatCompact(minutes: mins, dailyStandardMinutes: lifeRate.dailyStandardMinutes)
    }

    private var isHeavyLifeExpense: Bool {
        guard let mins = expenseLifeMinutes, let lifeRate else { return false }
        return mins >= Int64(max(60, lifeRate.dailyStandardMinutes))
    }

    private var amountText: String {
        if environment.isPrivacyMaskEnabled {
            return environment.maskedMoney(tx.amountMinor, currencyCode: tx.currencyCode)
        }
        switch tx.kind {
        case .expense:
            return "-\(Money.format(tx.amountMinor, currencyCode: tx.currencyCode))"
        case .income, .refund, .reimbursementSettlement, .salaryCredit:
            return "+\(Money.format(tx.amountMinor, currencyCode: tx.currencyCode))"
        case .transfer:
            return Money.format(tx.amountMinor, currencyCode: tx.currencyCode)
        case .balanceAdjustment:
            let delta = tx.signedDeltaMinor ?? 0
            return Money.format(delta, currencyCode: tx.currencyCode, showSign: true)
        }
    }

    private var amountColor: Color {
        let incomeColor = environment.themeAccent.incomeColor(for: colorScheme)
        let expenseColor = environment.themeAccent.expenseColor(for: colorScheme)
        switch tx.kind {
        case .expense: return .primary
        case .income, .refund, .reimbursementSettlement, .salaryCredit: return incomeColor
        case .transfer: return .secondary
        case .balanceAdjustment:
            return (tx.signedDeltaMinor ?? 0) >= 0 ? incomeColor : expenseColor
        }
    }

    private struct BadgeItem: Identifiable {
        let id: String
        let text: String
        let color: Color
    }

    private var badges: [BadgeItem] {
        var result: [BadgeItem] = []
        switch tx.kind {
        case .expense:
            if let intent = tx.spendIntent {
                let intentColor: Color = switch intent {
                case .essential: .blue
                case .joy: .purple
                case .impulse: .orange
                case .social: .pink
                }
                result.append(BadgeItem(id: "intent-\(intent.rawValue)", text: intent.displayName, color: intentColor))
            }
            if tx.isSplit {
                result.append(BadgeItem(id: "split", text: "拆单", color: .indigo))
            }
            if detail.totalRefundedMinor > 0 {
                let refunded = Money.format(detail.totalRefundedMinor, currencyCode: tx.currencyCode)
                let netPaid = Money.format(detail.netPaidMinor, currencyCode: tx.currencyCode)
                result.append(BadgeItem(id: "refund", text: "已退 \(refunded) · 净付 \(netPaid)", color: .teal))
            }
            let pending = detail.pendingReimbursableMinor
            if pending > 0 {
                result.append(BadgeItem(id: "pending", text: "待报销 \(Money.format(pending, currencyCode: tx.currencyCode))", color: .orange))
            } else if tx.reimbursementStatus == .settled {
                result.append(BadgeItem(id: "settled", text: "已核销", color: .green))
            }
            if tx.reimbursementStatus == .writtenOff || tx.writtenOffMinor > 0 {
                result.append(BadgeItem(id: "writtenOff", text: "已转个人", color: .brown))
            }
        case .transfer:
            result.append(BadgeItem(id: "transfer", text: "转账", color: .blue))
        case .refund:
            result.append(BadgeItem(id: "kindRefund", text: "退款", color: .teal))
        case .reimbursementSettlement:
            result.append(BadgeItem(id: "kindReimb", text: "已核销", color: .green))
        case .salaryCredit:
            result.append(BadgeItem(id: "salary", text: "工资", color: .green))
        case .balanceAdjustment:
            result.append(BadgeItem(id: "calibration", text: "校准", color: .secondary))
        case .income:
            break
        }
        for tag in tx.decodedTags.prefix(3) {
            result.append(BadgeItem(id: "tag-\(tag)", text: "#\(tag)", color: .teal))
        }
        return result
    }

    private static func formatTime(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }
}

private struct BadgeFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            x += size.width + horizontalSpacing
            usedWidth = max(usedWidth, x - horizontalSpacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(usedWidth, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
