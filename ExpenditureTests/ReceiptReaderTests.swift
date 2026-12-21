import CoreGraphics
import Foundation
import Testing
@testable import Expenditure

struct ReceiptReaderTests {
    /// Lays out rows top to bottom the way Vision reports them; "|" splits a row into left and right pieces.
    private func lines(_ rows: [String]) -> [TextLine] {
        rows.enumerated().flatMap { index, row -> [TextLine] in
            let y = 1 - CGFloat(index + 1) * 0.04
            let parts = row.components(separatedBy: "|")
            return parts.enumerated().map { i, part in
                TextLine(text: part, box: CGRect(x: CGFloat(i) * 0.6, y: y, width: 0.3, height: 0.02))
            }
        }.shuffled()
    }

    private let now = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 21))!

    @Test func takesAmountChargedAfterTipOverEarlierTotal() {
        let scan = ReceiptReader.parse(lines([
            "BLUE BOTTLE COFFEE", "300 Webster St", "12/14/2026 08:42 AM",
            "Latte|5.75", "Subtotal|10.25", "Tax|0.95", "Total|11.20", "Tip|2.00", "Total Charged|13.20",
        ]), now: now)
        #expect(scan.amount == Decimal(string: "13.20"))
        #expect(scan.merchant == "Blue Bottle Coffee")
        #expect(scan.date.map { Calendar.current.component(.day, from: $0) } == 14)
    }

    @Test func ignoresSubtotalAndReadsThousands() {
        let scan = ReceiptReader.parse(lines([
            "Date: 12/10/2026", "THE FRENCH LAUNDRY", "Subtotal|950.00", "Service|190.00", "TOTAL|1,226.69",
        ]), now: now)
        #expect(scan.amount == Decimal(string: "1226.69"))
        #expect(scan.merchant == "The French Laundry")
    }

    @Test func amountOnTheLineBelowItsLabel() {
        let scan = ReceiptReader.parse(lines(["Cafe Nero", "Amount due", "€ 7,40"]), now: now)
        #expect(scan.amount == Decimal(string: "7.40"))
    }

    @Test func withoutATotalSkipsCashTendered() {
        let scan = ReceiptReader.parse(lines(["Corner Shop", "Milk|3.20", "Bread|4.10", "Cash|20.00", "Change|12.70"]), now: now)
        #expect(scan.amount == Decimal(string: "4.10"))
    }

    @Test func itemsStopAtSubtotalAndSkipPaymentLines() {
        let scan = ReceiptReader.parse(lines([
            "THE FRENCH LAUNDRY", "6640 Washington St", "Date: 12/10/2026",
            "Tasting Menu x2|650.00", "Taxi voucher|$12.00", "Wine Pairing|300.00",
            "Sales Tax|86.69", "Service|190.00", "TOTAL|1,226.69", "VISA ****1009|1,226.69",
        ]), now: now)
        #expect(scan.items.map(\.name) == ["Tasting Menu x2", "Taxi voucher", "Wine Pairing"])
        #expect(scan.items.map(\.amount) == [650, 12, 300].map { Decimal($0) })
    }

    @Test func garbledCapitalsAreRecasedButBrandNamesKept() {
        let scan = ReceiptReader.parse(lines(["Yellow CaB CoMPany", "Fare|38.40", "ToLLs|6.50", "iPhone CoFFee case|12.00", "McLaren model|9.00", "Amount Paid|65.90"]), now: now)
        #expect(scan.merchant == "Yellow CaB Company")
        #expect(scan.items.map(\.name) == ["Fare", "Tolls", "iPhone Coffee case", "McLaren model"])
    }

    @Test func amountsIgnoreDatesAndQuantities() {
        #expect(ReceiptReader.amounts(in: "12.05.2026 Qty 2 x 125.00") == [Decimal(string: "125.00")!])
        #expect(ReceiptReader.amounts(in: "1.234,56") == [Decimal(string: "1234.56")!])
    }

    @Test func futureDatesAreNotTheReceiptDate() {
        let scan = ReceiptReader.parse(lines(["Hotel", "Checkout 03/02/2027", "Stay 12/18/2026"]), now: now)
        #expect(scan.date.map { Calendar.current.component(.month, from: $0) } == 12)
    }
}
