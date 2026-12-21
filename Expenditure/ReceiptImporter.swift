import PDFKit
import SwiftData
import UIKit

enum ReceiptImporter {
    /// Cleans up each image, reads it, and saves it as a receipt. Returns the new receipts in order.
    static func importImages(_ captures: [Capture], into context: ModelContext) async -> [Receipt] {
        var saved: [Receipt] = []
        for capture in captures {
            let image = await Task.detached(priority: .userInitiated) { ReceiptCleaner.clean(capture) }.value
            let scan = await ReceiptReader.read(image)
            let receipt = Receipt(
                merchant: scan.merchant ?? "",
                amount: scan.amount ?? 0,
                date: scan.date ?? .now,
                imageData: image.downscaled(maxSide: 2000).jpegData(compressionQuality: 0.7),
                items: scan.items
            )
            context.insert(receipt)
            saved.append(receipt)
        }
        try? context.save()
        return saved
    }

    /// Loads images or PDFs picked from Files. A PDF becomes one receipt per page.
    static func captures(fromFiles urls: [URL]) -> [Capture] {
        urls.flatMap { url -> [Capture] in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if url.pathExtension.lowercased() == "pdf", let document = PDFDocument(url: url) {
                return (0..<document.pageCount).compactMap { document.page(at: $0)?.rendered() }.map(Capture.digital)
            }
            return (try? Data(contentsOf: url)).flatMap(UIImage.init(data:)).map { [.photo($0)] } ?? []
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
