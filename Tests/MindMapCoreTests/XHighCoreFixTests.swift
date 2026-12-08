import XCTest
import Foundation
import CoreGraphics
@testable import MindMapCore

final class XHighCoreFixTests: XCTestCase {

    // MARK: - Model.swift

    func testTopicStyleBranchDashCodableAndIndependence() throws {
        // Backward compatibility: older JSON lacking `branchDash` decodes cleanly as nil.
        let legacyJSON = """
        {
          "shape": "rounded",
          "lineWidth": 2,
          "lineStyle": "curve",
          "tapered": false,
          "handDrawn": false,
          "borderDash": "dotted"
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(TopicStyle.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.borderDash, "dotted")
        XCTAssertNil(decodedLegacy.branchDash)

        // Round-trip with distinct borderDash and branchDash.
        var style = TopicStyle()
        style.borderDash = "solid"
        style.branchDash = "dashed"
        let data = try JSONEncoder().encode(style)
        let roundTripped = try JSONDecoder().decode(TopicStyle.self, from: data)
        XCTAssertEqual(roundTripped.borderDash, "solid")
        XCTAssertEqual(roundTripped.branchDash, "dashed")
    }

    func testSkeletonSupportsTaperedBranches() {
        let tapered: Set<Skeleton> = [
            .mindmap, .clockwise, .counterclockwise, .left, .right,
            .logic, .logicLeft, .fishboneLeft, .fishboneRight
        ]
        for skeleton in Skeleton.allCases {
            XCTAssertEqual(
                skeleton.supportsTaperedBranches,
                tapered.contains(skeleton),
                "Unexpected supportsTaperedBranches for \(skeleton)"
            )
        }
    }

    func testBoundaryAndSummaryCanonicalShapes() {
        XCTAssertEqual(Boundary.canonicalShape("rect"), "rectangle")
        XCTAssertEqual(Boundary.canonicalShape("rectangle"), "rectangle")
        XCTAssertEqual(Boundary.canonicalShape("roundedRect"), "rounded")
        XCTAssertEqual(Boundary.canonicalShape("rounded"), "rounded")
        XCTAssertEqual(Boundary.canonicalShape("tension"), "tension")
        XCTAssertNil(Boundary.canonicalShape("   "))
        XCTAssertNil(Boundary.canonicalShape(nil))

        XCTAssertEqual(Summary.canonicalBraceShape("curly"), "curly")
        XCTAssertEqual(Summary.canonicalBraceShape("square"), "square")
        XCTAssertEqual(Summary.canonicalBraceShape("round"), "round")
        XCTAssertEqual(Summary.canonicalBraceShape("angled"), "angled")
        XCTAssertEqual(Summary.canonicalBraceShape("angle"), "angled")
        XCTAssertNil(Summary.canonicalBraceShape(""))
        XCTAssertNil(Summary.canonicalBraceShape(nil))
    }

    // MARK: - Store.swift

    @MainActor
    func testAddTaskInitializesZeroProgressWhileToggleToggles() throws {
        let store = MindStore(workbook: .blankMindMap())
        let targetID = try XCTUnwrap(store.sheet.root.children.first?.id)
        store.select(targetID)

        XCTAssertTrue(store.addTask())
        XCTAssertEqual(store.sheet.find(targetID)?.task?.progress, 0)

        // Calling addTask again preserves existing progress.
        store.setTaskProgress(50, for: targetID)
        XCTAssertFalse(store.addTask())
        XCTAssertEqual(store.sheet.find(targetID)?.task?.progress, 50)

        // toggleTaskCompletion still toggles 0 <-> 100 cleanly.
        XCTAssertTrue(store.toggleTaskCompletion(id: targetID))
        XCTAssertEqual(store.sheet.find(targetID)?.task?.progress, 100)
        XCTAssertTrue(store.toggleTaskCompletion(id: targetID))
        XCTAssertEqual(store.sheet.find(targetID)?.task?.progress, 0)
    }

    @MainActor
    func testTopicCreationClearsSelectedAnnotationAndInteractiveRelationshipClearsTopicSelection() throws {
        let store = MindStore(workbook: .blankMindMap())
        let a = store.sheet.root.children[0].id
        let b = store.sheet.root.children[1].id

        store.beginInteractiveRelationship(from: a)
        let relID = try XCTUnwrap(store.completeInteractiveRelationship(to: b))
        XCTAssertEqual(store.selectedAnnotation, .relationship(relID))
        XCTAssertTrue(store.selection.isEmpty, "Interactive relationship must not leave dual topic selection")

        // Adding child/sibling/parent/floating clears selectedAnnotation.
        let childID = store.addChild(to: a, title: "Child", edit: false)
        XCTAssertNil(store.selectedAnnotation)
        XCTAssertEqual(store.selection, [childID])

        store.selectAnnotation(.relationship(relID))
        let sibID = store.addSibling(title: "Sibling", edit: false)
        XCTAssertNil(store.selectedAnnotation)
        XCTAssertEqual(store.selection, [sibID])

        store.selectAnnotation(.relationship(relID))
        store.addParent()
        XCTAssertNil(store.selectedAnnotation)

        store.selectAnnotation(.relationship(relID))
        store.addFloating(at: CGPoint(x: 100, y: 100), title: "Float")
        XCTAssertNil(store.selectedAnnotation)
    }

    @MainActor
    func testSubtreeScopedExpandAndCollapse() throws {
        let leafA = Topic(title: "Leaf A")
        let subA = Topic(title: "Sub A", children: [leafA])
        let branchA = Topic(title: "Branch A", children: [subA])
        let leafB = Topic(title: "Leaf B")
        var branchB = Topic(title: "Branch B", children: [leafB])
        branchB.collapsed = false
        let root = Topic(title: "Root", children: [branchA, branchB])
        let store = MindStore(workbook: Workbook(sheets: [Sheet(root: root)]))

        store.collapseSubtree(of: branchA.id)
        XCTAssertTrue(store.sheet.find(branchA.id)?.collapsed == true)
        XCTAssertTrue(store.sheet.find(subA.id)?.collapsed == true)
        XCTAssertFalse(store.sheet.find(branchB.id)?.collapsed == true, "Unrelated branch must not be collapsed")

        store.expandSubtree(of: branchA.id)
        XCTAssertFalse(store.sheet.find(branchA.id)?.collapsed == true)
        XCTAssertFalse(store.sheet.find(subA.id)?.collapsed == true)
    }

    @MainActor
    func testNavigateToTopicCrossSheetAndExpandsAncestors() throws {
        var deepLeaf = Topic(title: "Deep Target")
        deepLeaf.foreignID = "native-deep-1"
        var mid = Topic(title: "Mid", children: [deepLeaf])
        mid.collapsed = true
        var branch = Topic(title: "Branch", children: [mid])
        branch.collapsed = true
        let sheet2 = Sheet(title: "Sheet 2", root: Topic(title: "Root 2", children: [branch]))
        let sheet1 = Sheet.blankMindMap(title: "Sheet 1")
        let store = MindStore(workbook: Workbook(sheets: [sheet1, sheet2]))
        XCTAssertEqual(store.sheetIndex, 0)

        XCTAssertTrue(store.navigateToTopic(id: deepLeaf.id))
        XCTAssertEqual(store.sheetIndex, 1)
        XCTAssertEqual(store.selection, [deepLeaf.id])
        XCTAssertNil(store.selectedAnnotation)
        XCTAssertEqual(store.sheet.find(branch.id)?.collapsed, false)
        XCTAssertEqual(store.sheet.find(mid.id)?.collapsed, false)

        // Also supports foreignID reference.
        store.switchSheet(0)
        XCTAssertTrue(store.navigateToTopic(reference: "native-deep-1"))
        XCTAssertEqual(store.sheetIndex, 1)
        XCTAssertEqual(store.selection, [deepLeaf.id])

        // Unknown ID returns false.
        XCTAssertFalse(store.navigateToTopic(id: UUID()))
    }

    @MainActor
    func testUserDefaultsHonoredInBlankMindMapAndAddSheet() {
        let defaults = UserDefaults.standard
        let oldSkel = defaults.object(forKey: "aexus.defaultSkeleton")
        let oldFont = defaults.object(forKey: "aexus.defaultGlobalFont")
        let oldTapered = defaults.object(forKey: "aexus.defaultTapered")
        defer {
            if let oldSkel { defaults.set(oldSkel, forKey: "aexus.defaultSkeleton") }
            else { defaults.removeObject(forKey: "aexus.defaultSkeleton") }
            if let oldFont { defaults.set(oldFont, forKey: "aexus.defaultGlobalFont") }
            else { defaults.removeObject(forKey: "aexus.defaultGlobalFont") }
            if let oldTapered { defaults.set(oldTapered, forKey: "aexus.defaultTapered") }
            else { defaults.removeObject(forKey: "aexus.defaultTapered") }
        }

        defaults.set(Skeleton.logic.rawValue, forKey: "aexus.defaultSkeleton")
        defaults.set("Avenir Next", forKey: "aexus.defaultGlobalFont")
        defaults.set(false, forKey: "aexus.defaultTapered")

        let sheet = Sheet.blankMindMap()
        XCTAssertEqual(sheet.skeleton, .logic)
        XCTAssertEqual(sheet.globalFont, "Avenir Next")
        XCTAssertEqual(sheet.taperedDefault, false)

        let store = MindStore(workbook: .blankMindMap())
        store.addSheet()
        XCTAssertEqual(store.sheet.skeleton, .logic)
        XCTAssertEqual(store.sheet.globalFont, "Avenir Next")
        XCTAssertEqual(store.sheet.taperedDefault, false)
    }

    // MARK: - Layout, TopicMedia, StructureGeometry, AnnotationLayout

    func testFormatNumberAcceptsInspectorValuesAndAliases() {
        XCTAssertEqual(MindLayout.formatNumber(0, depth: 1, style: "A.a"), "A")
        XCTAssertEqual(MindLayout.formatNumber(1, depth: 2, style: "A.a"), "b")
        XCTAssertEqual(MindLayout.formatNumber(0, depth: 1, style: "alpha"), "A")

        XCTAssertEqual(MindLayout.formatNumber(3, depth: 1, style: "I.i"), "IV")
        XCTAssertEqual(MindLayout.formatNumber(3, depth: 2, style: "I.i"), "iv")
        XCTAssertEqual(MindLayout.formatNumber(8, depth: 1, style: "roman"), "IX")

        XCTAssertEqual(MindLayout.formatNumber(2, depth: 1, style: "1.1"), "3")
        XCTAssertEqual(MindLayout.formatNumber(2, depth: 1, style: "decimal"), "3")
        XCTAssertEqual(MindLayout.formatNumber(2, depth: 1, style: nil), "3")
        XCTAssertEqual(MindLayout.formatNumber(2, depth: 1, style: "none"), "")
    }

    func testNonTopImagePlacementDisjointRects() throws {
        for placement in ["top", "bottom", "left", "right"] {
            var topic = Topic(title: "Topic With Image")
            topic.image = Data([1, 2, 3])
            topic.imagePlacement = placement
            topic.extras["image"] = .object(["width": .number(100), "height": .number(60)])
            let layout = MindLayout.compute(Sheet(root: topic))
            let frame = try XCTUnwrap(layout.frames[topic.id])
            let inner = frame.insetBy(dx: 8, dy: 8)
            let pair = topic.imageAndContentRects(in: inner)
            let imageRect = try XCTUnwrap(pair.image)
            let contentRect = pair.content
            XCTAssertTrue(contentRect.width > 0 && contentRect.height > 0, "Empty content rect for \(placement)")
            let overlap = imageRect.intersection(contentRect)
            XCTAssertTrue(overlap.isNull || overlap.width <= 0.001 || overlap.height <= 0.001,
                          "Image and text overlap for placement \(placement): \(overlap)")
        }
    }

    func testBraceMapGeneratesSmoothCurlyBrace() throws {
        for skeleton in [Skeleton.bracket, .bracketLeft] {
            var sheet = Sheet(root: Topic(title: "Root", children: [
                Topic(title: "Child 1"), Topic(title: "Child 2"), Topic(title: "Child 3")
            ]))
            sheet.skeleton = skeleton
            let layout = MindLayout.compute(sheet)
            let scene = StructureGeometry.compute(sheet, layout: layout)
            let brace = try XCTUnwrap(scene.decorations.first { $0.kind == .bracket })
            XCTAssertGreaterThanOrEqual(brace.points.count, 25, "Expected smooth cubic-Bezier sampled brace points")
        }
    }

    func testTreeTableSuppressesInternalStubConnectors() throws {
        for skeleton in [Skeleton.treeTable, .treeTableVertical] {
            var sheet = Sheet(root: Topic(title: "Root", children: [
                Topic(title: "Row 1", children: [Topic(title: "Leaf 1")]),
                Topic(title: "Row 2", children: [Topic(title: "Leaf 2")])
            ]))
            sheet.skeleton = skeleton
            let layout = MindLayout.compute(sheet)
            let scene = StructureGeometry.compute(sheet, layout: layout)
            XCTAssertFalse(scene.connections.isEmpty)
            for conn in scene.connections {
                XCTAssertTrue(conn.suppressesStroke, "Tree Table internal stub should be suppressed for \(skeleton)")
                XCTAssertTrue(conn.path.isEmpty, "Suppressed Tree Table connector path must be empty")
            }
            for topic in sheet.allTopics {
                XCTAssertTrue(layout.isInsideTreeTable(topic.id))
            }
        }
    }

    func testCalloutOffsetAppliedOnceCanonically() throws {
        var child = Topic(title: "Node")
        child.callout = "Note"
        child.calloutOffset = CGPoint(x: 42, y: -30)
        let sheet = Sheet(root: Topic(title: "Root", children: [child]))
        let layout = MindLayout.compute(sheet)
        let frame = try XCTUnwrap(layout.frames[child.id])
        let placements = AnnotationLayout.compute(sheet, layout: layout)
        let calloutRect = try XCTUnwrap(placements.callouts[child.id])
        XCTAssertEqual(calloutRect.midX, frame.midX + 42, accuracy: 0.01)
        XCTAssertEqual(calloutRect.midY, frame.midY - 30, accuracy: 0.01)
    }

    func testFocusModeIsolatesSubtreeLayoutAndGeometry() throws {
        let leafA = Topic(title: "Leaf A")
        let branchA = Topic(title: "Branch A", children: [leafA])
        let branchB = Topic(title: "Branch B", children: [Topic(title: "Leaf B")])
        let floatTopic = Topic(title: "Floating")
        var sheet = Sheet(root: Topic(title: "Root", children: [branchA, branchB]))
        sheet.floating = [floatTopic]
        sheet.relationships = [Relationship(source: branchA.id, target: branchB.id, title: "Cross")]

        let focusedLayout = MindLayout.compute(sheet, focusID: branchA.id)
        XCTAssertEqual(Set(focusedLayout.frames.keys), Set([branchA.id, leafA.id]))
        XCTAssertNil(focusedLayout.frames[sheet.root.id])
        XCTAssertNil(focusedLayout.frames[branchB.id])
        XCTAssertNil(focusedLayout.frames[floatTopic.id])

        let focusedScene = StructureGeometry.compute(sheet, layout: focusedLayout)
        XCTAssertEqual(focusedScene.connections.count, 1)
        XCTAssertEqual(focusedScene.connections.first?.parent, branchA.id)
        XCTAssertEqual(focusedScene.connections.first?.child, leafA.id)

        let focusedSheet = try XCTUnwrap(sheet.focused(on: branchA.id))
        XCTAssertTrue(focusedSheet.relationships.isEmpty, "Cross-branch relationships must be excluded in focus mode")
        XCTAssertTrue(focusedSheet.floating.isEmpty)
    }
}
