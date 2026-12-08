import CryptoKit
import Foundation
import MindMapCore

public enum LibraryMergeEntity: String, Codable, CaseIterable, Sendable {
    case folder, document, study, excerpt, annotation, paper, node, frame, link, flashcard, reviewLog, version
}

/// One namespace is shared by live rows, archived checkpoints, portable references
/// and review logs. An empty study owner is the document-only scope.
public struct LibraryMergeIdentities: Sendable {
    public let namespace: UUID
    public init(namespace: UUID = UUID()) { self.namespace = namespace }

    public func id(_ old: String, as kind: LibraryMergeEntity) -> String {
        guard !old.isEmpty else { return "" }
        let seed: String
        switch kind {
        case .node, .frame, .link:
            // mind-map migration already represents non-UUID legacy record IDs by this
            // digest-derived UUID; both public identity spellings must map together.
            seed = StudyMindMapMigration.topicID(old).uuidString
        default:
            seed = old
        }
        let digest = SHA256.hash(
            data: Data(
                ("aexus-library-copy-v1\u{0}" + namespace.uuidString + "\u{0}" + kind.rawValue + "\u{0}" + seed).utf8))
        var value = namespace.uuid
        withUnsafeMutableBytes(of: &value) { target in
            for (index, byte) in digest.prefix(16).enumerated() { target[index] = byte }
            target[6] = (target[6] & 0x0f) | 0x80
            target[8] = (target[8] & 0x3f) | 0x80
        }
        return UUID(uuid: value).uuidString
    }
}

public enum AexusLibraryMergeGraph {
    public static func versionOwner(_ owner: NotebookVersionOwner, identities: LibraryMergeIdentities)
        -> NotebookVersionOwner
    {
        .init(kind: owner.kind, id: identities.id(owner.id, as: owner.kind == .study ? .study : .document))
    }
}

extension AexusLibraryMergeGraph {
    typealias Object = [String: Any]
    private static let roles: [String: LibraryMergeEntity] = [
        "document-ref": .document, "topic": .node, "xmind-image": .node, "node": .node, "frame": .frame, "link": .link,
        "excerpt": .excerpt, "paper": .paper, "card": .flashcard, "annotation": .annotation, "log": .reviewLog,
    ]

    private static func keyID(_ input: Substring) throws -> String {
        var base = String(input).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base += String(repeating: "=", count: (4 - base.utf8.count % 4) % 4)
        guard let bytes = Data(base64Encoded: base), let id = String(data: bytes, encoding: .utf8), !id.isEmpty else {
            throw WholeLibraryBackupError.invalid("历史记录标识")
        }
        return id
    }

    private static func encodedID(_ value: String) -> String {
        Data(value.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(
            of: "+", with: "-"
        )
        .replacingOccurrences(of: "=", with: "")
    }

    public static func versionRecordName(_ name: String, identities: LibraryMergeIdentities) throws -> String {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let kind = roles[String(parts[0])] else { return name }
        return parts[0] + "/" + encodedID(identities.id(try keyID(parts[1]), as: kind))
    }

    public static func versionAssetRole(_ role: String, identities: LibraryMergeIdentities) throws -> String {
        let pieces = role.split(separator: "/", omittingEmptySubsequences: false)
        guard pieces.count >= 3, roles[String(pieces[0])] != nil else {
            throw WholeLibraryBackupError.invalid("无法识别的版本媒体引用")
        }
        let prefix = try versionRecordName(pieces.prefix(2).joined(separator: "/"), identities: identities)
        return prefix + "/" + pieces.dropFirst(2).joined(separator: "/")
    }

    static func json(_ data: Data) throws -> Object {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? Object else {
            throw WholeLibraryBackupError.invalid("合并记录")
        }
        return obj
    }

    static func encode(_ value: Any) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
    }

    private static func scalar(
        _ row: inout Object, _ key: String, _ kind: LibraryMergeEntity, _ ids: LibraryMergeIdentities
    ) {
        if let value = row[key] as? String { row[key] = ids.id(value, as: kind) }
    }

    private static func many(
        _ row: inout Object, _ key: String, _ kind: LibraryMergeEntity, _ ids: LibraryMergeIdentities
    ) {
        if let array = row[key] as? [String] { row[key] = array.map { ids.id($0, as: kind) } }
    }

    private static func nested(_ row: inout Object, _ key: String, _ change: (inout Object) throws -> Void) rethrows {
        if var value = row[key] as? Object {
            try change(&value)
            row[key] = value
        }
    }

    static func items(_ row: inout Object, _ key: String, _ change: (inout Object) throws -> Void) rethrows {
        if var array = row[key] as? [Object] {
            for i in array.indices { try change(&array[i]) }
            row[key] = array
        }
    }

    private static func asset(_ row: inout Object, _ key: String, _ ids: LibraryMergeIdentities) throws {
        let marker = "aexus-version-asset:"
        if let value = row[key] as? String, value.hasPrefix(marker) {
            row[key] = marker + (try versionAssetRole(String(value.dropFirst(marker.count)), identities: ids))
        }
    }

