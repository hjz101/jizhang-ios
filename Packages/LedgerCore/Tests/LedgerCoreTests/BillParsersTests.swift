import Foundation
import GRDB
import Testing
import ZipArchive
@testable import LedgerCore

private func makeParserTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("jizhang-bill-parser-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func shanghaiMs(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Int64 {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
    let date = calendar.date(from: components)!
    return Int64((date.timeIntervalSince1970 * 1000).rounded())
}

private func xmlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}

private func columnLetters(for zeroBasedIndex: Int) -> String {
    var n = zeroBasedIndex + 1
    var result = ""
    while n > 0 {
        let rem = (n - 1) % 26
        result = String(UnicodeScalar(65 + rem)!) + result
        n = (n - 1) / 26
    }
    return result
}

/// Builds a minimal valid `.xlsx` file using ZipArchive with shared strings, optional inlineStr,
/// and optional empty cells omitted (testing sparse column reference handling in CoreXLSX).
private func writeMinimalXLSX(
    to url: URL,
    rows: [[String]],
    inlineStringCells: Set<String> = [],
    numberCells: Set<String> = [],
    omitEmptyCells: Bool = true
) throws {
    let fm = FileManager.default
    let buildDir = url.deletingLastPathComponent().appendingPathComponent("xlsx-src-\(UUID().uuidString)")
    try fm.createDirectory(at: buildDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: buildDir) }

    var sharedStrings: [String] = []
    var sharedIndex: [String: Int] = [:]
    func intern(_ value: String) -> Int {
        if let idx = sharedIndex[value] { return idx }
        let idx = sharedStrings.count
        sharedStrings.append(value)
        sharedIndex[value] = idx
        return idx
    }

    var sheetRowsXML = ""
    for (rIdx, row) in rows.enumerated() {
        let rowNum = rIdx + 1
        var cellsXML = ""
        for (cIdx, value) in row.enumerated() {
            if omitEmptyCells && value.isEmpty {
                continue
            }
            let ref = "\(columnLetters(for: cIdx))\(rowNum)"
            if inlineStringCells.contains(ref) {
                cellsXML += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t>\(xmlEscape(value))</t></is></c>"
            } else if numberCells.contains(ref) {
                cellsXML += "<c r=\"\(ref)\" t=\"n\"><v>\(xmlEscape(value))</v></c>"
            } else {
                let sIdx = intern(value)
                cellsXML += "<c r=\"\(ref)\" t=\"s\"><v>\(sIdx)</v></c>"
            }
        }
        sheetRowsXML += "<row r=\"\(rowNum)\">\(cellsXML)</row>"
    }

    let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
      <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
      <Default Extension="xml" ContentType="application/xml"/>
      <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
      <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
      <Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>
    </Types>
    """
    let rootRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
    </Relationships>
    """
    let workbook = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
      <sheets>
        <sheet name="Sheet1" sheetId="1" r:id="rId1"/>
      </sheets>
    </workbook>
    """
    let workbookRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
      <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/>
    </Relationships>
    """
    let sharedItemsXML = sharedStrings.map { "<si><t>\(xmlEscape($0))</t></si>" }.joined()
    let sharedStringsXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="\(sharedStrings.count)" uniqueCount="\(sharedStrings.count)">
      \(sharedItemsXML)
    </sst>
    """
    let worksheetXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
      <sheetData>
        \(sheetRowsXML)
      </sheetData>
    </worksheet>
    """

    let files: [(String, String)] = [
        ("[Content_Types].xml", contentTypes),
        ("_rels/.rels", rootRels),
        ("xl/workbook.xml", workbook),
        ("xl/_rels/workbook.xml.rels", workbookRels),
        ("xl/sharedStrings.xml", sharedStringsXML),
        ("xl/worksheets/sheet1.xml", worksheetXML)
    ]

    for (relPath, body) in files {
        let target = buildDir.appendingPathComponent(relPath)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(body.utf8).write(to: target)
    }

    let ok = SSZipArchive.createZipFile(atPath: url.path, withContentsOfDirectory: buildDir.path)
    #expect(ok)
}

