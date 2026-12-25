import Foundation
import GRDB

public enum SQLSandboxError: Error, LocalizedError, Sendable, Equatable {
    case emptyQuery
    case unsafeStatement(String)
    case executionFailed(String)
    case byokNotConfigured

    public var errorDescription: String? {
        switch self {
        case .emptyQuery:
            "查询语句为空。"
        case .unsafeStatement(let reason):
            "安全沙盒已拦截非只读查询：\(reason)"
        case .executionFailed(let detail):
            "查询执行失败：\(detail)"
        case .byokNotConfigured:
            "自由自然语言生成 SQL 需要先在「设置 → AI 智能解析（BYOK）」开启并配置模型；你也可以直接使用上方 100% 离线的内置分析模板。"
        }
    }
}

public enum AnalyticsChartType: String, Codable, Sendable, Equatable {
    case bar
    case line
    case table
}

public struct AnalyticsChartPoint: Sendable, Equatable, Identifiable {
    public var id: String { "\(index)-\(label)" }
    public let index: Int
    public let label: String
    public let value: Double

    public init(index: Int, label: String, value: Double) {
        self.index = index
        self.label = label
        self.value = value
    }
}

public struct SQLAnalyticsResult: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let question: String
    public let explanation: String
    public let sql: String
    public let columns: [String]
    public let rows: [[String]]
    public let chartType: AnalyticsChartType
    public let chartPoints: [AnalyticsChartPoint]
    public let usedBYOK: Bool

    public init(
        id: UUID = UUID(),
        question: String,
        explanation: String,
        sql: String,
        columns: [String],
        rows: [[String]],
        chartType: AnalyticsChartType,
        chartPoints: [AnalyticsChartPoint],
        usedBYOK: Bool
    ) {
        self.id = id
        self.question = question
        self.explanation = explanation
        self.sql = sql
        self.columns = columns
        self.rows = rows
        self.chartType = chartType
        self.chartPoints = chartPoints
        self.usedBYOK = usedBYOK
    }
}

public enum PresetAnalyticsQuery: String, CaseIterable, Sendable, Identifiable {
    case monthlyExpenseTrend
    case topMerchants
    case categoryRanking
    case lateNightSpending
    case weekendVsWeekday
    case largeExpenses

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .monthlyExpenseTrend: "近 6 月支出趋势"
        case .topMerchants: "最烧钱商户 Top 10"
        case .categoryRanking: "全部分类支出排行"
        case .lateNightSpending: "22 点后熬夜消费"
        case .weekendVsWeekday: "周末 vs 工作日对比"
        case .largeExpenses: "大额单笔支出（≥500）"
        }
    }
}

/// Strictly read-only SQL analytics sandbox with local NL presets + opt-in BYOK Text-to-SQL.
public struct SafeSQLAnalyticsEngine: Sendable {
    private static let forbiddenKeywords: Set<String> = [
        "INSERT", "UPDATE", "DELETE", "DROP", "ALTER", "CREATE", "REPLACE",
        "PRAGMA", "ATTACH", "DETACH", "VACUUM", "REINDEX", "BEGIN", "COMMIT",
        "ROLLBACK", "SAVEPOINT", "RELEASE", "TRIGGER", "LOAD_EXTENSION"
    ]

    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    /// Validates that `rawSQL` is a single read-only SELECT / WITH-SELECT query.
    public static func validateReadOnlySQL(_ rawSQL: String) throws -> String {
        var sql = rawSQL.trimmingCharacters(in: .whitespacesAndNewlines)
        while sql.hasSuffix(";") {
            sql.removeLast()
            sql = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !sql.isEmpty else {
            throw SQLSandboxError.emptyQuery
        }
        if sql.contains(";") {
            throw SQLSandboxError.unsafeStatement("禁止多语句拼接（检测到分号）")
        }
        if sql.contains("--") || sql.contains("/*") || sql.contains("*/") {
            throw SQLSandboxError.unsafeStatement("禁止包含 SQL 注释")
        }

        // Tokenize outside single-quoted string literals to inspect keywords accurately.
        let outsideLiterals = stripSingleQuotedLiterals(sql)
        let tokens = outsideLiterals
            .uppercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted)
            .filter { !$0.isEmpty }

        guard let first = tokens.first, first == "SELECT" || first == "WITH" else {
            throw SQLSandboxError.unsafeStatement("仅允许 SELECT 或 WITH 只读查询")
        }
        for tok in tokens {
            if forbiddenKeywords.contains(tok) {
                throw SQLSandboxError.unsafeStatement("包含禁止关键词 \(tok)")
            }
        }
        return sql
    }

