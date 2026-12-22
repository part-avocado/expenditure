import CoreTransferable
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Temporary files made for the share sheet. They are rebuilt when needed, so each launch clears the old ones.
nonisolated enum ShareFiles {
    private static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Share", isDirectory: true)

    static func url(named name: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// A receipt's original photo, scan, or PDF, shared as a file in its own format.
nonisolated struct OriginalFile: Transferable {
    let data: Data
    let name: String

    var type: UTType {
        if data.starts(with: Data("%PDF".utf8)) { return .pdf }
        let type = CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType)
        return type.flatMap { UTType($0 as String) } ?? .data
    }

    // Each format is declared separately, because apps that take only PDFs or images ignore generic data.
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { try $0.file() }.exportingCondition { $0.type == .pdf }
        FileRepresentation(exportedContentType: .jpeg) { try $0.file() }.exportingCondition { $0.type == .jpeg }
        FileRepresentation(exportedContentType: .heic) { try $0.file() }.exportingCondition { $0.type == .heic }
        FileRepresentation(exportedContentType: .png) { try $0.file() }.exportingCondition { $0.type == .png }
        FileRepresentation(exportedContentType: .data) { try $0.file() }
    }

    func file() throws -> SentTransferredFile {
        // File names are limited to 255 bytes, and a merchant name can be any length.
        var base = name
        while base.utf8.count > 200 { base.removeLast() }
        let url = try ShareFiles.url(named: "\(base).\(type.preferredFilenameExtension ?? "jpg")")
        try data.write(to: url, options: .atomic)
        return SentTransferredFile(url)
    }
}