@Test func weChatCSVAndXLSXParsingHandlesAmountsDirectionsRefundsAndSkippedStatuses() throws {
    let dir = try makeParserTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let csvText = """
    微信支付账单明细
    微信昵称：[测试用户]
    起始时间：[2026-12-01 00:00:00] 终止时间：[2026-12-31 23:59:59]
    导出类型：[全部]
    ----------------------微信支付账单明细列表--------------------
    交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号,商户单号,备注
    2026-12-05 09:15:30,商户消费,苹果商店,"iPhone 配件","支出","¥1,234.50",招商银行(1234),支付成功,"4200001001\t","M001","/"
    2026-12-06 12:00:00,转账,张三,还款,收入,¥500.00,零钱,已收钱,4200001002\t,M002,/
    2026-12-07 18:30:00,零钱提现,建设银行,零钱提现,/,¥200.00,零钱,提现已到账,4200001003\t,M003,/
    2026-12-08 10:00:00,商户消费-退款,瑞幸咖啡,美式咖啡,收入,￥18.50,零钱,已全额退款,4200001004\t,M004,/
    2026-12-09 11:00:00,商户消费,京东,订单退款,收入,¥99.00,零钱,已退款,4200001005\t,M005,/
    2026-12-10 12:00:00,商户消费,美团,午餐,支出,¥35.00,零钱,支付失败,4200001006\t,M006,/
    2026-12-10 13:00:00,商户消费,饿了么,晚餐,支出,¥40.00,零钱,已关闭,4200001007\t,M007,/
    2026-12-10 14:00:00,商户消费,滴滴,打车,支出,¥22.00,零钱,未支付,4200001008\t,M008,/
    """
    let csvURL = dir.appendingPathComponent("wechat.csv")
    try Data(csvText.utf8).write(to: csvURL)

    let csvResult = try WeChatBillParser.parse(fileURL: csvURL)
    #expect(csvResult.source == .wechat)
    #expect(csvResult.records.count == 5)
    #expect(csvResult.skippedRowCount == 3)
    #expect(csvResult.periodStartMs == shanghaiMs(2026, 12, 5, 9, 15, 30))
    #expect(csvResult.periodEndMs == shanghaiMs(2026, 12, 9, 11, 0, 0))

    #expect(csvResult.records[0].externalTxID == "4200001001")
    #expect(csvResult.records[0].direction == .expense)
    #expect(csvResult.records[0].amountMinor == 123_450)
    #expect(csvResult.records[0].counterparty == "苹果商店")
    #expect(csvResult.records[0].itemDescription == "iPhone 配件")
    #expect(csvResult.records[0].paymentMethod == "招商银行(1234)")
    #expect(csvResult.records[0].rawCategory == "商户消费")
    #expect(csvResult.records[0].rawStatus == "支付成功")
    #expect(!csvResult.records[0].isRefundHint)

    #expect(csvResult.records[1].direction == .income)
    #expect(csvResult.records[1].amountMinor == 50_000)

    #expect(csvResult.records[2].direction == .neutral)
    #expect(csvResult.records[2].amountMinor == 20_000)

    #expect(csvResult.records[3].isRefundHint)
    #expect(csvResult.records[3].amountMinor == 1_850)

    #expect(csvResult.records[4].isRefundHint)
    #expect(csvResult.records[4].amountMinor == 9_900)

    // Synthetic XLSX with sparse empty columns (B omitted on row 8 -> columns must NOT shift!) and inlineStr cell.
    let xlsxURL = dir.appendingPathComponent("wechat.xlsx")
    let xlsxRows: [[String]] = [
        ["微信支付账单明细"],
        ["导出类型：[全部]"],
        ["交易时间", "交易类型", "交易对方", "商品", "收/支", "金额(元)", "支付方式", "当前状态", "交易单号"],
        ["2026-12-11 08:30:00", "", "星巴克", "拿铁", "支出", "¥38.00", "零钱", "支付成功", "\t4200002001"],
        ["2026-12-12 09:00:00", "商户消费", "淘宝", "退款商品", "收入", "¥1,234.50", "", "已全额退款", "4200002002\t"],
        ["2026-12-13 10:00:00", "商户消费", "未知", "取消", "支出", "¥10.00", "零钱", "已关闭", "4200002003"]
    ]
    try writeMinimalXLSX(to: xlsxURL, rows: xlsxRows, inlineStringCells: ["C4", "F4"], omitEmptyCells: true)

    let xlsxResult = try WeChatBillParser.parse(fileURL: xlsxURL)
    #expect(xlsxResult.source == .wechat)
    #expect(xlsxResult.records.count == 2)
    #expect(xlsxResult.skippedRowCount == 1)
    #expect(xlsxResult.records[0].counterparty == "星巴克")
    #expect(xlsxResult.records[0].itemDescription == "拿铁")
    #expect(xlsxResult.records[0].amountMinor == 3_800)
    #expect(xlsxResult.records[0].externalTxID == "4200002001")
    #expect(xlsxResult.records[0].rawCategory == nil)
    #expect(xlsxResult.records[1].amountMinor == 123_450)
    #expect(xlsxResult.records[1].paymentMethod == nil)
    #expect(xlsxResult.records[1].isRefundHint)
    #expect(xlsxResult.records[1].externalTxID == "4200002002")
}

