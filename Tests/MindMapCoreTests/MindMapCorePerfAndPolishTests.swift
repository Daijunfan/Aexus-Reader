import XCTest
import Foundation
import CoreGraphics
import AppKit
import SwiftUI
import MindMapCore
@testable import MindMapCanvas
import MindMapUI

final class MindMapCorePerfAndPolishTests: XCTestCase {

    // MARK: - 1. 5,000-Topic Layout Determinism & Caching

    func testFiveThousandTopicIncrementalEditAndCollapseDeterminism() {
        let branches = 50
        let leaves = 99
        let children = (0..<branches).map { i in
            Topic(title: "Branch \(i)", children: (0..<leaves).map { j in
                Topic(title: "Topic \(i).\(j)")
            })
        }
        var sheet = Sheet(title: "Perf 5k", root: Topic(title: "Central Root", children: children))
        sheet.skeleton = .mindmap

        let cold = MindLayout.compute(sheet)
        XCTAssertEqual(cold.frames.count, 1 + branches * (1 + leaves))

        let warm = MindLayout.compute(sheet)
        XCTAssertEqual(cold.frames, warm.frames, "Cached layout must produce bit-identical frames")
        XCTAssertEqual(cold.cellGroups, warm.cellGroups)

        // Single-topic rename must update deterministically and keep other subtrees valid.
        let targetID = sheet.root.children[0].children[0].id
        XCTAssertTrue(sheet.update(targetID) { $0.title = "Edited Topic Title With Longer Text" })
        let afterEdit = MindLayout.compute(sheet)
        XCTAssertEqual(afterEdit.frames.count, cold.frames.count)
        XCTAssertGreaterThan(
            afterEdit.frames[targetID]!.width,
            cold.frames[targetID]!.width,
            "Edited topic width must reflect new text"
        )

        // Branch collapse and restore must return exact post-edit frames.
        let branchID = sheet.root.children[10].id
        XCTAssertTrue(sheet.update(branchID) { $0.collapsed = true })
        let collapsed = MindLayout.compute(sheet)
        XCTAssertEqual(collapsed.frames.count, cold.frames.count - leaves)

        XCTAssertTrue(sheet.update(branchID) { $0.collapsed = false })
        let restored = MindLayout.compute(sheet)
        XCTAssertEqual(restored.frames, afterEdit.frames)
    }

    func testAllTwentyThreeSkeletonsDeterministicAcrossWarmCache() {
        for skeleton in Skeleton.allCases {
            var sheet = Sheet(title: skeleton.rawValue, root: Topic(title: "Root", children: [
                Topic(title: "Alpha", children: [Topic(title: "A1"), Topic(title: "A2")]),
                Topic(title: "Beta", children: [Topic(title: "B1"), Topic(title: "B2")]),
                Topic(title: "Gamma")
            ]))
            sheet.skeleton = skeleton
            let first = MindLayout.compute(sheet)
            let second = MindLayout.compute(sheet)
            XCTAssertEqual(first.frames, second.frames, "Skeleton \(skeleton) must be deterministic")
            XCTAssertEqual(first.cellGroups, second.cellGroups, "Skeleton \(skeleton) cells must be deterministic")
        }
    }

    // MARK: - 2. Undo Coalescing (Single Cmd+Z, Redo, Esc-Cancel, Chains)

    @MainActor
    func testCreateAndInitialRenameCoalescesIntoSingleUndoAndRedoStep() {
        let store = MindStore()
        let rootID = store.sheet.root.id
        let initialCount = store.sheet.allTopics.count

        // 1. Add child (edit: true) + commit initial title -> single Cmd+Z removes it cleanly.
        let childID = store.addChild(to: rootID, title: "Subtopic", edit: true)
        XCTAssertEqual(store.editingID, childID)
        store.editingID = nil
        store.rename(childID, "Architecture")
        XCTAssertEqual(store.sheet.find(childID)?.title, "Architecture")

        store.undo()
        XCTAssertNil(store.sheet.find(childID), "Single Cmd+Z must remove newly created+named topic without leaving ghost Subtopic")
        XCTAssertEqual(store.sheet.allTopics.count, initialCount)

        // 2. Redo restores the created topic WITH its committed title.
        XCTAssertTrue(store.canRedo)
        store.redo()
        XCTAssertEqual(store.sheet.find(childID)?.title, "Architecture")

        // 3. Subsequent rename after committing pushes a separate undo entry.
        store.rename(childID, "System Architecture")
        XCTAssertEqual(store.sheet.find(childID)?.title, "System Architecture")
        store.undo()
        XCTAssertEqual(store.sheet.find(childID)?.title, "Architecture")
        store.undo()
        XCTAssertNil(store.sheet.find(childID))
    }

    @MainActor
    func testSiblingParentAndFloatingInitialRenameCoalescing() {
        let store = MindStore()
        let baseChild = store.addChild(to: store.sheet.root.id, title: "Base", edit: false)
        store.select(baseChild)

        // Sibling creation + initial rename
        let sibID = store.addSibling(title: "Topic", edit: true)
        store.editingID = nil
        store.rename(sibID, "Sibling Named")
        store.undo()
        XCTAssertNil(store.sheet.find(sibID), "Single Cmd+Z must remove newly created sibling")
        store.redo()
        XCTAssertEqual(store.sheet.find(sibID)?.title, "Sibling Named")

        // Floating topic creation + initial rename
        store.addFloating(at: CGPoint(x: 300, y: 200), title: "Floating Topic")
        let floatID = try! XCTUnwrap(store.selectedID)
        store.editingID = nil
        store.rename(floatID, "Note Island")
        store.undo()
        XCTAssertNil(store.sheet.find(floatID), "Single Cmd+Z must remove newly created floating topic")
        store.redo()
        XCTAssertEqual(store.sheet.find(floatID)?.title, "Note Island")

        // Parent wrapper creation + initial rename
        store.select(baseChild)
        store.addParent()
        let parentWrapperID = try! XCTUnwrap(store.selectedID)
        store.editingID = nil
        store.rename(parentWrapperID, "Group Wrapper")
        store.undo()
        XCTAssertNil(store.sheet.find(parentWrapperID), "Single Cmd+Z must undo addParent wrapper cleanly")
        XCTAssertNotNil(store.sheet.find(baseChild))
    }

