import Foundation
import SwiftData

@Model
final class Receipt {
    var merchant: String = ""
    /// The full amount charged. Zero means it still needs an amount.
    var amount: Decimal = 0
    var date: Date = Date.now
    var note: String = ""
    @Attribute(.externalStorage) var imageData: Data?
    var createdAt: Date = Date.now
    var invoice: Invoice?
    var items: [LineItem] = []

    init(merchant: String = "", amount: Decimal = 0, date: Date = .now, note: String = "", imageData: Data? = nil, items: [LineItem] = []) {
        self.merchant = merchant
        self.amount = amount
        self.date = date
        self.note = note
        self.imageData = imageData
        self.items = items
    }

    var displayMerchant: String { merchant.isEmpty ? "Receipt" : merchant }
}

/// One purchased item on a receipt, such as "Latte 5.75".
nonisolated struct LineItem: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var amount: Decimal
}

@Model
final class Invoice {
    var number: String = ""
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

    var total: Decimal { receipts.reduce(0) { $0 + $1.amount } }

    var sortedReceipts: [Receipt] { receipts.sorted { $0.date < $1.date } }
}

extension Decimal {
    func money(_ code: String) -> String {
        formatted(.currency(code: code))
    }
}
