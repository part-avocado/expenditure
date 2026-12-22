import UIKit

/// Renders a reimbursement invoice: a summary page of line items, then every page of each receipt.
enum InvoicePDF {
    struct Sender { var name: String; var email: String }

    static func write(_ invoice: Invoice, from sender: Sender, currency: String) throws -> URL {
        let url = try ShareFiles.url(named: fileName(invoice))
        try data(invoice, from: sender, currency: currency).write(to: url, options: .atomic)
        return url
    }

    /// The number keeps files apart when two invoices share a name.
    private static func fileName(_ invoice: Invoice) -> String {
        guard invoice.title != invoice.number else { return "Invoice \(invoice.number).pdf" }
        var name = invoice.title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.newlines)).joined(separator: "-")
        // File names are limited to 255 bytes, and one emoji can take 25.
        while name.utf8.count > 150 { name.removeLast() }
        return "\(name) \(invoice.number).pdf"
    }

    static func data(_ invoice: Invoice, from sender: Sender, currency: String) -> Data {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)  // US Letter
        let margin: CGFloat = 54
        let width = page.width - margin * 2
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: "Invoice \(invoice.title)", kCGPDFContextCreator as String: "Expenditure"]
        let receipts = invoice.sortedReceipts

        return UIGraphicsPDFRenderer(bounds: page, format: format).pdfData { context in
            context.beginPage()
            var y = margin

            func draw(_ text: String, _ font: UIFont, color: UIColor = .black, x: CGFloat = margin, width w: CGFloat = width, align: NSTextAlignment = .left) -> CGFloat {
                let style = NSMutableParagraphStyle()
                style.alignment = align
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
                let rect = (text as NSString).boundingRect(with: CGSize(width: w, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, attributes: attributes, context: nil)
                (text as NSString).draw(with: CGRect(x: x, y: y, width: w, height: rect.height), options: .usesLineFragmentOrigin, attributes: attributes, context: nil)
                return ceil(rect.height)
            }
            func rule(_ color: UIColor = .separator) {
                color.setFill()
                UIRectFill(CGRect(x: margin, y: y, width: width, height: 0.5))
            }

            let title = UIFont.systemFont(ofSize: 26, weight: .bold)
            let label = UIFont.systemFont(ofSize: 9, weight: .semibold)
            let body = UIFont.systemFont(ofSize: 11)
            let bodyBold = UIFont.systemFont(ofSize: 11, weight: .semibold)
            let gray = UIColor.darkGray

            _ = draw("Reimbursement Invoice", title)
            _ = draw(invoice.number, bodyBold, color: gray, align: .right)
            y += 36
            if invoice.title != invoice.number { y += draw(invoice.title, UIFont.systemFont(ofSize: 14, weight: .semibold)) + 4 }
            _ = draw(invoice.createdAt.formatted(date: .long, time: .omitted), body, color: gray)
            y += 36

            // From / Bill to
            let half = width / 2
            let fromLines = [sender.name, sender.email].filter { !$0.isEmpty }.joined(separator: "\n")
            _ = draw("FROM", label, color: gray)
            _ = draw("BILL TO", label, color: gray, x: margin + half, width: half)
            y += 14
            let fromHeight = draw(fromLines.isEmpty ? "—" : fromLines, body)
            let toHeight = draw(invoice.billTo.isEmpty ? "—" : invoice.billTo, body, x: margin + half, width: half)
            y += max(fromHeight, toHeight) + 32

            // Line items
            // Merchant, then date, then the total charged.
            let amountW: CGFloat = 100, dateW: CGFloat = 90
            let merchantX = margin, merchantW = width - dateW - amountW - 16
            let dateX = merchantX + merchantW + 16
            func header() {
                _ = draw("MERCHANT", label, color: gray, x: merchantX, width: merchantW)
                _ = draw("DATE", label, color: gray, x: dateX, width: dateW)
                _ = draw("AMOUNT", label, color: gray, x: page.width - margin - amountW, width: amountW, align: .right)
                y += 16
                rule()
                y += 8
            }
            let bottom = page.height - margin
            func breakPageIfFull(needing space: CGFloat = 0) {
                guard y + space > bottom else { return }
                context.beginPage()
                y = margin
                header()
            }
            header()
            let small = UIFont.systemFont(ofSize: 9.5)
            let itemX = merchantX + 12, itemPriceW: CGFloat = 70
            for receipt in receipts {
                // Keep a receipt and its items on one page. Only a receipt longer than a page splits.
                let items = receipt.items.filter { !$0.name.isEmpty }
                breakPageIfFull(needing: 24 + CGFloat(items.count) * 14)
                let description = receipt.note.isEmpty ? receipt.displayMerchant : "\(receipt.displayMerchant) · \(receipt.note)"
                let height = max(
                    draw(description, body, x: merchantX, width: merchantW),
                    draw(receipt.date.formatted(date: .abbreviated, time: .omitted), body, x: dateX, width: dateW),
                    draw(receipt.amount.money(currency), body, x: page.width - margin - amountW, width: amountW, align: .right)
                )
                y += height + 4
                // Items sit under the receipt in gray, priced inside the description column,
                // so only the receipt amounts line up in the column that adds to the total.
                for item in items {
                    breakPageIfFull(needing: 14)
                    let itemHeight = max(
                        draw(item.name, small, color: gray, x: itemX, width: merchantW - 12 - itemPriceW - 8),
                        draw(item.amount.money(currency), small, color: gray, x: merchantX + merchantW - itemPriceW, width: itemPriceW, align: .right)
                    )
                    y += itemHeight + 2
                }
                y += 8
            }
            breakPageIfFull(needing: 80)  // the total and its rule stay together
            rule(.black)
            y += 12
            _ = draw("Total due", UIFont.systemFont(ofSize: 14, weight: .semibold))
            _ = draw(invoice.total.money(currency), UIFont.systemFont(ofSize: 18, weight: .bold), align: .right)
            y += 40
            _ = draw("\(receipts.count) receipt\(receipts.count == 1 ? "" : "s") attached.", body, color: gray)

            // Receipt images
            for (index, receipt) in receipts.enumerated() {
                let images = receipt.pages.compactMap(UIImage.init(data:))
                for (pageIndex, image) in images.enumerated() {
                    context.beginPage()
                    y = margin
                    let pageLabel = images.count > 1 ? " · Page \(pageIndex + 1) of \(images.count)" : ""
                    _ = draw("Receipt \(index + 1) of \(receipts.count) · \(receipt.displayMerchant) · \(receipt.amount.money(currency))\(pageLabel)", bodyBold, color: gray)
                    let area = CGRect(x: margin, y: margin + 28, width: width, height: page.height - margin * 2 - 28)
                    let scale = min(area.width / image.size.width, area.height / image.size.height, 1.5)
                    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    image.draw(in: CGRect(x: area.midX - size.width / 2, y: area.minY, width: size.width, height: size.height))
                }
            }
        }
    }
}
