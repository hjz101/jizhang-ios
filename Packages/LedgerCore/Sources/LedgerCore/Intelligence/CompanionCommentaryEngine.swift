import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Offline-first personal finance companion commentary engine with optional Tier 2 on-device AI / BYOK upgrade.
public struct CompanionCommentaryEngine: Sendable {
    private let calendar: Calendar

    public init(
        calendar: Calendar = {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .current
            return cal
        }()
    ) {
        self.calendar = calendar
    }

    public func commentOnExpense(
        persona: CompanionPersona,
        amountMinor: Int64,
        currencyCode: String = "CNY",
        merchant: String?,
        spendIntent: SpendIntent?,
        occurredAtMs: Int64,
        lifeMinutes: Int64?,
        dailyStandardMinutes: Int = 480,
        todayRemainingMinor: Int64?,
        useOnDeviceAI: Bool = false,
        byokConfiguration: BYOKConfiguration = .defaultValue,
        secretStore: (any SecretStore)? = nil,
        httpTransport: (any HTTPTransport)? = nil
    ) async -> CompanionCommentary {
        let offline = offlineExpenseComment(
            persona: persona,
            amountMinor: amountMinor,
            currencyCode: currencyCode,
            merchant: merchant,
            spendIntent: spendIntent,
            occurredAtMs: occurredAtMs,
            lifeMinutes: lifeMinutes,
            dailyStandardMinutes: dailyStandardMinutes,
            todayRemainingMinor: todayRemainingMinor
        )

        if let aiText = await tryOptionalAIComment(
            persona: persona,
            facts: buildExpensePromptFacts(
                amountMinor: amountMinor,
                currencyCode: currencyCode,
                merchant: merchant,
                spendIntent: spendIntent,
                occurredAtMs: occurredAtMs,
                lifeMinutes: lifeMinutes,
                dailyStandardMinutes: dailyStandardMinutes,
                todayRemainingMinor: todayRemainingMinor
            ),
            useOnDeviceAI: useOnDeviceAI,
            byokConfiguration: byokConfiguration,
            secretStore: secretStore,
            httpTransport: httpTransport
        ) {
            return CompanionCommentary(
                persona: persona,
                headline: offline.headline,
                message: aiText.text,
                tier: aiText.tier
            )
        }
        return offline
    }

    public func commentOnWorkLog(
        persona: CompanionPersona,
        regularMinutes: Int,
        overtimeMinutes: Int,
        isRestDay: Bool,
        actualHourlyRateMinor: Int64?,
        currencyCode: String = "CNY",
        isBreakevenReached: Bool
    ) -> CompanionCommentary {
        if isRestDay {
            switch persona {
            case .sharpTongue:
                return CompanionCommentary(persona: persona, headline: "回血日", message: "今天不给老板打工，记得也别报复性消费把休息日花成负收益。")
            case .warmCoach:
                return CompanionCommentary(persona: persona, headline: "好好休息", message: "休息也是长期续航的一部分，今天已经自动取消晚间打卡提醒啦。")
            case .rationalCFO:
                return CompanionCommentary(persona: persona, headline: "休整记录", message: "今日已记为休息日，未计入工时分母，本月实际时薪保持稳定。")
            }
        }

        let totalText = LifeHoursFormatter.format(minutes: Int64(regularMinutes + overtimeMinutes))
        let rateNote = actualHourlyRateMinor.map { "当前时薪约 \(Money.format($0, currencyCode: currencyCode))/h" } ?? ""

        if overtimeMinutes >= 120 {
            let otText = LifeHoursFormatter.format(minutes: Int64(overtimeMinutes))
            switch persona {
            case .sharpTongue:
                return CompanionCommentary(persona: persona, headline: "重度加班警报", message: "今天干了 \(totalText)（加班 \(otText)）。\(rateNote.isEmpty ? "" : "\(rateNote)，")命换的钱更别拿去深夜冲动消费。")
            case .warmCoach:
                return CompanionCommentary(persona: persona, headline: "辛苦了，打工人", message: "今天坚持了 \(totalText)（含加班 \(otText)），快去吃顿热饭早点休息！\(rateNote)")
            case .rationalCFO:
                return CompanionCommentary(persona: persona, headline: "工时投入更新", message: "单日累计 \(totalText)（加班 \(otText)）。\(rateNote.isEmpty ? "" : "\(rateNote)；")\(isBreakevenReached ? "本月支出已回本，新增产出计入净储蓄。" : "持续推进本月收支回本进度。")")
            }
        }

        switch persona {
        case .sharpTongue:
            return CompanionCommentary(persona: persona, headline: "今日已入账工时", message: "稳稳拿下 \(totalText)。\(isBreakevenReached ? "本月已经回本，接下来每一小时都是纯利润。" : "还没到本月回本日，今天花钱先过过脑子。")")
        case .warmCoach:
            return CompanionCommentary(persona: persona, headline: "打卡完成", message: "今天专注工作 \(totalText)，又离财务安心近了一步！\(rateNote)")
        case .rationalCFO:
            return CompanionCommentary(persona: persona, headline: "工时已记录", message: "已登记 \(totalText)。\(rateNote.isEmpty ? "" : "\(rateNote)。")\(isBreakevenReached ? "月度盈亏平衡已达成。" : "尚未覆盖月度固定及已发支出。")")
        }
    }

