import XCTest
import Foundation
import CoreGraphics
import MindMapCore
import MindMapCodec

/// Behavioral regressions authored by M11. Manager owns compilation and execution.
/// Small fixtures exercise editing and persistence contracts without timing assertions.
final class V3RegressionTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v3-regression-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func assertTranslatedRect(
        _ actual: CGRect, from original: CGRect, by delta: CGPoint,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(actual.minX, original.minX + delta.x, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(actual.minY, original.minY + delta.y, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(actual.width, original.width, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(actual.height, original.height, accuracy: 0.001, file: file, line: line)
    }

    func testTaskProgressRollupUsesTerminalTasksAndPreservesManualMetadata() throws {
        var firstTask = TaskInfo()
        firstTask.progress = 0
        firstTask.start = "2026-01-01"
        var secondTask = TaskInfo()
        secondTask.progress = 100
        secondTask.due = "2026-02-01"
        var thirdTask = TaskInfo()
        thirdTask.progress = 20
        thirdTask.assignee = "Contributor"
        var first = Topic(title: "First")
        first.task = firstTask
        var second = Topic(title: "Second")
        second.task = secondTask
        var third = Topic(title: "Third")
        third.task = thirdTask
        var branchTask = TaskInfo()
        branchTask.progress = 99
        branchTask.assignee = "Branch owner"
        var tracked = Topic(title: "Tracked branch", children: [first, second])
        tracked.task = branchTask
        let untracked = Topic(title: "Untracked grouping", children: [third])
        var parentTask = TaskInfo()
        parentTask.progress = 5
        parentTask.start = "2026-01-15"
        parentTask.due = "2026-12-29"
        parentTask.assignee = "Project owner"
        var root = Topic(title: "Project", children: [tracked, untracked])
        root.task = parentTask
        var sheet = Sheet(root: root)

        XCTAssertEqual(root.derivedTaskProgress, 40,
                       "Terminal tasks have equal weight; parent aggregates must not be averaged again")
        sheet.rollUpTaskProgress()
        var expectedParent = parentTask
        expectedParent.progress = 40
        var expectedBranch = branchTask
        expectedBranch.progress = 50
        XCTAssertEqual(sheet.root.task, expectedParent)
        XCTAssertEqual(sheet.find(tracked.id)?.task, expectedBranch)
        let actualUntracked = try XCTUnwrap(sheet.find(untracked.id))
        XCTAssertNil(actualUntracked.task, "Grouping alone must not create a task")
        XCTAssertEqual(actualUntracked.derivedTaskProgress, 20)
        XCTAssertEqual(sheet.find(first.id)?.task, firstTask)
        XCTAssertEqual(sheet.find(second.id)?.task, secondTask)
        XCTAssertEqual(sheet.find(third.id)?.task, thirdTask)
        let rolledUp = sheet
        sheet.rollUpTaskProgress()
        XCTAssertEqual(sheet, rolledUp, "Progress rollup must be idempotent")
    }

    @MainActor
    func testStoreTaskMutationRollsUpProgressInTheSameUndoTransaction() {
        var first = Topic(title: "First")
        var firstTask = TaskInfo()
        firstTask.progress = 0
        first.task = firstTask
        var second = Topic(title: "Second")
        var secondTask = TaskInfo()
        secondTask.progress = 100
        second.task = secondTask
        var parentTask = TaskInfo()
        parentTask.progress = 50
        parentTask.start = "2026-01-15"
        parentTask.due = "2026-12-29"
        parentTask.assignee = "Project owner"
        var root = Topic(title: "Project", children: [first, second])
        root.task = parentTask
        let original = Workbook(sheets: [Sheet(root: root)])
        let store = MindStore(workbook: original)

        store.modifyTopic(first.id) { $0.task?.progress = 100 }
        var completedParent = parentTask
        completedParent.progress = 100
        XCTAssertEqual(store.sheet.root.task, completedParent)
        XCTAssertEqual(store.sheet.find(first.id)?.task?.progress, 100)
        XCTAssertTrue(store.isDirty)
        store.undo()
        XCTAssertEqual(store.workbook, original)
        XCTAssertFalse(store.canUndo, "A leaf edit and its parent progress update form one transaction")
        XCTAssertFalse(store.isDirty)
        store.redo()
        XCTAssertEqual(store.sheet.root.task, completedParent)
        XCTAssertEqual(store.sheet.find(first.id)?.task?.progress, 100)
    }

    func testTaskProgressFloorDoesNotCompleteAnIncompleteParent() {
        var almost = Topic(title: "Almost")
        almost.task = TaskInfo()
        almost.task?.progress = 99
        var complete = Topic(title: "Complete")
        complete.task = TaskInfo()
        complete.task?.progress = 100
        var root = Topic(title: "Project", children: [almost, complete])
        root.task = TaskInfo()
        root.task?.progress = 100
        var sheet = Sheet(root: root)

        XCTAssertEqual(root.derivedTaskProgress, 99)
        sheet.rollUpTaskProgress()
        XCTAssertEqual(sheet.root.task?.progress, 99)
        XCTAssertEqual(sheet.root.children.map { $0.task?.progress }, [99, 100])
    }

    func testParentTaskCascadePreservesMetadataAndUntrackedTopics() {
        func task(_ progress: Int, _ owner: String) -> TaskInfo {
            var value = TaskInfo()
            value.progress = progress
            value.start = "2026-01-15"
            value.due = "2026-12-29"
            value.assignee = owner
            return value
        }
        let note = Topic(title: "Untracked note")
        var first = Topic(title: "First terminal", children: [note])
        first.task = task(17, "First owner")
        var second = Topic(title: "Second terminal")
        second.task = task(81, "Second owner")
        let grouping = Topic(title: "Untracked grouping", children: [second])
        var target = Topic(title: "Target", children: [first, grouping])
        target.task = task(49, "Target owner")
        var outside = Topic(title: "Outside target")
        outside.task = task(44, "Outside owner")
        var root = Topic(title: "Root", children: [target, outside])
        root.task = task(5, "Root owner") // Deliberately stale for the rejected-ID check.
        var sheet = Sheet(root: root)
        let original = sheet

        XCTAssertFalse(sheet.setTaskProgress(100, for: UUID()))
        XCTAssertEqual(sheet, original, "An unknown target must not apply unrelated rollup")
        for (requested, applied) in [(100, 100), (37, 37), (0, 0), (150, 100), (-10, 0)] {
            XCTAssertTrue(sheet.setTaskProgress(requested, for: target.id))
            var expected = original
            expected.update(first.id) { $0.task?.progress = applied }
            expected.update(second.id) { $0.task?.progress = applied }
            expected.update(target.id) { $0.task?.progress = applied }
            expected.update(root.id) { $0.task?.progress = (2 * applied + 44) / 3 }
            XCTAssertEqual(sheet, expected,
                           "Only terminal progress and ancestor rollup may change")
            XCTAssertNil(sheet.find(grouping.id)?.task)
            XCTAssertNil(sheet.find(note.id)?.task)
            XCTAssertEqual(sheet.find(outside.id), outside)
        }
    }

    @MainActor
    func testTaskCascadeIsOneUndoStepAndNoOpsPreserveRedo() {
        var first = Topic(title: "Almost")
        first.task = TaskInfo()
        first.task?.progress = 99
        var second = Topic(title: "Complete")
        second.task = TaskInfo()
        second.task?.progress = 100
        var root = Topic(title: "Project", children: [first, second])
        root.task = TaskInfo()
        root.task?.progress = 99
        root.task?.assignee = "Owner"
        root.task?.start = "2026-01-15"
        root.task?.due = "2026-12-29"
        let store = MindStore(workbook: Workbook(sheets: [Sheet(root: root)]))
        store.selection = [first.id]
        let original = store.workbook

        XCTAssertTrue(store.setTaskProgress(100, for: root.id))
        XCTAssertEqual(store.sheet.root.children.map { $0.task?.progress }, [100, 100])
        XCTAssertEqual(store.sheet.root.task?.progress, 100)
        let completed = store.workbook
        let completedRevision = store.revision
        XCTAssertTrue(store.setTaskProgress(100, for: root.id))
        XCTAssertFalse(store.setTaskProgress(25, for: UUID()))
        XCTAssertEqual(store.workbook, completed)
        XCTAssertEqual(store.revision, completedRevision)
        store.undo()
        XCTAssertEqual(store.workbook, original)
        XCTAssertEqual(store.selection, Set([first.id]))
        XCTAssertFalse(store.canUndo, "Parent cascade and rollup must form one history entry")
        XCTAssertFalse(store.isDirty)
        XCTAssertTrue(store.canRedo)
        let undoRevision = store.revision
        XCTAssertTrue(store.setTaskProgress(99, for: first.id))
        XCTAssertFalse(store.setTaskProgress(25, for: UUID()))
        XCTAssertEqual(store.revision, undoRevision)
        XCTAssertEqual(store.workbook, original)
        XCTAssertTrue(store.canRedo)
        store.redo()
        XCTAssertEqual(store.workbook, completed)
    }

    @MainActor
    func testSavedStateIdentitySurvivesUndoRedo() {
        let store = MindStore(workbook: Workbook(sheets: [Sheet(root: Topic(title: "Original"))]))
        let id = store.sheet.root.id
        XCTAssertFalse(store.isDirty)
        store.rename(id, "Saved")
        store.markSaved()
        XCTAssertFalse(store.isDirty)
        store.rename(id, "Later")
        XCTAssertTrue(store.isDirty)

        let revision = store.revision
        store.undo()
        XCTAssertEqual(store.sheet.root.title, "Saved")
        XCTAssertFalse(store.isDirty, "Undo to the saved document must clear the dirty indicator")
        XCTAssertGreaterThan(store.revision, revision)
        store.undo()
        XCTAssertEqual(store.sheet.root.title, "Original")
        XCTAssertTrue(store.isDirty)
        store.redo()
        XCTAssertEqual(store.sheet.root.title, "Saved")
        XCTAssertFalse(store.isDirty)
        store.redo()
        XCTAssertEqual(store.sheet.root.title, "Later")
        XCTAssertTrue(store.isDirty)
    }

    @MainActor
    func testRejectedAndNoOpTransactionsPreserveRedo() {
        let store = MindStore(workbook: Workbook(sheets: [Sheet(root: Topic(title: "Original"))]))
        let id = store.sheet.root.id
        store.rename(id, "Changed")
        store.undo()
        let before = store.workbook
        let revision = store.revision

        store.rename(id, "Original")
        store.modifyTopic(UUID()) { $0.title = "Missing" }
        store.transact { $0.sheets.removeAll() }

        XCTAssertEqual(store.workbook, before)
        XCTAssertEqual(store.revision, revision)
        XCTAssertFalse(store.canUndo)
        XCTAssertTrue(store.canRedo, "A rejected/no-op edit must not discard the redo branch")
        XCTAssertFalse(store.isDirty)
        store.redo()
        XCTAssertEqual(store.sheet.root.title, "Changed")
    }

    @MainActor
    func testRejectedStoreMovesPreserveSelectionAndHistory() {
        let leaf = Topic(title: "Leaf")
        let branch = Topic(title: "Branch", children: [leaf])
        let survivor = Topic(title: "Survivor")
        let root = Topic(title: "Root", children: [branch, survivor])
        let book = Workbook(sheets: [Sheet(root: root)])
        let attempts: [(String, UUID, UUID)] = [
            ("unknown topic", UUID(), root.id),
            ("unknown destination", branch.id, UUID()),
            ("cycle", branch.id, leaf.id),
            ("root", root.id, survivor.id)
        ]

        for (label, moving, destination) in attempts {
            let store = MindStore(workbook: book)
            store.select(survivor.id)
            store.move(moving, to: destination)
            XCTAssertEqual(store.workbook, book, label)
            XCTAssertEqual(store.selection, Set([survivor.id]), label)
            XCTAssertFalse(store.canUndo, label)
            XCTAssertFalse(store.canRedo, label)
            XCTAssertFalse(store.isDirty, label)
            XCTAssertEqual(store.revision, 0, label)
        }
    }

    @MainActor
    func testSheetDeletionUndoRestoresSelectedTopicAndSheet() {
        let child = Topic(title: "Selected")
        let first = Sheet(title: "First")
        let second = Sheet(title: "Second", root: Topic(title: "Second root", children: [child]))
        let book = Workbook(sheets: [first, second])
        let store = MindStore(workbook: book)
        store.switchSheet(1)
        store.select(child.id)

        store.deleteSheet(1)
        XCTAssertEqual(store.workbook.sheets.map(\.id), [first.id])
        XCTAssertEqual(store.sheet.id, first.id)
        store.undo()
        XCTAssertEqual(store.workbook, book)
        XCTAssertEqual(store.sheetIndex, 1)
        XCTAssertEqual(store.sheet.id, second.id)
        XCTAssertEqual(store.selection, Set([child.id]))
        store.redo()
        XCTAssertEqual(store.workbook.sheets.map(\.id), [first.id])
        XCTAssertEqual(store.sheetIndex, 0)
        XCTAssertEqual(store.selection, Set([first.root.id]))
    }

    @MainActor
    func testDeletingSelectedAncestorAndDescendantRepairsAnnotationsAndUndoesAtomically() {
        let leaf = Topic(title: "Deleted descendant")
        let branch = Topic(title: "Deleted branch", children: [leaf])
        let kept = Topic(title: "Kept")
        var active = Sheet(title: "Active", root: Topic(title: "Root", children: [branch, kept]))
        let removedRelation = Relationship(source: leaf.id, target: kept.id, title: "Removed")
        let keptRelation = Relationship(source: active.root.id, target: kept.id, title: "Retained")
        let partialBoundary = Boundary(topics: [branch.id, kept.id], title: "Partial boundary")
        let emptyBoundary = Boundary(topics: [leaf.id], title: "Empty boundary")
        let partialSummary = Summary(topics: [leaf.id, kept.id], title: "Partial summary")
        let emptySummary = Summary(topics: [branch.id], title: "Empty summary")
        active.relationships = [removedRelation, keptRelation]
        active.boundaries = [partialBoundary, emptyBoundary]
        active.summaries = [partialSummary, emptySummary]
        let other = Sheet(title: "Other sheet")
        let original = Workbook(sheets: [active, other])
        let store = MindStore(workbook: original)
        let selected = Set([branch.id, leaf.id])
        store.selection = selected
        store.editingID = leaf.id
        store.focusID = leaf.id

        store.deleteSelection()
        XCTAssertNil(store.editingID, "Deleting the edited topic must dismiss its editor")
        XCTAssertNil(store.focusID, "Focus must not reference a deleted topic")
        XCTAssertEqual(store.sheet.root.children.map(\.id), [kept.id])
        XCTAssertEqual(store.sheet.relationships, [keptRelation])
        XCTAssertEqual(store.sheet.boundaries.map(\.id), [partialBoundary.id])
        XCTAssertEqual(store.sheet.boundaries.first?.topics, [kept.id])
        XCTAssertEqual(store.sheet.summaries.map(\.id), [partialSummary.id])
        XCTAssertEqual(store.sheet.summaries.first?.topics, [kept.id])
        XCTAssertEqual(store.workbook.sheets[1], other)
        XCTAssertEqual(store.selection, Set([active.root.id]))

        store.undo()
        XCTAssertEqual(store.workbook, original)
        XCTAssertEqual(store.selection, selected)
        XCTAssertFalse(store.canUndo, "The deletion must be a single undo operation")
        XCTAssertFalse(store.isDirty)
    }

    func testDuplicatedSheetRemapsAttachedFloatingAndAnnotationIdentities() throws {
        var leaf = Topic(title: "Leaf")
        leaf.foreignID = "external-leaf"
        var branch = Topic(title: "Branch", children: [leaf])
        branch.foreignID = "external-branch"
        var floating = Topic(title: "Floating", children: [Topic(title: "Floating leaf")])
        floating.foreignID = "external-floating"
        var original = Sheet(title: "Plan", root: Topic(title: "Root", children: [branch]))
        original.foreignID = "external-sheet"
        original.root.foreignID = "external-root"
        original.floating = [floating]
        var relation = Relationship(source: leaf.id, target: floating.id, title: "Cross-tree")
        relation.control1 = CGPoint(x: 20, y: -30)
        relation.control2 = CGPoint(x: 70, y: 90)
        original.relationships = [relation]
        original.boundaries = [Boundary(topics: [branch.id, floating.id], title: "Group")]
        original.summaries = [Summary(topics: [leaf.id, floating.children[0].id], title: "Outcome")]

        let copy = original.duplicated()
        let oldIDs = Set(original.allTopics.map(\.id))
        let newIDs = Set(copy.allTopics.map(\.id))
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertEqual(copy.title, "Plan Copy")
        XCTAssertNil(copy.foreignID)
        XCTAssertEqual(copy.allTopics.map(\.title), original.allTopics.map(\.title))
        XCTAssertEqual(newIDs.count, oldIDs.count)
        XCTAssertTrue(oldIDs.isDisjoint(with: newIDs))
        XCTAssertTrue(copy.allTopics.allSatisfy { $0.foreignID == nil })

        let mapping = Dictionary(uniqueKeysWithValues: zip(original.allTopics, copy.allTopics).map {
            ($0.0.id, $0.1.id)
        })
        let copiedRelation = try XCTUnwrap(copy.relationships.first)
        XCTAssertNotEqual(copiedRelation.id, relation.id)
        XCTAssertEqual(copiedRelation.source, try XCTUnwrap(mapping[leaf.id]))
        XCTAssertEqual(copiedRelation.target, try XCTUnwrap(mapping[floating.id]))
        XCTAssertEqual(copiedRelation.title, relation.title)
        XCTAssertEqual(copiedRelation.control1, relation.control1)
        XCTAssertEqual(copiedRelation.control2, relation.control2)
        let copiedBoundary = try XCTUnwrap(copy.boundaries.first)
        let copiedSummary = try XCTUnwrap(copy.summaries.first)
        XCTAssertNotEqual(copiedBoundary.id, original.boundaries[0].id)
        XCTAssertNotEqual(copiedSummary.id, original.summaries[0].id)
        XCTAssertEqual(copiedBoundary.topics, original.boundaries[0].topics.compactMap { mapping[$0] })
        XCTAssertEqual(copiedSummary.topics, original.summaries[0].topics.compactMap { mapping[$0] })
        XCTAssertTrue(Set(copiedBoundary.topics + copiedSummary.topics).isSubset(of: newIDs))
    }

    @MainActor
    func testInactiveSheetChangesPreserveActiveContextThroughUndoRedo() {
        let selected = Topic(title: "Selected")
        let first = Sheet(title: "Before")
        let active = Sheet(title: "Active", root: Topic(title: "Root", children: [selected]))
        let last = Sheet(title: "After")
        let original = Workbook(sheets: [first, active, last])
        for reorder in [false, true] {
            let label = reorder ? "reorder" : "delete"
            let store = MindStore(workbook: original)
            store.switchSheet(1)
            store.select(selected.id)
            if reorder { store.reorderSheet(0, 2) }
            else { store.deleteSheet(0) }

            let expected = reorder ? [active.id, last.id, first.id] : [active.id, last.id]
            XCTAssertEqual(store.workbook.sheets.map(\.id), expected, label)
            XCTAssertEqual(store.sheet.id, active.id, label)
            XCTAssertEqual(store.sheetIndex, 0, label)
            XCTAssertEqual(store.selection, Set([selected.id]), label)
            store.undo()
            XCTAssertEqual(store.workbook, original, label)
            XCTAssertEqual(store.sheetIndex, 1, label)
            XCTAssertEqual(store.selection, Set([selected.id]), label)
            store.redo()
            XCTAssertEqual(store.workbook.sheets.map(\.id), expected, label)
            XCTAssertEqual(store.sheet.id, active.id, label)
            XCTAssertEqual(store.sheetIndex, 0, label)
            XCTAssertEqual(store.selection, Set([selected.id]), label)
        }
    }

    func testDuplicatingSheetRemapsInternalLinksAndPreservesExternalLinks() throws {
        var target = Topic(title: "Floating target")
        target.foreignID = "foreign target"
        let outsideID = UUID()
        var uuidLink = Topic(title: "UUID link")
        uuidLink.link = "xmind:#" + target.id.uuidString
        var foreignLink = Topic(title: "Foreign link")
        foreignLink.link = "xmind:#foreign%20target"
        var externalLink = Topic(title: "Web link")
        externalLink.link = "https://example.com/reference?q=map#topic"
        var outsideLink = Topic(title: "Outside-copy link")
        outsideLink.link = "xmind:#" + outsideID.uuidString
        var sheet = Sheet(root: Topic(title: "Root", children: [
            uuidLink, foreignLink, externalLink, outsideLink
        ]))
        target.link = "xmind:#" + sheet.root.id.uuidString
        sheet.floating = [target]

        let copied = sheet.duplicated()
        let copiedTarget = try XCTUnwrap(copied.floating.first)
        let expected: [String?] = [
            "xmind:#" + copiedTarget.id.uuidString,
            "xmind:#" + copiedTarget.id.uuidString,
            externalLink.link,
            outsideLink.link
        ]
        XCTAssertEqual(copied.root.children.map(\.link), expected)
        XCTAssertEqual(copiedTarget.link, "xmind:#" + copied.root.id.uuidString)
        XCTAssertNil(copiedTarget.foreignID)
        XCTAssertNotEqual(copiedTarget.id, target.id)
        XCTAssertEqual(sheet.root.children.map(\.link), [
            uuidLink.link, foreignLink.link, externalLink.link, outsideLink.link
        ])
    }

    func testFloatingPackingHonorsAttachedAnchorsAndFreePositionToggle() throws {
        var moved = Topic(title: "Moved branch", children: [
            Topic(title: "First descendant"), Topic(title: "Second descendant")
        ])
        moved.skeleton = .organization
        moved.position = CGPoint(x: 400, y: 1_400)
        var anchored = Topic(title: "Anchored floating branch", children: [
            Topic(title: "Floating descendant")
        ])
        anchored.position = CGPoint(x: -900, y: 800)
        let packed = Topic(title: "Automatically packed branch", children: [
            Topic(title: "Packed descendant")
        ])
        var sheet = Sheet(root: Topic(title: "Root", children: [
            moved, Topic(title: "Automatic attached branch")
        ]))
        sheet.skeleton = .right
        sheet.floating = [anchored, packed]
        sheet.options.freePosition = true

        let free = MindLayout.compute(sheet)
        let movedFrame = try XCTUnwrap(free.frames[moved.id])
        let anchoredFrame = try XCTUnwrap(free.frames[anchored.id])
        XCTAssertEqual(movedFrame.midX, 400, accuracy: 0.001)
        XCTAssertEqual(movedFrame.midY, 1_400, accuracy: 0.001)
        XCTAssertEqual(anchoredFrame.midX, -900, accuracy: 0.001)
        XCTAssertEqual(anchoredFrame.midY, 800, accuracy: 0.001)
        let occupiedIDs = sheet.root.flattened.map(\.id) + anchored.flattened.map(\.id)
        let occupied = occupiedIDs.compactMap { free.frames[$0] }.reduce(CGRect.null) { $0.union($1) }
        let packedBounds = packed.flattened.compactMap { free.frames[$0.id] }
            .reduce(CGRect.null) { $0.union($1) }
        XCTAssertFalse(occupied.isNull)
        XCTAssertFalse(packedBounds.isNull)
        XCTAssertGreaterThan(packedBounds.minY, occupied.maxY,
                             "An automatic floating tree must clear the moved attached subtree")
        XCTAssertEqual(Set(free.frames.keys), Set(sheet.allTopics.map(\.id)))

        sheet.options.freePosition = false
        let constrained = MindLayout.compute(sheet)
        var withoutAttachedAnchor = sheet
        withoutAttachedAnchor.root.children[0].position = nil
        XCTAssertEqual(constrained.frames, MindLayout.compute(withoutAttachedAnchor).frames)
        let retainedFloating = try XCTUnwrap(constrained.frames[anchored.id])
        XCTAssertEqual(retainedFloating.midX, -900, accuracy: 0.001)
        XCTAssertEqual(retainedFloating.midY, 800, accuracy: 0.001)
    }

    func testNonfinitePositionsFallBackToAutomaticLayout() {
        var baseline = Sheet(root: Topic(title: "Root", children: [
            Topic(title: "Branch A", children: [Topic(title: "A.1")]),
            Topic(title: "Branch B", children: [Topic(title: "B.1")])
        ]))
        baseline.skeleton = .right
        baseline.floating = [
            Topic(title: "Floating A", children: [Topic(title: "FA.1")]), Topic(title: "Floating B")
        ]
        baseline.options.freePosition = true
        let expected = MindLayout.compute(baseline)
        let expectedScene = StructureGeometry.compute(baseline, layout: expected)
        let invalidAnchors: [CGPoint] = [
            CGPoint(x: CGFloat.nan, y: 0),
            CGPoint(x: 0, y: CGFloat.infinity),
            CGPoint(x: -CGFloat.infinity, y: CGFloat.nan)
        ]
        for invalid in invalidAnchors {
            var sheet = baseline
            sheet.root.position = invalid
            sheet.root.children[0].position = invalid
            sheet.root.children[1].children[0].position = invalid
            for index in sheet.floating.indices { sheet.floating[index].position = invalid }
            let actual = MindLayout.compute(sheet)
            XCTAssertEqual(actual.frames, expected.frames)
            XCTAssertEqual(actual.edges, expected.edges)
            XCTAssertEqual(actual.cellGroups, expected.cellGroups)
            let scene = StructureGeometry.compute(sheet, layout: actual)
            XCTAssertEqual(scene.connections, expectedScene.connections)
            XCTAssertTrue(scene.decorations.isEmpty)
            XCTAssertTrue(actual.frames.values.allSatisfy {
                $0.minX.isFinite && $0.minY.isFinite && $0.maxX.isFinite && $0.maxY.isFinite
                    && $0.width > 0 && $0.height > 0
            })
        }
    }

    func testNestedMixedTableGeometryTranslatesWithRootAnchor() throws {
        var vertical = Topic(title: "Delivery", children: [
            Topic(title: "Package"), Topic(title: "Release")
        ])
        vertical.skeleton = .treeTableVertical
        var table = Topic(title: "Milestones", children: [
            Topic(title: "Design", children: [Topic(title: "Review"), Topic(title: "Approve")]),
            vertical
        ])
        table.skeleton = .treeTable
        var organization = Topic(title: "Escalation", children: [
            Topic(title: "Owner A"), Topic(title: "Owner B")
        ])
        organization.skeleton = .organizationUp
        var sheet = Sheet(root: Topic(title: "Mixed table", children: [table, organization]))
        sheet.skeleton = .matrix
        let original = MindLayout.compute(sheet)
        let originalScene = StructureGeometry.compute(sheet, layout: original)
        XCTAssertNotNil(original.cellGroups[sheet.root.id])
        XCTAssertNotNil(original.cellGroups[table.id])
        XCTAssertNotNil(original.cellGroups[vertical.id])
        XCTAssertEqual(Set(original.frames.keys), Set(sheet.allTopics.map(\.id)))

        let delta = CGPoint(x: 800, y: -300)
        sheet.root.position = delta
        let translated = MindLayout.compute(sheet)
        let translatedScene = StructureGeometry.compute(sheet, layout: translated)
        XCTAssertEqual(Set(translated.frames.keys), Set(original.frames.keys))
        XCTAssertEqual(Set(translated.edges), Set(original.edges))
        XCTAssertEqual(Set(translated.cellGroups.keys), Set(original.cellGroups.keys))
        for (id, frame) in original.frames {
            assertTranslatedRect(try XCTUnwrap(translated.frames[id]), from: frame, by: delta)
        }
        for (owner, group) in original.cellGroups {
            let actualGroup = try XCTUnwrap(translated.cellGroups[owner])
            XCTAssertEqual(Set(actualGroup.keys), Set(group.keys))
            for (id, cell) in group {
                assertTranslatedRect(try XCTUnwrap(actualGroup[id]), from: cell, by: delta)
            }
        }
        let byEdge = Dictionary(
            translatedScene.connections.map { (LayoutEdge(parent: $0.parent, child: $0.child), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        XCTAssertEqual(translatedScene.connections.count, originalScene.connections.count)
        XCTAssertEqual(byEdge.count, translatedScene.connections.count)
        for connection in originalScene.connections {
            let key = LayoutEdge(parent: connection.parent, child: connection.child)
            let actual = try XCTUnwrap(byEdge[key])
            XCTAssertEqual(actual.kind, connection.kind)
            XCTAssertEqual(actual.skeleton, connection.skeleton)
            XCTAssertEqual(actual.points.count, connection.points.count)
            for (point, originalPoint) in zip(actual.points, connection.points) {
                XCTAssertEqual(point.x, originalPoint.x + delta.x, accuracy: 0.001)
                XCTAssertEqual(point.y, originalPoint.y + delta.y, accuracy: 0.001)
            }
        }
        assertTranslatedRect(translated.bounds, from: original.bounds, by: delta)
        assertTranslatedRect(translatedScene.bounds, from: originalScene.bounds, by: delta)
    }

    func testMixedTreeTableCellsContainDescendantsWithoutAutomaticOverlap() throws {
        let configurations: [(Skeleton, Bool)] = [
            (.treeTable, false), (.treeTable, true),
            (.treeTableVertical, false), (.treeTableVertical, true)
        ]
        for (kind, compact) in configurations {
            let opposite: Skeleton = kind == .treeTable ? .treeTableVertical : .treeTable
            let mixedModes: [Skeleton] = [.left, .right, .mindmap, .organizationUp, .matrix, opposite]
            let mixed = mixedModes.enumerated().map { index, mode -> Topic in
                var branch = Topic(title: "Mixed \(mode.rawValue)", children: (0..<3).map { childIndex in
                    Topic(title: "Branch \(index).\(childIndex)", children: [
                        Topic(title: "Long descendant \(index).\(childIndex) 内容")
                    ])
                })
                branch.skeleton = mode
                return branch
            }
            let pureA = Topic(title: "Pure A", children: [
                Topic(title: "A short"), Topic(title: "A substantially wider table entry")
            ])
            let pureB = Topic(title: "Pure B with a wider heading", children: [
                Topic(title: "B short"), Topic(title: "B another entry")
            ])
            var sheet = Sheet(root: Topic(title: "Mixed terminal cells", children: [pureA] + mixed + [pureB]))
            sheet.skeleton = kind
            sheet.options.freePosition = false
            sheet.options.compact = compact
            let layout = MindLayout.compute(sheet)
            let scene = StructureGeometry.compute(sheet, layout: layout)
            let repeated = MindLayout.compute(sheet)
            XCTAssertEqual(repeated.frames, layout.frames,
                           "\(kind.rawValue), compact=\(compact): repeated topic geometry changed")
            XCTAssertEqual(repeated.cellGroups, layout.cellGroups,
                           "\(kind.rawValue), compact=\(compact): repeated cell geometry changed")
            let topics = sheet.allTopics
            let expectedEdges = Set(topics.flatMap { parent in
                parent.children.map { LayoutEdge(parent: parent.id, child: $0.id) }
            })
            XCTAssertEqual(Set(layout.frames.keys), Set(topics.map(\.id)))
            XCTAssertEqual(Set(layout.edges), expectedEdges)
            XCTAssertEqual(layout.edges.count, expectedEdges.count)
            XCTAssertEqual(Set(scene.connections.map {
                LayoutEdge(parent: $0.parent, child: $0.child)
            }), expectedEdges)
            XCTAssertEqual(scene.connections.count, expectedEdges.count)

            let rootGroup = try XCTUnwrap(layout.cellGroups[sheet.root.id])
            for branch in mixed {
                let cell = try XCTUnwrap(rootGroup[branch.id])
                let descendants = branch.flattened
                let descendantFrames = try descendants.map { try XCTUnwrap(layout.frames[$0.id]) }
                var envelope = descendantFrames.reduce(CGRect.null) { $0.union($1) }
                // Nested cell borders occupy space beyond their topic rectangles.
                for descendant in descendants {
                    if let nestedGroup = layout.cellGroups[descendant.id] {
                        for nestedCell in nestedGroup.values { envelope = envelope.union(nestedCell) }
                    }
                }
                XCTAssertFalse(envelope.isNull)
                XCTAssertTrue(cell.insetBy(dx: -0.001, dy: -0.001).contains(envelope),
                              "\(kind.rawValue), compact=\(compact): terminal cell clips \(branch.title)")
            }
            let frames = try topics.map { try XCTUnwrap(layout.frames[$0.id]) }
            for first in frames.indices {
                for second in frames.indices where second > first {
                    let intersection = frames[first].intersection(frames[second])
                    XCTAssertTrue(intersection.isNull || intersection.width <= 0.001 || intersection.height <= 0.001,
                                  "\(kind.rawValue): \(topics[first].title) overlaps \(topics[second].title)")
                }
            }

            // Mixed branches must preserve shared row/column boundaries in pure table branches.
            let depthOneCells = [
                try XCTUnwrap(rootGroup[pureA.id]), try XCTUnwrap(rootGroup[pureB.id])
            ]
            let rootCell = try XCTUnwrap(rootGroup[sheet.root.id])
            for cell in depthOneCells {
                if kind == .treeTable {
                    XCTAssertEqual(cell.minX, rootCell.maxX, accuracy: 0.001,
                                   "A mixed neighbor must not shift the pure table's next column")
                } else {
                    XCTAssertEqual(cell.minY, rootCell.maxY, accuracy: 0.001,
                                   "A mixed neighbor must not shift the pure table's next row")
                }
            }
            var depthTwoCells: [CGRect] = []
            for branch in [pureA, pureB] {
                let group = try XCTUnwrap(layout.cellGroups[branch.id])
                for child in branch.children { depthTwoCells.append(try XCTUnwrap(group[child.id])) }
            }
            for cells in [depthOneCells, depthTwoCells] {
                let reference = try XCTUnwrap(cells.first)
                for cell in cells.dropFirst() {
                    if kind == .treeTable {
                        XCTAssertEqual(cell.minX, reference.minX, accuracy: 0.001)
                        XCTAssertEqual(cell.maxX, reference.maxX, accuracy: 0.001)
                    } else {
                        XCTAssertEqual(cell.minY, reference.minY, accuracy: 0.001)
                        XCTAssertEqual(cell.maxY, reference.maxY, accuracy: 0.001)
                    }
                }
            }
        }
    }

    func testMovedUpTimelineMilestoneRetainsUpwardInheritedStructure() throws {
        let grandchildren = [
            Topic(title: "First milestone detail"), Topic(title: "Second milestone detail")
        ]
        let milestone = Topic(title: "Moved milestone", children: grandchildren)
        let untouched = Topic(title: "Untouched milestone", children: [Topic(title: "Untouched detail")])
        var sheet = Sheet(root: Topic(title: "Up timeline", children: [milestone, untouched]))
        sheet.skeleton = .timelineHorizontalUp
        sheet.options.freePosition = true
        XCTAssertNil(sheet.root.children[0].skeleton)
        let automatic = MindLayout.compute(sheet)
        let automaticScene = StructureGeometry.compute(sheet, layout: automatic)
        let automaticRoot = try XCTUnwrap(automatic.frames[sheet.root.id])
        let automaticMilestone = try XCTUnwrap(automatic.frames[milestone.id])
        XCTAssertLessThan(automaticMilestone.maxY, automaticRoot.minY)
        let grandchildIDs = Set(grandchildren.map(\.id))
        let originalConnections = automaticScene.connections.filter { $0.parent == milestone.id }
        XCTAssertEqual(Set(originalConnections.map(\.child)), grandchildIDs)
        XCTAssertEqual(originalConnections.count, grandchildren.count)
        for connection in originalConnections { XCTAssertEqual(connection.skeleton, .organizationUp) }

        // An absolute position changes placement, not inherited structure.
        sheet.root.children[0].position = CGPoint(x: 320, y: 600)
        let moved = MindLayout.compute(sheet)
        let movedScene = StructureGeometry.compute(sheet, layout: moved)
        let movedRoot = try XCTUnwrap(moved.frames[sheet.root.id])
        let movedMilestone = try XCTUnwrap(moved.frames[milestone.id])
        XCTAssertEqual(movedMilestone.midX, 320, accuracy: 0.001)
        XCTAssertEqual(movedMilestone.midY, 600, accuracy: 0.001)
        XCTAssertGreaterThan(movedMilestone.minY, movedRoot.maxY)
        for grandchild in grandchildren {
            let frame = try XCTUnwrap(moved.frames[grandchild.id])
            XCTAssertLessThan(frame.maxY, movedMilestone.minY,
                              "Upward layout must survive crossing the timeline axis")
        }
        XCTAssertEqual(Set(moved.frames.keys), Set(automatic.frames.keys))
        XCTAssertEqual(Set(moved.edges), Set(automatic.edges))
        let movedConnections = movedScene.connections.filter { $0.parent == milestone.id }
        XCTAssertEqual(Set(movedConnections.map(\.child)), grandchildIDs)
        XCTAssertEqual(movedConnections.count, grandchildren.count)
        for connection in movedConnections {
            XCTAssertEqual(connection.skeleton, .organizationUp,
                           "World position must not change inherited structure")
        }
        let timelineConnection = try XCTUnwrap(movedScene.connections.first {
            $0.parent == sheet.root.id && $0.child == milestone.id
        })
        XCTAssertEqual(timelineConnection.skeleton, .timelineHorizontalUp)
    }

    func testDeepNumberingUsesDisplayedTitleSizeAndLeavesRootsUnchanged() throws {
        var chain = Topic(title: "X")
        chain.style.fontName = "Menlo"
        chain.style.fontSize = 24
        let deepestID = chain.id
        for _ in 1..<16 {
            var parent = Topic(title: "X", children: [chain])
            parent.style = chain.style
            chain = parent
        }
        var floatingChild = Topic(title: "X")
        floatingChild.style.fontName = "Menlo"
        floatingChild.style.fontSize = 24
        let floating = Topic(title: "Floating root", children: [floatingChild])
        var plain = Sheet(root: Topic(title: "Root", children: [chain]))
        plain.skeleton = .right
        plain.floating = [floating]
        let plainLayout = MindLayout.compute(plain)
        var numbered = plain
        numbered.options.numbering = true
        let numberedLayout = MindLayout.compute(numbered)

        // Compare against the same visible text through the ordinary title path.
        var literal = plain
        for (index, topic) in chain.flattened.enumerated() {
            let prefix = Array(repeating: "1", count: index + 1).joined(separator: ".")
            XCTAssertTrue(literal.update(topic.id) { $0.title = prefix + "  X" })
        }
        XCTAssertTrue(literal.update(floatingChild.id) { $0.title = "1  X" })
        let literalLayout = MindLayout.compute(literal)
        XCTAssertEqual(Set(numberedLayout.frames.keys), Set(literalLayout.frames.keys))
        for topic in plain.allTopics {
            let actual = try XCTUnwrap(numberedLayout.frames[topic.id])
            let expected = try XCTUnwrap(literalLayout.frames[topic.id])
            XCTAssertEqual(actual.size, expected.size, topic.title)
        }
        for rootID in [plain.root.id, floating.id] {
            let actual = try XCTUnwrap(numberedLayout.frames[rootID])
            let original = try XCTUnwrap(plainLayout.frames[rootID])
            XCTAssertEqual(actual.size, original.size, "Roots must not receive numbering prefixes")
        }
        let numberedLeaf = try XCTUnwrap(numberedLayout.frames[deepestID])
        let plainLeaf = try XCTUnwrap(plainLayout.frames[deepestID])
        XCTAssertGreaterThan(numberedLeaf.height, plainLeaf.height,
                             "A deep prefix must wrap instead of overflowing a short-title frame")
        numbered.options.numbering = false
        XCTAssertEqual(MindLayout.compute(numbered).frames, plainLayout.frames,
                       "Disabling numbering restores the original layout dimensions and placement")
    }

    func testMultiDigitNumberingIncludesTheCompleteSiblingPrefixWidth() throws {
        let children = (0..<12).map { _ -> Topic in
            var topic = Topic(title: "X")
            topic.style.fontName = "Menlo"
            topic.style.fontSize = 36
            return topic
        }
        var sheet = Sheet(root: Topic(title: "Root", children: children))
        sheet.skeleton = .right
        sheet.options.numbering = true
        let numbered = MindLayout.compute(sheet)
        var literal = sheet
        literal.options.numbering = false
        for index in literal.root.children.indices {
            literal.root.children[index].title = "\(index + 1)  X"
        }
        let expected = MindLayout.compute(literal)
        for child in children {
            let actualFrame = try XCTUnwrap(numbered.frames[child.id])
            let expectedFrame = try XCTUnwrap(expected.frames[child.id])
            XCTAssertEqual(actualFrame.size, expectedFrame.size)
        }
        let ninth = try XCTUnwrap(numbered.frames[children[8].id])
        let twelfth = try XCTUnwrap(numbered.frames[children[11].id])
        XCTAssertGreaterThan(twelfth.width, ninth.width,
                             "The second digit must contribute to a frame wider than its minimum")
    }

    func testMovedBalancedBranchesPreserveCanonicalModesAndExplicitOverrides() throws {
        let heavy = Topic(title: "Heavy", children: (0..<6).map { Topic(title: "Detail \($0)") })
        let light = Topic(title: "Light", children: [Topic(title: "Light detail")])
        let other = Topic(title: "Other", children: [Topic(title: "Other detail")])
        var overridden = Topic(title: "Explicit up", children: [Topic(title: "Up detail")])
        overridden.skeleton = .organizationUp
        let branches = [heavy, light, other, overridden]

        for skeleton in [Skeleton.mindmap, .clockwise, .counterclockwise] {
            for autoBalance in [true, false] {
                var sheet = Sheet(root: Topic(title: "Root", children: branches))
                sheet.skeleton = skeleton
                sheet.options.autoBalance = autoBalance
                sheet.options.freePosition = true
                let context = "\(skeleton.rawValue), autoBalance=\(autoBalance)"
                let expectedModes: [Skeleton]
                if skeleton == .counterclockwise {
                    expectedModes = [.left, .left, .right, .organizationUp]
                } else if skeleton == .mindmap && autoBalance {
                    // Six visible leaves in the first branch require a 1/3 branch split.
                    expectedModes = [.right, .left, .left, .organizationUp]
                } else {
                    expectedModes = [.right, .right, .left, .organizationUp]
                }
                let automaticSheet = sheet
                let automatic = MindLayout.compute(automaticSheet)
                let rootFrame = try XCTUnwrap(automatic.frames[sheet.root.id])
                XCTAssertEqual(Set(automatic.resolvedSkeletons.keys), Set(automatic.frames.keys))
                for (branch, expectedMode) in zip(branches, expectedModes) {
                    XCTAssertEqual(automatic.resolvedSkeletons[branch.id], expectedMode, context)
                    let frame = try XCTUnwrap(automatic.frames[branch.id])
                    let targetX = frame.midX > rootFrame.midX
                        ? rootFrame.midX - 900 : rootFrame.midX + 900
                    XCTAssertTrue(sheet.update(branch.id) {
                        $0.position = CGPoint(x: targetX, y: frame.midY)
                    })
                }

                let moved = MindLayout.compute(sheet)
                XCTAssertEqual(moved.resolvedSkeletons, automatic.resolvedSkeletons, context)
                XCTAssertEqual(Set(moved.frames.keys), Set(automatic.frames.keys))
                XCTAssertEqual(Set(moved.edges), Set(automatic.edges))
                for (branch, expectedMode) in zip(branches, expectedModes) {
                    let originalFrame = try XCTUnwrap(automatic.frames[branch.id])
                    let movedFrame = try XCTUnwrap(moved.frames[branch.id])
                    XCTAssertLessThan((originalFrame.midX - rootFrame.midX) *
                                      (movedFrame.midX - rootFrame.midX), 0,
                                      "The fixture must actually cross the root axis: \(context)")
                    for child in branch.children {
                        let childFrame = try XCTUnwrap(moved.frames[child.id])
                        switch expectedMode {
                        case .left:
                            XCTAssertLessThan(childFrame.maxX, movedFrame.minX, context)
                        case .right:
                            XCTAssertGreaterThan(childFrame.minX, movedFrame.maxX, context)
                        case .organizationUp:
                            XCTAssertLessThan(childFrame.maxY, movedFrame.minY, context)
                        default:
                            XCTFail("Unexpected fixture structure")
                        }
                    }
                }
                for (state, layout) in [(automaticSheet, automatic), (sheet, moved)] {
                    let scene = StructureGeometry.compute(state, layout: layout)
                    XCTAssertEqual(Set(scene.connections.map {
                        LayoutEdge(parent: $0.parent, child: $0.child)
                    }), Set(layout.edges), context)
                    for connection in scene.connections {
                        let expected = try XCTUnwrap(layout.resolvedSkeletons[connection.parent])
                        XCTAssertEqual(connection.skeleton, expected,
                                       "Geometry must consume the solver's effective structure: \(context)")
                    }
                }
                XCTAssertEqual(sheet.find(overridden.id)?.skeleton, .organizationUp)
            }
        }
    }

    private func rawObject(
        _ value: JSONValue?, file: StaticString = #filePath, line: UInt = #line
    ) throws -> [String: JSONValue] {
        let fields: [String: JSONValue]?
        if case .object(let object)? = value { fields = object } else { fields = nil }
        return try XCTUnwrap(fields, "Expected a native JSON object", file: file, line: line)
    }

    private func rawArray(
        _ value: JSONValue?, file: StaticString = #filePath, line: UInt = #line
    ) throws -> [JSONValue] {
        let values: [JSONValue]?
        if case .array(let array)? = value { values = array } else { values = nil }
        return try XCTUnwrap(values, "Expected a native JSON array", file: file, line: line)
    }

    /// Fixture mutation only; the Manager executes this helper as part of XCTest.
    private func runArchiveFixtureTool(
        _ executable: String, arguments: [String], directory: URL? = nil
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw MindMapArchiveError.zipFailure(String(decoding: data, as: UTF8.self))
        }
    }

    func testNativeArchiveEditsOverrideStaleExtensionsWithoutLosingInheritedOrCrossTreeData() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = Topic(title: "First"), middle = Topic(title: "Middle"), last = Topic(title: "Last")
        let floating = Topic(title: "Floating")
        var root = Topic(title: "Native changes", children: [first, middle, last])
        root.skeleton = .tree
        root.style.fill = "#FF0000"
        root.style.textColor = "#111111"
        root.style.fontSize = 18
        root.style.fontName = "Helvetica"
        root.style.strikethrough = true
        root.style.tapered = true // Extension-only styling must survive the native edit.
        let vendor: JSONValue = .object(["native-looking-id": .string(first.id.uuidString)])
        root.extras["style"] = .object([
            "properties": .object(["vendor:custom-property": vendor])
        ])
        let nativeBoundary = Boundary(topics: [first.id, middle.id], title: "Native boundary")
        let noncontiguousBoundary = Boundary(topics: [first.id, last.id], title: "Keep noncontiguous")
        let nativeSummary = Summary(topics: [first.id, middle.id], title: "Native summary")
        let crossTreeSummary = Summary(topics: [middle.id, floating.id], title: "Keep cross-tree")
        var sheet = Sheet(root: root)
        sheet.skeleton = .mindmap
        sheet.floating = [floating]
        sheet.boundaries = [nativeBoundary, noncontiguousBoundary]
        sheet.summaries = [nativeSummary, crossTreeSummary]
        let url = directory.appendingPathComponent("native-rebase.zip")
        try MindMapArchive.save(Workbook(sheets: [sheet]), to: url)
        let unchanged = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        XCTAssertEqual(unchanged.root.style, root.style)
        XCTAssertEqual(unchanged.root.skeleton, root.skeleton)
        XCTAssertEqual(unchanged.skeleton, sheet.skeleton)
        XCTAssertEqual(unchanged.boundaries, sheet.boundaries)
        XCTAssertEqual(unchanged.summaries, sheet.summaries)
        XCTAssertNil(unchanged.root.style.underline)

        let nativeDirectory = directory.appendingPathComponent("native-edit", isDirectory: true)
        try FileManager.default.createDirectory(at: nativeDirectory, withIntermediateDirectories: true)
        try runArchiveFixtureTool("/usr/bin/unzip",
                                  arguments: ["-qq", url.path, "content.json", "-d", nativeDirectory.path])
        let contentURL = nativeDirectory.appendingPathComponent("content.json")
        var nativeSheets = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: contentURL))
        var nativeSheet = try rawObject(nativeSheets.first)
        var nativeRoot = try rawObject(nativeSheet["rootTopic"])
        var nativeStyle = try rawObject(nativeRoot["style"])
        var properties = try rawObject(nativeStyle["properties"])
        XCTAssertEqual(try rawArray(nativeRoot["boundaries"]).count, 1)
        XCTAssertEqual(try rawArray(nativeRoot["summaries"]).count, 1)
        properties["svg:fill"] = .string("#0066CC")
        properties["fo:color"] = .string("#225533")
        properties["fo:font-size"] = .string("22pt")
        properties["fo:font-family"] = .string("Menlo")
        properties["fo:text-decoration"] = .string("none")
        nativeStyle["properties"] = .object(properties)
        nativeRoot["style"] = .object(nativeStyle)
        nativeRoot["structureClass"] = .string("org.xmind.ui.logic.left")
        nativeRoot["boundaries"] = nil
        nativeRoot["summaries"] = nil
        // Keep every aexus field unchanged, as an external editor would.
        nativeSheet["rootTopic"] = .object(nativeRoot)
        nativeSheets[0] = .object(nativeSheet)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(nativeSheets).write(to: contentURL, options: .atomic)
        try runArchiveFixtureTool("/usr/bin/zip", arguments: ["-q", url.path, "content.json"],
                                  directory: nativeDirectory)

        var expectedStyle = root.style
        expectedStyle.fill = "#0066CC"
        expectedStyle.textColor = "#225533"
        expectedStyle.fontSize = 22
        expectedStyle.fontName = "Menlo"
        expectedStyle.strikethrough = false
        var restored = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        for pass in 0...2 {
            XCTAssertEqual(restored.root.style, expectedStyle, "Pass \(pass)")
            XCTAssertNil(restored.root.style.underline,
                         "Unchanged inherited underline must not become explicit false")
            XCTAssertEqual(restored.skeleton, .logicLeft)
            XCTAssertNil(restored.root.skeleton,
                         "A stale root override must not hide an external structure change")
            XCTAssertEqual(restored.boundaries, [noncontiguousBoundary])
            XCTAssertEqual(restored.summaries, [crossTreeSummary])
            XCTAssertEqual(Set(restored.allTopics.map(\.id)), Set(sheet.allTopics.map(\.id)))
            let restoredNativeStyle = try rawObject(restored.root.extras["style"])
            let restoredProperties = try rawObject(restoredNativeStyle["properties"])
            XCTAssertEqual(restoredProperties["vendor:custom-property"], vendor)
            if pass < 2 {
                try MindMapArchive.save(Workbook(sheets: [restored]), to: url)
                restored = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
            }
        }
    }

    func testDuplicatedArchivePreservesRichAnnotationPayloadsAndFreshReferences() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = Topic(title: "First"), second = Topic(title: "Second")
        let relation = Relationship(source: first.id, target: second.id, title: "Native relation")
        let boundary = Boundary(topics: [first.id, second.id], title: "Native boundary")
        let summary = Summary(topics: [first.id, second.id], title: "Native summary")
        let summaryTopicID = "native-summary-child"
        let sentinel: JSONValue = .object([
            "reference-looking-string": .string(first.id.uuidString),
            "nested": .array([.number(17), .string("保留"), .bool(true)])
        ])
        let properties: [String: JSONValue] = [
            "line-color": .string("#335577"), "line-width": .string("2.75pt"),
            "vendor-pattern": sentinel
        ]
        let childNotes: JSONValue = .object([
            "plain": .object(["content": .string("Rich summary note")])
        ])
        func style(_ id: String) -> JSONValue {
            .object(["id": .string(id), "properties": .object(properties)])
        }
        var sheet = Sheet(title: "Imported", root: Topic(title: "Root", children: [first, second]))
        sheet.relationships = [relation]
        sheet.boundaries = [boundary]
        sheet.summaries = [summary]
        sheet.extras["relationships"] = .array([.object([
            "id": .string(relation.id.uuidString),
            "style": style("relation-style"), "vendor-payload": sentinel
        ])])
        sheet.root.extras["boundaries"] = .array([.object([
            "id": .string(boundary.id.uuidString), "range": .string("(0,1)"),
            "style": style("boundary-style"), "vendor-payload": sentinel
        ])])
        sheet.root.extras["summaries"] = .array([.object([
            "id": .string(summary.id.uuidString), "range": .string("(0,1)"),
            "topicId": .string(summaryTopicID),
            "style": style("summary-style"), "vendor-payload": sentinel
        ])])
        sheet.root.extras["children"] = .object(["summary": .array([.object([
            "id": .string(summaryTopicID), "title": .string(summary.title),
            "href": .string("xmind:#" + first.id.uuidString),
            "style": style("summary-child-style"),
            "notes": childNotes, "vendor-payload": sentinel
        ])])])
        let url = directory.appendingPathComponent("rich-duplicates.xmind")
        try MindMapArchive.save(Workbook(sheets: [sheet]), to: url)
        let imported = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        var firstCopy = imported.duplicated()
        // A deliberate edit after copying may link back to the original sheet.
        firstCopy.root.link = "xmind:#" + first.id.uuidString
        let secondCopy = firstCopy.duplicated() // Compose provenance before either copy is saved.
        var book = Workbook(sheets: [imported, firstCopy, secondCopy])
        let expectedSheets = book.sheets

        for pass in 1...2 {
            try MindMapArchive.save(book, to: url)
            book = try MindMapArchive.load(url)
            XCTAssertEqual(book.sheets.count, 3, "Pass \(pass)")
            var identities: Set<UUID> = []
            for (index, restored) in book.sheets.enumerated() {
                let expected = try XCTUnwrap(expectedSheets.first { $0.id == restored.id })
                XCTAssertEqual(restored.root.link, expected.root.link,
                               "A post-copy model link back to the original must remain authoritative")
                XCTAssertEqual(restored.relationships, expected.relationships)
                XCTAssertEqual(restored.boundaries, expected.boundaries)
                XCTAssertEqual(restored.summaries, expected.summaries)
                XCTAssertEqual(Set(restored.allTopics.map(\.id)), Set(expected.allTopics.map(\.id)))
                XCTAssertEqual(restored.root.children.count, 2)
                XCTAssertEqual(restored.relationships.count, 1)
                XCTAssertEqual(restored.boundaries.count, 1)
                XCTAssertEqual(restored.summaries.count, 1)
                let restoredFirst = try XCTUnwrap(restored.root.children.first)
                let restoredSecond = try XCTUnwrap(restored.root.children.last)
                let restoredRelation = try XCTUnwrap(restored.relationships.first)
                let restoredBoundary = try XCTUnwrap(restored.boundaries.first)
                let restoredSummary = try XCTUnwrap(restored.summaries.first)
                let allIDs = restored.allTopics.map(\.id) + [restored.id, restoredRelation.id,
                                                            restoredBoundary.id, restoredSummary.id]
                for id in allIDs {
                    XCTAssertTrue(identities.insert(id).inserted,
                                  "Copied model and annotation identities must remain distinct")
                }
                XCTAssertEqual(restoredRelation.source, restoredFirst.id)
                XCTAssertEqual(restoredRelation.target, restoredSecond.id)
                XCTAssertEqual(restoredBoundary.topics, [restoredFirst.id, restoredSecond.id])
                XCTAssertEqual(restoredSummary.topics, [restoredFirst.id, restoredSecond.id])

                func record(_ value: JSONValue?, id: UUID) throws -> [String: JSONValue] {
                    let rows = try rawArray(value)
                    let match = rows.first { row in
                        guard case .object(let fields) = row else { return false }
                        return fields["id"] == .string(id.uuidString)
                    }
                    return try rawObject(match)
                }
                let rawRelation = try record(restored.extras["relationships"], id: restoredRelation.id)
                let rawBoundary = try record(restored.root.extras["boundaries"], id: restoredBoundary.id)
                let rawSummary = try record(restored.root.extras["summaries"], id: restoredSummary.id)
                XCTAssertEqual(rawRelation["end1Id"], .string(restoredFirst.id.uuidString))
                XCTAssertEqual(rawRelation["end2Id"], .string(restoredSecond.id.uuidString))
                let children = try rawObject(restored.root.extras["children"])
                let summaryChildren = try rawArray(children["summary"])
                let matchingChild = summaryChildren.first { value in
                    guard case .object(let fields) = value else { return false }
                    return fields["id"] == rawSummary["topicId"]
                }
                let rawSummaryChild = try rawObject(matchingChild)
                XCTAssertEqual(rawSummaryChild["title"], .string(summary.title))
                XCTAssertEqual(rawSummaryChild["notes"], childNotes)
                XCTAssertEqual(rawSummaryChild["href"], .string("xmind:#" + restoredFirst.id.uuidString))
                if index > 0 {
                    XCTAssertNotEqual(rawSummaryChild["id"], .string(summaryTopicID))
                }
                for (raw, originalStyleID) in [
                    (rawRelation, "relation-style"), (rawBoundary, "boundary-style"),
                    (rawSummary, "summary-style"), (rawSummaryChild, "summary-child-style")
                ] {
                    XCTAssertEqual(raw["vendor-payload"], sentinel,
                                   "Opaque vendor strings must not undergo identity replacement")
                    let nativeStyle = try rawObject(raw["style"])
                    XCTAssertEqual(nativeStyle["properties"], .object(properties))
                    if index > 0 {
                        XCTAssertNotNil(nativeStyle["id"])
                        XCTAssertNotEqual(nativeStyle["id"], .string(originalStyleID))
                    }
                }
            }
        }
    }

    func testClearingPrimaryCalloutPreservesOpaqueTailWithoutResurrection() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let primary: JSONValue = .object([
            "id": .string("primary-callout"), "title": .string("First"),
            "vendor-primary": .object(["keep": .bool(true)])
        ])
        let tail: JSONValue = .object([
            "id": .string("secondary-callout"), "title": .string("Keep tail"),
            "style": .object(["id": .string("tail-style"), "properties": .object([
                "svg:fill": .string("#DDEEFF")
            ])]),
            "notes": .object(["plain": .object(["content": .string("Tail note")])]),
            "vendor-tail": .array([.number(17), .string("保留")])
        ])
        let opaquePrefix: JSONValue = .string("opaque-callout-entry")
        let opaqueSuffix: JSONValue = .number(42)
        let expectedTail = [opaquePrefix, tail, opaqueSuffix]
        var root = Topic(title: "Callouts")
        root.callout = "First"
        root.extras["children"] = .object([
            "callout": .array([opaquePrefix, primary, tail, opaqueSuffix])
        ])
        let url = directory.appendingPathComponent("callouts.xmind")
        try MindMapArchive.save(Workbook(sheets: [Sheet(root: root)]), to: url)
        var imported = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        XCTAssertEqual(imported.root.callout, "First")
        imported.root.callout = nil

        for pass in 1...2 {
            try MindMapArchive.save(Workbook(sheets: [imported]), to: url)
            imported = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
            XCTAssertNil(imported.root.callout,
                         "Pass \(pass): an opaque tail must not become the editable primary")
            let children = try rawObject(imported.root.extras["children"])
            XCTAssertEqual(try rawArray(children["callout"]), expectedTail,
                           "Only the primary may be removed; retain opaque entries and order")
            let app = try rawObject(imported.root.extras["aexus"])
            XCTAssertEqual(app["callout"], .null)
        }
        imported.root.callout = "New primary"
        try MindMapArchive.save(Workbook(sheets: [imported]), to: url)
        let replaced = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        XCTAssertEqual(replaced.root.callout, "New primary")
        let children = try rawObject(replaced.root.extras["children"])
        let values = try rawArray(children["callout"])
        let newPrimary = try rawObject(values.first)
        XCTAssertEqual(newPrimary["title"], .string("New primary"))
        XCTAssertNotEqual(newPrimary["id"], .string("primary-callout"))
        XCTAssertEqual(Array(values.dropFirst()), expectedTail)
    }

    func testArchivePreservesOptionalDecorationInheritanceAndClearing() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let states: [(Bool?, Bool?)] = [
            (nil, nil), (true, nil), (nil, true), (false, nil), (nil, false),
            (false, false), (true, true), (true, false), (false, true)
        ]
        let topics = states.enumerated().map { index, pair in
            var topic = Topic(title: "Style \(index)")
            topic.style.underline = pair.0
            topic.style.strikethrough = pair.1
            return topic
        }
        let url = directory.appendingPathComponent("styles.xmind")
        try MindMapArchive.save(Workbook(sheets: [Sheet(root: Topic(children: topics))]), to: url)
        var sheet = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        XCTAssertEqual(sheet.root.children.count, topics.count)
        for (expected, actual) in zip(topics, sheet.root.children) {
            XCTAssertEqual(actual.style.underline, expected.style.underline, expected.title)
            XCTAssertEqual(actual.style.strikethrough, expected.style.strikethrough, expected.title)
        }

        // Imported extras still contain native decoration properties.
        for index in sheet.root.children.indices { sheet.root.children[index].style = TopicStyle() }
        try MindMapArchive.save(Workbook(sheets: [sheet]), to: url)
        let cleared = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        XCTAssertEqual(cleared.root.children.count, topics.count)
        for topic in cleared.root.children {
            XCTAssertNil(topic.style.underline, topic.title)
            XCTAssertNil(topic.style.strikethrough, topic.title)
        }
    }

    func testClearingRelationshipControlsRemovesLegacyFallbacks() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = Topic(title: "A"), second = Topic(title: "B")
        var relation = Relationship(source: first.id, target: second.id, title: "Curve")
        relation.control1 = CGPoint(x: 12, y: -18)
        relation.control2 = CGPoint(x: 80, y: -24)
        var sheet = Sheet(root: Topic(children: [first, second]))
        sheet.relationships = [relation]
        sheet.extras["relationships"] = .array([.object([
            "id": .string(relation.id.uuidString),
            "control1": .object(["x": .number(12), "y": .number(-18)]),
            "control2": .object(["x": .number(80), "y": .number(-24)]),
            "vendor-extension": .string("keep")
        ])])
        let url = directory.appendingPathComponent("controls.xmind")
        try MindMapArchive.save(Workbook(sheets: [sheet]), to: url)
        var imported = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        var edited = try XCTUnwrap(imported.relationships.first)
        XCTAssertEqual(edited.control1, relation.control1)
        XCTAssertEqual(edited.control2, relation.control2)
        edited.control1 = nil
        edited.control2 = nil
        imported.relationships = [edited]
        try MindMapArchive.save(Workbook(sheets: [imported]), to: url)
        let finalSheet = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        let finalRelation = try XCTUnwrap(finalSheet.relationships.first)
        XCTAssertNil(finalRelation.control1)
        XCTAssertNil(finalRelation.control2)
        guard case .array(let rows)? = finalSheet.extras["relationships"],
              case .object(let raw)? = rows.first else {
            XCTFail("Missing relationship payload")
            return
        }
        XCTAssertEqual(raw["vendor-extension"], .string("keep"))
        XCTAssertNil(raw["control1"])
        XCTAssertNil(raw["control2"])
    }

    func testArchivePreservesNoncontiguousAndCrossTreeAnnotations() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = Topic(title: "First", children: [Topic(title: "Nested")])
        let middle = Topic(title: "Middle")
        let last = Topic(title: "Last")
        let floating = Topic(title: "Floating")
        var sheet = Sheet(root: Topic(title: "Root", children: [first, middle, last]))
        sheet.floating = [floating]
        sheet.boundaries = [
            Boundary(topics: [first.id, last.id], title: "Noncontiguous"),
            Boundary(topics: [first.children[0].id, floating.id], title: "Across trees")
        ]
        sheet.summaries = [
            Summary(topics: [last.id, first.id], title: "Selection order"),
            Summary(topics: [middle.id, floating.id], title: "Mixed selection")
        ]
        sheet.relationships = [Relationship(source: first.children[0].id, target: floating.id, title: "Depends")]
        let url = directory.appendingPathComponent("groups.xmind")
        try MindMapArchive.save(Workbook(sheets: [sheet]), to: url)
        let restored = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        XCTAssertEqual(restored.boundaries, sheet.boundaries)
        XCTAssertEqual(restored.summaries, sheet.summaries)
        XCTAssertEqual(restored.relationships, sheet.relationships)
        XCTAssertEqual(Set(restored.allTopics.map(\.id)), Set(sheet.allTopics.map(\.id)))
    }

    func testEditingHTMLOnlyImportedNotesInvalidatesStaleHTML() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var root = Topic(title: "Rich notes")
        let originalHTML: JSONValue = .object(["content": .string("<p>Old rich note</p>")])
        root.extras["notes"] = .object(["html": originalHTML])
        let url = directory.appendingPathComponent("notes.xmind")
        try MindMapArchive.save(Workbook(sheets: [Sheet(root: root)]), to: url)
        var imported = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        guard case .object(let originalNotes)? = imported.root.extras["notes"] else {
            XCTFail("HTML-only note payload was lost before editing")
            return
        }
        XCTAssertEqual(originalNotes["html"], originalHTML)
        imported.root.notes = "Replacement plain note"
        try MindMapArchive.save(Workbook(sheets: [imported]), to: url)
        let reloaded = try XCTUnwrap(MindMapArchive.load(url).sheets.first)
        XCTAssertEqual(reloaded.root.notes, "Replacement plain note")
        guard case .object(let editedNotes)? = reloaded.root.extras["notes"] else {
            XCTFail("Edited note payload is missing")
            return
        }
        XCTAssertNil(editedNotes["html"], "Replaced plain notes must not retain stale rich content")
    }

    func testOPMLPreservesUnicodeAndXMLAttributeContent() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var child = Topic(title: "研发 & <review> \"quoted\" 'single' 🚀\tline\nnext")
        child.notes = "Notes & details <tag>\nSecond line\t\"quoted\"\rEnd"
        child.link = "https://example.com/?a=1&b=%E4%B8%AD#review"
        child.labels = ["研发", "R&D"]
        let floating = Topic(title: "Floating & independent")
        var sheet = Sheet(title: "Plan <2026>", root: Topic(title: "Root", children: [child]))
        sheet.floating = [floating]
        let url = directory.appendingPathComponent("outline.opml")
        try MindMapExport.write(Workbook(sheets: [sheet]), format: "opml", to: url)
        let document = try XMLDocument(data: Data(contentsOf: url), options: [])
        XCTAssertEqual(document.rootElement()?.name, "opml")
        let rows = try document.nodes(forXPath: "//outline[@_id]")
        XCTAssertEqual(rows.count, sheet.allTopics.count)
        let matches = try document.nodes(forXPath: "//outline[@_id='\(child.id.uuidString)']")
        let element = try XCTUnwrap(matches.first as? XMLElement)
        XCTAssertEqual(element.attribute(forName: "text")?.stringValue, child.title)
        XCTAssertEqual(element.attribute(forName: "_note")?.stringValue, child.notes)
        XCTAssertEqual(element.attribute(forName: "url")?.stringValue, child.link)
        XCTAssertEqual(element.attribute(forName: "category")?.stringValue, child.labels.joined(separator: ","))
        let floatingMatches = try document.nodes(forXPath: "//outline[@_id='\(floating.id.uuidString)']")
        XCTAssertEqual(floatingMatches.count, 1)
    }
}
