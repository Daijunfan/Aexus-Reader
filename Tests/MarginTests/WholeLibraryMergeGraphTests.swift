import CoreGraphics
import Foundation
import PDFKit
import XCTest
import XmindCore

@testable import MarginCore

final class WholeLibraryMergeGraphTests: XCTestCase {
    func testFullReexportKeepsActualNestedManagedSourceWhenHistoryUsesItForBothFileRoles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try MarginDatabase(path: root.appendingPathComponent("live/library.sqlite").path)
        let id = UUID().uuidString
        let old = db.managedDocumentsDirectory.appendingPathComponent(id).appendingPathComponent("course.pdf")
        let kept = db.managedDocumentsDirectory.appendingPathComponent(".retained/ManagedDocuments")
            .appendingPathComponent(id).appendingPathComponent("course.pdf")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(x: 0, y: 0, width: 120, height: 180)
        let ctx = try XCTUnwrap(CGContext(old as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        ctx.stroke(CGRect(x: 4, y: 7, width: 30, height: 25))
        ctx.endPDFPage()
        ctx.closePDF()
        try FileManager.default.copyItem(at: old, to: kept)
        let doc = MarginDocument(
            id: id, title: "Merged retained source", filePath: kept.path, originalFilePath: kept.path)
        try db.upsertDocument(doc)
        _ = try NotebookVersionStore(database: db).save(
            owner: .init(kind: .document, id: id), reason: .manual, label: "Retained")
        let archive = try MarginWholeLibraryBackup.capture(
            database: db, mode: .full, in: root.appendingPathComponent("new"))
        XCTAssertEqual(archive.inventory.sourceDocumentIDs, [id])
        XCTAssertEqual(
            archive.inventory.files.filter { $0.kind == .document }.map(\.relativePath),
            ["ManagedDocuments/.retained/ManagedDocuments/\(id)/course.pdf"])
        XCTAssertEqual(
            archive.sources.values.map { $0.standardizedFileURL.resolvingSymlinksInPath() },
            [kept.standardizedFileURL.resolvingSymlinksInPath()])
    }

    func testSelfMergeReidentifiesBothScopesNativeLinksSearchAndHistoricalAssets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let activeRoot = root.appendingPathComponent("Live")
        let db = try MarginDatabase(path: activeRoot.appendingPathComponent("main.sqlite").path)
        let source = root.appendingPathComponent("source.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 300)
        let context = try XCTUnwrap(CGContext(source as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.stroke(CGRect(x: 20, y: 40, width: 70, height: 20))
        context.endPDFPage()
        context.closePDF()
        let sourceBytes = try Data(contentsOf: source)
        let folder = CategoryFolder(name: "Shelf")
        let sub = CategoryFolder(name: "Copied folder", parentID: folder.id)
        try db.upsertFolder(folder)
        try db.upsertFolder(sub)
        let doc = MarginDocument(title: "Article", filePath: source.path, folderID: sub.id)
        try db.upsertDocument(doc)
        let study = StudySet(title: "Portable", documentIDs: [doc.id], folderID: folder.id)
        try db.upsertStudySet(study)
        let picture = db.mediaDirectoryURL.appendingPathComponent("diagram.png")
        let pixels = Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aI20AAAAASUVORK5CYII=")!
        try pixels.write(to: picture)
        let rawID = "legacy-card-alpha"
        let capture = Excerpt(
            studySetID: study.id, documentID: doc.id, pageIndex: 0, text: doc.id, imagePath: picture.path,
            rects: [.init(x: 0.1, y: 0.2, width: 0.35, height: 0.1, isNormalized: true)], linkedNodeID: rawID)
        try db.upsertExcerpt(capture)
        let local = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, text: study.id, rects: capture.rects)
        try db.upsertExcerpt(local)
        let node = MindMapNode(
            id: rawID, studySetID: study.id, title: capture.id, bodyText: study.id, excerptID: capture.id,
            documentID: doc.id, pageIndex: 0, imagePath: picture.path,
            comments: [.init(kind: .image, content: rawID, imagePath: picture.path)])
        try db.upsertNode(node)
        let child = MindMapNode(studySetID: study.id, parentID: node.id, title: "Child", linkedNodeIDs: [node.id])
        try db.upsertNode(child)
        let frame = MindMapFrame(
            id: "raw-frame", studySetID: study.id, title: node.id, nodeIDs: [node.id, child.id],
            rect: .init(x: 5, y: 6, width: 50, height: 40))
        let link = CrossLink(
            id: "raw-link", studySetID: study.id, sourceNodeID: node.id, targetNodeID: child.id, label: doc.id)
        try db.upsertFrame(frame)
        try db.upsertCrossLink(link)
        let standalonePaper = try db.extendPDFExcerpt(local, text: capture.id).note
        let paper = try db.extendPDFExcerpt(capture, text: study.id).note
        let mark = PageAnnotation(
            studySetID: study.id, documentID: doc.id, pageIndex: 0, kind: .textbox, linkedNodeID: child.id,
            textContent: node.id)
        try db.upsertAnnotation(mark)
        try db.upsertDocumentPageText(
            documentID: doc.id, documentTitle: doc.title, pageIndex: 0, rawText: study.id, ocrText: capture.id)
        let card = Flashcard(
            studySetID: study.id, deckName: "Deck", sourceNodeID: node.id, sourceExcerptID: capture.id,
            documentID: doc.id, pageIndex: 0, frontTitle: "Question", frontPrompt: node.id, backContent: study.id)
        try db.upsertFlashcard(card)
        let log = ReviewLog(
            cardID: card.id, studySetID: study.id, rating: .good, stateBefore: .new, stabilityBefore: 0,
            stabilityAfter: 3, difficultyBefore: 0, difficultyAfter: 4, scheduledDays: 2)
        try db.insertReviewLog(log)
        var native = try StudyXmindMigration.openWorkbook(studyID: study.id, database: db)
        let originalTopic = StudyXmindMigration.topicID(rawID)
        let childID = try XCTUnwrap(UUID(uuidString: child.id))
        XCTAssertTrue(
            native.workbook.sheets[0].update(originalTopic) {
                $0.link = "xmind:#" + childID.uuidString
                $0.image = pixels
                $0.notes = study.id
                $0.extras["vendor-string"] = .string(capture.id)
            })
        XCTAssertTrue(native.workbook.sheets[0].update(childID) { $0.link = "https://example.com/" + study.id })
        native.workbook.resources["resources/notes.txt"] = Data(study.id.utf8)
        try StudyXmindMigration.saveCommandWorkbook(
            native.workbook, studyID: study.id, expectedRevision: native.revision, database: db)
        let service = MarginVirtualPDFService(database: db)
        let virtual = try service.create(
            title: "Picked",
            pages: service.pages(
                from: .init(documentID: doc.id, firstPage: 0, kind: .selection, excerptIDs: [capture.id])),
            studySetID: study.id)
        let alias = try XCTUnwrap(db.listExcerpts(studySetID: study.id, documentID: virtual.id).first)
        try db.setSettingChecked(node.id, forKey: "focused_node_" + study.id)
        try db.setSettingChecked(
            capture.id, forKey: MarginDocumentTOCResolver.bookmarkNoteKey(documentID: doc.id, pageIndex: 0))
        let oldVersion = try NotebookVersionStore(database: db).save(
            owner: .init(kind: .study, id: study.id), reason: .manual, label: "Initial")
        let ids = LibraryMergeIdentities()
        XCTAssertEqual(ids.id("", as: .study), "")
        XCTAssertEqual(ids.id(rawID, as: .node), ids.id(originalTopic.uuidString, as: .node))
        XCTAssertThrowsError(
            try MarginLibraryMergeGraph.remap(databaseAt: URL(fileURLWithPath: db.databasePath), identities: ids))
        let archived = try MarginWholeLibraryBackup.capture(
            database: db, mode: .full, in: root.appendingPathComponent("snapshot"))
        let prepared = activeRoot.appendingPathComponent("ManagedDocuments/kept-library")
        try FileManager.default.createDirectory(at: prepared, withIntermediateDirectories: true)
        for file in archived.inventory.files {
            let dest = prepared.appendingPathComponent(file.relativePath)
            try FileManager.default.createDirectory(
                at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: XCTUnwrap(archived.sources[file.relativePath]), to: dest)
        }
        let stage = prepared.appendingPathComponent("library.sqlite")
        try FileManager.default.copyItem(at: archived.databaseURL, to: stage)
        try MarginWholeLibraryBackup.relocate(databaseAt: stage, inventory: archived.inventory, to: prepared)
        try MarginWholeLibraryBackup.rebaseForActiveRestore(databaseAt: stage, from: prepared, to: activeRoot)
        do {
            let isolated = try MarginDatabase(path: stage.path)
            try NotebookVersionStore(database: isolated).remapForLibraryMerge(identities: ids, activeRoot: activeRoot)
        }
        try MarginLibraryMergeGraph.remap(databaseAt: stage, identities: ids)
        XCTAssertThrowsError(try MarginLibraryMergeGraph.remap(databaseAt: stage, identities: ids))
        try db.appendRemappedLibrary(from: stage)

        let newDoc = ids.id(doc.id, as: .document)
        let newStudy = ids.id(study.id, as: .study)
        let copyNode = ids.id(node.id, as: .node)
        let newEx = ids.id(capture.id, as: .excerpt)
        let copyChild = ids.id(child.id, as: .node)
        let newVirtual = ids.id(virtual.id, as: .document)
        let newCard = ids.id(card.id, as: .flashcard)
        XCTAssertEqual(db.getDocument(id: doc.id)?.filePath, source.path)
        XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
        XCTAssertEqual(db.getFolder(id: ids.id(sub.id, as: .folder))?.parentID, ids.id(folder.id, as: .folder))
        XCTAssertEqual(db.getDocument(id: newDoc)?.folderID, ids.id(sub.id, as: .folder))
        XCTAssertEqual(db.getStudySet(id: newStudy)?.documentIDs, [newDoc, newVirtual])
        XCTAssertEqual(db.getNode(id: copyNode)?.title, capture.id)
        XCTAssertEqual(db.getNode(id: copyNode)?.excerptID, newEx)
        XCTAssertEqual(db.getNode(id: copyNode)?.comments.first?.content, rawID)
        XCTAssertEqual(db.getNode(id: copyChild)?.parentID, copyNode)
        XCTAssertEqual(db.getFrame(id: ids.id(frame.id, as: .frame))?.nodeIDs, [copyNode, copyChild])
        XCTAssertEqual(db.getCrossLink(id: ids.id(link.id, as: .link))?.targetNodeID, copyChild)
        XCTAssertEqual(db.getAnnotation(id: ids.id(mark.id, as: .annotation))?.textContent, node.id)
        XCTAssertEqual(try db.pdfExtendedNote(id: ids.id(paper.id, as: .paper))?.sourceExcerptID, newEx)
        let copiedLocal = try XCTUnwrap(db.getExcerpt(id: ids.id(local.id, as: .excerpt)))
        XCTAssertEqual(copiedLocal.studySetID, "")
        XCTAssertEqual(copiedLocal.text, study.id)
        XCTAssertEqual(
            try db.pdfExtendedNote(id: ids.id(standalonePaper.id, as: .paper))?.sourceExcerptID, copiedLocal.id)
        XCTAssertEqual(db.getFlashcard(id: newCard)?.frontPrompt, node.id)
        XCTAssertEqual(db.getFlashcard(id: newCard)?.sourceNodeID, copyNode)
        XCTAssertEqual(db.listReviewLogs(studySetID: newStudy).map(\.cardID), [newCard])
        XCTAssertEqual(db.listReviewLogs(studySetID: newStudy).map(\.id), [ids.id(log.id, as: .reviewLog)])
        XCTAssertEqual(db.getSetting(forKey: "focused_node_" + newStudy), copyNode)
        XCTAssertEqual(
            db.getSetting(forKey: MarginDocumentTOCResolver.bookmarkNoteKey(documentID: newDoc, pageIndex: 0)),
            capture.id)
        XCTAssertEqual(db.getDocumentPageText(documentID: newDoc, pageIndex: 0)?.rawText, study.id)
        let fts = try db.queryTextRows(
            "SELECT entity_id FROM margin_fts WHERE document_id=? AND entity_kind='documentPage'", [newDoc])
        XCTAssertTrue(fts.contains([newDoc + "#p0"]))
        let copiedOccurrence = try XCTUnwrap(db.getDocument(id: newVirtual)?.virtualPDF?.pages.first)
        XCTAssertEqual(copiedOccurrence.sourceSelection?.excerptIDs, [newEx])
        XCTAssertEqual(copiedOccurrence.documentID, newDoc)
        let copiedMember = try XCTUnwrap(db.getExcerpt(id: ids.id(alias.id, as: .excerpt)))
        XCTAssertEqual(try db.virtualExcerptOrigin(for: copiedMember.id)?.id, newEx)
        let book = try StudyXmindMigration.decodeWorkbook(XCTUnwrap(db.studyMindMap(id: newStudy)).payload)
        let topic = try XCTUnwrap(book.sheets[0].find(try XCTUnwrap(UUID(uuidString: copyNode))))
        XCTAssertEqual(topic.link, "xmind:#" + copyChild)
        XCTAssertEqual(topic.notes, study.id)
        XCTAssertEqual(topic.extras["vendor-string"], .string(capture.id))
        XCTAssertEqual(StudyXmindMigration.excerptIDs(for: topic), [newEx])
        XCTAssertEqual(topic.image, pixels)
        XCTAssertEqual(book.resources, native.workbook.resources)
        XCTAssertEqual(
            book.sheets[0].find(try XCTUnwrap(UUID(uuidString: copyChild)))?.link, "https://example.com/" + study.id)

        let copiedVersion = ids.id(oldVersion.id, as: .version)
        let versions = NotebookVersionStore(database: db)
        XCTAssertEqual(try versions.list(owner: .init(kind: .study, id: newStudy)).map(\.id), [copiedVersion])
        var changed = try XCTUnwrap(db.getNode(id: copyNode))
        changed.title = "Edited copy"
        try db.upsertNode(changed)
        _ = try versions.restore(id: copiedVersion)
        XCTAssertEqual(db.getNode(id: copyNode)?.title, capture.id)
        XCTAssertEqual(db.getNode(id: rawID)?.title, capture.id)
        XCTAssertEqual(
            try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(db.getNode(id: copyNode)?.imagePath))), pixels)
    }