    @MainActor
    func testEscCancelOfFreshTopicUndoesInOneStep() {
        let store = MindStore()
        let rootID = store.sheet.root.id
        let initialCount = store.sheet.allTopics.count

        let freshID = store.addChild(to: rootID, title: "Subtopic", edit: true)
        XCTAssertEqual(store.editingID, freshID)
        // Simulate Esc cancel (finishEditor(commit: false)): clears editingID without rename.
        store.editingID = nil

        // Single undo removes the fresh topic with no ghost remaining.
        store.undo()
        XCTAssertNil(store.sheet.find(freshID))
        XCTAssertEqual(store.sheet.allTopics.count, initialCount)
    }

    @MainActor
    func testMultiStepCreateRenameCreateChainUndoAndRedo() {
        let store = MindStore()
        let rootID = store.sheet.root.id
        let initialCount = store.sheet.allTopics.count

        let firstID = store.addChild(to: rootID, title: "Subtopic", edit: true)
        store.editingID = nil
        store.rename(firstID, "First")

        let secondID = store.addSibling(title: "Topic", edit: true)
        store.editingID = nil
        store.rename(secondID, "Second")

        let thirdID = store.addChild(to: secondID, title: "Subtopic", edit: true)
        store.editingID = nil
        store.rename(thirdID, "Third")

        // Undo step 1: removes Third cleanly.
        store.undo()
        XCTAssertNil(store.sheet.find(thirdID))
        XCTAssertEqual(store.sheet.find(secondID)?.title, "Second")
        XCTAssertEqual(store.sheet.find(firstID)?.title, "First")

        // Undo step 2: removes Second cleanly.
        store.undo()
        XCTAssertNil(store.sheet.find(secondID))
        XCTAssertEqual(store.sheet.find(firstID)?.title, "First")

        // Undo step 3: removes First cleanly.
        store.undo()
        XCTAssertNil(store.sheet.find(firstID))
        XCTAssertEqual(store.sheet.allTopics.count, initialCount)

        // Redo restores all three with their committed names in order.
        store.redo()
        XCTAssertEqual(store.sheet.find(firstID)?.title, "First")
        store.redo()
        XCTAssertEqual(store.sheet.find(secondID)?.title, "Second")
        store.redo()
        XCTAssertEqual(store.sheet.find(thirdID)?.title, "Third")
    }

    // MARK: - 3. Boundary Header Pill & Border Clearance

    func testTreeBoundaryHeaderClearsParentTopicAndCollapseBadge() throws {
        let t1 = Topic(title: "Typography & Contrast")
        let t2 = Topic(title: "Spacing & Alignment")
        let t3 = Topic(title: "Dark/Light Palette Harmony")
        let parent = Topic(title: "Visual Hierarchy & Polish", children: [t1, t2, t3])
        var sheet = Sheet(title: "Study", root: Topic(title: "Cognitive Architecture Study", children: [parent]))
        sheet.skeleton = .tree
        let boundary = Boundary(topics: [t1.id, t2.id], title: "Visual System")
        sheet.boundaries = [boundary]

        let layout = MindLayout.compute(sheet)
        let placements = AnnotationLayout.compute(sheet, layout: layout)

        let parentFrame = try XCTUnwrap(layout.frames[parent.id])
        let siblingFrame = try XCTUnwrap(layout.frames[t3.id])
        let labelRect = try XCTUnwrap(placements.boundaryLabels[boundary.id])
        let env = AnnotationLayout.groupEnvelope(for: boundary.topics, in: sheet, layout: layout)
        let box = AnnotationLayout.boundaryBox(for: env)

        // Collapse badge below parent topic in .tree skeleton.
        let collapseBadge = CGRect(
            x: parentFrame.midX - 10,
            y: parentFrame.maxY - 2,
            width: 20,
            height: AnnotationLayout.BoundaryTokens.collapseBadgeClearance + 2
        )

        XCTAssertFalse(labelRect.intersects(parentFrame), "Boundary header label must not collide with parent topic")
        XCTAssertFalse(labelRect.intersects(collapseBadge), "Boundary header label must not collide with parent collapse badge")
        XCTAssertFalse(box.intersects(parentFrame), "Boundary border must not collide with parent topic")
        XCTAssertFalse(box.intersects(siblingFrame), "Boundary border must not collide with outside sibling")
    }

    // MARK: - 4. Relationship Curve Routing (Summary Brace Avoidance & Bounded Arcs)

    func testRelationshipCurveAvoidsSummaryBraceAndLabel() throws {
        let a = Topic(title: "Spacing & Alignment")
        let b1 = Topic(title: "Tab / Return / Arrow Flow")
        let b2 = Topic(title: "Drag Reparent Drop Indicator")
        let branch1 = Topic(title: "Visual Hierarchy", children: [a])
        let branch2 = Topic(title: "Keyboard & Drag Feel", children: [b1, b2])
        var sheet = Sheet(title: "Study", root: Topic(title: "Root", children: [branch1, branch2]))
        sheet.skeleton = .tree
        let summary = Summary(topics: [b1.id, b2.id], title: "Core Feel")
        sheet.summaries = [summary]
        let rel = Relationship(source: a.id, target: b2.id, title: "depends on")
        sheet.relationships = [rel]

        let layout = MindLayout.compute(sheet)
        let placements = AnnotationLayout.compute(sheet, layout: layout)
        let curve = try XCTUnwrap(
            AnnotationLayout.relationshipCurve(
                for: rel,
                in: sheet,
                layout: layout,
                placements: placements,
                labelSize: CGSize(width: 72, height: 16)
            )
        )

        let rootMidX = layout.frames[sheet.root.id]?.midX ?? 0
        let sumEnv = AnnotationLayout.groupEnvelope(for: summary.topics, in: sheet, layout: layout)
        let braceRect = AnnotationLayout.summaryBraceRect(for: sumEnv, rootMidX: rootMidX)
        let sumLabel = try XCTUnwrap(placements.summaryLabels[summary.id])

        for step in 1..<28 {
            let pt = curve.point(CGFloat(step) / 28)
            XCTAssertFalse(braceRect.contains(pt), "Relationship curve must not cut through summary brace at \(pt)")
            XCTAssertFalse(sumLabel.contains(pt), "Relationship curve must not cut through summary label at \(pt)")
        }
    }

