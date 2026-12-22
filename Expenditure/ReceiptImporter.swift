import ImageIO
import PDFKit
import SwiftData
import UIKit

/// A receipt about to be imported: its pages to clean and read, and the untouched file to keep. A camera scan has no file.
nonisolated struct IncomingReceipt: Sendable {
    var pages: [Capture]
    var original: Data?
}

enum ReceiptImporter {
    /// Cleans up, reads, and saves each receipt, onto `invoice` when there is one, and keeps its original. Returns the new receipts in order.
    /// `reading` is told which receipt, counting from 1, is being read.
    static func importReceipts(_ receipts: [IncomingReceipt], into context: ModelContext, onto invoice: Invoice? = nil, reading: (Int) -> Void = { _ in }) async -> [Receipt] {
        var saved: [Receipt] = []
        for (index, incoming) in receipts.enumerated() {
            reading(index + 1)
            let (images, original) = await Task.detached(priority: .userInitiated) {
                var original = incoming.original
                if original == nil, case .scan(let image) = incoming.pages.first { original = image.jpegData(compressionQuality: 0.95) }
                return (incoming.pages.map(ReceiptCleaner.clean), original)
            }.value
            let scan = await ReceiptReader.read(images)
            let receipt = Receipt(
                merchant: scan.merchant ?? "",
                amount: scan.amount ?? 0,
                // A photo of an old receipt whose date didn't read was most likely taken the day of the purchase.
                date: scan.date ?? original.flatMap(takenAt) ?? .now,
                pages: images.compactMap { $0.downscaled(maxSide: 2000).jpegData(compressionQuality: 0.7) },
                original: original,
                items: scan.items,
                charges: scan.charges
            )
            context.insert(receipt)
            // The invoice may have been deleted or paid while the receipt was being read.
            if let invoice, !invoice.isDeleted, invoice.modelContext != nil, invoice.paidAt == nil { receipt.invoice = invoice }
            saved.append(receipt)
        }
        try? context.save()
        return saved
    }

    /// When a photo was taken, from its EXIF. Nil for PDFs and for images without that date.
    private static func takenAt(_ data: Data) -> Date? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        // Without the camera's time zone offset, such as "-06:00", the time is local.
        let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String ?? ""
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = offset.isEmpty ? "yyyy:MM:dd HH:mm:ss" : "yyyy:MM:dd HH:mm:ssxxx"
        return formatter.date(from: taken + offset)
    }

    /// Loads images or PDFs picked from Files. Each file is one receipt; a PDF keeps all its pages.
    static func receipts(fromFiles urls: [URL]) -> [IncomingReceipt] {
        urls.compactMap { url -> IncomingReceipt? in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return nil }
            if url.pathExtension.lowercased() == "pdf", let document = PDFDocument(data: data) {
                let pages = (0..<document.pageCount).compactMap { document.page(at: $0)?.rendered() }
                return pages.isEmpty ? nil : IncomingReceipt(pages: pages.map(Capture.digital), original: data)
            }
            return UIImage(data: data).map { IncomingReceipt(pages: [.photo($0)], original: data) }
        }
    }
}

private extension PDFPage {
    func rendered() -> UIImage {
        let bounds = bounds(for: .mediaBox)
        let scale = 2000 / max(bounds.width, bounds.height)
        return thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
    }
}

extension UIImage {
    func downscaled(maxSide: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return self }
        let scale = maxSide / longest
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: size.width * scale, height: size.height * scale), format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale)))
        }
    }
}
