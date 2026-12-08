import Foundation
import MindMapCore

public enum MindMapArchiveError: LocalizedError {
    case missingContent
    case invalidContent(String)
    case zipFailure(String)

    public var errorDescription: String? {
        switch self {
        case .missingContent: return "The Xmind archive contains no content.json or content.xml."
        case .invalidContent(let reason): return "Invalid Xmind content: \(reason)"
        case .zipFailure(let reason): return "Xmind ZIP operation failed: \(reason)"
        }
    }
}

public enum MindMapArchive {
    public static func load(_ url: URL) throws -> Workbook {
        var resources = try ArchiveZIP.load(url)
        let content: [JSONObject]
        if let data = resources.removeValue(forKey: "content.json") {
            if let decoded = try? JSONDecoder().decode([JSONObject].self, from: data) {
                content = decoded
            } else {
                guard let rows = try DeepArchiveJSON.read(data).list,
                      rows.allSatisfy({ $0.dict != nil }) else {
                    throw MindMapArchiveError.invalidContent("Expected an array of sheets")
                }
                content = rows.compactMap(\.dict)
            }
        } else if let xml = resources["content.xml"] {
            content = try LegacyXmindXML.read(xml, styles: resources["styles.xml"])
            resources["aexus-legacy/content.xml"] = resources.removeValue(forKey: "content.xml")
        } else { throw MindMapArchiveError.missingContent }
        guard !content.isEmpty else { throw MindMapArchiveError.invalidContent("No sheets") }
        let decoder = JSONDecoder()
        let metadata = resources.removeValue(forKey: "metadata.json")
        let manifest = resources.removeValue(forKey: "manifest.json")
        var reader = XmindJSONReader(resources: resources)
        var workbook = Workbook(sheets: try content.map { try reader.sheet($0) })
        workbook.resources = resources
        if let metadata { workbook.metadata = try decoder.decode(JSONObject.self, from: metadata) }
        if let manifest { workbook.manifest = try decoder.decode(JSONObject.self, from: manifest) }
        return workbook
    }

    public static func save(_ book: Workbook, to url: URL) throws {
        var writer = XmindJSONWriter(resources: book.resources)
        let sheets = book.sheets.isEmpty ? [Sheet()] : book.sheets
        let content = sheets.map { writer.sheet($0) }
        var entries = writer.resources
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        entries["content.json"] = try DeepArchiveJSON.write(.array(content.map(JSONValue.object)))
        var metadata = book.metadata
        metadata["creator"] = metadata["creator"] ?? .object(["name": .string("Aexus Reader"), "version": .string("1.0")])
        let sheetIDs = sheets.map { $0.foreignID ?? $0.id.uuidString }
        if metadata["activeSheetId"]?.str.map({ sheetIDs.contains($0) }) != true {
            metadata["activeSheetId"] = .string(sheetIDs[0])
        }
        let activeID = metadata["activeSheetId"]?.str
        let activeSheet = sheets.first { ($0.foreignID ?? $0.id.uuidString) == activeID } ?? sheets[0]
        if let thumb = MindMapExport.thumbnailPNG(for: activeSheet, size: CGSize(width: 640, height: 400)) {
            entries["Thumbnails/thumbnail.png"] = thumb
        }
        entries["metadata.json"] = try encoder.encode(metadata)
        var manifest = book.manifest
        var fileEntries = manifest["file-entries"]?.dict ?? [:]
        for name in entries.keys { fileEntries[name] = fileEntries[name] ?? .object([:]) }
        manifest["file-entries"] = .object(fileEntries)
        entries["manifest.json"] = try encoder.encode(manifest)
        try ArchiveZIP.save(entries, to: url)
    }
}
