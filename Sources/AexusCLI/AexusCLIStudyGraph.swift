import Foundation
import AexusCore
import MindMapCore

/// Command-scoped view of the graph. A saved workbook owns topic identity and
/// structure. Unopened older studies continue to use their original rows.
final class AexusCLIStudyGraph {
    private final class NativeStudy {
        let projection: StudyMindMapNodeProjection
        let revision: Int
        let legacyIDs: Set<String>
        let nativeIDs: [String: UUID]
        let sheetIndices: [UUID: Int]
        var order: [String]
        var nodes: [String: MindMapNode]
        var editedNodes = false
        var clones: [String: String] = [:]
        var book: Workbook

        init(book: Workbook, revision: Int, study: StudySet, raw: [MindMapNode], excerpts: [Excerpt], includeLayout: Bool) {
            let projection = StudyMindMapNodeProjection(workbook: book, study: study, legacyNodes: raw, excerpts: excerpts, includeLayout: includeLayout)
            self.projection = projection
            self.revision = revision
            self.book = book
            self.legacyIDs = Set(raw.map(\.id))
            self.order = projection.nodes.map(\.id)
            self.nodes = Dictionary(uniqueKeysWithValues: projection.nodes.map { ($0.id, $0) })
            var nativeIDs: [String: UUID] = [:]
            var sheetIndices: [UUID: Int] = [:]
            for (index, sheet) in book.sheets.enumerated() {
                for topic in sheet.allTopics {
                    if let id = projection.nodeID(forTopicID: topic.id) { nativeIDs[id] = topic.id }
                    sheetIndices[topic.id] = index
                }
            }
            self.nativeIDs = nativeIDs
            self.sheetIndices = sheetIndices
        }

        var orderedNodes: [MindMapNode] { order.compactMap { nodes[$0] } }
    }

    private let db: AexusDatabase
    private let includeLayout: Bool
    private var maps: [String: NativeStudy] = [:]
    private var legacyStudies: Set<String> = []
    private var pendingUndo: (studyID: String, name: String, layoutChange: (from: MindMapLayoutStyle, to: MindMapLayoutStyle)?)?
    private var writing = false
    private var dirty: Set<String> = []

    init(database: AexusDatabase, includeLayout: Bool = false) {
        db = database
        self.includeLayout = includeLayout
    }

    private func native(_ id: String) throws -> NativeStudy? {
        if let map = maps[id] { return map }
        if legacyStudies.contains(id) { return nil }
        guard try db.studyMindMapRevision(id: id) != nil, let study = db.getStudySet(id: id), !study.isTrashed else {
            legacyStudies.insert(id)
            return nil
        }
        let (book, revision) = try StudyMindMapMigration.openWorkbook(studyID: id, database: db)
        let map = NativeStudy(book: book, revision: revision, study: study,
                              raw: db.listNodes(studySetID: id), excerpts: db.listExcerpts(studySetID: id), includeLayout: includeLayout)
        maps[id] = map
        return map
    }

    func hasWorkbook(studySetID: String) throws -> Bool { try native(studySetID) != nil }

    func listNodes(studySetID: String) throws -> [MindMapNode] {
        try native(studySetID)?.orderedNodes ?? db.listNodes(studySetID: studySetID)
    }

    func getNode(id: String, studySetID: String) throws -> MindMapNode? {
        if let map = try native(studySetID) { return map.nodes[id] }
        guard let node = db.getNode(id: id), node.studySetID == studySetID else { return nil }
        return node
    }

    func resolveNode(idOrPrefix value: String, studySetID: String?) throws -> MindMapNode? {
        let studies = studySetID.map { [$0] } ?? db.listStudySets(includeTrashed: false).map(\.id)
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let studySetID, let map = try native(studySetID) {
            if let node = map.nodes[text] { return node }
            if let uuid = UUID(uuidString: text), let id = map.projection.nodeID(forTopicID: uuid) { return map.nodes[id] }
        }
        let prefix = text.lowercased()
        var exact: [MindMapNode] = [], names: [MindMapNode] = [], prefixes: [MindMapNode] = []
        for id in studies {
            let map = try native(id)
            for node in map?.orderedNodes ?? db.listNodes(studySetID: id) {
                let alias = map?.nativeIDs[node.id]?.uuidString
                if node.id.caseInsensitiveCompare(text) == .orderedSame || alias?.caseInsensitiveCompare(text) == .orderedSame {
                    exact.append(node)
                } else if node.title == text {
                    names.append(node)
                } else if node.id.lowercased().hasPrefix(prefix) || alias?.lowercased().hasPrefix(prefix) == true {
                    prefixes.append(node)
                }
            }
        }
        let matches = !exact.isEmpty ? exact : !names.isEmpty ? names : prefixes
        return matches.count == 1 ? matches.first : nil
    }

