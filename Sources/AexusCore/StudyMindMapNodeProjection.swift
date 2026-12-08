import Foundation
import MindMapCore

/// The card-shaped view used by the original study CLI. Native geometry,
/// hierarchy and editable topic content come from the workbook. An existing
/// card contributes only study-specific fields that standard mind-map files do not model.
public struct StudyMindMapNodeProjection {
    public let nodes: [MindMapNode]
    private let nodeIDs: [UUID: String]
    private let legacyIDs: Set<String>

    public func nodeID(forTopicID id: UUID) -> String? { nodeIDs[id] }

    public init(workbook: Workbook, study: StudySet, legacyNodes: [MindMapNode], excerpts: [Excerpt],
                includeLayout: Bool = false) {
        let legacy = Dictionary(uniqueKeysWithValues: legacyNodes.map { ($0.id, $0) })
        legacyIDs = Set(legacy.keys)
        let existing = Dictionary(legacyNodes.map { (StudyMindMapMigration.topicID($0.id), $0.id) },
                                  uniquingKeysWith: { first, _ in first })
        let sources = Dictionary(uniqueKeysWithValues: excerpts.filter { $0.studySetID == study.id }.map { ($0.id, $0) })
        let topics = workbook.sheets.flatMap(\.allTopics)
        let nativeIDs = Set(topics.map(\.id))
        let aliases = Dictionary(grouping: topics.compactMap { topic -> (String, UUID)? in
            guard case .string(let alias)? = topic.extras[StudyMindMapMigration.legacyTopicKey] else { return nil }
            return (alias, topic.id)
        }, by: { $0.0 })
        var ids: [UUID: String] = [:]
        for topic in topics {
            var id = existing[topic.id] ?? topic.id.uuidString
            if case .string(let alias)? = topic.extras[StudyMindMapMigration.legacyTopicKey], !alias.isEmpty {
                let canonical = StudyMindMapMigration.topicID(alias)
                // A native duplication can retain the migrated alias. Reserve it
                // for its original if present and keep copies independently addressable.
                if canonical == topic.id || (aliases[alias]?.count == 1 && !nativeIDs.contains(canonical)) { id = alias }
            }
            ids[topic.id] = id
        }
        nodeIDs = ids
        let owners = Set(workbook.sheets.compactMap(Self.owner))
        var projected: [MindMapNode] = []
        projected.reserveCapacity(topics.count)
        var rootOrder = 0
        for sheet in workbook.sheets {
            let owner = Self.owner(sheet)
            let frames = includeLayout ? MindLayout.compute(sheet).frames : [:]
            var pending: [(topic: Topic, parent: String?, order: Int)] = []
            let forest = [sheet.root] + sheet.floating
            for (offset, topic) in forest.enumerated().reversed() { pending.append((topic, nil, rootOrder + offset)) }
            rootOrder += forest.count
            while let (topic, parent, order) = pending.popLast() {
                let id = ids[topic.id]!
                var node = legacy[id] ?? MindMapNode(id: id, studySetID: study.id, title: topic.title,
                                                     createdAt: study.createdAt, updatedAt: study.updatedAt)
                if legacy[id] == nil, let value = topic.extras[Details.key], let details = try? Details.decode(value) {
                    details.restore(into: &node)
                }
                node.parentID = parent
                node.childMindMapOwnerID = owner
                node.hasChildMindMap = owners.contains(id)
                node.sortOrder = order
                node.title = topic.title
                node.tags = topic.labels
                node.isCollapsed = topic.collapsed
                node.bodyText = Self.body(of: topic, comments: node.comments)
                let captures = StudyMindMapMigration.excerptIDs(for: topic).compactMap { sources[$0] }
                if let source = captures.first {
                    node.documentID = source.documentID
                    node.pageIndex = source.pageIndex
                    node.highlightRect = source.rects.first
                    node.imagePath = source.imagePath ?? node.imagePath
                    node.colorIndex = source.colorIndex
                } else if node.excerptID != nil {
                    node.documentID = nil
                    node.pageIndex = nil
                    node.highlightRect = nil
                }
                node.excerptID = captures.first?.id
                node.mergedExcerptIDs = captures.dropFirst().map(\.id)
                if let hex = topic.style.fill?.uppercased(), let index = Self.swatches[hex] { node.colorIndex = index }
                if let frame = frames[topic.id] {
                    node.x = frame.minX
                    node.y = frame.minY
                    node.width = frame.width
                    node.height = frame.height
                }
                if let point = topic.position { node.x = point.x; node.y = point.y }
                if let width = topic.style.fixedWidth { node.width = width }
                projected.append(node)
                for (index, child) in topic.children.enumerated().reversed() { pending.append((child, id, index)) }
            }
        }
        nodes = projected
    }

