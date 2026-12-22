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
        #expect(scan.amount == Decimal(string: "106.35"))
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
        #expect(receipts.first?.items.map(\.name) == ["Paper", "Shipping"])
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

    @MainActor @Test func eachInvoicePDFHasItsOwnNamePayerAndReceipts() throws {
        let container = try ModelContainer(for: Receipt.self, Invoice.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 200)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 100, height: 200)) }
        let taxi = Receipt(merchant: "Yellow Cab", amount: 52, pages: [photo, photo], items: [LineItem(name: "Tolls", amount: 7)])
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
        #expect(["NYC 12/14", "Globex", "Yellow Cab", "$52.00", "Tolls", "$7.00", "Total due"].allSatisfy(text.contains))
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
    }

    @Test func futureDatesAreNotTheReceiptDate() {
        let scan = ReceiptReader.parse(lines(["Hotel", "Checkout 03/02/2027", "Stay 12/18/2026"]), now: now)
        #expect(scan.date.map { Calendar.current.component(.month, from: $0) } == 12)
    }
}
