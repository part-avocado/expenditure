import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Shown when you pick Expenditure in another app's share sheet.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }.filter { $0.isPDF || $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        let host = UIHostingController(rootView: ShareView(providers: providers) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private struct ShareView: View {
    let providers: [NSItemProvider]
    let close: () -> Void
    /// How many were added, once that is known.
    @State private var added: Int?

    var body: some View {
        Group {
            if let added {
                if added > 0 && added == providers.count {
                    ContentUnavailableView {
                        Label {
                            Text("Added to Expenditure")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    } description: {
                        Text("Open the app to check what was read.")
                    }
                } else {
                    ContentUnavailableView {
                        Label(added == 0 ? "Couldn't Add Receipt" : "Added \(added) of \(providers.count)", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text("Expenditure can read images and PDFs that aren't locked.")
                    } actions: {
                        Button("Done", action: close).buttonStyle(.glassProminent)
                    }
                }
            } else {
                ProgressView("Adding receipt…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(.green)
        .task {
            var count = 0
            for provider in providers where await provider.addToInbox() { count += 1 }
            added = count
            guard count > 0, count == providers.count else { return }
            UIAccessibility.post(notification: .announcement, argument: "Added to Expenditure")
            try? await Task.sleep(for: .seconds(1.5))
            close()
        }
    }
}

private extension NSItemProvider {
    var isPDF: Bool { hasItemConformingToTypeIdentifier(UTType.pdf.identifier) }

    func addToInbox() async -> Bool {
        let isPDF = isPDF
        let added = await withCheckedContinuation { continuation in
            _ = loadFileRepresentation(for: isPDF ? .pdf : .image) { url, _, _ in
                // The file is deleted when this closure returns, so it has to be moved here.
                guard let url, isPDF ? Self.isReadablePDF(url) : Self.isImage(url) else { return continuation.resume(returning: false) }
                continuation.resume(returning: (try? ReceiptInbox.add(url, isPDF: isPDF)) != nil)
            }
        }
        if added || isPDF { return added }
        // Some apps, such as the screenshot editor, share an image in memory instead of a file.
        // Deprecated in iOS 27, but its replacement, loadObject(ofClass: UIImage.self), doesn't return these images.
        return await withCheckedContinuation { continuation in
            loadItem(forTypeIdentifier: UTType.image.identifier) { image, _ in
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                guard let data = (image as? UIImage)?.fittingMemory.jpegData(compressionQuality: 0.9), (try? data.write(to: file)) != nil else {
                    return continuation.resume(returning: false)
                }
                continuation.resume(returning: (try? ReceiptInbox.add(file, isPDF: false)) != nil)
            }
        }
    }

    nonisolated static func isReadablePDF(_ url: URL) -> Bool {
        guard let document = PDFDocument(url: url) else { return false }
        return !document.isLocked && document.pageCount > 0
    }

    nonisolated static func isImage(_ url: URL) -> Bool {
        CGImageSourceCreateWithURL(url as CFURL, nil).map { CGImageSourceGetCount($0) > 0 } ?? false
    }
}

private extension UIImage {
    /// At most 12 megapixels, because the system stops an extension that uses too much memory.
    nonisolated var fittingMemory: UIImage {
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        let ratio = (12_000_000 / (pixels.width * pixels.height)).squareRoot()
        guard ratio < 1 else { return self }
        return preparingThumbnail(of: CGSize(width: pixels.width * ratio, height: pixels.height * ratio)) ?? self
    }
}
