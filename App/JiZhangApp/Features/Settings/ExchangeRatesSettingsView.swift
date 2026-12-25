import LedgerCore
import SwiftUI

struct ExchangeRatesSettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var rates: [ExchangeRate] = []
    @State private var editingRate: ExchangeRate?
    @State private var rateInputText: String = ""
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            LiquidGlassBackground()

            ScrollView {
                VStack(spacing: 14) {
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

                    VStack(spacing: 0) {
                        ForEach(rates) { rate in
                            let meta = CurrencyMetadata.metadata(for: rate.currencyCode)
                            Button {
                                editingRate = rate
                                rateInputText = ExchangeRateRepository.formatRate(micros: rate.rateToBaseMicros)
                            } label: {
                                HStack(spacing: 12) {
                                    Text(meta?.symbol ?? rate.currencyCode)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(environment.themeAccent.accentColor(for: colorScheme))
                                        .frame(width: 44, height: 34)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(environment.themeAccent.accentColor(for: colorScheme).opacity(0.14))
                                        )

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(rate.currencyCode) · \(meta?.chineseName ?? rate.currencyCode)")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(rate.updatedAt > 0 ? "自定义汇率 · \(formatShortDateCN(rate.updatedAt))" : "内置离线参考汇率")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Text("1 = ¥\(ExchangeRateRepository.formatRate(micros: rate.rateToBaseMicros))")
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.primary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if rate.id != rates.last?.id {
                                Divider().padding(.leading, 70).opacity(0.5)
                            }
                        }
                    }
                    .cardContainerStyle(padding: 0, cornerRadius: 22)

                    Text("记一笔时切换币种，将按此处离线汇率折算为人民币记入总账，并保留原币金额标签。纯本地保存，不联网。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("多币种离线汇率表")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            editingRate.map { "设置 \($0.currencyCode) → CNY 汇率" } ?? "设置汇率",
            isPresented: Binding(
                get: { editingRate != nil },
                set: { if !$0 { editingRate = nil } }
            )
        ) {
            TextField("例如 7.25", text: $rateInputText)
                .keyboardType(.decimalPad)
            Button("取消", role: .cancel) { editingRate = nil }
            if let rate = editingRate, rate.updatedAt > 0 {
                Button("恢复默认") {
                    resetRate(rate.currencyCode)
                    editingRate = nil
                }
            }
            Button("保存") {
                if let rate = editingRate {
                    saveRate(code: rate.currencyCode)
                }
                editingRate = nil
            }
        } message: {
            Text("请输入 1 单位外币等于多少人民币（CNY）。")
        }
        .task {
            loadRates()
        }
    }

    private func loadRates() {
        do {
            rates = try environment.exchangeRateRepository.listRates()
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func saveRate(code: String) {
        guard let decimal = Decimal(string: rateInputText.trimmingCharacters(in: .whitespacesAndNewlines)),
              decimal > 0 else {
            errorMessage = "请输入大于 0 的有效汇率数值。"
            return
        }
        do {
            _ = try environment.exchangeRateRepository.upsertRate(currencyCode: code, decimalRate: decimal)
            statusBanner = "已更新 \(code) 离线汇率为 \(rateInputText)"
            loadRates()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func resetRate(_ code: String) {
        do {
            try environment.exchangeRateRepository.resetRate(currencyCode: code)
            statusBanner = "已恢复 \(code) 默认参考汇率"
            loadRates()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
