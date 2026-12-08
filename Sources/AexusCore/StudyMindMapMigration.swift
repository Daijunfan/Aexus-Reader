import CryptoKit
import Foundation
import MindMapCore

public struct StudyMindMapExportSelection: Equatable, Sendable {
    public let studyID: String
    public let focusedID: String?
    public let selectedIDs: Set<String>
    public var visibleTopicCount: Int?

    public init(studyID: String, focusedID: UUID?, selectedIDs: Set<UUID>, visibleTopicCount: Int? = nil) {
        self.studyID = studyID
        self.focusedID = focusedID?.uuidString
        self.selectedIDs = Set(selectedIDs.map(\.uuidString))
        self.visibleTopicCount = visibleTopicCount
    }
}

public enum StudyMindMapError: LocalizedError {
    case unavailableStudy, revisionConflict, unresolvedTopic(String), emptyScope

    public var errorDescription: String? {
        switch self {
        case .unavailableStudy: return "学习集不存在或已移入回收站"
        case .revisionConflict: return "脑图已在另一处修改，请重新读取后再保存"
        case .unresolvedTopic(let value): return "无法唯一定位脑图主题「\(value)」"
        case .emptyScope: return "所选范围内没有脑图主题"
        }
    }
}

public enum StudyMindMapMigration {
    private static let excerptKey = "aexus.margin.excerptIDs"
    private static let capturesKey = "aexus.margin.seenCaptures"
    static let legacyTopicKey = "aexus.margin.legacyNodeID"
    public static let legacyMapKey = "aexus.margin.childMapID"

