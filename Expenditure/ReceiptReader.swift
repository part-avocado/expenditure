import Foundation
import FoundationModels
import UIKit
import Vision

/// What we could read off a receipt. Any field may be missing.
nonisolated struct ReceiptScan: Equatable, Sendable {
    var merchant: String?
    var amount: Decimal?
    var date: Date?
    var items: [LineItem] = []
    /// Tax, tip, fees, and discounts, which with the items add up to the amount.
    var charges: [LineItem] = []
}

/// What the on-device model finds on a receipt. It says where each amount is printed, and Swift reads the number there,
/// so the model can't make one up.
@Generable
nonisolated struct ReceiptReading: Sendable {
    @Guide(description: "The business that was paid, as printed, without its store number or address")
    var merchant: String?
    @Guide(description: "The date and time of the purchase, copied exactly as printed")
    var date: String?
    @Guide(description: "Everything bought", .maximumCount(60))
    var items: [Line]
    @Guide(description: "Tax, tip, fees, and discounts added to or taken off the items", .maximumCount(12))
    var charges: [Line]
    @Guide(description: "The number of the row that prints the final amount charged, after tax and tip")
    var totalRow: Int?

    @Generable
    nonisolated struct Line: Sendable {
        @Guide(description: "The name as printed, without product codes or prices")
        var name: String
        @Guide(description: "The number of the row that prints its price")
        var priceRow: Int
    }
}

/// A line of text and where it sits on the receipt, in Vision's normalized coordinates (origin bottom-left).
nonisolated struct TextLine: Sendable {
    var text: String
    var box: CGRect
}