    private static func mapSelection(_ row: inout Object, _ ids: LibraryMergeIdentities) {
        scalar(&row, "documentID", .document, ids)
        many(&row, "excerptIDs", .excerpt, ids)
    }

    private static func pageReference(_ row: inout Object, _ ids: LibraryMergeIdentities) {
        scalar(&row, "documentID", .document, ids)
        // Occurrence IDs belong to the virtual document's own manifest. Keep them
        // in sync with the unchanged occurrenceID in subscriptions/attached anchors.
        nested(&row, "sourceSelection") { mapSelection(&$0, ids) }
        nested(&row, "selection") { mapSelection(&$0, ids) }
    }

    static func entity(_ row: inout Object, kind: LibraryMergeEntity, ids: LibraryMergeIdentities) throws {
        scalar(&row, "id", kind, ids)
        switch kind {
        case .folder: scalar(&row, "parentID", .folder, ids)
        case .document:
            scalar(&row, "folderID", .folder, ids)
            nested(&row, "virtualPDF") { layout in
                items(&layout, "pages") { pageReference(&$0, ids) }
                if let versions = layout["sourceVersions"] as? [String: String] {
                    layout["sourceVersions"] = Dictionary(
                        uniqueKeysWithValues: versions.map { (ids.id($0.key, as: .document), $0.value) })
                }
            }
        case .study:
            scalar(&row, "folderID", .folder, ids)
            scalar(&row, "activeDocumentID", .document, ids)
            many(&row, "documentIDs", .document, ids)
            if let states = row["inkLayersByDocument"] as? Object {
                row["inkLayersByDocument"] = Dictionary(
                    uniqueKeysWithValues: states.map { (ids.id($0.key, as: .document), $0.value) })
            }
            items(&row, "attachedNotebooks") {
                scalar(&$0, "sourceDocumentID", .document, ids)
                scalar(&$0, "notebookDocumentID", .document, ids)
            }
        case .excerpt, .annotation, .paper, .node, .frame, .link, .flashcard, .reviewLog:
            scalar(&row, "studySetID", .study, ids)
            // Only a known link field is transformed. Text, answers, diagram bytes
            // and app-defined JSON are opaque even if they contain an identical ID.
            switch kind {
            case .excerpt, .annotation:
                scalar(&row, "documentID", .document, ids)
                scalar(&row, "linkedNodeID", .node, ids)
                nested(&row, "attachedNotebookAnchor") { scalar(&$0, "sourceDocumentID", .document, ids) }
                if kind == .excerpt { try asset(&row, "imagePath", ids) }
            case .paper:
                scalar(&row, "documentID", .document, ids)
                scalar(&row, "sourceExcerptID", .excerpt, ids)
                try items(&row, "blocks") { try asset(&$0, "imagePath", ids) }
            case .node:
                scalar(&row, "documentID", .document, ids)
                scalar(&row, "excerptID", .excerpt, ids)
                scalar(&row, "parentID", .node, ids)
                scalar(&row, "childMindMapOwnerID", .node, ids)
                many(&row, "mergedExcerptIDs", .excerpt, ids)
                many(&row, "linkedNodeIDs", .node, ids)
                try asset(&row, "imagePath", ids)
                try items(&row, "comments") { try asset(&$0, "imagePath", ids) }
            case .frame:
                scalar(&row, "childMindMapOwnerID", .node, ids)
                many(&row, "nodeIDs", .node, ids)
            case .link:
                scalar(&row, "sourceNodeID", .node, ids)
                scalar(&row, "targetNodeID", .node, ids)
            case .flashcard:
                scalar(&row, "sourceNodeID", .node, ids)
                scalar(&row, "sourceExcerptID", .excerpt, ids)
                scalar(&row, "documentID", .document, ids)
                try asset(&row, "imagePath", ids)
            case .reviewLog: scalar(&row, "cardID", .flashcard, ids)
            default: break
            }
        case .version: break
        }
    }

    private static func nativeDetails(_ topic: inout Object, _ ids: LibraryMergeIdentities) throws {
        try nested(&topic, "extras") { extras in
            scalar(&extras, "aexus.margin.legacyNodeID", .node, ids)
            many(&extras, "aexus.margin.excerptIDs", .excerpt, ids)
            try nested(&extras, "aexus.margin.nodeDetails") { detail in
                scalar(&detail, "documentID", .document, ids)
                many(&detail, "linkedNodeIDs", .node, ids)
                try asset(&detail, "imagePath", ids)
                try items(&detail, "comments") { try asset(&$0, "imagePath", ids) }
            }
        }
    }