@Test func alipayGB18030AndUTF8BOMSkipPreambleAndFooterSummaryRows() throws {
    let dir = try makeParserTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let preambleLines = (1...20).map { index -> String in
        if index == 5 {
            return "提示：请勿修改\"表格\"原始字段"
        }
        return "元信息第\(index)行：支付宝交易明细示例"
    }
    let bodyLines = [
        "交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,商家订单号,备注",
        "2026-12-01 08:00:00,餐饮美食,瑞幸咖啡,luckin@example.com,生椰拿铁, 支出 , 19.90 ,招商银行信用卡,交易成功,2026120122001\t,M100,",
        "2026-12-02 10:30:00,转账红包,李四,lisi@example.com,转账, 收入 , \"1,234.50\" ,余额宝,交易成功, 2026120222002\t,M101,",
        "2026-12-03 14:00:00,投资理财,余额宝,yeb@example.com,自动转入, 不计收支 , 500.00 ,储蓄卡,交易成功,2026120322003\t,M102,",
        "2026-12-04 16:00:00,退款,瑞幸咖啡,luckin@example.com,退款-生椰拿铁, 收入 , 19.90 ,招商银行信用卡,退款成功,2026120422004\t,M103,",
        "2026-12-04 17:00:00,日用百货,淘宝,tb@example.com,取消订单, 支出 , 88.00 ,花呗,交易关闭,2026120422005\t,M104,",
        "2026-12-04 18:00:00,日用百货,天猫,tm@example.com,待付款订单, 支出 , 55.00 ,花呗,等待付款,2026120422006\t,M105,",
        "2026-12-04 19:00:00,日用百货,京东,jd@example.com,失败订单, 支出 , 12.00 ,花呗,扣款失败,2026120422007\t,M106,",
        "------------------------------------------------------------------------------------",
        "共7笔记录",
        "总计 支出：¥1,234.50 收入：¥1,254.40",
        "导出时间：2026-12-31 12:00:00"
    ]
    let fullText = (preambleLines + bodyLines).joined(separator: "\r\n")

    // Encode with GB18030
    let gbEncoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )
    let gbURL = dir.appendingPathComponent("alipay_gb18030.csv")
    let gbData = try #require(fullText.data(using: gbEncoding))
    try gbData.write(to: gbURL)

    let gbResult = try AlipayBillParser.parse(fileURL: gbURL)
    #expect(gbResult.source == .alipay)
    #expect(gbResult.records.count == 4)
    #expect(gbResult.skippedRowCount >= 3)

    #expect(gbResult.records[0].direction == .expense)
    #expect(gbResult.records[0].amountMinor == 1_990)
    #expect(gbResult.records[0].externalTxID == "2026120122001")
    #expect(gbResult.records[0].counterparty == "瑞幸咖啡")
    #expect(gbResult.records[0].paymentMethod == "招商银行信用卡")

    #expect(gbResult.records[1].direction == .income)
    #expect(gbResult.records[1].amountMinor == 123_450)
    #expect(gbResult.records[1].externalTxID == "2026120222002")

    #expect(gbResult.records[2].direction == .neutral)
    #expect(gbResult.records[2].amountMinor == 50_000)

    #expect(gbResult.records[3].direction == .income)
    #expect(gbResult.records[3].isRefundHint)
    #expect(gbResult.records[3].amountMinor == 1_990)

    // Note: quotes in body line 2 ("1,234.50") must be quoted for valid CSV. Check both quoted and BOM variant!
    let bomCSV = """
    支付宝（中国）网络技术有限公司 电子客户回单
    交易时间,交易号,交易对方,商品名称,收/支,金额（元）,交易状态
    2026/12/15 09:30,ALT2026121501\t,美团,午餐, 支出 ,"¥28.50",交易成功
    2026/12/16 10:00,ALT2026121602\t,淘宝,手机壳退货, 不计收支 ,"RMB 45.00",退款成功
    共2笔记录
    总计：73.50
    """
    let bomURL = dir.appendingPathComponent("alipay_bom.csv")
    try (Data([0xEF, 0xBB, 0xBF]) + Data(bomCSV.utf8)).write(to: bomURL)

    let bomResult = try AlipayBillParser.parse(fileURL: bomURL)
    #expect(bomResult.source == .alipay)
    #expect(bomResult.records.count == 2)
    #expect(bomResult.skippedRowCount == 2)
    #expect(bomResult.records[0].externalTxID == "ALT2026121501")
    #expect(bomResult.records[0].amountMinor == 2_850)
    #expect(bomResult.records[0].occurredAtMs == shanghaiMs(2026, 12, 15, 9, 30, 0))
    #expect(bomResult.records[1].isRefundHint)
    #expect(bomResult.records[1].amountMinor == 4_500)
}

