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
        return ReceiptScan(merchant: merchant(in: rows), amount: total(in: rows), date: date(in: rows, now: now), items: items(in: rows))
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

    // "1,234.56", "1.234,56", "12.50", "12,50"; not dates like "12.05.2026" or quantities.
    private static let amountPattern = try! NSRegularExpression(pattern: #"(?<![\d.,])(\d{1,3}(?:[,.]\d{3})+|\d+)[.,](\d{2})(?![\d.,]?\d)"#)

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

    static func total(in rows: [String]) -> Decimal? {
        var candidates: [Decimal] = []
        for (i, row) in rows.enumerated() {
            let lower = row.lowercased()
            guard totalKeywords.contains(where: lower.contains), !notTotal.contains(where: lower.contains) else { continue }
            if let amount = amounts(in: row).last {
                candidates.append(amount)
            } else if i + 1 < rows.count, let amount = amounts(in: rows[i + 1]).first {
                candidates.append(amount)
            }
        }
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
    static func items(in rows: [String]) -> [LineItem] {
        if isAmazon(rows) {
            let items = amazonItems(in: rows)
            if !items.isEmpty { return items }
        }
        let end = rows.firstIndex { itemsEnd.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil } ?? rows.count
        return rows[..<end].compactMap { row in
            guard let price = amounts(in: row).last, !notItem.contains(where: row.lowercased().contains) else { return nil }
            let name = amountPattern
                .stringByReplacingMatches(in: row, range: NSRange(location: 0, length: (row as NSString).length), withTemplate: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥:-*@").union(.whitespaces))
            guard name.filter(\.isLetter).count >= 2 else { return nil }
            return LineItem(name: fixingCase(name), amount: price)
        }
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
