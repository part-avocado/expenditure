import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Prefs.name) private var name = ""
    @AppStorage(Prefs.email) private var email = ""
    @AppStorage(Prefs.billTo) private var billTo = ""
    @AppStorage(Prefs.currency) private var currency = Prefs.defaultCurrency

    private static let currencies = ["USD", "EUR", "GBP", "CAD", "AUD", "JPY", "CHF", "INR", "MXN", "SGD"]

    var body: some View {
        NavigationStack {
            Form {
                Section("On your invoices") {
                    TextField("Your name", text: $name).textContentType(.name)
                    TextField("Email", text: $email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                    TextField("Usually bill to", text: $billTo, axis: .vertical)
                    Picker("Currency", selection: $currency) {
                        ForEach(Array(Set(Self.currencies + [currency])).sorted(), id: \.self) { Text($0) }
                    }
                }
                Section {
                } footer: {
                    Text("Expenditure is free. No fees, no account. Your receipts stay on this iPhone.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }
}