@Test func ccbDebitCreditCSVAndPDFTextParsing() throws {
    let dir = try makeParserTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    // 1. CCB Debit CSV
    let debitCSV = """
    中国建设银行个人活期账户交易明细
    交易日期,交易时间,支出,收入,余额,对方户名,摘要
    20261205,08:12:30,18.50,,"12,345.67",财付通-瑞幸咖啡,快捷支付
    20261206,18:00:00,,"16,700.00","29,045.67",某科技有限公司,工资入账
    合计,"18.50","16,700.00",,,
    """
    let debitURL = dir.appendingPathComponent("ccb_debit.csv")
    try Data(debitCSV.utf8).write(to: debitURL)

    let debitResult = try CCBBillParser.parse(fileURL: debitURL)
    #expect(debitResult.source == .ccbDebit)
    #expect(debitResult.records.count == 2)
    #expect(debitResult.skippedRowCount == 1)
    #expect(debitResult.records[0].direction == .expense)
    #expect(debitResult.records[0].amountMinor == 1_850)
    #expect(debitResult.records[0].counterparty == "财付通-瑞幸咖啡")
    #expect(debitResult.records[0].itemDescription == "快捷支付")
    #expect(debitResult.records[0].occurredAtMs == shanghaiMs(2026, 12, 5, 8, 12, 30))
    #expect(debitResult.records[1].direction == .income)
    #expect(debitResult.records[1].amountMinor == 1_670_000)

    // 2. CCB Credit CSV
    let creditCSV = """
    交易日,记账日,交易描述,交易金额
    2026-12-05,2026-12-06,星巴克上海,-38.00
    2026-12-07,2026-12-08,山姆会员店,CNY 299.50
    2026-12-08,2026-12-09,淘宝退款,-60.00
    2026-12-10,2026-12-10,自动还款,+1000.00
    """
    let creditURL = dir.appendingPathComponent("ccb_credit.csv")
    try Data(creditCSV.utf8).write(to: creditURL)

    let creditResult = try CCBBillParser.parse(fileURL: creditURL)
    #expect(creditResult.source == .ccbCredit)
    #expect(creditResult.records.count == 4)
    #expect(creditResult.records[0].direction == .expense)
    #expect(creditResult.records[0].amountMinor == 3_800)
    #expect(creditResult.records[1].direction == .expense)
    #expect(creditResult.records[1].amountMinor == 29_950)
    #expect(creditResult.records[2].direction == .income)
    #expect(creditResult.records[2].amountMinor == 6_000)
    #expect(creditResult.records[2].isRefundHint)
    #expect(creditResult.records[3].direction == .income)
    #expect(creditResult.records[3].amountMinor == 100_000)

    // 3. CCB PDF text extraction (ignores trailing balance column, handles embedded prices in description)
    let pdfText = """
    中国建设银行个人活期账户交易明细
    交易日期  摘要/描述  发生额  账户余额
    2026-12-05  财付通-瑞幸咖啡  -18.50  12,345.67
    20261205  工资入账  +16,700.00  88,120.40
    2026-12-06  美团外卖 满30.00减5.00  -25.00  88,095.40
    2026-12-07  淘宝退款  +60.00  88,155.40
    2026-12-08  支付宝-信用卡还款  -2,000.00  86,155.40
    合计  -43.50  86,155.40
    """
    let pdfResult = try CCBBillParser.parsePDFText(pdfText)
    #expect(pdfResult.source == .ccbDebit)
    #expect(pdfResult.records.count == 5)
    #expect(pdfResult.records[0].direction == .expense)
    #expect(pdfResult.records[0].amountMinor == 1_850)
    #expect(pdfResult.records[0].itemDescription == "财付通-瑞幸咖啡")
    #expect(pdfResult.records[1].direction == .income)
    #expect(pdfResult.records[1].amountMinor == 1_670_000)
    #expect(pdfResult.records[1].occurredAtMs == shanghaiMs(2026, 12, 5))
    #expect(pdfResult.records[2].amountMinor == 2_500)
    #expect(pdfResult.records[2].itemDescription == "美团外卖 满30.00减5.00")
    #expect(pdfResult.records[3].direction == .income)
    #expect(pdfResult.records[3].amountMinor == 6_000)
    #expect(pdfResult.records[3].isRefundHint)
    #expect(pdfResult.records[4].direction == .expense)
    #expect(pdfResult.records[4].amountMinor == 200_000)
    #expect(BillParsingSupport.parseAmount("+-10.00") == nil)
    #expect(BillParsingSupport.parseAmount("--10.00") == nil)
    #expect(BillParsingSupport.parseAmount("¥-1,234.50") == ParsedAmount(minorUnits: 123_450, isNegative: true, isPositiveExplicit: false))
}

