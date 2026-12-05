import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import MarginCore
@testable import MindMapEngine

/// Mutates the shared layout registry in one test; run this suite without --parallel.
final class V10LayoutProviderTests: XCTestCase {
    @MainActor
    func testLiveCanvasAndCLIFacadeFollowRegistrationReplacementAndRemoval() async throws {
        let previousHeadless = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        defer {
            if let previousHeadless { setenv("AEXUS_HEADLESS_TEST", previousHeadless, 1) }
            else { unsetenv("AEXUS_HEADLESS_TEST") }
        }
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.prohibited)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v10-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        var study = StudySet(title: "Layout provider integration")
        study.layoutStyle = .treeRight
        try database.upsertStudySet(study)
        let root = MindMapNode(studySetID: study.id, parentID: nil, title: "Root")
        let child = MindMapNode(studySetID: study.id, parentID: root.id, title: "Child")
        try database.upsertNode(root)
        try database.upsertNode(child)
        let persistedBefore = database.listNodes(studySetID: study.id)

        // No documents, imports, PDFs, media decoding, or indexing jobs are involved.
        let store = MarginWorkspaceStore(database: database)
        store.openStudySet(study)
        XCTAssertEqual(Set(store.nodes.map(\.id)), Set([root.id, child.id]))

        let registry = MarginProviders.mindMapLayouts
        let keySuffix = UUID().uuidString
        let builtinKey = "v10-layout-builtin-\(keySuffix)"
        let markerKey = "v10-layout-marker-\(keySuffix)"
        // Shadow existing registrations with unique temporary keys instead of removing
        // or reordering another test/application extension's registrations.
        registry.register(DefaultMindMapLayoutStrategy(), for: builtinKey)
        defer {
            registry.unregister(identifier: markerKey)
            registry.unregister(identifier: builtinKey)
        }

        let canvas = MindMapInfiniteCanvasNSView(
            frame: CGRect(x: 0, y: 0, width: 800, height: 600)
        )
        canvas.publishesZoomToStore = false
        defer {
            // Queued registry notifications must not retain/use this fixture on cleanup.
            canvas.store = nil
            canvas.controller = nil
            canvas.bitmapCache.onAsyncThumbnailDecoded = nil
            canvas.bitmapCache.removeAll()
        }
        XCTAssertNil(canvas.window)
        canvas.syncWithStore(store)
        let builtinRects = canvas.snapshot.nodeRects
        let rawBuiltin = AdvancedMindMapLayoutEngine.buildSnapshot(
            nodes: store.nodes, frames: [], crossLinks: [], layoutStyle: .treeRight,
            useRegisteredLayoutStrategies: false
        )
        XCTAssertEqual(builtinRects, rawBuiltin.nodeRects)
        XCTAssertEqual(builtinRects.count, 2)
        let contentRevision = store.contentMutationRevision
        let layoutTrigger = store.layoutRefreshTrigger
        let originalStoreNodes = store.nodes
        let origin = CGPoint(x: 80, y: 80)

        // The real CLI command uses this facade; the chosen origin matches the GUI
        // snapshot builder's default so builtin positions can also be compared.
        let builtinCLI = MindMapEngineServices.computeLayout(
            style: .treeRight, nodes: store.nodes, origin: origin
        )
        XCTAssertEqual(nodeOrigins(builtinCLI), builtinRects.mapValues(\.origin))

        let first: [String: CGPoint] = [
            root.id: CGPoint(x: 1_600, y: 960),
            child.id: CGPoint(x: 1_960, y: 1_040)
        ]
        let replacement: [String: CGPoint] = [
            root.id: CGPoint(x: 2_100, y: 720),
            child.id: CGPoint(x: 2_480, y: 880)
        ]
        for (label, expected) in [("registration", first), ("replacement", replacement)] {
            registry.register(V10FixedOriginLayoutStrategy(origins: expected), for: markerKey)

            // Do not call syncWithStore, force rebuilding, or mutate the store here:
            // the live NSView's registry observer and structural digest must do it.
            let refreshed = try await waitForSnapshot {
                canvas.snapshot.nodeRects.mapValues(\.origin) == expected
            }
            XCTAssertTrue(refreshed, "Live canvas did not apply provider \(label)")
            guard refreshed else { return }
            let cliNodes = MindMapEngineServices.computeLayout(
                style: .treeRight, nodes: store.nodes, origin: origin
            )
            XCTAssertEqual(nodeOrigins(cliNodes), expected, "CLI facade missed provider \(label)")
            XCTAssertEqual(canvas.snapshot.nodeRects.mapValues(\.size), builtinRects.mapValues(\.size))
            XCTAssertEqual(store.nodes, originalStoreNodes, "Provider output mutated GUI model state")
        }

        registry.unregister(identifier: markerKey)
        let restored = try await waitForSnapshot { canvas.snapshot.nodeRects == builtinRects }
        XCTAssertTrue(restored, "Removing the provider did not restore the live builtin layout")
        let restoredCLI = MindMapEngineServices.computeLayout(
            style: .treeRight, nodes: store.nodes, origin: origin
        )
        XCTAssertEqual(nodeOrigins(restoredCLI), builtinRects.mapValues(\.origin))
        XCTAssertEqual(store.contentMutationRevision, contentRevision, "Test relied on unrelated content invalidation")
        XCTAssertEqual(store.layoutRefreshTrigger, layoutTrigger, "Test relied on a forced layout trigger")
        XCTAssertEqual(database.listNodes(studySetID: study.id), persistedBefore,
                       "Provider geometry must not be persisted as a model edit")
        XCTAssertNil(canvas.window)
    }

    @MainActor
    private func waitForSnapshot(_ condition: @MainActor () -> Bool) async throws -> Bool {
        // This bounds asynchronous notification delivery; it is not a rendering benchmark.
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while ProcessInfo.processInfo.systemUptime < deadline {
            if condition() { return true }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func nodeOrigins(_ nodes: [MindMapNode]) -> [String: CGPoint] {
        Dictionary(uniqueKeysWithValues: nodes.map {
            ($0.id, CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)))
        })
    }
}

/// Fixed, unmistakable coordinates exercise dispatch without duplicating any layout algorithm.
private struct V10FixedOriginLayoutStrategy: MindMapLayoutStrategy {
    let origins: [String: CGPoint]

    func computeLayout(
        style: MindMapLayoutStyle, nodes: [MindMapNode], origin: CGPoint
    ) -> [MindMapNode] {
        nodes.map { node in
            guard let point = origins[node.id] else { return node }
            var updated = node
            updated.x = Double(point.x)
            updated.y = Double(point.y)
            return updated
        }
    }
}
