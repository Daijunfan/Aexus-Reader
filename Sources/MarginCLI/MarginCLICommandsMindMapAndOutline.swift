import Foundation
import CoreGraphics
import MarginCore
import MindMapEngine

// MARK: - CLI Commands: `mindmap` (`node`, `card`), `frame`, `link`, `outline`

public enum MarginCLICommandsMindMapAndOutline {

    public struct MindMapTreeNodeItem: Codable, Sendable {
        public let id: String
        public let parentID: String?
        public let childMindMapOwnerID: String?
        public let hasChildMindMap: Bool
        public let title: String
        public let bodyText: String
        public let colorIndex: Int
        public let colorHex: String
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double
        public let isCollapsed: Bool
        public let sortOrder: Int
        public let documentID: String?
        public let pageIndex: Int?
        public let excerptID: String?
        public let mergedExcerptIDs: [String]
        public let commentCount: Int
        public let tags: [String]
        public let depth: Int
        public let children: [MindMapTreeNodeItem]
    }

    public struct OutlineTreeItem: Codable, Sendable {
        public let id: String
        public let title: String
        public let bodyPreview: String
        public let colorIndex: Int
        public let isCollapsed: Bool
        public let pageIndex: Int?
        public let children: [OutlineTreeItem]
    }

    public static func runMindMap(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        try runNode(cmd: cmd, db: db, fmt: fmt)
    }

    public static func runNode(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        let geometryCommands = ["tree", "hierarchy", "list", "ls", "get", "info", "show", "node-get", "focus", "node-focus",
                                "frame", "frames", "frame-add", "frame-create", "frame-list"]
        let subcommand = cmd.positional(1)?.lowercased() ?? "tree"
        let needsLayout = geometryCommands.contains(subcommand) && (fmt.globals.format != .quiet || subcommand.hasPrefix("frame"))
        let command = Commands(db: db, includeLayout: needsLayout)
        try command.runNode(cmd: cmd, db: db, fmt: fmt)
    }

    public static func runFrame(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        try Commands(db: db, includeLayout: true).runFrame(cmd: cmd, db: db, fmt: fmt)
    }

    public static func runLink(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        try Commands(db: db).runLink(cmd: cmd, db: db, fmt: fmt)
    }

    public static func runOutline(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        try Commands(db: db).runOutline(cmd: cmd, db: db, fmt: fmt)
    }

    // MARK: - Public & Internal Resolution Helpers

    public static func requireStudySetID(cmd: MarginCLIParsedCommand, db: MarginDatabase) throws -> String {
        if let explicitID = try optionalStudySetID(cmd: cmd, db: db) { return explicitID }
        if let activeID = db.getSetting(forKey: "active_studyset_id"),
           let activeSS = db.getStudySet(id: activeID),
           !activeSS.isTrashed {
            return activeSS.id
        }
        let sets = db.listStudySets(includeTrashed: false)
        if sets.count == 1 { return sets[0].id }
        throw MarginCLIError.usage("Choose a StudySet with --studyset <id>; no unambiguous active StudySet is available.")
    }

    public static func optionalStudySetID(cmd: MarginCLIParsedCommand, db: MarginDatabase) throws -> String? {
        guard let raw = cmd.flag("studyset", "studyset-id", "s") else {
            if cmd.hasFlag("studyset", "studyset-id", "s") {
                throw MarginCLIError.usage("--studyset requires a study set ID or a unique title/prefix.")
            }
            return nil
        }
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarginCLIError.invalidInput("--studyset cannot be empty.")
        }
        guard let ss = MarginCLICommandsDocAndExcerpt.resolveStudySet(idOrPrefix: raw, in: db), !ss.isTrashed else {
            throw MarginCLIError.notFound("StudySet '\(raw)' not found or ambiguous. Use its complete ID.")
        }
        return ss.id
    }

    public static func resolveNode(idOrPrefix: String, studySetID: String? = nil, in db: MarginDatabase) -> MindMapNode? {
        try? MarginCLIStudyGraph(database: db).resolveNode(idOrPrefix: idOrPrefix, studySetID: studySetID)
    }

}

// One command shares a single view of a study, including edits made in its transaction.
private final class Commands {
    typealias MindMapTreeNodeItem = MarginCLICommandsMindMapAndOutline.MindMapTreeNodeItem
    typealias OutlineTreeItem = MarginCLICommandsMindMapAndOutline.OutlineTreeItem
    private let graph: MarginCLIStudyGraph

    init(db: MarginDatabase, includeLayout: Bool = false) { graph = MarginCLIStudyGraph(database: db, includeLayout: includeLayout) }

