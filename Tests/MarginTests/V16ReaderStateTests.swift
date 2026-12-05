import AppKit
import Foundation
import XCTest
@testable import MarginCore

@MainActor
final class V16ReaderStateTests: XCTestCase {
    private func withStore(_ body: (MarginWorkspaceStore, MarginDatabase, MarginDocument) async throws -> Void) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v16-state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        let document = MarginDocument(title: "Reader state", filePath: directory.appendingPathComponent("document.pdf").path, pageCount: 12)
        try database.upsertDocument(document)
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        store.openDocument(document)
        do { try await body(store, database, document) }
        catch {
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
            throw error
        }
        try await store.flushPendingPreferences()
        try await store.flushPendingReaderProgress()
        await store.documentIndexingScope.closeAndJoin(cancelPending: true)
    }

    func testTextGeometrySurvivesPersistenceUndoAndLegacyPayloadDecoding() async throws {
        try await withStore { store, database, document in
            let point = ReaderTextAnchorPoint(utf16Offset: 37, dxInLineHeights: 1.25, dyInLineHeights: -0.4)
            let anchor = ReaderTextGeometryAnchor(sectionIndex: 0, utf16Length: 500,
                sourceTextDigest: String(repeating: "a", count: 64),
                points: [point], rectCorners: [[point, point, point, point]])
            let (excerpt, _) = store.createExcerpt(documentID: document.id, pageIndex: 0,
                text: "Anchored excerpt", textGeometryAnchor: anchor)
            let ink = PageAnnotation(studySetID: "", documentID: document.id, pageIndex: 0,
                kind: .inkPen, points: [CodablePoint(x: 0.2, y: 0.4)], textGeometryAnchor: anchor)
            try database.upsertAnnotation(ink)
            store.reloadActiveDocumentContents()
            XCTAssertEqual(database.getExcerpt(id: excerpt.id)?.textGeometryAnchor, anchor)
            XCTAssertEqual(database.getAnnotation(id: ink.id)?.textGeometryAnchor, anchor)

            func legacyDecode<T: Codable>(_ value: T) throws -> T {
                var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
                payload.removeValue(forKey: "textGeometryAnchor")
                return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: payload))
            }
            XCTAssertNil(try legacyDecode(excerpt).textGeometryAnchor)
            XCTAssertNil(try legacyDecode(ink).textGeometryAnchor)

            MarginUndoManager.shared.recordSnapshot(in: store, actionName: "Anchor regression")
            var changed = ink
            changed.textGeometryAnchor = nil
            try database.upsertAnnotation(changed)
            store.reloadActiveDocumentContents()
            XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
            XCTAssertEqual(database.getAnnotation(id: ink.id)?.textGeometryAnchor, anchor)
            XCTAssertTrue(MarginUndoManager.shared.redo(in: store))
            XCTAssertNil(database.getAnnotation(id: ink.id)?.textGeometryAnchor)

            _ = store.createStudySet(title: "Anchored study", documentIDs: [document.id])
            let (studyExcerpt, _) = store.createExcerpt(documentID: document.id, pageIndex: 0,
                text: "Study anchor", autoAddNode: false, textGeometryAnchor: anchor)
            XCTAssertFalse(studyExcerpt.studySetID.isEmpty)
            XCTAssertEqual(database.getExcerpt(id: studyExcerpt.id)?.textGeometryAnchor, anchor)
        }
    }

    func testEPUBTypographyPersistsAndReopensWithTypedValues() async throws {
        try await withStore { store, database, _ in
            store.readerEPUBFontFamily = "serif"
            store.readerEPUBFontSize = 21
            store.readerEPUBLineSpacing = 1.8
            store.readerEPUBParagraphSpacing = 0.9
            store.readerEPUBMargin = 64
            store.readerEPUBJustified = false
            try await store.flushPendingPreferences()
            let reopened = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
            XCTAssertEqual(reopened.readerEPUBFontFamily, "serif")
            XCTAssertEqual(reopened.readerEPUBFontSize, 21)
            XCTAssertEqual(reopened.readerEPUBLineSpacing, 1.8)
            XCTAssertEqual(reopened.readerEPUBParagraphSpacing, 0.9)
            XCTAssertEqual(reopened.readerEPUBMargin, 64)
            XCTAssertFalse(reopened.readerEPUBJustified)
            XCTAssertEqual(reopened.readerControlState.epub.fontSize, 21)
            await reopened.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
    }

    func testInvalidTypographyBatchLeavesExistingSettingsUntouched() async throws {
        try await withStore { _, database, _ in
            _ = try MarginPreferenceCatalog.set("reader.epub-font-size", value: "18", in: database)
            XCTAssertThrowsError(try MarginPreferenceCatalog.set([
                "reader.epub-font-size": "22", "reader.epub-line-spacing": "nan"
            ], in: database))
            XCTAssertEqual(try MarginPreferenceCatalog.get("reader.epub-font-size", in: database).value, .number(18))
            for (key, value) in [
                ("reader.epub-font", "missing-family"), ("reader.epub-font-size", "41"),
                ("reader.epub-line-spacing", "0.8"), ("reader.epub-paragraph-spacing", "-1"),
                ("reader.epub-margin", "101"), ("reader.epub-justified", "perhaps")
            ] {
                XCTAssertThrowsError(try MarginPreferenceCatalog.set(key, value: value, in: database))
            }
        }
    }

    func testSamePageHistoryPreservesDistinctViewportAndZoom() async throws {
        try await withStore { store, _, document in
            let a = ReaderViewportAnchor(kind: "pdf", x: 20, y: 700, zoom: 1.0)
            let b = ReaderViewportAnchor(kind: "pdf", x: 45, y: 410, zoom: 1.5)
            let c = ReaderViewportAnchor(kind: "pdf", x: 85, y: 170, zoom: 2.0)
            store.recordReaderViewport(documentID: document.id, pageIndex: 0, anchor: a)
            store.recordReadingJump(fromDocID: document.id, fromPage: 0)
            store.recordReaderViewport(documentID: document.id, pageIndex: 0, anchor: b)
            store.recordReadingJump(fromDocID: document.id, fromPage: 0)
            store.recordReaderViewport(documentID: document.id, pageIndex: 0, anchor: c)
            XCTAssertEqual(store.readingBackStack.count, 2)
            XCTAssertTrue(store.navigateReadingBack())
            XCTAssertEqual(store.latestPulseJump?.viewportAnchor, b)
            XCTAssertEqual(store.readerZoomScale, 1.5)
            XCTAssertTrue(store.navigateReadingBack())
            XCTAssertEqual(store.latestPulseJump?.viewportAnchor, a)
            XCTAssertTrue(store.navigateReadingForward())
            XCTAssertEqual(store.latestPulseJump?.viewportAnchor, b)
            XCTAssertTrue(store.navigateReadingForward())
            XCTAssertEqual(store.latestPulseJump?.viewportAnchor, c)
            XCTAssertEqual(store.activePageIndex, 0)
        }
    }

    func testEPUBHistoryCarriesSectionFractionWithoutChangingStableSectionIndex() async throws {
        try await withStore { store, database, document in
            var epub = document
            epub.format = .epub
            epub.pageCount = 6
            try database.upsertDocument(epub)
            store.openDocument(epub)
            store.recordReaderViewport(documentID: epub.id, pageIndex: 0,
                anchor: ReaderViewportAnchor(kind: "epub", y: 0.62, zoom: 1.25))
            store.recordReadingJump(fromDocID: epub.id, fromPage: 0)
            store.updateDocumentProgress(documentID: epub.id, pageIndex: 3)
            XCTAssertTrue(store.navigateReadingBack())
            XCTAssertEqual(store.latestPulseJump?.viewportAnchor?.y, 0.62)
            XCTAssertEqual(store.latestPulseJump?.pageIndex, 0)
            XCTAssertEqual(store.readerControlState.positionUnit, "section")
            XCTAssertEqual(store.activeDocument?.pageCount, 6)
        }
    }

    func testEPUBIPCSteppingUsesMeasuredViewportAndRequiresMountedRenderer() async throws {
        try await withStore { store, database, document in
            var epub = document
            epub.format = .epub
            try database.upsertDocument(epub)
            store.openDocument(epub)
            let next = IPCRequest(action: .readerControl, readerCommand: "page", readerValue: "next")
            XCTAssertFalse(store.handleIPCRequest(next).ok)
            XCTAssertEqual(store.activePageIndex, 0, "Missing layout must not silently skip a chapter.")
            var commands: [ReaderViewportNavigationCommand] = []
            store.readerViewportNavigationHandler = { command in commands.append(command); return true }
            XCTAssertTrue(store.handleIPCRequest(next).ok)
            XCTAssertEqual(commands, [.step(1)])
            let seek = IPCRequest(action: .readerControl, readerCommand: "seek", readerValue: "0.63")
            XCTAssertTrue(store.handleIPCRequest(seek).ok)
            XCTAssertEqual(commands, [.step(1), .seek(0.63)])
            let invalid = IPCRequest(action: .readerControl, readerCommand: "seek", readerValue: "1.1")
            XCTAssertFalse(store.handleIPCRequest(invalid).ok)
            XCTAssertEqual(commands.count, 2)
            store.readerViewportNavigationHandler = nil
        }
    }

    func testNativeCountGrowthAndShrinkMergeFreshMetadataAndPendingProgress() async throws {
        try await withStore { store, database, document in
            store.recordReaderProgress(documentID: document.id, pageIndex: 10)
            var fresh = try XCTUnwrap(database.getDocument(id: document.id))
            fresh.title = "Concurrent rename"
            fresh.tags = ["keep-me"]
            try database.upsertDocument(fresh)
            XCTAssertTrue(store.reconcileReaderPageCount(documentID: document.id, pageCount: 24, expectedFilePath: document.filePath))
            XCTAssertEqual(store.activeDocument?.pageCount, 24)
            XCTAssertEqual(store.activePageIndex, 10)
            XCTAssertEqual(store.activeDocument?.title, "Concurrent rename")
            XCTAssertEqual(store.activeDocument?.tags, ["keep-me"])
            store.recordReaderProgress(documentID: document.id, pageIndex: 21)
            XCTAssertTrue(store.reconcileReaderPageCount(documentID: document.id, pageCount: 5, expectedFilePath: document.filePath))
            XCTAssertEqual(store.activePageIndex, 4)
            XCTAssertEqual(store.documents.first(where: { $0.id == document.id })?.pageCount, 5)
            XCTAssertEqual(store.openReaderDocuments.first(where: { $0.id == document.id })?.currentPage, 4)
            try await store.flushPendingReaderProgress()
            let persisted = try XCTUnwrap(database.getDocument(id: document.id))
            XCTAssertEqual(persisted.pageCount, 5)
            XCTAssertEqual(persisted.currentPage, 4)
            XCTAssertEqual(persisted.title, "Concurrent rename")
            XCTAssertEqual(persisted.tags, ["keep-me"])
            XCTAssertFalse(store.reconcileReaderPageCount(documentID: document.id, pageCount: 30, expectedFilePath: "/different.pdf"))
            XCTAssertEqual(store.activeDocument?.pageCount, 5)
        }
    }

    func testIPCExcerptJumpResolvesOneDocumentPageAndGeometry() async throws {
        try await withStore { store, database, document in
            let rect = CodableRect(x: 30, y: 40, width: 100, height: 50)
            let excerpt = Excerpt(studySetID: "", documentID: document.id, pageIndex: 7,
                                  text: "Source on page eight", rects: [rect])
            try database.upsertExcerpt(excerpt)
            let inferred = store.handleIPCRequest(IPCRequest(action: .jumpPDF, excerptID: excerpt.id))
            XCTAssertTrue(inferred.ok, inferred.message)
            XCTAssertEqual(store.activePageIndex, 7)
            XCTAssertEqual(store.latestPulseJump?.highlightRect, rect)
            let explicit = store.handleIPCRequest(IPCRequest(
                action: .jumpPDF, documentID: document.id, excerptID: excerpt.id, pageIndex: 2
            ))
            XCTAssertTrue(explicit.ok, explicit.message)
            XCTAssertEqual(store.activePageIndex, 2)
            XCTAssertNil(store.latestPulseJump?.highlightRect,
                         "Geometry from another page must not be attached to an explicit page.")
            XCTAssertTrue(store.canNavigateReadingBack)
        }
    }

    func testTabReorderPreservesActiveDocumentAndViewHistory() async throws {
        try await withStore { store, database, first in
            let second = MarginDocument(title: "Second", filePath: first.filePath + ".second", pageCount: 4)
            let third = MarginDocument(title: "Third", filePath: first.filePath + ".third", pageCount: 4)
            try database.upsertDocument(second)
            try database.upsertDocument(third)
            store.openDocument(second)
            store.openDocument(third)
            store.updateDocumentProgress(documentID: third.id, pageIndex: 2)
            store.recordReadingJump(fromDocID: third.id, fromPage: 2)
            let history = store.readingBackStack
            store.moveReaderDocument(first.id, after: third.id)
            XCTAssertEqual(store.openReaderDocuments.map(\.id), [second.id, third.id, first.id])
            store.moveReaderDocument(first.id, before: second.id)
            XCTAssertEqual(store.openReaderDocuments.map(\.id), [first.id, second.id, third.id])
            XCTAssertEqual(store.activeDocument?.id, third.id)
            XCTAssertEqual(store.activePageIndex, 2)
            XCTAssertEqual(store.readingBackStack, history)
        }
    }
}