    func testRelationshipCurveInsideSharedBoundaryDoesNotProduceRunawayArc() throws {
        let design = Topic(title: "Design & research", children: [
            Topic(title: "访谈 — 日本語"),
            Topic(title: "Prototype <review>")
        ])
        let build = Topic(title: "Build", children: [
            Topic(title: "Native Swift 6"),
            Topic(title: "Local IPC")
        ])
        let launch = Topic(title: "Launch")
        var sheet = Sheet(title: "Mixed", root: Topic(title: "产品路线图", children: [design, build, launch]))
        sheet.skeleton = .mindmap
        sheet.boundaries = [Boundary(topics: [design.id, build.id], title: "Build phase")]
        let rel = Relationship(source: design.id, target: build.id, title: "depends on")
        sheet.relationships = [rel]

        let layout = MindLayout.compute(sheet)
        let placements = AnnotationLayout.compute(sheet, layout: layout)
        let curve = try XCTUnwrap(
            AnnotationLayout.relationshipCurve(
                for: rel,
                in: sheet,
                layout: layout,
                placements: placements,
                labelSize: CGSize(width: 72, height: 16)
            )
        )

        let a = try XCTUnwrap(layout.frames[design.id])
        let b = try XCTUnwrap(layout.frames[build.id])
        let endpointsBox = a.union(b)
        let curveBox = curve.bounds
        let topExcursion = max(0, endpointsBox.minY - curveBox.minY)
        let bottomExcursion = max(0, curveBox.maxY - endpointsBox.maxY)

        XCTAssertLessThan(topExcursion, 170, "Relationship arc must remain proportionally bounded (no 280px runaway loop)")
        XCTAssertLessThan(bottomExcursion, 170, "Relationship arc must remain proportionally bounded")
    }

    // MARK: - 5. Wave 2 Regressions (Esc-Cancel, Cross-Band Boundary, Inline Details Badges)

    @MainActor
    func testCancelInitialEditIfPendingDiscardsFreshTopicAndPreservesExisting() {
        let store = MindStore()
        let rootID = store.sheet.root.id
        let initialCount = store.sheet.allTopics.count

        // Existing topic: cancelInitialEditIfPending must return false and keep topic intact.
        XCTAssertFalse(store.cancelInitialEditIfPending(for: rootID))
        XCTAssertNotNil(store.sheet.find(rootID))

        // Fresh topic (Tab/Return -> Esc): discards topic in one step with zero ghost and zero redo.
        let freshID = store.addChild(to: rootID, title: "Subtopic", edit: true)
        XCTAssertNotNil(store.sheet.find(freshID))
        XCTAssertTrue(store.cancelInitialEditIfPending(for: freshID))
        XCTAssertNil(store.sheet.find(freshID), "Esc-cancel must discard untouched fresh topic")
        XCTAssertEqual(store.sheet.allTopics.count, initialCount)
        XCTAssertFalse(store.canRedo, "Discarded fresh topic must not leave phantom redo")

        // Committed topic: once renamed, cancelInitialEditIfPending returns false and preserves it.
        let namedID = store.addChild(to: rootID, title: "Subtopic", edit: true)
        store.editingID = nil
        store.rename(namedID, "Committed")
        XCTAssertFalse(store.cancelInitialEditIfPending(for: namedID))
        XCTAssertEqual(store.sheet.find(namedID)?.title, "Committed")
    }

    func testCrossBandBoundaryClearsOutsideSiblingOnBalancedMindMap() throws {
        let design = Topic(title: "Design & research", children: [
            Topic(title: "访谈 — 日本語"),
            Topic(title: "Prototype <review>")
        ])
        let build = Topic(title: "Build", children: [
            Topic(title: "Native Swift 6"),
            Topic(title: "Local IPC")
        ])
        var launch = Topic(title: "Launch")
        launch.link = "https://example.com"

        var sheet = Sheet(title: "Mixed", root: Topic(title: "产品路线图 🚀", children: [design, build, launch]))
        sheet.skeleton = .mindmap
        let boundary = Boundary(topics: [design.id, build.id], title: "Build phase")
        sheet.boundaries = [boundary]

        let layout = MindLayout.compute(sheet)
        let placements = AnnotationLayout.compute(sheet, layout: layout)
        let launchFrame = try XCTUnwrap(layout.frames[launch.id])
        let env = AnnotationLayout.groupEnvelope(for: boundary.topics, in: sheet, layout: layout)
        let box = AnnotationLayout.boundaryBox(for: env)

        XCTAssertFalse(
            box.intersects(launchFrame),
            "Cross-band boundary \(box) must not slice outside sibling Launch \(launchFrame)"
        )
        if let label = placements.boundaryLabels[boundary.id] {
            XCTAssertFalse(
                label.intersects(launchFrame),
                "Boundary header \(label) must not collide with outside sibling Launch \(launchFrame)"
            )
        }
    }

    func testInlineDetailsAccessoryWidthReservedInsideTopicFrame() throws {
        let plain = Topic(title: "Architecture Notes")
        var withNote = Topic(title: "Architecture Notes")
        withNote.notes = "Detailed design notes"
        var withNoteAndLink = Topic(title: "Architecture Notes")
        withNoteAndLink.notes = "Detailed design notes"
        withNoteAndLink.link = "https://example.com"
        var withAllThree = Topic(title: "Architecture Notes")
        withAllThree.notes = "Detailed design notes"
        withAllThree.link = "https://example.com"
        withAllThree.attachmentName = "spec.pdf"

        XCTAssertEqual(AnnotationLayout.inlineDetailsAccessoryCount(for: plain), 0)
        XCTAssertEqual(AnnotationLayout.inlineDetailsAccessoryWidth(for: plain), 0)
        XCTAssertEqual(AnnotationLayout.inlineDetailsAccessoryCount(for: withNote), 1)
        XCTAssertEqual(AnnotationLayout.inlineDetailsAccessoryCount(for: withNoteAndLink), 2)
        XCTAssertEqual(AnnotationLayout.inlineDetailsAccessoryCount(for: withAllThree), 3)
        XCTAssertGreaterThan(
            AnnotationLayout.inlineDetailsAccessoryWidth(for: withAllThree),
            AnnotationLayout.inlineDetailsAccessoryWidth(for: withNote)
        )

        let sheet = Sheet(root: Topic(title: "Root", children: [plain, withNote, withAllThree]))
        let layout = MindLayout.compute(sheet)
        let plainW = try XCTUnwrap(layout.frames[plain.id]?.width)
        let noteW = try XCTUnwrap(layout.frames[withNote.id]?.width)
        let allW = try XCTUnwrap(layout.frames[withAllThree.id]?.width)

        XCTAssertGreaterThanOrEqual(
            noteW - plainW,
            AnnotationLayout.inlineDetailsAccessoryWidth(for: withNote) - 1,
            "Topic with note must reserve inline details accessory width"
        )
        XCTAssertGreaterThan(allW, noteW)
    }

    // MARK: - 6. Wave 3 Token-Driven CJK-Aware Balanced Multi-Line Topic Wrapping