    public func commentOnDashboard(
        persona: CompanionPersona,
        dashboard: CockpitDashboardSummary,
        reflectionSummary: SpendReflectionSummary,
        useOnDeviceAI: Bool = false,
        byokConfiguration: BYOKConfiguration = .defaultValue,
        secretStore: (any SecretStore)? = nil,
        httpTransport: (any HTTPTransport)? = nil
    ) async -> CompanionCommentary {
        let offline = offlineDashboardComment(
            persona: persona,
            dashboard: dashboard,
            reflectionSummary: reflectionSummary
        )

        if let aiText = await tryOptionalAIComment(
            persona: persona,
            facts: buildDashboardPromptFacts(dashboard: dashboard, reflectionSummary: reflectionSummary),
            useOnDeviceAI: useOnDeviceAI,
            byokConfiguration: byokConfiguration,
            secretStore: secretStore,
            httpTransport: httpTransport
        ) {
            return CompanionCommentary(
                persona: persona,
                headline: offline.headline,
                message: aiText.text,
                tier: aiText.tier
            )
        }
        return offline
    }

    // MARK: - Deterministic Offline Persona Engine

    private func offlineExpenseComment(
        persona: CompanionPersona,
        amountMinor: Int64,
        currencyCode: String,
        merchant: String?,
        spendIntent: SpendIntent?,
        occurredAtMs: Int64,
        lifeMinutes: Int64?,
        dailyStandardMinutes: Int,
        todayRemainingMinor: Int64?
    ) -> CompanionCommentary {
        let amountText = Money.format(amountMinor, currencyCode: currencyCode)
        let lifeText = lifeMinutes.map { LifeHoursFormatter.format(minutes: $0, dailyStandardMinutes: dailyStandardMinutes) }
        let hour = calendar.component(.hour, from: Date(timeIntervalSince1970: TimeInterval(occurredAtMs) / 1000))
        let isLateNight = hour >= 22 || hour < 4
        let isHeavyLifeCost = (lifeMinutes ?? 0) >= Int64(dailyStandardMinutes)
        let label = merchant?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? merchant! : "这笔消费"

        if spendIntent == .impulse || (isLateNight && amountMinor >= 10_000) {
            switch persona {
            case .sharpTongue:
                let costPart = lifeText.map { "相当于白干 \($0)" } ?? "花了 \(amountText)"
                return CompanionCommentary(
                    persona: persona,
                    headline: isLateNight ? "深夜剁手现场" : "冲动消费已立档",
                    message: "\(label) \(costPart)，7 天后我会准时来问你后不后悔。"
                )
            case .warmCoach:
                let costPart = lifeText.map { "（约 \($0)）" } ?? ""
                return CompanionCommentary(
                    persona: persona,
                    headline: "已记下这笔心动",
                    message: "花了 \(amountText)\(costPart)，开心就好！7 天后我们一起复盘值不值，慢慢找到最适合自己的节奏。"
                )
            case .rationalCFO:
                let remainPart = todayRemainingMinor.map { "今日剩余安全额度 \(Money.format($0, currencyCode: currencyCode))" } ?? ""
                return CompanionCommentary(
                    persona: persona,
                    headline: "已纳入 7 日回访",
                    message: "\(label) 支出 \(amountText)\(lifeText.map { "（\($0)）" } ?? "")，已安排 7 天后价值评估。\(remainPart)"
                )
            }
        }

        if isHeavyLifeCost, let lifeText {
            switch persona {
            case .sharpTongue:
                return CompanionCommentary(persona: persona, headline: "大额工时警告", message: "\(amountText) = \(lifeText)，够你辛苦干好一阵了，希望它真能物超所值。")
            case .warmCoach:
                return CompanionCommentary(persona: persona, headline: "一笔不小的投入", message: "这笔 \(amountText) 约等于 \(lifeText)，大额支出已自动加入 7 天后复盘清单。")
            case .rationalCFO:
                return CompanionCommentary(persona: persona, headline: "大额现金流出", message: "单笔 \(amountText) 折合 \(lifeText)，建议关注后续几日 Safe-to-Spend 额度变化。")
            }
        }

        switch persona {
        case .sharpTongue:
            if let remaining = todayRemainingMinor, remaining < 0 {
                return CompanionCommentary(persona: persona, headline: "今日额度告急", message: "记完 \(amountText)，今天已经超支 \(Money.format(-remaining, currencyCode: currencyCode))，剩下的日子省点花吧。")
            }
            return CompanionCommentary(persona: persona, headline: "已记账", message: "\(label) \(amountText)\(lifeText.map { "（\($0)）" } ?? "")，账目清清楚楚才不至于月底懵圈。")
        case .warmCoach:
            return CompanionCommentary(persona: persona, headline: "记账习惯 +1", message: "已记下 \(amountText)\(lifeText.map { "（约 \($0)）" } ?? "")，坚持记录就是在认真照顾自己的生活。")
        case .rationalCFO:
            let remText = todayRemainingMinor.map { "，今日剩余安心可花 \(Money.format($0, currencyCode: currencyCode))" } ?? ""
            return CompanionCommentary(persona: persona, headline: "现金流已更新", message: "已入账 \(amountText)\(lifeText.map { "（\($0)）" } ?? "")\(remText)。")
        }
    }