    public static func topicID(_ legacyID: String) -> UUID {
        if let id = UUID(uuidString: legacyID) { return id }
        let bytes = Array(SHA256.hash(data: Data(legacyID.utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3],
                           bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11],
                           bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func strings(_ value: JSONValue?) -> [String] {
        guard case .array(let values)? = value else { return [] }
        return values.compactMap {
            guard case .string(let id) = $0 else { return nil }
            return id
        }
    }

    public static func excerptIDs(for topic: Topic) -> [String] {
        strings(topic.extras[excerptKey])
    }

    public static func topicIDs(in sheet: MindMapCore.Sheet, matching excerptIDs: Set<String>,
                                virtualGroups: [String: String] = [:]) -> Set<UUID> {
        guard !excerptIDs.isEmpty else { return [] }
        let matching = Set(excerptIDs.map { virtualGroups[$0] ?? $0 })
        return Set(sheet.allTopics.compactMap { topic in
            Self.excerptIDs(for: topic).contains { matching.contains(virtualGroups[$0] ?? $0) } ? topic.id : nil
        })
    }

    public static func captureIDs(in workbook: Workbook) -> Set<String> {
        Set(strings(workbook.metadata[capturesKey]))
    }

    public static func recordCaptures(_ ids: Set<String>, in workbook: inout Workbook) {
        workbook.metadata[capturesKey] = .array(ids.sorted().map(JSONValue.string))
    }

    public static func link(_ topic: inout Topic, to excerpts: [String]) {
        topic.extras[excerptKey] = .array(excerpts.map(JSONValue.string))
    }

    public static func legacyTopicID(_ legacyID: String, in sheet: MindMapCore.Sheet) -> UUID? {
        let id = topicID(legacyID)
        return sheet.find(id)?.id
            ?? sheet.allTopics.first { $0.extras[legacyTopicKey] == .string(legacyID) }?.id
    }

    public static func resolveTopics(_ selectors: Set<String>, in workbook: Workbook) throws -> [String: UUID] {
        guard !selectors.isEmpty else { return [:] }
        let topics = workbook.sheets.flatMap(\.allTopics)
        let byID = Dictionary(grouping: topics, by: \.id)
        func aliases(_ topic: Topic) -> [String] {
            var values = [topic.id.uuidString]
            if case .string(let legacy)? = topic.extras[legacyTopicKey] { values.append(legacy) }
            return values
        }
        var result: [String: UUID] = [:]
        for selector in selectors {
            let text = selector.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw StudyMindMapError.unresolvedTopic(selector) }
            if let matches = byID[topicID(text)], matches.count == 1 {
                result[selector] = matches[0].id
                continue
            }
            var matches = topics.filter { aliases($0).contains { $0.caseInsensitiveCompare(text) == .orderedSame } }
            if matches.isEmpty { matches = topics.filter { $0.title == text } }
            if matches.isEmpty {
                let prefix = text.lowercased()
                matches = topics.filter { aliases($0).contains { $0.lowercased().hasPrefix(prefix) } }
            }
            guard matches.count == 1 else { throw StudyMindMapError.unresolvedTopic(selector) }
            result[selector] = matches[0].id
        }
        return result
    }

    /// Visual exports can address either native topics or the IDs kept during
    /// migration. Disconnected selections remain disconnected in the image.
    public static func workbookForImage(_ workbook: Workbook, rootID: String?, selectedIDs: Set<String>?) throws -> Workbook {
        guard rootID != nil || selectedIDs != nil else { return workbook }
        let requested = (selectedIDs ?? []).union(rootID.map { [$0] } ?? [])
        let resolved = try resolveTopics(requested, in: workbook)
        let branchID = rootID.flatMap { resolved[$0] }
        let selection = selectedIDs.map { values in Set(values.compactMap { resolved[$0] }) }

        var result = workbook
        result.sheets = workbook.sheets.compactMap { sheet in
            let forest: [Topic]
            if let branchID {
                guard let branch = sheet.find(branchID) else { return nil }
                forest = [branch]
            } else {
                forest = [sheet.root] + sheet.floating
            }
            var heads: [Topic] = []
            if let selection {
                func trimmed(_ topic: Topic) -> Topic {
                    var copy = topic
                    copy.children = topic.children.filter { selection.contains($0.id) }.map(trimmed)
                    if !copy.children.isEmpty { copy.collapsed = false }
                    return copy
                }
                func gather(_ topic: Topic, parentSelected: Bool) {
                    let included = selection.contains(topic.id)
                    if included && !parentSelected { heads.append(trimmed(topic)) }
                    for child in topic.children { gather(child, parentSelected: included) }
                }
                for topic in forest { gather(topic, parentSelected: false) }
            } else {
                heads = forest
            }
            guard var root = heads.first else { return nil }
            root.position = nil
            if root.id == branchID { root.collapsed = false }
            var copy = sheet
            copy.root = root
            copy.floating = Array(heads.dropFirst())
            copy.skeleton = root.skeleton ?? sheet.skeleton
            let kept = Set(copy.allTopics.map(\.id))
            copy.relationships.removeAll { !kept.contains($0.source) || !kept.contains($0.target) }
            copy.boundaries.removeAll { $0.topics.isEmpty || !$0.topics.allSatisfy(kept.contains) }
            copy.summaries.removeAll { $0.topics.isEmpty || !$0.topics.allSatisfy(kept.contains) }
            return copy
        }
        guard !result.sheets.isEmpty else { throw StudyMindMapError.emptyScope }
        return result
    }

    public static func decodeWorkbook(_ data: Data) throws -> Workbook {
        let book = try JSONDecoder().decode(Workbook.self, from: data)
        guard !book.sheets.isEmpty else { throw AexusDatabaseError.encodingFailed }
        return book
    }

    /// The first open gives migrated topics stable identities. Subsequent
    /// opens share the same revision, including captures made without a GUI.
    public static func openWorkbook(studyID: String, database: AexusDatabase,
                                    expectedRevision: Int? = nil) throws -> (workbook: Workbook, revision: Int) {
        typealias Snapshot = (workbook: Workbook, revision: Int)
        func read(materialize: Bool) throws -> Snapshot? {
            guard let study = database.getStudySet(id: studyID), !study.isTrashed else { throw StudyMindMapError.unavailableStudy }
            let saved = try database.studyMindMap(id: studyID)
            if let expectedRevision {
                guard let saved, saved.revision == expectedRevision else { throw StudyMindMapError.revisionConflict }
                return (try decodeWorkbook(saved.payload), saved.revision)
            }
            if saved == nil && !materialize { return nil }
            var book = try saved.map { try decodeWorkbook($0.payload) } ?? makeWorkbook(for: study, database: database)
            let captured = database.listExcerpts(studySetID: studyID).filter { $0.linkedNodeID != nil }
            var seen = captureIDs(in: book)
            let pending = captured.filter { !seen.contains($0.id) }
            if let saved, pending.isEmpty { return (book, saved.revision) }
            guard materialize else { return nil }
            if !pending.isEmpty {
                let topics = pendingCaptureTopics(pending, in: book, virtualGroups: try database.virtualExcerptGroups(studySetID: studyID))
                if !topics.isEmpty {
                    let sheet = book.storedActiveSheetIndex
                    book.sheets[sheet].root.children.append(contentsOf: topics)
                    book.sheets[sheet].root.collapsed = false
                }
                seen.formUnion(pending.map(\.id))
            }
            recordCaptures(seen, in: &book)
            let data = try JSONEncoder().encode(book)
            guard let revision = try database.saveStudyMindMap(id: studyID, payload: data, expectedRevision: saved?.revision) else {
                throw StudyMindMapError.revisionConflict
            }
            return (book, revision)
        }
        if let current = try database.withReadSnapshot({ try read(materialize: false) }) { return current }
        return try database.inTransaction {
            guard let current = try read(materialize: true) else { throw StudyMindMapError.unavailableStudy }
            return current
        }
    }

    public static func saveCommandWorkbook(_ book: Workbook, studyID: String, expectedRevision: Int,
                                           database: AexusDatabase) throws {
        guard !book.sheets.isEmpty else { throw AexusDatabaseError.encodingFailed }
        let data = try JSONEncoder().encode(book)
        try database.inTransaction {
            guard try database.saveStudyMindMap(id: studyID, payload: data, expectedRevision: expectedRevision) != nil else {
                throw StudyMindMapError.revisionConflict
            }
        }
    }

    public static func makeWorkbook(for study: StudySet, database: AexusDatabase) -> Workbook {
        let nodes = database.listNodes(studySetID: study.id)
        let byCanvas = Dictionary(grouping: nodes, by: \.childMindMapOwnerID)
        let byExcerptNode = Dictionary(grouping: database.listExcerpts(studySetID: study.id), by: \.linkedNodeID)
        let frames = Dictionary(grouping: database.listFrames(studySetID: study.id), by: \.childMindMapOwnerID)
        let crossLinks = database.listCrossLinks(studySetID: study.id)
        var owners: [String?] = [nil]
        owners.append(contentsOf: nodes.filter(\.hasChildMindMap).map { Optional($0.id) })

        let sheets = owners.map { ownerID -> MindMapCore.Sheet in
            let title = ownerID.flatMap { id in nodes.first { $0.id == id }?.title } ?? study.title
            let scoped = byCanvas[ownerID, default: []]
            let ids = Set(scoped.map(\.id))
            let tree = Dictionary(grouping: scoped) { node in
                node.parentID.flatMap { ids.contains($0) ? $0 : nil }
            }
            var remaining = ids
            func resolvedTitle(for node: MindMapNode) -> String {
                guard node.excerptID != nil else { return node.title }
                let trimmedTitle = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let isTruncatedStub = trimmedTitle.hasSuffix("…") || trimmedTitle.hasSuffix("...")
                guard isTruncatedStub else { return node.title }
                let bodySource = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? (byExcerptNode[node.id, default: []].first?.text ?? "")
                    : node.bodyText
                let collapsedBody = bodySource
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                let stem = trimmedTitle.hasSuffix("...")
                    ? String(trimmedTitle.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                    : String(trimmedTitle.dropLast(1)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !stem.isEmpty, collapsedBody.count > stem.count, collapsedBody.hasPrefix(stem) else {
                    return node.title
                }
                return AexusTokens.deriveExcerptTopicTitle(from: collapsedBody, pageIndex: node.pageIndex ?? 0)
            }
            func convert(_ node: MindMapNode) -> Topic? {
                guard remaining.remove(node.id) != nil else { return nil }
                var topic = Topic(id: topicID(node.id), title: resolvedTitle(for: node),
                                  children: tree[node.id, default: []].compactMap(convert))
                topic.extras[legacyTopicKey] = .string(node.id)
                topic.notes = notes(body: node.bodyText, comments: node.comments)
                topic.labels = node.tags
                topic.collapsed = node.isCollapsed
                if study.layoutStyle == .freeform {
                    topic.position = CGPoint(x: node.x, y: node.y)
                }
                let images = [node.imagePath] + node.comments.map(\.imagePath)
                topic.image = firstImage(images.compactMap { $0 })
                let excerptIDs = [node.excerptID].compactMap { $0 } + node.mergedExcerptIDs
                    + byExcerptNode[node.id, default: []].map(\.id)
                if !excerptIDs.isEmpty {
                    link(&topic, to: excerptIDs.reduce(into: []) { if !$0.contains($1) { $0.append($1) } })
                }
                if node.excerptID != nil {
                    topic.style.fill = AexusTokens.swatch(node.colorIndex).cardHeader.hexString
                }
                return topic
            }
            var roots = tree[nil, default: []].compactMap(convert)
            // Imports can have unresolved parents or a cycle. Keep the content reachable.
            roots += scoped.compactMap(convert)
            let isFreeform = study.layoutStyle == .freeform
            let central = !isFreeform && roots.count == 1 && roots[0].title == title
                ? roots[0] : Topic(title: title, children: isFreeform ? [] : roots)
            var sheet = MindMapCore.Sheet(title: title, root: central)
            if isFreeform { sheet.floating = roots }
            switch study.layoutStyle {
            case .treeRight: sheet.skeleton = .tree
            case .framework: sheet.skeleton = .logic
            case .treeDown: sheet.skeleton = .organization
            case .radial, .freeform: sheet.skeleton = .mindmap
            }
            if let ownerID { sheet.extras[legacyMapKey] = .string(ownerID) }
            sheet.boundaries = frames[ownerID, default: []].compactMap { frame in
                let topics = frame.nodeIDs.filter(ids.contains).map(topicID)
                guard !topics.isEmpty else { return nil }
                var boundary = Boundary(topics: topics, title: frame.title)
                boundary.id = topicID(frame.id)
                return boundary
            }
            let linkPairs = crossLinks.filter { ids.contains($0.sourceNodeID) && ids.contains($0.targetNodeID) }
            sheet.relationships = linkPairs.map { link in
                var relationship = Relationship(source: topicID(link.sourceNodeID), target: topicID(link.targetNodeID),
                                                title: link.label)
                relationship.id = topicID(link.id)
                if link.style == .bidirectional { relationship.startArrow = "arrow" }
                if link.style == .dashed { relationship.lineStyle = "dashed" }
                return relationship
            }
            return sheet
        }
        return Workbook(sheets: sheets)
    }

    static func notes(body: String, comments: [CommentBlock]) -> String {
        let lines = comments.map { comment in
            comment.kind == .latex && !comment.content.isEmpty ? "$\(comment.content)$" : comment.content
        }
        return ([body] + lines).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Imported workbooks may already contain links that predate the capture journal.
    public static func pendingCaptureTopics(_ excerpts: [Excerpt], in book: Workbook, virtualGroups: [String: String] = [:]) -> [Topic] {
        let topics = book.sheets.flatMap(\.allTopics)
        var linked = Set(topics.flatMap(excerptIDs(for:)).map { virtualGroups[$0] ?? $0 })
        var existing = Set(topics.map(\.id))
        return excerpts.compactMap { excerpt in
            guard linked.insert(virtualGroups[excerpt.id] ?? excerpt.id).inserted else { return nil }
            let topic = makeCaptureTopic(excerpt, legacyID: excerpt.linkedNodeID, existingIDs: existing)
            existing.insert(topic.id)
            return topic
        }
    }

    public static func makeCaptureTopic(_ excerpt: Excerpt, legacyID: String?, existingIDs: Set<UUID>) -> Topic {
        let legacy = legacyID.map(StudyMindMapMigration.topicID)
        let id = legacy.flatMap { existingIDs.contains($0) ? nil : $0 } ?? UUID()
        let text = excerpt.text.isEmpty ? (excerpt.ocrText ?? "") : excerpt.text
        var topic = Topic(id: id, title: AexusTokens.deriveExcerptTopicTitle(from: text, pageIndex: excerpt.pageIndex))
        topic.notes = [text, excerpt.commentText ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        topic.labels = excerpt.tags
        topic.style.fill = AexusTokens.swatch(excerpt.colorIndex).cardHeader.hexString
        topic.image = excerpt.imagePath.flatMap { StudyMindMapMigration.firstImage([$0]) }
        StudyMindMapMigration.link(&topic, to: [excerpt.id])
        return topic
    }

    public static func firstImage(_ paths: [String]) -> Data? {
        paths.lazy.compactMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }.first
    }

    static func copyWorkbooks(sources: [StudySet], to destination: StudySet, database: AexusDatabase,
                              nodeIDs: [String: String], excerptIDs: [String: String]) throws {
        let saved = try sources.map { try database.studyMindMap(id: $0.id) }
        guard saved.contains(where: { $0 != nil }) else { return }
        let knownNodes = Dictionary(nodeIDs.map { (topicID($0.key), $0.value) },
                                    uniquingKeysWith: { first, _ in first })
        var result: Workbook?
        var captures: Set<String> = []
        for (study, snapshot) in zip(sources, saved) {
            var book = try snapshot.map { try decodeWorkbook($0.payload) } ?? makeWorkbook(for: study, database: database)
            let included = snapshot == nil ? database.listExcerpts(studySetID: study.id).filter { $0.linkedNodeID != nil }.map(\.id)
                : Array(captureIDs(in: book))
            captures.formUnion(included.compactMap { excerptIDs[$0] })
            func remap(_ topic: inout Topic) {
                let ids = Self.excerptIDs(for: topic).compactMap { excerptIDs[$0] }
                topic.extras[excerptKey] = ids.isEmpty ? nil : .array(ids.map(JSONValue.string))
                if case .string(let original)? = topic.extras[legacyTopicKey] {
                    topic.extras[legacyTopicKey] = nodeIDs[original].map(JSONValue.string)
                } else {
                    topic.extras[legacyTopicKey] = knownNodes[topic.id].map(JSONValue.string)
                }
                for index in topic.children.indices { remap(&topic.children[index]) }
            }
            for index in book.sheets.indices {
                var sheet = book.sheets[index]
                if case .string(let owner)? = sheet.extras[legacyMapKey] {
                    sheet.extras[legacyMapKey] = nodeIDs[owner].map(JSONValue.string)
                }
                remap(&sheet.root)
                for index in sheet.floating.indices { remap(&sheet.floating[index]) }
                book.sheets[index] = sheet
            }
            let copy = book.reidentified()
            if let existing = result {
                let rebased = copy.rebasingResources(against: existing)
                result?.sheets.append(contentsOf: rebased.sheets)
                result?.resources.merge(rebased.resources) { existing, _ in existing }
            } else {
                result = copy
            }
        }
        guard var result else { return }
        recordCaptures(captures, in: &result)
        let data = try JSONEncoder().encode(result)
        guard try database.saveStudyMindMap(id: destination.id, payload: data, expectedRevision: nil) != nil else {
            throw AexusDatabaseError.stepFailed("Cannot save copied study map")
        }
    }
}
