import XCTest
import AexusCore
import MindMapCore

final class StudyMindMapNodeProjectionTests: XCTestCase {
    func testProjectionUsesNativeContentAndScopesCardAndExcerptMetadata() throws {
        let study = StudySet(title: "Research")
        let comment = CommentBlock(kind: .latex, content: "x^2")
        let source = Excerpt(id: "source", studySetID: study.id, documentID: "paper", pageIndex: 3,
                             text: "Source", rects: [.init(x: 1, y: 2, width: 3, height: 4)], colorIndex: 2)
        let old = MindMapNode(id: "legacy", studySetID: study.id, title: "Earlier", bodyText: "Earlier",
                              excerptID: source.id, comments: [comment], tags: ["obsolete"], colorIndex: 4)
        var original = Topic(id: StudyMindMapMigration.topicID(old.id), title: "Native title")
        original.extras["aexus.margin.legacyNodeID"] = .string(old.id)
        original.notes = "Edited notes\n\n$x^2$"
        original.labels = ["native-label"]
        original.collapsed = true
        StudyMindMapMigration.link(&original, to: [source.id, "foreign"])
        var duplicate = Topic(title: "Native copy")
        duplicate.extras["aexus.margin.legacyNodeID"] = .string(old.id)
        var sheet = MindMapCore.Sheet(root: .init(title: "Central", children: [original]))
        sheet.floating = [duplicate]
        let book = Workbook(sheets: [sheet, .init(title: "Second", root: .init(title: "Other central"))])
        let projection = StudyMindMapNodeProjection(workbook: book, study: study, legacyNodes: [old], excerpts: [source])

        XCTAssertEqual(projection.nodes.map(\.title), ["Central", "Native title", "Native copy", "Other central"])
        XCTAssertEqual(projection.nodeID(forTopicID: original.id), old.id)
        XCTAssertEqual(projection.nodeID(forTopicID: duplicate.id), duplicate.id.uuidString)
        let row = try XCTUnwrap(projection.nodes.first { $0.id == old.id })
        XCTAssertEqual(row.parentID, sheet.root.id.uuidString)
        XCTAssertEqual(row.bodyText, "Edited notes")
        XCTAssertEqual(row.comments, [comment])
        XCTAssertEqual(row.tags, ["native-label"])
        XCTAssertTrue(row.isCollapsed)
        XCTAssertEqual(row.documentID, "paper")
        XCTAssertEqual(row.pageIndex, 3)
        XCTAssertEqual(row.highlightRect, source.rects.first)
        XCTAssertEqual(row.colorIndex, 2)
        XCTAssertTrue(row.mergedExcerptIDs.isEmpty)
        let onlyNative = try XCTUnwrap(projection.nodes.first { $0.title == "Native copy" })
        XCTAssertNil(onlyNative.documentID)
        XCTAssertTrue(onlyNative.comments.isEmpty)
        XCTAssertEqual(try projection.applying(nodes: projection.nodes, to: book), book)
    }

