import Foundation
import SwiftData

@Model
final class Receipt {
    var merchant: String = ""
    /// The full amount charged. Zero means it still needs an amount.
    var amount: Decimal = 0
    var date: Date = Date.now
    var note: String = ""
    /// The first page, or the only one.
    @Attribute(.externalStorage) var imageData: Data?
    /// The pages after the first, when the receipt came from a longer PDF.
    var laterPages: [Data] = []
    /// The photo, scan, or PDF as it was added, before cropping and cleaning. Nil for receipts added before originals were kept.
    @Attribute(.externalStorage) var original: Data?
    var createdAt: Date = Date.now
    var invoice: Invoice?
    var items: [LineItem] = []
    /// Tax, tip, fees, and discounts, listed after the items. Items and charges add up to the amount.
    var charges: [LineItem] = []

    init(merchant: String = "", amount: Decimal = 0, date: Date = .now, note: String = "", pages: [Data] = [], original: Data? = nil, items: [LineItem] = [], charges: [LineItem] = []) {
        self.merchant = merchant
        self.amount = amount
        self.date = date
        self.note = note
        self.imageData = pages.first
        self.laterPages = Array(pages.dropFirst())
        self.original = original
        self.items = items
        self.charges = charges
    }

    /// Every page image, in order.
    var pages: [Data] { [imageData].compactMap { $0 } + laterPages }

    var displayMerchant: String { merchant.isEmpty ? "Receipt" : merchant }
}

/// One purchased item on a receipt, such as "Latte 5.75", or a charge such as "Tip 2.00". A discount is negative.
nonisolated struct LineItem: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var amount: Decimal
}

/// A named group of receipts billed to one person or company.
@Model
final class Invoice {
    var number: String = ""
    /// What you call it. Empty until you rename it.
    var name: String = ""
    var createdAt: Date = Date.now
    var billTo: String = ""
    var paidAt: Date?
    @Relationship(deleteRule: .nullify, inverse: \Receipt.invoice)
    var receipts: [Receipt] = []

    init(number: String, billTo: String, receipts: [Receipt]) {
        self.number = number
        self.billTo = billTo
        self.receipts = receipts
    }

    /// The name, or the number until it has one.
    var title: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? number : trimmed
    }

    var total: Decimal { receipts.reduce(0) { $0 + $1.amount } }

    var sortedReceipts: [Receipt] { receipts.sorted { $0.date < $1.date } }
}

extension Decimal {
    func money(_ code: String) -> String {
        formatted(.currency(code: code))
    }
}