    private func offlineDashboardComment(
        persona: CompanionPersona,
        dashboard: CockpitDashboardSummary,
        reflectionSummary: SpendReflectionSummary
    ) -> CompanionCommentary {
        let safe = dashboard.safeToSpend
        let currency = safe.currencyCode

        if reflectionSummary.pendingDueCount > 0 {
            switch persona {
            case .sharpTongue:
                return CompanionCommentary(
                    persona: persona,
                    headline: "7 天回访点名",
                    message: "有 \(reflectionSummary.pendingDueCount) 笔上周期的消费到期回访了，来诚实交代到底值不值。"
                )
            case .warmCoach:
                return CompanionCommentary(
                    persona: persona,
                    headline: "消费复盘时间",
                    message: "有 \(reflectionSummary.pendingDueCount) 笔 7 天前的支出等你打分，帮自己越花越明白。"
                )
            case .rationalCFO:
                return CompanionCommentary(
                    persona: persona,
                    headline: "待完成价值评估",
                    message: "当前有 \(reflectionSummary.pendingDueCount) 笔到期消费回访，完成评估可校准冲动消费后悔率。"
                )
            }
        }

        switch safe.status {
        case .overspent:
            let overText = Money.format(abs(safe.todayRemainingMinor), currencyCode: currency)
            switch persona {
            case .sharpTongue:
                return CompanionCommentary(persona: persona, headline: "今天已经超额", message: "今日安心可花超了 \(overText)，现在关掉购物 App 就是今晚最赚钱的操作。")
            case .warmCoach:
                return CompanionCommentary(persona: persona, headline: "今天稍微收一收", message: "今日额度超出 \(overText)，没关系，明天少点一杯外送就能稳稳拉回来。")
            case .rationalCFO:
                return CompanionCommentary(persona: persona, headline: "日度预算超支", message: "今日净支出超出安全额度 \(overText)，系统已按剩余 \(safe.daysRemainingIncludingToday) 天重新摊薄后续可花上限。")
            }
        case .tight:
            let remText = Money.format(safe.todayRemainingMinor, currencyCode: currency)
            switch persona {
            case .sharpTongue:
                return CompanionCommentary(persona: persona, headline: "额度偏紧", message: "今天只剩 \(remText) 可安心花，非刚需建议直接放购物车冷静 24 小时。")
            case .warmCoach:
                return CompanionCommentary(persona: persona, headline: "精打细算的一天", message: "今天还有 \(remText) 安心额度，把钱留给真正让你开心的小事吧。")
            case .rationalCFO:
                return CompanionCommentary(persona: persona, headline: "余量偏低", message: "今日可用余额 \(remText) 低于月均日预算一半，建议优先保障刚需支出。")
            }
        case .comfortable:
            let remText = Money.format(safe.todayRemainingMinor, currencyCode: currency)
            let breakevenHint: String
            if safe.isBreakevenReached, let savedMins = safe.savedLifeMinutesThisMonth, savedMins > 0 {
                breakevenHint = "本月已回本，预计为自己攒下 \(LifeHoursFormatter.format(minutes: savedMins))。"
            } else if let day = safe.estimatedBreakevenDay {
                breakevenHint = "预计本月 \(day) 号即可覆盖全部开销。"
            } else {
                breakevenHint = "现金流节奏稳健。"
            }
            switch persona {
            case .sharpTongue:
                return CompanionCommentary(persona: persona, headline: "节奏很稳", message: "今天还能安心花 \(remText)，\(breakevenHint)别因为手头宽裕就乱买。")
            case .warmCoach:
                return CompanionCommentary(persona: persona, headline: "掌控感满分", message: "今天有 \(remText) 安心可花，\(breakevenHint)继续保持这份松弛感！")
            case .rationalCFO:
                return CompanionCommentary(persona: persona, headline: "财务状态健康", message: "今日安全额度 \(remText)（已预留待扣固定账单与储蓄目标）。\(breakevenHint)")
            }
        case .unconfigured:
            switch persona {
            case .sharpTongue:
                return CompanionCommentary(persona: persona, headline: "还没设收入底盘", message: "连月薪或月预算都没设，我怎么帮你算今天能花多少？去设一个吧。")
            case .warmCoach:
                return CompanionCommentary(persona: persona, headline: "开启清醒消费视角", message: "在「工时与计薪」设好月薪/时薪，或配一个「月度预算」，即可解锁今日可花与生命工时视角。")
            case .rationalCFO:
                return CompanionCommentary(persona: persona, headline: "缺少基准参数", message: "请配置工时薪资项目或月度预算以启用 Safe-to-Spend 与回本日测算。")
            }
        }
    }

