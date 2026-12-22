import PDFKit
import SwiftData
import SwiftUI

/// One invoice: rename it, say who pays, and choose its receipts.
struct InvoiceView<AddMenu: View>: View {
    @Bindable var invoice: Invoice
    /// The button that adds new receipts straight onto this invoice.
    let addMenu: AddMenu
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<Receipt> { $0.invoice == nil }, sort: \Receipt.date)
    private var unclaimed: [Receipt]
    @AppStorage(Prefs.currency) private var currency = Prefs.defaultCurrency
    @State private var confirmingDelete = false

    private var needsAmount: Bool { invoice.receipts.contains { $0.amount == 0 } }

    var body: some View {
        List {
            Section {
                LabeledContent("Name") {
                    TextField(invoice.number, text: $invoice.name)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("invoiceName")
                }
                // LabeledContent clips a recipient that wraps onto a second line.
                HStack(alignment: .firstTextBaseline) {
                    Text("Bill to")
                    TextField("Company or manager", text: $invoice.billTo, axis: .vertical)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("invoiceBillTo")
                }
                LabeledContent("Total") {
                    Text(invoice.total.money(currency))
                        .monospacedDigit()
                        .accessibilityIdentifier("invoiceTotal")
                }
            }

            Section {
                ForEach(invoice.sortedReceipts) { receipt in
                    NavigationLink(value: receipt) { ReceiptRow(receipt: receipt, currency: currency) }
                        .swipeActions {
                            if invoice.paidAt == nil {
                                Button("Remove", systemImage: "minus.circle") { receipt.invoice = nil }
                                    .tint(.orange)
                            }
                        }
                }
            } header: {
                Text("Receipts")
            } footer: {
                if invoice.receipts.isEmpty {
                    Text("Add a receipt to send this invoice.")
                } else if needsAmount {
                    Text("Every receipt needs an amount before you can send this invoice.")
                }
            }

            if invoice.paidAt == nil && !unclaimed.isEmpty {
                Section("Not on an invoice") {
                    ForEach(unclaimed) { receipt in
                        Button { receipt.invoice = invoice } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(Color.accentColor)
                                ReceiptRow(receipt: receipt, currency: currency)
                            }
                        }
                        .tint(.primary)
                        .accessibilityHint("Adds it to this invoice")
                    }
                }
            }
        }
        .navigationTitle(invoice.title)
        .navigationSubtitle(invoice.paidAt.map { "Paid \($0.formatted(date: .abbreviated, time: .omitted))" } ?? (invoice.title == invoice.number ? "" : invoice.number))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Button(invoice.paidAt == nil ? "Mark as Paid" : "Mark as Unpaid", systemImage: invoice.paidAt == nil ? "checkmark.circle" : "arrow.uturn.backward") {
                        invoice.paidAt = invoice.paidAt == nil ? .now : nil
                    }
                    Button("Delete Invoice", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                if invoice.paidAt == nil { addMenu }
                NavigationLink {
                    InvoicePreview(invoice: invoice)
                } label: {
                    Label("Preview", systemImage: "doc.text.magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .disabled(invoice.receipts.isEmpty || needsAmount)
                .accessibilityIdentifier("previewInvoice")
            }
            .controlSize(.large)
            .fontWeight(.semibold)
            .padding(.horizontal)
            .padding(.bottom, 4)
        }
        .confirmationDialog("Delete this invoice?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Invoice", role: .destructive) {
                context.delete(invoice)
                dismiss()
            }
        } message: {
            Text("Its receipts go back to your list.")
        }
    }
}

/// The finished PDF, made fresh from the invoice each time it opens, ready to send.
struct InvoicePreview: View {
    let invoice: Invoice
    @AppStorage(Prefs.currency) private var currency = Prefs.defaultCurrency
    @AppStorage(Prefs.name) private var name = ""
    @AppStorage(Prefs.email) private var email = ""
    @State private var pdf: URL?

    var body: some View {
        Group {
            if let pdf {
                PDFPreview(url: pdf).ignoresSafeArea(edges: .bottom)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(invoice.title)
        .navigationSubtitle(invoice.total.money(currency))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if let pdf {
                ShareLink(item: pdf, subject: Text(invoice.title)) {
                    Label("Send Invoice", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .fontWeight(.semibold)
                .padding(.horizontal)
                .accessibilityIdentifier("sendInvoice")
            }
        }
        .task {
            pdf = try? InvoicePDF.write(invoice, from: .init(name: name, email: email), currency: currency)
        }
    }
}

struct PDFPreview: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.backgroundColor = .secondarySystemBackground
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
    }
}
