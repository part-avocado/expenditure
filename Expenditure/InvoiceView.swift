import PDFKit
import SwiftData
import SwiftUI

/// The finished invoice: preview it, send it, and mark it paid when the money arrives.
struct InvoiceView: View {
    @Bindable var invoice: Invoice
    var onDone: (() -> Void)?
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Prefs.currency) private var currency = Prefs.defaultCurrency
    @AppStorage(Prefs.name) private var name = ""
    @AppStorage(Prefs.email) private var email = ""
    @State private var pdf: URL?
    @State private var confirmingDelete = false

    var body: some View {
        Group {
            if let pdf {
                PDFPreview(url: pdf).ignoresSafeArea(edges: .bottom)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(invoice.total.money(currency))
        .navigationSubtitle(invoice.paidAt.map { "Paid \($0.formatted(date: .abbreviated, time: .omitted))" } ?? invoice.number)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(onDone != nil)
        .toolbar {
            if let onDone {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark", action: onDone)
                }
            }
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
            if let pdf {
                ShareLink(item: pdf) {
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
        .confirmationDialog("Delete this invoice?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Invoice", role: .destructive) {
                context.delete(invoice)
                if let onDone { onDone() } else { dismiss() }
            }
        } message: {
            Text("Its receipts go back to your list.")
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