    // MARK: - Optional Tier 2 AI Enhancement (Strictly Opt-In)

    private func buildExpensePromptFacts(
        amountMinor: Int64,
        currencyCode: String,
        merchant: String?,
        spendIntent: SpendIntent?,
        occurredAtMs: Int64,
        lifeMinutes: Int64?,
        dailyStandardMinutes: Int,
        todayRemainingMinor: Int64?
    ) -> String {
        let hour = calendar.component(.hour, from: Date(timeIntervalSince1970: TimeInterval(occurredAtMs) / 1000))
        var parts = ["金额: \(Money.format(amountMinor, currencyCode: currencyCode))", "时间: \(hour)点"]
        if let merchant, !merchant.isEmpty { parts.append("商户: \(merchant)") }
        if let spendIntent { parts.append("意图: \(spendIntent.displayName)") }
        if let lifeMinutes { parts.append("折合工时: \(LifeHoursFormatter.format(minutes: lifeMinutes, dailyStandardMinutes: dailyStandardMinutes))") }
        if let todayRemainingMinor { parts.append("今日剩余可花: \(Money.format(todayRemainingMinor, currencyCode: currencyCode))") }
        return parts.joined(separator: "；")
    }

    private func buildDashboardPromptFacts(
        dashboard: CockpitDashboardSummary,
        reflectionSummary: SpendReflectionSummary
    ) -> String {
        let s = dashboard.safeToSpend
        var parts = [
            "今日安心可花剩余: \(Money.format(s.todayRemainingMinor, currencyCode: s.currencyCode))",
            "本月已花: \(Money.format(s.spentNetMinor, currencyCode: s.currencyCode))",
            "待扣固定账单: \(Money.format(s.upcomingFixedBillsMinor, currencyCode: s.currencyCode))",
            "状态: \(s.status.rawValue)"
        ]
        if let rate = dashboard.lifeRate {
            parts.append("时薪: \(Money.format(rate.hourlyRateMinor, currencyCode: rate.currencyCode))/h")
        }
        if reflectionSummary.regretCount > 0 {
            parts.append("本月后悔笔数: \(reflectionSummary.regretCount)")
        }
        return parts.joined(separator: "；")
    }

