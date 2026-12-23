import SwiftData
import SwiftUI

struct ReceiptView: View {
    @Bindable var receipt: Receipt
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Invoice.createdAt, order: .reverse) private var invoices: [Invoice]
    @AppStorage(Prefs.currency) private var currency = Prefs.defaultCurrency
    @State private var amountText = ""
    @State private var showingImage = false
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case amount, merchant, note
        case itemName(LineItem.ID), itemAmount(LineItem.ID)
    }

    var body: some View {
        Form {
            if let data = receipt.imageData, let image = UIImage(data: data) {
                Section {
                    Button { showingImage = true } label: {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 280)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Receipt image")
                    .fullScreenCover(isPresented: $showingImage) { ImageViewer(images: receipt.pages.compactMap(UIImage.init(data:))) }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } footer: {
                    if !receipt.laterPages.isEmpty {
                        Text("Page 1 of \(receipt.pages.count). Tap to see them all.")
                            .frame(maxWidth: .infinity)
                    }
                }
            }

            Section {
                LabeledContent("Amount") {
                    HStack(spacing: 2) {
                        Text(currencySymbol).foregroundStyle(.secondary)
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .focused($focus, equals: .amount)
                            .fixedSize()
                            .accessibilityIdentifier("amountField")
                    }
                    .font(.title3.monospacedDigit().weight(.semibold))
                }
                LabeledContent("Merchant") {
                    TextField("Name", text: $receipt.merchant)
                        .focused($focus, equals: .merchant)
                        .textInputAutocapitalization(.words)
                        .multilineTextAlignment(.trailing)
                }
                DatePicker("Date", selection: $receipt.date, displayedComponents: .date)
                LabeledContent("Note") {
                    TextField("Optional", text: $receipt.note, axis: .vertical)
                        .focused($focus, equals: .note)
                        .multilineTextAlignment(.trailing)
                }
            } footer: {
                if receipt.amount == 0 {
                    Text("Couldn't read the total. Enter the full amount charged.")
                } else {
                    Text("Read from the receipt. Tap any field to correct it.")
                }
            }

            if !invoices.isEmpty {
                Section {
                    Picker("Invoice", selection: $receipt.invoice) {
                        Text("None").tag(Invoice?.none)
                        // A paid invoice is settled, so receipts can't be moved onto or off it.
                        ForEach(invoices.filter { $0.paidAt == nil || $0 == receipt.invoice }) { invoice in
                            Text(invoice.title).tag(Optional(invoice))
                        }
                    }
                    .disabled(receipt.invoice?.paidAt != nil)
                    .accessibilityIdentifier("invoicePicker")
                }
            }

            Section("Items") {
                lines($receipt.items, placeholder: "Item", keyboard: .decimalPad, priceID: "itemPrice")
                Button("Add Item", systemImage: "plus") {
                    receipt.items.append(LineItem(name: "", amount: 0))
                }
            }

            Section {
                // The minus key is only on this keyboard, and a discount needs it.
                lines($receipt.charges, placeholder: "Tax, tip, fee, or discount", keyboard: .numbersAndPunctuation, priceID: "chargePrice")
                Button("Add Charge", systemImage: "plus") {
                    receipt.charges.append(LineItem(name: "", amount: 0))
                }
            } header: {
                Text("Tax, Tip & Fees")
            } footer: {
                let sum = (receipt.items + receipt.charges).reduce(Decimal(0)) { $0 + $1.amount }
                if !(receipt.items.isEmpty && receipt.charges.isEmpty) && sum != receipt.amount {
                    Text("Items and charges add up to \(sum.money(currency)) of the \(receipt.amount.money(currency)) total.")
                }
            }

            Section {
                if let original = receipt.original {
                    ShareLink("Share Original", item: OriginalFile(data: original, name: receipt.displayMerchant), preview: SharePreview("Original receipt"))
                }
                Button("Delete Receipt", role: .destructive) {
                    context.delete(receipt)
                    dismiss()
                }
            }
        }
        .navigationTitle(receipt.displayMerchant)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // A keyboard toolbar floats over the form and covers the fields being edited.
            if focus != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", systemImage: "checkmark") { focus = nil }
                }
            }
        }
        .onAppear {
            amountText = receipt.amount == 0 ? "" : receipt.amount.formatted(.number.precision(.fractionLength(2)).grouping(.never))
            if receipt.amount == 0 { focus = .amount }
        }
        .onChange(of: amountText) { _, text in
            receipt.amount = Decimal(string: text, locale: .current) ?? 0
        }
    }

    /// Editable rows of names and prices, such as the items or the charges.
    private func lines(_ lines: Binding<[LineItem]>, placeholder: String, keyboard: UIKeyboardType, priceID: String) -> some View {
        ForEach(lines) { $line in
            HStack(alignment: .firstTextBaseline) {
                // Grows to show an item's add-ons, each on its own line.
                TextField(placeholder, text: $line.name, axis: .vertical)
                    .focused($focus, equals: .itemName(line.id))
                ItemAmountField(amount: $line.amount, isFocused: focus == .itemAmount(line.id))
                    .focused($focus, equals: .itemAmount(line.id))
                    .keyboardType(keyboard)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(maxWidth: 100)
                    .accessibilityIdentifier(priceID)
            }
        }
        .onDelete { lines.wrappedValue.remove(atOffsets: $0) }
    }

    private var currencySymbol: String {
        Locale.current.currencySymbol(for: currency)
    }
}

/// Shows zero as an empty field, so its placeholder appears and typing replaces it.
/// Keeps the typed text itself, because a `TextField` with a format can rewrite it between keystrokes.
private struct ItemAmountField: View {
    @Binding var amount: Decimal
    let isFocused: Bool
    @State private var text = ""

    private let format = Decimal.FormatStyle.number.precision(.fractionLength(2))

    var body: some View {
        TextField("0.00", text: $text)
            .onAppear(perform: showAmount)
            .onChange(of: text) { _, text in
                // Only typing changes the amount. Showing it rounds the text to two decimals.
                guard isFocused else { return }
                // Text that isn't a number keeps the previous amount.
                if text.isEmpty {
                    amount = 0
                } else if let typed = try? Decimal(text, format: format), typed != amount {
                    amount = typed
                }
            }
            .onChange(of: isFocused) { if !isFocused { showAmount() } }
    }

    private func showAmount() {
        text = amount == 0 ? "" : amount.formatted(format)
    }
}

private extension Locale {
    func currencySymbol(for code: String) -> String {
        let format = Decimal.FormatStyle.Currency(code: code, locale: self).presentation(.narrow)
        return Decimal(0).formatted(format).filter { !$0.isNumber && $0 != "." && $0 != "," && !$0.isWhitespace }
    }
}

struct ImageViewer: View {
    let images: [UIImage]
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1

    var body: some View {
        NavigationStack {
            // Swipe between pages. The page dots only show when there is more than one.
            TabView {
                ForEach(images, id: \.self) { image in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(zoom)
                        .gesture(MagnifyGesture().onChanged { zoom = max(1, $0.magnification) }.onEnded { _ in withAnimation { zoom = 1 } })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .tabViewStyle(.page)
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            .background(.black)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }
}