    private static func owner(_ sheet: MindMapCore.Sheet) -> String? {
        if case .string(let owner)? = sheet.extras[StudyMindMapMigration.legacyMapKey] { return owner }
        return nil
    }

    private static let swatches = Dictionary(AexusTokens.highlightPalette.flatMap {
        [($0.cardHeader.hexString.uppercased(), $0.index), ($0.base.hexString.uppercased(), $0.index)]
    }, uniquingKeysWith: { first, _ in first })

    private static func body(of topic: Topic, comments: [CommentBlock]) -> String {
        let suffix = StudyMindMapMigration.notes(body: "", comments: comments)
        if !suffix.isEmpty {
            if topic.notes == suffix { return "" }
            if topic.notes.hasSuffix("\n\n" + suffix) { return String(topic.notes.dropLast(2 + suffix.count)) }
        }
        return topic.notes
    }

    /// Only materialize this metadata when a native topic is actually edited
    /// through the study CLI. Browsing a map never creates card or review rows.
    private struct Details: Codable {
        static let key = "aexus.margin.nodeDetails"
        let comments: [CommentBlock]?
        let documentID: String?
        let pageIndex: Int?
        let highlightRect: CodableRect?
        let imagePath: String?
        let height: Double?
        let linkedNodeIDs: [String]?
        let createdAt: Date
        let updatedAt: Date

        init(_ node: MindMapNode) {
            comments = node.comments.isEmpty ? nil : node.comments
            documentID = node.excerptID == nil ? node.documentID : nil
            pageIndex = node.excerptID == nil ? node.pageIndex : nil
            highlightRect = node.excerptID == nil ? node.highlightRect : nil
            imagePath = node.imagePath
            height = node.height == 92 ? nil : node.height
            linkedNodeIDs = node.linkedNodeIDs.isEmpty ? nil : node.linkedNodeIDs
            createdAt = node.createdAt
            updatedAt = node.updatedAt
        }

        func restore(into node: inout MindMapNode) {
            node.comments = comments ?? []
            node.documentID = documentID
            node.pageIndex = pageIndex
            node.highlightRect = highlightRect
            node.imagePath = imagePath
            if let height { node.height = height }
            node.linkedNodeIDs = linkedNodeIDs ?? []
            node.createdAt = createdAt
            node.updatedAt = updatedAt
        }

