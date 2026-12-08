import AppKit
import Foundation
import MindMapCore
import MindMapCodec

/// One native pasteboard item carries a complete branch selection, its contained
/// annotations, and an indented text outline for other applications.
@MainActor public enum TopicClipboard {
    private static let selectionType = NSPasteboard.PasteboardType("com.aexus.mindmap.selection")
    private static let groupType = NSPasteboard.PasteboardType("com.aexus.mindmap.topics")
    private static let singleType = NSPasteboard.PasteboardType("com.aexus.mindmap.topic")
    private static let svgPasteboardType = NSPasteboard.PasteboardType("public.svg-image")
    private static var activePasteboard = NSPasteboard.general

    public enum CopyFormat: String, Sendable {
        case markdown
        case mermaid
        case png
        case svg
    }

    /// Scope clipboard actions to a named pasteboard during offscreen replay.
    /// Nested scopes and throwing operations always restore their predecessor.
    public static func withPasteboard<T>(
        _ pasteboard: NSPasteboard, operation: () throws -> T
    ) rethrows -> T {
        let previous = activePasteboard
        activePasteboard = pasteboard
        defer { activePasteboard = previous }
        return try operation()
    }

    private struct SelectionPayload: Codable {
        var version = 1
        var topics: [Topic]
        var relationships: [Relationship] = []
        var boundaries: [Boundary] = []
        var summaries: [Summary] = []
        var resources: [String: Data] = [:]
        var nativeExtras: [String: JSONValue] = [:]
        var resourceManifest: [String: JSONValue] = [:]

        init(topics: [Topic], relationships: [Relationship] = [],
             boundaries: [Boundary] = [], summaries: [Summary] = [],
             resources: [String: Data] = [:], nativeExtras: [String: JSONValue] = [:],
             resourceManifest: [String: JSONValue] = [:]) {
            self.topics = topics
            self.relationships = relationships
            self.boundaries = boundaries
            self.summaries = summaries
            self.resources = resources
            self.nativeExtras = nativeExtras
            self.resourceManifest = resourceManifest
        }

        init(capsule: Sheet, resources: [String: Data], resourceManifest: [String: JSONValue]) {
            self.init(topics: capsule.root.children, relationships: capsule.relationships,
                      boundaries: capsule.boundaries, summaries: capsule.summaries,
                      resources: resources, nativeExtras: capsule.extras,
                      resourceManifest: resourceManifest)
        }

        var capsule: Sheet {
            var sheet = Sheet(root: Topic(title: "Clipboard", children: topics))
            sheet.relationships = relationships
            sheet.boundaries = boundaries
            sheet.summaries = summaries
            sheet.extras = nativeExtras
            return sheet
        }

        private enum CodingKeys: String, CodingKey {
            case version, topics, relationships, boundaries, summaries, resources, nativeExtras, resourceManifest
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
            topics = try values.decode([Topic].self, forKey: .topics)
            relationships = try values.decodeIfPresent([Relationship].self, forKey: .relationships) ?? []
            boundaries = try values.decodeIfPresent([Boundary].self, forKey: .boundaries) ?? []
            summaries = try values.decodeIfPresent([Summary].self, forKey: .summaries) ?? []
            // Older v1 payloads did not carry resources. Their native topics and
            // annotations must keep decoding instead of falling back to text.
            resources = try values.decodeIfPresent([String: Data].self, forKey: .resources) ?? [:]
            nativeExtras = try values.decodeIfPresent([String: JSONValue].self, forKey: .nativeExtras) ?? [:]
            resourceManifest = try values.decodeIfPresent([String: JSONValue].self, forKey: .resourceManifest) ?? [:]
        }
    }

    private struct BranchNode {
        var topic: Topic
        let parent: Int?
    }

    /// Legacy callers can still copy a forest without providing its sheet.
    public static func copy(_ topics: [Topic]) {
        _ = write(SelectionPayload(topics: rootTopics(topics)))
    }

