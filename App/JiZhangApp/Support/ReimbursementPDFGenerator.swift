import Foundation
import LedgerCore
import UIKit

enum ReimbursementPDFGenerator {
    struct Entry {
        let dateText: String
        let title: String
        let categoryName: String
        let reimbursableText: String
        let pendingText: String
        let note: String?
        let images: [UIImage]
    }

    static func generatePDF(
        ledgerName: String,
        currencyCode: String,
        totalPendingText: String,
        entries: [Entry]
    ) throws -> URL {
        let pageRect = CGRect(x: 0, y: 0, width: 595.2, height: 841.8) // A4 @ 72dpi
        let margin: CGFloat = 36
        let contentWidth = pageRect.width - margin * 2

        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let data = renderer.pdfData { context in
            var y: CGFloat = margin

            func beginNewPage() {
                context.beginPage()
                y = margin
            }

            func ensureSpace(_ needed: CGFloat) {
                if y + needed > pageRect.height - margin {
                    beginNewPage()
                }
            }

            beginNewPage()

            // Header
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 20, weight: .bold),
                .foregroundColor: UIColor.label
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10.5, weight: .regular),
                .foregroundColor: UIColor.secondaryLabel
            ]
            let boldAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: UIColor.label
            ]
            let bodyAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10, weight: .regular),
                .foregroundColor: UIColor.label
            ]

            let header = "\(ledgerName) · 费用报销明细单" as NSString
            header.draw(in: CGRect(x: margin, y: y, width: contentWidth, height: 28), withAttributes: titleAttrs)
            y += 28

            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            let meta = "生成时间：\(formatter.string(from: Date()))    共 \(entries.count) 笔待核销    合计待报销：\(totalPendingText)（\(currencyCode)）" as NSString
            meta.draw(in: CGRect(x: margin, y: y, width: contentWidth, height: 18), withAttributes: subAttrs)
            y += 24

            // Divider
            context.cgContext.setStrokeColor(UIColor.systemGray4.cgColor)
            context.cgContext.setLineWidth(1)
            context.cgContext.move(to: CGPoint(x: margin, y: y))
            context.cgContext.addLine(to: CGPoint(x: pageRect.width - margin, y: y))
            context.cgContext.strokePath()
            y += 12

            // Table header
            let colWidths: [CGFloat] = [76, 175, 76, 98, 98]
            let headers = ["日期", "事由 / 商户", "分类", "垫付总额", "待报销金额"]
            var x = margin
            for (idx, h) in headers.enumerated() {
                (h as NSString).draw(in: CGRect(x: x, y: y, width: colWidths[idx], height: 18), withAttributes: boldAttrs)
                x += colWidths[idx]
            }
            y += 20

            // Rows
            for (index, entry) in entries.enumerated() {
                ensureSpace(26)
                if index.isMultiple(of: 2) {
                    context.cgContext.setFillColor(UIColor.systemGray6.cgColor)
                    context.cgContext.fill(CGRect(x: margin, y: y - 2, width: contentWidth, height: 22))
                }
                let cols = [entry.dateText, entry.title, entry.categoryName, entry.reimbursableText, entry.pendingText]
                var cx = margin
                for (cIdx, val) in cols.enumerated() {
                    (val as NSString).draw(in: CGRect(x: cx, y: y, width: colWidths[cIdx] - 6, height: 18), withAttributes: bodyAttrs)
                    cx += colWidths[cIdx]
                }
                y += 22
            }

            // Receipt image appendix
            let entriesWithImages = entries.filter { !$0.images.isEmpty }
            if !entriesWithImages.isEmpty {
                y += 16
                ensureSpace(40)
                ("附：原始小票 / 发票凭证" as NSString).draw(
                    in: CGRect(x: margin, y: y, width: contentWidth, height: 22),
                    withAttributes: [
                        .font: UIFont.systemFont(ofSize: 14, weight: .bold),
                        .foregroundColor: UIColor.label
                    ]
                )
                y += 26

                for entry in entriesWithImages {
                    ensureSpace(220)
                    let caption = "\(entry.dateText) · \(entry.title) · 待报销 \(entry.pendingText)" as NSString
                    caption.draw(in: CGRect(x: margin, y: y, width: contentWidth, height: 18), withAttributes: boldAttrs)
                    y += 20

                    let thumbWidth = (contentWidth - 16) / 2
                    let maxThumbHeight: CGFloat = 190
                    var col = 0
                    var rowMaxH: CGFloat = 0

                    for img in entry.images {
                        let aspect = img.size.height > 0 ? img.size.width / img.size.height : 1
                        var drawW = thumbWidth
                        var drawH = drawW / max(0.3, aspect)
                        if drawH > maxThumbHeight {
                            drawH = maxThumbHeight
                            drawW = drawH * max(0.3, aspect)
                        }
                        if col == 0 {
                            ensureSpace(drawH + 16)
                        }
                        let drawX = margin + CGFloat(col) * (thumbWidth + 16)
                        img.draw(in: CGRect(x: drawX, y: y, width: drawW, height: drawH))
                        rowMaxH = max(rowMaxH, drawH)
                        col += 1
                        if col == 2 {
                            y += rowMaxH + 12
                            col = 0
                            rowMaxH = 0
                        }
                    }
                    if col > 0 {
                        y += rowMaxH + 14
                    }
                }
            }
        }

        let fileName = "JiZhang-Reimbursement-\(Int(Date().timeIntervalSince1970)).pdf"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try data.write(to: url, options: .atomic)
        return url
    }
}
