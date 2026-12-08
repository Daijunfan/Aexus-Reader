import XCTest
import AppKit
import SwiftUI
import AexusCore
import ReviewEngine
import MindMapCore
import MindMapCodec
import MindMapCanvas
@testable import AexusUI

final class StudyMindMapIntegrationTests: XCTestCase {
    @MainActor
    func testMountedCanvasReceivesExternalCommitWithoutOpeningAWindow() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("study.sqlite").path
        let db = try AexusDatabase(path: path)
        let writer = try AexusDatabase(path: path)
        let study = StudySet(title: "Offscreen study", viewMode: .mindMapOnly)
        try db.upsertStudySet(study)
        let store = AexusWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openStudySet(study)
        let window = NSWindow(contentRect: .init(x: -24_000, y: -24_000, width: 1100, height: 720),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: StudyMindMapWorkspace(store: store, study: study))
        window.contentView = host
        defer { window.contentView = nil; window.close() }

        func canvas(in view: NSView) -> MapCanvas? {
            (view as? MapCanvas) ?? view.subviews.lazy.compactMap { canvas(in: $0) }.first
        }
        func waitFor(_ condition: () -> Bool) async throws {
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                if condition() { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTFail("The mounted study canvas did not consume the requested change.")
        }
        try await waitFor { canvas(in: host)?.store != nil }
        let editor = try XCTUnwrap(canvas(in: host)?.store)
        let snapshot = try StudyMindMapMigration.openWorkbook(studyID: study.id, database: writer)
        var changed = snapshot.workbook
        let topic = Topic(title: "External native topic")
        changed.sheets[0].root.children.append(topic)
        try StudyMindMapMigration.saveCommandWorkbook(changed, studyID: study.id, expectedRevision: snapshot.revision, database: writer)
        try await waitFor { editor.sheet.find(topic.id) != nil }
        editor.select(topic.id)
        try await waitFor { store.studyMindMapExportSelection?.selectedIDs == [topic.id.uuidString] }
        XCTAssertEqual(try db.studyMindMapRevision(id: study.id), snapshot.revision + 1)
        XCTAssertFalse(window.isVisible)
    }