    /// Include only annotations whose complete membership is in the selection.
    /// Partially selected boundaries and cross-selection relationships stay in
    /// the source sheet instead of turning into misleading, incomplete copies.
    /// A successful result lets Cut remove the originals only after copying.
    @discardableResult
    public static func copy(from store: MindStore, excludingCentralTopic: Bool = false) -> Bool {
        // Cut has a different root contract from Copy. Resolve its forest from
        // a value selection so observers never see a temporary selection change.
        let selection = excludingCentralTopic
            ? store.selection.subtracting([store.sheet.root.id]) : store.selection
        var topics: [Topic] = []
        var pendingTopics = Array(([store.sheet.root] + store.sheet.floating).reversed())
        while let topic = pendingTopics.popLast() {
            if selection.contains(topic.id) { topics.append(topic) }
            else { pendingTopics.append(contentsOf: topic.children.reversed()) }
        }
        guard !topics.isEmpty else { return false }
        // Native summary payloads may belong to an unselected parent or only to
        // a sheet origin carrier. Codec captures those proven origins without
        // copying the unselected graph or interpreting arbitrary vendor fields.
        let capsule = ArchiveClipboard.capture(topics: topics, from: store.sheet)
        let resources = WorkbookResourceTransfer.referencedResources(in: capsule, from: store.workbook.resources)
        var manifest: [String: JSONValue] = [:]
        if case .object(let entries)? = store.workbook.manifest["file-entries"] {
            let selected = entries.filter { resources[$0.key] != nil }
            if !selected.isEmpty { manifest["file-entries"] = .object(selected) }
        }
        let payload = SelectionPayload(capsule: capsule, resources: resources, resourceManifest: manifest)
        return write(payload)
    }

    /// Copy exactly the removable forest, then remove it in one existing store
    /// transaction. Root-only Cut leaves both clipboard and history untouched;
    /// a failed pasteboard write preserves the original selection and content.
    @discardableResult
    public static func cut(from store: MindStore) -> Bool {
        guard !store.selection.subtracting([store.sheet.root.id]).isEmpty,
              copy(from: store, excludingCentralTopic: true) else { return false }
        store.deleteSelection()
        return true
    }

