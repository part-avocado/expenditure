import Foundation
import UIKit
import Vision

/// What we could read off a receipt. Any field may be missing.
nonisolated struct ReceiptScan: Equatable, Sendable {
    var merchant: String?
    var amount: Decimal?
    var date: Date?
    var items: [LineItem] = []
}

/// A line of text and where it sits on the receipt, in Vision's normalized coordinates (origin bottom-left).
nonisolated struct TextLine: Sendable {
    var text: String
    var box: CGRect
}

nonisolated enum ReceiptReader {
    /// Reads one receipt's pages on the device and pulls out the merchant, the full amount charged, and the date.
    static func read(_ pages: [UIImage]) async -> ReceiptScan {
        await Task.detached(priority: .userInitiated) {
            var lines: [TextLine] = []
            for (index, page) in pages.enumerated() {
                guard let cgImage = page.cgImage else { continue }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: CGImagePropertyOrientation(page.imageOrientation))
                try? handler.perform([request])
                // Stack each page below the one before it, so the pages read as one long receipt.
                lines += (request.results ?? []).compactMap { observation in
                    observation.topCandidates(1).first.map {
                        TextLine(text: $0.string, box: observation.boundingBox.offsetBy(dx: 0, dy: -CGFloat(index)))
                    }
                }
            }
            return parse(lines)
        }.value
    }

    static func parse(_ lines: [TextLine], now: Date = .now) -> ReceiptScan {
        let rows = rows(from: lines)
        // An email's header names the sender and when it was sent; the receipt is the body below it.
        let email = email(in: rows)
        let body = email?.body ?? rows
        let sender = isAmazon(rows) ? "Amazon" : email.flatMap { merchant(fromSender: $0.sender, subject: $0.subject) }
        let sent = email?.sent.flatMap { date(in: [$0], now: now) }
        // The sent date stands for the purchase unless the body names an earlier day, as Apple's monthly receipts do.
        let purchased = email == nil ? nil : purchaseDate(in: body, now: now)
        let date = if let purchased, let sent, Calendar.current.startOfDay(for: purchased) < Calendar.current.startOfDay(for: sent) { purchased } else { sent ?? purchased ?? date(in: body, now: now) }
        return ReceiptScan(merchant: sender ?? merchant(in: body), amount: total(in: body, email: email != nil), date: date, items: items(in: body, email: email != nil))
    }

    /// Joins pieces of text that sit on the same line, top to bottom, left to right.
    static func rows(from lines: [TextLine]) -> [String] {
        var rows: [(midY: CGFloat, height: CGFloat, items: [TextLine])] = []
        for line in lines.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let i = rows.firstIndex(where: { abs($0.midY - line.box.midY) < min($0.height, line.box.height) / 2 }) {
                rows[i].items.append(line)
            } else {
                rows.append((line.box.midY, line.box.height, [line]))
            }
        }
        return rows.map { row in
            row.items.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
        }
    }

    // MARK: Amount

    // "1,234.56", "1.234,56", "12.50", "12,50"; not dates like "12.05.2026", quantities,
    // distances and durations like "12.40 mi", or times like "11.46 am".
    private static let amountPattern = try! NSRegularExpression(
        pattern: #"(?<![\d.,])(\d{1,3}(?:[,.]\d{3})+|\d+)[.,](\d{2})(?![\d.,]?\d)(?!\s?(?:mi|miles?|km|min|mins|hrs?|kwh|gal|lbs?|kg|am|pm|a\.m|p\.m)\b|\s?%)"#,
        options: .caseInsensitive
    )

    static func amounts(in text: String) -> [Decimal] {
        let ns = text as NSString
        return amountPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let whole = ns.substring(with: match.range(at: 1)).filter(\.isNumber)
            let cents = ns.substring(with: match.range(at: 2))
            return Decimal(string: "\(whole).\(cents)", locale: Locale(identifier: "en_US_POSIX"))
        }
    }

    /// Ranked from most to least specific. The full amount charged wins over subtotals.
    private static let totalKeywords = ["grand total", "amount charged", "total charged", "amount due", "balance due", "total due", "amount paid", "total paid", "total"]
    private static let notTotal = ["subtotal", "sub total", "sub-total", "total tax", "tax total", "total savings", "you saved", "total items", "items total", "total qty"]
    private static let notCharged = ["change", "cash tendered", "tendered", "cash"]

    private static func isTotal(_ row: String) -> Bool {
        let lower = row.lowercased()
        return totalKeywords.contains(where: lower.contains) && !notTotal.contains(where: lower.contains)
    }

    /// The amount beside a total: on its row, else on the row below, else, in an email, on the row above,
    /// where emails often stack a large "$6.90" over a small "Total". The amount above counts only when
    /// nothing before it is larger, so a tax is not taken for a total whose amount was missed.
    private static func amount(forTotalAt i: Int, in rows: [String], email: Bool) -> (row: Int, amount: Decimal)? {
        if let amount = amounts(in: rows[i]).last { return (i, amount) }
        if i + 1 < rows.count, let amount = amounts(in: rows[i + 1]).first { return (i + 1, amount) }
        if email, i > 0, let above = amounts(in: rows[i - 1]).last, rows[..<(i - 1)].flatMap(amounts(in:)).allSatisfy({ $0 <= above }) {
            return (i - 1, above)
        }
        return nil
    }

    static func total(in rows: [String], email: Bool = false) -> Decimal? {
        let candidates = rows.indices.filter { isTotal(rows[$0]) }.compactMap { amount(forTotalAt: $0, in: rows, email: email)?.amount }
        // A receipt may show a total before and after tip; the larger one is what was charged.
        if let best = candidates.max() { return best }
        return rows
            .filter { row in !notCharged.contains(where: row.lowercased().contains) }
            .flatMap(amounts(in:))
            .max()
    }

    // MARK: Items

    /// Items end where the subtotal, tax, or total begins. Word boundaries keep "Taxi" an item.
    private static let itemsEnd = try! NSRegularExpression(pattern: #"\b(sub[ -]?total|tax|total|amount (due|paid|charged)|balance due)\b"#, options: .caseInsensitive)
    private static let notItem = ["visa", "amex", "mastercard", "discover", "debit", "credit", "card", "cash", "change", "tendered", "balance"]

    /// Each row above the totals that has a name and a price, such as "Latte 5.75".
    /// Emails that put the total first list the items below it instead, such as "Trip Fare $6.90".
    static func items(in rows: [String], email: Bool = false) -> [LineItem] {
        if isAmazon(rows) {
            let items = amazonItems(in: rows)
            if !items.isEmpty { return items }
        }
        func isSummary(_ row: String) -> Bool { itemsEnd.firstMatch(in: row, range: NSRange(location: 0, length: (row as NSString).length)) != nil }
        // A note such as "Tax included in prices" has no amount of its own, so the items go on past it.
        let first = rows.indices.first { i in
            isSummary(rows[i]) && (isTotal(rows[i]) || !amounts(in: rows[i]).isEmpty || (i + 1 < rows.count && !amounts(in: rows[i + 1]).isEmpty && item(rows[i + 1]) == nil))
        } ?? rows.count
        var end = first
        // A total printed above its label is not an item.
        if end < rows.count, isTotal(rows[end]), let label = amount(forTotalAt: end, in: rows, email: email), label.row < end { end = label.row }
        let above = rows[..<end].filter { !isSummary($0) }.compactMap(item)
        guard above.isEmpty, email, first < rows.count else { return above }
        // Below the total, skip the subtotal, tax, and total rows; the items cannot add up to more than the total.
        let below = rows[(first + 1)...].filter { !isSummary($0) }.compactMap(item)
        let sum = below.reduce(Decimal(0)) { $0 + $1.amount }
        return total(in: rows, email: true).map { sum <= $0 } ?? true ? below : []
    }

    private static func item(_ row: String) -> LineItem? {
        guard let price = amounts(in: row).last, !notItem.contains(where: row.lowercased().contains) else { return nil }
        let name = amountPattern
            .stringByReplacingMatches(in: row, range: NSRange(location: 0, length: (row as NSString).length), withTemplate: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥:-*@").union(.whitespaces))
        guard name.filter(\.isLetter).count >= 2 else { return nil }
        return LineItem(name: fixingCase(name), amount: price)
    }

    private static let amazonPrice = #"[$€£¥]\s?\d[\d.,]*[.,]\d{2}\b|\b\d[\d.,]*[.,]\d{2}\s?€"#
    /// Rows that can sit right above an item's name.
    private static let notAmazonName = #"(?i)^\W*(items? ordered|order (placed|total|summary|#)|amazon\.|shipped|delivered|arriving|not yet|your package|package was|return|condition|(sold|supplied) by|shipping|(item\(s\) |items )?sub ?total|total|grand total|estimated tax|price$)"#

    /// Amazon prints totals above, below, or beside the items, but each item's name sits right above its "Sold by" row.
    /// The price is on the name's row, or on its own row soon after the seller.
    private static func amazonItems(in rows: [String]) -> [LineItem] {
        func isSeller(_ row: String) -> Bool { row.range(of: #"(?i)^\W*sold by\b"#, options: .regularExpression) != nil }
        return rows.indices.filter { isSeller(rows[$0]) }.compactMap { seller in
            // Collect a wrapped name upward, until the row that starts the item: "2 of: Desk Lamp $19.99".
            var name = "", price: Decimal?, quantity = 1
            for row in rows[..<seller].suffix(4).reversed() {
                let prefix = row.range(of: #"^\s*\d+ of:?\s"#, options: .regularExpression)
                guard prefix != nil || row.range(of: notAmazonName, options: .regularExpression) == nil else { break }
                var text = row
                if let found = row.range(of: amazonPrice, options: .regularExpression) {
                    price = amounts(in: String(row[found])).last
                    text.removeSubrange(found)
                }
                if let prefix {
                    quantity = Int(row[prefix].filter(\.isNumber)) ?? 1
                    text.removeSubrange(prefix)
                }
                text = text.trimmingCharacters(in: .whitespaces)
                guard text.contains(where: \.isLetter) else { price = nil; break }  // The previous item's price.
                name = name.isEmpty ? text : "\(text) \(name)"
                if prefix != nil || price != nil { break }
            }
            if price == nil {
                price = rows[(seller + 1)...].prefix(4).prefix { !isSeller($0) }.lazy
                    .compactMap { row in row.range(of: "^\\s*(\(amazonPrice))", options: .regularExpression).flatMap { amounts(in: String(row[$0])).last } }
                    .first
            }
            guard !name.isEmpty, let price else { return nil }
            // The printed price is for one, so several are multiplied to match the subtotal.
            return LineItem(name: fixingCase(name) + (quantity > 1 ? " x\(quantity)" : ""), amount: price * Decimal(quantity))
        }
    }

    /// Text recognition sometimes reads "l" as "L" mid-word, giving "ToLLs". Two or more capitals right after
    /// a lowercase letter is not how words are written, so such a word is recased: "Tolls".
    /// Names with a single inner capital, such as "iPhone" or "McLaren", are left alone.
    static func fixingCase(_ text: String) -> String {
        text.split(separator: " ", omittingEmptySubsequences: false).map { word in
            let letters = Array(word)
            let garbled = letters.indices.dropFirst().dropLast().contains { i in
                letters[i - 1].isLowercase && letters[i].isUppercase && letters[i + 1].isUppercase
            }
            return garbled ? word.prefix(1) + word.dropFirst().lowercased() : String(word)
        }.joined(separator: " ")
    }

    // MARK: Date

    static func date(in rows: [String], now: Date) -> Date? {
        let text = rows.joined(separator: "\n")
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let latest = now.addingTimeInterval(86_400)
        let earliest = now.addingTimeInterval(-5 * 365 * 86_400)
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap(\.date)
            .first { $0 <= latest && $0 >= earliest }
    }

    /// Labels for when a purchase was made, such as "Order placed" or an Apple receipt's "DATE" column.
    private static let purchaseLabel = try! NSRegularExpression(pattern: #"\b(date|order(ed)?|purchased?|transaction|paid|invoiced?|billed|placed)\b"#, options: .caseInsensitive)
    private static let notPurchase = ["deliver", "due", "expir", "ship", "arriv", "return", "depart", "check", "event", "travel", "flight", "valid", "renew", "cancel", "next"]

    /// The date on, or just below, a row labeled as the purchase.
    private static func purchaseDate(in rows: [String], now: Date) -> Date? {
        rows.indices.lazy.compactMap { i -> Date? in
            let row = rows[i], lower = row.lowercased()
            guard purchaseLabel.firstMatch(in: row, range: NSRange(row.startIndex..., in: row)) != nil, !notPurchase.contains(where: lower.contains) else { return nil }
            return date(in: Array(rows[i..<min(i + 2, rows.count)]), now: now)
        }.first
    }

    // MARK: Email

    /// What an email's header says, and the rows left once it is taken out.
    private struct Email {
        var sender: String
        var subject: String?
        var sent: String?
        var body: [String]
    }

    /// A labeled header row, such as "Subject: Your receipt", by its row.
    private typealias Field = (row: Int, name: String, value: String)
    private static let headerField = #"(?i)^\W*(from|to|cc|bcc|reply-to|subject|date|sent)\s*:\s*"#
    private static let address = try! NSRegularExpression(pattern: #"[\w.+-]+@([\w-]+(?:\.[\w-]+)+)"#)

    /// Finds the header of an email printed, exported, or screenshotted from Mail, Gmail, or Outlook.
    /// A forwarded email's own header comes last, so the last sender and date win over the forwarder's.
    private static func email(in rows: [String]) -> Email? {
        let fields = rows.indices.compactMap { i -> Field? in
            guard let label = rows[i].range(of: headerField, options: .regularExpression) else { return nil }
            let name = rows[i][label].lowercased().filter(\.isLetter)
            return (i, name, String(rows[i][label.upperBound...]).trimmingCharacters(in: .whitespaces))
        }
        func hasAddress(_ text: String) -> Bool { address.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        // A header's fields sit together, so a lone "Date:" in the body is not part of one.
        var blocks: [[Field]] = []
        for field in fields {
            if let last = blocks.last?.last, field.row - last.row <= 2 { blocks[blocks.count - 1].append(field) } else { blocks.append([field]) }
        }
        let headers = blocks.filter { block in block.contains { $0.name == "from" && (hasAddress($0.value) || block.contains { $0.name == "subject" }) } }
        if let header = headers.last, let from = header.last(where: { $0.name == "from" }) {
            let headerRows = Set(headers.joined().map { $0.row })
            return Email(
                sender: from.value,
                subject: header.last { $0.name == "subject" }?.value,
                sent: header.last { $0.name == "date" || $0.name == "sent" }?.value,
                body: rows.indices.filter { !headerRows.contains($0) }.map { rows[$0] }
            )
        }
        // Gmail prints the subject, then "1 message", then the sender and date on one row without a label, then "To:".
        // A screenshot can also lose the "From:" label. Either way the sender has an address and header fields follow it.
        let count = rows.firstIndex { $0.range(of: #"(?i)^\W*\d+ messages?\W*$"#, options: .regularExpression) != nil }
        let firstAfterCount = count.flatMap { count in rows.indices.first { $0 > count && hasAddress(rows[$0]) } }
        // A shop's contact address above its "Date:" is not a sender, so the fields must include To, Cc, or Subject.
        func header(after i: Int) -> [Field] { blocks.first { $0[0].row > i && $0[0].row <= i + 2 } ?? [] }
        guard let from = rows.indices.last(where: { i in
            !fields.contains { $0.row == i } && hasAddress(rows[i])
                && (i == firstAfterCount || header(after: i).contains { ["to", "cc", "subject"].contains($0.name) })
        }) else { return nil }
        let header = header(after: from)
        // Gmail's subject is the row above "1 message"; without it, the row above the sender.
        let subjectRow = (count ?? from) - 1
        return Email(
            sender: rows[from],
            subject: header.last { $0.name == "subject" }?.value ?? (subjectRow >= 0 ? rows[subjectRow] : nil),
            sent: header.last { $0.name == "date" || $0.name == "sent" }?.value ?? rows[from],
            body: rows.indices.filter { i in i > from && !header.contains { $0.row == i } }.map { rows[$0] }
        )
    }

    /// Mail services that send receipts for the businesses that use them, which name the business in the subject.
    private static let platforms: Set = ["square", "squareup", "stripe", "paypal", "toast", "toasttab", "clover", "shopify"]
    /// Words senders add to their name, such as "Uber Receipts".
    private static let senderSuffix = #"(?i)\s+(receipts?|orders?|team|support|billing|notifications?|payments?|no-?reply|customer service|service)\s*$"#
    /// "Your receipt from Acme Inc #1234-5678" or "Receipt for your payment to Netflix.com".
    private static let subjectBusiness = try! NSRegularExpression(pattern: #"\b(?:from|to|at)\s+(.+?)(?:\s+(?:on|for)\b.*|\s+[#(|–-].*)?$"#, options: .caseInsensitive)

    /// The business that sent an email, from its sender's name or, without one, its address: "Tesla noreply@tesla.com" is Tesla.
    private static func merchant(fromSender sender: String, subject: String?) -> String? {
        let ns = sender as NSString
        let match = address.firstMatch(in: sender, range: NSRange(location: 0, length: ns.length))
        var name = match.map { ns.substring(to: $0.range.location) } ?? sender
        name = name.replacingOccurrences(of: #"(?i)\s+via\s+.*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'<([").union(.whitespaces))
        while let suffix = name.range(of: senderSuffix, options: .regularExpression) { name.removeSubrange(suffix) }
        // Without a name, the domain names the business: "receipts.uber.com" or "lyft.co.uk".
        var labels = match.map { ns.substring(with: $0.range(at: 1)).lowercased().split(separator: ".").dropLast() } ?? []
        if labels.count > 1, ["co", "com", "org", "net", "ac", "gov"].contains(labels.last!) { labels = labels.dropLast() }
        let domain = labels.last.map(String.init)
        if name.filter(\.isLetter).count < 2 { name = domain?.capitalized ?? "" }

        // Square, Stripe, and PayPal send for others: "Receipt from Blue Bottle Coffee".
        if platforms.contains(name.lowercased()) || domain.map(platforms.contains) == true, let subject,
           let found = subjectBusiness.firstMatch(in: subject, range: NSRange(subject.startIndex..., in: subject)) {
            return (subject as NSString).substring(with: found.range(at: 1))
        }
        return name.isEmpty ? nil : name
    }

    // MARK: Merchant

    private static let notMerchant = ["receipt", "welcome", "thank", "invoice", "order", "www", "http", "tel", "phone", "store #", "date"]

    /// Amazon's order pages often show its name only beside the order number, or not at all,
    /// so its order number format, such as "113-4829105-7730216" or "D01-…" for digital orders, identifies it.
    private static let amazonOrder = try! NSRegularExpression(pattern: #"\bamazon\.[a-z.]+ order\b|\b(\d{3}|D\d{2})-\d{7}-\d{7}\b"#, options: .caseInsensitive)

    private static func isAmazon(_ rows: [String]) -> Bool {
        rows.contains { amazonOrder.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil }
    }

    static func merchant(in rows: [String]) -> String? {
        if isAmazon(rows) { return "Amazon" }
        for row in rows.prefix(6) {
            let trimmed = row.trimmingCharacters(in: .whitespacesAndNewlines)
            let letters = trimmed.filter(\.isLetter).count
            guard letters >= 3, letters * 2 >= trimmed.count else { continue }
            guard !notMerchant.contains(where: trimmed.lowercased().contains), amounts(in: trimmed).isEmpty else { continue }
            let isShouting = trimmed == trimmed.uppercased()
            return isShouting ? trimmed.capitalized : fixingCase(trimmed)
        }
        return nil
    }
}