    func testTopicWrapTokensAndMultiLineWrappingBounds() throws {
        XCTAssertEqual(MindLayout.TopicWrapTokens.defaultMaxTextWidth, 260)
        XCTAssertEqual(MindLayout.TopicWrapTokens.centralMaxTextWidth, 320)
        XCTAssertEqual(MindLayout.TopicWrapTokens.minWrapWidth, 120)
        XCTAssertEqual(MindLayout.TopicWrapTokens.fontScaleMultiplier, 14.5)
        XCTAssertEqual(MindLayout.TopicWrapTokens.balancedThresholdLines, 2)
        XCTAssertEqual(MindLayout.TopicWrapTokens.balancedWidthStepRatio, 0.82)

        XCTAssertEqual(MindLayout.TopicWrapTokens.maxTextWidth(fontSize: 15, central: false), 260)
        XCTAssertEqual(MindLayout.TopicWrapTokens.maxTextWidth(fontSize: 22, central: true), 320)
        XCTAssertEqual(MindLayout.TopicWrapTokens.maxTextWidth(fontSize: 30, central: false), 435)

        let shortBranch = Topic(title: "短标题")
        let longCJKExcerpt = Topic(
            title: "认知架构研究表明，工作记忆的容量限制直接决定了复杂概念图谱在视觉层级上的信息密度，需要通过合理的换行与留白保持阅读舒适度。"
        )
        let longLatinExcerpt = Topic(
            title: "Spaced repetition systems combine active recall with expanding review intervals so durable semantic networks consolidate across study sessions."
        )
        let mixedStudyExcerpt = Topic(
            title: "AexusNote 与 Xmind 融合场景下，Excerpt 摘录节点常包含中英文混排长句，需要在 MindLayout 中保持一致的换行宽度与均衡折行。"
        )
        let floatingExcerpt = Topic(
            title: "Floating study excerpt: 独立浮动的阅读摘录卡片同样遵循 TopicWrapTokens 约束，避免拉出超宽横条。"
        )
        let longCentralTitle = "深度阅读与知识图谱构建：Multi-Sentence Central Topic Wrapping Verification"

        var sheet = Sheet(
            title: "Wrap Bounds",
            root: Topic(
                title: longCentralTitle,
                children: [shortBranch, longCJKExcerpt, longLatinExcerpt, mixedStudyExcerpt]
            )
        )
        sheet.floating = [floatingExcerpt]
        sheet.skeleton = .mindmap

        let layout = MindLayout.compute(sheet)
        let centralFrame = try XCTUnwrap(layout.frames[sheet.root.id])
        let shortFrame = try XCTUnwrap(layout.frames[shortBranch.id])
        let cjkFrame = try XCTUnwrap(layout.frames[longCJKExcerpt.id])
        let latinFrame = try XCTUnwrap(layout.frames[longLatinExcerpt.id])
        let mixedFrame = try XCTUnwrap(layout.frames[mixedStudyExcerpt.id])
        let floatingFrame = try XCTUnwrap(layout.frames[floatingExcerpt.id])

        // Central paddingX = 24, branch/floating paddingX = 15, plus TopicWrapTokens.horizontalSafetyBuffer.
        let maxCentralFrameWidth = MindLayout.TopicWrapTokens.centralMaxTextWidth + 24 * 2 + MindLayout.TopicWrapTokens.horizontalSafetyBuffer
        let maxBranchFrameWidth = MindLayout.TopicWrapTokens.defaultMaxTextWidth + 15 * 2 + MindLayout.TopicWrapTokens.horizontalSafetyBuffer

        XCTAssertLessThanOrEqual(centralFrame.width, maxCentralFrameWidth)
        XCTAssertGreaterThan(centralFrame.height, 64, "Long central topic must grow vertically into multiple lines")

        for (label, frame) in [
            ("CJK excerpt", cjkFrame),
            ("Latin excerpt", latinFrame),
            ("Mixed excerpt", mixedFrame),
            ("Floating excerpt", floatingFrame)
        ] {
            XCTAssertLessThanOrEqual(
                frame.width,
                maxBranchFrameWidth,
                "\(label) width \(frame.width) must stay bounded by TopicWrapTokens"
            )
            XCTAssertGreaterThan(
                frame.height,
                shortFrame.height * 1.6,
                "\(label) height \(frame.height) must grow cleanly for multi-line wrapping"
            )
        }
    }

    func testBalancedLineBreaksTightenOrphanLastLineForCJKAndLatin() throws {
        // 20 CJK characters at 15pt (~300pt total): at 260pt wraps 17+3 (short orphan);
        // balanced wrapping tightens within balancedWidthStepRatio (0.82 -> ~213pt) to ~14+6 while staying 2 lines.
        let orphanCJK = Topic(title: "认知架构研究中的核心概念提取与归纳总结法")
        // Latin 2-line sentence with a short trailing orphan word at 260pt.
        let orphanLatin = Topic(title: "Cognitive architecture principles guide visual hierarchy notes")
        // Reference single-line topic for height comparison.
        let singleLine = Topic(title: "Single Line")

        let sheet = Sheet(
            title: "Balanced Wrap",
            root: Topic(title: "Root", children: [singleLine, orphanCJK, orphanLatin])
        )
        let layout = MindLayout.compute(sheet)

        let singleFrame = try XCTUnwrap(layout.frames[singleLine.id])
        let cjkFrame = try XCTUnwrap(layout.frames[orphanCJK.id])
        let latinFrame = try XCTUnwrap(layout.frames[orphanLatin.id])

        let minExpectedFrameWidth = MindLayout.TopicWrapTokens.minWrapWidth + 15 * 2
        let unbalancedMaxFrameWidth = MindLayout.TopicWrapTokens.defaultMaxTextWidth + 15 * 2

        // Both orphan topics must tighten strictly below the unbalanced max width while staying 2 lines.
        XCTAssertLessThan(
            cjkFrame.width,
            unbalancedMaxFrameWidth - 15,
            "CJK 2-line orphan topic should tighten wrap width for balanced lines"
        )
        XCTAssertGreaterThanOrEqual(cjkFrame.width, minExpectedFrameWidth)
        XCTAssertGreaterThan(cjkFrame.height, singleFrame.height)
        XCTAssertLessThan(cjkFrame.height, singleFrame.height * 2.2, "Balancing must not spill 2-line CJK topic to 3+ lines")

        XCTAssertLessThan(
            latinFrame.width,
            unbalancedMaxFrameWidth - 10,
            "Latin 2-line orphan topic should tighten wrap width for balanced lines"
        )
        XCTAssertGreaterThanOrEqual(latinFrame.width, minExpectedFrameWidth)
        XCTAssertGreaterThan(latinFrame.height, singleFrame.height)
        XCTAssertLessThan(latinFrame.height, singleFrame.height * 2.2, "Balancing must not spill 2-line Latin topic to 3+ lines")
    }

