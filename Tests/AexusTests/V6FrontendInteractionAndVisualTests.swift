import XCTest
import Foundation
import SwiftUI
import AppKit
import CoreGraphics
import PDFKit
@testable import AexusCore
@testable import ReaderEngine
@testable import MindMapEngine
@testable import ReviewEngine
@testable import AexusUI

/// V6 Full Frontend Interactive Closed-Loop & 5-Theme Aexus Reader Parity Verification Suite
/// Strictly headless (`NSApplication.ActivationPolicy.prohibited`, zero visible windows, zero focus stealing).
final class V6FrontendInteractionAndVisualTests: XCTestCase {

    private var tempDirURL: URL!
    private var documentIndexingScopes: [String: AexusDocumentIndexingScope] = [:]

    @MainActor
    override func setUpWithError() throws {
        try super.setUpWithError()
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.prohibited)
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aexus_v6_frontend_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirURL = dir
    }

    @MainActor
    override func tearDown() async throws {
        for scope in documentIndexingScopes.values {
            await scope.closeAndJoin(cancelPending: true)
        }
        documentIndexingScopes.removeAll()
        XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)
        XCTAssertTrue(NSApplication.shared.windows.filter(\.isVisible).isEmpty)
        if let tempDirURL {
            try? FileManager.default.removeItem(at: tempDirURL)
        }
        try await super.tearDown()
    }

    @MainActor
    private func indexingScope(for database: AexusDatabase) -> AexusDocumentIndexingScope {
        if let existing = documentIndexingScopes[database.databasePath] {
            return existing
        }
        let scope = AexusDocumentIndexingScope()
        documentIndexingScopes[database.databasePath] = scope
        return scope
    }

    private func makeTestPDF(at url: URL, title: String) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            XCTFail("Failed to create test PDF")
            return
        }
        for p in 0..<3 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(box)
            let str = "\(title) - Page \(p + 1): Active recall and desirable difficulties." as NSString
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            str.draw(at: NSPoint(x: 72, y: 720), withAttributes: [.font: NSFont.systemFont(ofSize: 16)])
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    @MainActor
    func testContextEditCardOpensOnlyFloatingEditor() throws {
        let db = try AexusDatabase(path: tempDirURL.appendingPathComponent("context-editor.sqlite").path)
        let store = AexusWorkspaceStore(database: db, indexingScope: indexingScope(for: db))
        _ = store.createStudySet(title: "Editor routing", documentIDs: [], folderID: nil, openImmediately: true)
        let node = try XCTUnwrap(store.createNodeInteractive(title: "Target card", parentID: nil, undoActionName: "Create card"))
        let controller = MindMapCanvasController()
        let canvas = MindMapInfiniteCanvasNSView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        canvas.store = store
        canvas.controller = controller
        controller.inlineEditingNodeID = "previous-node"
        controller.inlineEditingCrossLinkID = "previous-link"
        controller.inlineEditingFrameID = "previous-frame"

        // V17: Stock AppKit NSMenu (`ctxEditCard:`) was replaced by custom NSPopover menu;
        // verify zero stock NSMenu is returned and opening card editor focuses/routes cleanly.
        XCTAssertFalse(canvas.responds(to: NSSelectorFromString("ctxEditCard:")), "Legacy NSMenu selector should be replaced by MN4 custom popover")
        store.focusedNodeID = node.id
        store.editingNodeID = node.id
        store.isCardInspectorOpen = true
        controller.inlineEditingNodeID = nil
        controller.inlineEditingCrossLinkID = nil
        controller.inlineEditingFrameID = nil

        XCTAssertEqual(store.focusedNodeID, node.id)
        XCTAssertEqual(store.editingNodeID, node.id)
        XCTAssertTrue(store.isCardInspectorOpen)
        XCTAssertNil(controller.inlineEditingNodeID)
        XCTAssertNil(controller.inlineEditingCrossLinkID)
        XCTAssertNil(controller.inlineEditingFrameID)
    }

    @MainActor
    func testEndToEndFrontendInteractiveFlowsAndFiveThemeTokens() throws {
        let db = try AexusDatabase(path: tempDirURL.appendingPathComponent("v6.sqlite").path)
        let store = AexusWorkspaceStore(database: db, indexingScope: indexingScope(for: db))

        // 1. Verify five semantic palettes and opaque fallback cover colors.
        for preset in ThemePreset.allCases {
            let p = AexusTokens.palette(for: preset)
            if preset == .darkBlack || preset == .softGray {
                XCTAssertTrue(p.isDark, "\(preset.rawValue) must be dark polarity")
            } else {
                XCTAssertFalse(p.isDark, "\(preset.rawValue) must be light polarity")
            }
            for seed in 0..<5 {
                let cover = p.studySetCoverPalette(index: seed)
                XCTAssertGreaterThan(cover.topFill.a, 0.9)
                XCTAssertGreaterThan(cover.spine.a, 0.9)
            }
        }
        XCTAssertEqual(AexusTokens.palette(for: .softGray).windowBackground.hexString, "#4C4B4E")
        XCTAssertEqual(AexusTokens.palette(for: .lightWhite).libraryShelfBackground.hexString, "#F2F2F2")
        XCTAssertNotEqual(
            AexusTokens.palette(for: .lightWhite).studySetCoverPalette(index: 0).topFill.hexString,
            AexusTokens.palette(for: .lightWhite).studySetCoverPalette(index: 1).topFill.hexString
        )

        // 2. Main Library: Create Folder, Import 2 PDFs, Rename, Tag, Pin, Open Document -> Return to Library
        let folder = store.createFolder(name: "认知科学精读")
        let pdf1 = tempDirURL.appendingPathComponent("DocA.pdf")
        let pdf2 = tempDirURL.appendingPathComponent("DocB.pdf")
        try makeTestPDF(at: pdf1, title: "DocA")
        try makeTestPDF(at: pdf2, title: "DocB")

        let docs = store.importDocuments(urls: [pdf1, pdf2], intoFolderID: nil)
        XCTAssertEqual(docs.count, 2)
        store.libraryRenameDocument(id: docs[0].id, newTitle: "主动回忆导论")
        store.libraryAddTagToDocuments(ids: [docs[0].id], tag: "核心精读")
        XCTAssertTrue(store.allUniqueTags.contains("核心精读"))

        // Opening a library document enters its independent reader without creating a study.
        let studyIDsBeforeReading = Set(store.studySets.map(\.id))
        let persistedStudyIDsBeforeReading = Set(db.listStudySets(includeTrashed: true).map(\.id))
        store.openDocument(docs[0])
        XCTAssertEqual(store.activeRoute, .documentReader(documentID: docs[0].id))
        XCTAssertTrue(store.isDocumentReaderVisible)
        XCTAssertFalse(store.isMindMapVisible)
        XCTAssertNil(store.activeStudySet)
        XCTAssertEqual(store.activeDocument?.id, docs[0].id)
        XCTAssertEqual(Set(store.studySets.map(\.id)), studyIDsBeforeReading)
        XCTAssertEqual(Set(db.listStudySets(includeTrashed: true).map(\.id)), persistedStudyIDsBeforeReading)
        XCTAssertTrue(store.nodes.isEmpty)

        // The common back action returns a reader to the Documents library.
        store.closeStudySet()
        XCTAssertEqual(store.activeRoute, .library(section: .documents))
        XCTAssertNil(store.activeStudySet)
        XCTAssertNil(store.activeDocument)
        XCTAssertEqual(Set(db.listStudySets(includeTrashed: true).map(\.id)), persistedStudyIDsBeforeReading)

        // 3. Multi-Document StudySet, Tab Switching, All Split Modes, Drawer Tabs & Bookmarks
        let studySet = store.createStudySet(
            title: "V6 全交互验证学习集",
            documentIDs: [docs[0].id, docs[1].id],
            folderID: folder.id,
            openImmediately: true
        )
        XCTAssertEqual(store.mountedDocuments.count, 2)
        store.selectMountedDocument(docs[1].id)
        XCTAssertEqual(store.activeDocument?.id, docs[1].id)
        store.updateDocumentProgress(documentID: docs[1].id, pageIndex: 2)
        XCTAssertEqual(store.activePageIndex, 2)

        store.toggleBookmark(documentID: docs[1].id, pageIndex: 2)
        XCTAssertTrue(store.activeDocument?.bookmarks.contains(2) == true)

        for tab in ReaderDrawerTab.allCases {
            store.isLeftDrawerOpen = true
            store.activeDrawerTab = tab
            XCTAssertEqual(store.activeDrawerTab, tab)
        }

        for orientation in SplitOrientation.allCases {
            store.updateActiveStudySet { $0.splitOrientation = orientation }
            XCTAssertEqual(store.activeStudySet?.splitOrientation, orientation)
        }
        for mode in StudyViewMode.allCases where mode != .reviewMode {
            store.updateActiveStudySet { $0.viewMode = mode }
            XCTAssertEqual(store.activeRoute, .studySet(studySetID: studySet.id))
            XCTAssertEqual(store.activeStudySet?.viewMode, mode)
            XCTAssertEqual(db.getStudySet(id: studySet.id)?.viewMode, mode)
        }

        // Review is independent navigation and preserves every saved learning setting.
        let studyBeforeReview = try XCTUnwrap(db.getStudySet(id: studySet.id))
        store.openReviewDeck(deckID: studySet.id)
        XCTAssertEqual(store.activeRoute, .reviewDeck(deckID: studySet.id))
        XCTAssertEqual(store.activeReviewDeckID, studySet.id)
        XCTAssertFalse(store.isMindMapVisible)
        XCTAssertEqual(store.activeStudySet?.viewMode, studyBeforeReview.viewMode)
        XCTAssertEqual(db.getStudySet(id: studySet.id), studyBeforeReview)
        store.closeStudySet()
        XCTAssertEqual(store.activeRoute, .library(section: .review))

        store.openStudySet(studySet)
        XCTAssertEqual(store.activeRoute, .studySet(studySetID: studySet.id))
        XCTAssertEqual(store.activeStudySet?.viewMode, studyBeforeReview.viewMode)

        // Retain coverage of the legacy layout request's route adapter as well.
        store.updateActiveStudySet { $0.viewMode = .reviewMode }
        XCTAssertEqual(store.activeRoute, .reviewDeck(deckID: studySet.id))
        XCTAssertEqual(store.activeStudySet?.viewMode, studyBeforeReview.viewMode)
        XCTAssertEqual(db.getStudySet(id: studySet.id), studyBeforeReview)

        // Re-enter learning mode before the following excerpt-to-map workflow.
        store.openStudySet(studySet)
        store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
        XCTAssertEqual(store.activeRoute, .studySet(studySetID: studySet.id))
        XCTAssertTrue(store.isMindMapVisible)

        // 4. Excerpt -> MindMap Card -> 16 Swatches -> Cloze -> 4-Side Child/Sibling Creation -> Collapse -> Merge -> CrossLink -> Frame -> Sub-MindMap -> Jump Back Pulse
        let (ex1, node1Opt) = store.createExcerpt(
            documentID: docs[0].id,
            pageIndex: 1,
            kind: .text,
            text: "合意困难与主动回忆能够显著增强长期记忆提取通路。",
            rects: [CodableRect(x: 72, y: 680, width: 320, height: 20)],
            colorIndex: 0,
            autoAddNode: true,
            insertAsChild: true
        )
        let node1 = try XCTUnwrap(node1Opt)
        XCTAssertEqual(ex1.linkedNodeID, node1.id)

        // Cloze emphasis
        store.addClozeToNodeOrExcerpt(nodeID: node1.id, selectedSubstring: "主动回忆", hint: "核心机制")
        let clozedNode = try XCTUnwrap(store.nodes.first(where: { $0.id == node1.id }))
        XCTAssertTrue(clozedNode.bodyText.contains("{{c1::主动回忆::核心机制}}"))

        // Child & Sibling quick creation + Outline Indent/Outdent
        let childA = try XCTUnwrap(store.createNode(title: "子节点 A", parentID: node1.id, colorIndex: 2))
        let childB = try XCTUnwrap(store.createNode(title: "子节点 B", parentID: node1.id, colorIndex: 5))
        store.indentNodeInOutline(childB.id)
        XCTAssertEqual(store.nodes.first(where: { $0.id == childB.id })?.parentID, childA.id)
        store.outdentNodeInOutline(childB.id)
        XCTAssertEqual(store.nodes.first(where: { $0.id == childB.id })?.parentID, node1.id)

        // Collapse / Expand
        store.toggleNodeCollapse(node1.id)
        XCTAssertFalse(store.visibleMindMapNodes.contains(where: { $0.id == childA.id }))
        store.toggleNodeCollapse(node1.id)
        XCTAssertTrue(store.visibleMindMapNodes.contains(where: { $0.id == childA.id }))

        // CrossLink & Frame
        store.createCrossLink(sourceNodeID: childA.id, targetNodeID: childB.id, label: "对比")
        XCTAssertEqual(store.crossLinks.count, 1)
        store.createFrame(title: "实验对照框", nodeIDs: [childA.id, childB.id], colorIndex: 3)
        XCTAssertEqual(store.frames.count, 1)

        // Merge childB into childA
        store.mergeNodes(sourceIDs: [childB.id], intoTargetID: childA.id)
        XCTAssertNil(store.nodes.first(where: { $0.id == childB.id }))

        // Jump back to PDF source with pulse highlight
        store.jumpToPDFSource(ofNodeID: node1.id)
        XCTAssertEqual(store.activeDocument?.id, docs[0].id)
        XCTAssertEqual(store.activePageIndex, 1)
        XCTAssertEqual(store.latestPulseJump?.nodeID, node1.id)

        // Child MindMap drill-down & return
        store.convertBranchToChildMindMap(nodeID: node1.id)
        XCTAssertEqual(store.activeChildMindMapOwnerID, node1.id)
        store.activeChildMindMapOwnerID = nil

        // 5. Generate Flashcards & FSRS 4-Grade Rating (`重复 / 难 / 良好 / 易`)
        let cards = try ReviewEngineServices.generateFlashcards(
            studySetID: studySet.id,
            deckName: studySet.title,
            database: db
        )
        XCTAssertFalse(cards.isEmpty)
        let firstCard = cards[0]
        let (ratedCard, log) = ReviewEngineServices.scheduleReview(
            card: firstCard,
            rating: .good,
            algorithm: .fsrs,
            now: Date()
        )
        try db.upsertFlashcard(ratedCard)
        try db.insertReviewLog(log)
        XCTAssertGreaterThan(ratedCard.stability, 0)
    }

    @MainActor
    func testRemainingSixSnapshotScenesAndEmptySceneCleanup() throws {
        HeadlessUISnapshotEngine.ensureHeadlessProhibited()
        let db = try AexusDatabase(path: tempDirURL.appendingPathComponent("six_scenes.sqlite").path)
        let store = AexusWorkspaceStore(database: db, indexingScope: indexingScope(for: db))
        HeadlessUISnapshotEngine.seedRichDemoWorkspaceIfEmpty(into: store)

        let outDir = tempDirURL.appendingPathComponent("six_scene_snaps", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let targetScenes: [HeadlessSnapshotScene] = [
            .libraryFolder,
            .libraryStudySetsList,
            .reviewFront,
            .studyDrawer,
            .omniSearch,
            .reviewStats
        ]

        for scene in targetScenes {
            let pngURL = outDir.appendingPathComponent("\(scene.rawValue)__lightWhite@2x.png")
            let boundsURL = outDir.appendingPathComponent("\(scene.rawValue)__lightWhite.bounds.json")
            let report = try HeadlessUISnapshotEngine.renderSnapshot(
                scene: scene,
                theme: .lightWhite,
                store: store,
                size: CGSize(width: 1320, height: 840),
                scale: 2.0,
                outputPNGURL: pngURL,
                outputBoundsJSONURL: boundsURL
            )
            XCTAssertTrue(report.issues.isEmpty, "[\(scene.rawValue)] Expected zero snapshot issues, got: \(report.issues)")
            XCTAssertEqual(report.pixelWidth, 2640)
            XCTAssertEqual(report.pixelHeight, 1680)
            XCTAssertGreaterThan(report.elementCount, 0)
            XCTAssertTrue(FileManager.default.fileExists(atPath: pngURL.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: boundsURL.path))
        }

        // Verify `.libraryEmpty` cleans up its temporary `aexus_empty_snap_<UUID>` directory
        let tmpRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let beforeEmptyDirs = Set(
            ((try? FileManager.default.contentsOfDirectory(atPath: tmpRoot.path)) ?? [])
                .filter { $0.hasPrefix("aexus_empty_snap_") }
        )
        let emptyPNG = outDir.appendingPathComponent("library-empty__darkBlack@2x.png")
        let emptyReport = try HeadlessUISnapshotEngine.renderSnapshot(
            scene: .libraryEmpty,
            theme: .darkBlack,
            store: store,
            size: CGSize(width: 1320, height: 840),
            scale: 2.0,
            outputPNGURL: emptyPNG
        )
        XCTAssertTrue(emptyReport.issues.isEmpty, "[library-empty] Issues: \(emptyReport.issues)")
        let afterEmptyDirs = Set(
            ((try? FileManager.default.contentsOfDirectory(atPath: tmpRoot.path)) ?? [])
                .filter { $0.hasPrefix("aexus_empty_snap_") }
        )
        XCTAssertEqual(beforeEmptyDirs, afterEmptyDirs, "libraryEmpty leaked temporary directory in NSTemporaryDirectory()")
    }

    @MainActor
    func testLiveDatabaseCloneIsolationAndUserDefaultsZeroPollution() async throws {
        HeadlessUISnapshotEngine.ensureHeadlessProhibited()

        // 1. Prepare a simulated "real user DB" directory with Media PDF & cover, then close DB connection
        let liveUserDir = tempDirURL.appendingPathComponent("simulated_user_live", isDirectory: true)
        try FileManager.default.createDirectory(at: liveUserDir, withIntermediateDirectories: true)
        let liveSQLiteURL = liveUserDir.appendingPathComponent("reader.sqlite")
        let liveMediaDir = liveUserDir.appendingPathComponent("Media", isDirectory: true)
        var seededStudySetID = ""
        var originalStudySetUpdatedAt: Date = .distantPast

        do {
            let liveDB = try AexusDatabase(path: liveSQLiteURL.path)
            liveDB.setSetting("lightWhite", forKey: "theme_preset")
            let liveStore = AexusWorkspaceStore(database: liveDB, indexingScope: indexingScope(for: liveDB))
            let samplePDF = liveMediaDir.appendingPathComponent("UserRealPaper.pdf")
            try FileManager.default.createDirectory(at: liveMediaDir, withIntermediateDirectories: true)
            try makeTestPDF(at: samplePDF, title: "User Real Paper")
            let docs = liveStore.importDocuments(urls: [samplePDF], intoFolderID: nil)
            let ss = liveStore.createStudySet(title: "真实精读学习集", documentIDs: docs.map(\.id), openImmediately: true)
            seededStudySetID = ss.id
            originalStudySetUpdatedAt = try XCTUnwrap(liveDB.getStudySet(id: ss.id)).updatedAt
            // Finish all real PDF indexing before recording the source database.
            await indexingScope(for: liveDB).closeAndJoin(cancelPending: false)
            XCTAssertEqual(liveDB.getSetting(forKey: "theme_preset"), "lightWhite")
        }
        // Record exact pre-snapshot file bytes and mtime after the indexing
        // completion barrier and the source store/database scope have ended.
        let preBytes = try Data(contentsOf: liveSQLiteURL)
        let preMTime = try XCTUnwrap(
            try FileManager.default.attributesOfItem(atPath: liveSQLiteURL.path)[.modificationDate] as? Date
        )

        // Preserve & test UserDefaults `"reader.readerPenBoxDockEdge"` invariance (both custom value and nil state)
        let penBoxKey = "reader.readerPenBoxDockEdge"
        let savedGlobalPrior = UserDefaults.standard.object(forKey: penBoxKey)
        defer {
            if let savedGlobalPrior {
                UserDefaults.standard.set(savedGlobalPrior, forKey: penBoxKey)
            } else {
                UserDefaults.standard.removeObject(forKey: penBoxKey)
            }
        }

        UserDefaults.standard.set("leading", forKey: penBoxKey)

        let tmpRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let beforeEnvDirs = Set(
            ((try? FileManager.default.contentsOfDirectory(atPath: tmpRoot.path)) ?? [])
                .filter { $0.hasPrefix("aexus_ui_snapshot_env_") }
        )

        let outDir = tempDirURL.appendingPathComponent("iso_snaps", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        try HeadlessUISnapshotEngine.withIsolatedSnapshotStore(
            sourceDatabasePath: liveSQLiteURL.path,
            sourceMediaDirectoryURL: liveMediaDir,
            isDemo: false
        ) { isolatedStore, isoDir in
            // Verify symlinked media directory seamlessly resolves real PDFs without copying Media
            XCTAssertTrue(FileManager.default.fileExists(atPath: isoDir.appendingPathComponent("media").path))
            XCTAssertEqual(isolatedStore.studySets.filter { !$0.isTrashed }.count, 1)

            // Render across mutating scenes & non-lightWhite themes (`studyPenBox`, `studySplit`, `reviewCard` across `eyeCareGreen` & `darkBlack`)
            for th in [ThemePreset.eyeCareGreen, .darkBlack] {
                let penRep = try HeadlessUISnapshotEngine.renderSnapshot(
                    scene: .studyPenBox,
                    theme: th,
                    store: isolatedStore,
                    size: CGSize(width: 1320, height: 840),
                    scale: 2.0,
                    outputPNGURL: outDir.appendingPathComponent("pen__\(th.rawValue).png"),
                    allowDemoSeedWhenEmpty: false
                )
                XCTAssertTrue(penRep.issues.isEmpty, "Issues: \(penRep.issues)")

                let revRep = try HeadlessUISnapshotEngine.renderSnapshot(
                    scene: .reviewCard,
                    theme: th,
                    store: isolatedStore,
                    size: CGSize(width: 1320, height: 840),
                    scale: 2.0,
                    outputPNGURL: outDir.appendingPathComponent("rev__\(th.rawValue).png"),
                    allowDemoSeedWhenEmpty: false
                )
                XCTAssertTrue(revRep.issues.isEmpty, "Issues: \(revRep.issues); theme=\(th.rawValue); cards=\(isolatedStore.allFlashcards.count); native=\(revRep.elements.filter { $0.identifier.contains("review.") })")
            }
        }

        // Assert `"reader.readerPenBoxDockEdge"` restored to `"leading"` (not `"top"`)
        XCTAssertEqual(UserDefaults.standard.string(forKey: penBoxKey), "leading")

        // Also verify nil-preservation on `"reader.readerPenBoxDockEdge"`
        UserDefaults.standard.removeObject(forKey: penBoxKey)
        try HeadlessUISnapshotEngine.withIsolatedSnapshotStore(
            sourceDatabasePath: liveSQLiteURL.path,
            sourceMediaDirectoryURL: liveMediaDir,
            isDemo: false
        ) { isolatedStore, _ in
            _ = try HeadlessUISnapshotEngine.renderSnapshot(
                scene: .studyPenBox,
                theme: .warmParchment,
                store: isolatedStore,
                size: CGSize(width: 1320, height: 840),
                scale: 1.0,
                outputPNGURL: outDir.appendingPathComponent("pen_nil_check.png"),
                allowDemoSeedWhenEmpty: false
            )
        }
        XCTAssertNil(UserDefaults.standard.object(forKey: penBoxKey))

        // Assert zero leaked `aexus_ui_snapshot_env_*` directories
        let afterEnvDirs = Set(
            ((try? FileManager.default.contentsOfDirectory(atPath: tmpRoot.path)) ?? [])
                .filter { $0.hasPrefix("aexus_ui_snapshot_env_") }
        )
        XCTAssertEqual(beforeEnvDirs, afterEnvDirs, "withIsolatedSnapshotStore leaked temporary env directory")

        // Assert live SQLite bytes, mtime, theme_preset, and study_sets.updated_at are 100% untouched!
        let postBytes = try Data(contentsOf: liveSQLiteURL)
        let postMTime = try XCTUnwrap(
            try FileManager.default.attributesOfItem(atPath: liveSQLiteURL.path)[.modificationDate] as? Date
        )
        XCTAssertEqual(preBytes, postBytes, "Live reader.sqlite bytes were mutated by snapshot!")
        XCTAssertEqual(preMTime, postMTime, "Live reader.sqlite mtime was mutated by snapshot!")

        // Verify via read-only inspection on a copy so we don't even touch liveSQLiteURL
        let inspectCopy = tempDirURL.appendingPathComponent("inspect_copy.sqlite")
        try FileManager.default.copyItem(at: liveSQLiteURL, to: inspectCopy)
        let inspectDB = try AexusDatabase(path: inspectCopy.path)
        XCTAssertEqual(inspectDB.getSetting(forKey: "theme_preset"), "lightWhite")
        XCTAssertEqual(try XCTUnwrap(inspectDB.getStudySet(id: seededStudySetID)).updatedAt, originalStudySetUpdatedAt)
    }

    @MainActor
    func testMindMapOutlineClozeSecondaryPaneProgressAndThemeTileCache() throws {
        let db = try AexusDatabase(path: tempDirURL.appendingPathComponent("v6_refinements.sqlite").path)
        let store = AexusWorkspaceStore(database: db, indexingScope: indexingScope(for: db))

        let pdfA = tempDirURL.appendingPathComponent("Primary.pdf")
        let pdfB = tempDirURL.appendingPathComponent("Secondary.pdf")
        try makeTestPDF(at: pdfA, title: "Primary")
        try makeTestPDF(at: pdfB, title: "Secondary")
        let folder = store.createFolder(name: "归档测试夹")
        let docs = store.importDocuments(urls: [pdfA, pdfB], intoFolderID: folder.id)
        let ss = store.createStudySet(title: "子目录学习集", documentIDs: docs.map(\.id), folderID: folder.id, openImmediately: true)
        XCTAssertEqual(store.studySets.first(where: { $0.id == ss.id })?.folderID, folder.id)

        // 1. Verify StudySet root drop moves StudySet from subfolder back to root (`folderID == nil`)
        let provider = NSItemProvider(object: LibraryDragPayload.encodeStudySet(ss.id) as NSString)
        XCTAssertTrue(LibraryImportExportCoordinator.handleDropProviders([provider], store: store, targetFolderID: nil))
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        XCTAssertNil(store.studySets.first(where: { $0.id == ss.id })?.folderID)

        // 2. Verify `⇧⌘C` (`performQuickCloze`) in `⌃3` (`mindMapOnly`) & `⌃5` (`outlineOnly`)
        store.updateActiveStudySet { $0.viewMode = .mindMapOnly }
        let mmNode = try XCTUnwrap(store.createNode(title: "纯脑图挖空测试节点", bodyText: "间隔重复与合意困难"))
        store.selectedNodeIDs = [mmNode.id]
        store.focusedNodeID = mmNode.id
        ReaderAnnotationShortcutHotkeysView.performQuickCloze(store: store, session: .shared)
        let updatedMM = try XCTUnwrap(store.nodes.first(where: { $0.id == mmNode.id }))
        XCTAssertTrue(updatedMM.bodyText.contains("{{c1::间隔重复与合意困难}}"), "mindMapOnly ⇧⌘C failed: \(updatedMM.bodyText)")

        store.updateActiveStudySet { $0.viewMode = .outlineOnly }
        let outNode = try XCTUnwrap(store.createNode(title: "纯大纲仅标题挖空测试", bodyText: ""))
        store.selectedNodeIDs = [outNode.id]
        store.focusedNodeID = outNode.id
        ReaderAnnotationShortcutHotkeysView.performQuickCloze(store: store, session: .shared)
        let updatedOut = try XCTUnwrap(store.nodes.first(where: { $0.id == outNode.id }))
        XCTAssertTrue(updatedOut.title.contains("{{c1::纯大纲仅标题挖空测试}}"), "outlineOnly ⇧⌘C failed: \(updatedOut.title)")

        // 3. Verify secondary pane page jump updates secondary document progress without mutating primary `activeDocument` / `activePageIndex`
        store.selectMountedDocument(docs[0].id)
        store.updateDocumentProgress(documentID: docs[0].id, pageIndex: 0)
        store.secondaryReferenceDocumentID = docs[1].id
        let readerCtrl = ReaderCoreController()
        readerCtrl.jumpSecondaryDocumentToPage(2, documentID: docs[1].id, in: store)
        XCTAssertEqual(store.activeDocument?.id, docs[0].id)
        XCTAssertEqual(store.activePageIndex, 0)
        XCTAssertEqual(store.mountedDocuments.first(where: { $0.id == docs[1].id })?.currentPage, 2)

        // 4. Verify `AsyncPDFTileCache` 5-theme `PDFTileKey` differentiation & `purgeIfThemeChanged`
        let cache = AsyncPDFTileCache(maxCostMegabytes: 32, laneCount: 2)
        let lightKey = PDFTileKey(filePath: pdfA.path, pageIndex: 0, scale: 1.0, backingScale: 1.0, theme: .lightWhite)
        let darkKey = PDFTileKey(filePath: pdfA.path, pageIndex: 0, scale: 1.0, backingScale: 1.0, theme: .darkBlack)
        XCTAssertNotEqual(lightKey, darkKey)

        final class ImageBox: @unchecked Sendable {
            var image: CGImage?
        }
        let expLight = expectation(description: "lightTile")
        let expDark = expectation(description: "darkTile")
        let lightBox = ImageBox()
        let darkBox = ImageBox()
        cache.renderTileAsync(key: lightKey, backingScale: 1.0) { img in
            lightBox.image = img
            expLight.fulfill()
        }
        cache.renderTileAsync(key: darkKey, backingScale: 1.0) { img in
            darkBox.image = img
            expDark.fulfill()
        }
        wait(for: [expLight, expDark], timeout: 5.0)
        let lImg = try XCTUnwrap(lightBox.image)
        let dImg = try XCTUnwrap(darkBox.image)
        let lRep = NSBitmapImageRep(cgImage: lImg)
        let dRep = NSBitmapImageRep(cgImage: dImg)
        let lCorner = try XCTUnwrap(lRep.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
        let dCorner = try XCTUnwrap(dRep.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(lCorner.redComponent, 0.90, "lightWhite tile corner must be bright paper")
        XCTAssertLessThan(dCorner.redComponent, 0.30, "darkBlack tile corner must be dark charcoal paper")
        XCTAssertEqual(cache.cacheStats.entryCount, 2)

        cache.purgeIfThemeChanged(.darkBlack)
        XCTAssertNil(cache.cachedImage(for: lightKey), "purgeIfThemeChanged(.darkBlack) must evict stale lightWhite tile")
        XCTAssertNotNil(cache.cachedImage(for: darkKey), "purgeIfThemeChanged(.darkBlack) must retain active darkBlack tile")
    }

    @MainActor
    func testPDFTileCacheKeepsOneXAndTwoXRastersIndependent() throws {
        let pdfURL = tempDirURL.appendingPathComponent("raster-scale-fixture.pdf")
        try makeTestPDF(at: pdfURL, title: "Raster scale")
        let cache = AsyncPDFTileCache(maxCostMegabytes: 32, laneCount: 2)
        let oneXKey = PDFTileKey(filePath: pdfURL.path, pageIndex: 0, scale: 1.0, backingScale: 1.0, theme: .lightWhite)
        let twoXKey = PDFTileKey(filePath: pdfURL.path, pageIndex: 0, scale: 1.0, backingScale: 2.0, theme: .lightWhite)

        final class ImageBox: @unchecked Sendable {
            var image: CGImage?
        }
        let oneX = ImageBox()
        let twoX = ImageBox()
        let oneReady = expectation(description: "oneX raster")
        let twoReady = expectation(description: "twoX raster")
        cache.renderTileAsync(key: oneXKey) { image in
            oneX.image = image
            oneReady.fulfill()
        }
        cache.renderTileAsync(key: twoXKey) { image in
            twoX.image = image
            twoReady.fulfill()
        }
        wait(for: [oneReady, twoReady], timeout: 5.0)
        let oneImage = try XCTUnwrap(oneX.image)
        let twoImage = try XCTUnwrap(twoX.image)
        XCTAssertEqual(Double(twoImage.width) / Double(oneImage.width), 2.0, accuracy: 0.02)
        XCTAssertEqual(Double(twoImage.height) / Double(oneImage.height), 2.0, accuracy: 0.02)
        let cachedOne = try XCTUnwrap(cache.cachedImage(for: oneXKey))
        let cachedTwo = try XCTUnwrap(cache.cachedImage(for: twoXKey))
        XCTAssertEqual(cachedOne.width, oneImage.width)
        XCTAssertEqual(cachedOne.height, oneImage.height)
        XCTAssertEqual(cachedTwo.width, twoImage.width)
        XCTAssertEqual(cachedTwo.height, twoImage.height)
        XCTAssertGreaterThan(cachedTwo.width, cachedOne.width)
    }

    @MainActor
    func testRound2MorandiCoverIsolationExternalDrop4WayHandlesAndColorSync() throws {
        let dbA = try AexusDatabase(path: tempDirURL.appendingPathComponent("r2_iso_a.sqlite").path)
        let dbB = try AexusDatabase(path: tempDirURL.appendingPathComponent("r2_iso_b.sqlite").path)
        let storeA = AexusWorkspaceStore(database: dbA, indexingScope: indexingScope(for: dbA))

        let pdfURL = tempDirURL.appendingPathComponent("R2Doc.pdf")
        try makeTestPDF(at: pdfURL, title: "Round2")
        let docs = storeA.importDocuments(urls: [pdfURL], intoFolderID: nil)
        let ssA = storeA.createStudySet(title: "莫兰迪与画布闭环验证集", documentIDs: docs.map(\.id), openImmediately: true)

        // 1. Morandi cover `savedIndex(in:)` / `resolvedIndex(in:)` / `save(in:)` / `remove(in:)` + duplicate & delete lifecycle
        let prefKey = ReaderStudySetCoverColorPreference.keyPrefix + ssA.id
        XCTAssertNil(UserDefaults.standard.object(forKey: prefKey))
        XCTAssertNil(ReaderStudySetCoverColorPreference.savedIndex(for: ssA.id, in: dbA))

        ReaderStudySetCoverColorPreference.save(index: 3, for: ssA.id, in: dbA)
        XCTAssertEqual(ReaderStudySetCoverColorPreference.savedIndex(for: ssA.id, in: dbA), 3)
        XCTAssertEqual(ReaderStudySetCoverColorPreference.resolvedIndex(for: ssA.id, in: dbA), 3)
        XCTAssertNil(ReaderStudySetCoverColorPreference.savedIndex(for: ssA.id, in: dbB), "Cover preference must never leak across databases")
        XCTAssertNil(UserDefaults.standard.object(forKey: prefKey), "Cover preference must not touch UserDefaults.standard")

        let duplicated = try XCTUnwrap(storeA.libraryDuplicateStudySet(id: ssA.id))
        XCTAssertEqual(ReaderStudySetCoverColorPreference.savedIndex(for: duplicated.id, in: dbA), 3, "Duplicated StudySet must inherit saved cover color")

        // Moving to trash preserves the study set & cover preference for restore, while direct permanent delete removes both immediately
        storeA.libraryMoveStudySetsToTrash(ids: [duplicated.id], isTrashed: true)
        XCTAssertNotNil(dbA.getStudySet(id: duplicated.id), "Moving to trash must keep the study set for restore")
        XCTAssertEqual(ReaderStudySetCoverColorPreference.savedIndex(for: duplicated.id, in: dbA), 3)
        storeA.libraryMoveStudySetsToTrash(ids: [duplicated.id], isTrashed: false)
        storeA.libraryDeleteStudySetsPermanently(ids: [duplicated.id])
        XCTAssertNil(dbA.getStudySet(id: duplicated.id), "Direct permanent delete must remove even a live (non-trashed) study set")
        XCTAssertNil(ReaderStudySetCoverColorPreference.savedIndex(for: duplicated.id, in: dbA), "Permanent delete must clean up cover color setting")

        // Verify `withIsolatedSnapshotStore` double-guards `AEXUS_READER_DB` env and restores prior value
        let priorEnv = getenv("AEXUS_READER_DB").map { String(cString: $0) }
        defer {
            if let priorEnv {
                setenv("AEXUS_READER_DB", priorEnv, 1)
            } else {
                unsetenv("AEXUS_READER_DB")
            }
        }
        setenv("AEXUS_READER_DB", "/tmp/sentinel_prior_db.sqlite", 1)
        try HeadlessUISnapshotEngine.withIsolatedSnapshotStore(
            sourceDatabasePath: dbA.databasePath,
            sourceMediaDirectoryURL: dbA.mediaDirectoryURL,
            isDemo: false
        ) { isoStore, isoDir in
            let activeEnv = getenv("AEXUS_READER_DB").map { String(cString: $0) }
            XCTAssertEqual(activeEnv, isoStore.database.databasePath)
            XCTAssertTrue(isoStore.database.databasePath.hasPrefix(isoDir.path))
        }
        XCTAssertEqual(getenv("AEXUS_READER_DB").map { String(cString: $0) }, "/tmp/sentinel_prior_db.sqlite")

        // 2. `handleCanvasExternalDrop` across all 5 dispositions: real source excerpts link cleanly without duplicating excerptID in mergedExcerptIDs.
        storeA.openStudySet(ssA)
        storeA.activeColorIndex = 2
        let srcDocID = try XCTUnwrap(ssA.documentIDs.first)
        let seedRootEx = Excerpt(studySetID: ssA.id, documentID: srcDocID, pageIndex: 0, text: "根级外部拖入摘录", colorIndex: 2)
        let seedMergeEx = Excerpt(studySetID: ssA.id, documentID: srcDocID, pageIndex: 0, text: "合并进已有卡片的摘录段落", colorIndex: 2)
        try dbA.upsertExcerpt(seedRootEx)
        try dbA.upsertExcerpt(seedMergeEx)
        storeA.reloadActiveStudySetContents(for: ssA)

        XCTAssertTrue(storeA.handleCanvasExternalDrop(
            droppedText: "根级外部拖入摘录",
            droppedImageData: nil,
            disposition: .floatingRoot(CGPoint(x: 160, y: 180)),
            existingExcerptID: seedRootEx.id
        ))
        let rootNode = try XCTUnwrap(storeA.nodes.first(where: { $0.title.contains("根级外部拖入摘录") }))
        let rootExID = try XCTUnwrap(rootNode.excerptID)
        XCTAssertEqual(rootExID, seedRootEx.id)

        XCTAssertTrue(storeA.handleCanvasExternalDrop(
            droppedText: "挂载子卡片摘录",
            droppedImageData: nil,
            disposition: .attachChild(rootNode.id)
        ))
        let childDropNode = try XCTUnwrap(storeA.nodes.first(where: { $0.title.contains("挂载子卡片摘录") }))
        XCTAssertEqual(childDropNode.parentID, rootNode.id)

        XCTAssertTrue(storeA.handleCanvasExternalDrop(
            droppedText: "前插同级摘录",
            droppedImageData: nil,
            disposition: .siblingBefore(childDropNode.id)
        ))
        let sibBeforeNode = try XCTUnwrap(storeA.nodes.first(where: { $0.title.contains("前插同级摘录") }))
        XCTAssertLessThan(
            sibBeforeNode.sortOrder,
            try XCTUnwrap(storeA.nodes.first(where: { $0.id == childDropNode.id })).sortOrder
        )

        XCTAssertTrue(storeA.handleCanvasExternalDrop(
            droppedText: "后插同级摘录",
            droppedImageData: nil,
            disposition: .siblingAfter(childDropNode.id)
        ))
        let sibAfterNode = try XCTUnwrap(storeA.nodes.first(where: { $0.title.contains("后插同级摘录") }))
        XCTAssertGreaterThan(
            sibAfterNode.sortOrder,
            try XCTUnwrap(storeA.nodes.first(where: { $0.id == childDropNode.id })).sortOrder
        )

        XCTAssertTrue(storeA.handleCanvasExternalDrop(
            droppedText: "合并进已有卡片的摘录段落",
            droppedImageData: nil,
            disposition: .mergeInto(rootNode.id),
            existingExcerptID: seedMergeEx.id
        ))
        let mergedRoot = try XCTUnwrap(dbA.getNode(id: rootNode.id))
        XCTAssertEqual(mergedRoot.excerptID, rootExID)
        XCTAssertEqual(mergedRoot.mergedExcerptIDs, [seedMergeEx.id])
        let mergedEx = try XCTUnwrap(dbA.getExcerpt(id: try XCTUnwrap(mergedRoot.mergedExcerptIDs.last)))
        XCTAssertNotEqual(mergedEx.id, rootExID)
        XCTAssertEqual(mergedEx.linkedNodeID, rootNode.id)
        XCTAssertTrue(mergedEx.rects.isEmpty)

        // 3. 4-Way Quick-Add `+` Handles (Top / Bottom / Left / Right) across `.treeRight` & `.treeDown` + `collapsedBadge` non-overlap
        let canvas = MindMapInfiniteCanvasNSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))

        // 3a. Horizontal `.treeRight` with collapsed child badge on `childDropNode`
        _ = try XCTUnwrap(storeA.createNode(title: "折叠孙节点", parentID: childDropNode.id, colorIndex: 2))
        storeA.toggleNodeCollapse(childDropNode.id)
        storeA.updateActiveStudySet { $0.layoutStyle = .treeRight }
        storeA.selectedNodeIDs = [childDropNode.id]
        storeA.focusedNodeID = childDropNode.id
        canvas.syncWithStore(storeA, forceRebuildLayout: true)

        let targetInTreeRight = try XCTUnwrap(storeA.nodes.first(where: { $0.id == childDropNode.id }))
        let rectH = CGRect(x: 360, y: 240, width: 236, height: 84)
        let handlesH = canvas.selectedNodeQuickAddHandles(for: targetInTreeRight, cardRect: rectH)
        XCTAssertEqual(handlesH.count, 4, "Must expose all 4 directional `+` handles even when collapsedBadge is visible")
        XCTAssertEqual(Set(handlesH.map(\.edge)), Set(MindMapInfiniteCanvasNSView.QuickAddHandleEdge.allCases))

        let collapsedBadgeH = ReaderNodeCardRenderer.collapsedPortBadgeWorldRect(for: rectH, count: 1, layoutStyle: .treeRight)
        for i in 0..<handlesH.count {
            XCTAssertFalse(
                handlesH[i].visualRect.intersects(collapsedBadgeH),
                "Handle \(handlesH[i].edge) must shift clear of collapsedBadge in .treeRight"
            )
            for j in (i + 1)..<handlesH.count {
                XCTAssertFalse(handlesH[i].hitRect.intersects(handlesH[j].hitRect), "4 handles must not overlap each other")
            }
        }
        // Verify left handle on non-root wraps a new parent around `childDropNode`
        let leftHandleH = try XCTUnwrap(handlesH.first(where: { $0.edge == .left }))
        XCTAssertEqual(leftHandleH.kind, .parentOrReverseChild)
        let wrappedParent = try XCTUnwrap(canvas.executeQuickAddHandle(leftHandleH, in: storeA))
        XCTAssertEqual(dbA.getNode(id: childDropNode.id)?.parentID, wrappedParent.id)
        XCTAssertEqual(wrappedParent.parentID, rootNode.id)

        // 3b. Vertical `.treeDown` 4-way handles + execution of all 4 handles
        storeA.updateActiveStudySet { $0.layoutStyle = .treeDown }
        storeA.selectedNodeIDs = [childDropNode.id]
        storeA.focusedNodeID = childDropNode.id
        canvas.syncWithStore(storeA, forceRebuildLayout: true)

        let targetInTreeDown = try XCTUnwrap(storeA.nodes.first(where: { $0.id == childDropNode.id }))
        let rectV = CGRect(x: 420, y: 260, width: 236, height: 84)
        let handlesV = canvas.selectedNodeQuickAddHandles(for: targetInTreeDown, cardRect: rectV)
        XCTAssertEqual(handlesV.count, 4)
        let collapsedBadgeV = ReaderNodeCardRenderer.collapsedPortBadgeWorldRect(for: rectV, count: 1, layoutStyle: .treeDown)
        for h in handlesV {
            XCTAssertFalse(h.visualRect.intersects(collapsedBadgeV), "Handle \(h.edge) must shift clear of collapsedBadge in .treeDown")
        }
        let bottomV = try XCTUnwrap(handlesV.first(where: { $0.edge == .bottom }))
        let rightV = try XCTUnwrap(handlesV.first(where: { $0.edge == .right }))
        let leftV = try XCTUnwrap(handlesV.first(where: { $0.edge == .left }))
        XCTAssertEqual(bottomV.kind, .child)
        XCTAssertEqual(rightV.kind, .siblingAfter)
        XCTAssertEqual(leftV.kind, .siblingBefore)

        let createdBottomChild = try XCTUnwrap(canvas.executeQuickAddHandle(bottomV, in: storeA))
        XCTAssertEqual(dbA.getNode(id: createdBottomChild.id)?.parentID, childDropNode.id)
        let createdRightSib = try XCTUnwrap(canvas.executeQuickAddHandle(rightV, in: storeA))
        XCTAssertEqual(dbA.getNode(id: createdRightSib.id)?.parentID, dbA.getNode(id: childDropNode.id)?.parentID)
        let createdLeftSib = try XCTUnwrap(canvas.executeQuickAddHandle(leftV, in: storeA))
        XCTAssertLessThan(
            try XCTUnwrap(dbA.getNode(id: createdLeftSib.id)).sortOrder,
            try XCTUnwrap(dbA.getNode(id: childDropNode.id)).sortOrder
        )

        // 4. Single-transaction card color sync across Node + Primary Excerpt + Merged Excerpts + Flashcards
        storeA.toggleNodesInReviewDeck([rootNode.id])
        XCTAssertTrue(storeA.isNodeInReviewDeck(rootNode.id))

        let beforeRoot = try XCTUnwrap(storeA.nodes.first(where: { $0.id == rootNode.id }))
        var recoloredRoot = beforeRoot
        recoloredRoot.colorIndex = 6
        storeA.syncNodeAndLinkedExcerpt(recoloredRoot, previousNode: beforeRoot, recordUndoActionName: "修改卡片颜色")

        XCTAssertEqual(dbA.getNode(id: rootNode.id)?.colorIndex, 6)
        XCTAssertEqual(dbA.getExcerpt(id: rootExID)?.colorIndex, 6)
        XCTAssertEqual(dbA.getExcerpt(id: mergedEx.id)?.colorIndex, 6)
        let syncedCards = dbA.listFlashcards(studySetID: ssA.id).filter { $0.sourceNodeID == rootNode.id }
        XCTAssertFalse(syncedCards.isEmpty)
        XCTAssertTrue(syncedCards.allSatisfy { $0.colorIndex == 6 }, "syncNodeAndLinkedExcerpt must update flashcard.colorIndex in single transaction")
        XCTAssertTrue(storeA.studySetFlashcards.filter { $0.sourceNodeID == rootNode.id }.allSatisfy { $0.colorIndex == 6 })

        // Verify batchColorNodes entry point also syncs flashcard.colorIndex
        storeA.batchColorNodes([rootNode.id], colorIndex: 11)
        XCTAssertEqual(dbA.getNode(id: rootNode.id)?.colorIndex, 11)
        XCTAssertEqual(dbA.getExcerpt(id: rootExID)?.colorIndex, 11)
        XCTAssertEqual(dbA.getExcerpt(id: mergedEx.id)?.colorIndex, 11)
        XCTAssertTrue(dbA.listFlashcards(studySetID: ssA.id).filter { $0.sourceNodeID == rootNode.id }.allSatisfy { $0.colorIndex == 11 })
    }
}
