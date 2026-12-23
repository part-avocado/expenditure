import CoreGraphics
import CoreTransferable
import Foundation
import ImageIO
import PDFKit
import SwiftData
import Testing
import UIKit
import UniformTypeIdentifiers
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

    private let now = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 23))!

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
        #expect(scan.charges.map(\.name) == ["Sales Tax", "Service"])
    }

    /// What text recognition reads off a Walmart receipt. Its logo often reads as text, its slogan sometimes, and neither at times.
    @Test(arguments: [["Walmart", "Save money. Live better."], ["Save money. Live better."], []])
    func walmartItemsLoseTheirCodesAndTaxFlags(top: [String]) {
        let scan = ReceiptReader.parse(lines(top + [
            "( 312 ) 555 - 0147", "MANAGER JOHN DOE", "1200 N STATE ST", "CHICAGO IL 60610", "ST# 05612 OP# 009012 TE# 12 TR# 04821",
            "GV 2% MILK|007874235187 F|3.48 N",
            "BANANAS|000000004011KF|1.37 N", "2.36 lb @ 1 lb /0.58",
            "GV WATER 24PK|007874201510 F|2.94 N", "3 AT 1 FOR 0.98",
            "TIDE PODS 42CT|003700087723|12.97 X",
            "EQ FEXOFENADINE|068113172409|8.88 S",
            "COUPON 23100|003700087723|1.00-X",
            "SUBTOTAL|28.64", "TAX 1   10.250 %|1.23", "TOTAL|29.87", "VISA TEND|29.87", "CHANGE DUE|0.00",
            "# ITEMS SOLD 6", "TC# 1234 5678 9012 3456 7890", "12/20/26   14:32:11",
        ]), now: now)
        // Without a logo or slogan, an address or the manager is no name for the charge.
        #expect(scan.merchant == (top.isEmpty ? nil : "Walmart"))
        #expect(scan.amount == Decimal(string: "29.87"))
        #expect(day(scan.date) == DateComponents(year: 2026, month: 12, day: 20))
        #expect(scan.items.map(\.name) == ["GV 2% MILK", "BANANAS", "GV WATER 24PK", "TIDE PODS 42CT", "EQ FEXOFENADINE"])
        #expect(scan.items.map(\.amount) == ["3.48", "1.37", "2.94", "12.97", "8.88"].map { Decimal(string: $0)! })
        // The coupon and the tax are charges, and with the items they add up to the total.
        #expect(scan.charges.map(\.name) == ["Coupon", "Tax"])
        #expect(scan.charges.map(\.amount) == ["-1.00", "1.23"].map { Decimal(string: $0)! })
        #expect((scan.items + scan.charges).reduce(0) { $0 + $1.amount } == scan.amount)
    }

    /// Target prints its flag before the price, and its bullseye logo doesn't read as text; its slogan at the bottom names it.
    @Test func targetIsNamedByItsSloganAndItsFlagsLeaveTheNames() {
        let scan = ReceiptReader.parse(lines([
            "CHICAGO STATE ST", "1 S State St", "Chicago, IL 60603", "312-279-3005", "12/21/2026 05:47 PM",
            "GROCERY", "212040115 GG GRADE A LRG EGGS|NF|$3.19", "288030115 GG BAGELS|NF|$2.49",
            "HEALTH AND BEAUTY", "071060317 UP&UP IBUPROFEN|T|$5.99",
            "SUBTOTAL|$11.67", "T = IL TAX 10.2500 on $5.99|$0.61", "TOTAL|$12.28", "VISA CHARGE|$12.28",
            "Expect More. Pay Less.",
        ]), now: now)
        #expect(scan.merchant == "Target")
        #expect(scan.amount == Decimal(string: "12.28"))
        #expect(scan.items.map(\.name) == ["GG GRADE A LRG EGGS", "GG BAGELS", "UP&UP IBUPROFEN"])
        #expect(scan.items.map(\.amount) == ["3.19", "2.49", "5.99"].map { Decimal(string: $0)! })
        #expect(scan.charges.map(\.name) == ["Tax"])
        #expect((scan.items + scan.charges).reduce(0) { $0 + $1.amount } == scan.amount)
    }

    /// Tax, tip, fees, and discounts are charges, counted once, and with the items they add up to the total.
    @Test(arguments: [
        (["Groceries|10.00", "Subtotal|10.00", "State Tax|0.60", "City Tax|0.40", "Total Tax|1.00", "Total|11.00"], ["Total Tax"]),
        (["Meal|10.00", "Subtotal|10.00", "Sales tax included|0.91", "Total|10.00"], []),
        (["Milk|3.00", "Subtotal|3.00", "Bottle Deposit|0.10", "You saved|1.50", "Total|3.10"], ["Bottle Deposit"]),
        (["Meal|10.00", "Subtotal|10.00", "Tax", "0.80", "Tip", "2.00", "Total|12.80"], ["Tax", "Tip"]),
        (["Order # 113-4829105-7730216", "1 of: Shipping Tape|$5.99", "Sold by: Example Seller LLC", "Item(s) Subtotal:|$5.99", "Estimated tax:|$0.48", "Grand Total:|$6.47"], ["Estimated tax"]),
    ])
    func chargesAreCountedOnceAndAddUpToTheTotal(rows: [String], charges: [String]) {
        let scan = ReceiptReader.parse(lines(["Corner Market"] + rows), now: now)
        #expect(scan.charges.map(\.name) == charges)
        #expect(scan.items.count == 1)
        #expect((scan.items + scan.charges).reduce(0) { $0 + $1.amount } == scan.amount)
    }

    /// The merchant is the name a bank shows for the charge, not a store number, legal name, address, or greeting.
    @Test(arguments: [
        (["WAL-MART SUPERCENTER #5612", "1200 N STATE ST"], "Walmart"),
        (["STARBUCKS STORE #12345", "100 N Michigan Ave"], "Starbucks"),
        (["CVS/pharmacy", "Store 8851"], "CVS"),
        (["NEIGHBORHOOD MARKET", "123 Target Way"], "Neighborhood Market"),
        (["Corner Grocery", "CHIPOTLE TORTILLA", "CHIPS|3.99"], "Corner Grocery"),
        (["JOE'S PIZZA #3", "1600 N Wells St"], "Joe's Pizza"),
        (["Blue Bottle Coffee, Inc.", "300 Webster St"], "Blue Bottle Coffee"),
        (["Tel 312-555-0147", "WELCOME TO LOU MALNATI'S!", "Server: Dana"], "Lou Malnati's"),
        (["2121 N CLYBOURN AVE", "Chicago, IL 60614", "Thank you for dining at Girl & the Goat"], "Girl & the Goat"),
        (["From: Walmart.com <help@walmart.com>", "Subject: Thanks for your order", "Date: December 18, 2026 at 10:02 AM", "To: alex.rivera@icloud.com"], "Walmart"),
        (["From: service@paypal.com", "Subject: Receipt for your payment to Netflix.com", "Date: December 18, 2026", "To: alex.rivera@icloud.com"], "Netflix"),
    ])
    func merchantIsTheNameOnTheBankStatement(top: [String], merchant: String) {
        let scan = ReceiptReader.parse(lines(top + ["Item|9.00", "Total|9.00"]), now: now)
        #expect(scan.merchant == merchant)
    }

    /// In-N-Out prints the guest number above its name, and its subtotal is named for where the order was placed.
    /// One item costs as much as the subtotal; two at the same price are still two items.
    @Test(arguments: [
        (["2 Dbl-Dbl|11.40", "+ Onion", "2 Fry|4.50", "2 Med Soft Drink|4.50", "COUNTER-Eat In|20.40", "TAX 8.25%|1.68", "Amount Due|$22.08"], ["2 Dbl-Dbl\n    + Onion", "2 Fry", "2 Med Soft Drink"]),
        (["1 Dbl-Dbl|5.70", "COUNTER-Eat In|5.70", "TAX 8.25%|0.47", "Amount Due|$6.17"], ["1 Dbl-Dbl"]),
        (["1 Fry|2.25", "1 Med Soft Drink|2.25", "TAX 8.25%|0.37", "Amount Due|$4.87"], ["1 Fry", "1 Med Soft Drink"]),
    ])
    func inNOutIsNamedBelowTheGuestNumberAndItsSubtotalIsNotAnItem(rows: [String], items: [String]) {
        let scan = ReceiptReader.parse(lines(["YOUR GUEST NUMBER IS", "86", "IN-N-OUT BURGER LANCASTER TX", "275 1 2089 1075"] + rows), now: now)
        #expect(scan.merchant == "In-N-Out Burger")
        #expect(scan.items.map(\.name) == items)
        #expect((scan.items + scan.charges).reduce(0) { $0 + $1.amount } == scan.amount)
    }

    /// Add-ons without a price go on their own indented lines under the item above them, whether the rules or the model read it; one with a price is its own item.
    @Test(arguments: [nil, "Burger", "Burger + Onion"])
    func addOnsWithoutAPriceAreLinesUnderTheirItem(nameFromTheModel: String?) {
        let rows = ["Corner Cafe", "Burger|5.00", "+ Onion", "+Pickles", "+ Cheese|0.50", "Fries|2.00", "Tax|0.50", "Total|8.00"]
        let reading = nameFromTheModel.map { name in
            ReceiptReading(
                merchant: nil, date: nil,
                items: [.init(name: name, priceRow: 2), .init(name: "+ Cheese", priceRow: 5), .init(name: "Fries", priceRow: 6)],
                charges: [.init(name: "Tax", priceRow: 7)], totalRow: 8
            )
        }
        let scan = ReceiptReader.parse(lines(rows), reading: reading, now: now)
        #expect(scan.items.map(\.name) == ["Burger\n    + Onion\n    + Pickles", "+ Cheese", "Fries"])
        #expect(scan.items.map(\.amount) == ["5.00", "0.50", "2.00"].map { Decimal(string: $0)! })
    }

    /// A receipt that curls away from the camera: its rows rise to the right at the top and level out toward the bottom,
    /// so the first prices sit nearly level with the names above their own.
    @MainActor @Test func pricesOnACurledReceiptStayWithTheirItems() async {
        let rows = [
            ("CORNER BURGER RESTAURANT", ""), ("1200 North Main Street", ""), ("Double Burger", "11.40"), ("Large Fries", "4.50"),
            ("Medium Soft Drink", "4.25"), ("Vanilla Shake", "3.10"), ("Subtotal", "23.25"), ("Sales Tax", "1.92"), ("Amount Due", "25.17"),
            ("Thank you for your visit today", ""), ("Questions? Call 800-555-0147", ""),
        ]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let page = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 1000), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1000, height: 1000))
            let font: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedSystemFont(ofSize: 36, weight: .regular)]
            for (index, row) in rows.enumerated() {
                context.cgContext.saveGState()
                context.cgContext.translateBy(x: 60, y: 120 + CGFloat(index) * 62)
                context.cgContext.rotate(by: -0.06 * (1 - CGFloat(index) / 10))
                (row.0 as NSString).draw(at: .zero, withAttributes: font)
                (row.1 as NSString).draw(at: CGPoint(x: 760, y: 0), withAttributes: font)
                context.cgContext.restoreGState()
            }
        }

        let scan = await ReceiptReader.read([page])

        #expect(scan.items.map(\.name) == ["Double Burger", "Large Fries", "Medium Soft Drink", "Vanilla Shake"])
        #expect(scan.items.map(\.amount) == ["11.40", "4.50", "4.25", "3.10"].map { Decimal(string: $0)! })
        #expect(scan.amount == Decimal(string: "25.17"))
    }

    @Test func aTaxNoteWithoutAnAmountDoesNotEndTheItems() {
        let scan = ReceiptReader.parse(lines(["Pret A Manger", "Flat White|3.45", "Tax included in prices", "Thank you", "Croissant|2.10", "Total|5.55"]), now: now)
        #expect(scan.items.map(\.name) == ["Flat White", "Croissant"])
        #expect(scan.amount == Decimal(string: "5.55"))
    }

    /// On paper, a missed total amount is not taken from the last item above its label.
    @Test func aPaperTotalWithoutItsAmountIsNotTheLastItem() {
        let scan = ReceiptReader.parse(lines(["Corner Cafe", "Latte|$3.00", "Sandwich|$8.00", "Total", "Thank you", "Visa|$11.00"]), now: now)
        #expect(scan.amount == Decimal(string: "11.00"))
        #expect(scan.items.map(\.name) == ["Latte", "Sandwich"])
    }

    @Test func aShopsContactAddressDoesNotMakeAPaperReceiptAnEmail() {
        let scan = ReceiptReader.parse(lines(["Joe's Coffee", "hello@joescoffee.com", "Date: December 20, 2026", "Latte|$3.20", "Total|$3.20"]), now: now)
        #expect(scan.merchant == "Joe's Coffee")
        #expect(scan.items.map(\.name) == ["Latte"])
    }

    @Test func garbledCapitalsAreRecasedButBrandNamesKept() {
        let scan = ReceiptReader.parse(lines(["Yellow CaB CoMPany", "Fare|38.40", "ToLLs|6.50", "iPhone CoFFee case|12.00", "McLaren model|9.00", "Amount Paid|65.90"]), now: now)
        #expect(scan.merchant == "Yellow CaB Company")
        #expect(scan.items.map(\.name) == ["Fare", "Tolls", "iPhone Coffee case", "McLaren model"])
    }

    @Test(arguments: [
        ["Final Details for Order #113-4829105-7730216", "Print this page for your records.", "Grand Total:|$86.37"],
        ["Your Orders", "Amazon.com order number:", "Grand Total:|$86.37"],
        ["Digital Order Summary", "Alex Rivera", "Order # D01-5550147-9034412", "Grand Total:|$86.37"],
    ])
    func amazonOrdersAreNamedAmazon(rows: [String]) {
        let scan = ReceiptReader.parse(lines(rows), now: now)
        #expect(scan.merchant == "Amazon")
        #expect(scan.amount == Decimal(string: "86.37"))
    }

    @Test func amazonItemsAreReadBelowTheOrderTotal() {
        let scan = ReceiptReader.parse(lines([
            "Final Details for Order #113-4829105-7730216", "Order Total: $106.35", "Shipped on December 4, 2026", "Items Ordered|Price",
            "1 of: SD Card Reader, 0.50 m Cable,|$54.99", "Space Gray", "Sold by: Example Seller LLC", "Condition: New",
            "2 of: Wireless Mouse|$21.74", "Sold by: Example Seller LLC", "Shipping Address:", "Alex Rivera",
            "Item(s) Subtotal:|$98.47", "Estimated tax:|$7.88", "Grand Total:|$106.35", "Visa ending in 1009: December 4, 2026:|$106.35",
        ]), now: now)
        #expect(scan.items.map(\.name) == ["SD Card Reader, 0.50 m Cable, Space Gray", "Wireless Mouse x2"])
        #expect(scan.items.map(\.amount) == ["54.99", "43.48"].map { Decimal(string: $0)! })
        #expect(scan.charges.map(\.name) == ["Estimated tax"])
        #expect(scan.amount == Decimal(string: "106.35"))
        #expect((scan.items + scan.charges).reduce(0) { $0 + $1.amount } == scan.amount)
    }

    @Test func amazonItemsWithThePriceBelowTheSeller() {
        let scan = ReceiptReader.parse(lines([
            "Order Summary", "Order placed November 18, 2026|Order # 112-5550147-9034412",
            "Alex Rivera|Item(s) Subtotal: $1,241.50", "Chicago, IL 60601|Grand Total: $1,340.82", "Delivered November 20", "Your package was left near the front door.",
            "Printer Paper,", "500 Sheets", "Sold by: Example Seller LLC", "Return or replace items: Eligible through January 31, 2027", "$41.50",
            "Standing Desk", "Sold by: Another Seller", "$1,200.00",
        ]), now: now)
        #expect(scan.items.map(\.name) == ["Printer Paper, 500 Sheets", "Standing Desk"])
        #expect(scan.items.map(\.amount) == ["41.50", "1200.00"].map { Decimal(string: $0)! })
    }

    @MainActor @Test func aPDFIsOneReceiptReadAcrossItsPages() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { pdf in
            for text in ["Corner Shop\n\nPaper 41.50", "Shipping 5.00\n\nGrand Total 46.50"] {
                pdf.beginPage()
                (text as NSString).draw(in: bounds.insetBy(dx: 54, dy: 54), withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
            }
        }
        let container = try ModelContainer(for: Receipt.self, Invoice.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))

        let invoice = Invoice(number: "INV-0001", billTo: "", receipts: [])
        container.mainContext.insert(invoice)

        let receipts = await ReceiptImporter.importReceipts(ReceiptImporter.receipts(fromFiles: [url]), into: container.mainContext, onto: invoice)

        #expect(invoice.receipts == receipts)

        #expect(receipts.count == 1)
        #expect(receipts.first?.pages.count == 2)
        #expect(try receipts.first?.original == Data(contentsOf: url))
        #expect(receipts.first?.merchant == "Corner Shop")
        #expect(receipts.first?.amount == Decimal(string: "46.50"))
        #expect(receipts.first?.items.map(\.name) == ["Paper"])
        #expect(receipts.first?.charges.map(\.name) == ["Shipping"])
    }

    @MainActor @Test func aPhotoKeepsItsFullSizeOriginalBesideTheSmallerCopy() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 1500, height: 3000), format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1500, height: 3000))
            ("Corner Shop\n\nTotal 9.00" as NSString).draw(at: CGPoint(x: 200, y: 300), withAttributes: [.font: UIFont.systemFont(ofSize: 90)])
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try photo.write(to: url)
        let container = try ModelContainer(for: Receipt.self, Invoice.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))

        let receipt = try #require(await ReceiptImporter.importReceipts(ReceiptImporter.receipts(fromFiles: [url]), into: container.mainContext).first)

        #expect(receipt.original == photo)
        #expect(receipt.pages.compactMap(UIImage.init(data:)).map(\.size) == [CGSize(width: 1000, height: 2000)])
    }

    /// A photo of an old receipt whose date doesn't read is dated when it was taken, not when it was imported.
    @MainActor @Test func aPhotoWithoutAReadableDateIsDatedWhenItWasTaken() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try photo(.jpeg, location: nil).write(to: url)
        let container = try ModelContainer(for: Receipt.self, Invoice.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))

        let receipt = try #require(await ReceiptImporter.importReceipts(ReceiptImporter.receipts(fromFiles: [url]), into: container.mainContext).first)

        #expect(receipt.date == Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8, minute: 42)))
    }

    /// Vision's document detector finds a photo's paper on its first run, then the dark table beside it on later runs.
    @MainActor @Test func everyPhotoInABatchIsCroppedToItsPaper() async throws {
        let photo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ExpenditureUITests/SampleReceipts/1-coffee-photo.jpg")
        let container = try ModelContainer(for: Receipt.self, Invoice.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))

        let receipts = await ReceiptImporter.importReceipts(ReceiptImporter.receipts(fromFiles: [photo, photo, photo]), into: container.mainContext)

        #expect(receipts.map(\.merchant) == Array(repeating: "Blue Bottle Coffee", count: 3))
        #expect(receipts.map(\.amount) == Array(repeating: Decimal(string: "13.20")!, count: 3))
    }

    @MainActor @Test func eachInvoicePDFHasItsOwnNamePayerAndReceipts() throws {
        let container = try ModelContainer(for: Receipt.self, Invoice.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 200)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 100, height: 200)) }
        let taxi = Receipt(merchant: "Yellow Cab", amount: 52, pages: [photo, photo], items: [LineItem(name: "Tolls", amount: 7)], charges: [LineItem(name: "Tip", amount: 8)])
        let dinner = Receipt(merchant: "French Laundry", amount: 900)
        let trip = Invoice(number: "INV-0001", billTo: "Globex", receipts: [taxi])
        let client = Invoice(number: "INV-0002", billTo: "Acme", receipts: [dinner])
        container.mainContext.insert(trip)
        container.mainContext.insert(client)
        trip.name = "NYC 12/14"

        let url = try InvoicePDF.write(trip, from: .init(name: "Alex", email: ""), currency: "USD")
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = try #require(PDFDocument(url: url))
        let text = try #require(pdf.string)
        #expect(url.lastPathComponent == "NYC 12-14 INV-0001.pdf")
        #expect(["NYC 12/14", "Globex", "Yellow Cab", "$52.00", "Tolls", "$7.00", "$8.00", "Total due"].allSatisfy(text.contains))
        // Charges follow the items.
        #expect(try #require(text.range(of: "Tolls")).upperBound <= #require(text.range(of: "Tip")).lowerBound)
        // The receipt's images are left out.
        #expect(pdf.pageCount == 1)
        #expect(!text.contains("attached"))
        #expect(!text.contains("Acme") && !text.contains("French Laundry"))

        // A long emoji name still fits in a file name.
        client.name = String(repeating: "👨‍👩‍👧‍👦", count: 60)
        let long = try InvoicePDF.write(client, from: .init(name: "", email: ""), currency: "USD")
        try FileManager.default.removeItem(at: long)

        // Moving a receipt moves its amount.
        dinner.invoice = trip
        #expect(trip.total == 952)
        #expect(client.total == 0)
    }

    @MainActor @Test(arguments: [UTType.jpeg, .heic, .png, .tiff])
    func sharingAnOriginalRemovesOnlyItsLocation(type: UTType) async throws {
        let original = try photo(type, location: [
            kCGImagePropertyGPSLatitude: 41.8781, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 87.6298, kCGImagePropertyGPSLongitudeRef: "W",
            kCGImagePropertyGPSAltitude: 181.5, kCGImagePropertyGPSAltitudeRef: 0,
            kCGImagePropertyGPSSpeed: 1.5, kCGImagePropertyGPSSpeedRef: "K",
            kCGImagePropertyGPSImgDirection: 212.25, kCGImagePropertyGPSImgDirectionRef: "T",
            kCGImagePropertyGPSDateStamp: "2026:12:14", kCGImagePropertyGPSHPositioningError: 4.5,
        ])
        // 41 degrees, 52 minutes as EXIF stores them, in either byte order.
        let coordinates = [Data([0, 0, 0, 41, 0, 0, 0, 1, 0, 0, 0, 52]), Data([41, 0, 0, 0, 1, 0, 0, 0, 52, 0, 0, 0])]
        try #require(properties(original)[kCGImagePropertyGPSDictionary] != nil)
        try #require(coordinates.contains { original.range(of: $0) != nil })

        let shared = try await share(original)

        let after = properties(shared)
        #expect(after[kCGImagePropertyGPSDictionary] == nil)
        #expect(shared.range(of: Data("GPSL".utf8)) == nil)
        #expect(!coordinates.contains { shared.range(of: $0) != nil })
        #expect(after[kCGImagePropertyOrientation] as? Int == 6)
        let tiff = after[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFModel] as? String == "iPhone 18 Pro")
        let exif = after[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:12:14 08:42:00")
        #expect(exif?[kCGImagePropertyExifLensModel] as? String == "Main Camera")
        #expect(try pixels(shared) == pixels(original))
    }

    /// Photo editors can store coordinates inside an IPTC location, apart from the camera's GPS tags.
    @MainActor @Test(arguments: [UTType.jpeg, .heic, .png, .tiff])
    func sharingAnOriginalRemovesCoordinatesInsideAnIPTCLocation(type: UTType) async throws {
        let xmp = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:Iptc4xmpExt="http://iptc.org/std/Iptc4xmpExt/2008-02-29/">
        <dc:source>Lunch</dc:source><Iptc4xmpExt:LocationCreated><rdf:Bag><rdf:li rdf:parseType="Resource">
        <exif:GPSLatitude>41,52.686N</exif:GPSLatitude><exif:GPSLongitude>87,37.788W</exif:GPSLongitude>
        </rdf:li></rdf:Bag></Iptc4xmpExt:LocationCreated></rdf:Description></rdf:RDF></x:xmpmeta>
        """
        let source = try #require(CGImageSourceCreateWithData(try photo(.png, location: nil) as CFData, nil))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImageAndMetadata(destination, try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), CGImageMetadataCreateFromXMPData(Data(xmp.utf8) as CFData), nil)
        try #require(CGImageDestinationFinalize(destination))
        let original = output as Data
        try #require(original.range(of: Data("52.686".utf8)) != nil)

        let shared = try await share(original)

        #expect(shared.range(of: Data("52.686".utf8)) == nil)
        #expect(shared.range(of: Data("37.788".utf8)) == nil)
        #expect(shared.range(of: Data("Lunch".utf8)) != nil)
        #expect(try pixels(shared) == pixels(original))
    }

    @MainActor @Test func sharingAnOriginalWithoutALocationKeepsItsExactBytes() async throws {
        let original = try photo(.jpeg, location: nil)
        #expect(try await share(original) == original)
    }

    private func photo(_ type: UTType, location: [CFString: Any]?) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 400), format: format).image { context in
            for i in 0..<200 {
                UIColor(hue: CGFloat(i % 17) / 17, saturation: 0.8, brightness: 0.9, alpha: 1).setFill()
                context.fill(CGRect(x: i * 37 % 300, y: i * 53 % 400, width: 40, height: 30))
            }
        }
        var metadata: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "iPhone 18 Pro"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:14 08:42:00", kCGImagePropertyExifLensModel: "Main Camera"],
            kCGImageDestinationLossyCompressionQuality: 0.8,
        ]
        metadata[kCGImagePropertyGPSDictionary] = location
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(image.cgImage), metadata as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// The file another app receives from Share Original.
    @MainActor private func share(_ original: Data) async throws -> Data {
        let provider = NSItemProvider()
        provider.register(OriginalFile(data: original, name: UUID().uuidString))
        return try await withCheckedThrowingContinuation { done in
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.data.identifier) { url, error in
                done.resume(with: Result { try Data(contentsOf: url ?? { throw error ?? CocoaError(.fileReadUnknown) }()) })
            }
        }
    }

    private func properties(_ data: Data) -> [CFString: Any] {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any] ?? [:]
    }

    private func pixels(_ data: Data) throws -> Data {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)?.dataProvider?.data) as Data
    }

    @Test func otherOrderNumbersAndAmazonPayAreNotAmazon() {
        let scan = ReceiptReader.parse(lines(["Corner Shop", "Order 113-482-7730216", "Tel 312-555-0147", "Paid with Amazon Pay", "Total|9.00"]), now: now)
        #expect(scan.merchant == "Corner Shop")
    }

    @Test func amountsIgnoreDatesAndQuantities() {
        #expect(ReceiptReader.amounts(in: "12.05.2026 Qty 2 x 125.00") == [Decimal(string: "125.00")!])
        #expect(ReceiptReader.amounts(in: "1.234,56") == [Decimal(string: "1234.56")!])
        #expect(ReceiptReader.amounts(in: "24.52 miles · 38.50 min · 11:46 am · 12.01 pm · 8.25% · ••••7058 · TX 75201 · $6.90") == [Decimal(string: "6.90")!])
    }

    private func day(_ date: Date?) -> DateComponents? {
        date.map { Calendar.current.dateComponents([.year, .month, .day], from: $0) }
    }

    /// What text recognition reads off a screenshot of a Tesla Robotaxi receipt in Apple Mail.
    @Test func mailScreenshotIsNamedForItsSenderAndReadsTheTotalAboveItsLabel() {
        let scan = ReceiptReader.parse(lines([
            "From: Tesla noreply@tesla.com", "Subject: Robotaxi Ride Receipt on December 22, 2026",
            "Date: Dec 22, 2026 at 12:02:01", "To: alex.rivera@icloud.com",
            "Thanks for the ride, Alex Rivera", "Trip Summary for December 22, 2026",
            "Trip Summary|$6.90", "1.8 mi - 14 min . YPV9869|Total",
            "9 Pickup|11:46 am", "2121 McKinney Ave, Dallas, TX 75201", "P Giant Eyeball|12:01 pm", "1601 Main St, Dallas, TX 75201",
            "Payment", "Trip Fare|$6.90", "Payment Method|(aPay) •..•7058",
            "Iif you have questions or concerns about your ride contact us.", "T=SLH", "2026 Tesla, Inc.", "Privacy & Legal|Careers",
        ]), now: now)
        #expect(scan.merchant == "Tesla")
        #expect(scan.amount == Decimal(string: "6.90"))
        #expect(day(scan.date) == DateComponents(year: 2026, month: 12, day: 22))
        #expect(scan.date.map { Calendar.current.component(.minute, from: $0) } == 2)
        #expect(scan.items.map(\.name) == ["Trip Fare"])
        #expect(scan.items.map(\.amount) == [Decimal(string: "6.90")!])
    }

    /// Gmail's Print puts the sender and date on one row, without labels, below the account owner and the subject.
    /// Text recognition can miss the small "1 message" row.
    @Test(arguments: [true, false])
    func gmailPrintoutIsNamedForTheSenderNotTheAccount(withMessageCount: Bool) {
        let scan = ReceiptReader.parse(lines([
            "M Gmail|Alex Rivera <alex.rivera@gmail.com>", "Your Tuesday evening trip with Uber", "1 message",
            "Uber Receipts <noreply@uber.com>|Tue, Dec 22, 2026 at 7:41 PM", "To: alex.rivera@gmail.com",
            "Total|$23.47", "December 22, 2026", "Thanks for riding, Alex",
            "Trip fare|$18.20", "Subtotal|$18.20", "Booking Fee|$3.27", "Tip|$2.00",
            "Payments", "Visa ••••1009|$23.47", "12/22/26 7:40 PM",
            "UberX|24.52 miles | 38.50 min", "7:12 PM|350 W Lake St, Chicago, IL 60606", "7:50 PM|1060 W Addison St, Chicago, IL 60613",
        ].filter { withMessageCount || $0 != "1 message" }), now: now)
        #expect(scan.merchant == "Uber")
        #expect(scan.amount == Decimal(string: "23.47"))
        #expect(day(scan.date) == DateComponents(year: 2026, month: 12, day: 22))
        #expect(scan.items.map(\.name) == ["Trip fare"])
        #expect(scan.charges.map(\.name) == ["Booking Fee", "Tip"])
        #expect((scan.items + scan.charges).map(\.amount) == ["18.20", "3.27", "2.00"].map { Decimal(string: $0)! })
    }

    /// Apple sends a subscription's receipt days after billing; the "DATE" column, not the sent date, is the purchase.
    @Test func appleReceiptTakesTheBilledDateOverTheSentDate() {
        let scan = ReceiptReader.parse(lines([
            "From: Apple <no_reply@email.apple.com>", "Subject: Your receipt from Apple.", "Date: December 22, 2026 at 3:14:07 AM PST", "To: Alex Rivera <alex.rivera@icloud.com>",
            "Receipt", "APPLE ACCOUNT|BILLED TO", "alex.rivera@icloud.com|Visa •••• 1009", "DATE|ORDER ID|DOCUMENT NO.", "Dec 20, 2026|MT4X2K9QLP|182736450912",
            "iCloud+ with 200 GB (Monthly)|$2.99", "Renews Jan 20, 2027", "Subtotal|$2.99", "Tax|$0.25", "TOTAL|$3.24",
        ]), now: now)
        #expect(scan.merchant == "Apple")
        #expect(scan.amount == Decimal(string: "3.24"))
        #expect(day(scan.date) == DateComponents(year: 2026, month: 12, day: 20))
        #expect(scan.items.map(\.name) == ["iCloud+ with 200 GB (Monthly)"])
        #expect(scan.charges.map(\.amount) == [Decimal(string: "0.25")!])
    }

    /// A forwarded receipt names the original sender and date, not the person who forwarded it;
    /// Square sends for the business, which the subject names.
    @Test func forwardedSquareReceiptIsNamedForTheBusiness() {
        let scan = ReceiptReader.parse(lines([
            "From: Alex Rivera <alex.rivera@icloud.com>", "Subject: Fwd: Receipt from Blue Bottle Coffee",
            "Date: December 23, 2026 at 9:15:02 AM CST", "To: expenses@example.com",
            "Begin forwarded message:",
            "From: Square <receipts@messaging.squareup.com>", "Subject: Receipt from Blue Bottle Coffee",
            "Date: December 20, 2026 at 8:42:11 AM CST", "To: alex.rivera@icloud.com",
            "$13.20", "Latte (12 oz)|$5.75", "Croissant|$4.50", "Subtotal|$10.25", "Tax|$0.95", "Tip|$2.00", "Total|$13.20",
            "Visa 1009|$13.20", "Dec 20 2026 at 8:42 am", "300 Webster St, Oakland, CA 94607",
        ]), now: now)
        #expect(scan.merchant == "Blue Bottle Coffee")
        #expect(scan.amount == Decimal(string: "13.20"))
        #expect(day(scan.date) == DateComponents(year: 2026, month: 12, day: 20))
        #expect(scan.items.map(\.name) == ["Latte (12 oz)", "Croissant"])
        #expect(scan.charges.map(\.name) == ["Tax", "Tip"])
        #expect((scan.items + scan.charges).reduce(0) { $0 + $1.amount } == scan.amount)
    }

    /// Outlook prints "Sent:" for the date; the sent date is the purchase, not the flight's "Date:" in the body.
    @Test func outlookPrintoutUsesTheSenderAndSentDate() {
        let scan = ReceiptReader.parse(lines([
            "From: Delta Air Lines <DeltaAirLines@t.delta.com>", "Sent: Monday, December 14, 2026 6:05 PM",
            "To: Alex Rivera", "Subject: Your Flight Receipt - ALEX RIVERA 14DEC26",
            "Flight Receipt", "Confirmation #: GH7K2L", "Ticket #: 0062345678901",
            "Date: Monday, December 21, 2026|DELTA 1234", "DEPART 6:05 PM|DALLAS-FT WORTH", "ARRIVE 10:41 PM|NEW YORK-LGA",
            "Base Fare|$412.09", "Taxes, Fees & Charges|$56.31", "Total Price|$468.40", "Visa ending in 1009|$468.40",
        ]), now: now)
        #expect(scan.merchant == "Delta Air Lines")
        #expect(scan.amount == Decimal(string: "468.40"))
        #expect(day(scan.date) == DateComponents(year: 2026, month: 12, day: 14))
    }

    /// Mail's Export as PDF, read with text recognition: a small header, wide gaps, and the total stacked over its label.
    @MainActor @Test func anEmailExportedAsPDFIsReadThroughItsWhitespace() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 1100)).writePDF(to: url) { pdf in
            pdf.beginPage()
            for (text, x, y, size) in [
                ("From: Tesla noreply@tesla.com", 40, 40, 11), ("Subject: Robotaxi Ride Receipt on December 22, 2026", 40, 56, 11),
                ("Date: Dec 22, 2026 at 12:02:01", 40, 72, 11), ("To: alex.rivera@icloud.com", 40, 88, 11),
                ("Thanks for the ride, Alex Rivera", 80, 260, 16), ("Trip Summary for December 22, 2026", 80, 300, 12),
                ("Trip Summary", 100, 620, 14), ("$6.90", 470, 620, 14), ("1.8 mi · 14 min · YPV9869", 100, 642, 12), ("Total", 478, 642, 12),
                ("Pick up", 120, 690, 11), ("11:46 am", 460, 690, 11), ("2121 McKinney Ave, Dallas, TX 75201", 120, 706, 11),
                ("Giant Eyeball", 120, 740, 11), ("12:01 pm", 460, 740, 11), ("1601 Main St, Dallas, TX 75201", 120, 756, 11),
                ("Payment", 80, 810, 18), ("Trip Fare", 80, 845, 12), ("$6.90", 480, 845, 12),
                ("Payment Method", 80, 870, 12), ("••••7058", 460, 870, 12), ("2026 Tesla, Inc.", 80, 1020, 12),
            ] as [(String, CGFloat, CGFloat, CGFloat)] {
                (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: size)])
            }
        }
        let container = try ModelContainer(for: Receipt.self, Invoice.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))

        let receipt = try #require(await ReceiptImporter.importReceipts(ReceiptImporter.receipts(fromFiles: [url]), into: container.mainContext).first)

        #expect(receipt.merchant == "Tesla")
        #expect(receipt.amount == Decimal(string: "6.90"))
        #expect(day(receipt.date) == DateComponents(year: 2026, month: 12, day: 22))
    }

    /// Labels the rules don't know, in another language, read through the rows the model points at.
    @Test func theModelSaysWhereTheNumbersAre() {
        let rows = ["Kassenbon", "Bäckerei Schmidt", "Brot|4,20", "Kaffee|3,10", "Rabatt|-1,00", "Pfand|0,25", "Zu zahlen|6,55", "Bar|20,00", "Zurück|13,45", "20.12.2026 14:32"]
        let reading = ReceiptReading(
            merchant: "Bäckerei Schmidt", date: "20.12.2026 14:32",
            items: [.init(name: "Brot", priceRow: 3), .init(name: "Kaffee", priceRow: 4)],
            charges: [.init(name: "Rabatt", priceRow: 5), .init(name: "Pfand", priceRow: 6)], totalRow: 7
        )
        let scan = ReceiptReader.parse(lines(rows), reading: reading, now: now)
        #expect(scan.merchant == "Bäckerei Schmidt")
        #expect(scan.amount == Decimal(string: "6.55"))
        #expect(scan.items.map(\.name) == ["Brot", "Kaffee"])
        #expect(scan.charges.map(\.amount) == ["-1.00", "0.25"].map { Decimal(string: $0)! })
        #expect(day(scan.date) == DateComponents(year: 2026, month: 12, day: 20))
        #expect(scan.date.map { Calendar.current.dateComponents([.hour, .minute], from: $0) } == DateComponents(hour: 14, minute: 32))
    }

    /// Each reading is wrong in one way: a price that doesn't add up, a row that doesn't exist, the subtotal as the total, no total.
    @Test(arguments: [([3, 5], [6], 7), ([3, 4], [99], 7), ([3, 4], [], 5), ([3, 4], [6], nil)] as [([Int], [Int], Int?)])
    func numbersTheModelGetsWrongComeFromTheRules(items: [Int], charges: [Int], total: Int?) {
        let rows = ["Corner Cafe", "12/20/2026", "Latte|5.75", "Croissant|4.50", "Subtotal|10.25", "Tax|0.95", "Total|11.20"]
        let reading = ReceiptReading(
            merchant: "Starbucks", date: "12/19/2026",
            items: items.map { .init(name: "Wrong", priceRow: $0) }, charges: charges.map { .init(name: "Wrong", priceRow: $0) }, totalRow: total
        )
        let scan = ReceiptReader.parse(lines(rows), reading: reading, now: now)
        #expect(scan.amount == Decimal(string: "11.20"))
        #expect(scan.items.map(\.name) == ["Latte", "Croissant"])
        #expect(scan.charges.map(\.name) == ["Tax"])
        // Neither the merchant nor the date is printed on the receipt.
        #expect(scan.merchant == "Corner Cafe")
        #expect(day(scan.date) == DateComponents(year: 2026, month: 12, day: 20))
    }

    @Test func futureDatesAreNotTheReceiptDate() {
        let scan = ReceiptReader.parse(lines(["Hotel", "Checkout 03/02/2027", "Stay 12/18/2026"]), now: now)
        #expect(scan.date.map { Calendar.current.component(.month, from: $0) } == 12)
    }
}