    func testHistoricalOnlyKeysAndExternalProseMapWithoutTouchingBinaryContent() throws {
        let ids = LibraryMergeIdentities(
            namespace: try XCTUnwrap(UUID(uuidString: "C11AC42D-FB73-4CA5-A752-918E95DE8082")))
        let old = "historical-only-study"
        XCTAssertNotEqual(ids.id(old, as: .document), ids.id(old, as: .study))
        XCTAssertEqual(ids.id(old, as: .study), LibraryMergeIdentities(namespace: ids.namespace).id(old, as: .study))
        let node = "gone-older-node"
        func encoded(_ s: String) -> String {
            Data(s.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(
                of: "+", with: "-"
            ).replacingOccurrences(of: "=", with: "")
        }
        let name = "node/" + encoded(node)
        let role = name + "/block/" + encoded(old)
        let row: [String: Any] = [
            "id": node, "studySetID": old, "title": old, "tags": [old],
            "imagePath": "aexus-version-asset:" + name + "/image",
            "comments": [["id": old, "content": old, "imagePath": "aexus-version-asset:" + role]],
        ]
        let mapped = try MarginLibraryMergeGraph.versionRecord(
            name: name, data: JSONSerialization.data(withJSONObject: row), identities: ids)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: mapped.data) as? [String: Any])
        XCTAssertEqual(value["id"] as? String, ids.id(node, as: .node))
        XCTAssertEqual(value["title"] as? String, old)
        let comments = try XCTUnwrap(value["comments"] as? [[String: String]])
        XCTAssertEqual(comments[0]["id"], old)
        XCTAssertEqual(comments[0]["content"], old)
        XCTAssertEqual(comments[0]["imagePath"], "aexus-version-asset:" + mapped.name + "/block/" + encoded(old))
        let resource = "xmind-resource/" + encoded(node)
        let untouched = try MarginLibraryMergeGraph.versionRecord(name: resource, data: Data(old.utf8), identities: ids)
        XCTAssertEqual(untouched.name, resource)
        XCTAssertEqual(untouched.data, Data(old.utf8))
    }
}