    func testMultiLineCJKAndLatinWrappingDeterministicAcrossAllTwentyThreeSkeletons() {
        for skeleton in Skeleton.allCases {
            var sheet = Sheet(
                title: "Wrap-\(skeleton.rawValue)",
                root: Topic(
                    title: "知识图谱与认知科学 Multi-Line Root",
                    children: [
                        Topic(
                            title: "认知架构研究中的核心概念提取与归纳总结法",
                            children: [
                                Topic(title: "Spaced repetition systems combine active recall with expanding intervals."),
                                Topic(title: "中英文混排 Study Excerpt 摘录内容自动均衡换行测试。")
                            ]
                        ),
                        Topic(
                            title: "Cognitive architecture principles guide visual hierarchy notes",
                            children: [
                                Topic(title: "Short leaf"),
                                Topic(title: "工作记忆容量限制决定了视觉层级上的信息密度与留白节奏。")
                            ]
                        )
                    ]
                )
            )
            sheet.skeleton = skeleton
            let first = MindLayout.compute(sheet)
            let second = MindLayout.compute(sheet)
            XCTAssertEqual(first.frames, second.frames, "Skeleton \(skeleton) multi-line wrapped frames must be bit-identical")
            XCTAssertEqual(first.cellGroups, second.cellGroups, "Skeleton \(skeleton) cellGroups must be bit-identical")
        }
    }

    func testFiveThousandTopicWarmLayoutBenchmark() {
        let branches = 50
        let leaves = 99
        let children = (0..<branches).map { i in
            Topic(title: "Branch \(i) — 认知架构", children: (0..<leaves).map { j in
                let title = j % 10 == 0
                    ? "Topic \(i).\(j): 认知架构研究中的核心概念提取与归纳总结法"
                    : "Topic \(i).\(j)"
                return Topic(title: title)
            })
        }
        var sheet = Sheet(title: "Perf 5k Warm", root: Topic(title: "Central Root", children: children))
        sheet.skeleton = .mindmap

        let coldStart = ContinuousClock.now
        let cold = MindLayout.compute(sheet)
        let coldMs = Double(coldStart.duration(to: .now).components.attoseconds) / 1e15
            + Double(coldStart.duration(to: .now).components.seconds) * 1000.0
        XCTAssertEqual(cold.frames.count, 5001)

        var warmSamplesMs: [Double] = []
        warmSamplesMs.reserveCapacity(15)
        for _ in 0..<15 {
            let start = ContinuousClock.now
            let result = MindLayout.compute(sheet)
            let dur = start.duration(to: .now)
            let ms = Double(dur.components.seconds) * 1000.0 + Double(dur.components.attoseconds) / 1e15
            XCTAssertEqual(result.frames.count, 5001)
            warmSamplesMs.append(ms)
        }
        warmSamplesMs.sort()
        let p50 = warmSamplesMs[warmSamplesMs.count / 2]
        let p95 = warmSamplesMs[min(warmSamplesMs.count - 1, Int(Double(warmSamplesMs.count) * 0.95))]
        let minMs = warmSamplesMs[0]
        print(String(format: "W3 PERF 5001-topic layout: cold=%.2fms warm_min=%.2fms warm_p50=%.2fms warm_p95=%.2fms", coldMs, minMs, p50, p95))
    }

    // MARK: - 7. Wave 5 M4: Canonical Projection-Layer Cloze Rendering

    func testClozeProjectionSimpleMultipleHintsCJKAndEscapes() {
        // Fast-path non-cloze text
        let plain = ClozeMarkupProjection.project("Ordinary topic title 普通主题")
        XCTAssertFalse(plain.hasClozes)
        XCTAssertEqual(plain.plainText, "Ordinary topic title 普通主题")
        XCTAssertTrue(plain.spans.isEmpty)

        // Single Latin cloze
        let single = ClozeMarkupProjection.project("Reduce {{c1::extraneous cognitive load}} during reading")
        XCTAssertTrue(single.hasClozes)
        XCTAssertEqual(single.plainText, "Reduce extraneous cognitive load during reading")
        XCTAssertEqual(single.spans.count, 1)
        XCTAssertEqual(single.spans[0].index, 1)
        XCTAssertNil(single.spans[0].hint)
        XCTAssertEqual((single.plainText as NSString).substring(with: single.spans[0].range), "extraneous cognitive load")

        // Multiple clozes with CJK, hint, and emoji (UTF-16 surrogate pair)
        let mixed = ClozeMarkupProjection.project("🎯 目标：保持 {{c1::90% 目标保留率::FSRS参数}} 并强化 {{C2::主动回忆}}！")
        XCTAssertTrue(mixed.hasClozes)
        XCTAssertEqual(mixed.plainText, "🎯 目标：保持 90% 目标保留率 并强化 主动回忆！")
        XCTAssertEqual(mixed.spans.count, 2)
        XCTAssertEqual(mixed.spans[0].index, 1)
        XCTAssertEqual(mixed.spans[0].hint, "FSRS参数")
        XCTAssertEqual((mixed.plainText as NSString).substring(with: mixed.spans[0].range), "90% 目标保留率")
        XCTAssertEqual(mixed.spans[1].index, 2)
        XCTAssertNil(mixed.spans[1].hint)
        XCTAssertEqual((mixed.plainText as NSString).substring(with: mixed.spans[1].range), "主动回忆")
        XCTAssertEqual(ClozeMarkupProjection.masked("🎯 {{c1::90%::目标值}} & {{c2::回忆}}"), "🎯 [目标值] & […]")

        // Balanced nested braces inside answer & escaped cloze delimiters
        let nested = ClozeMarkupProjection.project("Set {{c1::f(x) = {a, b}}} and escaped \\{{c2::literal}}")
        XCTAssertEqual(nested.plainText, "Set f(x) = {a, b} and escaped \\{{c2::literal}}")
        XCTAssertEqual(nested.spans.count, 1)
        XCTAssertEqual((nested.plainText as NSString).substring(with: nested.spans[0].range), "f(x) = {a, b}")

        // Unterminated cloze stays literal
        let unterminated = ClozeMarkupProjection.project("Broken {{c1::no closing")
        XCTAssertFalse(unterminated.hasClozes)
        XCTAssertEqual(unterminated.plainText, "Broken {{c1::no closing")

        // Topic.displayTitle & MindLayout box measurement use stripped display text (not raw syntax)
        let rawTopic = Topic(title: "{{c1::Active Recall}}")
        let cleanTopic = Topic(title: "Active Recall")
        XCTAssertEqual(rawTopic.displayTitle, "Active Recall")
        XCTAssertTrue(rawTopic.projectedTitle.hasClozes)
        let rawSheet = Sheet(title: "Cloze", root: Topic(title: "Root", children: [rawTopic]))
        let cleanSheet = Sheet(title: "Clean", root: Topic(title: "Root", children: [cleanTopic]))
        let rawLayout = MindLayout.compute(rawSheet)
        let cleanLayout = MindLayout.compute(cleanSheet)
        XCTAssertEqual(
            rawLayout.frames[rawTopic.id]?.width ?? -1,
            cleanLayout.frames[cleanTopic.id]?.width ?? -2,
            accuracy: 0.01,
            "MindLayout must measure displayTitle so topic boxes match rendered cloze text width"
        )
    }