        func encoded() throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(self)) }
        static func decode(_ value: JSONValue) throws -> Self {
            try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(value))
        }
    }

    private func write(_ row: MindMapNode, previous: MindMapNode?, into topic: inout Topic) throws {
        topic.title = row.title
        topic.labels = row.tags
        topic.collapsed = row.isCollapsed
        if previous?.bodyText != row.bodyText || previous?.comments != row.comments {
            var comments = row.comments
            // A native notes edit may already have removed the original comment
            // text. Retain structured card comments without reinserting that text.
            if let previous, !previous.comments.isEmpty, previous.bodyText == topic.notes {
                let old = Set(previous.comments)
                comments.removeAll { old.contains($0) }
            }
            topic.notes = StudyMindMapMigration.notes(body: row.bodyText, comments: comments)
        }
        if previous?.colorIndex != row.colorIndex { topic.style.fill = AexusTokens.swatch(row.colorIndex).cardHeader.hexString }
        if previous?.x != row.x || previous?.y != row.y { topic.position = CGPoint(x: row.x, y: row.y) }
        if previous?.width != row.width { topic.style.fixedWidth = row.width }
        if previous?.excerptID != row.excerptID || previous?.mergedExcerptIDs != row.mergedExcerptIDs {
            StudyMindMapMigration.link(&topic, to: [row.excerptID].compactMap { $0 } + row.mergedExcerptIDs)
        }
        if previous?.imagePath != row.imagePath, let path = row.imagePath,
           let image = StudyMindMapMigration.firstImage([path]) { topic.image = image }
        if !legacyIDs.contains(row.id) { topic.extras[Details.key] = try Details(row).encoded() }
    }

    public func applying(nodes updated: [MindMapNode], to original: Workbook,
                         clonedFrom: [String: String] = [:]) throws -> Workbook {
        let before = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard before.count == nodes.count, after.count == updated.count else { throw InvalidGraph("主题 ID 重复") }
        if before == after { return original }
        var result = original
        let originalRoots = Dictionary(uniqueKeysWithValues: original.sheets.map { ($0.id, $0.root.id) })
        var oldSheet: [String: UUID] = [:]
        var originals: [String: Topic] = [:]
        for sheet in original.sheets {
            for topic in sheet.allTopics {
                guard let id = nodeIDs[topic.id] else { throw StudyMindMapError.revisionConflict }
                oldSheet[id] = sheet.id
                originals[id] = topic
            }
        }

        // Child maps are real sheets. Other sheets and their central topics
        // retain their identity even if the user reparents a detached branch.
        result.sheets.removeAll { sheet in
            guard let owner = Self.owner(sheet) else { return false }
            return after[owner]?.hasChildMindMap != true && before[owner]?.hasChildMindMap == true
        }
        var ownerSheet: [String: UUID] = [:]
        for sheet in result.sheets {
            if let owner = Self.owner(sheet) { ownerSheet[owner] = sheet.id }
        }
        for node in updated where node.hasChildMindMap && ownerSheet[node.id] == nil {
            var sheet = MindMapCore.Sheet(title: node.title, root: Topic(title: node.title))
            sheet.extras[StudyMindMapMigration.legacyMapKey] = .string(node.id)
            result.sheets.append(sheet)
            ownerSheet[node.id] = sheet.id
        }
        guard !result.sheets.isEmpty else { throw InvalidGraph("工作簿需要保留至少一张画布") }
        let sheetIDs = Set(result.sheets.map(\.id))
        let active = original.sheets[original.storedActiveSheetIndex].id
        if !sheetIDs.contains(active) { result.metadata["activeSheetId"] = .string(result.sheets[0].id.uuidString) }
        let defaultSheet = sheetIDs.contains(active) ? active : result.sheets[0].id
        var sheetOf: [String: UUID] = [:]
        var rootOf: [UUID: String] = [:]
        var rootIDs: Set<String> = []
        var topics: [String: Topic] = [:]
        for sheet in result.sheets {
            let root = nodeIDs[sheet.root.id] ?? sheet.root.id.uuidString
            if originalRoots[sheet.id] != nil {
                guard let row = after[root], row.parentID == nil, row.childMindMapOwnerID == Self.owner(sheet) else {
                    throw InvalidGraph("画布的中心主题不能移出或删除")
                }
            }
            sheetOf[root] = sheet.id
            rootOf[sheet.id] = root
            rootIDs.insert(root)
            topics[root] = sheet.root
        }
        for row in updated {
            var topic = originals[row.id] ?? Topic(id: StudyMindMapMigration.topicID(row.id), title: row.title)
            let origin = clonedFrom[row.id]
            if let origin, var copy = originals[origin] {
                if let link = copy.link, link.lowercased().hasPrefix("xmind:#") {
                    let raw = String(link.dropFirst(7))
                    let id = raw.removingPercentEncoding ?? raw
                    if UUID(uuidString: id) == copy.id || id == copy.foreignID { copy.link = "xmind:#" + topic.id.uuidString }
                }
                copy.id = topic.id
                copy.foreignID = nil
                copy.extras.removeValue(forKey: StudyMindMapMigration.legacyTopicKey)
                copy.extras.removeValue(forKey: Details.key)
                StudyMindMapMigration.link(&copy, to: [])
                topic = copy
            }
            if before[row.id] != row {
                try write(row, previous: before[row.id] ?? origin.flatMap { before[$0] }, into: &topic)
            }
            if originals[row.id] == nil && UUID(uuidString: row.id) != topic.id {
                topic.extras[StudyMindMapMigration.legacyTopicKey] = .string(row.id)
            }
            topic.children = []
            topics[row.id] = topic

            // Resolve a moved subtree in one pass. Each visited ancestor gets
            // memoized, including when descendants occur before their new parent.
            var path: [String] = []
            var visiting: Set<String> = []
            var next = row.id
            while sheetOf[next] == nil {
                guard visiting.insert(next).inserted, let current = after[next] else { throw InvalidGraph("上级主题缺失或形成循环") }
                path.append(next)
                if let owner = current.childMindMapOwnerID, let scope = ownerSheet[owner] {
                    sheetOf[next] = scope
                } else if let parent = current.parentID {
                    next = parent
                } else {
                    let retained = oldSheet[next].flatMap { sheetIDs.contains($0) ? $0 : nil }
                    sheetOf[next] = retained ?? defaultSheet
                }
            }
            for item in path { sheetOf[item] = sheetOf[next] }
        }

        var children: [String: [String]] = [:]
        var floating: [UUID: [String]] = [:]
        for row in updated where !rootIDs.contains(row.id) {
            let sheet = sheetOf[row.id]!
            if let parent = row.parentID {
                guard after[parent] != nil else { throw InvalidGraph("上级主题不存在") }
                if sheetOf[parent] == sheet { children[parent, default: []].append(row.id) }
                else if row.childMindMapOwnerID == parent { children[rootOf[sheet]!, default: []].append(row.id) }
                else { throw InvalidGraph("主题及其上级必须在同一张画布") }
            } else {
                floating[sheet, default: []].append(row.id)
            }
        }
        // Swift's stable sort keeps the native sibling order for equal ranks.
        func ordered(_ ids: [String]) -> [String] {
            ids.sorted { after[$0]!.sortOrder < after[$1]!.sortOrder }
        }
        children = children.mapValues(ordered)
        floating = floating.mapValues(ordered)
        var count = 0
        var destinations: [UUID: UUID] = [:]
        for index in result.sheets.indices {
            let sheet = result.sheets[index].id
            let root = rootOf[sheet]!
            let floats = floating[sheet, default: []]
            var visit = [root] + floats
            var cursor = 0
            while cursor < visit.count {
                let id = visit[cursor]
                cursor += 1
                visit.append(contentsOf: children[id, default: []])
            }
            count += visit.count
            for id in visit.reversed() {
                var topic = topics.removeValue(forKey: id)!
                topic.children = children[id, default: []].map { topics.removeValue(forKey: $0)! }
                destinations[topic.id] = sheet
                topics[id] = topic
            }
            result.sheets[index].root = topics.removeValue(forKey: root)!
            result.sheets[index].floating = floats.map { topics.removeValue(forKey: $0)! }
        }
        guard count == after.count + rootIDs.subtracting(after.keys).count else { throw InvalidGraph("主题层级形成循环") }
        let changedSheets = Set(nodeIDs.compactMap { native, id in
            destinations[native] == oldSheet[id] ? nil : native
        })
        if !changedSheets.isEmpty {
            Self.relocateAnnotations(in: &result, original: original, destinations: destinations, changed: changedSheets)
        }
        return result
    }

    private struct InvalidGraph: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static func relocateAnnotations(in result: inout Workbook, original: Workbook,
                                            destinations: [UUID: UUID], changed: Set<UUID>) {
        let indices = Dictionary(uniqueKeysWithValues: result.sheets.indices.map { (result.sheets[$0].id, $0) })
        for index in result.sheets.indices {
            result.sheets[index].relationships = []
            result.sheets[index].boundaries = []
            result.sheets[index].summaries = []
        }
        // Mind-map annotations belong to one sheet. Preserve moved groups and
        // their formatting, trimming only participants separated or deleted.
        func group(_ ids: [UUID], from sheet: UUID) -> (Int, [UUID])? {
            if let index = indices[sheet], changed.isDisjoint(with: ids) { return (index, ids) }
            let live = ids.compactMap { id in destinations[id].map { (id, $0) } }
            guard let destination = live.first(where: { $0.1 == sheet })?.1 ?? live.first?.1,
                  let index = indices[destination] else { return nil }
            return (index, live.compactMap { $0.1 == destination ? $0.0 : nil })
        }
        for old in original.sheets {
            for relationship in old.relationships {
                if !changed.contains(relationship.source), !changed.contains(relationship.target), let index = indices[old.id] {
                    result.sheets[index].relationships.append(relationship)
                } else if let sheet = destinations[relationship.source], destinations[relationship.target] == sheet,
                   let index = indices[sheet] { result.sheets[index].relationships.append(relationship) }
            }
            for var boundary in old.boundaries {
                if let (index, ids) = group(boundary.topics, from: old.id) {
                    boundary.topics = ids
                    result.sheets[index].boundaries.append(boundary)
                }
            }
            for var summary in old.summaries {
                if let (index, ids) = group(summary.topics, from: old.id) {
                    summary.topics = ids
                    result.sheets[index].summaries.append(summary)
                }
            }
        }
    }
}