    func testOpenRepairsMissingCaptureHistoryWithoutDuplicatingLinkedTopics() throws {
        let db = try AexusDatabase(path: ":memory:")
        let study = StudySet(title: "Imported")
        try db.upsertStudySet(study)
        var first = Excerpt(studySetID: study.id, documentID: "book", pageIndex: 0, text: "First")
        var second = Excerpt(studySetID: study.id, documentID: "book", pageIndex: 1, text: "Second")
        var branch = Topic(title: "Merged sources")
        first.linkedNodeID = branch.id.uuidString
        second.linkedNodeID = branch.id.uuidString
        try db.upsertExcerpt(first)
        try db.upsertExcerpt(second)
        StudyMindMapMigration.link(&branch, to: [first.id, second.id])
        var sheet = MindMapCore.Sheet(title: "Other worksheet", root: Topic(title: "Paper", children: [branch]))
        sheet.root.collapsed = true
        let book = Workbook(sheets: [MindMapCore.Sheet(title: "Main"), sheet])
        _ = try db.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(book), expectedRevision: nil)
        let opened = try StudyMindMapMigration.openWorkbook(studyID: study.id, database: db)
        XCTAssertEqual(opened.workbook.sheets, book.sheets)
        XCTAssertEqual(StudyMindMapMigration.captureIDs(in: opened.workbook), [first.id, second.id])
        XCTAssertEqual(try StudyMindMapMigration.openWorkbook(studyID: study.id, database: db).revision, opened.revision)
    }

    @MainActor
    func testScopedExportsUseTheEditedXmindGraphWithoutLegacyNodes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try AexusDatabase(path: dir.appendingPathComponent("library.sqlite").path)
        let study = StudySet(title: "Research")
        try db.upsertStudySet(study)
        let linked = Topic(title: "NATIVE-LEAF")
        let branch = Topic(title: "NATIVE-BRANCH", children: [linked])
        let other = Topic(title: "NATIVE-DETACHED")
        var sheet = MindMapCore.Sheet(title: "One", root: Topic(title: "CENTRAL", children: [branch]))
        sheet.floating = [other]
        sheet.relationships = [Relationship(source: linked.id, target: other.id, title: "SELECTED-LINK")]
        let book = Workbook(sheets: [sheet])
        _ = try db.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(book), expectedRevision: nil)

        for format: ExportFormatKind in [.markdown, .opml] {
            let url = dir.appendingPathComponent("scope." + ExportCoordinator.defaultExtension(for: format))
            _ = try ExportCoordinator.exportWithReport(format: format, studySetID: study.id, destinationURL: url, database: db,
                                                        options: .init(rootNodeID: branch.id.uuidString))
            let content = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(content.contains(branch.title))
            XCTAssertTrue(content.contains(linked.title))
            XCTAssertFalse(content.contains(other.title))
            XCTAssertThrowsError(try ExportCoordinator.exportWithReport(format: format, studySetID: study.id, destinationURL: url,
                                                                         database: db, options: .init(rootNodeID: "absent")))
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), content)
        }

        let branchURL = dir.appendingPathComponent("branch.svg")
        let report = try ExportCoordinator.exportWithReport(format: .svg, studySetID: study.id, destinationURL: branchURL, database: db,
                                                              options: .init(rootNodeID: branch.id.uuidString))
        XCTAssertEqual(report.itemCount, 2)
        let branchSVG = try String(contentsOf: branchURL, encoding: .utf8)
        XCTAssertTrue(branchSVG.contains(linked.title))
        XCTAssertFalse(branchSVG.contains(other.title))
        let selected = try StudyMindMapMigration.workbookForImage(book, rootID: nil,
                                                                selectedIDs: [linked.id.uuidString, other.title])
        XCTAssertEqual(selected.sheets[0].allTopics.map(\.id), [linked.id, other.id])
        XCTAssertEqual(selected.sheets[0].relationships, sheet.relationships)
        XCTAssertTrue(selected.sheets[0].root.children.isEmpty)
        let bytes = try Data(contentsOf: branchURL)
        XCTAssertThrowsError(try ExportCoordinator.exportWithReport(format: .svg, studySetID: study.id, destinationURL: branchURL,
                                                                    database: db, options: .init(selectedNodeIDs: ["missing-topic"])))
        XCTAssertEqual(try Data(contentsOf: branchURL), bytes)
    }

    @MainActor
    func testExternalWorkbookRevisionRefreshAndInlineEditConflict() async throws {
        let db = try AexusDatabase(path: ":memory:")
        let study = StudySet(title: "Shared study")
        try db.upsertStudySet(study)
        let session = StudyMindMapSession(study: study, database: db, persistencePolicy: .synchronous)
        session.open()
        let editor = try XCTUnwrap(session.editor)
        let id = editor.addChild(title: "Local", edit: false)
        editor.select(id)
        let first = try StudyMindMapMigration.openWorkbook(studyID: study.id, database: db)
        let beforeFit = editor.fitRequest
        var remote = first.workbook
        let added = Topic(title: "Created through CLI")
        remote.sheets[0].root.children.append(added)
        try StudyMindMapMigration.saveCommandWorkbook(remote, studyID: study.id, expectedRevision: first.revision, database: db)
        session.refreshExternalChanges()
        XCTAssertEqual(editor.sheet.find(added.id)?.title, added.title)
        XCTAssertEqual(editor.selectedID, id)
        XCTAssertEqual(editor.fitRequest, beforeFit)
        XCTAssertNil(session.errorMessage)
        XCTAssertEqual(try db.studyMindMapRevision(id: study.id), first.revision + 1)

        editor.editingID = id
        remote.sheets[0].update(id) { $0.title = "Remote title" }
        try StudyMindMapMigration.saveCommandWorkbook(remote, studyID: study.id, expectedRevision: first.revision + 1, database: db)
        session.refreshExternalChanges()
        XCTAssertEqual(editor.sheet.find(id)?.title, "Local")
        editor.modifyTopic(id) { $0.title = "My pending edit" }
        editor.editingID = nil
        session.refreshExternalChanges()
        XCTAssertNotNil(session.errorMessage)
        XCTAssertEqual(editor.sheet.find(id)?.title, "My pending edit")
        let final = try StudyMindMapMigration.openWorkbook(studyID: study.id, database: db)
        XCTAssertEqual(final.revision, first.revision + 2)
        XCTAssertEqual(final.workbook.sheets[0].find(id)?.title, "Remote title")
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("xmind")
        defer { try? FileManager.default.removeItem(at: backup) }
        try await session.saveDraftAndReload(to: backup)
        XCTAssertNil(session.errorMessage)
        XCTAssertEqual(try MindMapArchive.load(backup).sheets[0].find(id)?.title, "My pending edit")
        XCTAssertEqual(editor.sheet.find(id)?.title, "Remote title")
        XCTAssertEqual(try db.studyMindMapRevision(id: study.id), final.revision)
    }

    @MainActor
    func testMigratedMapFiltersWithoutChangingWorkbookAndRoundTrips() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AexusDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let doc = AexusDocument(title: "Source", filePath: "/tmp/aexus-test.pdf", format: .pdf, pageCount: 1)
        let study = StudySet(title: "Research", documentIDs: [doc.id])
        try database.upsertDocument(doc)
        try database.upsertStudySet(study)
        var source = Excerpt(studySetID: study.id, documentID: doc.id, pageIndex: 0, text: "Searchable passage")
        let root = MindMapNode(id: "non-UUID-root", studySetID: study.id, title: study.title, isCollapsed: true)
        let sourced = MindMapNode(studySetID: study.id, parentID: root.id, title: "Excerpt topic", excerptID: source.id)
        let free = MindMapNode(studySetID: study.id, parentID: root.id, hasChildMindMap: true, title: "Free topic")
        let child = MindMapNode(studySetID: study.id, parentID: free.id, childMindMapOwnerID: free.id, title: "Nested sheet")
        source.linkedNodeID = sourced.id
        try database.upsertExcerpt(source)
        for node in [root, sourced, free, child] { try database.upsertNode(node) }
        try database.upsertCrossLink(CrossLink(studySetID: study.id, sourceNodeID: sourced.id, targetNodeID: free.id))

        let session = StudyMindMapSession(study: study, database: database, persistencePolicy: .synchronous)
        session.open()
        let editor = try XCTUnwrap(session.editor)
        XCTAssertEqual(editor.workbook.sheets.count, 2)
        XCTAssertEqual(editor.sheet.root.id, StudyMindMapMigration.topicID(root.id))
        XCTAssertEqual(editor.sheet.relationships.count, 1)
        let match = try XCTUnwrap(session.matchingTopic(for: source.id))
        editor.showTopics([match.topicID])
        XCTAssertEqual(editor.displayedSheet.root.children.map(\.title), ["Excerpt topic"])
        XCTAssertFalse(editor.displayedSheet.root.collapsed)
        XCTAssertEqual(editor.displayedSheet.relationships.count, 0)
        XCTAssertEqual(editor.sheet.root.children.count, 2)
        XCTAssertTrue(editor.sheet.root.collapsed)
        editor.showTopics(nil)

        editor.modifyTopic(match.topicID) { $0.title = "Edited topic" }
        let saved = try XCTUnwrap(database.studyMindMap(id: study.id))
        XCTAssertEqual(try StudyMindMapMigration.decodeWorkbook(saved.payload).sheets[0].find(match.topicID)?.title,
                       "Edited topic")
        XCTAssertNil(try database.saveStudyMindMap(id: study.id, payload: saved.payload,
                                                   expectedRevision: saved.revision - 1))

        let clone = try AexusStudySetMergeService.merge(sourceStudySetIDs: [study.id], in: database).studySet
        let copiedExcerpt = try XCTUnwrap(database.listExcerpts(studySetID: clone.id).first)
        let clonedSession = StudyMindMapSession(study: clone, database: database, persistencePolicy: .synchronous)
        clonedSession.open()
        let copied = try XCTUnwrap(clonedSession.matchingTopic(for: copiedExcerpt.id))
        XCTAssertNotEqual(copied.topicID, match.topicID)
        XCTAssertNil(clonedSession.matchingTopic(for: source.id))
        XCTAssertEqual(clonedSession.editor?.sheet.find(copied.topicID)?.title, "Edited topic")
        XCTAssertEqual(copiedExcerpt.linkedNodeID.flatMap { linkedID in
            clonedSession.editor.flatMap { StudyMindMapMigration.legacyTopicID(linkedID, in: $0.sheet) }
        }, copied.topicID)

        let package = directory.appendingPathComponent("study.marginpkg")
        try AexusPackageArchive.exportPackage(studySetID: study.id, database: database, to: package)
        let fresh = try AexusDatabase(path: directory.appendingPathComponent("restored.sqlite").path)
        let restored = try AexusPackageArchive.importPackage(from: package, database: fresh)
        XCTAssertEqual(try fresh.studyMindMap(id: restored.id)?.payload, saved.payload)
        try fresh.deleteStudySetPermanently(id: restored.id)
        XCTAssertNil(try fresh.studyMindMap(id: restored.id))
    }

    @MainActor
    func testCaptureRemovedInXmindIsNotRecreatedWhenStudyReopens() async throws {
        let database = try AexusDatabase(path: ":memory:")
        let study = StudySet(title: "Study")
        try database.upsertStudySet(study)
        let session = StudyMindMapSession(study: study, database: database, persistencePolicy: .synchronous)
        session.open()
        let editor = try XCTUnwrap(session.editor)
        let source = Excerpt(studySetID: study.id, documentID: "doc", pageIndex: 0,
                             text: "New capture", linkedNodeID: "capture-node")
        try database.upsertExcerpt(source)
        session.receiveCaptures([source], asChildren: true)
        let match = try XCTUnwrap(session.matchingTopic(for: source.id))
        editor.modifySheet { _ = $0.remove(match.topicID) }
        let reopened = StudyMindMapSession(study: study, database: database, persistencePolicy: .synchronous)
        reopened.open()
        XCTAssertNil(reopened.matchingTopic(for: source.id))
    }
}