    // MARK: - 8. Wave 5 M5: Universal WCAG 2.1 AA (>= 4.5:1) Topic Text Contrast

    func testUniversalWCAGAAContrastAcrossHighlightsAndAllPalettes() {
        // 16 excerpt highlight fills + mustard yellow, bright green, pastel pink, orange, cyan, blue, navy, charcoal
        let highlightFills: [String] = [
            "#D4A017", "#F5D51B", "#FFD46B", "#FFA344",
            "#4CB763", "#00BF88", "#78BDA2", "#48A597",
            "#F3A3BF", "#FF6B8A", "#F18A82", "#FF453A",
            "#468BFA", "#4D96FF", "#9870DB", "#05052E",
            "#1E1F22", "#777777", "#8B75CC", "#5D906B"
        ]
        for fill in highlightFills {
            let fg = ThemePalette.contrastingTextHex(for: fill)
            let ratio = ThemePalette.contrastRatio(foregroundHex: fg, backgroundHex: fill)
            XCTAssertGreaterThanOrEqual(
                ratio, 4.5,
                "Fill \(fill) with chosen text \(fg) must meet WCAG 2.1 AA >= 4.5:1 (got \(String(format: "%.2f", ratio)))"
            )
        }
        // Bright / warm fills specifically must pick dark ink (#17171B), never low-contrast white.
        XCTAssertEqual(ThemePalette.contrastingTextHex(for: "#D4A017"), "#17171B", "Mustard yellow must use dark ink")
        XCTAssertEqual(ThemePalette.contrastingTextHex(for: "#4CB763"), "#17171B", "Bright green must use dark ink")
        XCTAssertEqual(ThemePalette.contrastingTextHex(for: "#F3A3BF"), "#17171B", "Pastel pink must use dark ink")
        XCTAssertEqual(ThemePalette.contrastingTextHex(for: "#05052E"), "#FFFFFF", "Navy must use white ink")

        // All 15 mind-map palettes (light & dark-adapted): every branch, root, and callout fill >= 4.5:1
        XCTAssertGreaterThanOrEqual(ThemePalette.all.count, 15)
        for palette in ThemePalette.all {
            for variant in [palette, palette.darkAdapted()] {
                for hex in variant.branches + [variant.root, variant.calloutFill] {
                    let fg = ThemePalette.contrastingTextHex(for: hex)
                    let ratio = ThemePalette.contrastRatio(foregroundHex: fg, backgroundHex: hex)
                    XCTAssertGreaterThanOrEqual(
                        ratio, 4.5,
                        "Palette \(variant.id) fill \(hex) with \(fg) must meet WCAG 2.1 AA >= 4.5:1 (got \(String(format: "%.2f", ratio)))"
                    )
                }
            }
        }
    }

    // MARK: - 9. Wave 5 P0 #115: Non-Starving Floating Inspector in Narrow Split Panes