@Test func genericMapperInspectsHeadersParsesAndPersistsTemplatesWithoutSyncOutbox() throws {
    let dir = try makeParserTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let customCSV = """
    某银行导出明细
    账期：2026-12
    记账日期,记账时间,借贷方向,金额,商户名称,附言,渠道,流水号
    2026-12-01,09:00:00,支出,¥12.50,便利店,早餐,银行卡,TX001
    2026-12-02,10:00:00,收入,"¥1,000.00",公司,报销,银行卡,TX002
    2026-12-03,11:00:00,其他,50.00,内部划转,调账,银行卡,TX003
    2026-12-04,12:00:00,支出,20.00,奶茶店,下午茶,银行卡,TX004
    2026-12-05,13:00:00,支出,30.00,书店,书籍,银行卡,TX005
    2026-12-06,14:00:00,支出,40.00,影院,电影票,银行卡,TX006
    """
    let csvURL = dir.appendingPathComponent("custom_bank.csv")
    try Data(customCSV.utf8).write(to: csvURL)

    // Auto-detector must return nil for unrecognized custom bank format.
    #expect(try BillAutoDetector.detectAndParse(fileURL: csvURL) == nil)

    let inspected = try GenericCSVXLSXParser.inspectHeaders(fileURL: csvURL)
    #expect(inspected.headers == ["记账日期", "记账时间", "借贷方向", "金额", "商户名称", "附言", "渠道", "流水号"])
    #expect(inspected.sampleRows.count == 5)

    let inspectedTable = try GenericCSVXLSXParser.inspectTable(fileURL: csvURL)
    #expect(inspectedTable.headerRowIndex == 2)
    #expect(inspectedTable.headers == inspected.headers)
    #expect(inspectedTable.sampleRows == inspected.sampleRows)

    let mapping = GenericColumnMapping(
        headerRowIndex: 2,
        dateColumn: "记账日期",
        timeColumn: "记账时间",
        amountColumn: "金额",
        directionColumn: "借贷方向",
        counterpartyColumn: "商户名称",
        descriptionColumn: "附言",
        externalTxIDColumn: "流水号",
        paymentMethodColumn: "渠道"
    )
    let parsed = try GenericCSVXLSXParser.parse(fileURL: csvURL, mapping: mapping)
    #expect(parsed.source == .genericBank)
    #expect(parsed.records.count == 6)
    #expect(parsed.records[0].direction == .expense)
    #expect(parsed.records[0].amountMinor == 1_250)
    #expect(parsed.records[0].externalTxID == "TX001")
    #expect(parsed.records[0].paymentMethod == "银行卡")
    #expect(parsed.records[1].direction == .income)
    #expect(parsed.records[1].amountMinor == 100_000)
    #expect(parsed.records[2].direction == .neutral)

    // Template repository CRUD round-trip in private bank_mapping_templates table (zero sync_outbox rows).
    let db = try DatabaseManager.inMemory()
    let repo = ColumnMappingTemplateRepository(database: db)

    let saved = try repo.saveTemplate(name: "招商银行 CSV", fileFormat: "csv", mapping: mapping)
    var listed = try repo.listTemplates()
    #expect(listed.count == 1)
    #expect(listed[0] == saved)

    let updated = try repo.saveTemplate(id: saved.id, name: "招商银行储蓄卡", fileFormat: "csv", mapping: mapping)
    #expect(updated.id == saved.id)
    #expect(updated.createdAt == saved.createdAt)
    #expect(updated.name == "招商银行储蓄卡")

    listed = try repo.listTemplates()
    #expect(listed.count == 1)
    #expect(listed[0].name == "招商银行储蓄卡")

    let outboxCount = try db.reader.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox") ?? -1
    }
    #expect(outboxCount == 0)

    try repo.deleteTemplate(id: saved.id)
    #expect(try repo.listTemplates().isEmpty)

    var badMapping = mapping
    badMapping.paymentMethodColumn = "不存在的列"
    #expect(throws: BillParserError.invalidMapping("Missing column '不存在的列'")) {
        _ = try GenericCSVXLSXParser.parse(fileURL: csvURL, mapping: badMapping)
    }
}