    private static func write(_ payload: SelectionPayload) -> Bool {
        let encoder = JSONEncoder()
        // Finish every native representation before replacing the pasteboard.
        // Cut must never succeed after silently omitting rich annotations.
        guard let first = payload.topics.first,
              let selection = try? encoder.encode(payload),
              let group = try? encoder.encode(payload.topics),
              let single = try? encoder.encode(first) else { return false }
        let item = NSPasteboardItem()
        item.setData(selection, forType: selectionType)
        // Keep both older native formats readable by previous app versions.
        item.setData(group, forType: groupType)
        item.setData(single, forType: singleType)
        item.setString(outlineText(payload.topics), forType: .string)
        let pasteboard = activePasteboard
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    public static func paste(into store: MindStore) {
        let pasteboard = activePasteboard
        let decoder = JSONDecoder()
        if let data = pasteboard.data(forType: selectionType),
           let payload = try? decoder.decode(SelectionPayload.self, from: data),
           payload.version == 1, !payload.topics.isEmpty {
            insert(payload, into: store)
        } else if let data = pasteboard.data(forType: groupType),
                  let topics = try? decoder.decode([Topic].self, from: data), !topics.isEmpty {
            insert(SelectionPayload(topics: topics), into: store)
        } else if let data = pasteboard.data(forType: singleType),
                  let topic = try? decoder.decode(Topic.self, from: data) {
            insert(SelectionPayload(topics: [topic]), into: store)
        } else if let image = bitmapImage(on: pasteboard) {
            // Native branch representations retain priority over image previews.
            // Plain bitmap copies use the same topic-media contract as Insert Image.
            let target = store.selectedID.flatMap { store.sheet.find($0)?.id }
                ?? store.sheet.root.id
            var updated = false
            store.modifySheet { sheet in
                updated = sheet.update(target) { topic in
                    topic.image = image.data
                    topic.resetImageDisplaySize()
                    topic.setImageIntrinsicSize(image.size)
                }
                guard updated else { return }
                // Visibility belongs to the same undo step as the pasted image.
                sheet.revealAncestors(of: target)
            }
            if updated { store.selection = [target] }
        } else if let text = pasteboard.string(forType: .string) {
            if let subtrees = MindCodeDSL.parseSubtrees(text), !subtrees.isEmpty {
                let targetID = store.selectedID.flatMap { store.sheet.find($0)?.id }
                    ?? store.sheet.root.id
                let inserted = store.pasteTopics(subtrees, under: targetID)
                if !inserted.isEmpty {
                    store.editingID = nil
                }
                return
            }
            let topics = outlineTopics(text)
            guard !topics.isEmpty else { return }
            insert(SelectionPayload(topics: topics), into: store)
        }
    }

    /// Copy a single topic branch to the active pasteboard in the requested format.
    @discardableResult
    public static func copyBranch(_ topicID: UUID, from store: MindStore, as format: CopyFormat) -> Bool {
        guard let topic = store.sheet.find(topicID) else { return false }
        switch format {
        case .markdown:
            return writeString(MindCodeDSL.serializeBranch(topic, language: .markdown))
        case .mermaid:
            return writeString(MindCodeDSL.serializeBranch(topic, language: .mermaid))
        case .png:
            guard let png = try? MindMapExport.pngData(
                for: store.workbook, sheetID: store.sheet.id, branchID: topic.id, scale: 2.0
            ) else { return false }
            return writePNGImage(png)
        case .svg:
            guard let svg = try? MindMapExport.svgString(
                for: store.workbook, sheetID: store.sheet.id, branchID: topic.id
            ) else { return false }
            return writeSVG(svg)
        }
    }

    /// Copy the active sheet (full map) to the active pasteboard in the requested format.
    @discardableResult
    public static func copyMap(from store: MindStore, as format: CopyFormat) -> Bool {
        switch format {
        case .markdown:
            return writeString(MindCodeDSL.serialize(store.sheet, language: .markdown))
        case .mermaid:
            return writeString(MindCodeDSL.serialize(store.sheet, language: .mermaid))
        case .png:
            guard let png = try? MindMapExport.pngData(
                for: store.workbook, sheetID: store.sheet.id, branchID: nil, scale: 2.0
            ) else { return false }
            return writePNGImage(png)
        case .svg:
            guard let svg = try? MindMapExport.svgString(
                for: store.workbook, sheetID: store.sheet.id, branchID: nil
            ) else { return false }
            return writeSVG(svg)
        }
    }

    private static func writeString(_ text: String) -> Bool {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        let pasteboard = activePasteboard
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    private static func writeSVG(_ svg: String) -> Bool {
        let item = NSPasteboardItem()
        item.setString(svg, forType: .string)
        if let data = svg.data(using: .utf8) {
            item.setData(data, forType: svgPasteboardType)
        }
        let pasteboard = activePasteboard
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    private static func writePNGImage(_ pngData: Data) -> Bool {
        let item = NSPasteboardItem()
        item.setData(pngData, forType: .png)
        if let tiff = NSBitmapImageRep(data: pngData)?.tiffRepresentation
            ?? NSImage(data: pngData)?.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        let pasteboard = activePasteboard
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    /// Screenshot and image editors commonly publish PNG or TIFF without text.
    /// Keep PNG bytes intact and normalize TIFF to the archive's supported PNG
    /// representation before opening an undo transaction or replacing any image.
    private static func bitmapImage(on pasteboard: NSPasteboard) -> (data: Data, size: CGSize)? {
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            guard let source = pasteboard.data(forType: type) else { continue }
            let data: Data
            if type == .png {
                data = source
            } else {
                guard let bitmap = NSBitmapImageRep(data: source),
                      let png = bitmap.representation(using: .png, properties: [:]) else { continue }
                data = png
            }
            guard let image = NSImage(data: data), image.isValid,
                  TopicMedia.isValidImageSize(image.size) else { continue }
            return (data: data, size: image.size)
        }
        return nil
    }

    private static func insert(_ source: SelectionPayload, into store: MindStore) {
        guard !source.topics.isEmpty else { return }
        // An isolated capsule consumes its own clone provenance before merging.
        // A sheet-wide source->copy map cannot represent repeat pastes safely.
        var normalized = source.capsule
        normalized.root.children = rootTopics(source.topics)
        let captured = ArchiveClipboard.capture(topics: normalized.root.children, from: normalized)
        var capsule = ArchiveClipboard.materialize(captured)
        capsule.root.children = clearingPositions(capsule.root.children)
        capsule.relationships = capsule.relationships.map { original in
            var relation = original
            relation.control1 = nil
            relation.control2 = nil
            return relation
        }
        guard !capsule.root.children.isEmpty else { return }
        var incoming = Workbook(sheets: [capsule])
        incoming.resources = source.resources
        incoming.manifest = source.resourceManifest
        let transfer = incoming.rebasingResources(against: store.workbook)
        capsule = transfer.sheets[0]
        let topics = capsule.root.children
        let active = store.sheet
        let sheetIndex = store.sheetIndex
        let parent = store.selectedID.flatMap { active.find($0) == nil ? nil : $0 }
            ?? active.root.id
        var inserted = false
        // The complete graph, native origins, descriptors and bytes share one
        // undo transaction. Destination resources retain their original bytes.
        store.transact { workbook in
            guard workbook.sheets.indices.contains(sheetIndex) else { return }
            var sheet = workbook.sheets[sheetIndex]
            // Consume any pending destination clone bridge before new graph IDs
            // enter that namespace. Codec merges only proven native payloads.
            ArchiveClipboard.mergeNativePayload(from: capsule, into: &sheet)
            inserted = sheet.update(parent) {
                $0.children.append(contentsOf: topics)
                $0.collapsed = false
            }
            guard inserted else { return }
            sheet.revealAncestors(of: topics[0].id)
            sheet.relationships.append(contentsOf: capsule.relationships)
            sheet.boundaries.append(contentsOf: capsule.boundaries)
            sheet.summaries.append(contentsOf: capsule.summaries)
            workbook.sheets[sheetIndex] = sheet
            workbook.resources.merge(transfer.resources, uniquingKeysWith: { existing, _ in existing })
            if case .object(let incomingEntries)? = transfer.manifest["file-entries"], !incomingEntries.isEmpty {
                switch workbook.manifest["file-entries"] {
                case nil:
                    workbook.manifest["file-entries"] = .object(incomingEntries)
                case .object(let existing)?:
                    var entries = existing
                    entries.merge(incomingEntries, uniquingKeysWith: { existing, _ in existing })
                    workbook.manifest["file-entries"] = .object(entries)
                default:
                    // An opaque destination value is not an empty descriptor map.
                    // Preserve it while still inserting graph and resource bytes.
                    break
                }
            }
        }
        if inserted {
            store.selection = Set(topics.map(\.id))
            store.editingID = nil
        }
    }

    /// Normalize legacy forests before assigning identities. A descendant root
    /// belongs to its selected ancestor even when it occurs first in the input.
    /// Retain the caller's order for independent roots, matching Core's copy rule.
    private static func rootTopics(_ topics: [Topic]) -> [Topic] {
        guard topics.count > 1 else { return topics }
        let rootIDs = Set(topics.map(\.id))
        var nestedRoots: Set<UUID> = []
        var visited: Set<UUID> = []
        var pending = topics.flatMap(\.children)
        while let topic = pending.popLast() {
            guard visited.insert(topic.id).inserted else { continue }
            if rootIDs.contains(topic.id) { nestedRoots.insert(topic.id) }
            pending.append(contentsOf: topic.children)
        }
        var included: Set<UUID> = []
        return topics.filter {
            !nestedRoots.contains($0.id) && included.insert($0.id).inserted
        }
    }

    /// Clipboard attachment changes the branch's coordinate system. Identity
    /// and native provenance are handled by Codec/Core; clear only positions
    /// here, iteratively, retaining sibling order and every native payload.
    private static func clearingPositions(_ topics: [Topic]) -> [Topic] {
        var nodes: [BranchNode] = []
        var pending: [(Topic, Int?)] = topics.reversed().map { ($0, nil) }
        while let (original, parent) = pending.popLast() {
            var topic = original
            topic.position = nil
            topic.children = []
            let index = nodes.count
            nodes.append(BranchNode(topic: topic, parent: parent))
            for child in original.children.reversed() { pending.append((child, index)) }
        }
        return assemble(nodes)
    }

    /// Parents precede children. Reverse assembly avoids recursive mutation
    /// and restores the original sibling order once per node.
    private static func assemble(_ source: [BranchNode]) -> [Topic] {
        var nodes = source
        var roots: [Topic] = []
        for index in nodes.indices.reversed() {
            nodes[index].topic.children.reverse()
            let node = nodes[index]
            if let parent = node.parent {
                nodes[parent].topic.children.append(node.topic)
            } else {
                roots.append(node.topic)
            }
        }
        return Array(roots.reversed())
    }

    private static func outlineText(_ topics: [Topic]) -> String {
        var lines: [String] = []
        var pending = topics.reversed().map { ($0, 0) }
        while let (topic, depth) = pending.popLast() {
            let title = topic.title.components(separatedBy: .newlines).joined(separator: " ")
                .replacingOccurrences(of: "\t", with: " ")
            lines.append(String(repeating: "\t", count: depth) + title)
            for child in topic.children.reversed() { pending.append((child, depth + 1)) }
        }
        return lines.joined(separator: "\n")
    }

    /// Nonempty lines become topics. Increased leading indentation nests under
    /// the preceding line; indentation decreases return to the matching level.
    /// Tabs use four columns, while existing space-indented outlines also work.
    private static func outlineTopics(_ text: String) -> [Topic] {
        var nodes: [BranchNode] = []
        var ancestors: [(indent: Int, index: Int)] = []
        for line in text.components(separatedBy: .newlines) {
            var indent = 0
            var start = line.startIndex
            while start < line.endIndex {
                let character = line[start]
                if character == "\t" { indent += 4 - indent % 4 }
                else if character == " " { indent += 1 }
                else { break }
                start = line.index(after: start)
            }
            let title = String(line[start...]).trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { continue }
            while let last = ancestors.last, last.indent >= indent {
                ancestors.removeLast()
            }
            let parent = ancestors.last?.index
            let index = nodes.count
            nodes.append(BranchNode(topic: Topic(title: title), parent: parent))
            ancestors.append((indent, index))
        }
        return assemble(nodes)
    }
}
