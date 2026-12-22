import Foundation

/// Files shared from other apps, waiting for Expenditure to read them.
/// The share extension puts them here because it can't reach the app's receipts or use enough memory to read one.
nonisolated enum ReceiptInbox {
    private static let folder = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.com.partavocado.expenditure")?
        .appendingPathComponent("Inbox", isDirectory: true)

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