    public func executeValidatedReadOnlySQL(
        _ rawSQL: String,
        arguments: StatementArguments = StatementArguments(),
        question: String,
        explanation: String,
        preferredChartType: AnalyticsChartType = .bar,
        usedBYOK: Bool = false
    ) throws -> SQLAnalyticsResult {
        let safeSQL = try Self.validateReadOnlySQL(rawSQL)
        let boundedSQL = "SELECT * FROM (\(safeSQL)) LIMIT 200"

        do {
            let (columns, rows, chartPoints) = try database.reader.read { db -> ([String], [[String]], [AnalyticsChartPoint]) in
                let rawRows = try Row.fetchAll(db, sql: boundedSQL, arguments: arguments)
                guard let firstRow = rawRows.first else {
                    return ([], [], [])
                }
                let cols = Array(firstRow.columnNames)
                var stringRows: [[String]] = []
                stringRows.reserveCapacity(rawRows.count)
                var points: [AnalyticsChartPoint] = []

                for (rowIdx, row) in rawRows.enumerated() {
                    var values: [String] = []
                    values.reserveCapacity(cols.count)
                    for col in cols {
                        let dbVal: DatabaseValue = row[col]
                        values.append(Self.formatDatabaseValue(dbVal))
                    }
                    stringRows.append(values)

                    // Extract chart point if >= 2 columns and second column is numeric.
                    if cols.count >= 2 {
                        let label = values[0]
                        if let numericVal = Self.extractNumeric(row[cols[1]]) {
                            points.append(AnalyticsChartPoint(index: rowIdx, label: label, value: numericVal))
                        }
                    }
                }
                return (cols, stringRows, points)
            }

            let resolvedChart: AnalyticsChartType = chartPoints.count >= 2 ? preferredChartType : .table
            return SQLAnalyticsResult(
                question: question,
                explanation: explanation,
                sql: safeSQL,
                columns: columns,
                rows: rows,
                chartType: resolvedChart,
                chartPoints: chartPoints,
                usedBYOK: usedBYOK
            )
        } catch let sandboxErr as SQLSandboxError {
            throw sandboxErr
        } catch {
            throw SQLSandboxError.executionFailed(error.localizedDescription)
        }
    }

