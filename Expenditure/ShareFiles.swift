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

/// A receipt's original photo, scan, or PDF, shared as a file in its own format, without the photo's GPS location.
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
        try PhotoLocation.removed(from: data).write(to: url, options: .atomic)
        return SentTransferredFile(url)
    }
}

/// Removes GPS location from a photo and keeps its other metadata.
nonisolated enum PhotoLocation {
    /// Returns `data` unchanged when it holds no location, and throws when the location can't be removed.
    static func removed(from data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), hasLocation(source) else { return data }
        // Editing the tags in place never recompresses the image. But ImageIO leaves coordinates behind in an edited PNG
        // or TIFF and can't edit a GIF, so those are written again, which loses no quality.
        let type = CGImageSourceGetType(source) as String?
        let rewrites = [UTType.png, .tiff, .gif].contains { $0.identifier == type }
        guard let result = rewrites ? rewriting(source) : editingTags(source),
              let check = CGImageSourceCreateWithData(result as CFData, nil),
              CGImageSourceGetCount(check) == CGImageSourceGetCount(source), !hasLocation(check)
        else { throw CocoaError(.fileWriteUnknown) }
        return result
    }

    private static func hasLocation(_ source: CGImageSource) -> Bool {
        (0..<CGImageSourceGetCount(source)).contains { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            return properties?[kCGImagePropertyGPSDictionary] != nil || !locationTags(source, index).isEmpty
        }
    }

    /// The top-level tags that are GPS values or contain them, such as an IPTC location with coordinates.
    private static func locationTags(_ source: CGImageSource, _ index: Int) -> Set<String> {
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil) else { return [] }
        var tags: Set<String> = []
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, [kCGImageMetadataEnumerateRecursively: true] as CFDictionary) { path, _ in
            let path = path as String
            if path.split(whereSeparator: { ".:".contains($0) }).last?.hasPrefix("GPS") == true {
                tags.insert(String(path.prefix { !".[".contains($0) }))
            }
            return true
        }
        return tags
    }

    private static func metadataWithoutLocation(_ source: CGImageSource, _ index: Int) -> CGMutableImageMetadata? {
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil).flatMap(CGImageMetadataCreateMutableCopy) else { return nil }
        // Only whole top-level tags: ImageIO crashes when asked to remove a GPS value nested inside one.
        for tag in locationTags(source, index) { CGImageMetadataRemoveTagWithPath(metadata, nil, tag as CFString) }
        return metadata
    }

    private static func editingTags(_ source: CGImageSource) -> Data? {
        let output = NSMutableData()
        guard let type = CGImageSourceGetType(source),
              let destination = CGImageDestinationCreateWithData(output, type, CGImageSourceGetCount(source), nil),
              let metadata = metadataWithoutLocation(source, 0) else { return nil }
        let options = [kCGImageDestinationMetadata: metadata] as CFDictionary
        return CGImageDestinationCopyImageSource(destination, source, options, nil) ? output as Data : nil
    }

    private static func rewriting(_ source: CGImageSource) -> Data? {
        let output = NSMutableData()
        let count = CGImageSourceGetCount(source)
        guard let type = CGImageSourceGetType(source),
              let destination = CGImageDestinationCreateWithData(output, type, count, nil) else { return nil }
        if let properties = CGImageSourceCopyProperties(source, nil) { CGImageDestinationSetProperties(destination, properties) }
        for index in 0..<count {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { return nil }
            // The properties hold what the metadata tags don't, such as a GIF frame's delay.
            var properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            properties[kCGImagePropertyGPSDictionary] = nil
            CGImageDestinationAddImageAndMetadata(destination, image, metadataWithoutLocation(source, index), properties as CFDictionary)
        }
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