@Test func autoDetectorDispatchesWeChatAlipayAndCCB() throws {
    let dir = try makeParserTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let wechatURL = dir.appendingPathComponent("wc.csv")
    try Data("交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号\n2026-12-01 12:00:00,商户消费,店A,物品,支出,¥10.00,零钱,支付成功,WC1\n".utf8)
        .write(to: wechatURL)
    let alipayURL = dir.appendingPathComponent("ap.csv")
    try Data("交易时间,交易分类,交易对方,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号\n2026-12-01 12:00:00,餐饮,店B,饭,支出,20.00,余额,交易成功,AP1\n".utf8)
        .write(to: alipayURL)
    let ccbURL = dir.appendingPathComponent("ccb.csv")
    try Data("交易日,记账日,交易描述,交易金额\n2026-12-01,2026-12-02,咖啡,-15.00\n".utf8)
        .write(to: ccbURL)

    #expect(try BillAutoDetector.detectAndParse(fileURL: wechatURL)?.source == .wechat)
    #expect(try BillAutoDetector.detectAndParse(fileURL: alipayURL)?.source == .alipay)
    #expect(try BillAutoDetector.detectAndParse(fileURL: ccbURL)?.source == .ccbCredit)

    // Generic bank CSV with 交易日期 + 金额 but no CCB marker must NOT be claimed as CCB debit.
    let genericDebitLikeURL = dir.appendingPathComponent("generic_debit_like.csv")
    try Data("交易日期,借贷方向,金额,商户名称\n2026-12-01,支出,12.50,便利店\n".utf8)
        .write(to: genericDebitLikeURL)
    #expect(try BillAutoDetector.detectAndParse(fileURL: genericDebitLikeURL) == nil)
}