    public func runPreset(_ preset: PresetAnalyticsQuery, ledgerID: UUID) throws -> SQLAnalyticsResult {
        let lid = ledgerID.uuidString
        switch preset {
        case .monthlyExpenseTrend:
            let sql = """
            SELECT strftime('%Y-%m', occurred_at / 1000, 'unixepoch', 'localtime') AS 月份,
                   ROUND(SUM(amount_minor) / 100.0, 2) AS 支出元,
                   COUNT(*) AS 笔数
            FROM transactions
            WHERE ledger_id = ? AND kind = 'expense' AND deleted_at IS NULL
            GROUP BY 月份
            ORDER BY 月份 DESC
            LIMIT 6
            """
            let res = try executeValidatedReadOnlySQL(
                sql,
                arguments: [lid],
                question: preset.title,
                explanation: "按自然月汇总当前账本的支出金额（元）与笔数。",
                preferredChartType: .line
            )
            // Reverse chronological order so line chart moves left-to-right in time.
            let revRows = Array(res.rows.reversed())
            let revPoints = res.chartPoints.reversed().enumerated().map { idx, pt in
                AnalyticsChartPoint(index: idx, label: pt.label, value: pt.value)
            }
            return SQLAnalyticsResult(
                question: res.question,
                explanation: res.explanation,
                sql: res.sql,
                columns: res.columns,
                rows: revRows,
                chartType: revPoints.count >= 2 ? .line : .table,
                chartPoints: revPoints,
                usedBYOK: false
            )

        case .topMerchants:
            let sql = """
            SELECT COALESCE(NULLIF(TRIM(merchant), ''), '未填商户') AS 商户,
                   ROUND(SUM(amount_minor) / 100.0, 2) AS 累计支出元,
                   COUNT(*) AS 消费次数
            FROM transactions
            WHERE ledger_id = ? AND kind = 'expense' AND deleted_at IS NULL
            GROUP BY 商户
            ORDER BY SUM(amount_minor) DESC
            LIMIT 10
            """
            return try executeValidatedReadOnlySQL(
                sql,
                arguments: [lid],
                question: preset.title,
                explanation: "统计你花钱最多的前 10 个商户与消费频次。",
                preferredChartType: .bar
            )

        case .categoryRanking:
            let sql = """
            SELECT COALESCE(c.name, '未分类') AS 分类,
                   ROUND(SUM(t.amount_minor) / 100.0, 2) AS 累计支出元,
                   COUNT(*) AS 笔数
            FROM transactions t
            LEFT JOIN categories c ON t.category_id = c.id
            WHERE t.ledger_id = ? AND t.kind = 'expense' AND t.deleted_at IS NULL
            GROUP BY 分类
            ORDER BY SUM(t.amount_minor) DESC
            LIMIT 12
            """
            return try executeValidatedReadOnlySQL(
                sql,
                arguments: [lid],
                question: preset.title,
                explanation: "按消费分类统计累计支出金额排行。",
                preferredChartType: .bar
            )

        case .lateNightSpending:
            let sql = """
            SELECT COALESCE(NULLIF(TRIM(merchant), ''), '未填商户') AS 商户,
                   ROUND(SUM(amount_minor) / 100.0, 2) AS 熬夜支出元,
                   COUNT(*) AS 次数
            FROM transactions
            WHERE ledger_id = ? AND kind = 'expense' AND deleted_at IS NULL
              AND (CAST(strftime('%H', occurred_at / 1000, 'unixepoch', 'localtime') AS INTEGER) >= 22
                   OR CAST(strftime('%H', occurred_at / 1000, 'unixepoch', 'localtime') AS INTEGER) < 4)
            GROUP BY 商户
            ORDER BY SUM(amount_minor) DESC
            LIMIT 10
            """
            return try executeValidatedReadOnlySQL(
                sql,
                arguments: [lid],
                question: preset.title,
                explanation: "筛选 22:00 ~ 次日 04:00 的深夜消费记录，定位熬夜破财点。",
                preferredChartType: .bar
            )

        case .weekendVsWeekday:
            let sql = """
            SELECT CASE WHEN strftime('%w', occurred_at / 1000, 'unixepoch', 'localtime') IN ('0', '6')
                        THEN '周末' ELSE '工作日' END AS 时段,
                   ROUND(SUM(amount_minor) / 100.0, 2) AS 累计支出元,
                   COUNT(*) AS 笔数
            FROM transactions
            WHERE ledger_id = ? AND kind = 'expense' AND deleted_at IS NULL
            GROUP BY 时段
            ORDER BY SUM(amount_minor) DESC
            """
            return try executeValidatedReadOnlySQL(
                sql,
                arguments: [lid],
                question: preset.title,
                explanation: "对比工作日与周末的总支出和交易频次差异。",
                preferredChartType: .bar
            )

        case .largeExpenses:
            let sql = """
            SELECT strftime('%Y-%m-%d', occurred_at / 1000, 'unixepoch', 'localtime') AS 日期,
                   ROUND(amount_minor / 100.0, 2) AS 金额元,
                   COALESCE(NULLIF(TRIM(merchant), ''), note, '大额支出') AS 摘要
            FROM transactions
            WHERE ledger_id = ? AND kind = 'expense' AND deleted_at IS NULL
              AND amount_minor >= 50000
            ORDER BY amount_minor DESC
            LIMIT 20
            """
            return try executeValidatedReadOnlySQL(
                sql,
                arguments: [lid],
                question: preset.title,
                explanation: "列出单笔 ≥ ¥500 的所有大额支出，按金额从高到低排序。",
                preferredChartType: .bar
            )
        }
    }

    /// Natural-language analyst: checks offline keyword match first, otherwise upgrades to opt-in BYOK Text-to-SQL.
    public func askNaturalLanguage(
        question: String,
        ledgerID: UUID,
        byokConfig: BYOKConfiguration,
        secretStore: any SecretStore,
        httpTransport: any HTTPTransport
    ) async throws -> SQLAnalyticsResult {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw SQLSandboxError.emptyQuery }

        // If BYOK is disabled, try smart local keyword routing before returning clear guidance.
        if !byokConfig.isEnabled {
            if let preset = Self.matchOfflinePreset(for: q) {
                return try runPreset(preset, ledgerID: ledgerID)
            }
            throw SQLSandboxError.byokNotConfigured
        }

