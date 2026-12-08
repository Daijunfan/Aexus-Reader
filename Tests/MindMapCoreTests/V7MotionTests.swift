import XCTest
import AppKit
import CoreGraphics
import MindMapCore
import MindMapCanvas

/// Geometry contracts behind frame-driven presentation, independent of a
/// compositor, refresh-rate request, or machine-dependent timing threshold.
final class V7MotionTests: XCTestCase {
    func testInterruptedReflowStartsAtTheLastPresentedGeometry() throws {
        let root = UUID(), child = UUID()
        let a = LayoutResult(frames: [
            root: CGRect(x: 0, y: 0, width: 160, height: 64),
            child: CGRect(x: 250, y: 20, width: 120, height: 40)
        ], edges: [LayoutEdge(parent: root, child: child)])
        let b = LayoutResult(frames: [
            root: CGRect(x: 50, y: 80, width: 160, height: 64),
            child: CGRect(x: 80, y: 240, width: 120, height: 40)
        ], edges: a.edges)
        let presented = CanvasLayoutTween(from: a, to: b).value(at: CanvasMotionCurve.reflow(0.3))
        let reverse = CanvasLayoutTween(from: presented, to: a)
        XCTAssertEqual(reverse.value(at: 0).frames, presented.frames,
                       "Retargeting must use the pixels already presented, not either old endpoint")
        XCTAssertEqual(reverse.value(at: 1).frames, a.frames)
        let midpoint = try XCTUnwrap(reverse.value(at: 0.5).frames[child])
        XCTAssertNotEqual(midpoint, a.frames[child])
        XCTAssertNotEqual(midpoint, presented.frames[child])
    }

    func testEnteringCellAndTopicTravelTogetherWithoutResizingText() throws {
        let root = UUID(), child = UUID()
        let rootFrame = CGRect(x: 0, y: 0, width: 160, height: 64)
        let childFrame = CGRect(x: 240, y: 100, width: 132, height: 44)
        let cell = childFrame.insetBy(dx: -16, dy: -10)
        let source = LayoutResult(frames: [root: rootFrame], edges: [])
        let target = LayoutResult(frames: [root: rootFrame, child: childFrame],
                                  edges: [LayoutEdge(parent: root, child: child)],
                                  cellGroups: [root: [child: cell]],
                                  resolvedSkeletons: [root: .matrix])
        let origin = CGPoint(x: rootFrame.midX, y: rootFrame.midY)
        let tween = CanvasLayoutTween(from: source, to: target, enteringOrigins: [child: origin])
        for fraction in [CGFloat(0), 0.25, 0.5, 0.75, 1] {
            let state = tween.value(at: fraction)
            let body = try XCTUnwrap(state.frames[child])
            let enclosingCell = try XCTUnwrap(state.cellGroups[root]?[child])
            XCTAssertEqual(body.size, childFrame.size, "Entering text must not squash or rewrap")
            XCTAssertEqual(enclosingCell.minX - body.minX, cell.minX - childFrame.minX, accuracy: 0.000001)
            XCTAssertEqual(enclosingCell.minY - body.minY, cell.minY - childFrame.minY, accuracy: 0.000001)
            XCTAssertTrue(enclosingCell.contains(body), "Cell must not appear at its final destination before its topic")
            XCTAssertEqual(state.resolvedSkeletons[root], .matrix)
        }
        let initial = try XCTUnwrap(tween.value(at: 0).frames[child])
        XCTAssertEqual(initial.midX, origin.x)
        XCTAssertEqual(initial.midY, origin.y)
        XCTAssertEqual(tween.value(at: 1).frames, target.frames)
        XCTAssertEqual(tween.value(at: 1).cellGroups, target.cellGroups)
    }

    func testPreparedLayoutKeepsDestinationPrecedenceForEqualAndInvalidPairs() throws {
        let equal = UUID(), invalidSource = UUID(), nanDestination = UUID()
        let infiniteDestination = UUID(), negativeSizeDestination = UUID()
        let nullDestination = UUID(), unboundedDestination = UUID()
        let ordinary = CGRect(x: 10, y: 20, width: 24, height: 8)
        let negativeZero = -CGFloat.zero
        let source = LayoutResult(frames: [
            equal: CGRect(x: 0, y: 0, width: 24, height: 8),
            invalidSource: CGRect(x: CGFloat.nan, y: 0, width: 24, height: 8),
            nanDestination: ordinary,
            infiniteDestination: ordinary,
            negativeSizeDestination: ordinary,
            nullDestination: ordinary,
            unboundedDestination: ordinary
        ], edges: [])
        let target = LayoutResult(frames: [
            equal: CGRect(x: negativeZero, y: 0, width: 24, height: 8),
            invalidSource: CGRect(x: 30, y: 40, width: 24, height: 8),
            nanDestination: CGRect(x: CGFloat.nan, y: negativeZero, width: 24, height: 8),
            infiniteDestination: CGRect(x: CGFloat.infinity, y: 3, width: 24, height: 8),
            negativeSizeDestination: CGRect(x: 50, y: 60, width: -12, height: 8),
            nullDestination: .null,
            unboundedDestination: .infinite
        ], edges: [])
        XCTAssertEqual(source.frames[equal], target.frames[equal],
                       "Numerically equal endpoints can still carry different zero signs")

        let tween = CanvasLayoutTween(from: source, to: target)
        for progress in [CGFloat(0), 0.5] {
            let value = tween.value(at: progress)
            let equalFrame = try XCTUnwrap(value.frames[equal])
            XCTAssertEqual(equalFrame.origin.x.sign, .minus,
                           "An equal pair returns the original destination, including at zero")
            XCTAssertEqual(value.frames[invalidSource], CGRect(x: 30, y: 40, width: 24, height: 8))
            let nanFrame = try XCTUnwrap(value.frames[nanDestination])
            XCTAssertTrue(nanFrame.origin.x.isNaN,
                          "An invalid destination must not be replaced by the valid source at zero")
            XCTAssertEqual(nanFrame.origin.y.sign, .minus)
            XCTAssertEqual(try XCTUnwrap(value.frames[infiniteDestination]).origin.x, .infinity)
            let negativeSize = try XCTUnwrap(value.frames[negativeSizeDestination])
            XCTAssertEqual(negativeSize.origin, CGPoint(x: 50, y: 60))
            XCTAssertEqual(negativeSize.size.width, -12, "Fallback must not standardize the destination")
            XCTAssertTrue(try XCTUnwrap(value.frames[nullDestination]).isNull)
            XCTAssertTrue(try XCTUnwrap(value.frames[unboundedDestination]).isInfinite)
        }
    }

