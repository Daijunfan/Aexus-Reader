import AppKit
import Combine
import CoreGraphics
import Foundation
import SwiftUI
import XCTest
@testable import MarginCore
@testable import ReaderEngine

/// Mounts the production consumer; an IPC acknowledgement alone cannot satisfy these tests.
/// The host window stays hidden under the prohibited activation policy throughout.
@MainActor
final class V13PenBoxPresentationTests: XCTestCase {
    private var directory: URL!
    private var database: MarginDatabase!
    private var store: MarginWorkspaceStore!
    private var document: MarginDocument!
    private var otherDocument: MarginDocument!
    private var study: StudySet!
    private var otherStudy: StudySet!
    private var window: NSWindow?
    private var hostingView: NSHostingView<AnyView>?

    private var originalHeadlessEnvironment: String?
    private var originalPinnedVisibility = false
    private var originalPendingSelection: PendingReaderSelection?
    private var capturedSharedState = false
    private var initiallyVisibleWindows: Set<ObjectIdentifier> = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalHeadlessEnvironment = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.prohibited)
        initiallyVisibleWindows = Set(NSApplication.shared.windows.filter(\.isVisible).map(ObjectIdentifier.init))

        let session = ReaderAnnotationSessionController.shared
        originalPinnedVisibility = session.isPenBoxPinnedVisible
        originalPendingSelection = session.pendingSelection
        capturedSharedState = true
        session.isPenBoxPinnedVisible = false
        session.pendingSelection = nil

        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v13-penbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)

        let documentURL = directory.appendingPathComponent("document.pdf")
        let otherURL = directory.appendingPathComponent("other-document.pdf")
        try writePDF(to: documentURL)
        try writePDF(to: otherURL)
        document = MarginDocument(title: "Pen box document", filePath: documentURL.path)
        otherDocument = MarginDocument(title: "Other pen box document", filePath: otherURL.path)
        try database.upsertDocument(document)
        try database.upsertDocument(otherDocument)

        study = StudySet(
            title: "Pen box study",
            documentIDs: [document.id],
            activeDocumentID: document.id
        )
        otherStudy = StudySet(
            title: "Other pen box study",
            documentIDs: [otherDocument.id],
            activeDocumentID: otherDocument.id
        )
        try database.upsertStudySet(study)
        try database.upsertStudySet(otherStudy)
        store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        store.readerToolMode = .selectText
    }

    override func tearDown() async throws {
        // Remove the subscriber before restoring the process-wide annotation session.
        store?.uiPresentationRequest = nil
        hostingView?.rootView = AnyView(EmptyView())
        window?.contentView = nil
        window?.close()
        hostingView = nil
        window = nil
        await settlePresentationTurns()

        var cleanupError: Error?
        if let store {
            do { try await store.flushPendingReaderProgress() }
            catch { cleanupError = error }
            do { try await store.flushPendingPreferences() }
            catch { if cleanupError == nil { cleanupError = error } }
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
        store = nil
        database = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil

        if capturedSharedState {
            let session = ReaderAnnotationSessionController.shared
            session.pendingSelection = originalPendingSelection
            session.isPenBoxPinnedVisible = originalPinnedVisibility
        }
        originalPendingSelection = nil
        capturedSharedState = false
        if let originalHeadlessEnvironment {
            setenv("AEXUS_HEADLESS_TEST", originalHeadlessEnvironment, 1)
        } else {
            unsetenv("AEXUS_HEADLESS_TEST")
        }

        let visibleAfter = Set(NSApplication.shared.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        XCTAssertTrue(visibleAfter.subtracting(initiallyVisibleWindows).isEmpty,
                      "Presentation tests must never expose a window")
        try await super.tearDown()
        if let cleanupError { throw cleanupError }
    }

    func testDocumentIPCWaitsForProductionConsumerThenPresentsAndDismisses() async throws {
        store.openDocument(document)
        let studiesBefore = database.listStudySets().map(\.id).sorted()

        let pending = try submitPenBoxIPC(presented: true, documentID: document.id)
        await settlePresentationTurns()
        XCTAssertEqual(store.uiPresentationRequest?.id, pending.id,
                       "Without a mounted consumer, success only acknowledges a queued request")
        XCTAssertFalse(ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible)
        XCTAssertEqual(store.readerToolMode, .selectText)

        mountProductionWorkbench()
        await settlePresentationTurns()
        XCTAssertTrue(ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible)
        XCTAssertNil(store.uiPresentationRequest, "The real workbench must consume its request")
        XCTAssertEqual(store.activeRoute, .documentReader(documentID: document.id))
        XCTAssertFalse(store.isMindMapVisible)
        XCTAssertNil(store.activeStudySet)
        XCTAssertEqual(database.listStudySets().map(\.id).sorted(), studiesBefore)

        store.readerToolMode = .highlighter
        _ = try submitPenBoxIPC(presented: false, documentID: document.id)
        await settlePresentationTurns()
        assertDismissed()
        XCTAssertEqual(store.activeRoute, .documentReader(documentID: document.id))
        XCTAssertEqual(database.listStudySets().map(\.id).sorted(), studiesBefore)
        assertHostRemainedHidden()
    }

    func testDocumentConsumerAcceptsInferredCurrentDocumentTargets() async throws {
        store.openDocument(document)
        mountProductionWorkbench()
        await settlePresentationTurns()

        _ = try submitPenBoxIPC(presented: true)
        await settlePresentationTurns()
        XCTAssertTrue(ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible)
        XCTAssertNil(store.uiPresentationRequest)
        XCTAssertEqual(store.readerToolMode, .selectText)

        store.readerToolMode = .pen
        _ = try submitPenBoxIPC(presented: false)
        await settlePresentationTurns()
        assertDismissed()
        XCTAssertEqual(store.activeRoute, .documentReader(documentID: document.id))
    }

    func testDocOnlyStudyConsumesRealPenBoxPresentation() async throws {
        try await assertStudyPresentationLifecycle(mode: .docOnly)
    }

    func testMindMapSplitStudyConsumesRealPenBoxPresentation() async throws {
        try await assertStudyPresentationLifecycle(mode: .splitDocAndMindMap)
    }

    func testOutlineSplitStudyConsumesRealPenBoxPresentation() async throws {
        try await assertStudyPresentationLifecycle(mode: .splitDocAndOutline)
    }

    func testMismatchedDocumentAndStudyTargetsRemainUnconsumed() async throws {
        store.openDocument(document)
        mountProductionWorkbench()
        await settlePresentationTurns()

        // Simulate requests delivered to an owner after its target changed. IPC itself
        // validates or navigates explicit targets before queueing them.
        for presented in [true, false] {
            await assertIgnored(MarginUIPresentationRequest(
                surface: .readerPenBox, isPresented: presented, documentID: otherDocument.id
            ))
            await assertIgnored(MarginUIPresentationRequest(
                surface: .readerPenBox, isPresented: presented,
                studySetID: study.id, documentID: document.id
            ))
        }

        store.openStudySet(study)
        await settlePresentationTurns()
        for presented in [true, false] {
            await assertIgnored(MarginUIPresentationRequest(
                surface: .readerPenBox, isPresented: presented,
                studySetID: otherStudy.id, documentID: document.id
            ))
            await assertIgnored(MarginUIPresentationRequest(
                surface: .readerPenBox, isPresented: presented,
                studySetID: study.id, documentID: otherDocument.id
            ))
        }
    }

    func testSupersededPresentCannotApplyOrClearNewMismatchedRequest() async throws {
        store.openDocument(document)
        mountProductionWorkbench()
        await settlePresentationTurns()
        ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible = false

        let superseded = try submitPenBoxIPC(presented: true, documentID: document.id)
        let replacement = MarginUIPresentationRequest(
            surface: .readerPenBox, isPresented: false, documentID: otherDocument.id
        )
        // No suspension between publications: the first deferred consumer is stale.
        store.uiPresentationRequest = replacement
        XCTAssertNotEqual(superseded.id, replacement.id)
        await settlePresentationTurns()

        XCTAssertFalse(ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible,
                       "A stale request must not apply its presentation side effect")
        XCTAssertEqual(store.readerToolMode, .selectText)
        XCTAssertEqual(store.uiPresentationRequest, replacement,
                       "An old request must not clear an unhandled replacement")
    }

    func testSupersededDismissCannotResetDrawingModeBeforeNewPresentation() async throws {
        store.openDocument(document)
        mountProductionWorkbench()
        await settlePresentationTurns()
        let session = ReaderAnnotationSessionController.shared
        session.isPenBoxPinnedVisible = true
        store.readerToolMode = .pen

        var visibilityChanges: [Bool] = []
        let observation = session.$isPenBoxPinnedVisible.dropFirst().sink {
            visibilityChanges.append($0)
        }
        defer { observation.cancel() }

        let superseded = try submitPenBoxIPC(presented: false, documentID: document.id)
        let latest = try submitPenBoxIPC(presented: true, documentID: document.id)
        XCTAssertNotEqual(superseded.id, latest.id)
        await settlePresentationTurns()

        XCTAssertFalse(visibilityChanges.contains(false),
                       "Superseded dismissal must not briefly hide the real pen box")
        XCTAssertTrue(session.isPenBoxPinnedVisible)
        XCTAssertEqual(store.readerToolMode, .pen,
                       "Presenting the latest request must preserve the chosen drawing tool")
        XCTAssertNil(store.uiPresentationRequest)
    }

    func testReaderConsumerDoesNotClearAnotherSurfacesReplacement() async throws {
        store.openDocument(document)
        mountProductionWorkbench()
        await settlePresentationTurns()
        _ = try submitPenBoxIPC(presented: true, documentID: document.id)
        let replacement = MarginUIPresentationRequest(
            surface: .omniSearch, isPresented: true, documentID: document.id
        )
        store.uiPresentationRequest = replacement
        await settlePresentationTurns()

        XCTAssertFalse(ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible)
        XCTAssertEqual(store.uiPresentationRequest, replacement)
    }

    func testNonReaderRoutesLeaveStaleReaderRequestsUntouched() async throws {
        store.openDocument(document)
        mountProductionWorkbench()
        await settlePresentationTurns()

        // Keep the actual subscriber mounted to exercise the guard during a route
        // transition, before SwiftUI has removed an outgoing reader subtree.
        for section in [WorkspaceMode.documents, .studySets, .review] {
            store.openLibrary(section: section)
            await settlePresentationTurns()
            await assertBothDirectionsIgnored(studySetID: nil)
            XCTAssertEqual(store.activeRoute, .library(section: section))
        }

        store.openReviewDeck(deckID: study.id)
        await settlePresentationTurns()
        await assertBothDirectionsIgnored(studySetID: study.id)
        XCTAssertEqual(store.activeRoute, .reviewDeck(deckID: study.id))

        for mode in [StudyViewMode.mindMapOnly, .outlineOnly] {
            var nonReaderStudy = try XCTUnwrap(database.getStudySet(id: study.id))
            nonReaderStudy.viewMode = mode
            try database.upsertStudySet(nonReaderStudy)
            store.openStudySet(nonReaderStudy)
            await settlePresentationTurns()
            await assertBothDirectionsIgnored(studySetID: study.id)
            XCTAssertEqual(store.activeStudySet?.viewMode, mode)
        }
        assertHostRemainedHidden()
    }

    private func assertStudyPresentationLifecycle(mode: StudyViewMode) async throws {
        study.viewMode = mode
        try database.upsertStudySet(study)
        store.openStudySet(study)
        mountProductionWorkbench()
        await settlePresentationTurns()

        _ = try submitPenBoxIPC(
            presented: true, studySetID: study.id, documentID: document.id
        )
        await settlePresentationTurns()
        XCTAssertTrue(ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible)
        XCTAssertEqual(store.readerToolMode, .selectText)
        XCTAssertNil(store.uiPresentationRequest)
        XCTAssertEqual(store.activeRoute, .studySet(studySetID: study.id))
        XCTAssertEqual(store.activeStudySet?.viewMode, mode)

        store.readerToolMode = .highlighter
        _ = try submitPenBoxIPC(
            presented: false, studySetID: study.id, documentID: document.id
        )
        await settlePresentationTurns()
        assertDismissed()
        XCTAssertEqual(store.activeRoute, .studySet(studySetID: study.id))
        XCTAssertEqual(store.activeStudySet?.viewMode, mode,
                       "Closing the pen box must not change the study layout")
        assertHostRemainedHidden()
    }

    private func submitPenBoxIPC(
        presented: Bool, studySetID: String? = nil, documentID: String? = nil
    ) throws -> MarginUIPresentationRequest {
        let response = store.handleIPCRequest(IPCRequest(
            action: .setPresentation, studySetID: studySetID, documentID: documentID,
            presentation: .readerPenBox, isPresented: presented
        ))
        XCTAssertTrue(response.ok, response.message)
        let queued = try XCTUnwrap(store.uiPresentationRequest)
        XCTAssertEqual(queued.surface, .readerPenBox)
        XCTAssertEqual(queued.isPresented, presented)
        return queued
    }

    private func assertBothDirectionsIgnored(studySetID: String?) async {
        for presented in [true, false] {
            await assertIgnored(MarginUIPresentationRequest(
                surface: .readerPenBox, isPresented: presented,
                studySetID: studySetID, documentID: document.id
            ))
        }
    }

    private func assertIgnored(_ request: MarginUIPresentationRequest) async {
        let session = ReaderAnnotationSessionController.shared
        let pinnedBefore = !request.isPresented
        let toolBefore: ReaderToolMode = request.isPresented ? .selectText : .pen
        session.isPenBoxPinnedVisible = pinnedBefore
        store.readerToolMode = toolBefore
        store.uiPresentationRequest = request
        await settlePresentationTurns()
        XCTAssertEqual(session.isPenBoxPinnedVisible, pinnedBefore,
                       "A mismatched owner must not change pen box visibility")
        XCTAssertEqual(store.readerToolMode, toolBefore,
                       "A mismatched dismissal must not cancel another reader's tool")
        XCTAssertEqual(store.uiPresentationRequest, request,
                       "Only the matching production owner may consume a request")
    }

    private func assertDismissed() {
        XCTAssertFalse(ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible)
        XCTAssertEqual(store.readerToolMode, .selectText,
                       "Unpinning alone leaves drawing-mode pen boxes visible")
        XCTAssertNil(store.uiPresentationRequest)
    }

    private func mountProductionWorkbench() {
        XCTAssertNil(window, "Each fixture owns exactly one hidden host")
        let frame = CGRect(x: 0, y: 0, width: 960, height: 720)
        let host = NSHostingView(rootView: AnyView(ReaderAnnotationWorkbenchView(store: store)))
        host.frame = frame
        let hiddenWindow = NSWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        hiddenWindow.isReleasedWhenClosed = false
        hiddenWindow.contentView = host
        hostingView = host
        window = hiddenWindow
        host.layoutSubtreeIfNeeded()
        assertHostRemainedHidden()
    }

    private func assertHostRemainedHidden() {
        XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)
        XCTAssertFalse(window?.isVisible ?? false)
        XCTAssertFalse(window?.isKeyWindow ?? false)
        XCTAssertFalse(window?.isMainWindow ?? false)
    }

    private func settlePresentationTurns() async {
        // Yield actual MainActor/dispatch turns for SwiftUI mounting and the production
        // deferred consumer. No sleeps, foreground windows, or alternate consumer.
        for _ in 0..<8 {
            hostingView?.layoutSubtreeIfNeeded()
            await Task.yield()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        hostingView?.layoutSubtreeIfNeeded()
    }

    private func writePDF(to url: URL) throws {
        var page = CGRect(x: 0, y: 0, width: 480, height: 640)
        let consumer = try XCTUnwrap(CGDataConsumer(url: url as CFURL))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &page, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(page)
        context.endPDFPage()
        context.closePDF()
    }
}