    static func workbook(_ book: inout Object, _ ids: LibraryMergeIdentities) throws {
        var aliases: [String: String] = [:]
        var ambiguous: Set<String> = []
        func register(_ alias: String, _ fresh: String) {
            if let existing = aliases[alias], existing != fresh {
                ambiguous.insert(alias)
            } else {
                aliases[alias] = fresh
            }
        }
        for sheet in book["sheets"] as? [Object] ?? [] {
            var stack = (sheet["root"] as? Object).map { [$0] } ?? []
            stack.append(contentsOf: sheet["floating"] as? [Object] ?? [])
            while let topic = stack.popLast() {
                if let id = topic["id"] as? String {
                    let fresh = ids.id(id, as: .node)
                    register(id, fresh)
                    if let foreign = topic["foreignID"] as? String { register(foreign, fresh) }
                }
                stack.append(contentsOf: topic["children"] as? [Object] ?? [])
            }
        }
        func topic(_ value: inout Object) throws {
            scalar(&value, "id", .node, ids)
            if let link = value["link"] as? String, link.lowercased().hasPrefix("xmind:#") {
                let text = String(link.dropFirst(7))
                let raw = text.removingPercentEncoding ?? text
                let key = aliases[raw] != nil ? raw : UUID(uuidString: raw)?.uuidString ?? raw
                if !ambiguous.contains(key), let target = aliases[key] { value["link"] = "xmind:#" + target }
            }
            try nativeDetails(&value, ids)
            try items(&value, "children", topic)
        }
        nested(&book, "metadata") { many(&$0, "aexus.margin.seenCaptures", .excerpt, ids) }
        try items(&book, "sheets") { sheet in
            try nested(&sheet, "root", topic)
            try items(&sheet, "floating", topic)
            items(&sheet, "relationships") {
                scalar(&$0, "id", .link, ids)
                scalar(&$0, "source", .node, ids)
                scalar(&$0, "target", .node, ids)
            }
            items(&sheet, "boundaries") {
                scalar(&$0, "id", .frame, ids)
                many(&$0, "topics", .node, ids)
            }
            items(&sheet, "summaries") { many(&$0, "topics", .node, ids) }
            nested(&sheet, "extras") { extra in
                scalar(&extra, "aexus.margin.childMapID", .node, ids)
                nested(&extra, "__aexusCloneProvenance") { provenance in
                    if let topics = provenance["topics"] as? [String: String] {
                        var moved: [String: String] = [:]
                        for (old, target) in topics {
                            let key = aliases[old] ?? old
                            moved[key] = aliases[target] ?? target
                        }
                        provenance["topics"] = moved
                    }
                }
            }
        }
    }

    static func virtualMember(_ value: inout Object, _ ids: LibraryMergeIdentities) {
        scalar(&value, "excerptID", .excerpt, ids)
        scalar(&value, "groupID", .excerpt, ids)
        scalar(&value, "studySetID", .study, ids)
        scalar(&value, "documentID", .document, ids)
        scalar(&value, "linkedNodeID", .node, ids)
    }

    static func filter(_ value: inout Object, _ ids: LibraryMergeIdentities) {
        for key in ["ids", "excerptIDs"] {
            if let old = value[key] as? [String] { value[key] = Set(old.map { ids.id($0, as: .excerpt) }).sorted() }
        }
    }

    public static func versionRecord(
        name: String, data: Data, identities ids: LibraryMergeIdentities,
        in database: AexusDatabase? = nil
    ) throws -> (name: String, data: Data) {
        let newName = try versionRecordName(name, identities: ids)
        if name.hasPrefix("xmind-resource/") || name.hasPrefix("xmind-image/")
            || ["format", "xmind-resource-names", "study-cover", "document"].contains(name)
        {
            return (newName, data)
        }
        var row = try json(data)
        if name == "xmind" {
            try workbook(&row, ids)
        } else if name == "study" {
            try entity(&row, kind: .study, ids: ids)
        } else if name == "virtual-links" {
            items(&row, "members") { virtualMember(&$0, ids) }
            items(&row, "pages") { page in
                scalar(&page, "source", .document, ids)
                scalar(&page, "destination", .document, ids)
                scalar(&page, "scope", .study, ids)
                items(&page, "filters") { filter(&$0, ids) }
            }
        } else if name.hasPrefix("document-ref/") {
            scalar(&row, "id", .document, ids)
            items(&row, "occurrences") { pageReference(&$0, ids) }
            if let database {
                for key in ["file", "original", "base"] {
                    guard let original = row[key] as? String, !original.isEmpty,
                        let path = database.getSetting(forKey: LibraryBackupPaths.aliasKey(original))
                    else { continue }
                    guard LibraryBackupPaths.valid(path), let slash = path.firstIndex(of: "/") else {
                        throw WholeLibraryBackupError.invalid("历史合并来源路径")
                    }
                    let prefix = path[..<slash] == "ManagedDocuments" ? "managed:" : "media:"
                    row[key] = prefix + String(path[path.index(after: slash)...])
                }
            }
        } else if let category = name.split(separator: "/").first, let kind = roles[String(category)] {
            try entity(&row, kind: kind, ids: ids)
        } else {
            throw WholeLibraryBackupError.invalid("不支持的历史内容：\(name)")
        }
        return (newName, try encode(row))
    }
}
