import PhotosUI
import SwiftData
import SwiftUI
import VisionKit

struct HomeView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Receipt> { $0.invoice == nil }, sort: \Receipt.date, order: .reverse)
    private var unclaimed: [Receipt]
    @Query(sort: \Invoice.createdAt, order: .reverse) private var invoices: [Invoice]
    @AppStorage(Prefs.currency) private var currency = Prefs.defaultCurrency

    @State private var path = NavigationPath()
    @State private var scanning = false
    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var reading = false
    @State private var exporting = false
    @State private var showingSettings = false

    private var total: Decimal { unclaimed.reduce(0) { $0 + $1.amount } }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !unclaimed.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("To claim")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(total.money(currency))
                                .font(.system(size: 44, weight: .bold, design: .rounded))
                                .contentTransition(.numericText())
                                .accessibilityIdentifier("unclaimedTotal")
                            Text("^[\(unclaimed.count) receipt](inflect: true)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4))
                    }
                    Section("Receipts") {
                        ForEach(unclaimed) { receipt in
                            NavigationLink(value: receipt) { ReceiptRow(receipt: receipt, currency: currency) }
                        }
                        .onDelete { offsets in
                            offsets.map { unclaimed[$0] }.forEach(context.delete)
                        }
                    }
                }
                if !invoices.isEmpty {
                    Section("Invoices") {
                        ForEach(invoices) { invoice in
                            NavigationLink(value: invoice) { InvoiceRow(invoice: invoice, currency: currency) }
                        }
                    }
                }
            }
            .overlay {
                if unclaimed.isEmpty && invoices.isEmpty {
                    ContentUnavailableView("No receipts yet", systemImage: "receipt", description: Text("Add a receipt to get started."))
                }
            }
            .overlay {
                if reading { ProgressView("Reading receipt…").padding().glassEffect(in: .rect(cornerRadius: 16)) }
            }
            .navigationTitle("Expenditure")
            .navigationDestination(for: Receipt.self) { ReceiptView(receipt: $0) }
            .navigationDestination(for: Invoice.self) { InvoiceView(invoice: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
            }
            .safeAreaInset(edge: .bottom) { actions }
        }
        .fullScreenCover(isPresented: $scanning) {
            DocumentScanner { images in Task { await save(images.map { IncomingReceipt(pages: [.scan($0)]) }) } }
                .ignoresSafeArea()
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, maxSelectionCount: 20, matching: .images, preferredItemEncoding: .current)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task {
                var incoming: [IncomingReceipt] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        incoming.append(IncomingReceipt(pages: [.photo(image)], original: data))
                    }
                }
                await save(incoming)
            }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await save(ReceiptImporter.receipts(fromFiles: urls)) } }
        }
        .sheet(isPresented: $exporting) { ExportView() }
        .sheet(isPresented: $showingSettings) { SettingsView() }
        #if DEBUG
        .task { await seedForTesting() }
        #endif
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Menu {
                if VNDocumentCameraViewController.isSupported {
                    Button("Scan", systemImage: "doc.viewfinder") { scanning = true }
                }
                Button("Photos", systemImage: "photo.on.rectangle") { pickingPhotos = true }
                Button("Files", systemImage: "folder") { pickingFiles = true }
            } label: {
                Label("Add Receipt", systemImage: "plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .accessibilityIdentifier("addReceipt")

            if !unclaimed.isEmpty {
                Button {
                    exporting = true
                } label: {
                    Label("Invoice", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("createInvoice")
            }
        }
        .controlSize(.large)
        .fontWeight(.semibold)
        .padding(.horizontal)
        .padding(.bottom, 4)
        .animation(.default, value: unclaimed.isEmpty)
    }

    private func save(_ incoming: [IncomingReceipt]) async {
        guard !incoming.isEmpty else { return }
        reading = true
        let receipts = await ReceiptImporter.importReceipts(incoming, into: context)
        reading = false
        // One receipt: open it so you can check what was read. Several: they land in the list.
        if receipts.count == 1, let receipt = receipts.first { path.append(receipt) }
    }

    #if DEBUG
    /// UI tests pass a folder of sample receipts so the real import path runs without a camera.
    private func seedForTesting() async {
        guard let folder = ProcessInfo.processInfo.environment["SEED_RECEIPTS_DIR"],
              unclaimed.isEmpty, invoices.isEmpty,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return }
        let urls = names.sorted().map { URL(fileURLWithPath: folder).appendingPathComponent($0) }
        reading = true
        _ = await ReceiptImporter.importReceipts(ReceiptImporter.receipts(fromFiles: urls), into: context)
        reading = false
    }
    #endif
}

struct ReceiptRow: View {
    let receipt: Receipt
    let currency: String

    var body: some View {
        HStack(spacing: 12) {
            ReceiptThumbnail(data: receipt.imageData)
            VStack(alignment: .leading, spacing: 2) {
                Text(receipt.displayMerchant).font(.body.weight(.medium)).lineLimit(1)
                Text(receipt.date, format: .dateTime.month().day().year())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if receipt.amount == 0 {
                Text("Add amount").font(.subheadline.weight(.medium)).foregroundStyle(.orange)
            } else {
                Text(receipt.amount.money(currency)).font(.body.monospacedDigit())
            }
        }
    }
}

struct ReceiptThumbnail: View {
    let data: Data?

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "receipt").foregroundStyle(.secondary)
            }
        }
        .frame(width: 40, height: 40)
        .background(.fill.tertiary)
        .clipShape(.rect(cornerRadius: 8))
    }
}

struct InvoiceRow: View {
    let invoice: Invoice
    let currency: String

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(invoice.billTo.isEmpty ? invoice.number : invoice.billTo).font(.body.weight(.medium)).lineLimit(1)
                Text("\(invoice.number) · \(invoice.createdAt.formatted(.dateTime.month().day()))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(invoice.total.money(currency)).font(.body.monospacedDigit())
                Text(invoice.paidAt == nil ? "Sent" : "Paid")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(invoice.paidAt == nil ? Color.secondary : Color.green)
            }
        }
    }
}

struct DocumentScanner: UIViewControllerRepresentable {
    let onScan: ([UIImage]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentScanner
        init(_ parent: DocumentScanner) { self.parent = parent }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let images = (0..<scan.pageCount).map(scan.imageOfPage(at:))
            parent.dismiss()
            parent.onScan(images)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { parent.dismiss() }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { parent.dismiss() }
    }
}
