import AppKit
import SwiftUI
import XCTest
import AexusCore
@testable import AexusUI
import MindMapUI

@MainActor
final class StudySplitInspectorBorrowingTests: XCTestCase {
    private func findSplitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView, split.identifier?.rawValue == "study.splitContainer" {
            return split
        }
        for sub in view.subviews {
            if let hit = findSplitView(in: sub) { return hit }
        }
        return nil
    }

    private func waitUntil(
        in host: NSView,
        timeout: TimeInterval = 2.0,
        condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            host.layoutSubtreeIfNeeded()
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Condition was not satisfied within \(timeout)s")
    }

    func testInspectorBorrowsDocumentWidthAt1024AndRestoresExactUserSplitRatioOnClose() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)

        for orientation in [SplitOrientation.leftMapRightDoc, SplitOrientation.leftDocRightMap] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }

            let db = try AexusDatabase(path: folder.appendingPathComponent("borrow.sqlite").path)
            let study = StudySet(
                title: "Borrowing \(orientation.rawValue)",
                splitOrientation: orientation,
                splitRatio: 0.50,
                viewMode: .splitDocAndMindMap
            )
            try db.upsertStudySet(study)

            let store = AexusWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
            store.openStudySet(study)

            let host = NSHostingView(rootView: StudySplitStageContainerView(store: store))
            let window = NSWindow(
                contentRect: CGRect(x: -24_000, y: -24_000, width: 1024, height: 720),
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }

            try await waitUntil(in: host) {
                guard let split = self.findSplitView(in: host), split.subviews.count == 2 else { return false }
                return split.bounds.width > 1000 && split.subviews[0].frame.width > 400
            }
            let split = try XCTUnwrap(findSplitView(in: host))
            let isDocFirst = orientation == .leftDocRightMap
            let synthIndex = isDocFirst ? 1 : 0
            let docIndex = isDocFirst ? 0 : 1

            // 1. Baseline 50/50 split at 1024pt -> ~511.5pt each
            XCTAssertEqual(split.subviews[synthIndex].frame.width, 511.5, accuracy: 8.0)
            XCTAssertEqual(split.subviews[docIndex].frame.width, 511.5, accuracy: 8.0)

            // 2. Open Format Inspector -> borrows from document pane so map keeps >= 420pt clear canvas
            store.isStudyMindMapInspectorOpen = true
            let expectedSynthWidth = MindMapTheme.Layout.minimumPaneWidthWithSidePanel
            try await waitUntil(in: host) {
                split.subviews[synthIndex].frame.width >= expectedSynthWidth - 6
            }
            let borrowedSynthWidth = split.subviews[synthIndex].frame.width
            let borrowedDocWidth = split.subviews[docIndex].frame.width
            XCTAssertGreaterThanOrEqual(
                borrowedSynthWidth,
                expectedSynthWidth - 4,
                "\(orientation): synth pane must borrow width to host Inspector without starving canvas"
            )
            XCTAssertGreaterThanOrEqual(
                borrowedDocWidth,
                AexusTokens.SplitStage.minimumDocumentPaneWhileBorrowing - 4,
                "\(orientation): document pane must retain readable minimum width while lending"
            )
            // Persisted user split ratio must NEVER be overwritten by temporary Inspector borrowing!
            XCTAssertEqual(store.activeStudySet?.splitRatio ?? -1, 0.50, accuracy: 0.0001)

            // 3. Close Format Inspector -> restores exact 50/50 user split ratio
            store.isStudyMindMapInspectorOpen = false
            try await waitUntil(in: host) {
                abs(split.subviews[synthIndex].frame.width - 511.5) <= 6.0
            }
            XCTAssertEqual(split.subviews[synthIndex].frame.width, 511.5, accuracy: 6.0)
            XCTAssertEqual(store.activeStudySet?.splitRatio ?? -1, 0.50, accuracy: 0.0001)
        }
    }
}