    func recordUndo(studySetID: String, actionName: String, layoutChange: (from: MindMapLayoutStyle, to: MindMapLayoutStyle)? = nil) {
        pendingUndo = (studySetID, actionName, layoutChange)
    }

    /// Flush before existing CLI code announces success. The SQLite transaction
    /// covers side effects on excerpts, undo history and the workbook's CAS.
    func transaction(_ work: () throws -> Void) throws {
        if writing { try work(); return }
        try db.inTransaction {
            writing = true
            defer { writing = false }
            let undo = pendingUndo
            pendingUndo = nil
            var undoID: String?
            if let undo {
                if legacyStudies.contains(undo.studyID), try db.studyMindMapRevision(id: undo.studyID) != nil {
                    throw StudyMindMapError.revisionConflict
                }
                undoID = try AexusCLIUndoCommand.recordOfflineSnapshotChecked(in: db, studySetID: undo.studyID, documentID: nil, actionName: undo.name, layoutChange: undo.layoutChange)
            }
            try work()
            for id in dirty {
                guard let map = maps[id], let stored = try db.studyMindMap(id: id), stored.revision == map.revision else {
                    throw StudyMindMapError.revisionConflict
                }
                let result = map.editedNodes
                    ? try map.projection.applying(nodes: map.orderedNodes, to: map.book, clonedFrom: map.clones)
                    : map.book
                guard let revision = try db.saveStudyMindMap(id: id, payload: JSONEncoder().encode(result), expectedRevision: stored.revision)
                else { throw StudyMindMapError.revisionConflict }
                if undo?.studyID == id, let undoID {
                    try AexusCLIUndoCommand.attachWorkbookChange(in: db, studySetID: id, undoID: undoID,
                                                                  previous: stored, committedRevision: revision)
                }
                // A subsequent read in this command must see the newly committed model.
                maps.removeValue(forKey: id)
            }
            if let undo, let undoID {
                try AexusCLIUndoCommand.finishVirtualRowSnapshot(id: undoID, studySetID: undo.studyID, documentID: nil, in: db)
            }
            dirty.removeAll()
        }
    }

    func upsertNode(_ node: MindMapNode, clonedFrom: String? = nil) throws {
        try transaction {
            guard let map = try native(node.studySetID) else { try db.upsertNode(node); return }
            if map.nodes[node.id] == nil { map.order.append(node.id) }
            map.nodes[node.id] = node
            if let clonedFrom { map.clones[node.id] = clonedFrom }
            map.editedNodes = true
            dirty.insert(node.studySetID)
            if map.legacyIDs.contains(node.id) { try db.upsertNode(node) }
        }
    }

    func deleteNode(id: String, studySetID: String) throws {
        try transaction {
            guard let map = try native(studySetID) else { try db.deleteNode(id: id); return }
            map.nodes.removeValue(forKey: id)
            map.editedNodes = true
            dirty.insert(studySetID)
            if map.legacyIDs.contains(id) { try db.deleteNode(id: id) }
        }
    }

    func acknowledgeCaptures(_ ids: Set<String>, studySetID: String) throws {
        guard !ids.isEmpty, let map = try native(studySetID) else { return }
        let seen = StudyMindMapMigration.captureIDs(in: map.book)
        if !ids.isSubset(of: seen) {
            StudyMindMapMigration.recordCaptures(seen.union(ids), in: &map.book)
            dirty.insert(studySetID)
        }
    }

    func activeRoot(studySetID: String) throws -> String? {
        guard let map = try native(studySetID) else { return nil }
        return map.projection.nodeID(forTopicID: map.book.sheets[map.book.storedActiveSheetIndex].root.id)
    }