    func runNode(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let primary = cmd.positional(0)?.lowercased() ?? "node"
        let defaultSub = (primary == "mindmap" || primary == "map") ? "tree" : "list"
        let sub = cmd.positional(1)?.lowercased() ?? defaultSub

        switch sub {
        case "tree", "hierarchy":
            try executeMindMapTree(cmd: cmd, db: db, fmt: fmt)

        case "list", "ls":
            let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
            var items = try graph.listNodes(studySetID: ssID)
            if let parentID = cmd.flag("parent", "parent-id") {
                if parentID.lowercased() == "root" || parentID.lowercased() == "none" {
                    items = items.filter { $0.parentID == nil }
                } else if let resolvedParent = try graph.resolveNode(idOrPrefix: parentID, studySetID: ssID) {
                    items = items.filter { $0.parentID == resolvedParent.id }
                } else {
                    items = items.filter { $0.parentID == parentID }
                }
            }
            if let rawColor = cmd.flag("color", "c") {
                guard let colorIdx = MarginCLISyncBridge.parseColorIndex(rawColor) else {
                    throw MarginCLIError.invalidInput("Invalid color '\(rawColor)'. Expected 0..15 or MN4 swatch name.")
                }
                items = items.filter { $0.colorIndex == colorIdx }
            }
            if let tag = cmd.flag("tag") {
                let cleaned = tag.hasPrefix("#") ? String(tag.dropFirst()) : tag
                items = items.filter { $0.tags.contains(cleaned) }
            }
            var documentSources: Set<String> = []
            if let resolvedDocID = try MarginCLICommandsDocAndExcerpt.optionalDocumentID(cmd: cmd, db: db) {
                let criterion = MindMapFilterCriteria(documentIDs: [resolvedDocID])
                documentSources = try relatedSources(for: criterion, studyID: ssID, db: db)
                items = items.filter { criterion.matchesDocument(of: $0, through: documentSources) }
            }
            if cmd.hasFlag("only-cloze", "has-cloze", "cloze") || cmd.hasFlag("only-comments", "has-comments") || cmd.flag("query", "q") != nil {
                let excerptsByID = Dictionary(uniqueKeysWithValues: db.listExcerpts(studySetID: ssID).map { ($0.id, $0) })
                let criteria = try buildFilterCriteria(cmd: cmd, db: db, allowPositionalQueryAt: nil)
                items = items.filter { node in
                    let linkedEx = node.excerptID.flatMap { excerptsByID[$0] }
                    return criteria.matches(node: node, excerpt: linkedEx,
                                            additionalExcerpts: node.mergedExcerptIDs.compactMap { excerptsByID[$0] }, documentSourceIDs: documentSources)
                }
            }

            let rows = fmt.globals.format == .table ? items.map { n in
                [
                    n.id,
                    n.parentID ?? "root",
                    n.title + (n.isCollapsed ? " [+]" : ""),
                    fmt.colorChip(n.colorIndex),
                    String(format: "(%.0f,%.0f)", n.x, n.y),
                    "\(n.comments.count)",
                    n.tags.joined(separator: ",")
                ]
            } : []
            try fmt.emitList(
                items,
                quietIds: items.map(\.id),
                headers: ["ID", "PARENT", "TITLE", "COLOR", "POS", "CMTS", "TAGS"],
                rows: rows,
                emptyMessage: "No MindMap nodes found.",
                footer: "Total: \(items.count) node(s)."
            )

        case "node-get", "get", "info", "show":
            try executeNodeGet(cmd: cmd, db: db, fmt: fmt)

        case "node-create", "create", "add":
            try executeNodeCreate(cmd: cmd, db: db, fmt: fmt)

        case "node-edit", "node-update", "update", "edit", "set":
            try executeNodeEdit(cmd: cmd, db: db, fmt: fmt)

        case "node-reparent", "reparent", "move":
            try executeNodeReparent(cmd: cmd, db: db, fmt: fmt)

        case "node-merge", "merge":
            try executeNodeMerge(cmd: cmd, db: db, fmt: fmt)

        case "node-focus", "focus":
            try executeNodeFocus(cmd: cmd, db: db, fmt: fmt)

        case "frame-create", "frame-add":
            let shifted = shiftCommand(cmd: cmd, newPrimary: "frame", newSub: "create", dropCount: 2)
            try runFrame(cmd: shifted, db: db, fmt: fmt)

        case "frame-list", "frames":
            let shifted = shiftCommand(cmd: cmd, newPrimary: "frame", newSub: "list", dropCount: 2)
            try runFrame(cmd: shifted, db: db, fmt: fmt)

        case "frame-delete", "frame-rm":
            let shifted = shiftCommand(cmd: cmd, newPrimary: "frame", newSub: "delete", dropCount: 2)
            try runFrame(cmd: shifted, db: db, fmt: fmt)

        case "frame":
            let action = cmd.positional(2)?.lowercased() ?? "list"
            let shifted = shiftCommand(cmd: cmd, newPrimary: "frame", newSub: action, dropCount: 3)
            try runFrame(cmd: shifted, db: db, fmt: fmt)

        case "link-create", "link-add":
            let shifted = shiftCommand(cmd: cmd, newPrimary: "link", newSub: "create", dropCount: 2)
            try runLink(cmd: shifted, db: db, fmt: fmt)

        case "link-list", "links":
            let shifted = shiftCommand(cmd: cmd, newPrimary: "link", newSub: "list", dropCount: 2)
            try runLink(cmd: shifted, db: db, fmt: fmt)

        case "link-delete", "link-rm":
            let shifted = shiftCommand(cmd: cmd, newPrimary: "link", newSub: "delete", dropCount: 2)
            try runLink(cmd: shifted, db: db, fmt: fmt)

        case "link":
            let action = cmd.positional(2)?.lowercased() ?? "list"
            let shifted = shiftCommand(cmd: cmd, newPrimary: "link", newSub: action, dropCount: 3)
            try runLink(cmd: shifted, db: db, fmt: fmt)

        case "layout-mode", "layout":
            try executeMindMapLayout(cmd: cmd, db: db, fmt: fmt)

        case "filter":
            try executeMindMapFilter(cmd: cmd, db: db, fmt: fmt)

        case "stats", "summary":
            try executeMindMapStats(cmd: cmd, db: db, fmt: fmt)

        case "comment-add", "comment":
            try executeNodeCommentAdd(cmd: cmd, db: db, fmt: fmt)

        case "tag-add", "tag":
            try executeNodeTagMutation(cmd: cmd, db: db, fmt: fmt)

        case "child-map", "submap":
            let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard var root = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
                throw MarginCLIError.notFound("Node '\(id)' not found.")
            }
            let allNodes = try graph.listNodes(studySetID: root.studySetID)
            let sameScopeDescIDs = collectSameScopeDescendantIDs(of: root.id, in: allNodes)
            graph.recordUndo(studySetID: root.studySetID, actionName: "转换为子脑图")
            try graph.transaction {
                root.hasChildMindMap = true
                root.updatedAt = Date()
                try graph.upsertNode(root)
                for var desc in allNodes where sameScopeDescIDs.contains(desc.id) {
                    desc.childMindMapOwnerID = root.id
                    desc.updatedAt = Date()
                    try graph.upsertNode(desc)
                }
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                root,
                quietId: root.id,
                title: "Converted Branch to Child MindMap",
                fields: [("Root Node ID", root.id), ("Title", root.title), ("Sub-Canvas Descendants", "\(sameScopeDescIDs.count)")]
            )

        case "fold", "collapse", "unfold", "expand":
            let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard var node = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
                throw MarginCLIError.notFound("Node '\(id)' not found.")
            }
            let nextCollapsed = (sub == "fold" || sub == "collapse")
            graph.recordUndo(studySetID: node.studySetID, actionName: nextCollapsed ? "折叠节点" : "展开节点")
            node.isCollapsed = nextCollapsed
            node.updatedAt = Date()
            try graph.upsertNode(node)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                node,
                quietId: node.id,
                title: nextCollapsed ? "Collapsed MindMap Node" : "Expanded MindMap Node",
                fields: [("Node ID", node.id), ("Title", node.title), ("Collapsed", "\(node.isCollapsed)")]
            )

        case "verify-linkage", "linkage":
            let sock = cmd.globals.sockPath.map(MarginCLIPaths.expand) ?? MarginCLIPaths.defaultSocketPath(env: cmd.env)
            try MarginCLILiveAppCommand.runVerifyLinkage(cmd: cmd, db: db, socketPath: sock, fmt: fmt)

        case "node-clone", "clone":
            try executeNodeClone(cmd: cmd, db: db, fmt: fmt)

        case "node-delete", "delete", "rm":
            try executeNodeDelete(cmd: cmd, db: db, fmt: fmt)

        default:
            throw MarginCLIError.usage(
                "Unknown '\(primary)' subcommand '\(sub)'. Expected: tree | list | node-get | node-create | node-edit | node-reparent | node-merge | node-focus | frame-create | frame-list | frame-delete | link-create | link-list | link-delete | layout-mode | filter | stats | comment-add | tag-add | child-map | clone | delete"
            )
        }
    }

    // MARK: - 2. `aexus-margin frame` (`frames`)

    func runFrame(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let sub = cmd.positional(1)?.lowercased() ?? "list"
        switch sub {
        case "create", "add":
            let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
            let title = cmd.flag("title", "t") ?? cmd.positional(2) ?? "知识分组"
            let rawNodeTokens = cmd.csvFlags("nodes", "node")
            var members: [MindMapNode] = []
            var seenMemberIDs = Set<String>()
            for tok in rawNodeTokens {
                guard let resolved = try graph.resolveNode(idOrPrefix: tok, studySetID: ssID) else {
                    throw MarginCLIError.notFound("Frame member node '\(tok)' not found in StudySet '\(ssID)'.")
                }
                if seenMemberIDs.insert(resolved.id).inserted {
                    members.append(resolved)
                }
            }
            let codableRect: CodableRect
            if let r = try cmd.rectFlag("rect", "bounds") {
                codableRect = CodableRect(x: r.0, y: r.1, width: r.2, height: r.3)
            } else if let first = members.first {
                let unionRect = members.dropFirst().reduce(first.frameRect) { $0.union($1.frameRect) }.insetBy(dx: -26, dy: -32)
                codableRect = CodableRect(unionRect)
            } else {
                codableRect = CodableRect(x: 100, y: 100, width: 420, height: 260)
            }
            let colorIdx: Int = try {
                guard let rawColor = cmd.flag("color", "c") else { return 7 }
                guard let parsed = MarginCLISyncBridge.parseColorIndex(rawColor) else {
                    throw MarginCLIError.invalidInput("Invalid color '\(rawColor)'. Expected 0..15 or MN4 swatch name.")
                }
                return parsed
            }()
            let frame = MindMapFrame(
                studySetID: ssID,
                title: title,
                nodeIDs: members.map(\.id),
                rect: codableRect,
                colorIndex: colorIdx
            )
            graph.recordUndo(studySetID: frame.studySetID, actionName: "新建分组框")
            try graph.upsertFrame(frame)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                frame,
                quietId: frame.id,
                title: "Created MindMap Frame",
                fields: [("ID", frame.id), ("Title", frame.title), ("Nodes", "\(frame.nodeIDs.count)"), ("Color", fmt.colorChip(frame.colorIndex))]
            )

        case "list", "ls":
            let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
            let frames = try graph.listFrames(studySetID: ssID)
            let rows = frames.map { f in
                [f.id, f.title, "\(f.nodeIDs.count)", fmt.colorChip(f.colorIndex), String(format: "(%.0f,%.0f %.0fx%.0f)", f.rect.x, f.rect.y, f.rect.width, f.rect.height)]
            }
            try fmt.emitList(frames, quietIds: frames.map(\.id), headers: ["ID", "TITLE", "NODES", "COLOR", "RECT"], rows: rows, emptyMessage: "No frames found.")

        case "delete", "rm":
            let id = try cmd.requireID(at: 2, flags: ["frame", "id"], label: "frame-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let candidateStudySetIDs: [String] = explicitSS.map { [$0] } ?? db.listStudySets(includeTrashed: true).map(\.id)
            var matchedFrame: MindMapFrame? = nil
            for candSS in candidateStudySetIDs {
                let pool = try graph.listFrames(studySetID: candSS)
                if let hit = pool.first(where: { $0.id == id }) ?? pool.first(where: { $0.id.hasPrefix(id) || $0.title == id }) {
                    matchedFrame = hit
                    break
                }
            }
            guard let frameToDelete = matchedFrame else {
                throw MarginCLIError.notFound("Frame '\(id)' not found.")
            }
            graph.recordUndo(studySetID: frameToDelete.studySetID, actionName: "删除分组框")
            try graph.deleteFrame(frameToDelete)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            struct DelFrame: Codable { let id: String; let deleted: Bool }
            try fmt.emitObject(DelFrame(id: frameToDelete.id, deleted: true), quietId: frameToDelete.id, title: "Deleted Frame", fields: [("ID", frameToDelete.id)])

        default:
            throw MarginCLIError.usage("Unknown 'frame' subcommand '\(sub)'. Expected: create | list | delete")
        }
    }

    // MARK: - 3. `aexus-margin link` (`links`)

    func runLink(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let sub = cmd.positional(1)?.lowercased() ?? "list"
        switch sub {
        case "create", "add":
            let rawFrom = cmd.flag("from", "source") ?? cmd.positional(2)
            let rawTo = cmd.flag("to", "target") ?? cmd.positional(3)
            guard let rawFrom, let rawTo else {
                throw MarginCLIError.usage("Usage: aexus-margin link create [--studyset <id>] --from <node-id> --to <node-id> [--label <str>] [--style curvedArrow|bidirectional|dashed]")
            }
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard let fromNode = try graph.resolveNode(idOrPrefix: rawFrom, studySetID: explicitSS),
                  let toNode = try graph.resolveNode(idOrPrefix: rawTo, studySetID: explicitSS ?? fromNode.studySetID),
                  fromNode.studySetID == toNode.studySetID else {
                throw MarginCLIError.notFound("Source or target MindMap node not found in the same StudySet.")
            }
            guard fromNode.id != toNode.id else {
                throw MarginCLIError.invalidInput("Cannot create a self cross-link on node '\(fromNode.id)'.")
            }
            let ssID = explicitSS ?? fromNode.studySetID
            let style: CrossLinkStyle = try {
                if cmd.hasFlag("bidirectional") { return .bidirectional }
                if let raw = cmd.flag("style") {
                    switch raw.lowercased() {
                    case "curvedarrow", "curved", "arrow", "single": return .curvedArrow
                    case "bidirectional", "both", "double": return .bidirectional
                    case "dashed", "dash": return .dashed
                    default:
                        if let parsed = CrossLinkStyle(rawValue: raw) { return parsed }
                        throw MarginCLIError.invalidInput("Invalid cross-link style '\(raw)'. Expected: curvedArrow | bidirectional | dashed")
                    }
                }
                return .curvedArrow
            }()
            let colorIdx: Int = try {
                guard let rawColor = cmd.flag("color", "c") else { return 8 }
                guard let parsed = MarginCLISyncBridge.parseColorIndex(rawColor) else {
                    throw MarginCLIError.invalidInput("Invalid color '\(rawColor)'. Expected 0..15 or MN4 swatch name.")
                }
                return parsed
            }()
            let link = CrossLink(
                studySetID: ssID,
                sourceNodeID: fromNode.id,
                targetNodeID: toNode.id,
                label: cmd.flag("label", "title") ?? "",
                colorIndex: colorIdx,
                style: style
            )
            graph.recordUndo(studySetID: link.studySetID, actionName: "新建交叉链接")
            try graph.transaction {
                try graph.upsertCrossLink(link)
                if var src = try graph.getNode(id: fromNode.id, studySetID: ssID), !src.linkedNodeIDs.contains(toNode.id) {
                    src.linkedNodeIDs.append(toNode.id)
                    src.updatedAt = Date()
                    try graph.upsertNode(src)
                }
                if var dst = try graph.getNode(id: toNode.id, studySetID: ssID), !dst.linkedNodeIDs.contains(fromNode.id) {
                    dst.linkedNodeIDs.append(fromNode.id)
                    dst.updatedAt = Date()
                    try graph.upsertNode(dst)
                }
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                link,
                quietId: link.id,
                title: "Created Cross-Link",
                fields: [("ID", link.id), ("From", fromNode.title), ("To", toNode.title), ("Style", link.style.rawValue), ("Label", link.label.isEmpty ? "—" : link.label)]
            )

        case "list", "ls":
            let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
            let links = try graph.listCrossLinks(studySetID: ssID)
            let rows = links.map { l in
                [l.id, l.sourceNodeID, l.targetNodeID, l.style.rawValue, l.label]
            }
            try fmt.emitList(links, quietIds: links.map(\.id), headers: ["ID", "FROM NODE", "TO NODE", "STYLE", "LABEL"], rows: rows, emptyMessage: "No cross-links found.")

        case "delete", "rm":
            let id = try cmd.requireID(at: 2, flags: ["link", "id"], label: "link-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let candidateStudySetIDs: [String] = explicitSS.map { [$0] } ?? db.listStudySets(includeTrashed: true).map(\.id)
            var matchedLink: CrossLink? = nil
            for candSS in candidateStudySetIDs {
                let links = try graph.listCrossLinks(studySetID: candSS)
                if let exact = links.first(where: { $0.id == id }) ?? links.first(where: { $0.id.hasPrefix(id) }) {
                    matchedLink = exact
                    break
                }
            }
            guard let existing = matchedLink else {
                throw MarginCLIError.notFound("Cross-link '\(id)' not found.")
            }
            let resolvedID = existing.id
            graph.recordUndo(studySetID: existing.studySetID, actionName: "删除交叉链接")
            try graph.transaction {
                try graph.deleteCrossLink(existing)
                let remaining = try graph.listCrossLinks(studySetID: existing.studySetID)
                let stillConnected = remaining.contains {
                    ($0.sourceNodeID == existing.sourceNodeID && $0.targetNodeID == existing.targetNodeID) ||
                    ($0.sourceNodeID == existing.targetNodeID && $0.targetNodeID == existing.sourceNodeID)
                }
                if !stillConnected {
                    if var src = try graph.getNode(id: existing.sourceNodeID, studySetID: existing.studySetID), src.linkedNodeIDs.contains(existing.targetNodeID) {
                        src.linkedNodeIDs.removeAll { $0 == existing.targetNodeID }
                        src.updatedAt = Date()
                        try graph.upsertNode(src)
                    }
                    if var dst = try graph.getNode(id: existing.targetNodeID, studySetID: existing.studySetID), dst.linkedNodeIDs.contains(existing.sourceNodeID) {
                        dst.linkedNodeIDs.removeAll { $0 == existing.sourceNodeID }
                        dst.updatedAt = Date()
                        try graph.upsertNode(dst)
                    }
                }
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            struct DelLink: Codable { let id: String; let deleted: Bool }
            try fmt.emitObject(DelLink(id: resolvedID, deleted: true), quietId: resolvedID, title: "Deleted Cross-Link", fields: [("ID", resolvedID)])

        default:
            throw MarginCLIError.usage("Unknown 'link' subcommand '\(sub)'. Expected: create | list | delete")
        }
    }

    // MARK: - 4. `aexus-margin outline` (`outlines`)

    func runOutline(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let sub = cmd.positional(1)?.lowercased() ?? "tree"
        switch sub {
        case "tree", "list", "ls":
            let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
            let maxDepth = cmd.intFlag("max-depth", "depth") ?? 64
            let includeCollapsed = cmd.hasFlag("all", "include-collapsed", "expand-all")
            let nodes = try graph.listNodes(studySetID: ssID).sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                return $0.createdAt < $1.createdAt
            }
            let allIDs = Set(nodes.map(\.id))
            var childrenMap: [String: [MindMapNode]] = [:]
            var roots: [MindMapNode] = []
            for n in nodes {
                let candidateParent = n.parentID ?? n.childMindMapOwnerID
                if let pid = candidateParent, allIDs.contains(pid), pid != n.id {
                    childrenMap[pid, default: []].append(n)
                } else {
                    roots.append(n)
                }
            }
            if let customRootRaw = cmd.flag("root", "branch"), !customRootRaw.isEmpty {
                guard let customRoot = try graph.resolveNode(idOrPrefix: customRootRaw, studySetID: ssID) else {
                    throw MarginCLIError.notFound("Outline root node '\(customRootRaw)' not found in StudySet '\(ssID)'.")
                }
                roots = [customRoot]
            } else if cmd.hasFlag("focused"),
                      let focusedBranchID = db.getSetting(forKey: "focused_branch_\(ssID)"),
                      !focusedBranchID.isEmpty,
                      let focusedRoot = nodes.first(where: { $0.id == focusedBranchID }) {
                roots = [focusedRoot]
            }

            var flatRows: [[String]] = []
            var visibleIDs: [String] = []
            func buildTree(_ n: MindMapNode, depth: Int) -> OutlineTreeItem {
                visibleIDs.append(n.id)
                if fmt.globals.format == .table {
                    let indent = depth == 0 ? "" : String(repeating: "  ", count: depth) + "├─ "
                    let foldMark = n.isCollapsed ? " [+]" : ""
                    flatRows.append([
                        n.id,
                        "\(indent)\(n.title)\(foldMark)",
                        n.pageIndex.map { "P.\($0 + 1)" } ?? "—",
                        String(n.bodyText.replacingOccurrences(of: "\n", with: " ").prefix(42))
                    ])
                }
                let kids: [OutlineTreeItem]
                if (!includeCollapsed && n.isCollapsed) || depth >= maxDepth {
                    kids = []
                } else {
                    kids = (childrenMap[n.id] ?? []).map { buildTree($0, depth: depth + 1) }
                }
                return OutlineTreeItem(
                    id: n.id,
                    title: n.title,
                    bodyPreview: String(n.bodyText.prefix(120)),
                    colorIndex: n.colorIndex,
                    isCollapsed: n.isCollapsed,
                    pageIndex: n.pageIndex,
                    children: kids
                )
            }
            let tree = roots.map { buildTree($0, depth: 0) }
            try fmt.emitList(
                tree,
                quietIds: visibleIDs,
                headers: ["NODE ID", "OUTLINE HIERARCHY", "PAGE", "EXCERPT / BODY"],
                rows: flatRows,
                emptyMessage: "Outline is empty.",
                footer: "Showing \(visibleIDs.count) of \(nodes.count) node(s)."
            )

        case "node-get", "get", "info", "show":
            try executeNodeGet(cmd: cmd, db: db, fmt: fmt)

        case "node-create", "create", "add":
            try executeNodeCreate(cmd: cmd, db: db, fmt: fmt)

        case "node-edit", "node-update", "update", "edit", "set":
            try executeNodeEdit(cmd: cmd, db: db, fmt: fmt)

        case "node-reparent", "reparent", "move":
            try executeNodeReparent(cmd: cmd, db: db, fmt: fmt)

        case "node-merge", "merge":
            try executeNodeMerge(cmd: cmd, db: db, fmt: fmt)

        case "node-focus", "focus":
            try executeNodeFocus(cmd: cmd, db: db, fmt: fmt)

        case "node-delete", "delete", "rm":
            try executeNodeDelete(cmd: cmd, db: db, fmt: fmt)

        case "indent":
            let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard var current = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
                throw MarginCLIError.notFound("Node '\(id)' not found.")
            }
            let all = try graph.listNodes(studySetID: current.studySetID)
            let siblings = all
                .filter { $0.parentID == current.parentID && $0.childMindMapOwnerID == current.childMindMapOwnerID }
                .sorted { $0.sortOrder < $1.sortOrder }
            guard let idx = siblings.firstIndex(where: { $0.id == current.id }), idx > 0 else {
                throw MarginCLIError.invalidInput("Cannot indent node '\(current.title)': it has no preceding sibling.")
            }
            let prevSibling = siblings[idx - 1]
            let previousOwnerID = current.childMindMapOwnerID
            let targetOwnerID: String? = prevSibling.hasChildMindMap ? prevSibling.id : prevSibling.childMindMapOwnerID
            var newSiblings = all
                .filter { $0.parentID == prevSibling.id && $0.id != current.id && $0.childMindMapOwnerID == targetOwnerID }
                .sorted { $0.sortOrder < $1.sortOrder }
            current.parentID = prevSibling.id
            current.childMindMapOwnerID = targetOwnerID
            current.sortOrder = newSiblings.count
            current.updatedAt = Date()
            newSiblings.append(current)
            graph.recordUndo(studySetID: current.studySetID, actionName: "大纲缩进")
            try graph.transaction {
                for (i, var s) in newSiblings.enumerated() {
                    s.sortOrder = i
                    s.updatedAt = Date()
                    try graph.upsertNode(s)
                }
                var affectedOldOwners: Set<String> = previousOwnerID.map { [$0] } ?? []
                if previousOwnerID != targetOwnerID {
                    try propagateChildMindMapScope(
                        fromRootIDs: [current.id],
                        in: current.studySetID,
                        db: db,
                        affectedOldOwnerIDs: &affectedOldOwners
                    )
                }
                try reconcileEmptyChildMindMapOwners(
                    affectedOldOwners,
                    excluding: targetOwnerID.map { [$0] } ?? [],
                    in: current.studySetID,
                    db: db
                )
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            let refreshed = try graph.getNode(id: current.id, studySetID: current.studySetID) ?? current
            try fmt.emitObject(
                refreshed,
                quietId: refreshed.id,
                title: "Indented Node in Outline",
                fields: [("ID", refreshed.id), ("Title", refreshed.title), ("New Parent", prevSibling.title)]
            )

        case "outdent":
            let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard var current = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
                throw MarginCLIError.notFound("Node '\(id)' not found.")
            }
            let all = try graph.listNodes(studySetID: current.studySetID)
            guard let parentID = current.parentID, let parent = all.first(where: { $0.id == parentID }) else {
                throw MarginCLIError.invalidInput("Cannot outdent root-level node '\(current.title)'.")
            }
            let previousOwnerID = current.childMindMapOwnerID
            let grandParent = parent.parentID.flatMap { gid in all.first(where: { $0.id == gid }) }
            let targetOwnerID: String? = grandParent.map { $0.hasChildMindMap ? $0.id : $0.childMindMapOwnerID } ?? parent.childMindMapOwnerID
            current.parentID = parent.parentID
            current.childMindMapOwnerID = targetOwnerID
            var upperSiblings = all
                .filter { $0.parentID == parent.parentID && $0.id != current.id && $0.childMindMapOwnerID == targetOwnerID }
                .sorted { $0.sortOrder < $1.sortOrder }
            let insertAt = min(upperSiblings.count, (upperSiblings.firstIndex(where: { $0.id == parent.id }) ?? (upperSiblings.count - 1)) + 1)
            upperSiblings.insert(current, at: insertAt)
            graph.recordUndo(studySetID: current.studySetID, actionName: "大纲反缩进")
            try graph.transaction {
                for (i, var s) in upperSiblings.enumerated() {
                    s.sortOrder = i
                    s.updatedAt = Date()
                    try graph.upsertNode(s)
                }
                var affectedOldOwners: Set<String> = previousOwnerID.map { [$0] } ?? []
                if previousOwnerID != targetOwnerID {
                    try propagateChildMindMapScope(
                        fromRootIDs: [current.id],
                        in: current.studySetID,
                        db: db,
                        affectedOldOwnerIDs: &affectedOldOwners
                    )
                }
                try reconcileEmptyChildMindMapOwners(
                    affectedOldOwners,
                    excluding: targetOwnerID.map { [$0] } ?? [],
                    in: current.studySetID,
                    db: db
                )
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            let refreshed = try graph.getNode(id: current.id, studySetID: current.studySetID) ?? current
            try fmt.emitObject(
                refreshed,
                quietId: refreshed.id,
                title: "Outdented Node in Outline",
                fields: [("ID", refreshed.id), ("Title", refreshed.title), ("New Parent", refreshed.parentID ?? "root")]
            )

        case "fold", "collapse", "unfold", "expand":
            let defaultMode: String
            switch sub {
            case "fold", "collapse":
                defaultMode = (cmd.positional(2) != nil || cmd.flag("node", "id") != nil) ? "fold" : "toggle"
            case "unfold", "expand":
                defaultMode = "unfold"
            default:
                defaultMode = "toggle"
            }

            if cmd.hasFlag("all") && cmd.positional(2) == nil && cmd.flag("node", "id") == nil {
                let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
                let targetCollapsed = sub == "fold" || sub == "collapse"
                let allNodes = try graph.listNodes(studySetID: ssID)
                let parentIDs = Set(allNodes.compactMap { $0.parentID ?? $0.childMindMapOwnerID })
                var updatedCount = 0
                if let firstSS = allNodes.first?.studySetID {
                    graph.recordUndo(studySetID: firstSS, actionName: "批量折叠/展开")
                }
                try graph.transaction {
                    for var n in allNodes where !targetCollapsed || parentIDs.contains(n.id) {
                        if n.isCollapsed != targetCollapsed {
                            n.isCollapsed = targetCollapsed
                            n.updatedAt = Date()
                            try graph.upsertNode(n)
                            updatedCount += 1
                        }
                    }
                }
                MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
                struct BulkFoldResult: Codable, Sendable {
                    let studySetID: String
                    let collapsed: Bool
                    let updatedCount: Int
                }
                let res = BulkFoldResult(studySetID: ssID, collapsed: targetCollapsed, updatedCount: updatedCount)
                try fmt.emitObject(
                    res,
                    quietId: ssID,
                    title: targetCollapsed ? "Folded All Outline Branches" : "Unfolded All Outline Branches",
                    fields: [("StudySet", ssID), ("Collapsed", "\(targetCollapsed)"), ("Updated Nodes", "\(updatedCount)")]
                )
                return
            }

            let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            guard var node = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
                throw MarginCLIError.notFound("Node '\(id)' not found.")
            }
            let stateArg = (cmd.flag("state") ?? defaultMode).lowercased()
            let nextCollapsed: Bool
            switch stateArg {
            case "fold", "collapse", "true", "1": nextCollapsed = true
            case "unfold", "expand", "false", "0": nextCollapsed = false
            default: nextCollapsed = !node.isCollapsed
            }
            node.isCollapsed = nextCollapsed
            node.updatedAt = Date()

            if cmd.hasFlag("recursive") {
                let allNodes = try graph.listNodes(studySetID: node.studySetID)
                let subIDs = collectSubtreeIDs(rootID: node.id, in: allNodes, includeChildMindMapOwned: true)
                graph.recordUndo(studySetID: node.studySetID, actionName: "折叠/展开节点")
                try graph.transaction {
                    for var subNode in allNodes where subIDs.contains(subNode.id) {
                        subNode.isCollapsed = nextCollapsed
                        subNode.updatedAt = Date()
                        try graph.upsertNode(subNode)
                    }
                }
            } else {
                try graph.upsertNode(node)
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                node,
                quietId: node.id,
                title: node.isCollapsed ? "Folded Outline Branch" : "Unfolded Outline Branch",
                fields: [("ID", node.id), ("Title", node.title), ("Collapsed", "\(node.isCollapsed)")]
            )

        case "filter":
            try executeOutlineFilter(cmd: cmd, db: db, fmt: fmt)

        case "stats", "summary":
            try executeOutlineStats(cmd: cmd, db: db, fmt: fmt)

        default:
            throw MarginCLIError.usage(
                "Unknown 'outline' subcommand '\(sub)'. Expected: tree | node-get | node-create | node-edit | node-reparent | node-merge | node-focus | indent | outdent | fold | unfold | filter | stats | delete"
            )
        }
    }

    // MARK: - Shared Subcommand Implementations (`mindmap` + `outline`)

    private func executeMindMapTree(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
        let maxDepth = cmd.intFlag("max-depth", "depth") ?? 64
        let respectCollapsed = cmd.hasFlag("respect-collapsed")
        let allNodes = try graph.listNodes(studySetID: ssID).sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.createdAt < $1.createdAt
        }

        let scopeFilter = cmd.flag("child-owner")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredPool: [MindMapNode]
        if let scopeFilter, !scopeFilter.isEmpty {
            let lower = scopeFilter.lowercased()
            if lower == "all" {
                filteredPool = allNodes
            } else if lower == "main" || lower == "root" || lower == "none" {
                filteredPool = allNodes.filter { $0.childMindMapOwnerID == nil }
            } else if let owner = try graph.resolveNode(idOrPrefix: scopeFilter, studySetID: ssID) {
                filteredPool = allNodes.filter { $0.id == owner.id || $0.childMindMapOwnerID == owner.id }
            } else {
                throw MarginCLIError.notFound("Child MindMap owner '\(scopeFilter)' not found in StudySet '\(ssID)'.")
            }
        } else {
            filteredPool = allNodes
        }

        let poolIDs = Set(filteredPool.map(\.id))
        var childrenMap: [String: [MindMapNode]] = [:]
        var roots: [MindMapNode] = []
        for n in filteredPool {
            let candidateParent = n.parentID ?? n.childMindMapOwnerID
            if let pid = candidateParent, poolIDs.contains(pid), pid != n.id {
                childrenMap[pid, default: []].append(n)
            } else {
                roots.append(n)
            }
        }

        if let customRootRaw = cmd.flag("root", "branch") ?? cmd.positional(2), !customRootRaw.isEmpty {
            guard let customRoot = try graph.resolveNode(idOrPrefix: customRootRaw, studySetID: ssID) else {
                throw MarginCLIError.notFound("MindMap root node '\(customRootRaw)' not found in StudySet '\(ssID)'.")
            }
            roots = [customRoot]
        }

        var flatRows: [[String]] = []
        var visitedIDs: [String] = []
        func buildNode(_ n: MindMapNode, depth: Int) -> MindMapTreeNodeItem {
            visitedIDs.append(n.id)
            if fmt.globals.format == .table {
                let indent = depth == 0 ? "" : String(repeating: "  ", count: depth) + "└─ "
                let badges = [
                    n.isCollapsed ? "[+]" : nil,
                    n.hasChildMindMap ? "[SubMap]" : nil
                ].compactMap { $0 }.joined(separator: " ")
                let titleDisplay = badges.isEmpty ? "\(indent)\(n.title)" : "\(indent)\(n.title) \(badges)"
                flatRows.append([
                    n.id,
                    titleDisplay,
                    fmt.colorChip(n.colorIndex),
                    String(format: "(%.0f,%.0f)", n.x, n.y),
                    n.pageIndex.map { "P.\($0 + 1)" } ?? "—",
                    "\(n.comments.count)"
                ])
            }
            let children: [MindMapTreeNodeItem]
            if (respectCollapsed && n.isCollapsed) || depth >= maxDepth {
                children = []
            } else {
                children = (childrenMap[n.id] ?? []).map { buildNode($0, depth: depth + 1) }
            }
            return MindMapTreeNodeItem(
                id: n.id,
                parentID: n.parentID,
                childMindMapOwnerID: n.childMindMapOwnerID,
                hasChildMindMap: n.hasChildMindMap,
                title: n.title,
                bodyText: n.bodyText,
                colorIndex: n.colorIndex,
                colorHex: MarginTokens.swatch(n.colorIndex).base.hexString,
                x: n.x,
                y: n.y,
                width: n.width,
                height: n.height,
                isCollapsed: n.isCollapsed,
                sortOrder: n.sortOrder,
                documentID: n.documentID,
                pageIndex: n.pageIndex,
                excerptID: n.excerptID,
                mergedExcerptIDs: n.mergedExcerptIDs,
                commentCount: n.comments.count,
                tags: n.tags,
                depth: depth,
                children: children
            )
        }

        let tree = roots.map { buildNode($0, depth: 0) }
        try fmt.emitList(
            tree,
            quietIds: visitedIDs,
            headers: ["NODE ID", "MINDMAP TREE", "COLOR", "POS", "PAGE", "CMTS"],
            rows: flatRows,
            emptyMessage: "MindMap tree is empty.",
            footer: "Total in tree: \(visitedIDs.count) node(s)."
        )
    }

    private func executeNodeGet(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id")
        let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        guard let node = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
            throw MarginCLIError.notFound("Node '\(id)' not found.")
        }
        let commentsSection = node.comments.enumerated().map { idx, c in
            "  [\(idx + 1)] (\(c.kind.rawValue)) \(c.content)"
        }.joined(separator: "\n")
        try fmt.emitObject(
            node,
            quietId: node.id,
            title: "MindMap Node — \(node.title)",
            fields: [
                ("ID", node.id),
                ("StudySet", node.studySetID),
                ("Parent", node.parentID ?? "root"),
                ("Title", node.title),
                ("Color", fmt.colorChip(node.colorIndex, hex: MarginTokens.swatch(node.colorIndex).base.hexString)),
                ("Frame", String(format: "x=%.1f, y=%.1f, w=%.1f, h=%.1f", node.x, node.y, node.width, node.height)),
                ("Collapsed", "\(node.isCollapsed)"),
                ("Child MindMap", "\(node.hasChildMindMap) (owner: \(node.childMindMapOwnerID ?? "—"))"),
                ("Source Doc", node.documentID.map { "\($0) · P.\((node.pageIndex ?? 0) + 1)" } ?? "—"),
                ("Excerpt ID", node.excerptID ?? "—"),
                ("Merged Excerpts", node.mergedExcerptIDs.isEmpty ? "0" : "\(node.mergedExcerptIDs.count)"),
                ("Tags", node.tags.isEmpty ? "—" : node.tags.joined(separator: ", ")),
                ("Body", node.bodyText.isEmpty ? "—" : node.bodyText)
            ],
            sections: commentsSection.isEmpty ? [] : [("Comments (\(node.comments.count))", commentsSection)]
        )
    }

    private func executeNodeCreate(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
        let explicitTitle = cmd.flag("title", "t") ?? cmd.positional(2)
        let pipedOrFlagBody = try cmd.resolveText(inlineFlags: ["text", "body", "content"], allowPipedStdin: true)
        let resolvedTitle: String? = {
            if let explicitTitle, !explicitTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return explicitTitle
            }
            if let piped = pipedOrFlagBody?.trimmingCharacters(in: .whitespacesAndNewlines), !piped.isEmpty {
                return piped.components(separatedBy: .newlines).first ?? piped
            }
            return nil
        }()
        guard let nodeTitle = resolvedTitle, !nodeTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarginCLIError.usage("Usage: aexus-margin mindmap node-create --studyset <id> --title <title> [--text <body>] [--parent <id>] [--color 0..15]")
        }
        let bodyText: String = {
            if explicitTitle != nil {
                return pipedOrFlagBody ?? ""
            }
            if let full = pipedOrFlagBody {
                let lines = full.components(separatedBy: .newlines)
                return lines.count > 1 ? lines.dropFirst().joined(separator: "\n") : ""
            }
            return ""
        }()

        let existing = try graph.listNodes(studySetID: ssID)
        let defaultDocID = try graph.hasWorkbook(studySetID: ssID) ? nil : db.getStudySet(id: ssID)?.activeDocumentID
        let parentID: String? = try {
            if let p = cmd.flag("parent", "parent-id") {
                if p.lowercased() == "root" || p.lowercased() == "none" { return nil }
                guard let pNode = try graph.resolveNode(idOrPrefix: p, studySetID: ssID), pNode.studySetID == ssID else {
                    throw MarginCLIError.notFound("Parent node '\(p)' not found in StudySet '\(ssID)'.")
                }
                return pNode.id
            }
            return try graph.activeRoot(studySetID: ssID) ?? existing.first(where: { $0.parentID == nil && $0.childMindMapOwnerID == nil })?.id
                ?? existing.first(where: { $0.parentID == nil })?.id
        }()
        let parentNode = parentID.flatMap { pid in existing.first(where: { $0.id == pid }) }
        let resolvedOwnerID = try resolveTargetChildMindMapOwnerID(
            forParent: parentNode,
            explicitFlag: cmd.flag("child-owner"),
            in: existing
        )
        let siblings = existing
            .filter { $0.parentID == parentID && $0.childMindMapOwnerID == resolvedOwnerID }
            .sorted { $0.sortOrder < $1.sortOrder }

        let colorIdx: Int = try {
            guard let raw = cmd.flag("color", "c") else { return 0 }
            guard let parsed = MarginCLISyncBridge.parseColorIndex(raw) else {
                throw MarginCLIError.invalidInput("Invalid color '\(raw)'. Expected 0..15 or MN4 swatch name.")
            }
            return parsed
        }()

        let explicitDocID = try MarginCLICommandsDocAndExcerpt.optionalDocumentID(cmd: cmd, db: db)
        let cleanedTags = cmd.csvFlags("tags", "tag").map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }.filter { !$0.isEmpty }
        let node = MindMapNode(
            studySetID: ssID,
            parentID: parentID,
            childMindMapOwnerID: resolvedOwnerID,
            title: nodeTitle,
            bodyText: bodyText,
            documentID: explicitDocID ?? defaultDocID,
            pageIndex: cmd.intFlag("page", "p"),
            tags: cleanedTags,
            colorIndex: colorIdx,
            x: cmd.doubleFlag("x") ?? ((parentNode?.x ?? 80) + (parentNode != nil ? 290 : 0)),
            y: cmd.doubleFlag("y") ?? ((siblings.last?.y ?? (parentNode?.y ?? 140)) + (siblings.isEmpty ? 0 : 114)),
            width: cmd.doubleFlag("width", "w") ?? 240,
            height: cmd.doubleFlag("height") ?? 92,
            sortOrder: cmd.intFlag("order") ?? ((siblings.map(\.sortOrder).max() ?? -1) + 1)
        )
        graph.recordUndo(studySetID: node.studySetID, actionName: "新建脑图节点")
        try graph.transaction {
            if let oid = resolvedOwnerID,
               var owner = existing.first(where: { $0.id == oid }),
               !owner.hasChildMindMap {
                owner.hasChildMindMap = true
                owner.updatedAt = Date()
                try graph.upsertNode(owner)
            }
            try graph.upsertNode(node)
            if cmd.hasFlag("auto-layout"), try !graph.hasWorkbook(studySetID: ssID), let ss = db.getStudySet(id: ssID), ss.layoutStyle != .freeform {
                let updated = MindMapEngineServices.computeLayout(style: ss.layoutStyle, nodes: try graph.listNodes(studySetID: ssID))
                for n in updated { try graph.upsertNode(n) }
            }
        }
        MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        let finalNode = try graph.getNode(id: node.id, studySetID: node.studySetID) ?? node
        try fmt.emitObject(
            finalNode,
            quietId: finalNode.id,
            title: "Created MindMap Node",
            fields: [
                ("ID", finalNode.id),
                ("Title", finalNode.title),
                ("Parent", finalNode.parentID ?? "root"),
                ("StudySet", finalNode.studySetID)
            ]
        )
    }

    private func executeNodeEdit(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let hasInlineID = cmd.positional(2) != nil || cmd.flag("node", "id") != nil
        let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id", allowStdinPipe: !hasInlineID)
        let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        guard var node = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
            throw MarginCLIError.notFound("Node '\(id)' not found.")
        }
        let oldHasChildMap = node.hasChildMindMap
        if let explicitDocID = try MarginCLICommandsDocAndExcerpt.optionalDocumentID(cmd: cmd, db: db) {
            node.documentID = explicitDocID
        }
        if let p = cmd.intFlag("page", "p") { node.pageIndex = max(0, p) }
        if let t = cmd.flag("title", "t") { node.title = t }
        if let b = try cmd.resolveText(inlineFlags: ["text", "body", "content"], allowPipedStdin: hasInlineID) {
            node.bodyText = b
        }
        if let rawColor = cmd.flag("color", "c") {
            guard let parsed = MarginCLISyncBridge.parseColorIndex(rawColor) else {
                throw MarginCLIError.invalidInput("Invalid color '\(rawColor)'. Expected 0..15 or MN4 swatch name.")
            }
            node.colorIndex = parsed
        }
        if let x = cmd.doubleFlag("x") { node.x = x }
        if let y = cmd.doubleFlag("y") { node.y = y }
        if let w = cmd.doubleFlag("width", "w") { node.width = max(140, w) }
        if let h = cmd.doubleFlag("height") { node.height = max(54, h) }
        if let col = cmd.boolValue("collapsed", "fold") { node.isCollapsed = col }
        if let cm = cmd.boolValue("child-mindmap") { node.hasChildMindMap = cm }

        if cmd.hasFlag("clear-tags") {
            node.tags = []
        }
        let setTags = cmd.csvFlags("tags").map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }.filter { !$0.isEmpty }
        if !setTags.isEmpty {
            node.tags = setTags
        }
        let addTags = cmd.csvFlags("add-tags", "add-tag").map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }.filter { !$0.isEmpty }
        for at in addTags where !node.tags.contains(at) {
            node.tags.append(at)
        }
        let rmTags = Set(cmd.csvFlags("remove-tags", "remove-tag").map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 })
        if !rmTags.isEmpty {
            node.tags.removeAll { rmTags.contains($0) }
        }

        node.updatedAt = Date()
        graph.recordUndo(studySetID: node.studySetID, actionName: "编辑脑图节点")
        try graph.transaction {
            try graph.upsertNode(node)
            var linkedExcerptIDs = Set(node.mergedExcerptIDs)
            if let primaryExcerptID = node.excerptID {
                linkedExcerptIDs.insert(primaryExcerptID)
            }
            for exID in linkedExcerptIDs {
                if var ex = db.getExcerpt(id: exID) {
                    ex.colorIndex = node.colorIndex
                    ex.updatedAt = Date()
                    try db.upsertExcerpt(ex)
                }
            }
            let commentSummary = node.comments.map(\.content).filter { !$0.isEmpty }.joined(separator: "\n")
            for var card in db.listFlashcards(studySetID: node.studySetID) where card.sourceNodeID == node.id {
                card.colorIndex = node.colorIndex
                card.tags = node.tags
                if !node.title.isEmpty {
                    card.frontTitle = node.title
                    if card.questionMode == .titleToContent {
                        card.frontPrompt = node.title
                    }
                }
                if !node.bodyText.isEmpty {
                    if card.questionMode == .excerptToComment {
                        card.frontPrompt = node.bodyText
                        if !commentSummary.isEmpty { card.backContent = commentSummary }
                    } else {
                        card.backContent = commentSummary.isEmpty ? node.bodyText : "\(node.bodyText)\n\n\(commentSummary)"
                    }
                } else if !commentSummary.isEmpty {
                    card.backContent = commentSummary
                }
                try db.upsertFlashcard(card)
            }
            if node.hasChildMindMap != oldHasChildMap {
                let allNodes = try graph.listNodes(studySetID: node.studySetID)
                var affectedOldOwners = Set<String>()
                if node.hasChildMindMap {
                    let sameScopeDescIDs = collectSameScopeDescendantIDs(of: node.id, in: allNodes)
                    for var desc in allNodes where sameScopeDescIDs.contains(desc.id) {
                        if let prevO = desc.childMindMapOwnerID { affectedOldOwners.insert(prevO) }
                        desc.childMindMapOwnerID = node.id
                        desc.updatedAt = Date()
                        try graph.upsertNode(desc)
                    }
                } else {
                    var rootsToPropagate: [String] = []
                    for var owned in allNodes where owned.childMindMapOwnerID == node.id && owned.id != node.id {
                        owned.childMindMapOwnerID = node.childMindMapOwnerID
                        owned.updatedAt = Date()
                        try graph.upsertNode(owned)
                        rootsToPropagate.append(owned.id)
                    }
                    if !rootsToPropagate.isEmpty {
                        try propagateChildMindMapScope(
                            fromRootIDs: rootsToPropagate,
                            in: node.studySetID,
                            db: db,
                            affectedOldOwnerIDs: &affectedOldOwners
                        )
                    }
                }
                try reconcileEmptyChildMindMapOwners(
                    affectedOldOwners,
                    excluding: node.hasChildMindMap ? [node.id] : [],
                    in: node.studySetID,
                    db: db
                )
            }
        }
        MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        try fmt.emitObject(
            node,
            quietId: node.id,
            title: "Updated MindMap Node",
            fields: [("ID", node.id), ("Title", node.title), ("Collapsed", "\(node.isCollapsed)"), ("Color", "\(node.colorIndex)")]
        )
    }

    private func executeNodeReparent(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id")
        let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        guard var moving = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
            throw MarginCLIError.notFound("Node '\(id)' not found.")
        }
        let newParentID: String?
        if cmd.hasFlag("root") || cmd.flag("parent")?.lowercased() == "root" || cmd.flag("parent")?.lowercased() == "none" {
            newParentID = nil
        } else if let rawP = cmd.flag("parent", "parent-id", "to") ?? cmd.positional(3) {
            if rawP.lowercased() == "root" || rawP.lowercased() == "none" {
                newParentID = nil
            } else {
                guard let resolvedP = try graph.resolveNode(idOrPrefix: rawP, studySetID: moving.studySetID),
                      resolvedP.studySetID == moving.studySetID else {
                    throw MarginCLIError.notFound("Target parent node '\(rawP)' not found in StudySet.")
                }
                if resolvedP.id == moving.id {
                    throw MarginCLIError.invalidInput("Cannot reparent node '\(moving.id)' onto itself.")
                }
                newParentID = resolvedP.id
            }
        } else {
            throw MarginCLIError.usage("Usage: aexus-margin mindmap node-reparent <node-id> [--parent <parent-id> | --root] [--order <int>]")
        }

        let allNodes = try graph.listNodes(studySetID: moving.studySetID)
        if let newParentID {
            let descendants = collectSubtreeIDs(rootID: moving.id, in: allNodes, includeChildMindMapOwned: true)
            if descendants.contains(newParentID) {
                throw MarginCLIError.invalidInput("Cannot reparent node '\(moving.id)' into its own descendant '\(newParentID)'.")
            }
        }
        let newParentNode = newParentID.flatMap { pid in allNodes.first(where: { $0.id == pid }) }
        let previousOwnerID = moving.childMindMapOwnerID
        let targetOwnerID = try resolveTargetChildMindMapOwnerID(
            forParent: newParentNode,
            explicitFlag: cmd.flag("child-owner"),
            in: allNodes
        )
        moving.parentID = newParentID
        moving.childMindMapOwnerID = targetOwnerID
        var siblings = allNodes
            .filter { $0.parentID == newParentID && $0.id != moving.id && $0.childMindMapOwnerID == targetOwnerID }
            .sorted { $0.sortOrder < $1.sortOrder }
        let idx = min(siblings.count, max(0, cmd.intFlag("order", "index") ?? siblings.count))
        siblings.insert(moving, at: idx)

        graph.recordUndo(studySetID: moving.studySetID, actionName: "移动脑图节点")
        try graph.transaction {
            if let oid = targetOwnerID,
               var owner = allNodes.first(where: { $0.id == oid }),
               !owner.hasChildMindMap {
                owner.hasChildMindMap = true
                owner.updatedAt = Date()
                try graph.upsertNode(owner)
            }
            for (i, var sib) in siblings.enumerated() {
                sib.sortOrder = i
                sib.updatedAt = Date()
                try graph.upsertNode(sib)
            }
            var affectedOldOwners: Set<String> = previousOwnerID.map { [$0] } ?? []
            if previousOwnerID != targetOwnerID {
                try propagateChildMindMapScope(
                    fromRootIDs: [moving.id],
                    in: moving.studySetID,
                    db: db,
                    affectedOldOwnerIDs: &affectedOldOwners
                )
            }
            try reconcileEmptyChildMindMapOwners(
                affectedOldOwners,
                excluding: targetOwnerID.map { [$0] } ?? [],
                in: moving.studySetID,
                db: db
            )
        }
        MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        let refreshed = try graph.getNode(id: moving.id, studySetID: moving.studySetID) ?? moving
        try fmt.emitObject(
            refreshed,
            quietId: refreshed.id,
            title: "Reparented MindMap Node",
            fields: [("ID", refreshed.id), ("New Parent", refreshed.parentID ?? "root"), ("Sort Order", "\(refreshed.sortOrder)")]
        )
    }

    private func executeNodeMerge(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let targetRaw = try cmd.requireID(at: 2, flags: ["target", "into", "id"], label: "target-node-id")
        let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        guard var target = try graph.resolveNode(idOrPrefix: targetRaw, studySetID: explicitSS) else {
            throw MarginCLIError.notFound("Target node '\(targetRaw)' not found.")
        }
        var fromTokens = cmd.csvFlags("from", "source", "sources")
        if fromTokens.isEmpty {
            fromTokens = cmd.positionals.dropFirst(3).flatMap { $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) } }.filter { !$0.isEmpty }
        }
        guard !fromTokens.isEmpty else {
            throw MarginCLIError.usage("Usage: aexus-margin mindmap node-merge <target-node-id> --from <source-id1,source-id2> [--keep-sources]")
        }
        let keepSources = cmd.hasFlag("keep-sources")
        let allNodes = try graph.listNodes(studySetID: target.studySetID)
        var seenSourceIDs = Set<String>()
        var sources: [MindMapNode] = []
        for tok in fromTokens {
            guard let n = try graph.resolveNode(idOrPrefix: tok, studySetID: target.studySetID),
                  n.id != target.id,
                  n.studySetID == target.studySetID else {
                throw MarginCLIError.notFound("Valid distinct source node '\(tok)' not found.")
            }
            if collectSubtreeIDs(rootID: n.id, in: allNodes, includeChildMindMapOwned: true).contains(target.id) {
                throw MarginCLIError.invalidInput("Cannot merge ancestor node '\(n.id)' into its own descendant '\(target.id)'.")
            }
            if seenSourceIDs.insert(n.id).inserted {
                sources.append(n)
            }
        }
        let mergedSourceSet = Set(sources.map(\.id))
        let targetHadChildMapOriginally = target.hasChildMindMap
        let sourceChildMapOwners = Set(sources.filter(\.hasChildMindMap).map(\.id))
        var affectedOldOwnerIDs = Set(sources.compactMap(\.childMindMapOwnerID))

        graph.recordUndo(studySetID: target.studySetID, actionName: "合并脑图节点")
        try graph.transaction {
            let initialNodes = try graph.listNodes(studySetID: target.studySetID)
            let preMergeOwnedSurvivorIDs = Set(
                initialNodes.filter { n in
                    n.id != target.id &&
                    !mergedSourceSet.contains(n.id) &&
                    ((targetHadChildMapOriginally && n.childMindMapOwnerID == target.id) ||
                     (n.childMindMapOwnerID.map { sourceChildMapOwners.contains($0) } ?? false))
                }.map(\.id)
            )

            for src in sources {
                if !src.bodyText.isEmpty {
                    target.bodyText = [target.bodyText, src.bodyText].filter { !$0.isEmpty }.joined(separator: "\n\n")
                } else if !src.title.isEmpty && src.title != target.title {
                    target.comments.append(CommentBlock(kind: .plainText, content: src.title))
                }
                if !keepSources {
                    var srcExcerptIDs: [String] = []
                    if let exID = src.excerptID { srcExcerptIDs.append(exID) }
                    for mex in src.mergedExcerptIDs where !srcExcerptIDs.contains(mex) {
                        srcExcerptIDs.append(mex)
                    }
                    for exID in srcExcerptIDs where exID != target.excerptID {
                        if target.excerptID == nil {
                            target.excerptID = exID
                            if let ex = db.getExcerpt(id: exID) {
                                target.documentID = ex.documentID
                                target.pageIndex = ex.pageIndex
                                target.highlightRect = ex.rects.first ?? src.highlightRect
                            } else {
                                target.documentID = target.documentID ?? src.documentID
                                target.pageIndex = target.pageIndex ?? src.pageIndex
                                target.highlightRect = target.highlightRect ?? src.highlightRect
                            }
                        } else if !target.mergedExcerptIDs.contains(exID) {
                            target.mergedExcerptIDs.append(exID)
                        }
                        if var ex = db.getExcerpt(id: exID) {
                            ex.linkedNodeID = target.id
                            ex.colorIndex = target.colorIndex
                            ex.updatedAt = Date()
                            try db.upsertExcerpt(ex)
                        }
                    }
                    for var card in db.listFlashcards(studySetID: target.studySetID) where card.sourceNodeID == src.id {
                        card.sourceNodeID = target.id
                        card.colorIndex = target.colorIndex
                        try db.upsertFlashcard(card)
                    }
                }
                target.comments.append(contentsOf: src.comments)
                for tag in src.tags where !target.tags.contains(tag) {
                    target.tags.append(tag)
                }
                if target.imagePath == nil, let img = src.imagePath {
                    target.imagePath = img
                }
                if !keepSources {
                    let liveNodes = try graph.listNodes(studySetID: target.studySetID)
                    for var child in liveNodes
                    where !mergedSourceSet.contains(child.id) && child.id != target.id && (child.parentID == src.id || child.childMindMapOwnerID == src.id) {
                        if let prevO = child.childMindMapOwnerID {
                            affectedOldOwnerIDs.insert(prevO)
                        }
                        if child.parentID == src.id {
                            child.parentID = target.id
                        }
                        if child.childMindMapOwnerID == src.id {
                            child.childMindMapOwnerID = target.id
                        }
                        child.updatedAt = Date()
                        try graph.upsertNode(child)
                    }
                }
            }
            if !keepSources {
                target.linkedNodeIDs.removeAll { mergedSourceSet.contains($0) || $0 == target.id }
                for src in sources {
                    try graph.deleteNode(id: src.id, studySetID: src.studySetID)
                }
                let postNodes = try graph.listNodes(studySetID: target.studySetID)
                let survivingIDs = Set(postNodes.filter { $0.id != target.id && !mergedSourceSet.contains($0.id) }.map(\.id))
                let targetHasActualOwnedMembers = !preMergeOwnedSurvivorIDs.isDisjoint(with: survivingIDs)
                target.hasChildMindMap = targetHasActualOwnedMembers
                let finalChildOwnerScope: String? = target.hasChildMindMap ? target.id : target.childMindMapOwnerID

                var unifyByID = Dictionary(uniqueKeysWithValues: postNodes.map { ($0.id, $0) })
                var unifyQueue: [String] = []
                var unifyVisited: Set<String> = []
                for var rootChild in postNodes
                where rootChild.id != target.id && !mergedSourceSet.contains(rootChild.id) &&
                      (rootChild.parentID == target.id || preMergeOwnedSurvivorIDs.contains(rootChild.id)) {
                    guard unifyVisited.insert(rootChild.id).inserted else { continue }
                    if rootChild.childMindMapOwnerID != finalChildOwnerScope {
                        if let prevO = rootChild.childMindMapOwnerID { affectedOldOwnerIDs.insert(prevO) }
                        rootChild.childMindMapOwnerID = finalChildOwnerScope
                        rootChild.updatedAt = Date()
                        unifyByID[rootChild.id] = rootChild
                        try graph.upsertNode(rootChild)
                    }
                    if !rootChild.hasChildMindMap {
                        unifyQueue.append(rootChild.id)
                    }
                }
                while let curID = unifyQueue.popLast() {
                    for var desc in unifyByID.values
                    where desc.parentID == curID && desc.id != target.id && !mergedSourceSet.contains(desc.id) && !unifyVisited.contains(desc.id) {
                        unifyVisited.insert(desc.id)
                        if desc.childMindMapOwnerID != finalChildOwnerScope {
                            if let prevO = desc.childMindMapOwnerID { affectedOldOwnerIDs.insert(prevO) }
                            desc.childMindMapOwnerID = finalChildOwnerScope
                            desc.updatedAt = Date()
                            unifyByID[desc.id] = desc
                            try graph.upsertNode(desc)
                        }
                        if !desc.hasChildMindMap {
                            unifyQueue.append(desc.id)
                        }
                    }
                }
                try reconcileEmptyChildMindMapOwners(
                    affectedOldOwnerIDs,
                    excluding: mergedSourceSet.union([target.id]),
                    in: target.studySetID,
                    db: db
                )
            } else {
                target.linkedNodeIDs.removeAll { $0 == target.id }
            }
            target.height = min(260, target.height + Double(sources.count * 34))
            target.updatedAt = Date()
            try graph.upsertNode(target)
        }
        MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        try fmt.emitObject(
            target,
            quietId: target.id,
            title: "Merged \(sources.count) Card(s) into Target",
            fields: [
                ("Target ID", target.id),
                ("Title", target.title),
                ("Merged Excerpts", "\(target.mergedExcerptIDs.count)"),
                ("Comments", "\(target.comments.count)"),
                ("Tags", target.tags.joined(separator: ", "))
            ]
        )
    }

    private func executeNodeFocus(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let rawPos2 = cmd.positional(2)
        if cmd.hasFlag("clear", "reset") || rawPos2?.lowercased() == "clear" || rawPos2?.lowercased() == "none" {
            let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
            db.setSetting("", forKey: "focused_branch_\(ssID)")
            db.setSetting("", forKey: "focused_node_\(ssID)")
            let ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            struct ClearFocusResult: Codable, Sendable {
                let studySetID: String
                let focusedNodeID: String?
                let cleared: Bool
                let ipcSynced: Bool
            }
            let res = ClearFocusResult(studySetID: ssID, focusedNodeID: nil, cleared: true, ipcSynced: ipcSynced)
            try fmt.emitObject(
                res,
                quietId: ssID,
                title: "Cleared MindMap / Outline Branch Focus",
                fields: [("StudySet", ssID), ("Focused Node", "— (cleared)"), ("IPC Synced", "\(ipcSynced)")]
            )
            return
        }

        let id = try cmd.requireID(at: 2, flags: ["node", "id", "branch"], label: "node-id")
        let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        guard let target = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
            throw MarginCLIError.notFound("Node '\(id)' not found.")
        }

        let allNodes = try graph.listNodes(studySetID: target.studySetID)
        let byID = Dictionary(uniqueKeysWithValues: allNodes.map { ($0.id, $0) })

        // Unfold any collapsed ancestors so the focused branch is immediately visible in MindMap & Outline
        var unfoldedAncestorIDs: [String] = []
        var cursorParentID = target.parentID ?? target.childMindMapOwnerID
        var guardVisited = Set<String>([target.id])
        if allNodes.contains(where: \.isCollapsed) { graph.recordUndo(studySetID: target.studySetID, actionName: "展开焦点分支") }
        try graph.transaction {
            while let pid = cursorParentID, guardVisited.insert(pid).inserted, var anc = byID[pid] {
                if anc.isCollapsed {
                    anc.isCollapsed = false
                    anc.updatedAt = Date()
                    try graph.upsertNode(anc)
                    unfoldedAncestorIDs.append(anc.id)
                }
                cursorParentID = anc.parentID ?? anc.childMindMapOwnerID
            }
            db.setSetting(target.id, forKey: "focused_branch_\(target.studySetID)")
            db.setSetting(target.id, forKey: "focused_node_\(target.studySetID)")
            db.setSetting(target.studySetID, forKey: "active_studyset_id")
        }

        let subtreeIDs = collectSubtreeIDs(rootID: target.id, in: allNodes, includeChildMindMapOwned: true)
        let subtreeNodes = allNodes.filter { subtreeIDs.contains($0.id) }
        let branchUnionRect: CodableRect = {
            guard let first = subtreeNodes.first else { return CodableRect(target.frameRect) }
            let u = subtreeNodes.dropFirst().reduce(first.frameRect) { $0.union($1.frameRect) }
            return CodableRect(u)
        }()

        let (online, resp) = MarginCLISyncBridge.sendIfSocketOnline(
            IPCRequest(action: .focusNode, studySetID: target.studySetID, nodeID: target.id),
            cmd: cmd
        )
        if online {
            _ = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        }
        let ipcSynced = online && (resp?.ok == true)

        struct NodeFocusResult: Codable, Sendable {
            let studySetID: String
            let focusedNodeID: String
            let focusedTitle: String
            let unfoldedAncestorIDs: [String]
            let branchSubtreeCount: Int
            let branchBounds: CodableRect
            let ipcSynced: Bool
        }
        let res = NodeFocusResult(
            studySetID: target.studySetID,
            focusedNodeID: target.id,
            focusedTitle: target.title,
            unfoldedAncestorIDs: unfoldedAncestorIDs,
            branchSubtreeCount: subtreeNodes.count,
            branchBounds: branchUnionRect,
            ipcSynced: ipcSynced
        )
        try fmt.emitObject(
            res,
            quietId: target.id,
            title: "Focused Branch — \(target.title)",
            fields: [
                ("Focused Node", "\(target.title) (\(target.id))"),
                ("StudySet", target.studySetID),
                ("Subtree Size", "\(subtreeNodes.count) node(s)"),
                ("Unfolded Ancestors", unfoldedAncestorIDs.isEmpty ? "0" : "\(unfoldedAncestorIDs.count)"),
                ("Bounds", String(format: "(%.0f, %.0f, %.0f×%.0f)", branchUnionRect.x, branchUnionRect.y, branchUnionRect.width, branchUnionRect.height)),
                ("IPC Synced", "\(ipcSynced)")
            ]
        )
    }

    private func executeMindMapLayout(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
        guard var ss = db.getStudySet(id: ssID) else {
            throw MarginCLIError.notFound("StudySet '\(ssID)' not found.")
        }
        let styleRaw = cmd.flag("style", "layout", "mode") ?? cmd.positional(2)
        let style: MindMapLayoutStyle
        if let styleRaw {
            guard let parsed = MarginCLISyncBridge.parseLayoutStyle(styleRaw) else {
                throw MarginCLIError.invalidInput(
                    "Invalid layout style '\(styleRaw)'. Valid: \(MindMapLayoutStyle.allCases.map(\.rawValue).joined(separator: ", "))"
                )
            }
            style = parsed
        } else {
            style = ss.layoutStyle
        }

        let existing = try graph.listNodes(studySetID: ss.id)
        let native = try graph.hasWorkbook(studySetID: ss.id)
        let updatedNodes = native ? existing : MindMapEngineServices.computeLayout(style: style, nodes: existing)
        graph.recordUndo(studySetID: ss.id, actionName: "切换脑图布局", layoutChange: (ss.layoutStyle, style))
        ss.layoutStyle = style
        try graph.transaction {
            if native { try graph.setLayout(style, studySetID: ss.id) }
            try db.upsertStudySet(ss)
            if !native {
                for n in updatedNodes { try graph.upsertNode(n) }
            }
        }
        let ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)

        struct LayoutResult: Codable, Sendable {
            let studySetID: String
            let layoutStyle: MindMapLayoutStyle
            let layoutDisplayTitle: String
            let updatedNodeCount: Int
            let ipcSynced: Bool
        }
        let res = LayoutResult(
            studySetID: ss.id,
            layoutStyle: style,
            layoutDisplayTitle: style.displayTitle,
            updatedNodeCount: updatedNodes.count,
            ipcSynced: ipcSynced
        )
        try fmt.emitObject(
            res,
            quietId: ss.id,
            title: "Applied MindMap Layout",
            fields: [
                ("StudySet", ss.title),
                ("Layout Style", "\(style.rawValue) (\(style.displayTitle))"),
                ("Nodes Positioned", "\(updatedNodes.count)"),
                ("IPC Synced", "\(ipcSynced)")
            ]
        )
    }

    private func executeMindMapFilter(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
        let criteria = try buildFilterCriteria(cmd: cmd, db: db, allowPositionalQueryAt: 2)
        let documentSources = try relatedSources(for: criteria, studyID: ssID, db: db)
        let allNodes = try graph.listNodes(studySetID: ssID)
        let excerptsByID = Dictionary(uniqueKeysWithValues: db.listExcerpts(studySetID: ssID).map { ($0.id, $0) })

        let matched = allNodes.filter { n in
            let linkedEx = n.excerptID.flatMap { excerptsByID[$0] }
            return criteria.matches(node: n, excerpt: linkedEx,
                                    additionalExcerpts: n.mergedExcerptIDs.compactMap { excerptsByID[$0] }, documentSourceIDs: documentSources)
        }

        let rows = matched.map { n in
            [
                n.id,
                n.title,
                fmt.colorChip(n.colorIndex),
                n.pageIndex.map { "P.\($0 + 1)" } ?? "—",
                "\(n.comments.count)",
                n.tags.map { "#\($0)" }.joined(separator: " ")
            ]
        }
        try fmt.emitList(
            matched,
            quietIds: matched.map(\.id),
            headers: ["NODE ID", "TITLE", "COLOR", "PAGE", "CMTS", "TAGS"],
            rows: rows,
            emptyMessage: "No MindMap nodes matched filter criteria.",
            footer: "Matched \(matched.count) of \(allNodes.count) node(s)."
        )
    }

    private func executeMindMapStats(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
        guard let ss = db.getStudySet(id: ssID) else {
            throw MarginCLIError.notFound("StudySet '\(ssID)' not found.")
        }
        let nodes = try graph.listNodes(studySetID: ssID)
        let excerptsByID = Dictionary(uniqueKeysWithValues: db.listExcerpts(studySetID: ssID).map { ($0.id, $0) })
        let frames = try graph.listFrames(studySetID: ssID)
        let links = try graph.listCrossLinks(studySetID: ssID)

        let nodeByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var childrenCount: [String: Int] = [:]
        var rootCount = 0
        for n in nodes {
            if let pid = n.parentID ?? n.childMindMapOwnerID, nodeByID[pid] != nil, pid != n.id {
                childrenCount[pid, default: 0] += 1
            } else {
                rootCount += 1
            }
        }
        let leafCount = nodes.filter { (childrenCount[$0.id] ?? 0) == 0 }.count
        let maxDepth = computeMaxHierarchyDepth(nodes: nodes)
        let collapsedCount = nodes.filter(\.isCollapsed).count
        let childMapCount = nodes.filter(\.hasChildMindMap).count
        let excerptLinkedCount = nodes.filter { $0.excerptID != nil }.count
        let mergedExcerptTotal = nodes.reduce(0) { $0 + $1.mergedExcerptIDs.count }
        let commentTotal = nodes.reduce(0) { $0 + $1.comments.count }
        let clozeNodeCount = nodes.filter { n in
            let ex = n.excerptID.flatMap { excerptsByID[$0] }
            return n.title.contains("{{c") || n.title.contains("{{C")
                || n.bodyText.contains("{{c") || n.bodyText.contains("{{C")
                || (ex?.clozeSpans.isEmpty == false)
        }.count

        struct ColorBucket: Codable, Sendable {
            let colorIndex: Int
            let name: String
            let hex: String
            let count: Int
        }
        var rawColorCounts: [Int: Int] = [:]
        var tagCounts: [String: Int] = [:]
        for n in nodes {
            rawColorCounts[n.colorIndex, default: 0] += 1
            for t in n.tags where !t.isEmpty { tagCounts[t, default: 0] += 1 }
        }
        let colorBuckets = (0..<16).compactMap { idx -> ColorBucket? in
            guard let c = rawColorCounts[idx], c > 0 else { return nil }
            let sw = MarginTokens.swatch(idx)
            return ColorBucket(colorIndex: idx, name: sw.name, hex: sw.base.hexString, count: c)
        }

        let worldBounds: CodableRect? = {
            guard let first = nodes.first else { return nil }
            let union = nodes.dropFirst().reduce(first.frameRect) { $0.union($1.frameRect) }
            return CodableRect(union)
        }()

        struct MindMapStatsPayload: Codable, Sendable {
            let studySetID: String
            let studySetTitle: String
            let layoutStyle: String
            let totalNodes: Int
            let rootCount: Int
            let leafCount: Int
            let maxDepth: Int
            let collapsedCount: Int
            let childMindMapCount: Int
            let excerptLinkedCount: Int
            let mergedExcerptTotal: Int
            let clozeNodeCount: Int
            let commentBlockTotal: Int
            let frameCount: Int
            let crossLinkCount: Int
            let colorDistribution: [ColorBucket]
            let tagDistribution: [String: Int]
            let worldBounds: CodableRect?
        }

        let payload = MindMapStatsPayload(
            studySetID: ss.id,
            studySetTitle: ss.title,
            layoutStyle: ss.layoutStyle.rawValue,
            totalNodes: nodes.count,
            rootCount: rootCount,
            leafCount: leafCount,
            maxDepth: maxDepth,
            collapsedCount: collapsedCount,
            childMindMapCount: childMapCount,
            excerptLinkedCount: excerptLinkedCount,
            mergedExcerptTotal: mergedExcerptTotal,
            clozeNodeCount: clozeNodeCount,
            commentBlockTotal: commentTotal,
            frameCount: frames.count,
            crossLinkCount: links.count,
            colorDistribution: colorBuckets,
            tagDistribution: tagCounts,
            worldBounds: worldBounds
        )
        let colorSummary = colorBuckets.map { "[\($0.colorIndex) \($0.name): \($0.count)]" }.joined(separator: " ")
        try fmt.emitObject(
            payload,
            quietId: "\(nodes.count)",
            title: "MindMap Statistics — \(ss.title)",
            fields: [
                ("StudySet", "\(ss.title) (\(ss.id))"),
                ("Layout Style", "\(ss.layoutStyle.rawValue) (\(ss.layoutStyle.displayTitle))"),
                ("Nodes", "\(nodes.count) total · \(rootCount) roots · \(leafCount) leaves · max depth \(maxDepth)"),
                ("Structure", "\(collapsedCount) collapsed · \(childMapCount) child mindmaps · \(frames.count) frames · \(links.count) cross-links"),
                ("Content", "\(excerptLinkedCount) excerpt-linked (+\(mergedExcerptTotal) merged) · \(clozeNodeCount) cloze · \(commentTotal) comments"),
                ("Colors", colorSummary.isEmpty ? "—" : colorSummary),
                ("World Bounds", worldBounds.map { String(format: "(%.0f, %.0f, %.0f×%.0f)", $0.x, $0.y, $0.width, $0.height) } ?? "—")
            ]
        )
    }

    private func executeOutlineFilter(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
        let criteria = try buildFilterCriteria(cmd: cmd, db: db, allowPositionalQueryAt: 2)
        let documentSources = try relatedSources(for: criteria, studyID: ssID, db: db)
        let allNodes = try graph.listNodes(studySetID: ssID).sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.createdAt < $1.createdAt
        }
        let byID = Dictionary(uniqueKeysWithValues: allNodes.map { ($0.id, $0) })
        let excerptsByID = Dictionary(uniqueKeysWithValues: db.listExcerpts(studySetID: ssID).map { ($0.id, $0) })

        struct OutlineFilterHit: Codable, Sendable {
            let id: String
            let title: String
            let bodyPreview: String
            let depth: Int
            let breadcrumb: String
            let colorIndex: Int
            let pageIndex: Int?
            let isCollapsed: Bool
            let tags: [String]
        }

        func breadcrumbAndDepth(for node: MindMapNode) -> (Int, String) {
            var chain: [String] = [node.title]
            var cur = node.parentID ?? node.childMindMapOwnerID
            var seen = Set<String>([node.id])
            while let pid = cur, seen.insert(pid).inserted, let p = byID[pid] {
                chain.append(p.title)
                cur = p.parentID ?? p.childMindMapOwnerID
            }
            chain.reverse()
            return (max(0, chain.count - 1), chain.joined(separator: " › "))
        }

        let hits: [OutlineFilterHit] = allNodes.compactMap { n in
            let ex = n.excerptID.flatMap { excerptsByID[$0] }
            guard criteria.matches(node: n, excerpt: ex,
                                   additionalExcerpts: n.mergedExcerptIDs.compactMap { excerptsByID[$0] }, documentSourceIDs: documentSources) else { return nil }
            let (depth, crumb) = breadcrumbAndDepth(for: n)
            return OutlineFilterHit(
                id: n.id,
                title: n.title,
                bodyPreview: String(n.bodyText.replacingOccurrences(of: "\n", with: " ").prefix(100)),
                depth: depth,
                breadcrumb: crumb,
                colorIndex: n.colorIndex,
                pageIndex: n.pageIndex,
                isCollapsed: n.isCollapsed,
                tags: n.tags
            )
        }

        let rows = hits.map { h in
            [
                h.id,
                "L\(h.depth)",
                h.breadcrumb,
                h.pageIndex.map { "P.\($0 + 1)" } ?? "—",
                String(h.bodyPreview.prefix(40))
            ]
        }
        try fmt.emitList(
            hits,
            quietIds: hits.map(\.id),
            headers: ["NODE ID", "DEPTH", "OUTLINE PATH", "PAGE", "BODY PREVIEW"],
            rows: rows,
            emptyMessage: "No outline rows matched filter criteria.",
            footer: "Matched \(hits.count) of \(allNodes.count) outline item(s)."
        )
    }

    private func executeOutlineStats(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let ssID = try MarginCLICommandsMindMapAndOutline.requireStudySetID(cmd: cmd, db: db)
        guard let ss = db.getStudySet(id: ssID) else {
            throw MarginCLIError.notFound("StudySet '\(ssID)' not found.")
        }
        let nodes = try graph.listNodes(studySetID: ssID).sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.createdAt < $1.createdAt
        }
        let allIDs = Set(nodes.map(\.id))
        var childrenMap: [String: [MindMapNode]] = [:]
        var roots: [MindMapNode] = []
        for n in nodes {
            if let pid = n.parentID ?? n.childMindMapOwnerID, allIDs.contains(pid), pid != n.id {
                childrenMap[pid, default: []].append(n)
            } else {
                roots.append(n)
            }
        }

        var visibleRows = 0
        var depthCounts: [String: Int] = [:]
        func walkAll(_ n: MindMapNode, depth: Int, ancestorCollapsed: Bool) {
            depthCounts["L\(depth)", default: 0] += 1
            if !ancestorCollapsed {
                visibleRows += 1
            }
            for child in childrenMap[n.id] ?? [] {
                walkAll(child, depth: depth + 1, ancestorCollapsed: ancestorCollapsed || n.isCollapsed)
            }
        }
        for r in roots { walkAll(r, depth: 0, ancestorCollapsed: false) }

        let maxDepth = computeMaxHierarchyDepth(nodes: nodes)
        let collapsedBranches = nodes.filter(\.isCollapsed).count
        let rawFocused = db.getSetting(forKey: "focused_branch_\(ssID)")
        let focusedBranchID = (rawFocused?.isEmpty == false) ? rawFocused : nil

        struct OutlineStatsPayload: Codable, Sendable {
            let studySetID: String
            let studySetTitle: String
            let totalNodes: Int
            let visibleOutlineRows: Int
            let hiddenByCollapseCount: Int
            let rootCount: Int
            let collapsedBranchCount: Int
            let maxDepth: Int
            let depthDistribution: [String: Int]
            let focusedBranchNodeID: String?
        }
        let payload = OutlineStatsPayload(
            studySetID: ss.id,
            studySetTitle: ss.title,
            totalNodes: nodes.count,
            visibleOutlineRows: visibleRows,
            hiddenByCollapseCount: max(0, nodes.count - visibleRows),
            rootCount: roots.count,
            collapsedBranchCount: collapsedBranches,
            maxDepth: maxDepth,
            depthDistribution: depthCounts,
            focusedBranchNodeID: focusedBranchID
        )
        try fmt.emitObject(
            payload,
            quietId: "\(nodes.count)",
            title: "Outline Hierarchy Statistics — \(ss.title)",
            fields: [
                ("StudySet", "\(ss.title) (\(ss.id))"),
                ("Total Outline Nodes", "\(nodes.count)"),
                ("Visible Rows", "\(visibleRows) (\(max(0, nodes.count - visibleRows)) hidden under \(collapsedBranches) folded branch(es))"),
                ("Roots / Max Depth", "\(roots.count) root(s) · max depth \(maxDepth)"),
                ("Focused Branch", focusedBranchID ?? "—")
            ]
        )
    }

    private func executeNodeCommentAdd(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let hasExplicitPayload = cmd.flag("text", "content", "comment", "latex", "file", "text-file", "image", "image-path") != nil || cmd.positional(3) != nil
        let idFromArgOrFlag = cmd.positional(2) != nil || cmd.flag("node", "id") != nil
        let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id", allowStdinPipe: hasExplicitPayload)
        let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        guard var node = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
            throw MarginCLIError.notFound("Node '\(id)' not found.")
        }
        let kindRaw = cmd.flag("kind", "type") ?? CommentBlockKind.plainText.rawValue
        let kind = CommentBlockKind(rawValue: kindRaw) ?? .plainText
        let content = (try cmd.resolveText(inlineFlags: ["text", "content", "comment", "latex"], allowPipedStdin: idFromArgOrFlag)) ?? cmd.positional(3) ?? ""
        let imagePath = cmd.flag("image", "image-path").map(MarginCLIPaths.expand)
        guard !content.isEmpty || imagePath != nil else {
            throw MarginCLIError.usage("Usage: aexus-margin mindmap comment-add <node-id> --text <content> [--kind plainText|markdown|latex|image] [--image <path>]")
        }
        let block = CommentBlock(kind: kind, content: content, imagePath: imagePath)
        node.comments.append(block)
        node.updatedAt = Date()
        graph.recordUndo(studySetID: node.studySetID, actionName: "添加节点评论")
        try graph.upsertNode(node)
        MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        try fmt.emitObject(
            node,
            quietId: block.id,
            title: "Added Comment Block to Node",
            fields: [("Node ID", node.id), ("Comment ID", block.id), ("Kind", block.kind.rawValue), ("Total Comments", "\(node.comments.count)")]
        )
    }

    private func executeNodeTagMutation(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id")
        let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        guard var node = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
            throw MarginCLIError.notFound("Node '\(id)' not found.")
        }
        if cmd.hasFlag("clear") || cmd.positional(3)?.lowercased() == "clear" {
            node.tags = []
        } else {
            var newTags = cmd.csvFlags("tag", "tags", "add")
            let rmTags = Set(cmd.csvFlags("remove", "rm").map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 })
            if newTags.isEmpty && rmTags.isEmpty, let pos3 = cmd.positional(3) {
                newTags = pos3.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            }
            guard !newTags.isEmpty || !rmTags.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin mindmap tag-add <node-id> --tag <tag1,tag2> [--remove <tag>] [--clear]")
            }
            if !rmTags.isEmpty {
                node.tags.removeAll { rmTags.contains($0) }
            }
            for rawTag in newTags {
                let cleaned = rawTag.hasPrefix("#") ? String(rawTag.dropFirst()) : rawTag
                if !cleaned.isEmpty && !node.tags.contains(cleaned) {
                    node.tags.append(cleaned)
                }
            }
        }
        node.updatedAt = Date()
        graph.recordUndo(studySetID: node.studySetID, actionName: "更新节点标签")
        try graph.upsertNode(node)
        MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        try fmt.emitObject(
            node,
            quietId: node.id,
            title: "Updated Node Tags",
            fields: [("Node ID", node.id), ("Tags", node.tags.isEmpty ? "—" : node.tags.map { "#\($0)" }.joined(separator: " "))]
        )
    }

    private func executeNodeClone(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id")
        let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        guard let src = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
            throw MarginCLIError.notFound("Node '\(id)' not found.")
        }
        let allNodes = try graph.listNodes(studySetID: src.studySetID)
        let explicitParentRaw = cmd.flag("parent", "parent-id")
        let resolvedParentID: String?
        if let p = explicitParentRaw {
            if p.lowercased() == "root" || p.lowercased() == "none" {
                resolvedParentID = nil
            } else {
                guard let pNode = try graph.resolveNode(idOrPrefix: p, studySetID: src.studySetID), pNode.studySetID == src.studySetID else {
                    throw MarginCLIError.notFound("Target parent node '\(p)' not found in StudySet.")
                }
                resolvedParentID = pNode.id
            }
        } else {
            resolvedParentID = src.parentID
        }
        let parentNode = resolvedParentID.flatMap { pid in allNodes.first(where: { $0.id == pid }) }
        let resolvedOwnerID: String?
        if cmd.flag("child-owner") != nil || explicitParentRaw != nil || parentNode != nil {
            resolvedOwnerID = try resolveTargetChildMindMapOwnerID(
                forParent: parentNode,
                explicitFlag: cmd.flag("child-owner"),
                in: allNodes
            )
        } else {
            resolvedOwnerID = src.childMindMapOwnerID
        }
        let targetSiblings = allNodes
            .filter { $0.parentID == resolvedParentID && $0.childMindMapOwnerID == resolvedOwnerID }
            .sorted { $0.sortOrder < $1.sortOrder }

        var copy = src
        copy.id = UUID().uuidString
        copy.parentID = resolvedParentID
        copy.childMindMapOwnerID = resolvedOwnerID
        copy.linkedNodeIDs = []
        copy.hasChildMindMap = false
        copy.excerptID = nil
        copy.mergedExcerptIDs = []
        copy.sortOrder = (targetSiblings.map(\.sortOrder).max() ?? -1) + 1

        var candidateX: Double
        var candidateY: Double
        if explicitParentRaw != nil, resolvedParentID != src.parentID {
            candidateX = (parentNode?.x ?? 80) + (parentNode != nil ? 290 : 0)
            candidateY = (targetSiblings.last?.y ?? (parentNode?.y ?? 140)) + (targetSiblings.isEmpty ? 0 : 114)
        } else {
            candidateX = src.x + 36
            candidateY = src.y + 48
        }
        let sameScopeNodes = allNodes.filter { $0.childMindMapOwnerID == resolvedOwnerID }
        var nudgeSteps = 0
        while nudgeSteps < 32 && sameScopeNodes.contains(where: { abs($0.x - candidateX) < 12 && abs($0.y - candidateY) < 12 }) {
            candidateX += 36
            candidateY += 48
            nudgeSteps += 1
        }
        copy.x = candidateX
        copy.y = candidateY
        copy.createdAt = Date()
        copy.updatedAt = Date()
        graph.recordUndo(studySetID: copy.studySetID, actionName: "复制脑图节点")
        try graph.transaction {
            if let oid = resolvedOwnerID,
               var owner = allNodes.first(where: { $0.id == oid }),
               !owner.hasChildMindMap {
                owner.hasChildMindMap = true
                owner.updatedAt = Date()
                try graph.upsertNode(owner)
            }
            try graph.upsertNode(copy, clonedFrom: src.id)
        }
        MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        try fmt.emitObject(copy, quietId: copy.id, title: "Cloned MindMap Node", fields: [("New ID", copy.id), ("Source ID", src.id), ("Title", copy.title)])
    }

    private func executeNodeDelete(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let id = try cmd.requireID(at: 2, flags: ["node", "id"], label: "node-id")
        let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        guard let node = try graph.resolveNode(idOrPrefix: id, studySetID: explicitSS) else {
            throw MarginCLIError.notFound("Node '\(id)' not found.")
        }
        let cascade = cmd.boolValue("cascade") ?? true
        let allNodes = try graph.listNodes(studySetID: node.studySetID)
        let toDelete: Set<String> = cascade ? collectSubtreeIDs(rootID: node.id, in: allNodes, includeChildMindMapOwned: true) : [node.id]
        var affectedOldOwners = Set(allNodes.filter { toDelete.contains($0.id) }.compactMap(\.childMindMapOwnerID))
        let parentAfterSingleDelete = node.parentID.flatMap { pid in allNodes.first(where: { $0.id == pid }) }
        let inheritedOwnerOnSingleDelete = parentAfterSingleDelete.map { $0.hasChildMindMap ? $0.id : $0.childMindMapOwnerID } ?? node.childMindMapOwnerID
        graph.recordUndo(studySetID: node.studySetID, actionName: "删除脑图节点")
        try graph.transaction {
            var reboundRoots: [String] = []
            if !cascade {
                for var peer in allNodes where !toDelete.contains(peer.id) {
                    var changed = false
                    if peer.parentID == node.id {
                        peer.parentID = node.parentID
                        if peer.childMindMapOwnerID != inheritedOwnerOnSingleDelete {
                            if let prevO = peer.childMindMapOwnerID { affectedOldOwners.insert(prevO) }
                            peer.childMindMapOwnerID = inheritedOwnerOnSingleDelete
                        }
                        changed = true
                    } else if peer.childMindMapOwnerID == node.id {
                        affectedOldOwners.insert(node.id)
                        peer.childMindMapOwnerID = node.childMindMapOwnerID
                        changed = true
                    }
                    if changed {
                        peer.updatedAt = Date()
                        try graph.upsertNode(peer)
                        reboundRoots.append(peer.id)
                    }
                }
                if !reboundRoots.isEmpty {
                    try propagateChildMindMapScope(
                        fromRootIDs: reboundRoots,
                        in: node.studySetID,
                        db: db,
                        affectedOldOwnerIDs: &affectedOldOwners
                    )
                }
            }
            for delID in toDelete {
                try graph.deleteNode(id: delID, studySetID: node.studySetID)
            }
            try reconcileEmptyChildMindMapOwners(
                affectedOldOwners,
                excluding: toDelete,
                in: node.studySetID,
                db: db
            )
        }
        MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        struct DelNodeResult: Codable { let deletedIDs: [String]; let cascade: Bool }
        let res = DelNodeResult(deletedIDs: Array(toDelete).sorted(), cascade: cascade)
        try fmt.emitObject(res, quietId: node.id, title: "Deleted MindMap Node(s)", fields: [("Root Deleted", node.id), ("Count", "\(toDelete.count)")])
    }

    private func relatedSources(for criteria: MindMapFilterCriteria, studyID: String, db: MarginDatabase) throws -> Set<String> {
        guard !criteria.documentIDs.isEmpty else { return [] }
        let ids = Set(criteria.documentIDs.flatMap { db.listExcerpts(studySetID: studyID, documentID: $0).map(\.id) })
        return try db.virtualExcerptGroupIDs(for: ids)
    }

    private func buildFilterCriteria(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        allowPositionalQueryAt posIdx: Int?
    ) throws -> MindMapFilterCriteria {
        var colorSet = Set<Int>()
        for tok in cmd.csvFlags("color", "colors", "c") {
            guard let idx = MarginCLISyncBridge.parseColorIndex(tok) else {
                throw MarginCLIError.invalidInput("Invalid filter color '\(tok)'. Expected 0..15 or MN4 swatch name.")
            }
            colorSet.insert(idx)
        }
        let tagSet = Set(
            cmd.csvFlags("tag", "tags")
                .map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
                .filter { !$0.isEmpty }
        )
        var docSet = Set<String>()
        for tok in cmd.csvFlags("doc", "docs", "document") {
            guard let d = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: tok, in: db) else {
                throw MarginCLIError.notFound("Document '\(tok)' not found.")
            }
            docSet.insert(d.id)
        }
        let onlyComments = cmd.hasFlag("only-comments", "has-comments", "with-comments")
        let onlyCloze = cmd.hasFlag("only-cloze", "has-cloze", "cloze")
        let posQuery: String? = {
            guard let posIdx else { return nil }
            let joined = cmd.positionals.dropFirst(posIdx).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }()
        let query = cmd.flag("query", "q", "search", "text") ?? posQuery ?? ""

        return MindMapFilterCriteria(
            colorIndices: colorSet,
            tags: tagSet,
            documentIDs: docSet,
            onlyWithComments: onlyComments,
            onlyWithCloze: onlyCloze,
            searchText: query
        )
    }

    private func computeMaxHierarchyDepth(nodes: [MindMapNode]) -> Int {
        guard !nodes.isEmpty else { return 0 }
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var memo: [String: Int] = [:]
        func depth(of id: String, visiting: inout Set<String>) -> Int {
            if let cached = memo[id] { return cached }
            guard visiting.insert(id).inserted, let node = byID[id] else { return 1 }
            let d: Int
            if let pid = node.parentID ?? node.childMindMapOwnerID, byID[pid] != nil, pid != id {
                d = 1 + depth(of: pid, visiting: &visiting)
            } else {
                d = 1
            }
            visiting.remove(id)
            memo[id] = d
            return d
        }
        var maxD = 0
        for n in nodes {
            var vis = Set<String>()
            maxD = max(maxD, depth(of: n.id, visiting: &vis))
        }
        return maxD
    }

    private func shiftCommand(
        cmd: MarginCLIParsedCommand,
        newPrimary: String,
        newSub: String,
        dropCount: Int
    ) -> MarginCLIParsedCommand {
        let rest = Array(cmd.positionals.dropFirst(dropCount))
        return MarginCLIParsedCommand(
            globals: cmd.globals,
            positionals: [newPrimary, newSub] + rest,
            flags: cmd.flags,
            boolFlags: cmd.boolFlags,
            env: cmd.env
        )
    }

    private func resolveTargetChildMindMapOwnerID(
        forParent parent: MindMapNode?,
        explicitFlag: String?,
        in pool: [MindMapNode]
    ) throws -> String? {
        if let raw = explicitFlag?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let lower = raw.lowercased()
            if lower == "none" || lower == "nil" || lower == "main" || lower == "root" {
                return nil
            }
            guard let owner = pool.first(where: { $0.id == raw || $0.id.hasPrefix(raw) || $0.title == raw }) else {
                throw MarginCLIError.notFound("Child MindMap owner node '\(raw)' not found in StudySet.")
            }
            return owner.id
        }
        guard let parent else { return nil }
        return parent.hasChildMindMap ? parent.id : parent.childMindMapOwnerID
    }

    private func collectSameScopeDescendantIDs(
        of rootID: String,
        in pool: [MindMapNode]
    ) -> Set<String> {
        var childrenByParent: [String: [MindMapNode]] = [:]
        for n in pool {
            if let pid = n.parentID {
                childrenByParent[pid, default: []].append(n)
            }
        }
        var result: Set<String> = []
        var stack: [String] = [rootID]
        while let cur = stack.popLast() {
            for child in childrenByParent[cur] ?? [] where child.id != rootID && result.insert(child.id).inserted {
                if !child.hasChildMindMap {
                    stack.append(child.id)
                }
            }
        }
        return result
    }

    private func propagateChildMindMapScope(
        fromRootIDs rootIDs: [String],
        in studySetID: String,
        db: MarginDatabase,
        affectedOldOwnerIDs: inout Set<String>
    ) throws {
        let current = try graph.listNodes(studySetID: studySetID)
        var nodeByID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        var childrenByParent: [String: [String]] = [:]
        for n in current {
            if let pid = n.parentID {
                childrenByParent[pid, default: []].append(n.id)
            }
        }
        var queue: [String] = []
        var visited = Set<String>()
        for rid in rootIDs {
            guard let rNode = nodeByID[rid] else { continue }
            visited.insert(rid)
            if !rNode.hasChildMindMap {
                queue.append(rid)
            }
        }
        var head = 0
        while head < queue.count {
            let curID = queue[head]
            head += 1
            guard let curNode = nodeByID[curID] else { continue }
            let inheritedOwner = curNode.hasChildMindMap ? curNode.id : curNode.childMindMapOwnerID
            for childID in childrenByParent[curID] ?? [] where visited.insert(childID).inserted {
                guard var child = nodeByID[childID] else { continue }
                if child.childMindMapOwnerID != inheritedOwner {
                    if let prevO = child.childMindMapOwnerID {
                        affectedOldOwnerIDs.insert(prevO)
                    }
                    child.childMindMapOwnerID = inheritedOwner
                    child.updatedAt = Date()
                    nodeByID[childID] = child
                    try graph.upsertNode(child)
                }
                if !child.hasChildMindMap {
                    queue.append(childID)
                }
            }
        }
    }

    private func reconcileEmptyChildMindMapOwners(
        _ candidateOwnerIDs: Set<String>,
        excluding excludedIDs: Set<String> = [],
        in studySetID: String,
        db: MarginDatabase
    ) throws {
        guard !candidateOwnerIDs.isEmpty else { return }
        let postNodes = try graph.listNodes(studySetID: studySetID)
        for ownerID in candidateOwnerIDs where !excludedIDs.contains(ownerID) {
            let hasOwnedMembers = postNodes.contains {
                $0.id != ownerID && !excludedIDs.contains($0.id) && $0.childMindMapOwnerID == ownerID
            }
            if !hasOwnedMembers,
               var owner = postNodes.first(where: { $0.id == ownerID }),
               owner.hasChildMindMap {
                owner.hasChildMindMap = false
                owner.updatedAt = Date()
                try graph.upsertNode(owner)
            }
        }
    }

    private func collectSubtreeIDs(
        rootID: String,
        in pool: [MindMapNode],
        includeChildMindMapOwned: Bool = false
    ) -> Set<String> {
        var childrenMap: [String: [String]] = [:]
        for n in pool {
            if let pid = n.parentID { childrenMap[pid, default: []].append(n.id) }
            if includeChildMindMapOwned, let oid = n.childMindMapOwnerID {
                childrenMap[oid, default: []].append(n.id)
            }
        }
        var visited: Set<String> = [rootID]
        var stack: [String] = [rootID]
        while let cur = stack.popLast() {
            for child in childrenMap[cur] ?? [] where !visited.contains(child) {
                visited.insert(child)
                stack.append(child)
            }
        }
        return visited
    }
}