    func testPreparedCellsPreserveMissingSourcesEmptyGroupsAndTargetMetadata() throws {
        let owner = UUID(), moving = UUID(), missing = UUID(), invalidCell = UUID()
        let removed = UUID(), emptyOwner = UUID()
        let ownerFrame = CGRect(x: 0, y: 0, width: 80, height: 40)
        let source = LayoutResult(
            frames: [
                owner: ownerFrame,
                moving: CGRect(x: 20, y: 10, width: 40, height: 20),
                removed: CGRect(x: -100, y: -100, width: 20, height: 20)
            ],
            edges: [],
            cellGroups: [
                owner: [
                    moving: CGRect(x: 16, y: 8, width: 48, height: 24),
                    invalidCell: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 12)
                ],
                removed: [removed: CGRect(x: -104, y: -104, width: 28, height: 28)]
            ])
        let target = LayoutResult(
            frames: [
                owner: ownerFrame,
                moving: CGRect(x: 100, y: 50, width: 60, height: 40),
                missing: CGRect(x: 200, y: 100, width: 20, height: 20)
            ],
            edges: [LayoutEdge(parent: owner, child: moving), LayoutEdge(parent: owner, child: missing)],
            cellGroups: [
                owner: [
                    moving: CGRect(x: 92, y: 44, width: 76, height: 52),
                    missing: CGRect(x: 196, y: 96, width: 28, height: 28),
                    invalidCell: CGRect(x: 4, y: 6, width: 10, height: 12)
                ],
                emptyOwner: [:]
            ],
            resolvedSkeletons: [owner: .matrix])
        let tween = CanvasLayoutTween(from: source, to: target)
        let initial = tween.value(at: 0)
        XCTAssertEqual(initial.cellGroups[owner]?[invalidCell], CGRect(x: 4, y: 6, width: 10, height: 12),
                       "Invalid existing cell geometry follows destination precedence at zero")
        XCTAssertEqual(initial.frames[missing], CGRect(x: 200, y: 100, width: 20, height: 20))
        XCTAssertEqual(initial.cellGroups[owner]?[missing], CGRect(x: 196, y: 96, width: 28, height: 28))

