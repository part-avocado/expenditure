import SwiftData
import SwiftUI

@main
struct ExpenditureApp: App {
    /// Kept in the app's own container. By default SwiftData would move it to the App Group that shared files use.
    private let container = try! ModelContainer(for: Receipt.self, Invoice.self, configurations: ModelConfiguration(
        isStoredInMemoryOnly: ProcessInfo.processInfo.arguments.contains("-inMemory"), groupContainer: .none))

    init() { ShareFiles.removeAll() }

    var body: some Scene {
        WindowGroup {
            HomeView()
        }
        .modelContainer(container)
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
