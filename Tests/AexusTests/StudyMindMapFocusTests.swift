import AppKit
import SwiftUI
import XCTest
import AexusCore
import MindMapCore
import MindMapCanvas
@testable import AexusUI

final class StudyMindMapFocusTests: XCTestCase {
    @MainActor
    func testIPCRevealsNativeTopicOnFirstMountAndRepeatedFocusAcrossSheets() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = try AexusDatabase(path: directory.appendingPathComponent("study.sqlite").path)
        let sourceDocument = AexusDocument(title: "Source", filePath: directory.appendingPathComponent("source.pdf").path, pageCount: 5)
        let study = StudySet(title: "Native study", documentIDs: [sourceDocument.id], viewMode: .docOnly)
        let otherStudy = StudySet(title: "Separate")
        try db.upsertDocument(sourceDocument)
        try db.upsertStudySet(study)
        try db.upsertStudySet(otherStudy)
        let source = Excerpt(studySetID: study.id, documentID: sourceDocument.id, pageIndex: 3, text: "Attached source")
        let foreign = Excerpt(studySetID: otherStudy.id, documentID: sourceDocument.id, pageIndex: 1, text: "Foreign source")
        try db.upsertExcerpt(source)
        try db.upsertExcerpt(foreign)
        var linked = Topic(title: "Linked")
        StudyMindMapMigration.link(&linked, to: [foreign.id, source.id])
        let first = MindMapCore.Sheet(title: "One", root: Topic(title: "First", children: [linked]))
        let free = Topic(title: "Independent")
        let sibling = Topic(title: "Other branch")
        var parent = Topic(title: "Closed branch", children: [free])
        parent.collapsed = true
        var second = MindMapCore.Sheet(title: "Two", root: Topic(title: "Second", children: [parent, sibling]))
        second.floating = [Topic(title: "Floating")]
        let book = Workbook(sheets: [first, second])
        _ = try db.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(book), expectedRevision: nil)
        XCTAssertNil(db.getNode(id: free.id.uuidString))
        let store = AexusWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        func focus(_ id: UUID, studyID: String?) -> IPCResponse {
            store.handleIPCRequest(.init(action: .focusNode, studySetID: studyID, nodeID: id.uuidString))
        }
        func visibleCount() -> Int? { store.handleIPCRequest(.init(action: .status)).visibleNodeCount }
        XCTAssertTrue(focus(free.id, studyID: study.id).ok)
        XCTAssertEqual(store.activeRoute, .studySet(studySetID: study.id))
        XCTAssertEqual(store.activeStudySet?.viewMode, .splitDocAndMindMap)
        XCTAssertEqual(store.pendingStudyMindMapFocus?.topicID, free.id)
        XCTAssertNil(store.latestPulseJump)

        let window = NSWindow(contentRect: .init(x: -24_000, y: -24_000, width: 1080, height: 740),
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
            XCTFail("The mounted canvas did not select the requested topic")
        }
        try await waitFor { canvas(in: host)?.store?.selectedID == free.id && store.pendingStudyMindMapFocus == nil && visibleCount() == 5 }
        let editor = try XCTUnwrap(canvas(in: host)?.store)
        XCTAssertEqual(editor.sheet.id, second.id)
        XCTAssertEqual(editor.sheet.find(parent.id)?.collapsed, false)
        editor.modifyTopic(parent.id) { $0.collapsed = true }
        try await waitFor { visibleCount() == 4 }
        editor.showTopics([sibling.id])
        try await waitFor { visibleCount() == 2 }
        editor.focusID = sibling.id
        try await waitFor { visibleCount() == 1 }
        editor.select(sibling.id)
        XCTAssertTrue(focus(free.id, studyID: study.id).ok)
        try await waitFor { editor.selectedID == free.id && store.pendingStudyMindMapFocus == nil && visibleCount() == 5 }
        XCTAssertNil(editor.visibleTopicIDs)
        XCTAssertNil(editor.focusID)
        XCTAssertNil(store.latestPulseJump)
        XCTAssertFalse(focus(free.id, studyID: otherStudy.id).ok)
        XCTAssertEqual(store.activeStudySet?.id, study.id)

        XCTAssertTrue(focus(linked.id, studyID: nil).ok)
        try await waitFor {
            editor.selection == [linked.id] && editor.sheet.id == first.id
                && store.studyMindMapExportSelection?.selectedIDs == [linked.id.uuidString] && visibleCount() == 2
        }
        XCTAssertEqual(store.latestPulseJump?.excerptID, source.id)
        XCTAssertEqual(store.latestPulseJump?.nodeID, linked.id.uuidString)
        XCTAssertEqual(store.latestPulseJump?.pageIndex, 3)
        XCTAssertEqual(store.studyMindMapExportSelection?.selectedIDs, [linked.id.uuidString])
        XCTAssertTrue(db.listNodes(studySetID: study.id).isEmpty)
        store.openDocument(sourceDocument)
        XCTAssertEqual(visibleCount(), 0)
        XCTAssertFalse(window.isVisible)
    }
}