    func testMovesPreserveImagesAnnotationsSheetFieldsAndSiblingOrder() throws {
        let study = StudySet(title: "Two sheets")
        var leaf = Topic(title: "Leaf")
        leaf.attachmentResource = "resources/file"
        leaf.image = Data([0, 2, 4])
        leaf.style.fontName = "Custom"
        var branch = Topic(title: "Branch", children: [leaf])
        branch.markers = ["priority-3"]
        let peer = Topic(title: "Peer")
        var first = MindMapCore.Sheet(title: "First", root: Topic(title: "A", children: [peer, branch]))
        var link = Relationship(source: branch.id, target: leaf.id, title: "Internal")
        link.lineWidth = 3
        first.relationships = [link, .init(source: peer.id, target: leaf.id, title: "Split")]
        var boundary = Boundary(topics: [leaf.id, branch.id], title: "Together")
        boundary.borderColor = "#559999"
        first.boundaries = [boundary]
        first.summaries = [.init(topics: [peer.id, branch.id], title: "Group")]
        let detached = Topic(title: "Detached")
        var second = MindMapCore.Sheet(title: "Second", root: Topic(title: "B"))
        second.floating = [detached]
        second.theme = "Preserve theme"
        var book = Workbook(sheets: [first, second])
        book.resources["resources/file"] = Data([42])
        book.metadata["activeSheetId"] = .string(second.id.uuidString)
        let projection = StudyMindMapNodeProjection(workbook: book, study: study, legacyNodes: [], excerpts: [])
        let moved = projection.nodes.map { value -> MindMapNode in
            var node = value
            if node.id == branch.id.uuidString { node.parentID = second.root.id.uuidString }
            if node.id == leaf.id.uuidString { node.title = "Revised"; node.isCollapsed = true }
            return node
        }
        let saved = try projection.applying(nodes: moved, to: book)
        XCTAssertEqual(saved.sheets.map(\.id), book.sheets.map(\.id))
        XCTAssertEqual(saved.sheets[0].root.children.map(\.id), [peer.id])
        XCTAssertEqual(saved.sheets[1].root.children.map(\.id), [branch.id])
        XCTAssertEqual(saved.sheets[1].floating, [detached])
        let savedLeaf = try XCTUnwrap(saved.sheets[1].find(leaf.id))
        XCTAssertEqual(savedLeaf.image, leaf.image)
        XCTAssertEqual(savedLeaf.attachmentResource, leaf.attachmentResource)
        XCTAssertEqual(savedLeaf.style, leaf.style)
        XCTAssertEqual(savedLeaf.title, "Revised")
        XCTAssertTrue(savedLeaf.collapsed)
        XCTAssertTrue(saved.sheets[0].relationships.isEmpty)
        XCTAssertEqual(saved.sheets[1].relationships, [link])
        XCTAssertEqual(saved.sheets[1].boundaries, [boundary])
        XCTAssertEqual(saved.sheets[0].summaries.first?.topics, [peer.id])
        XCTAssertEqual(saved.resources, book.resources)
        XCTAssertEqual(saved.metadata, book.metadata)
        XCTAssertEqual(saved.sheets[1].theme, second.theme)
    }

    func testCreatedAndClonedTopicsKeepNativeDetailsWithoutCreatingCards() throws {
        let study = StudySet(title: "Native")
        let excerpt = Excerpt(studySetID: study.id, documentID: "pdf", pageIndex: 3, text: "Original")
        var original = Topic(title: "Original", children: [.init(title: "Child")])
        original.foreignID = "archive-topic"
        original.link = "xmind:#archive-topic"
        original.extras["vendor-test"] = .string("custom")
        original.equation = "x^3"
        original.style.fill = "#abcdef"
        StudyMindMapMigration.link(&original, to: [excerpt.id])
        let book = Workbook(sheets: [.init(root: original)])
        let projection = StudyMindMapNodeProjection(workbook: book, study: study, legacyNodes: [], excerpts: [excerpt])
        var copy = try XCTUnwrap(projection.nodes.first)
        copy.id = UUID().uuidString
        copy.parentID = original.id.uuidString
        copy.excerptID = nil
        copy.documentID = nil
        copy.pageIndex = nil
        copy.sortOrder = 1
        let note = MindMapNode(studySetID: study.id, title: "Detached", bodyText: "Notes", documentID: "pdf", pageIndex: 9,
                               comments: [.init(content: "Comment")], tags: ["tag"], height: 147)
        let saved = try projection.applying(nodes: projection.nodes + [copy, note], to: book, clonedFrom: [copy.id: original.id.uuidString])
        let copied = try XCTUnwrap(saved.sheets[0].find(try XCTUnwrap(UUID(uuidString: copy.id))))
        XCTAssertEqual(copied.equation, "x^3")
        XCTAssertEqual(copied.style.fill, original.style.fill)
        XCTAssertEqual(copied.extras["vendor-test"], .string("custom"))
        XCTAssertTrue(copied.children.isEmpty)
        XCTAssertNil(copied.foreignID)
        XCTAssertEqual(copied.link, "xmind:#" + copy.id)
        XCTAssertTrue(StudyMindMapMigration.excerptIDs(for: copied).isEmpty)
        XCTAssertEqual(saved.sheets[0].floating.map(\.title), ["Detached"])
        let reread = StudyMindMapNodeProjection(workbook: saved, study: study, legacyNodes: [], excerpts: [excerpt])
        let persisted = try XCTUnwrap(reread.nodes.first { $0.id == note.id })
        XCTAssertEqual(persisted.bodyText, "Notes")
        XCTAssertEqual(persisted.documentID, "pdf")
        XCTAssertEqual(persisted.pageIndex, 9)
        XCTAssertEqual(persisted.comments, note.comments)
        XCTAssertEqual(persisted.height, 147)
        XCTAssertEqual(persisted.createdAt, note.createdAt)
        XCTAssertEqual(persisted.tags, ["tag"])
    }