extension StudyMindMapNodeProjection {
    public func frames(in book: Workbook, studySetID: String, legacy raw: [MindMapFrame]) -> [MindMapFrame] {
        let byNode = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let byID = Dictionary(grouping: raw, by: { StudyMindMapMigration.topicID($0.id) })
        var frames: [MindMapFrame] = []
        for sheet in book.sheets {
            for boundary in sheet.boundaries {
                let ids = boundary.topics.compactMap(nodeID(forTopicID:))
                let rows = ids.compactMap { byNode[$0] }
                let rect = rows.dropFirst().reduce(rows.first?.frameRect ?? .zero) { $0.union($1.frameRect) }.insetBy(dx: -26, dy: -32)
                var frame = byID[boundary.id]?.first ?? MindMapFrame(id: boundary.id.uuidString, studySetID: studySetID,
                        title: boundary.title, nodeIDs: ids, rect: CodableRect(rect), createdAt: .distantPast)
                frame.title = boundary.title
                frame.nodeIDs = ids
                frame.childMindMapOwnerID = rows.first?.childMindMapOwnerID
                if let color = Self.swatch(for: boundary.borderColor) { frame.colorIndex = color }
                frames.append(frame)
            }
        }
        let seen = Set(frames.map(\.id))
        // Older unanchored rectangles have no native topic membership.
        return frames + raw.filter { $0.nodeIDs.isEmpty && !seen.contains($0.id) }
    }

    public func crossLinks(in book: Workbook, studySetID: String, legacy raw: [CrossLink]) -> [CrossLink] {
        let byID = Dictionary(grouping: raw, by: { StudyMindMapMigration.topicID($0.id) })
        return book.sheets.flatMap(\.relationships).compactMap { edge in
            guard let source = nodeID(forTopicID: edge.source),
                  let target = nodeID(forTopicID: edge.target) else { return nil }
            var link = byID[edge.id]?.first ?? CrossLink(id: edge.id.uuidString, studySetID: studySetID,
                                                        sourceNodeID: source, targetNodeID: target, createdAt: .distantPast)
            link.sourceNodeID = source
            link.targetNodeID = target
            link.label = edge.title
            link.style = edge.startArrow == "arrow" ? .bidirectional : edge.lineStyle == "dashed" ? .dashed : .curvedArrow
            if let color = Self.swatch(for: edge.lineColor) { link.colorIndex = color }
            return link
        }
    }

    private static func swatch(for hex: String?) -> Int? {
        guard let hex else { return nil }
        return (0..<16).first { AexusTokens.swatch($0).base.hexString.caseInsensitiveCompare(hex) == .orderedSame }
    }
}
