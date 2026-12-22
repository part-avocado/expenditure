import SwiftData
import SwiftUI

@main
struct ExpenditureApp: App {
    init() { ShareFiles.removeAll() }

    var body: some Scene {
        WindowGroup {
            HomeView()
        }
        .modelContainer(for: [Receipt.self, Invoice.self], inMemory: ProcessInfo.processInfo.arguments.contains("-inMemory"))
    }
}

/// Keys for the few things the app remembers about you.
enum Prefs {
    static let name = "name"
    static let email = "email"
    static let billTo = "billTo"
    static let currency = "currency"
    static let defaultCurrency = Locale.current.currency?.identifier ?? "USD"
}
