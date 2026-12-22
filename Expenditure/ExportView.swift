import SwiftData
import SwiftUI

/// Name an invoice, say who pays, and pick the receipts it starts with.
struct ExportView: View {
    let onCreate: (Invoice) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<Receipt> { $0.invoice == nil }, sort: \Receipt.date)
    private var unclaimed: [Receipt]
    @AppStorage(Prefs.currency) private var currency = Prefs.defaultCurrency
    @AppStorage(Prefs.name) private var name = ""
    @AppStorage(Prefs.billTo) private var usualBillTo = ""
    @AppStorage("nextInvoiceNumber") private var nextNumber = 1

    @State private var selected: Set<PersistentIdentifier> = []
    @State private var invoiceName = ""
    @State private var billTo = ""

    private var chosen: [Receipt] { unclaimed.filter { selected.contains($0.persistentModelID) } }
    private var total: Decimal { chosen.reduce(0) { $0 + $1.amount } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Name") {
                        TextField("Optional", text: $invoiceName)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("newInvoiceName")
                    }
                    LabeledContent("From") {
                        TextField("Your name", text: $name)
                            .textContentType(.name)
                            .multilineTextAlignment(.trailing)
                    }
                    // LabeledContent clips a recipient that wraps onto a second line.
                    HStack(alignment: .firstTextBaseline) {
                        Text("Bill to")
                        TextField("Company or manager", text: $billTo, axis: .vertical)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("newInvoiceBillTo")
                    }
                }
                if !unclaimed.isEmpty {
                    Section {
                        ForEach(unclaimed) { receipt in
                            Button { toggle(receipt) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: selected.contains(receipt.persistentModelID) ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(selected.contains(receipt.persistentModelID) ? Color.accentColor : Color.secondary)
                                    ReceiptRow(receipt: receipt, currency: currency)
                                }
                            }
                            .tint(.primary)
                        }
                    } header: {
                        HStack {
                            Text("Receipts")
                            Spacer()
                            Button(chosen.isEmpty ? "Select All" : "Deselect All") {
                                selected = chosen.isEmpty ? Set(unclaimed.map(\.persistentModelID)) : []
                            }
                            .font(.subheadline)
                        }
                    }
                }
            }
            .navigationTitle("New Invoice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: create) {
                    Text("Create Invoice · \(total.money(currency))")
                        .contentTransition(.numericText())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .fontWeight(.semibold)
                .padding(.horizontal)
                .accessibilityIdentifier("confirmInvoice")
            }
        }
        .onAppear {
            selected = Set(unclaimed.map(\.persistentModelID))
            billTo = usualBillTo
        }
    }

    private func toggle(_ receipt: Receipt) {
        let id = receipt.persistentModelID
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func create() {
        let invoice = Invoice(number: String(format: "INV-%04d", nextNumber), billTo: billTo.trimmingCharacters(in: .whitespacesAndNewlines), receipts: chosen)
        invoice.name = invoiceName.trimmingCharacters(in: .whitespacesAndNewlines)
        context.insert(invoice)
        try? context.save()
        nextNumber += 1
        dismiss()
        onCreate(invoice)
    }
}
