import XCTest
import AppKit
@testable import MarginCore
import MarginUI
import ReviewEngine

final class Round1SharedCoreTests: XCTestCase {
    func testVersionRestoreRevertsDocumentRename() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("round1-version-rename-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try MarginDatabase(path: dir.appendingPathComponent("test.sqlite").path)
        let docFile = dir.appendingPathComponent("note.md")
        try "# Original Title\n\nBody text.".write(to: docFile, atomically: true, encoding: .utf8)

        let doc = MarginDocument(
            id: "doc-rename-1",
            title: "原始文档标题",
            filePath: docFile.path,
            format: .markdown,
            pageCount: 1
        )
        try db.upsertDocument(doc)

        let owner = NotebookVersionOwner(kind: .document, id: doc.id)
        let versionStore = NotebookVersionStore(database: db)
        let saved = try versionStore.save(owner: owner, reason: .manual, label: "v1")

        var renamed = try XCTUnwrap(db.getDocument(id: doc.id))
        renamed.title = "重命名后的新标题"
        try db.upsertDocument(renamed)

        let preview = try versionStore.preview(id: saved.id)
        XCTAssertGreaterThan(preview.records.modified, 0, "Preview should detect document title modification")

        try versionStore.restore(id: saved.id, expectedCurrent: preview.currentDigest)

        let restored = try XCTUnwrap(db.getDocument(id: doc.id))
        XCTAssertEqual(restored.title, "原始文档标题", "Restoring a document version must revert renamed title")
    }

    func testIPCStatusCacheSanitizesLiveInspectionAndMessage() {
        let sock = "/tmp/aexus-test-cache-\(UUID().uuidString).sock"
        let noisy = IPCResponse(
            id: "req-1",
            ok: true,
            message: "Captured full window #99",
            activeTheme: "darkBlack",
            liveInspection: LiveAppInspectionPayload(screenshotPath: "/tmp/foo.png")
        )
        MarginIPCStatusCache.shared.update(noisy, socketPath: sock)
        let snap = MarginIPCStatusCache.shared.snapshot(forRequestID: "ping-1", socketPath: sock)
        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.id, "ping-1")
        XCTAssertEqual(snap?.message, "Aexus MarginReader GUI running")
        XCTAssertNil(snap?.liveInspection, "Cached status must never leak stale liveInspection payloads")
        XCTAssertEqual(snap?.activeTheme, "darkBlack")
    }

    @MainActor
    func testReaderZoomSynchronouslyUpdatesViewportZoom() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("round1-zoom-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try MarginDatabase(path: dir.appendingPathComponent("test.sqlite").path)
        let docFile = dir.appendingPathComponent("sample.md")
        try "# Hello\n\nWorld".write(to: docFile, atomically: true, encoding: .utf8)
        let doc = MarginDocument(id: "doc-zoom-1", title: "Zoom Doc", filePath: docFile.path, format: .markdown, pageCount: 1)
        try db.upsertDocument(doc)

        let store = MarginWorkspaceStore(
            database: db,
            indexingScope: MarginDocumentIndexingScope(executionPolicy: .synchronous),
            preferencePersistencePolicy: .synchronous
        )
        store.openDocument(doc)
        store.recordReaderViewport(
            documentID: doc.id,
            pageIndex: 0,
            anchor: ReaderViewportAnchor(kind: "pdf", x: 10, y: 20, zoom: 1.32)
        )

        let resp = store.handleIPCRequest(IPCRequest(action: .readerControl, readerCommand: "zoom", readerValue: "1.5"))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.readerState?.zoom ?? 0, 1.5, accuracy: 0.001)
        XCTAssertEqual(resp.readerState?.viewport?.zoom ?? 0, 1.5, accuracy: 0.001)
    }

    func testNewSnapshotScenesRegisteredInCatalog() {
        let renderable = Set(
            HeadlessSnapshotCatalog.entries
                .filter { $0.availability == "renderable" }
                .map(\.scene)
        )
        for required in ["library-backup", "library-versions", "library-trash", "study-split-livecode", "mindmap-livecode", "document-reader-virtual-pdf-editor"] {
            XCTAssertTrue(renderable.contains(required), "Missing newly added renderable scene: \(required)")
        }
    }

    func testUnifiedFourGradeReviewRatingStrings() {
        XCTAssertEqual(MarginMN4Strings.Review.rateAgain, "重来")
        XCTAssertEqual(MarginMN4Strings.Review.rateHard, "困难")
        XCTAssertEqual(MarginMN4Strings.Review.rateGood, "良好")
        XCTAssertEqual(MarginMN4Strings.Review.rateEasy, "简单")
        XCTAssertEqual(ReviewRating.again.displayTitle, "重来")
        XCTAssertEqual(ReviewRating.hard.displayTitle, "困难")
        XCTAssertEqual(ReviewRating.good.displayTitle, "良好")
        XCTAssertEqual(ReviewRating.easy.displayTitle, "简单")
    }

    @MainActor
    func testHeadlessHardLockPreventsVisibleOnScreenWindows() {
        MarginHeadlessRuntime.enforceHeadlessHardLock()
        XCTAssertTrue(MarginHeadlessRuntime.isHeadless)
        XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)

        let offscreen = NSRect(x: -24000, y: -24000, width: 1200, height: 800)
        let win = MarginHeadlessOffscreenWindow(
            contentRect: offscreen,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.alphaValue = 0.0
        win.ignoresMouseEvents = true
        win.hasShadow = false
        defer { win.orderOut(nil) }

        XCTAssertFalse(win.canBecomeKey)
        XCTAssertFalse(win.canBecomeMain)
        XCTAssertEqual(win.constrainFrameRect(offscreen, to: NSScreen.main), offscreen)

        // Attempt to activate / order front must remain strictly no-op.
        win.makeKeyAndOrderFront(nil)
        win.orderFront(nil)
        win.orderFrontRegardless()
        XCTAssertFalse(win.isVisible)
        XCTAssertFalse(win.isKeyWindow)

        let child = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 320, height: 240),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.addChildWindow(child, ordered: .above)
        defer { win.removeChildWindow(child); child.orderOut(nil) }
        XCTAssertEqual(child.alphaValue, 0.0, accuracy: 0.001)
        XCTAssertTrue(child.ignoresMouseEvents)
        XCTAssertFalse(child.hasShadow)
    }

    func testFrontBackPreferredModeDoesNotAutoClozePlainSentence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("round1-frontback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try MarginDatabase(path: dir.appendingPathComponent("test.sqlite").path)
        let study = StudySet(id: "ss-fb-1", title: "测试学习集")
        try db.upsertStudySet(study)
        let node = MindMapNode(
            id: "node-fb-1",
            studySetID: study.id,
            title: "第 1.3 节 间隔重复记忆原理与检索练习机制说明",
            bodyText: "第 1.3 节 间隔重复记忆原理与检索练习机制说明",
            colorIndex: 0
        )
        try db.upsertNode(node)

        var options = DeckGenerationOptions(studySetID: study.id, deckName: "测试卡组")
        options.preferredModeForPlainCards = .frontBack
        let report = try FlashcardDeckGenerator.generateDeck(
            options: options,
            in: db
        )
        XCTAssertEqual(report.createdCount, 1)
        let cards = db.listFlashcards(studySetID: study.id)
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards[0].questionMode, .frontBack)
        XCTAssertEqual(cards[0].clozeMarkup, "")
        XCTAssertFalse(cards[0].frontPrompt.contains("{{c1::"))
    }
}
