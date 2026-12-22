import PhotosUI
import SwiftData
import SwiftUI
import VisionKit

struct HomeView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Query(filter: #Predicate<Receipt> { $0.invoice == nil }, sort: \Receipt.date, order: .reverse)
    private var unclaimed: [Receipt]
    @Query(sort: \Invoice.createdAt, order: .reverse) private var invoices: [Invoice]
    @AppStorage(Prefs.currency) private var currency = Prefs.defaultCurrency

    @State private var path = NavigationPath()
    @State private var scanning = false
    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    @State private var photoItems: [PhotosPickerItem] = []
    /// The invoice new receipts go onto, when they are added from an invoice.
    @State private var addingTo: Invoice?
    /// What the overlay says while receipts are read, such as "Reading receipt 2 of 5…".
    @State private var reading: String?
    @State private var importingShared = false
    /// What to tell you when a shared file didn't become a receipt.
    @State private var sharedProblem: String?
    @State private var exporting = false
    @State private var showingSettings = false

    private var total: Decimal { unclaimed.reduce(0) { $0 + $1.amount } }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !unclaimed.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Not on an invoice")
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
            .navigationTitle("Expenditure")
            .navigationDestination(for: Receipt.self) { ReceiptView(receipt: $0) }
            .navigationDestination(for: Invoice.self) { InvoiceView(invoice: $0, addMenu: addMenu(for: $0)) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
            }
            .safeAreaInset(edge: .bottom) { actions }
        }
        .overlay {
            if let reading { ProgressView(reading).padding().glassEffect(in: .rect(cornerRadius: 16)) }
        }
        .fullScreenCover(isPresented: $scanning) {
            DocumentScanner { images in Task { [invoice = addingTo] in await save(images.map { IncomingReceipt(pages: [.scan($0)]) }, to: invoice) } }
                .ignoresSafeArea()
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, maxSelectionCount: 20, matching: .images, preferredItemEncoding: .current)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            // Loading can be slow, and another add may start meanwhile, so keep this one's invoice.
            Task { [invoice = addingTo] in
                var incoming: [IncomingReceipt] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        incoming.append(IncomingReceipt(pages: [.photo(image)], original: data))
                    }
                }
                await save(incoming, to: invoice)
            }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { [invoice = addingTo] in await save(ReceiptImporter.receipts(fromFiles: urls), to: invoice) } }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { Task { await importShared() } }
        }
        .alert("Shared Receipts", isPresented: Binding { sharedProblem != nil } set: { if !$0 { sharedProblem = nil } }) {
        } message: {
            Text(sharedProblem ?? "")
        }
        .sheet(isPresented: $exporting) { ExportView { path.append($0) } }
        .sheet(isPresented: $showingSettings) { SettingsView() }
        #if DEBUG
        .task { await seedForTesting() }
        #endif
    }

    private var actions: some View {
        HStack(spacing: 12) {
            addMenu(for: nil)
            Button {
                exporting = true
            } label: {
                Label("New Invoice", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("createInvoice")
        }
        .controlSize(.large)
        .fontWeight(.semibold)
        .padding(.horizontal)
        .padding(.bottom, 4)
    }

    private func addMenu(for invoice: Invoice?) -> some View {
        Menu {
            if VNDocumentCameraViewController.isSupported {
                Button("Scan", systemImage: "doc.viewfinder") { addingTo = invoice; scanning = true }
            }
            Button("Photos", systemImage: "photo.on.rectangle") { addingTo = invoice; pickingPhotos = true }
            Button("Files", systemImage: "folder") { addingTo = invoice; pickingFiles = true }
        } label: {
            Label("Add Receipt", systemImage: "plus")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .accessibilityIdentifier("addReceipt")
    }

    /// Saves each receipt onto `invoice` when there is one.
    private func save(_ incoming: [IncomingReceipt], to invoice: Invoice? = nil) async {
        guard !incoming.isEmpty else { return }
        let receipts = await ReceiptImporter.importReceipts(incoming, into: context, onto: invoice) { reading = readingLabel($0, of: incoming.count) }
        reading = nil
        // One receipt: open it so you can check what was read. Several: they land in the list.
        if receipts.count == 1, let receipt = receipts.first { path.append(receipt) }
    }

    /// "Reading receipt…" for one, and which one for several, since reading each takes a moment.
    private func readingLabel(_ number: Int, of count: Int) -> String {
        count > 1 ? "Reading receipt \(number) of \(count)…" : "Reading receipt…"
    }

    /// Saves receipts shared from other apps, one file at a time. Each file leaves the inbox right after its receipt
    /// is saved, so stopping partway neither loses a receipt nor adds one twice.
    private func importShared() async {
        guard !importingShared else { return }
        importingShared = true
        defer { importingShared = false }
        var saved: [Receipt] = []
        // Lists the inbox again each time, to include files shared during the import.
        while let file = ReceiptInbox.files().first {
            guard let incoming = ReceiptImporter.receipts(fromFiles: [file]).first else {
                sharedProblem = "A shared file couldn't be opened. Try sharing it again."
                guard ReceiptInbox.remove(file) else { break }
                continue
            }
            reading = "Reading receipt…"
            let receipts = await ReceiptImporter.importReceipts([incoming], into: context)
            // Unsaved changes mean the save failed. The file stays for the next time the app opens.
            if context.hasChanges {
                receipts.forEach(context.delete)
                sharedProblem = "A shared receipt couldn't be saved. Expenditure will try again the next time you open it."
                break
            }
            saved += receipts
            guard ReceiptInbox.remove(file) else { break }
        }
        guard !saved.isEmpty || sharedProblem != nil else { return }
        reading = nil
        if saved.count == 1, let receipt = saved.first { path.append(receipt) }
    }

    #if DEBUG
    /// UI tests pass a folder of sample receipts so the real import path runs without a camera.
    private func seedForTesting() async {
        guard let folder = ProcessInfo.processInfo.environment["SEED_RECEIPTS_DIR"],
              unclaimed.isEmpty, invoices.isEmpty,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return }
        let urls = names.sorted().map { URL(fileURLWithPath: folder).appendingPathComponent($0) }
        _ = await ReceiptImporter.importReceipts(ReceiptImporter.receipts(fromFiles: urls), into: context) { reading = readingLabel($0, of: urls.count) }
        reading = nil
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
                Text(invoice.title).font(.body.weight(.medium)).lineLimit(1)
                Group {
                    if !invoice.billTo.isEmpty { Text(invoice.billTo.replacing("\n", with: ", ")) }
                    Text("^[\(invoice.receipts.count) receipt](inflect: true)")
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(invoice.total.money(currency)).font(.body.monospacedDigit())
                Text(invoice.paidAt == nil ? "Unpaid" : "Paid")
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