nonisolated enum ReceiptReader {
    /// Reads one receipt's pages on the device and pulls out the merchant, the full amount charged, and the date.
    static func read(_ pages: [UIImage]) async -> ReceiptScan {
        let lines = await Task.detached(priority: .userInitiated) {
            var lines: [TextLine] = []
            for (index, page) in pages.enumerated() {
                guard let cgImage = page.cgImage else { continue }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: CGImagePropertyOrientation(page.imageOrientation))
                try? handler.perform([request])
                let found = request.results ?? []
                let rise = rise(of: found)
                // Stack each page below the one before it, so the pages read as one long receipt.
                lines += found.compactMap { observation in
                    observation.topCandidates(1).first.map {
                        let box = observation.boundingBox
                        return TextLine(text: $0.string, box: box.offsetBy(dx: 0, dy: -rise(box.midY) * (box.midX - 0.5) - CGFloat(index)))
                    }
                }
            }
            return lines
        }.value
        return parse(lines, reading: await reading(of: rows(from: lines)))
    }

    /// How steeply a page's rows rise to the right at each height. A tilted or curled receipt would otherwise put a price
    /// level with the name above or below its own. The rise changes down a curled page, so this fits a line through
    /// the slopes of its text. Wide text shows its slope best and counts most; narrow text, such as a price, is left out.
    private static func rise(of found: [VNRecognizedTextObservation]) -> (CGFloat) -> CGFloat {
        let slopes = found.compactMap { text -> (y: CGFloat, slope: CGFloat, weight: CGFloat)? in
            let width = text.topRight.x - text.topLeft.x
            let slope = (text.topRight.y - text.topLeft.y + text.bottomRight.y - text.bottomLeft.y) / 2 / width
            // Text printed sideways or upside down says nothing about the rows.
            return width > 0.2 && abs(slope) < 0.2 ? (text.boundingBox.midY, slope, width * width) : nil
        }
        let weight = slopes.reduce(0) { $0 + $1.weight }
        guard weight > 0 else { return { _ in 0 } }
        let y = slopes.reduce(0) { $0 + $1.y * $1.weight } / weight
        let slope = slopes.reduce(0) { $0 + $1.slope * $1.weight } / weight
        let spread = slopes.reduce(0) { $0 + ($1.y - y) * ($1.y - y) * $1.weight }
        let change = spread > 0 ? slopes.reduce(0) { $0 + ($1.y - y) * ($1.slope - slope) * $1.weight } / spread : 0
        return { slope + change * ($0 - y) }
    }

    /// Asks the on-device model what is on the receipt. Nil when the iPhone doesn't have the model,
    /// or when it fails, such as on a receipt too long for it.
    private static func reading(of rows: [String]) async -> ReceiptReading? {
        guard !rows.isEmpty, SystemLanguageModel.default.isAvailable else { return nil }
        let session = LanguageModelSession(instructions: """
            You read receipts. You get the text of one receipt, or of an email with a receipt, as numbered rows.
            Copy names and dates exactly as printed, and leave out anything that isn't there.
            Subtotals, payments, cash, and change are neither items nor charges. Neither is tax already included in the prices.
            In an email, the merchant is the business that was paid, not the person who forwarded it or the payment service that sent it.
            The date is when the purchase was made, not a delivery, travel, renewal, or due date.
            """)
        let numbered = rows.enumerated().map { "\($0.offset + 1): \($0.element)" }.joined(separator: "\n")
        return try? await session.respond(to: numbered, generating: ReceiptReading.self, options: GenerationOptions(samplingMode: .greedy)).content
    }

    /// Reads the receipt from its text by rule, then prefers each part of the model's `reading` that the text bears out.
    static func parse(_ lines: [TextLine], reading: ReceiptReading? = nil, now: Date = .now) -> ReceiptScan {
        let rows = rows(from: lines)
        // An email's header names the sender and when it was sent; the receipt is the body below it.
        let email = email(in: rows)
        let body = email?.body ?? rows
        let sender = isAmazon(rows) ? "Amazon" : email.flatMap { merchant(fromSender: $0.sender, subject: $0.subject) }.flatMap(merchantName)
        let sent = email?.sent.flatMap { date(in: [$0], now: now) }
        // The sent date stands for the purchase unless the body names an earlier day, as Apple's monthly receipts do.
        let purchased = email == nil ? nil : purchaseDate(in: body, now: now)
        let date = if let purchased, let sent, Calendar.current.startOfDay(for: purchased) < Calendar.current.startOfDay(for: sent) { purchased } else { sent ?? purchased ?? date(in: body, now: now) }
        let (items, charges) = items(in: body, email: email != nil)
        var scan = ReceiptScan(merchant: sender ?? merchant(in: body), amount: total(in: body, email: email != nil), date: date, items: items, charges: charges)
        guard let reading else { return scan }
        if let name = reading.merchant, isPrinted(name, in: rows), !matches(pickupNumber, name), let name = merchantName(name) { scan.merchant = name }
        if let text = reading.date, text.split(separator: " ").allSatisfy({ isPrinted(String($0), in: rows) }), let date = self.date(in: [text], now: now) { scan.date = date }
        // A subtotal also equals its items, so a larger labeled total means the model stopped short of the full amount.
        if let numbers = numbers(from: reading, in: rows), numbers.amount >= charged(in: body, email: email != nil)?.amount ?? 0 {
            (scan.amount, scan.items, scan.charges) = numbers
        }
        return scan
    }

    // MARK: Model

    /// Whether the receipt has this text, ignoring case, accents, spaces, and punctuation: "Walmart" is in "WAL-MART #5612".
    private static func isPrinted(_ text: String, in rows: [String]) -> Bool {
        func plain(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber } }
        let text = plain(text)
        return text.isEmpty || plain(rows.joined()).contains(text)
    }

    /// The amounts printed on the rows the model chose. Nil unless the items and charges add up to the total.
    private static func numbers(from reading: ReceiptReading, in rows: [String]) -> (amount: Decimal, items: [LineItem], charges: [LineItem])? {
        func price(at row: Int) -> Decimal? { rows.indices.contains(row - 1) ? self.price(in: rows[row - 1])?.amount : nil }
        func lines(_ lines: [ReceiptReading.Line]) -> [LineItem] {
            lines.compactMap { line in price(at: line.priceRow).map { LineItem(name: fixingCase(line.name), amount: $0) } }
        }
        guard let total = reading.totalRow.flatMap(price(at:)) else { return nil }
        let items = lines(reading.items.map { line in
            let addOns = addOns(below: line.priceRow - 1, in: rows)
            var name = line.name
            // The model may have put the add-ons in the name already, on the same line.
            if let first = addOns.first {
                let inName = #"(?s)\s*\+\s*\#(NSRegularExpression.escapedPattern(for: String(first.dropFirst(2)))).*$"#
                name = name.replacingOccurrences(of: inName, with: "", options: [.regularExpression, .caseInsensitive])
            }
            return .init(name: ([name] + addOns).joined(separator: addOnLine), priceRow: line.priceRow)
        })
        let charges = lines(reading.charges).map { line in
            // A discount printed without a minus still lowers the total.
            line.amount > 0 && matches(discountWord, line.name) ? LineItem(name: line.name, amount: -line.amount) : line
        }
        return (items + charges).reduce(0) { $0 + $1.amount } == total ? (total, items, charges) : nil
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
    private static let notTotal = ["subtotal", "sub total", "sub-total", "total tax", "tax total", "total savings", "you saved", "total items", "items total", "total qty", "items sold", "number of items"]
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

    /// The row labeled with the full amount charged. A receipt may show a total before and after tip; the larger one is what was charged.
    private static func charged(in rows: [String], email: Bool) -> (label: Int, amount: Decimal)? {
        rows.indices.filter { isTotal(rows[$0]) }
            .compactMap { i in amount(forTotalAt: i, in: rows, email: email).map { (label: i, amount: $0.amount) } }
            .max { $0.amount < $1.amount }
    }

    static func total(in rows: [String], email: Bool = false) -> Decimal? {
        if let charged = charged(in: rows, email: email) { return charged.amount }
        return rows
            .filter { row in !notCharged.contains(where: row.lowercased().contains) }
            .flatMap(amounts(in:))
            .max()
    }

    // MARK: Items

    /// Items end where the subtotal, tax, or total begins. Word boundaries keep "Taxi" an item.
    private static let itemsEnd = try! NSRegularExpression(pattern: #"\b(sub[ -]?total|tax|total|amount (due|paid|charged)|balance due)\b"#, options: .caseInsensitive)
    private static let notItem = ["visa", "amex", "mastercard", "discover", "debit", "credit", "card", "cash", "change", "tendered", "balance"]

    /// Tax, tip, fees, and discounts. Rows that name them are charges wherever they are printed, but "Room Service" is an item.
    private static let chargeWord = #"(?<![-\w])(tax(es)?|vat|gst|hst|tips?|gratuity|fees?|surcharge|delivery|shipping|handling|discounts?|coupons?|promo(tion)?s?)\b|^\W*service\b"#
    private static let discountWord = #"\b(discounts?|coupons?|promo(tion)?s?)\b"#

    private static func isSummary(_ row: String) -> Bool { itemsEnd.firstMatch(in: row, range: NSRange(location: 0, length: (row as NSString).length)) != nil }

    /// Each row above the totals that has a name and a price, such as "Latte 5.75", and the charges, such as "Tip 2.00",
    /// among the items or between them and the amount charged.
    /// Emails that put the total first list the items below it instead, such as "Trip Fare $6.90".
    static func items(in rows: [String], email: Bool = false) -> (items: [LineItem], charges: [LineItem]) {
        if isAmazon(rows) {
            let items = amazonItems(in: rows)
            // Its order summary, such as "Estimated tax: $7.88", without the item rows: "1 of: Shipping Tape $5.99".
            if !items.isEmpty { return (items, lines(in: rows.filter { !matches(#"^\W*\d+ of:?\s"#, $0) }[...]).charges) }
        }
        // A note such as "Tax included in prices" has no amount of its own, so the items go on past it.
        let first = rows.indices.first { i in
            isSummary(rows[i]) && (isTotal(rows[i]) || !amounts(in: rows[i]).isEmpty || (i + 1 < rows.count && !amounts(in: rows[i + 1]).isEmpty && item(rows[i + 1]) == nil))
        } ?? rows.count
        var end = first
        // A total printed above its label is not an item.
        if end < rows.count, isTotal(rows[end]), let label = amount(forTotalAt: end, in: rows, email: email), label.row < end { end = label.row }
        var above = lines(in: rows[..<end])
        let charged = charged(in: rows, email: email)?.label ?? rows.count
        let summary = first < charged ? lines(in: rows[first..<charged], summary: true).charges : []
        // A subtotal can go by another name, such as In-N-Out's "COUNTER-Eat In 20.40". It repeats the sum of the rows above it,
        // and only without it do the rest add up to the total, unlike a second item at the same price.
        let rest = (above.items.dropLast() + above.charges).reduce(Decimal(0)) { $0 + $1.amount }
        if above.items.last?.amount == rest, summary.reduce(rest, { $0 + $1.amount }) == total(in: rows, email: email) { above.items.removeLast() }
        guard above.items.isEmpty && above.charges.isEmpty, email, first < rows.count else { return (above.items, above.charges + summary) }
        // Below the total, skip the subtotal and total rows; the items and charges cannot add up to more than the total.
        let below = lines(in: rows[(first + 1)...])
        let sum = (below.items + below.charges).reduce(Decimal(0)) { $0 + $1.amount }
        return total(in: rows, email: true).map { sum <= $0 } ?? true ? below : ([], [])
    }

    /// The items and charges on `rows`, in order. Subtotals, totals, and other summary rows are neither.
    /// Between the subtotal and the amount charged, every priced row is a charge, such as a "Bottle Deposit".
    private static func lines(in rows: ArraySlice<String>, summary: Bool = false) -> (items: [LineItem], charges: [LineItem]) {
        // A charge whose amount reads as the row below it: "Tip" over "2.00".
        var joined: [String] = []
        for row in rows {
            if let last = joined.last, amounts(in: last).isEmpty, matches(chargeWord, last), !amounts(in: row).isEmpty, !row.contains(where: \.isLetter) {
                joined[joined.count - 1] = "\(last) \(row)"
            } else {
                joined.append(row)
            }
        }
        var items: [LineItem] = [], charges: [(row: String, line: LineItem)] = []
        for (index, row) in joined.enumerated() where !isTotal(row) && !matches(#"\bsub[ -]?total\b"#, row) {
            guard var line = item(row) else { continue }
            let named = line.amount < 0 || matches(chargeWord, row)
            if named || (summary && !matches(#"\b(saved|savings)\b"#, row)) {
                // "Sales tax included 0.91" tells what the prices already hold.
                if matches(#"\bincl(\.|uded|udes|uding|usive)?\b"#, row) { continue }
                // "TAX 1 10.250 %" or "T = IL TAX 10.2500 on $5.99" is named for its kind: "Tax".
                if line.name.contains(where: { $0.isNumber || $0 == "=" }), let word = row.range(of: chargeWord, options: [.regularExpression, .caseInsensitive]) {
                    line.name = row[word].trimmingCharacters(in: .whitespaces).capitalized
                }
                // A discount printed without a minus still lowers the total.
                if line.amount > 0, matches(discountWord, row) { line.amount = -line.amount }
                charges.append((row, line))
            } else if !isSummary(row) {
                line.name = ([line.name] + addOns(below: index, in: joined)).joined(separator: addOnLine)
                items.append(line)
            }
        }
        // A "Total Tax" row adds up the tax rows beside it, so it stands for them.
        let taxTotal = #"\b(total tax|tax total)\b"#
        if charges.contains(where: { matches(taxTotal, $0.row) }) {
            charges.removeAll { matches(#"\btax(es)?\b"#, $0.row) && !matches(taxTotal, $0.row) }
        }
        return (items, charges.map(\.line))
    }

    /// Starts an add-on's line in its item's name, indented past the quantity as on a receipt.
    private static let addOnLine = "\n    "

    /// The add-ons without a price printed right under an item, such as "+ Onion", which its name lists on lines of their own.
    /// One with a price is an item of its own.
    private static func addOns(below row: Int, in rows: [String]) -> [String] {
        guard rows.indices.contains(row) else { return [] }
        return rows[(row + 1)...].prefix { matches(#"^\s*\+\s*[a-z]"#, $0) && price(in: $0) == nil }
            .map { "+ " + fixingCase($0.trimmingCharacters(in: CharacterSet(charactersIn: "+").union(.whitespaces))) }
    }

    /// Codes stores print beside a price for sales tax, food stamps, or FSA and HSA eligibility,
    /// such as Walmart's "F 3.48 N" or Target's "NF $3.19".
    private static let flagCode = #"(?:[ABEFHKNORSTXY]|KF|NF|NT|TX|FS|FSA|HSA)"#
    /// A UPC or store item number, which can carry a flag without a space: "007874235187" or "000000004011KF".
    private static let productCode = #"\b\d{6,}[A-Z]{0,2}\b"#
    /// The words of a weight or deal printed under an item, such as "2.36 lb @ 1 lb /0.58" or "3 AT 1 FOR 0.98".
    private static let unitWords = #"(?i)\b(lbs?|kgs?|oz|ea|each|at|for|qty)\b"#

    /// The last amount on a row, and where it is.
    private static func price(in row: String) -> (amount: Decimal, range: NSRange)? {
        let ns = row as NSString
        guard let match = amountPattern.matches(in: row, range: NSRange(location: 0, length: ns.length)).last,
              let price = amounts(in: ns.substring(with: match.range)).first else { return nil }
        // A discount prints a minus beside its price: "-2.00", "$-2.00", or Walmart's "1.00-X".
        let discount = ns.substring(from: NSMaxRange(match.range)).hasPrefix("-")
            || ns.substring(to: match.range.location).range(of: #"(?:^|\s)(?:-[$€£¥]?|[$€£¥]-)$"#, options: .regularExpression) != nil
        return (discount ? -price : price, match.range)
    }

    private static func item(_ row: String) -> LineItem? {
        let ns = row as NSString
        guard let price = price(in: row), !notItem.contains(where: row.lowercased().contains) else { return nil }
        var before = ns.substring(to: price.range.location)
        var after = ns.substring(from: NSMaxRange(price.range))
        // Flags after the price are never part of the name.
        after = after.replacingOccurrences(of: #"^-?(?:\s*(?:\#(flagCode)\b|\*+))*"#, with: "", options: .regularExpression)
        // Stores that print a product code, as Walmart, Target, and Costco do, print a flag before the price, and Costco one before the code.
        let coded = before.range(of: productCode, options: .regularExpression) != nil
        before = before
            .replacingOccurrences(of: #"^\s*[A-Z]\s+(?=\d{6,})"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: productCode, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥-").union(.whitespaces))
        if coded { before = before.replacingOccurrences(of: #"\s+\#(flagCode)$"#, with: "", options: .regularExpression) }
        let text = "\(before) \(after)"
        let name = amountPattern
            .stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥:-*@").union(.whitespaces))
        // A weight or deal row under an item has no name of its own.
        guard name.replacingOccurrences(of: unitWords, with: "", options: .regularExpression).filter(\.isLetter).count >= 2 else { return nil }
        return LineItem(name: fixingCase(name), amount: price.amount)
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

    private static let notMerchant = ["receipt", "welcome", "thank", "invoice", "order", "www", "http", "tel", "phone", "date"]

    /// Amazon's order pages often show its name only beside the order number, or not at all,
    /// so its order number format, such as "113-4829105-7730216" or "D01-…" for digital orders, identifies it.
    private static let amazonOrder = try! NSRegularExpression(pattern: #"\bamazon\.[a-z.]+ order\b|\b(\d{3}|D\d{2})-\d{7}-\d{7}\b"#, options: .caseInsensitive)

    private static func isAmazon(_ rows: [String]) -> Bool {
        rows.contains { amazonOrder.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil }
    }

    /// Rows at the top that describe the store rather than name it: its street, city, staff, or register.
    private static let storeDetails = #"(?i)^\W*\d+\s.*\b(st|street|ave|avenue|rd|road|blvd|boulevard|dr|drive|ln|lane|way|hwy|highway|pkwy|parkway|ct|court|pl|place|plaza|ste|suite)\b|\b[a-z]{2},?\s+\d{5}(-\d{4})?\b|^\W*(manager|mgr|cashier|server|host|register|terminal|guest)\b|\b(st|op|te|tr|tc)\s?#"#
    /// The number called when an order is ready, which can be printed above the store's name: "YOUR GUEST NUMBER IS".
    private static let pickupNumber = #"\b(guest|order|ticket|table|check|customer|pick-?up) (number|no\b|#)"#
    /// "Welcome to Lou Malnati's" or "Thank you for shopping at Kroger".
    private static let welcome = #"(?i)^\W*(?:welcome to|thanks? (?:you )?for (?:shopping|visiting|dining|eating|choosing)(?: at| with)?)\s+(.+?)[\s!.]*$"#

    /// Chains by the ways their receipts and emails write their name, and the name a bank shows for the charge.
    private static let chains: [(pattern: String, name: String)] = [
        (#"\bwal[ -]?mart\b|\bwm supercenter\b"#, "Walmart"), (#"\bsam'?s club\b"#, "Sam's Club"), (#"\btarget\b"#, "Target"),
        (#"\bcostco\b"#, "Costco"), (#"\bkroger\b"#, "Kroger"), (#"\bwalgreens?\b"#, "Walgreens"), (#"\bcvs\b"#, "CVS"),
        (#"\bhome depot\b"#, "The Home Depot"), (#"\blowe'?s\b"#, "Lowe's"), (#"\bbest ?buy\b"#, "Best Buy"),
        (#"\bwhole ?foods\b"#, "Whole Foods"), (#"\btrader joe'?s\b"#, "Trader Joe's"), (#"\baldi\b"#, "Aldi"),
        (#"\bsafeway\b"#, "Safeway"), (#"\bpublix\b"#, "Publix"), (#"\bh-e-b\b"#, "H-E-B"), (#"\bmeijer\b"#, "Meijer"),
        (#"\bwegmans\b"#, "Wegmans"), (#"\bjewel[ -]?osco\b"#, "Jewel-Osco"), (#"\bdollar general\b"#, "Dollar General"),
        (#"\bdollar tree\b"#, "Dollar Tree"), (#"\bstarbucks\b"#, "Starbucks"), (#"\bmc ?donald'?s\b"#, "McDonald's"),
        (#"\bchick-?fil-?a\b"#, "Chick-fil-A"), (#"\bchipotle\b"#, "Chipotle"), (#"\bdunkin\b"#, "Dunkin'"),
        (#"\b7-?eleven\b"#, "7-Eleven"), (#"\bikea\b"#, "IKEA"), (#"\boffice ?depot\b"#, "Office Depot"),
        (#"\bin-?n-?out\b"#, "In-N-Out Burger"),
    ]
    /// Slogans that name the store when its logo doesn't read as text, wherever they are printed.
    private static let slogans: [(pattern: String, name: String)] = [
        (#"\bsave money\W+live better\b"#, "Walmart"), (#"\bexpect more\W+pay less\b"#, "Target"),
        (#"\bmore saving\W+more doing\b"#, "The Home Depot"), (#"\bcorner of happy (?:&|and) healthy\b"#, "Walgreens"),
    ]

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The store, named as a bank shows its charges: "Walmart", not its slogan, address, or store number.
    static func merchant(in rows: [String]) -> String? {
        if isAmazon(rows) { return "Amazon" }
        if let slogan = slogans.first(where: { slogan in rows.contains { matches(slogan.pattern, $0) } }) { return slogan.name }
        // Items can name other brands, so only rows without a price count, and the first that names a store wins:
        // a chain in "123 Target Way" or "CHIPOTLE TORTILLA CHIPS" is not the merchant.
        let header = rows.prefix(8).filter { amounts(in: $0).isEmpty }
        for row in rows {
            if let found = row.range(of: welcome, options: .regularExpression),
               let name = merchantName(row[found].replacingOccurrences(of: welcome, with: "$1", options: .regularExpression)) { return name }
        }
        for row in header {
            let trimmed = row.trimmingCharacters(in: .whitespacesAndNewlines)
            let letters = trimmed.filter(\.isLetter).count
            guard letters >= 3, letters * 2 >= trimmed.count, !matches(storeDetails, trimmed), !matches(pickupNumber, trimmed) else { continue }
            guard !notMerchant.contains(where: trimmed.lowercased().contains) else { continue }
            if let name = merchantName(trimmed) { return name }
        }
        return nil
    }

    /// The name a bank shows for a charge: "WAL-MART SUPERCENTER #5612" is Walmart,
    /// "JOE'S PIZZA #3" is Joe's Pizza, and "Blue Bottle Coffee, Inc." is Blue Bottle Coffee.
    static func merchantName(_ text: String) -> String? {
        if let chain = chains.first(where: { matches($0.pattern, text) }) { return chain.name }
        var name = text
        for (pattern, replacement) in [
            (#"(?i)\s*(?:#|\bstore\b|\bno\.)\s*#?\s*\d+.*$"#, ""),  // A store number and what follows it.
            (#"\s+[-–—|]\s+.*$"#, ""),  // A location: "Pret A Manger - Fleet St".
            (#"(?i)\.(?:com|net|org|co|io)$"#, ""),
            (#"\s+\d{3,}$"#, ""),
        ] { name = name.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression) }
        while let legal = name.range(of: #"(?i),?\s+(?:inc|llc|l\.l\.c|ltd|limited|corp|corporation|gmbh|plc)\.?$"#, options: .regularExpression) {
            name.removeSubrange(legal)
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: ",.-|#*").union(.whitespaces))
        guard name.filter(\.isLetter).count >= 2 else { return nil }
        return name == name.uppercased() ? titleCased(name) : fixingCase(name)
    }

    /// "JOE'S PIZZA" as "Joe's Pizza", and "B&H PHOTO" as "B&H Photo".
    static func titleCased(_ text: String) -> String {
        let letters = Array(text.lowercased())
        return letters.indices.map { i in
            let c = letters[i]
            guard c.isLetter, i == 0 || !letters[i - 1].isLetter else { return String(c) }
            // A possessive "'s" stays lowercase, unlike the name in "O'Reilly".
            let possessive = i > 1 && "'’".contains(letters[i - 1]) && letters[i - 2].isLetter && (i + 1 == letters.count || !letters[i + 1].isLetter)
            return possessive ? String(c) : c.uppercased()
        }.joined()
    }
}