    func setLayout(_ style: MindMapLayoutStyle, studySetID: String) throws {
        guard let map = try native(studySetID) else { return }
        let i = map.book.storedActiveSheetIndex
        let previous = map.book.sheets[i].skeleton
        switch style {
        case .treeRight: map.book.sheets[i].skeleton = .tree
        case .framework: map.book.sheets[i].skeleton = .logic
        case .treeDown: map.book.sheets[i].skeleton = .organization
        case .freeform, .radial: map.book.sheets[i].skeleton = .mindmap
        }
        if map.book.sheets[i].skeleton != previous { dirty.insert(studySetID) }
    }
}

extension AexusCLIStudyGraph {
    func listFrames(studySetID: String) throws -> [MindMapFrame] {
        let raw = db.listFrames(studySetID: studySetID)
        guard let map = try native(studySetID) else { return raw }
        return map.projection.frames(in: map.book, studySetID: studySetID, legacy: raw)
    }

    func upsertFrame(_ frame: MindMapFrame) throws {
        try transaction {
            if let map = try native(frame.studySetID), !frame.nodeIDs.isEmpty {
                let ids = frame.nodeIDs.compactMap { map.nativeIDs[$0] }
                guard ids.count == frame.nodeIDs.count, let first = ids.first, let i = map.sheetIndices[first],
                      ids.allSatisfy({ map.sheetIndices[$0] == i }) else {
                    throw AexusCLIError.invalidInput("A boundary's topics must belong to one worksheet.")
                }
                var boundary = Boundary(topics: ids, title: frame.title)
                boundary.id = StudyMindMapMigration.topicID(frame.id)
                boundary.borderColor = AexusTokens.swatch(frame.colorIndex).base.hexString
                map.book.sheets[i].boundaries.append(boundary)
                dirty.insert(frame.studySetID)
            }
            try db.upsertFrame(frame)
        }
    }

    func deleteFrame(_ frame: MindMapFrame) throws {
        try transaction {
            if let map = try native(frame.studySetID) {
                let id = StudyMindMapMigration.topicID(frame.id)
                for i in map.book.sheets.indices where map.book.sheets[i].boundaries.contains(where: { $0.id == id }) {
                    map.book.sheets[i].boundaries.removeAll { $0.id == id }
                    dirty.insert(frame.studySetID)
                }
            }
            if db.getFrame(id: frame.id)?.studySetID == frame.studySetID { try db.deleteFrame(id: frame.id) }
        }
    }

    func listCrossLinks(studySetID: String) throws -> [CrossLink] {
        let raw = db.listCrossLinks(studySetID: studySetID)
        guard let map = try native(studySetID) else { return raw }
        return map.projection.crossLinks(in: map.book, studySetID: studySetID, legacy: raw)
    }

    func upsertCrossLink(_ link: CrossLink) throws {
        try transaction {
            if let map = try native(link.studySetID) {
                guard let source = map.nativeIDs[link.sourceNodeID], let target = map.nativeIDs[link.targetNodeID],
                      let i = map.sheetIndices[source], map.sheetIndices[target] == i else {
                    throw AexusCLIError.invalidInput("A relationship's topics must belong to one worksheet.")
                }
                var edge = Relationship(source: source, target: target, title: link.label)
                edge.id = StudyMindMapMigration.topicID(link.id)
                edge.lineColor = AexusTokens.swatch(link.colorIndex).base.hexString
                if link.style == .bidirectional { edge.startArrow = "arrow" }
                if link.style == .dashed { edge.lineStyle = "dashed" }
                map.book.sheets[i].relationships.append(edge)
                dirty.insert(link.studySetID)
            }
            try db.upsertCrossLink(link)
        }
    }

    func deleteCrossLink(_ link: CrossLink) throws {
        try transaction {
            if let map = try native(link.studySetID) {
                let id = StudyMindMapMigration.topicID(link.id)
                for i in map.book.sheets.indices where map.book.sheets[i].relationships.contains(where: { $0.id == id }) {
                    map.book.sheets[i].relationships.removeAll { $0.id == id }
                    dirty.insert(link.studySetID)
                }
            }
            if db.getCrossLink(id: link.id)?.studySetID == link.studySetID { try db.deleteCrossLink(id: link.id) }
        }
    }


}
