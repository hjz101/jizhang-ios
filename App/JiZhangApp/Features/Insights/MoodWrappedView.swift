import LedgerCore
import SwiftUI

struct MoodWrappedView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    private enum Mode: String, CaseIterable, Identifiable {
        case moodDiary
        case wrapped

        var id: String { rawValue }
        var title: String {
            switch self {
            case .moodDiary: "情绪消费日记"
            case .wrapped: "年度账单 Wrapped"
            }
        }
    }

    @State private var mode: Mode = .moodDiary
    @State private var selectedYear: Int = Calendar(identifier: .gregorian).component(.year, from: Date())
    @State private var diaries: [SpendMoodDiary] = []
    @State private var correlation: MoodSpendCorrelation?
    @State private var wrapped: WrappedStoryReport?
    @State private var currencyCode = "CNY"

    @State private var todayMood: SpendMood = .calm
    @State private var todayHeadline = ""
    @State private var todayContent = ""
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    Picker("视图", selection: $mode) {
                        ForEach(Mode.allCases) { m in Text(m.title).tag(m) }
                    }
                    .pickerStyle(.segmented)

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

                    if mode == .moodDiary {
                        moodDiaryContent(accent: accent)
                    } else {
                        wrappedContent
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("情绪日记 & 年度故事")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(environment.activeLedgerID)-\(selectedYear)-\(environment.refreshToken)") {
            reload()
        }
    }

    // MARK: - Mood Diary

    @ViewBuilder
    private func moodDiaryContent(accent: Color) -> some View {
        if let corr = correlation {
            VStack(alignment: .leading, spacing: 10) {
                GlassSectionHeader(title: "情绪 × 消费相关性洞察")
                Text(corr.insightMessage)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("焦虑/疲惫日均花销 (\(corr.stressDaysCount)天)")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(environment.maskedMoney(corr.stressAvgSpendMinor, currencyCode: currencyCode))
                            .font(.headline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("开心/平静日均花销 (\(corr.positiveDaysCount)天)")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(environment.maskedMoney(corr.positiveAvgSpendMinor, currencyCode: currencyCode))
                            .font(.headline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.green)
                    }
                }
            }
            .cardContainerStyle(padding: 16, cornerRadius: 22)
        }

        // Today check-in composer
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "记录今日花钱心情（\(Self.todayDateString())）")
            HStack(spacing: 6) {
                ForEach(SpendMood.allCases, id: \.self) { m in
                    let selected = todayMood == m
                    Button {
                        todayMood = m
                    } label: {
                        VStack(spacing: 2) {
                            Text(m.emoji).font(.title3)
                            Text(m.displayName).font(.system(size: 10, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? accent.opacity(0.22) : Color.primary.opacity(0.05)))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selected ? accent : Color.clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
            }

            TextField("一句话总结今日（如：加班太累点了顿好的）", text: $todayHeadline)
                .font(.subheadline)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))

            TextField("补充细节或感悟（可选）", text: $todayContent)
                .font(.caption)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))

            Button {
                saveTodayDiary()
            } label: {
                Text("保存今日情绪日记")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(Capsule().fill(accent))
            }
            .buttonStyle(.plain)
            .disabled(todayHeadline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)

        if !diaries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                GlassSectionHeader(title: "历史情绪时间轴", trailing: "\(diaries.count) 篇")
                ForEach(diaries) { d in
                    HStack(alignment: .top, spacing: 10) {
                        Text(d.mood.emoji).font(.title2)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(d.headline).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(d.diaryDate).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                            if let content = d.content, !content.isEmpty {
                                Text(content).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .cardContainerStyle(padding: 14, cornerRadius: 18)
                }
            }
        }
    }

    // MARK: - Immersive Wrapped Story Cards

    @ViewBuilder
    private var wrappedContent: some View {
        if let w = wrapped {
            HStack {
                Text("\(w.year) 年度沉浸式消费故事（左右滑动翻页）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 12) {
                    Button { selectedYear -= 1 } label: { Image(systemName: "chevron.left.circle.fill") }
                    Text("\(selectedYear)年").font(.caption.weight(.bold).monospacedDigit())
                    Button { selectedYear += 1 } label: { Image(systemName: "chevron.right.circle.fill") }
                }
            }

            TabView {
                wrappedSlide(
                    colors: [Color(hex: 0x1D4ED8), Color(hex: 0x4F46E5), Color(hex: 0x0F172A)],
                    eyebrow: "\(w.year) · 年度总章",
                    headline: "这一年，你记下了 \(w.transactionCount) 笔生活痕迹",
                    bigNumber: environment.maskedMoney(w.totalExpenseMinor, currencyCode: currencyCode),
                    detail: "全年总收入 \(environment.maskedMoney(w.totalIncomeMinor, currencyCode: currencyCode)) · 年度净结余 \(environment.maskedMoney(w.netSavedMinor, currencyCode: currencyCode))"
                )

                wrappedSlide(
                    colors: [Color(hex: 0xBE185D), Color(hex: 0x7E22CE), Color(hex: 0x1E1B4B)],
                    eyebrow: "年度偏爱 · 最舍得花钱的地方",
                    headline: "「\(w.topCategoryName)」是你今年的主角",
                    bigNumber: environment.maskedMoney(w.topCategoryMinor, currencyCode: currencyCode),
                    detail: "最常光顾的商户是「\(w.topMerchantName)」，今年一共去了 \(w.topMerchantCount) 次。"
                )

                wrappedSlide(
                    colors: [Color(hex: 0x0F766E), Color(hex: 0x0369A1), Color(hex: 0x020617)],
                    eyebrow: "夜色与克制",
                    headline: "深夜买单 \(w.lateNightCount) 次 · 冷静期省下真金白银",
                    bigNumber: environment.maskedMoney(w.avoidedWishlistMinor, currencyCode: currencyCode),
                    detail: "这是你靠 72 小时冷静期亲手拦下来的非刚需开销，理性正在变成你的超能力。"
                )

                wrappedSlide(
                    colors: [Color(hex: 0xB45309), Color(hex: 0xDC2626), Color(hex: 0x1E1B4B)],
                    eyebrow: "你的 \(w.year) 年度消费人格",
                    headline: w.personaTitle,
                    bigNumber: "✨",
                    detail: w.personaSummary
                )
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .frame(height: 360)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
    }

    private func wrappedSlide(
        colors: [Color],
        eyebrow: String,
        headline: String,
        bigNumber: String,
        detail: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(eyebrow)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.8))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.18)))

            Text(headline)
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()

            Text(bigNumber)
                .font(.system(size: 38, weight: .black, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)

            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private func reload() {
        do {
            let ledgerID = environment.activeLedgerID
            if let ledger = try environment.ledgerRepository.listLedgers().first(where: { $0.id == ledgerID }) {
                currencyCode = ledger.currencyCode
            }
            diaries = try environment.lifeAdminRepository.listDiaries(ledgerID: ledgerID)
            correlation = try environment.lifeAdminRepository.moodSpendCorrelation(ledgerID: ledgerID)
            wrapped = try environment.lifeAdminRepository.generateWrappedReport(ledgerID: ledgerID, year: selectedYear)
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func saveTodayDiary() {
        do {
            _ = try environment.lifeAdminRepository.upsertMoodDiary(
                ledgerID: environment.activeLedgerID,
                diaryDate: Self.todayDateString(),
                mood: todayMood,
                headline: todayHeadline,
                content: todayContent.isEmpty ? nil : todayContent
            )
            todayHeadline = ""
            todayContent = ""
            statusMessage = "已保存今日情绪日记并更新消费关联分析！"
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func todayDateString() -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
}