        let middle = tween.value(at: 0.5)
        XCTAssertEqual(middle.frames[moving], CGRect(x: 60, y: 30, width: 50, height: 30))
        XCTAssertEqual(middle.cellGroups[owner]?[moving], CGRect(x: 54, y: 26, width: 62, height: 38))
        XCTAssertEqual(middle.cells[moving], CGRect(x: 54, y: 26, width: 62, height: 38))
        XCTAssertEqual(middle.frames[missing], CGRect(x: 200, y: 100, width: 20, height: 20))
        XCTAssertEqual(middle.cellGroups[owner]?[missing], CGRect(x: 196, y: 96, width: 28, height: 28))
        XCTAssertEqual(try XCTUnwrap(middle.cellGroups[emptyOwner]).count, 0)
        XCTAssertNil(middle.frames[removed])
        XCTAssertNil(middle.cellGroups[removed])
        XCTAssertEqual(Set(middle.frames.keys), Set([owner, moving, missing]))
        XCTAssertEqual(middle.edges.map { $0.child }, [moving, missing])
        XCTAssertEqual(middle.resolvedSkeletons[owner], .matrix)
        XCTAssertEqual(tween.value(at: 1).cellGroups, target.cellGroups)
    }

    func testPreparedLayoutPreservesExtremeCoordinatesAndNonfiniteProgress() throws {
        let extreme = UUID(), signedZero = UUID(), invalidExtent = UUID()
        let magnitude = CGFloat.greatestFiniteMagnitude * 0.75
        let source = LayoutResult(frames: [
            extreme: CGRect(x: -magnitude, y: -16, width: 24, height: 12),
            signedZero: CGRect(x: -CGFloat.zero, y: -4, width: 8, height: 8),
            invalidExtent: CGRect(x: CGFloat.greatestFiniteMagnitude, y: 0,
                                  width: CGFloat.greatestFiniteMagnitude, height: 1)
        ], edges: [])
        let target = LayoutResult(frames: [
            extreme: CGRect(x: magnitude, y: 16, width: 24, height: 12),
            signedZero: CGRect(x: 80, y: 12, width: 8, height: 8),
            invalidExtent: CGRect(x: 12, y: 16, width: 20, height: 24)
        ], edges: [])
        XCTAssertTrue((magnitude * 2).isInfinite, "The endpoint difference exceeds the finite range")
        let tween = CanvasLayoutTween(from: source, to: target)
        for progress in [CGFloat(0), -CGFloat.zero, -1] {
            let initial = tween.value(at: progress)
            let signed = try XCTUnwrap(initial.frames[signedZero])
            XCTAssertEqual(signed, CGRect(x: 0, y: -4, width: 8, height: 8))
            XCTAssertEqual(signed.origin.x.sign, .minus, "A valid unequal pair retains its exact source at zero")
            XCTAssertEqual(initial.frames[extreme], source.frames[extreme])
            XCTAssertEqual(initial.frames[invalidExtent], CGRect(x: 12, y: 16, width: 20, height: 24),
                           "Finite fields with an overflowing extent are still invalid geometry")
        }
        XCTAssertEqual(tween.value(at: 0.5).frames[extreme], CGRect(x: 0, y: 0, width: 24, height: 12),
                       "Opposite extreme coordinates must retain a finite midpoint")
        for progress in [CGFloat.nan, CGFloat.infinity, -CGFloat.infinity, 1, 2] {
            let value = tween.value(at: progress)
            XCTAssertEqual(value.frames, target.frames)
            XCTAssertEqual(value.cellGroups, target.cellGroups)
        }
    }

    func testPreparedLayoutRetargetsFromFixedPresentedFrameAndCellValues() throws {
        let id = UUID()
        let source = LayoutResult(frames: [id: CGRect(x: 0, y: 20, width: 40, height: 20)],
                                  edges: [],
                                  cellGroups: [id: [id: CGRect(x: -4, y: 16, width: 48, height: 28)]])
        let destination = LayoutResult(frames: [id: CGRect(x: 80, y: 60, width: 80, height: 40)],
                                       edges: [],
                                       cellGroups: [id: [id: CGRect(x: 72, y: 52, width: 96, height: 56)]])
        let outbound = CanvasLayoutTween(from: source, to: destination)
        let presented = outbound.value(at: 0.25)
        XCTAssertEqual(presented.frames[id], CGRect(x: 20, y: 30, width: 50, height: 25))
        XCTAssertEqual(presented.cellGroups[id]?[id], CGRect(x: 15, y: 25, width: 60, height: 35))
        let final = LayoutResult(frames: [id: CGRect(x: -20, y: 10, width: 30, height: 15)],
                                 edges: [],
                                 cellGroups: [id: [id: CGRect(x: -24, y: 6, width: 38, height: 23)]])
        let retarget = CanvasLayoutTween(from: presented, to: final)
        XCTAssertEqual(retarget.value(at: 0).frames, presented.frames)
        XCTAssertEqual(retarget.value(at: 0).cellGroups, presented.cellGroups)
        XCTAssertEqual(retarget.value(at: 0.5).frames[id], CGRect(x: 0, y: 20, width: 40, height: 20))
        XCTAssertEqual(retarget.value(at: 0.5).cellGroups[id]?[id],
                       CGRect(x: -4.5, y: 15.5, width: 49, height: 29))
        XCTAssertEqual(retarget.value(at: 1).frames, final.frames)
        XCTAssertEqual(retarget.value(at: 1).cellGroups, final.cellGroups)
        XCTAssertEqual(outbound.value(at: 0.25).frames, presented.frames,
                       "Constructing a new transition must not mutate the old immutable records")
    }

    func testCurvesHaveFiniteMonotonicEndpointsAtAnySamplingCadence() {
        for curve in [CanvasMotionCurve.camera, CanvasMotionCurve.reflow] {
            XCTAssertEqual(curve(-1), 0)
            XCTAssertEqual(curve(0), 0)
            XCTAssertEqual(curve(1), 1)
            XCTAssertEqual(curve(2), 1)
            XCTAssertEqual(curve(.nan), 1)
            XCTAssertEqual(curve(.infinity), 1)
            var previous: CGFloat = 0
            for tick in 0...120 {
                let value = curve(Double(tick) / 120)
                XCTAssertTrue(value.isFinite && (0...1).contains(value))
                XCTAssertGreaterThanOrEqual(value, previous)
                if tick % 2 == 0 {
                    XCTAssertEqual(value, curve(Double(tick / 2) / 60),
                                   "Elapsed time, not refresh cadence, determines presentation")
                }
                previous = value
            }
        }
    }

    func testRetiringBezierKeepsItsTopologyAndFollowsBothEndpoints() {
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addCurve(to: CGPoint(x: 120, y: 60),
                      control1: CGPoint(x: 40, y: 0), control2: CGPoint(x: 80, y: 60))
        let moved = CanvasMotionGeometry.retreat(
            path, fromParent: .zero, fromChild: CGPoint(x: 120, y: 60),
            toParent: CGPoint(x: 10, y: 20), toChild: CGPoint(x: 30, y: 40), progress: 0.5)
        var kinds: [CGPathElementType] = []
        var first: CGPoint?
        moved.applyWithBlock {
            let element = $0.pointee
            kinds.append(element.type)
            if element.type == .moveToPoint { first = element.points[0] }
        }
        XCTAssertEqual(kinds, [.moveToPoint, .addCurveToPoint],
                       "Retiring a cubic must not replace it with a different path topology")
        XCTAssertEqual(first, CGPoint(x: 5, y: 10))
        XCTAssertEqual(moved.currentPoint, CGPoint(x: 75, y: 50),
                       "The child endpoint must retreat with the disappearing child")
        XCTAssertTrue(moved.boundingBoxOfPath.minX.isFinite && moved.boundingBoxOfPath.maxY.isFinite)
    }

    func testSharedStructuralConnectionsAndRailsUseTheSameIntermediateFrame() {
        let parent = UUID(), child = UUID()
        let from = StructureScene(
            connections: [StructureConnection(parent: parent, child: child,
                points: [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 30, y: 60)],
                kind: .polyline, skeleton: .organization)],
            decorations: [StructureDecoration(owner: parent, kind: .bus,
                points: [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0)])])
        let to = StructureScene(
            connections: [StructureConnection(parent: parent, child: child,
                points: [CGPoint(x: 100, y: 100), CGPoint(x: 160, y: 100), CGPoint(x: 160, y: 160)],
                kind: .polyline, skeleton: .organization)],
            decorations: [StructureDecoration(owner: parent, kind: .bus,
                points: [CGPoint(x: 100, y: 100), CGPoint(x: 160, y: 100)])])
        let tween = CanvasStructureTween(from: from, to: to)
        XCTAssertEqual(tween.value(at: 0), from)
        XCTAssertEqual(tween.value(at: 1), to)
        let middle = tween.value(at: 0.5)
        XCTAssertEqual(middle.connections[0].points.first, CGPoint(x: 50, y: 50))
        XCTAssertEqual(middle.connections[0].points.last, CGPoint(x: 95, y: 110))
        XCTAssertEqual(Array(middle.connections[0].points.prefix(2)), middle.decorations[0].points,
                       "A shared bus and its connection must remain joined during reflow")
    }

    func testChangedStructuralTopologyStillTracksTheSourceEndpoints() {
        let parent = UUID(), child = UUID()
        let source = StructureConnection(parent: parent, child: child,
            points: [.zero, CGPoint(x: 30, y: 0), CGPoint(x: 30, y: 60)],
            kind: .polyline, skeleton: .tree)
        let destination = StructureConnection(parent: parent, child: child,
            points: [CGPoint(x: 100, y: 100), CGPoint(x: 120, y: 90),
                     CGPoint(x: 150, y: 150), CGPoint(x: 160, y: 160)],
            kind: .cubic, skeleton: .mindmap)
        let target = StructureScene(connections: [destination])
        let tween = CanvasStructureTween(from: StructureScene(connections: [source]), to: target)
        let initial = tween.value(at: 0).connections[0]
        XCTAssertEqual(initial.points.first, source.points.first)
        XCTAssertEqual(initial.points.last, source.points.last)
        XCTAssertEqual(initial.kind, .cubic, "New topology is allowed; detached endpoints are not")
        let middle = tween.value(at: 0.5).connections[0]
        XCTAssertEqual(middle.points.first, CGPoint(x: 50, y: 50))
        XCTAssertEqual(middle.points.last, CGPoint(x: 95, y: 110))
        XCTAssertTrue(middle.points.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        XCTAssertEqual(tween.value(at: 1), target)
    }

    /// Exercise the actual scene renderer's retained decorations. A helper-only
    /// interpolation test cannot catch a rail discarded before it is drawn.
    @MainActor func testSharedTreeRailRetiresReversesAndTracksEnteringChildren() async throws {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        XCTAssertEqual(app.activationPolicy(), .prohibited,
                       "The native motion test must be prohibited before constructing any window")
        guard app.activationPolicy() == .prohibited else { return }
        let first = Topic(title: "Define audience")
        let second = Topic(title: "Agree goals")
        let branch = Topic(title: "Discovery", children: [first, second])
        var sheet = Sheet(root: Topic(title: "Project", children: [branch, Topic(title: "Delivery")]))
        sheet.skeleton = .tree
        let store = MindStore(workbook: Workbook(sheets: [sheet]))
        let canvas = MapCanvas(frame: CGRect(x: 0, y: 0, width: 1000, height: 700))
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 1000, height: 700),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        canvas.store = store
        store.select(branch.id)
        canvas.refresh()
        // Never order, activate, make key, run an event loop, or rasterize. This
        // is a hidden geometry contract using the production manual clock.
        defer {
            canvas.setSnapshotMotionSampling(false)
            canvas.store = nil
            window.contentView = nil
            window.close()
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            throw XCTSkip("macOS Reduce Motion is enabled on this host; skipping animated motion sampling contract")
        }
        guard canvas.setSnapshotMotionSampling(true) else {
            XCTFail("Hidden production sampling is unavailable; check Reduce Motion and host attachment")
            return
        }
        typealias Rail = (points: [CGPoint], opacity: Double)
        func rail(_ phase: String) throws -> Rail {
            let matches = canvas.snapshotMotionDecorations().filter {
                $0["owner"] as? String == branch.id.uuidString &&
                    $0["kind"] as? String == "bus" && $0["phase"] as? String == phase
            }
            XCTAssertEqual(matches.count, 1, "The shared tree rail must exist exactly once")
            let record = try XCTUnwrap(matches.first)
            let raw = try XCTUnwrap(record["points"] as? [[Double]])
            XCTAssertEqual(raw.count, 2)
            let points = try raw.map { pair in
                XCTAssertEqual(pair.count, 2)
                let point = CGPoint(x: try XCTUnwrap(pair.first), y: try XCTUnwrap(pair.last))
                XCTAssertTrue(point.x.isFinite && point.y.isFinite)
                return point
            }
            return (points, try XCTUnwrap(record["opacity"] as? Double))
        }
        func span(_ rail: Rail) -> CGFloat {
            guard let first = rail.points.first, let last = rail.points.last else { return 0 }
            return hypot(last.x - first.x, last.y - first.y)
        }
        func assertSame(_ a: Rail, _ b: Rail) {
            XCTAssertEqual(a.points.count, b.points.count)
            for (a, b) in zip(a.points, b.points) {
                XCTAssertEqual(a.x, b.x, accuracy: 0.01)
                XCTAssertEqual(a.y, b.y, accuracy: 0.01)
            }
            XCTAssertEqual(a.opacity, b.opacity, accuracy: 0.000001)
        }
        func sample(_ time: Double) {
            XCTAssertTrue(canvas.sampleSnapshotMotion(at: time))
            XCTAssertFalse(window.isVisible)
            XCTAssertEqual(app.activationPolicy(), .prohibited)
            let state = canvas.snapshotMotionState()
            XCTAssertEqual(state["retiringDecorationBoundsFinite"], 1)
            XCTAssertEqual(state["activeRetiringDecorationOverlap"], 0)
            XCTAssertEqual(state["displayLinkRunning"], 0)
        }
        func assertAttached(_ rail: Rail) throws {
            let frames = canvas.snapshotTopicFrames()
            let children = try [first.id, second.id].map { try XCTUnwrap(frames[$0]) }
            let childEnd = try XCTUnwrap(children.map(\.midY).max())
            let railEnd = try XCTUnwrap(rail.points.map(\.y).max())
            XCTAssertGreaterThan(span(rail), 0)
            XCTAssertEqual(railEnd, childEnd, accuracy: 0.5,
                           "A new rail must stop at the currently presented child, not its final position")
        }

        let original = try rail("active")
        XCTAssertGreaterThan(span(original), 0)
        store.toggleCollapse()
        sample(0)
        assertSame(try rail("retiring"), original)
        sample(0.12)
        let retiring = try rail("retiring")
        XCTAssertGreaterThan(retiring.opacity, 0)
        XCTAssertLessThan(retiring.opacity, original.opacity)
        XCTAssertGreaterThan(span(retiring), 0)
        XCTAssertLessThan(span(retiring), span(original))

        // A reversal starts from the rail already presented, including alpha.
        store.toggleCollapse()
        sample(0.12)
        assertSame(try rail("active"), retiring)
        sample(0.6)
        XCTAssertEqual(try rail("active").opacity, 1, accuracy: 0.000001)
        store.toggleCollapse()
        sample(0.6)
        sample(1.2)
        XCTAssertEqual(canvas.snapshotMotionState()["retiringDecorationCount"], 0)
        XCTAssertFalse(canvas.snapshotMotionDecorations().contains {
            $0["owner"] as? String == branch.id.uuidString && $0["kind"] as? String == "bus"
        })

        store.toggleCollapse()
        sample(1.2)
        XCTAssertEqual(try rail("active").opacity, 0, accuracy: 0.000001)
        sample(1.32)
        let entering = try rail("active")
        XCTAssertGreaterThan(entering.opacity, 0)
        XCTAssertLessThan(entering.opacity, 1)
        try assertAttached(entering)
        sample(1.8)
        let complete = try rail("active")
        XCTAssertEqual(complete.opacity, 1, accuracy: 0.000001)
        try assertAttached(complete)
    }

    /// The oracle is a separately mounted, never-animated scene with the final
    /// model. It cannot inherit the interrupted canvas's retained target caches.
    @MainActor func testRetargetedTerminalMatchesIndependentImmediateScene() async throws {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        XCTAssertEqual(app.activationPolicy(), .prohibited)
        guard app.activationPolicy() == .prohibited else { return }

        var labelled = Topic(title: "Initial guide")
        labelled.labels = ["Planning guide with a label that wraps at a narrower topic width"]
        labelled.callout = "Initial detail"
        let kept = Topic(title: "Keep")
        let removed = Topic(title: "Remove after retarget")
        let branch = Topic(title: "Planning", children: [labelled, kept, removed])
        let delivery = Topic(title: "Delivery", children: [Topic(title: "Review"), Topic(title: "Publish")])
        var initial = Sheet(root: Topic(title: "Terminal oracle", children: [branch, delivery]))
        initial.skeleton = .right
        initial.boundaries = [Boundary(topics: [labelled.id, kept.id], title: "Initial group")]
        initial.summaries = [Summary(topics: [labelled.id, kept.id], title: "Initial outcome")]

        let transient = Topic(title: "Only the interrupted destination contains this topic")
        var intermediate = initial
        intermediate.skeleton = .organization
        intermediate.root.children[0].children[0].title = "A deliberately much wider planning guide before interruption"
        intermediate.root.children[0].children.append(transient)

        let inserted = Topic(title: "Final child")
        var target = initial
        target.skeleton = .tree
        target.root.children[0].children[0].title = "Final"
        target.root.children[0].children[0].callout = "Final detail with enough text to change the bubble geometry"
        target.root.children[0].children.removeLast()
        target.root.children[0].children.append(inserted)
        target.boundaries[0].title = "Final planning group with a wider label"
        target.summaries[0].title = "Final independently placed outcome"

        func host(_ sheet: Sheet) -> (MindStore, MapCanvas, NSWindow) {
            let store = MindStore(workbook: Workbook(sheets: [sheet]))
            let canvas = MapCanvas(frame: CGRect(x: 0, y: 0, width: 1000, height: 700))
            let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 1000, height: 700),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            canvas.store = store
            canvas.refresh()
            return (store, canvas, window)
        }
        let (store, canvas, window) = host(initial)
        let (referenceStore, reference, referenceWindow) = host(target)
        defer {
            for (canvas, window) in [(canvas, window), (reference, referenceWindow)] {
                canvas.setSnapshotMotionSampling(false)
                canvas.store = nil
                window.contentView = nil
                window.close()
            }
        }
        XCTAssertEqual(referenceStore.sheet, target)
        XCTAssertEqual(reference.snapshotMotionState()["manualSampling"], 0)
        XCTAssertEqual(reference.snapshotMotionState()["layoutAnimating"], 0)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            throw XCTSkip("macOS Reduce Motion is enabled on this host; skipping animated motion sampling contract")
        }
        guard canvas.setSnapshotMotionSampling(true) else {
            XCTFail("Hidden production sampling is unavailable; no visible-window fallback is allowed")
            return
        }

        typealias ViewTransform = (scale: CGFloat, x: CGFloat, y: CGFloat)
        func transform(_ view: MapCanvas) throws -> ViewTransform {
            let state = view.snapshotMotionState()
            let scale = CGFloat(try XCTUnwrap(state["presentationScale"]))
            let x = CGFloat(try XCTUnwrap(state["cameraTranslationX"]))
            let y = CGFloat(try XCTUnwrap(state["cameraTranslationY"]))
            XCTAssertTrue(scale.isFinite && scale > 0 && x.isFinite && y.isFinite)
            return (scale, x, y)
        }
        func world(_ rect: CGRect, _ t: ViewTransform) -> CGRect {
            CGRect(x: (rect.minX - t.x) / t.scale, y: (rect.minY - t.y) / t.scale,
                   width: rect.width / t.scale, height: rect.height / t.scale)
        }
        func assertRect(_ actual: CGRect, _ expected: CGRect) {
            XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.000001)
            XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.000001)
            XCTAssertEqual(actual.width, expected.width, accuracy: 0.000001)
            XCTAssertEqual(actual.height, expected.height, accuracy: 0.000001)
        }
        func assertFrames(_ actual: [UUID: CGRect], _ expected: [UUID: CGRect],
                          _ a: ViewTransform, _ b: ViewTransform) throws {
            XCTAssertEqual(Set(actual.keys), Set(expected.keys))
            for (id, rect) in expected {
                assertRect(world(try XCTUnwrap(actual[id]), a), world(rect, b))
            }
        }
        func decorationRecords(_ view: MapCanvas) throws -> [String: [String: Any]] {
            var result: [String: [String: Any]] = [:]
            for record in view.snapshotMotionDecorations() {
                let owner = try XCTUnwrap(record["owner"] as? String)
                let kind = try XCTUnwrap(record["kind"] as? String)
                let key = owner + "/" + kind
                XCTAssertNil(result[key], "This tree fixture has one shared decoration per owner and kind")
                XCTAssertEqual(record["phase"] as? String, "active")
                XCTAssertEqual(try XCTUnwrap(record["opacity"] as? Double), 1, accuracy: 0.000001)
                result[key] = record
            }
            return result
        }
        func assertIndependentEndpoint() throws {
            let a = try transform(canvas), b = try transform(reference)
            try assertFrames(canvas.snapshotTopicFrames(), reference.snapshotTopicFrames(), a, b)
            let actualAnnotations = canvas.snapshotAnnotationFrames()
            let expectedAnnotations = reference.snapshotAnnotationFrames()
            XCTAssertEqual(Set(actualAnnotations.keys), Set(expectedAnnotations.keys))
            for kind in ["callouts", "boundaryLabels", "summaryLabels"] {
                let expected = try XCTUnwrap(expectedAnnotations[kind])
                XCTAssertFalse(expected.isEmpty, "The independent oracle must exercise " + kind)
                try assertFrames(try XCTUnwrap(actualAnnotations[kind]), expected, a, b)
            }
            let actual = try decorationRecords(canvas), expected = try decorationRecords(reference)
            XCTAssertFalse(expected.isEmpty, "Tree rails must be part of the endpoint oracle")
            XCTAssertEqual(Set(actual.keys), Set(expected.keys))
            for (key, targetRecord) in expected {
                let actualRecord = try XCTUnwrap(actual[key])
                let p = try XCTUnwrap(actualRecord["points"] as? [[Double]])
                let q = try XCTUnwrap(targetRecord["points"] as? [[Double]])
                XCTAssertEqual(p.count, q.count)
                for (p, q) in zip(p, q) {
                    XCTAssertEqual(p.count, 2)
                    XCTAssertEqual(q.count, 2)
                    guard p.count == 2, q.count == 2 else { continue }
                    XCTAssertEqual((CGFloat(p[0]) - a.x) / a.scale,
                                   (CGFloat(q[0]) - b.x) / b.scale, accuracy: 0.000001)
                    XCTAssertEqual((CGFloat(p[1]) - a.y) / a.scale,
                                   (CGFloat(q[1]) - b.y) / b.scale, accuracy: 0.000001)
                }
                let pRect = actualRecord["rect"] as? [Double]
                let qRect = targetRecord["rect"] as? [Double]
                XCTAssertEqual(pRect == nil, qRect == nil)
                if let pRect, let qRect {
                    XCTAssertEqual(pRect.count, 4)
                    XCTAssertEqual(qRect.count, 4)
                    guard pRect.count == 4, qRect.count == 4 else { continue }
                    assertRect(world(CGRect(x: pRect[0], y: pRect[1], width: pRect[2], height: pRect[3]), a),
                               world(CGRect(x: qRect[0], y: qRect[1], width: qRect[2], height: qRect[3]), b))
                }
            }
        }
        func sample(_ time: Double) {
            XCTAssertTrue(canvas.sampleSnapshotMotion(at: time))
            XCTAssertFalse(window.isVisible)
            XCTAssertFalse(referenceWindow.isVisible)
            XCTAssertEqual(app.activationPolicy(), .prohibited)
            XCTAssertEqual(canvas.snapshotMotionState()["displayLinkRunning"], 0)
            XCTAssertEqual(reference.snapshotMotionState()["layoutAnimating"], 0)
        }

        store.modifySheet { $0 = intermediate }
        sample(0)
        sample(0.12)
        XCTAssertEqual(canvas.snapshotMotionState()["layoutAnimating"], 1)
        let intermediateWidth = world(try XCTUnwrap(canvas.snapshotTopicFrames()[labelled.id]),
                                      try transform(canvas)).width
        store.modifySheet { $0 = target }
        store.select(labelled.id)
        store.query = "Final"
        sample(0.12)
        XCTAssertEqual(canvas.snapshotMotionState()["layoutAnimating"], 1,
                       "The second destination must interrupt a genuinely active first transition")
        sample(0.26)
        let retargeted = canvas.snapshotMotionState()
        XCTAssertEqual(retargeted["layoutAnimating"], 1)
        XCTAssertGreaterThan(try XCTUnwrap(retargeted["enteringNodeCount"]), 0)
        XCTAssertGreaterThan(try XCTUnwrap(retargeted["retiringNodeCount"]), 0)
        sample(0.8)
        let terminal = canvas.snapshotMotionState()
        for key in ["layoutAnimating", "layoutDuration", "enteringNodeCount", "enteringEdgeCount",
                    "enteringDecorationCount", "retiringNodeCount", "retiringEdgeCount", "retiringDecorationCount"] {
            XCTAssertEqual(terminal[key], 0, "Terminal residue: " + key)
        }
        XCTAssertEqual(store.sheet, target)
        XCTAssertEqual(store.selection, [labelled.id])
        XCTAssertEqual(store.query, "Final")
        XCTAssertNil(canvas.snapshotTopicFrames()[transient.id])
        XCTAssertNil(canvas.snapshotTopicFrames()[removed.id])
        let targetWidth = world(try XCTUnwrap(reference.snapshotTopicFrames()[labelled.id]),
                                try transform(reference)).width
        XCTAssertNotEqual(intermediateWidth, targetWidth, "The labelled fixture must change width across retarget")
        try assertIndependentEndpoint()
        canvas.refresh()
        canvas.settleAnimations()
        try assertIndependentEndpoint()
    }

    /// Observe actual detailed-edge submissions while current and destination
    /// geometry disagree about viewport visibility, then compare terminal pixels
    /// with an independent scene that never used the animation caches.
    @MainActor func testMovingDetailedEdgeCullsCurrentGeometryAndRestoresAfterRetarget() async throws {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        XCTAssertEqual(app.activationPolicy(), .prohibited)
        guard app.activationPolicy() == .prohibited else { return }

        var child = Topic(title: "Edge child")
        child.position = CGPoint(x: 240, y: 0)
        child.style.lineWidth = 6
        child.style.tapered = true
        var root = Topic(title: "Edge root", children: [child])
        root.position = CGPoint(x: -240, y: 0)
        var initial = Sheet(root: root)
        initial.skeleton = .right
        initial.options.freePosition = true
        initial.options.background = "#FFFFFF"
        var outside = initial
        outside.root.position = CGPoint(x: -240, y: 1200)
        outside.root.children[0].position = CGPoint(x: 240, y: 1200)
        var final = initial
        final.root.position = CGPoint(x: -240, y: -120)
        final.root.children[0].position = CGPoint(x: 240, y: -120)

        func host() -> (MindStore, MapCanvas, NSWindow) {
            let store = MindStore(workbook: Workbook(sheets: [initial]))
            let canvas = MapCanvas(frame: CGRect(x: 0, y: 0, width: 1000, height: 700))
            canvas.appearance = NSAppearance(named: .aqua)
            let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 1000, height: 700),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            canvas.store = store
            canvas.refresh()
            store.zoom = 1
            canvas.refresh()
            canvas.settleAnimations()
            return (store, canvas, window)
        }
        let (store, canvas, window) = host()
        let (referenceStore, reference, referenceWindow) = host()
        defer {
            for (view, hostWindow) in [(canvas, window), (reference, referenceWindow)] {
                view.setSnapshotMotionSampling(false)
                view.store = nil
                hostWindow.contentView = nil
                hostWindow.close()
            }
        }
        let fitRequest = store.fitRequest
        let referenceFitRequest = referenceStore.fitRequest
        let initialCamera = canvas.snapshotMotionState()
        let cameraX = try XCTUnwrap(initialCamera["cameraTranslationX"])
        let cameraY = try XCTUnwrap(initialCamera["cameraTranslationY"])

        func assertCamera(_ view: MapCanvas) throws {
            let state = view.snapshotMotionState()
            XCTAssertEqual(try XCTUnwrap(state["presentationScale"]), 1, accuracy: 0.000000001)
            XCTAssertEqual(try XCTUnwrap(state["cameraTranslationX"]), cameraX, accuracy: 0.000000001)
            XCTAssertEqual(try XCTUnwrap(state["cameraTranslationY"]), cameraY, accuracy: 0.000000001)
            XCTAssertEqual(state["cameraAnimating"], 0, "This fixture must not auto-fit into overview")
            XCTAssertEqual(state["displayLinkRunning"], 0)
            XCTAssertEqual(store.fitRequest, fitRequest)
            XCTAssertEqual(referenceStore.fitRequest, referenceFitRequest)
            XCTAssertFalse(window.isVisible)
            XCTAssertFalse(referenceWindow.isVisible)
            XCTAssertEqual(app.activationPolicy(), .prohibited)
        }
        func assertPosition(_ view: MapCanvas, visible: Bool) throws {
            let frames = view.snapshotTopicFrames()
            let a = try XCTUnwrap(frames[root.id]), b = try XCTUnwrap(frames[child.id])
            XCTAssertEqual(a.midY, b.midY, accuracy: 0.000001,
                           "The isolated branch must remain horizontal")
            XCTAssertGreaterThan(b.minX - a.maxX, 104, "The pixel oracle needs a node-free edge gap")
            if visible {
                let interior = view.bounds.insetBy(dx: 64, dy: 64)
                XCTAssertTrue(interior.contains(a) && interior.contains(b),
                              "Observed endpoints must be safely inside the actual detailed viewport")
            } else {
                XCTAssertGreaterThan(min(a.minY, b.minY), view.bounds.maxY + 96,
                                     "Current geometry must lie beyond the renderer's paint margin")
            }
        }
        func draw(_ view: MapCanvas, expectedEdges: Double) throws -> [String: Double] {
            try assertCamera(view)
            let before = view.snapshotMotionState()
            let result = view.snapshotRenderBenchmark(frames: 1, scale: 2, currentFrameOnly: true)
            XCTAssertEqual(result["failureCode"], 0)
            XCTAssertEqual(result["currentFrameOnly"], 1)
            XCTAssertEqual(result["totalMeasuredFrames"], 1)
            XCTAssertEqual(result["warmupFramesPerScenario"], 0)
            XCTAssertEqual(result["backingScale"], 2)
            XCTAssertEqual(result["zoom"], 1)
            XCTAssertEqual(result["batchedNodeCount"], 0)
            XCTAssertEqual(result["totalEdgeCount"], 1)
            XCTAssertEqual(result["drawnEdgeCount"], expectedEdges,
                           "Actual production submissions must follow the current edge, not cached endpoint bounds")
            let after = view.snapshotMotionState()
            for key in ["presentationScale", "cameraTranslationX", "cameraTranslationY", "layoutAnimating"] {
                XCTAssertEqual(before[key], after[key], "Drawing must not alter " + key)
            }
            if before["manualSampling"] == 1 {
                XCTAssertEqual(before["sampleTime"], after["sampleTime"])
            }
            return result
        }
        func sample(_ time: Double) throws {
            XCTAssertTrue(canvas.sampleSnapshotMotion(at: time))
            try assertCamera(canvas)
        }
        func edgePixels(_ view: MapCanvas, in crop: CGRect) throws -> Data {
            let scale: CGFloat = 2
            let width = Int(crop.width * scale), height = Int(crop.height * scale)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bitmapFormat: [], bytesPerRow: width * 4, bitsPerPixel: 32))
            let pixels = try XCTUnwrap(bitmap.bitmapData)
            let context = try XCTUnwrap(CGContext(
                data: UnsafeMutableRawPointer(pixels), width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: bitmap.bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            defer {
                NSGraphicsContext.current = previous
                withExtendedLifetime(bitmap) {}
            }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            context.translateBy(x: -crop.minX, y: -crop.minY)
            context.clip(to: crop)
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.draw(crop)
                context.flush()
            }
            return Data(bytes: pixels, count: bitmap.bytesPerRow * height)
        }

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            throw XCTSkip("macOS Reduce Motion is enabled on this host; skipping animated motion sampling contract")
        }
        guard canvas.setSnapshotMotionSampling(true) else {
            XCTFail("Hidden production sampling is unavailable; no visible-window fallback is allowed")
            return
        }
        XCTAssertEqual(reference.snapshotMotionState()["manualSampling"], 0)
        try assertPosition(canvas, visible: true)
        _ = try draw(canvas, expectedEdges: 1)

        // The independent destination is outside, while the animated source and
        // early current frame remain visible in exactly the same camera.
        referenceStore.modifySheet { $0 = outside }
        reference.refresh()
        try assertPosition(reference, visible: false)
        _ = try draw(reference, expectedEdges: 0)
        store.modifySheet { $0 = outside }
        try sample(0)
        let firstDuration = try XCTUnwrap(canvas.snapshotMotionState()["layoutDuration"])
        XCTAssertGreaterThan(firstDuration, 0)
        XCTAssertEqual(canvas.snapshotMotionState()["layoutAnimating"], 1)
        try assertPosition(canvas, visible: true)
        _ = try draw(canvas, expectedEdges: 1)
        try sample(firstDuration * 0.08)
        try assertPosition(canvas, visible: true)
        _ = try draw(canvas, expectedEdges: 1)

        let interruptionTime = firstDuration * 0.60
        try sample(interruptionTime)
        XCTAssertEqual(canvas.snapshotMotionState()["layoutAnimating"], 1)
        try assertPosition(canvas, visible: false)
        let outsideDraw = try draw(canvas, expectedEdges: 0)
        XCTAssertEqual(outsideDraw["coarseEdgeCandidateCount"], 1,
                       "The motion envelope must still cover the original visible source")
        XCTAssertEqual(outsideDraw["edgeMaterializationsDuringBenchmark"], 0,
                       "An offscreen current hull must not materialize a styled path")
        let presentedOutside = canvas.snapshotTopicFrames()

        referenceStore.modifySheet { $0 = final }
        reference.refresh()
        XCTAssertEqual(reference.snapshotMotionState()["layoutAnimating"], 0)
        try assertPosition(reference, visible: true)
        let expectedDraw = try draw(reference, expectedEdges: 1)
        store.modifySheet { $0 = final }
        try sample(interruptionTime)
        XCTAssertEqual(canvas.snapshotTopicFrames(), presentedOutside,
                       "Retargeting must begin at the already-presented outside geometry")
        try assertPosition(canvas, visible: false)
        let interruptedDraw = try draw(canvas, expectedEdges: 0)
        XCTAssertEqual(interruptedDraw["coarseEdgeCandidateCount"], 1)
        XCTAssertEqual(interruptedDraw["edgeMaterializationsDuringBenchmark"], 0)
        let secondDuration = try XCTUnwrap(canvas.snapshotMotionState()["layoutDuration"])
        XCTAssertGreaterThan(secondDuration, 0)
        try sample(interruptionTime + secondDuration * 0.5)
        XCTAssertEqual(canvas.snapshotMotionState()["layoutAnimating"], 1)
        try assertPosition(canvas, visible: true)
        _ = try draw(canvas, expectedEdges: 1)

        try sample(interruptionTime + secondDuration + 0.05)
        for key in ["layoutAnimating", "layoutDuration", "enteringEdgeCount", "retiringEdgeCount",
                    "activeRetiringEdgeOverlap"] {
            XCTAssertEqual(canvas.snapshotMotionState()[key], 0, "Terminal residue: " + key)
        }
        try assertPosition(canvas, visible: true)
        let terminalDraw = try draw(canvas, expectedEdges: 1)
        for key in ["totalEdgeCount", "coarseEdgeCandidateCount", "drawnEdgeCount",
                    "refinedEdgeCount", "edgeCullRectangleCount"] {
            XCTAssertEqual(terminalDraw[key], expectedDraw[key], "Independent terminal edge metadata: " + key)
        }
        XCTAssertEqual(canvas.snapshotTopicFrames(), reference.snapshotTopicFrames())
        XCTAssertEqual(store.sheet, referenceStore.sheet)
        let finalFrames = reference.snapshotTopicFrames()
        let a = try XCTUnwrap(finalFrames[root.id]), b = try XCTUnwrap(finalFrames[child.id])
        let crop = CGRect(x: floor((a.maxX + b.minX) / 2 - 40), y: floor(a.midY - 12),
                          width: 80, height: 24)
        XCTAssertTrue(canvas.bounds.contains(crop))
        let expectedPixels = try edgePixels(reference, in: crop)
        let bytes = [UInt8](expectedPixels)
        var colors: Set<UInt32> = []
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            XCTAssertEqual(bytes[offset + 3], 255)
            colors.insert((UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16) |
                          (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3]))
        }
        XCTAssertGreaterThan(colors.count, 1, "The independent edge-gap raster must contain actual branch ink")
        XCTAssertEqual(try edgePixels(canvas, in: crop), expectedPixels,
                       "Terminal styled-edge pixels must match the independently rendered immediate target")
        canvas.refresh()
        canvas.settleAnimations()
        try assertCamera(canvas)
        XCTAssertEqual(try edgePixels(canvas, in: crop), expectedPixels,
                       "A repeated settle must not resurrect stale bounds or styled-path geometry")
    }

    func testInvalidTweenProgressSettlesToExactTarget() {
        let id = UUID()
        let source = LayoutResult(frames: [id: CGRect(x: -50, y: 40, width: 100, height: 50)], edges: [])
        let target = LayoutResult(frames: [id: CGRect(x: 200, y: -100, width: 160, height: 60)], edges: [])
        let tween = CanvasLayoutTween(from: source, to: target)
        XCTAssertEqual(tween.value(at: .nan).frames, target.frames)
        XCTAssertEqual(tween.value(at: .infinity).frames, target.frames)
        XCTAssertEqual(tween.value(at: -1).frames, source.frames)
        XCTAssertEqual(tween.value(at: 2).frames, target.frames)
    }
}
