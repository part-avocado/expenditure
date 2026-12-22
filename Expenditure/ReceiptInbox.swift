import Foundation

/// Files shared from other apps, waiting for Expenditure to read them.
/// The share extension puts them here because it can't reach the app's receipts or use enough memory to read one.
nonisolated enum ReceiptInbox {
    /// The App Group shared with the share extension. project.yml derives it, the entitlements, and the bundle IDs
    /// from APP_ID, so a group the app can't open means the build is misconfigured. On a device that crashes
    /// rather than drop shared receipts; unsigned simulator builds, as in CI, have no App Group and an empty inbox.
    private static let folder: URL? = {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String, !group.isEmpty else {
            fatalError("Info.plist has no AppGroupIdentifier. Set it to group.$(APP_ID) in project.yml.")
        }
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            #if targetEnvironment(simulator)
            return nil
            #else
            fatalError("App Group \(group) isn't in this app's entitlements. Both targets must use group.$(APP_ID).")
            #endif
        }
        return container.appendingPathComponent("Inbox", isDirectory: true)
    }()

    static func files() -> [URL] {
        guard let folder else { return [] }
        return (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    }

    /// Moves a file into the inbox. A move is a rename, so the app never sees half a file.
    static func add(_ file: URL, isPDF: Bool) throws {
        guard let folder else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("\(UUID()).\(isPDF ? "pdf" : "image")"))
    }

    /// Returns whether the file is gone.
    static func remove(_ file: URL) -> Bool {
        (try? FileManager.default.removeItem(at: file)) != nil
    }
}
