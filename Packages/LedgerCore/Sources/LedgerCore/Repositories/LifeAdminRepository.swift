import Foundation
import GRDB

public enum LifeAdminError: Error, LocalizedError, Sendable, Equatable {
    case invalidInput(String)
    case notFound

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let msg): msg
        case .notFound: "未找到对应记录。"
        }
    }
}

/// Unified strictly local-only repository for v5.0 Life Admin Suite:
/// Insurance Vault, Membership/Contract/Document Radar, Price Book Pantry, and Mood Diary + Wrapped Story.
public struct LifeAdminRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    // MARK: - 1. Insurance Vault

    @discardableResult
    public func addPolicy(
        ledgerID: UUID,
        policyName: String,
        insurer: String,
        insuredPerson: String,
        coverageType: InsuranceCoverageType,
        annualPremiumMinor: Int64,
        coverageAmountMinor: Int64,
        deductibleMinor: Int64 = 0,
        policyNumber: String? = nil,
        claimPhone: String? = nil,
        renewalDateMs: Int64,
        note: String? = nil
    ) throws -> InsurancePolicy {
        let cleanName = policyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanInsurer = insurer.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPerson = insuredPerson.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanInsurer.isEmpty else {
            throw LifeAdminError.invalidInput("保单名称和保险公司不能为空。")
        }
        let nowMs = currentTimestampMs()
        let policy = InsurancePolicy(
            ledgerID: ledgerID,
            policyName: cleanName,
            insurer: cleanInsurer,
            insuredPerson: cleanPerson.isEmpty ? "本人" : cleanPerson,
            coverageType: coverageType,
            annualPremiumMinor: annualPremiumMinor,
            coverageAmountMinor: coverageAmountMinor,
            deductibleMinor: deductibleMinor,
            policyNumber: policyNumber?.trimmingCharacters(in: .whitespacesAndNewlines),
            claimPhone: claimPhone?.trimmingCharacters(in: .whitespacesAndNewlines),
            renewalDateMs: renewalDateMs,
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: nowMs,
            updatedAt: nowMs
        )
        try database.writer.write { db in try policy.insert(db) }
        return policy
    }

    public func deletePolicy(id: UUID) throws {
        try database.writer.write { db in _ = try InsurancePolicy.deleteOne(db, key: id.uuidString) }
    }

    public func insuranceOverview(ledgerID: UUID, referenceMs: Int64? = nil) throws -> InsuranceVaultOverview {
        let nowMs = referenceMs ?? currentTimestampMs()
        let window30Ms = nowMs + 30 * 86_400_000
        let corePillars: [InsuranceCoverageType] = [.medical, .criticalIllness, .accident, .life]

        return try database.reader.read { db in
            let policies = try InsurancePolicy
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("is_active") == true)
                .order(Column("renewal_date_ms").asc)
                .fetchAll(db)

            let totalPrem = policies.reduce(Int64(0)) { $0 + $1.annualPremiumMinor }
            let totalCov = policies.reduce(Int64(0)) { $0 + $1.coverageAmountMinor }
            let upcoming = policies.filter { $0.renewalDateMs <= window30Ms }

            let grouped = Dictionary(grouping: policies, by: \.insuredPerson)
            let matrix = grouped.keys.sorted().map { person -> MemberCoverageMatrixRow in
                let list = grouped[person] ?? []
                let types = Set(list.map(\.coverageType))
                let missing = corePillars.filter { !types.contains($0) }
                return MemberCoverageMatrixRow(
                    insuredPerson: person,
                    coveredTypes: types,
                    totalAnnualPremiumMinor: list.reduce(Int64(0)) { $0 + $1.annualPremiumMinor },
                    totalCoverageMinor: list.reduce(Int64(0)) { $0 + $1.coverageAmountMinor },
                    missingCorePillars: missing
                )
            }

            return InsuranceVaultOverview(
                policies: policies,
                totalAnnualPremiumMinor: totalPrem,
                totalCoverageMinor: totalCov,
                upcomingRenewals30d: upcoming,
                memberMatrix: matrix
            )
        }
    }

    // MARK: - 2. Life Admin Vault (Membership ROI & Expiry Radar)

    @discardableResult
    public func addAdminRecord(
        ledgerID: UUID,
        title: String,
        recordKind: LifeAdminRecordKind,
        annualFeeMinor: Int64 = 0,
        recoveredValueMinor: Int64 = 0,
        expiryDateMs: Int64,
        autoRenew: Bool = false,
        remindDaysBefore: Int = 14,
        note: String? = nil
    ) throws -> LifeAdminRecord {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            throw LifeAdminError.invalidInput("项目标题不能为空。")
        }
        let nowMs = currentTimestampMs()
        let rec = LifeAdminRecord(
            ledgerID: ledgerID,
            title: clean,
            recordKind: recordKind,
            annualFeeMinor: annualFeeMinor,
            recoveredValueMinor: recoveredValueMinor,
            expiryDateMs: expiryDateMs,
            autoRenew: autoRenew,
            remindDaysBefore: remindDaysBefore,
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: nowMs,
            updatedAt: nowMs
        )
        try database.writer.write { db in try rec.insert(db) }
        return rec
    }

    @discardableResult
    public func recordMembershipSaving(recordID: UUID, savedMinor: Int64) throws -> LifeAdminRecord {
        guard savedMinor >= 0 else { throw LifeAdminError.invalidInput("回血金额不能为负。") }
        let nowMs = currentTimestampMs()
        return try database.writer.write { db in
            guard var rec = try LifeAdminRecord.fetchOne(db, key: recordID.uuidString) else {
                throw LifeAdminError.notFound
            }
            rec.recoveredValueMinor += savedMinor
            rec.usageCount += 1
            rec.updatedAt = nowMs
            try rec.update(db)
            return rec
        }
    }

    public func deleteAdminRecord(id: UUID) throws {
        try database.writer.write { db in _ = try LifeAdminRecord.deleteOne(db, key: id.uuidString) }
    }

    public func listAdminMetrics(ledgerID: UUID, referenceMs: Int64? = nil) throws -> [LifeAdminRecordMetrics] {
        let nowMs = referenceMs ?? currentTimestampMs()
        let rows = try database.reader.read { db in
            try LifeAdminRecord
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .order(Column("expiry_date_ms").asc)
                .fetchAll(db)
        }
        return rows.map { rec in
            let days = Int((rec.expiryDateMs - nowMs) / 86_400_000)
            let roi: Int = {
                guard rec.annualFeeMinor > 0 else { return rec.recoveredValueMinor > 0 ? 100 : 0 }
                var dec = (Decimal(rec.recoveredValueMinor) / Decimal(rec.annualFeeMinor)) * Decimal(100)
                var rounded = Decimal()
                NSDecimalRound(&rounded, &dec, 0, .plain)
                return NSDecimalNumber(decimal: rounded).intValue
            }()
            let verdict: String = {
                guard rec.recordKind == .membership && rec.annualFeeMinor > 0 else {
                    return days < 0 ? "已过期" : (days <= rec.remindDaysBefore ? "临近到期" : "有效期内")
                }
                if roi >= 100 { return "已超值回本 (\(roi)%)" }
                if roi >= 60 { return "接近回本 (\(roi)%)" }
                return "回本偏低，续费前请三思 (\(roi)%)"
            }()
            return LifeAdminRecordMetrics(record: rec, daysUntilExpiry: days, roiPercent: roi, roiVerdict: verdict)
        }
    }

    // MARK: - 3. Price Book & Pantry

    @discardableResult
    public func upsertPriceEntry(
        ledgerID: UUID,
        itemName: String,
        category: String = "日用",
        standardUnit: String = "kg",
        storeName: String,
        paidMinor: Int64,
        packQuantityMicros: Int64,
        addedPacksToStock: Int = 1,
        avgDaysPerPack: Int = 30,
        occurredAtMs: Int64? = nil,
        note: String? = nil
    ) throws -> (item: PriceBookItem, entry: PriceBookEntry) {
        let cleanName = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanStore = storeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanStore.isEmpty else {
            throw LifeAdminError.invalidInput("商品名称和购买渠道不能为空。")
        }
        guard paidMinor > 0, packQuantityMicros > 0 else {
            throw LifeAdminError.invalidInput("实付金额和规格数量必须大于 0。")
        }

        // Exact Decimal unit price per 1.0 standard unit (in fen)
        var unitDec = (Decimal(paidMinor) * Decimal(WealthScale.microsPerUnit)) / Decimal(packQuantityMicros)
        var roundedUnit = Decimal()
        NSDecimalRound(&roundedUnit, &unitDec, 0, .plain)
        let unitMinor = max(1, NSDecimalNumber(decimal: roundedUnit).int64Value)

        let nowMs = currentTimestampMs()
        return try database.writer.write { db in
            let item: PriceBookItem
            if var existing = try PriceBookItem
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("name") == cleanName)
                .fetchOne(db) {
                existing.stockRemainingCount += max(0, addedPacksToStock)
                existing.updatedAt = nowMs
                try existing.update(db)
                item = existing
            } else {
                let created = PriceBookItem(
                    ledgerID: ledgerID,
                    name: cleanName,
                    category: category,
                    standardUnit: standardUnit,
                    stockRemainingCount: max(0, addedPacksToStock),
                    avgDaysPerPack: max(1, avgDaysPerPack),
                    lastOpenedAtMs: nowMs,
                    createdAt: nowMs,
                    updatedAt: nowMs
                )
                try created.insert(db)
                item = created
            }

            let entry = PriceBookEntry(
                itemID: item.id,
                ledgerID: ledgerID,
                storeName: cleanStore,
                paidMinor: paidMinor,
                packQuantityMicros: packQuantityMicros,
                unitPriceMinor: unitMinor,
                occurredAtMs: occurredAtMs ?? nowMs,
                note: note?.trimmingCharacters(in: .whitespacesAndNewlines),
                createdAt: nowMs
            )
            try entry.insert(db)
            return (item, entry)
        }
    }

    @discardableResult
    public func openOnePack(itemID: UUID, atMs: Int64? = nil) throws -> PriceBookItem {
        let nowMs = atMs ?? currentTimestampMs()
        return try database.writer.write { db in
            guard var item = try PriceBookItem.fetchOne(db, key: itemID.uuidString) else {
                throw LifeAdminError.notFound
            }
            item.stockRemainingCount = max(0, item.stockRemainingCount - 1)
            item.lastOpenedAtMs = nowMs
            item.updatedAt = nowMs
            try item.update(db)
            return item
        }
    }

    public func deletePriceItem(id: UUID) throws {
        try database.writer.write { db in _ = try PriceBookItem.deleteOne(db, key: id.uuidString) }
    }

    public func listPriceBookSummaries(ledgerID: UUID) throws -> [PriceBookItemSummary] {
        try database.reader.read { db in
            let items = try PriceBookItem
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .order(Column("updated_at").desc)
                .fetchAll(db)
            let entries = try PriceBookEntry
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .order(Column("occurred_at_ms").desc)
                .fetchAll(db)
            let byItem = Dictionary(grouping: entries, by: \.itemID)

            return items.map { item in
                let list = byItem[item.id] ?? []
                let lowest = list.min(by: { $0.unitPriceMinor < $1.unitPriceMinor })
                let predictedDays = item.stockRemainingCount * item.avgDaysPerPack
                return PriceBookItemSummary(
                    item: item,
                    entries: list,
                    historicalLowUnitMinor: lowest?.unitPriceMinor,
                    historicalLowStore: lowest?.storeName,
                    latestUnitMinor: list.first?.unitPriceMinor,
                    predictedDaysUntilOut: predictedDays
                )
            }
        }
    }

    // MARK: - 4. Mood Diary & Annual Wrapped Story

    @discardableResult
    public func upsertMoodDiary(
        ledgerID: UUID,
        diaryDate: String,
        mood: SpendMood,
        headline: String,
        content: String? = nil
    ) throws -> SpendMoodDiary {
        let cleanHeadline = headline.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHeadline.isEmpty else {
            throw LifeAdminError.invalidInput("请写下一句今日消费心情标题。")
        }
        let nowMs = currentTimestampMs()
        return try database.writer.write { db in
            if var existing = try SpendMoodDiary
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("diary_date") == diaryDate)
                .fetchOne(db) {
                existing.mood = mood
                existing.headline = cleanHeadline
                existing.content = content?.trimmingCharacters(in: .whitespacesAndNewlines)
                existing.updatedAt = nowMs
                try existing.update(db)
                return existing
            }
            let created = SpendMoodDiary(
                ledgerID: ledgerID,
                diaryDate: diaryDate,
                mood: mood,
                headline: cleanHeadline,
                content: content?.trimmingCharacters(in: .whitespacesAndNewlines),
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try created.insert(db)
            return created
        }
    }

    public func listDiaries(ledgerID: UUID, limit: Int = 60) throws -> [SpendMoodDiary] {
        try database.reader.read { db in
            try SpendMoodDiary
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .order(Column("diary_date").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    public func moodSpendCorrelation(ledgerID: UUID) throws -> MoodSpendCorrelation {
        try database.reader.read { db in
            let diaries = try SpendMoodDiary
                .filter(Column("ledger_id") == ledgerID.uuidString)
                .fetchAll(db)
            let spendRows = try Row.fetchAll(
                db,
                sql: """
                SELECT strftime('%Y-%m-%d', occurred_at / 1000, 'unixepoch', 'localtime') AS d,
                       COALESCE(SUM(amount_minor), 0) AS total_minor
                FROM transactions
                WHERE ledger_id = ? AND kind = 'expense' AND deleted_at IS NULL
                GROUP BY d
                """,
                arguments: [ledgerID.uuidString]
            )
            var spendByDate: [String: Int64] = [:]
            for r in spendRows {
                if let d: String = r["d"] {
                    spendByDate[d] = r["total_minor"] ?? 0
                }
            }

            var stressTotal: Int64 = 0
            var stressCount = 0
            var posTotal: Int64 = 0
            var posCount = 0

            for diary in diaries {
                let daySpend = spendByDate[diary.diaryDate] ?? 0
                if diary.mood.isStressMood {
                    stressTotal += daySpend
                    stressCount += 1
                } else {
                    posTotal += daySpend
                    posCount += 1
                }
            }

            let stressAvg = stressCount > 0 ? stressTotal / Int64(stressCount) : 0
            let posAvg = posCount > 0 ? posTotal / Int64(posCount) : 0
            let msg: String = {
                if stressCount == 0 && posCount == 0 {
                    return "开始记录每日心情，系统会自动揭示「情绪波动」与「消费冲动」之间的隐藏关联。"
                }
                if stressAvg > posAvg && stressCount > 0 {
                    let diff = Money.format(stressAvg - posAvg, currencyCode: "CNY")
                    return "你存在明显的「情绪补偿型消费」：疲惫/焦虑日比开心平静日平均多花 \(diff)。"
                }
                return "你的情绪消费控制力很稳：低气压日并未出现报复性花钱倾向！"
            }()

            return MoodSpendCorrelation(
                stressDaysCount: stressCount,
                stressAvgSpendMinor: stressAvg,
                positiveDaysCount: posCount,
                positiveAvgSpendMinor: posAvg,
                insightMessage: msg
            )
        }
    }

    public func generateWrappedReport(ledgerID: UUID, year: Int) throws -> WrappedStoryReport {
        let lid = ledgerID.uuidString
        let yearStr = String(format: "%04d", year)
        return try database.reader.read { db in
            let summaryRow = try Row.fetchOne(
                db,
                sql: """
                SELECT COALESCE(SUM(CASE WHEN kind = 'expense' THEN amount_minor ELSE 0 END), 0) AS exp_minor,
                       COALESCE(SUM(CASE WHEN kind = 'income' THEN amount_minor ELSE 0 END), 0) AS inc_minor,
                       COUNT(*) AS tx_cnt
                FROM transactions
                WHERE ledger_id = ? AND deleted_at IS NULL
                  AND strftime('%Y', occurred_at / 1000, 'unixepoch', 'localtime') = ?
                """,
                arguments: [lid, yearStr]
            )
            let totalExp: Int64 = summaryRow?["exp_minor"] ?? 0
            let totalInc: Int64 = summaryRow?["inc_minor"] ?? 0
            let txCount: Int = summaryRow?["tx_cnt"] ?? 0

            let topCatRow = try Row.fetchOne(
                db,
                sql: """
                SELECT COALESCE(c.name, '日常消费') AS cname, SUM(t.amount_minor) AS total_m
                FROM transactions t
                LEFT JOIN categories c ON t.category_id = c.id
                WHERE t.ledger_id = ? AND t.kind = 'expense' AND t.deleted_at IS NULL
                  AND strftime('%Y', t.occurred_at / 1000, 'unixepoch', 'localtime') = ?
                GROUP BY cname
                ORDER BY total_m DESC
                LIMIT 1
                """,
                arguments: [lid, yearStr]
            )
            let topCatName: String = topCatRow?["cname"] ?? "暂无"
            let topCatMinor: Int64 = topCatRow?["total_m"] ?? 0

            let topMerchRow = try Row.fetchOne(
                db,
                sql: """
                SELECT COALESCE(NULLIF(TRIM(merchant), ''), '常去小店') AS mname, COUNT(*) AS cnt
                FROM transactions
                WHERE ledger_id = ? AND kind = 'expense' AND deleted_at IS NULL
                  AND strftime('%Y', occurred_at / 1000, 'unixepoch', 'localtime') = ?
                GROUP BY mname
                ORDER BY cnt DESC, SUM(amount_minor) DESC
                LIMIT 1
                """,
                arguments: [lid, yearStr]
            )
            let topMerchName: String = topMerchRow?["mname"] ?? "暂无"
            let topMerchCnt: Int = topMerchRow?["cnt"] ?? 0

            let lateNightCount = try Int.fetchOne(
                db,
                sql: """
                SELECT COUNT(*) FROM transactions
                WHERE ledger_id = ? AND kind = 'expense' AND deleted_at IS NULL
                  AND strftime('%Y', occurred_at / 1000, 'unixepoch', 'localtime') = ?
                  AND (CAST(strftime('%H', occurred_at / 1000, 'unixepoch', 'localtime') AS INTEGER) >= 22
                       OR CAST(strftime('%H', occurred_at / 1000, 'unixepoch', 'localtime') AS INTEGER) < 4)
                """,
                arguments: [lid, yearStr]
            ) ?? 0

            let avoidedMinor = try Int64.fetchOne(
                db,
                sql: "SELECT COALESCE(SUM(amount_minor), 0) FROM cooling_wishlist_items WHERE ledger_id = ? AND status = 'avoided'",
                arguments: [lid]
            ) ?? 0

            let netSaved = totalInc - totalExp
            let (personaTitle, personaSummary): (String, String) = {
                if avoidedMinor >= 50_000 {
                    return ("冷静期反消费大师", "你靠理性冷静期直接拦截了 \(Money.format(avoidedMinor, currencyCode: "CNY")) 非刚需支出，意志力跑赢 95% 的人！")
                }
                if totalInc > 0 && Double(netSaved) / Double(totalInc) >= 0.35 {
                    return ("清醒复利建筑师", "这一年你把超过三分之一的收入变成了自己的长期筹码，稳健且克制。")
                }
                if lateNightCount >= 10 {
                    return ("深夜烟火体验家", "你今年有 \(lateNightCount) 次在 22 点后为夜色买单，人间烟火气十足，记得早点睡哦。")
                }
                return ("生活平衡掌控者", "你用 \(txCount) 笔清晰记录勾勒出 \(year) 年的真实生活轨迹，每一分钱都有迹可循。")
            }()

            return WrappedStoryReport(
                year: year,
                totalExpenseMinor: totalExp,
                totalIncomeMinor: totalInc,
                netSavedMinor: netSaved,
                transactionCount: txCount,
                topCategoryName: topCatName,
                topCategoryMinor: topCatMinor,
                topMerchantName: topMerchName,
                topMerchantCount: topMerchCnt,
                lateNightCount: lateNightCount,
                avoidedWishlistMinor: avoidedMinor,
                personaTitle: personaTitle,
                personaSummary: personaSummary
            )
        }
    }
}