@Test func fixRound1RegressionsForCCBNeutralQuoteRetryPDFAndNumericXLSX() throws {
    let dir = try makeParserTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    // 1. CCB debit single-amount CSV maps "不计收支" and "/" to .neutral (never .expense).
    let neutralDebitCSV = [
        "中国建设银行活期明细",
        "交易日期,发生额,收/支,对方户名,摘要",
        "2026-12-05,100.00,不计收支,本人账户,内部转账",
        "2026-12-06,200.00,/,本人账户,余额宝转入",
        "2026-12-07,-50.00,借,便利店,消费",
        "2026-12-08,300.00,贷,公司,奖金"
    ].joined(separator: "\r\n")
    let neutralDebitURL = dir.appendingPathComponent("ccb_neutral.csv")
    try Data(neutralDebitCSV.utf8).write(to: neutralDebitURL)
    let neutralResult = try BillAutoDetector.detectAndParse(fileURL: neutralDebitURL)
    #expect(neutralResult?.source == .ccbDebit)
    #expect(neutralResult?.records.map(\.direction) == [.neutral, .neutral, .expense, .income])

    // 2. CRLF CSV with malformed quote in preamble AND a metadata note mentioning "交易日期"
    // must preserve preamble rows & headerRowIndex.
    let quotedPreambleCSV = [
        "微信支付账单明细：\"测试\"",
        "注：按交易日期查询结果仅供参考",
        "交易时间,交易对方,商品,收/支,金额(元),当前状态,交易单号",
        "2026-12-05 09:15:30,星巴克,美式,支出,¥28.00,支付成功,WC900"
    ].joined(separator: "\r\n")
    let quotedURL = dir.appendingPathComponent("quoted_preamble.csv")
    try Data(quotedPreambleCSV.utf8).write(to: quotedURL)
    let rows = try BillParsingSupport.readTabularRows(from: quotedURL)
    #expect(rows.count == 4)
    #expect(rows[0][0].contains("微信支付"))
    #expect(rows[2].first == "交易时间")
    let autoWeChat = try BillAutoDetector.detectAndParse(fileURL: quotedURL)
    #expect(autoWeChat?.source == .wechat)
    #expect(autoWeChat?.records.count == 1)
    let mappedRow = try GenericCSVXLSXParser.parse(
        fileURL: quotedURL,
        mapping: GenericColumnMapping(
            headerRowIndex: 2,
            dateColumn: "交易时间",
            amountColumn: "金额(元)",
            directionColumn: "收/支",
            counterpartyColumn: "交易对方",
            descriptionColumn: "商品"
        )
    )
    #expect(mappedRow.records.count == 1)
    #expect(mappedRow.records[0].amountMinor == 2_800)

    // 3. CCB credit PDF skips summary/balance lines and keeps fee/interest repayment lines as .expense.
    let creditPDFText = """
    中国建设银行龙卡信用卡电子账单
    账单日 2026-12-20  还款日 2027-01-09
    2026-12-31  期末余额  12,345.67
    2026-12-01  期初余额  1,000.00
    2026-12-05  分期还款手续费  18.50
    2026-12-06  循环利息还款  12.00
    2026-12-07  逾期还款违约金  50.00
    2026-12-08  自动还款  1,000.00
    """
    let creditPDFResult = try CCBBillParser.parsePDFText(creditPDFText)
    #expect(creditPDFResult.source == .ccbCredit)
    #expect(creditPDFResult.records.count == 4)
    #expect(creditPDFResult.records[0].itemDescription == "分期还款手续费")
    #expect(creditPDFResult.records[0].direction == .expense)
    #expect(creditPDFResult.records[0].amountMinor == 1_850)
    #expect(creditPDFResult.records[1].direction == .expense)
    #expect(creditPDFResult.records[2].direction == .expense)
    #expect(creditPDFResult.records[3].direction == .income)
    #expect(creditPDFResult.records[3].amountMinor == 100_000)

    // 4. Numeric XLSX cells (t="n") with IEEE-754 noise and Excel 1900 serial date parse cleanly.
    let numXLSXURL = dir.appendingPathComponent("numeric.xlsx")
    let numRows: [[String]] = [
        ["微信支付账单明细"],
        ["交易时间", "交易对方", "商品", "收/支", "金额(元)", "当前状态", "交易单号"],
        ["46361.38576", "瑞幸咖啡", "拿铁", "支出", "18.500000000000004", "支付成功", "WXNUM1"]
    ]
    try writeMinimalXLSX(to: numXLSXURL, rows: numRows, numberCells: ["A3", "E3"])
    let numResult = try WeChatBillParser.parse(fileURL: numXLSXURL)
    #expect(numResult.records.count == 1)
    #expect(numResult.records[0].amountMinor == 1_850)
    #expect(numResult.records[0].occurredAtMs == shanghaiMs(2026, 12, 5, 9, 15, 30))
    #expect(BillParsingSupport.parseAmount("18.123") == nil)

    // 5. inspectTable returns exact preamble-offset headerRowIndex for both XLSX and quoted-preamble CSV.
    let inspectedXLSX = try GenericCSVXLSXParser.inspectTable(fileURL: numXLSXURL)
    #expect(inspectedXLSX.headerRowIndex == 1)
    #expect(inspectedXLSX.headers.first == "交易时间")
    let inspectedQuotedCSV = try GenericCSVXLSXParser.inspectTable(fileURL: quotedURL)
    #expect(inspectedQuotedCSV.headerRowIndex == 2)
    #expect(inspectedQuotedCSV.headers.first == "交易时间")
}