    @MainActor
    func testFloatingInspectorNonStarvingLayoutAndZoomHUDClearance() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)

        var t1 = Topic(title: "降低 {{c1::extraneous cognitive load}} 提升精读效率")
        t1.style.fill = "#D4A017"
        var t2 = Topic(title: "FSRS 动态校准维持 {{c1::90% 目标保留率::目标参数}} 与长期记忆稳定")
        t2.style.fill = "#4CB763"
        var t3 = Topic(title: "主动回忆优于重读：{{c1::测试效应}} 与 {{c2::合意困难}}")
        t3.style.fill = "#F3A3BF"
        var t4 = Topic(title: "跨源综合构建 {{c1::双编码表征}} 知识网络")
        t4.style.fill = "#468BFA"
        var sheet = Sheet(
            title: "Study Cloze",
            root: Topic(title: "Cognitive Architecture & {{c1::Active Recall}}", children: [t1, t2, t3, t4])
        )
        sheet.skeleton = .mindmap
        let book = Workbook(sheets: [sheet])

        let captureDir = ProcessInfo.processInfo.environment["XMIND_CAPTURE_DIR"]
        let cases: [(name: String, width: CGFloat, height: CGFloat, dark: Bool)] = [
            ("floating-inspector-1024split-light", 512, 640, false),
            ("floating-inspector-1024split-dark", 512, 640, true),
            ("floating-inspector-1440split-light", 720, 820, false),
            ("floating-inspector-1440split-dark", 720, 820, true)
        ]

        for item in cases {
            let store = MindStore(workbook: book)
            store.select(t1.id)
            let recorder = SnapshotGeometryRecorder()
            let view = WorkspaceView(
                store: store,
                snapshotScene: "style",
                homeNavigationProvidedByShell: true,
                embeddedOutline: .constant(false)
            )
            .environment(\.snapshotGeometryRecorder, recorder)
            .environment(\.colorScheme, item.dark ? .dark : .light)
            .frame(width: item.width, height: item.height)

            let host = NSHostingView(rootView: view)
            host.frame = CGRect(x: 0, y: 0, width: item.width, height: item.height)
            host.appearance = NSAppearance(named: item.dark ? .darkAqua : .aqua)
            let window = NSWindow(
                contentRect: CGRect(x: -4000, y: -4000, width: item.width, height: item.height),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = host.appearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))

            let rects = recorder.frames
            let canvasRect = try XCTUnwrap(rects["canvas"], "\(item.name): canvas must be present")
            let inspectorRect = try XCTUnwrap(rects["inspector"], "\(item.name): floating inspector must be present")
            let zoomRect = try XCTUnwrap(rects["footer.zoom"], "\(item.name): zoom HUD must be present")
            let unobstructedWidth = item.width - (MindMapTheme.Layout.floatingInspectorWidth + MindMapTheme.Layout.floatingInspectorInset * 2)
            let expectsCompactHUD = (unobstructedWidth - MindMapTheme.Layout.floatingInspectorInset * 2) < MindMapTheme.Layout.compactCanvasControlsThreshold

            // Map canvas keeps 100% of pane width (never squeezed by inline inspector!)
            XCTAssertGreaterThanOrEqual(
                canvasRect.width, item.width - 2,
                "\(item.name): floating inspector must not starve canvas width (got \(canvasRect.width) vs \(item.width))"
            )
            // Floating inspector uses structured floatingInspectorWidth (264pt) and 10pt inset
            XCTAssertEqual(inspectorRect.width, MindMapTheme.Layout.floatingInspectorWidth, accuracy: 2.0)
            XCTAssertLessThan(inspectorRect.maxX, item.width - 5, "\(item.name): floating inspector must be inset from trailing edge")
            // Entire Zoom HUD capsule stays strictly clamped inside the left canvas rect without clipping or overlapping Inspector
            XCTAssertGreaterThanOrEqual(
                zoomRect.minX, MindMapTheme.Layout.floatingInspectorInset - 1,
                "\(item.name): Zoom HUD leading edge (minX=\(zoomRect.minX)) must not clip at left edge"
            )
            XCTAssertLessThanOrEqual(
                zoomRect.maxX, inspectorRect.minX + 1,
                "\(item.name): Zoom HUD (maxX=\(zoomRect.maxX)) must sit clear of floating Inspector (minX=\(inspectorRect.minX))"
            )
            if expectsCompactHUD {
                XCTAssertNil(rects["canvas.focus"], "\(item.name): narrow unobstructed canvas must switch to compact − % + HUD")
                XCTAssertNil(rects["canvas.fit"], "\(item.name): narrow unobstructed canvas must switch to compact − % + HUD")
            } else {
                let focusButtonRect = try XCTUnwrap(rects["canvas.focus"], "\(item.name): spacious unobstructed canvas keeps full HUD")
                XCTAssertGreaterThanOrEqual(
                    focusButtonRect.minX, MindMapTheme.Layout.floatingInspectorInset - 1,
                    "\(item.name): Full Zoom HUD leading edge (minX=\(focusButtonRect.minX)) must not clip at left edge"
                )
            }

            if let captureDir, !captureDir.isEmpty {
                let scale: CGFloat = 2.0
                let pixelW = Int(item.width * scale)
                let pixelH = Int(item.height * scale)
                if let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pixelW,
                    pixelsHigh: pixelH,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ) {
                    rep.size = CGSize(width: item.width, height: item.height)
                    host.cacheDisplay(in: host.bounds, to: rep)
                    if let png = rep.representation(using: .png, properties: [:]) {
                        let outURL = URL(fileURLWithPath: captureDir)
                            .appendingPathComponent("\(item.name).png")
                        try png.write(to: outURL)
                    }
                }
            }
            window.orderOut(nil)
        }
    }

    func testTopicGenerousEightLineCapAndOverflowAffordanceBounds() throws {
        // 6-line study topic (well within maxDisplayLines = 8) renders in full without capping.
        let mediumStudyExcerpt = Topic(
            title: "精读认知框架：将文献中的关键论点拆解为可检索的知识卡片，建立跨章节的因果联系，并在间隔重复过程中通过主动回忆与合意困难持续巩固长期记忆稳定度，同时降低外部认知负荷。"
        )
        // 14+ line textbook passage exceeds maxDisplayLines (8) and caps cleanly with overflow pill reserve.
        let veryLongPassage = Topic(
            title: String(repeating: "在深度精读与知识重构的过程中，主动回忆测试效应显著优于反复重读，因为提取练习强化了记忆线索与语义网络之间的双向联结。", count: 6)
        )
        var sheet = Sheet(
            title: "Line Cap",
            root: Topic(title: "Root", children: [mediumStudyExcerpt, veryLongPassage])
        )
        sheet.skeleton = .mindmap
        let layout = MindLayout.compute(sheet)
        let mediumFrame = try XCTUnwrap(layout.frames[mediumStudyExcerpt.id])
        let longFrame = try XCTUnwrap(layout.frames[veryLongPassage.id])

        // 8 lines * ~22pt + 18pt affordance + 18pt vertical padding ≈ 212pt (must stay compact, never 400pt+)
        XCTAssertGreaterThan(mediumFrame.height, 90, "Medium 5–6 line study excerpt must grow cleanly to show full text")
        XCTAssertLessThan(mediumFrame.height, longFrame.height, "Very long capped passage should reach the 8-line cap")
        XCTAssertLessThanOrEqual(
            longFrame.height,
            CGFloat(MindLayout.TopicWrapTokens.maxDisplayLines) * 26 + MindLayout.TopicWrapTokens.overflowAffordanceHeight + 24,
            "14-line passage must cap cleanly at TopicWrapTokens.maxDisplayLines (8) + overflow affordance"
        )
    }

    @MainActor
    private func saveRetinaPNG(_ view: NSView, size: CGSize, to path: String) throws {
        let scale: CGFloat = 2.0
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        rep.size = size
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: path))
        }
    }

    @MainActor
    func testInteractiveOverflowPillExpandCollapseAndSheetReloadReset() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let veryLongPassage = Topic(
            title: String(repeating: "Active recall testing strengthens retrieval pathways far more effectively than passive rereading across spaced study intervals. ", count: 7)
        )
        var sheet1 = Sheet(title: "Overflow", root: Topic(title: "Study Synthesis", children: [veryLongPassage]))
        sheet1.skeleton = .mindmap
        let sheet2 = Sheet(title: "Second Sheet", root: Topic(title: "Other"))
        let store = MindStore(workbook: Workbook(sheets: [sheet1, sheet2]))

        let collapsedLayout = MindLayout.compute(store.sheet, expandedTopicIDs: store.expandedOverflowTopicIDs)
        let collapsedHeight = try XCTUnwrap(collapsedLayout.frames[veryLongPassage.id]?.height)

        let canvas = MapCanvas(frame: CGRect(x: 0, y: 0, width: 880, height: 620))
        canvas.store = store
        let window = NSWindow(
            contentRect: CGRect(x: -24_000, y: -24_000, width: 880, height: 620),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { canvas.store = nil; window.contentView = nil; window.close() }
        canvas.refresh()
        canvas.display()

        let captureDir = ProcessInfo.processInfo.environment["XMIND_WAVE6_CAPTURE_DIR"]
        if let captureDir, !captureDir.isEmpty {
            try saveRetinaPNG(canvas, size: CGSize(width: 880, height: 620),
                              to: "\(captureDir)/w6_01_overflow_collapsed.png")
        }

        // Toggle expansion -> height grows to fit all lines + "Show less" pill
        store.toggleOverflowExpansion(veryLongPassage.id)
        XCTAssertTrue(store.expandedOverflowTopicIDs.contains(veryLongPassage.id))
        let expandedLayout = MindLayout.compute(store.sheet, expandedTopicIDs: store.expandedOverflowTopicIDs)
        let expandedHeight = try XCTUnwrap(expandedLayout.frames[veryLongPassage.id]?.height)
        XCTAssertGreaterThan(expandedHeight, collapsedHeight + 80, "Expanded overflow topic must reveal all lines in full")

        canvas.refresh()
        canvas.display()
        if let captureDir, !captureDir.isEmpty {
            try saveRetinaPNG(canvas, size: CGSize(width: 880, height: 620),
                              to: "\(captureDir)/w6_02_overflow_expanded.png")
        }

        // Switching sheets clears ephemeral expanded state
        store.switchSheet(1)
        XCTAssertTrue(store.expandedOverflowTopicIDs.isEmpty)

        // Reloading workbook also clears ephemeral expanded state
        store.toggleOverflowExpansion(veryLongPassage.id)
        XCTAssertFalse(store.expandedOverflowTopicIDs.isEmpty)
        store.load(Workbook(sheets: [sheet1]))
        XCTAssertTrue(store.expandedOverflowTopicIDs.isEmpty)
    }

    @MainActor
    func testClozeAccentTintAcrossMustardNavyGreenPinkLightPaper() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        func styledTopic(_ title: String, fill: String) -> Topic {
            var topic = Topic(title: title)
            topic.style.fill = fill
            return topic
        }
        var root = Topic(
            title: "Navy Root {{c1::Hidden Answer}} Overview",
            children: [
                styledTopic("Mustard card: {{c1::Retrieval practice}} beats rereading", fill: "#D4A017"),
                styledTopic("Bright green: {{c1::Spaced repetition}} stabilizes memory", fill: "#34C759"),
                styledTopic("Pastel pink: {{c1::Interleaving}} improves transfer", fill: "#F8BBD0"),
                styledTopic("Light paper: {{c1::Elaborative interrogation}} deepens links", fill: "#FFFFFF")
            ]
        )
        root.style.fill = "#293245"
        var sheet = Sheet(title: "Cloze Surfaces", root: root)
        sheet.skeleton = .mindmap
        let store = MindStore(workbook: Workbook(sheets: [sheet]))

        let canvas = MapCanvas(frame: CGRect(x: 0, y: 0, width: 960, height: 560))
        canvas.store = store
        let window = NSWindow(
            contentRect: CGRect(x: -24_000, y: -24_000, width: 960, height: 560),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { canvas.store = nil; window.contentView = nil; window.close() }
        canvas.refresh()
        canvas.display()

        let captureDir = ProcessInfo.processInfo.environment["XMIND_WAVE6_CAPTURE_DIR"]
        if let captureDir, !captureDir.isEmpty {
            try saveRetinaPNG(canvas, size: CGSize(width: 960, height: 560),
                              to: "\(captureDir)/w6_03_cloze_accent_tint_surfaces.png")
        }
    }

    @MainActor
    func testRightEdgeTopicRevealMinimalShiftClearsFloatingAndInlineInspector() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let rightEdgeTopic = Topic(title: "Right Edge Target Topic")
        let branch = Topic(title: "Trailing Branch", children: [rightEdgeTopic])
        var sheet = Sheet(title: "Reveal", root: Topic(title: "Root", children: [branch]))
        sheet.skeleton = .right
        let store = MindStore(workbook: Workbook(sheets: [sheet]))
        store.select(rightEdgeTopic.id)

        let canvas = MapCanvas(frame: CGRect(x: 0, y: 0, width: 704, height: 600))
        canvas.store = store
        let window = NSWindow(
            contentRect: CGRect(x: -24_000, y: -24_000, width: 704, height: 600),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { canvas.store = nil; window.contentView = nil; window.close() }
        canvas.refresh()
        canvas.display()

        // Position the selected topic right near the trailing edge (maxX ≈ 670pt)
        let layout = MindLayout.compute(store.sheet)
        let topicFrame = try XCTUnwrap(layout.frames[rightEdgeTopic.id])
        canvas.camera.scale = 1.0
        canvas.camera.translation = CGPoint(x: 670 - topicFrame.maxX, y: 300 - topicFrame.midY)
        canvas.display()

        let captureDir = ProcessInfo.processInfo.environment["XMIND_WAVE6_CAPTURE_DIR"]
        if let captureDir, !captureDir.isEmpty {
            try saveRetinaPNG(canvas, size: CGSize(width: 704, height: 600),
                              to: "\(captureDir)/w6_04_right_edge_before_inspector.png")
        }

        let initialY = canvas.camera.translation.y
        // 1. Floating Inspector opens (trailingInspectorInset = 284pt)
        canvas.trailingInspectorInset = 284
        canvas.display()

        let revealedScreen = canvas.camera.screen(topicFrame)
        let safeMaxX = 704 - 284 - 24 // bounds.width - rightInset - revealInset
        XCTAssertLessThanOrEqual(revealedScreen.maxX, CGFloat(safeMaxX) + 1.0,
                                 "Right-edge topic must be revealed clear of floating Inspector")
        XCTAssertEqual(canvas.camera.translation.y, initialY, accuracy: 0.5,
                       "Minimal reveal must preserve vertical camera position when already inside safeRect")

        if let captureDir, !captureDir.isEmpty {
            try saveRetinaPNG(canvas, size: CGSize(width: 704, height: 600),
                              to: "\(captureDir)/w6_05_right_edge_revealed_clear_of_inspector.png")
        }

        // 2. Inline Inspector opens (horizontal setFrameSize shrink from 1000 -> 720)
        canvas.trailingInspectorInset = 0
        canvas.setFrameSize(CGSize(width: 1000, height: 600))
        canvas.camera.translation = CGPoint(x: 960 - topicFrame.maxX, y: 300 - topicFrame.midY)
        let inlineStartY = canvas.camera.translation.y
        canvas.setFrameSize(CGSize(width: 720, height: 600))
        let inlineScreen = canvas.camera.screen(topicFrame)
        XCTAssertLessThanOrEqual(inlineScreen.maxX, 720 - 24 + 1.0,
                                 "Right-edge topic must be revealed clear of inline Inspector after horizontal shrink")
        XCTAssertEqual(canvas.camera.translation.y, inlineStartY, accuracy: 0.5,
                       "Inline horizontal shrink reveal must preserve vertical camera position")
    }
}