        guard let endpointURL = BYOKLLMParser.buildCompletionsURL(from: byokConfig.baseURL),
              BYOKLLMParser.isAllowedEndpointURL(endpointURL) else {
            throw SQLSandboxError.byokNotConfigured
        }
        let apiKey = ((try? secretStore.loadAPIKey()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isLocal = endpointURL.scheme?.lowercased() == "http"
        if apiKey.isEmpty && !isLocal {
            throw SQLSandboxError.byokNotConfigured
        }

        let schemaPrompt = """
        你是本地 SQLite 财务数据分析师。仅输出一个合法 JSON 对象，不要包含额外文字或 Markdown：
        {"sql": "单条只读 SELECT 语句", "chart_type": "bar|line|table", "explanation": "一句话中文解读"}
        规则：
        1. 只能写单条 SELECT 或 WITH ... SELECT，禁止任何写操作与分号。
        2. 必须限定当前账本 ledger_id = '\(ledgerID.uuidString)' 且 transactions.deleted_at IS NULL。
        3. 金额列 amount_minor 单位是分，展示请用 ROUND(SUM(amount_minor)/100.0, 2)。
        4. 若适合画图，请让第 1 列为中文维度标签、第 2 列为数值。
        可用表：
        - transactions(id, ledger_id, kind['expense'|'income'|'transfer'|'refund'], amount_minor, occurred_at[毫秒时间戳], account_id, category_id, merchant, note, spend_intent, deleted_at)
        - categories(id, ledger_id, name, direction['expense'|'income'])
        - accounts(id, ledger_id, name, type)
        - investment_holdings(id, ledger_id, symbol, name, asset_class, units_micros, avg_cost_micros, latest_price_micros)
        - loan_mortgages(id, ledger_id, title, loan_type, remaining_principal_minor, annual_rate_bps, total_months, paid_months)
        - work_logs(id, ledger_id, work_date, regular_minutes, overtime_minutes, computed_earned_minor, deleted_at)
        """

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
        struct SQLPlan: Decodable {
            let sql: String
            let chart_type: String?
            let explanation: String?
        }

        let payload = Req(
            model: byokConfig.model.trimmingCharacters(in: .whitespacesAndNewlines),
            temperature: 0,
            messages: [
                .init(role: "system", content: schemaPrompt),
                .init(role: "user", content: q)
            ]
        )
        var req = URLRequest(url: endpointURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await httpTransport.send(req)
        guard (200...299).contains(response.statusCode) else {
            throw SQLSandboxError.executionFailed("AI 接口返回 HTTP \(response.statusCode)")
        }
        let chat = try JSONDecoder().decode(Resp.self, from: data)
        guard let rawContent = chat.choices.first?.message.content else {
            throw SQLSandboxError.executionFailed("AI 未返回分析结果")
        }
        let cleaned = Self.stripCodeFence(rawContent)
        guard let planData = cleaned.data(using: .utf8),
              let plan = try? JSONDecoder().decode(SQLPlan.self, from: planData) else {
            throw SQLSandboxError.executionFailed("无法解析 AI 返回的 SQL 计划")
        }
        let chartType = AnalyticsChartType(rawValue: plan.chart_type ?? "bar") ?? .bar
        return try executeValidatedReadOnlySQL(
            plan.sql,
            question: q,
            explanation: plan.explanation ?? "AI 实时生成的只读 SQL 分析结果。",
            preferredChartType: chartType,
            usedBYOK: true
        )
    }

    private static func matchOfflinePreset(for question: String) -> PresetAnalyticsQuery? {
        if question.contains("熬夜") || question.contains("深夜") || question.contains("夜宵") || question.contains("10点") || question.contains("22点") {
            return .lateNightSpending
        }
        if question.contains("商户") || question.contains("店铺") || question.contains("哪家") {
            return .topMerchants
        }
        if question.contains("周末") || question.contains("工作日") {
            return .weekendVsWeekday
        }
        if question.contains("大额") || question.contains("最贵") || question.contains("单笔") {
            return .largeExpenses
        }
        if question.contains("分类") || question.contains("类别") {
            return .categoryRanking
        }
        if question.contains("趋势") || question.contains("每月") || question.contains("半年") {
            return .monthlyExpenseTrend
        }
        return nil
    }

    private static func stripCodeFence(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let nl = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: nl)...])
            }
            if let end = text.range(of: "```", options: .backwards) {
                text = String(text[..<end.lowerBound])
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripSingleQuotedLiterals(_ sql: String) -> String {
        var out = ""
        var inString = false
        var prevWasQuote = false
        for ch in sql {
            if ch == "'" {
                if inString {
                    inString = false
                    prevWasQuote = true
                } else {
                    if prevWasQuote {
                        inString = true
                    } else {
                        inString = true
                    }
                    prevWasQuote = false
                }
                out.append(" ")
            } else {
                prevWasQuote = false
                if !inString {
                    out.append(ch)
                }
            }
        }
        return out
    }

    private static func formatDatabaseValue(_ val: DatabaseValue) -> String {
        switch val.storage {
        case .null: return "-"
        case .int64(let i): return String(i)
        case .double(let d):
            if d.rounded() == d { return String(Int64(d)) }
            return String(format: "%.2f", d)
        case .string(let s): return s
        case .blob(let b): return "<\(b.count) bytes>"
        }
    }

    private static func extractNumeric(_ val: DatabaseValue) -> Double? {
        switch val.storage {
        case .int64(let i): return Double(i)
        case .double(let d): return d
        case .string(let s): return Double(s)
        default: return nil
        }
    }
}
