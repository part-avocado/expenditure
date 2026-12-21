import SwiftData
import SwiftUI

/// Pick receipts, say who pays, and create the invoice.
struct ExportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<Receipt> { $0.invoice == nil }, sort: \Receipt.date)
    private var unclaimed: [Receipt]
    @AppStorage(Prefs.currency) private var currency = Prefs.defaultCurrency
    @AppStorage(Prefs.name) private var name = ""
    @AppStorage(Prefs.billTo) private var billTo = ""
    @AppStorage("nextInvoiceNumber") private var nextNumber = 1

    @State private var selected: Set<PersistentIdentifier> = []
    @State private var created: Invoice?

    private var chosen: [Receipt] { unclaimed.filter { selected.contains($0.persistentModelID) } }
    private var total: Decimal { chosen.reduce(0) { $0 + $1.amount } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("From") {
                        TextField("Your name", text: $name)
                            .textContentType(.name)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Bill to") {
                        TextField("Company or manager", text: $billTo, axis: .vertical)
                            .multilineTextAlignment(.trailing)
                    }
                }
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
                        .disabled(receipt.amount == 0)
                    }
                } header: {
                    Text("Receipts")
                } footer: {
                    if unclaimed.contains(where: { $0.amount == 0 }) {
                        Text("Receipts without an amount can't be added.")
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
                .disabled(chosen.isEmpty)
                .padding(.horizontal)
                .accessibilityIdentifier("confirmInvoice")
            }
            .navigationDestination(item: $created) { invoice in
                InvoiceView(invoice: invoice, onDone: { dismiss() })
            }
        }
        .onAppear {
            selected = Set(unclaimed.filter { $0.amount != 0 }.map(\.persistentModelID))
        }
    }

    private func toggle(_ receipt: Receipt) {
        let id = receipt.persistentModelID
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func create() {
        let invoice = Invoice(number: String(format: "INV-%04d", nextNumber), billTo: billTo.trimmingCharacters(in: .whitespacesAndNewlines), receipts: chosen)
        context.insert(invoice)
        try? context.save()
        nextNumber += 1
        created = invoice
    }
}