    func testDeletionAndCentralTopicInvariants() throws {
        let study = StudySet(title: "Deletion")
        let branch = Topic(title: "Branch", children: [.init(title: "Descendant")])
        let retained = Topic(title: "Retained")
        var sheet = MindMapCore.Sheet(root: .init(title: "Central", children: [branch, retained]))
        sheet.relationships = [.init(source: retained.id, target: branch.id)]
        sheet.boundaries = [.init(topics: [branch.id, retained.id])]
        sheet.summaries = [.init(topics: [branch.children[0].id])]
        let book = Workbook(sheets: [sheet])
        let projection = StudyMindMapNodeProjection(workbook: book, study: study, legacyNodes: [], excerpts: [])
        XCTAssertThrowsError(try projection.applying(nodes: projection.nodes.dropFirst().map { $0 }, to: book))
        var movedRoot = projection.nodes
        movedRoot[0].parentID = branch.id.uuidString
        XCTAssertThrowsError(try projection.applying(nodes: movedRoot, to: book))
        var cycle = projection.nodes
        cycle[1].parentID = branch.children[0].id.uuidString
        XCTAssertThrowsError(try projection.applying(nodes: cycle, to: book))
        let deleted = Set(branch.flattened.map { $0.id.uuidString })
        let saved = try projection.applying(nodes: projection.nodes.filter { !deleted.contains($0.id) }, to: book)
        XCTAssertEqual(saved.sheets[0].root.children, [retained])
        XCTAssertTrue(saved.sheets[0].relationships.isEmpty)
        XCTAssertEqual(saved.sheets[0].boundaries.first?.topics, [retained.id])
        XCTAssertTrue(saved.sheets[0].summaries.isEmpty)
    }

    func testChildMapConversionUsesARealSheetAndPreservesNestedTopics() throws {
        let study = StudySet(title: "Nested")
        let child = Topic(title: "Child", children: [.init(title: "Deep")])
        let branch = Topic(title: "Branch", children: [child])
        let book = Workbook(sheets: [.init(root: .init(title: "Root", children: [branch]))])
        let projection = StudyMindMapNodeProjection(workbook: book, study: study, legacyNodes: [], excerpts: [])
        var changed = projection.nodes
        changed[1].hasChildMindMap = true
        changed[2].childMindMapOwnerID = changed[1].id
        changed[3].childMindMapOwnerID = changed[1].id
        let saved = try projection.applying(nodes: changed, to: book)
        XCTAssertEqual(saved.sheets.count, 2)
        XCTAssertEqual(saved.sheets[1].extras[StudyMindMapMigration.legacyMapKey], .string(branch.id.uuidString))
        XCTAssertEqual(saved.sheets[1].root.children.first?.id, child.id)
        XCTAssertEqual(saved.sheets[1].root.children.first?.children.first?.id, child.children[0].id)
        let reread = StudyMindMapNodeProjection(workbook: saved, study: study, legacyNodes: [], excerpts: [])
        XCTAssertEqual(reread.nodes.first { $0.id == branch.id.uuidString }?.hasChildMindMap, true)
        XCTAssertEqual(reread.nodes.first { $0.id == child.id.uuidString }?.childMindMapOwnerID, branch.id.uuidString)
    }
}