    private func tryOptionalAIComment(
        persona: CompanionPersona,
        facts: String,
        useOnDeviceAI: Bool,
        byokConfiguration: BYOKConfiguration,
        secretStore: (any SecretStore)?,
        httpTransport: (any HTTPTransport)?
    ) async -> (text: String, tier: ParsingTier)? {
        let systemPrompt = """
        你是一个中文个人记账 App 的消费搭子，人设是「\(persona.displayName)」（\(persona.subtitle)）。
        根据用户给定的统计事实，写一句 30~55 字以内的自然中文点评，不要编造数字，不要输出 Markdown 或引号。
        """

        #if canImport(FoundationModels)
        if useOnDeviceAI, #available(iOS 26.0, macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability {
                do {
                    let session = LanguageModelSession(instructions: systemPrompt)
                    let response = try await session.respond(to: facts)
                    let trimmed = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty, trimmed.count <= 140 {
                        return (trimmed, .tier2OnDevice)
                    }
                } catch {
                    // Fall through to BYOK or offline deterministic commentary.
                }
            }
        }
        #endif

        guard byokConfiguration.isEnabled,
              let secretStore,
              let httpTransport,
              let endpointURL = BYOKLLMParser.buildCompletionsURL(from: byokConfiguration.baseURL),
              BYOKLLMParser.isAllowedEndpointURL(endpointURL) else {
            return nil
        }

        let apiKey = (try? secretStore.loadAPIKey())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let model = byokConfiguration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return nil }

        struct Req: Encodable {
            struct Msg: Encodable { let role: String; let content: String }
            let model: String
            let temperature: Double
            let messages: [Msg]
        }
        struct Resp: Decodable {
            struct Choice: Decodable {
                struct Msg: Decodable { let content: String? }
                let message: Msg
            }
            let choices: [Choice]
        }

        let reqBody = Req(
            model: model,
            temperature: 0.7,
            messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: facts)
            ]
        )
        guard let bodyData = try? JSONEncoder().encode(reqBody) else { return nil }
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = bodyData

        guard let (data, response) = try? await httpTransport.send(request),
              (200...299).contains(response.statusCode),
              let decoded = try? JSONDecoder().decode(Resp.self, from: data),
              let raw = decoded.choices.first?.message.content?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.count <= 160 else {
            return nil
        }
        return (raw, .tier2BYOK)
    }
}
