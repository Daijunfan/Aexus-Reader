import XCTest
import Foundation
import Combine
@testable import MindMapCore

/// Deterministic history, observer and structural-edit regressions without
/// windows, timing assertions or filesystem IO.
final class V10StoreTests: XCTestCase {
    @MainActor
    func testDefaultHistoryPreservesLongUndoRedoSequence() {
        let store = MindStore(workbook: Workbook(sheets: [Sheet(root: Topic(title: "Initial"))]))
        let root = store.sheet.root.id
        let editCount = 257
        for index in 1...editCount {
            store.rename(root, "Edit \(index)")
        }

        for index in stride(from: editCount - 1, through: 0, by: -1) {
            XCTAssertTrue(store.canUndo, "History must retain every edit by default")
            store.undo()
            XCTAssertEqual(store.sheet.root.title, index == 0 ? "Initial" : "Edit \(index)")
        }
        XCTAssertFalse(store.canUndo)
        XCTAssertFalse(store.isDirty)
        XCTAssertTrue(store.canRedo)

        for index in 1...editCount {
            XCTAssertTrue(store.canRedo)
            store.redo()
            XCTAssertEqual(store.sheet.root.title, "Edit \(index)")
        }
        XCTAssertFalse(store.canRedo)
        XCTAssertTrue(store.isDirty)
        XCTAssertEqual(store.revision, editCount * 3)
    }

    @MainActor
    func testSavedIdentityRemainsIndependentOfMonotonicRevision() {
        let store = MindStore()
        let root = store.sheet.root.id
        store.rename(root, "Saved checkpoint")
        store.markSaved()
        let savedRevision = store.savedRevision
        for index in 1...160 {
            store.rename(root, "After checkpoint \(index)")
        }
        for _ in 1...160 { store.undo() }
        XCTAssertEqual(store.sheet.root.title, "Saved checkpoint")
        XCTAssertFalse(store.isDirty)
        XCTAssertGreaterThan(store.revision, savedRevision)
        store.redo()
        XCTAssertTrue(store.isDirty)
        store.undo()
        XCTAssertFalse(store.isDirty)
    }

    @MainActor
    func testNoOpAndRejectedTransactionsPreserveRedo() {
        let store = MindStore()
        let root = store.sheet.root.id
        store.rename(root, "First")
        store.rename(root, "Second")
        store.undo()
        let before = store.workbook
        let revision = store.revision
        store.rename(root, "First")
        store.modifyTopic(UUID()) { $0.title = "Missing" }
        store.transact { $0.sheets.removeAll() }
        var invalid = Workbook()
        invalid.sheets = []
        store.load(invalid)
        XCTAssertEqual(store.workbook, before)
        XCTAssertEqual(store.revision, revision)
        XCTAssertTrue(store.canRedo)
        store.redo()
        XCTAssertEqual(store.sheet.root.title, "Second")
    }

    @MainActor
    func testTaskRollupThatRestoresOriginalContentPreservesRedo() {
        var pending = Topic(title: "Pending")
        pending.task = TaskInfo()
        var done = Topic(title: "Done")
        done.task = TaskInfo()
        done.task?.progress = 100
        var root = Topic(title: "Tasks", children: [pending, done])
        root.task = TaskInfo()
        let store = MindStore(workbook: Workbook(sheets: [Sheet(root: root)]))
        XCTAssertEqual(store.sheet.root.task?.progress, 50)
        store.rename(root.id, "Renamed")
        store.undo()
        let before = store.workbook
        let revision = store.revision

        store.modifyTopic(root.id) { $0.task?.progress = 99 }

        XCTAssertEqual(store.workbook, before)
        XCTAssertEqual(store.revision, revision)
        XCTAssertFalse(store.isDirty)
        XCTAssertTrue(store.canRedo)
        store.redo()
        XCTAssertEqual(store.sheet.root.title, "Renamed")
        XCTAssertEqual(store.sheet.root.task?.progress, 50)
    }

    @MainActor
    func testNormalizationAndRepeatedSelectionDoNotBroadcastChanges() {
        let store = MindStore()
        var notifications = 0
        let observation = store.objectWillChange.sink { notifications += 1 }
        defer { observation.cancel() }
        store.normalize()
        store.select(store.sheet.root.id)
        store.markSaved()
        XCTAssertEqual(notifications, 0)
    }

    @MainActor
    func testContentHistoryDoesNotRepublishAnUnchangedSheetIndex() {
        let first = Sheet(title: "First")
        let second = Sheet(title: "Second")
        let store = MindStore(workbook: Workbook(sheets: [first, second]))
        var indices: [Int] = []
        let observation = store.$sheetIndex.dropFirst().sink { indices.append($0) }
        defer { observation.cancel() }
        store.rename(first.root.id, "Edited")
        store.undo()
        store.redo()
        store.normalize()
        store.switchSheet(0)
        XCTAssertTrue(indices.isEmpty)

        store.switchSheet(1)
        store.reorderSheet(1, 0)
        XCTAssertEqual(indices, [1, 0])
        XCTAssertEqual(store.sheet.id, second.id)
    }

    @MainActor
    func testRevisionPublicationSeesNormalizedSelectionAndEditingState() throws {
        let child = Topic(title: "Delete")
        let root = Topic(title: "Root", children: [child])
        let store = MindStore(workbook: Workbook(sheets: [Sheet(root: root)]))
        store.select(child.id)
        store.editingID = child.id
        store.focusID = child.id
        var observed: (selection: Set<UUID>, editing: UUID?, focus: UUID?)?
        let observation = store.$revision.dropFirst().sink { _ in
            // @Published delivers the new revision in willSet. Other state must
            // already be canonical; reading store.revision here is not required.
            observed = (store.selection, store.editingID, store.focusID)
        }
        defer { observation.cancel() }
        store.deleteSelection()
        let state = try XCTUnwrap(observed)
        XCTAssertEqual(state.selection, [root.id])
        XCTAssertNil(state.editing)
        XCTAssertNil(state.focus)
    }

    @MainActor
    func testSessionIdentityIsDistinctAndSurvivesHistoryAndLoad() {
        let book = Workbook()
        let first = MindStore(workbook: book)
        let second = MindStore(workbook: book)
        let session = first.sessionID
        XCTAssertNotEqual(session, second.sessionID)
        XCTAssertEqual(first.revision, second.revision)
        first.rename(first.sheet.root.id, "Edited")
        first.undo()
        first.redo()
        let revision = first.revision
        first.load(Workbook.blankMindMap())
        XCTAssertEqual(first.sessionID, session)
        XCTAssertGreaterThan(first.revision, revision)
        XCTAssertFalse(first.canUndo)
        XCTAssertFalse(first.canRedo)
        XCTAssertFalse(first.isDirty)
        first.createTemplate(book)
        XCTAssertEqual(first.sessionID, session)
        XCTAssertTrue(first.isDirty)
    }

    @MainActor
    func testEveryInsertionRevealsAncestorsInItsSingleUndoStep() throws {
        for floating in [false, true] {
            for action in ["child", "sibling-before", "sibling-after", "parent"] {
                var target = Topic(title: "Hidden target", children: [Topic(title: "Still folded")])
                target.collapsed = true
                var ancestor = Topic(title: "Ancestor", children: [target])
                ancestor.collapsed = true
                var unrelated = Topic(title: "Unrelated", children: [Topic(title: "Untouched")])
                unrelated.collapsed = true
                var sheet = Sheet(root: Topic(title: "Root", children: floating ? [unrelated] : [ancestor, unrelated]))
                sheet.root.collapsed = true
                if floating { sheet.floating = [ancestor] }
                let store = MindStore(workbook: Workbook(sheets: [sheet]))
                store.select(target.id)
                store.query = "Hidden target"
                let original = store.workbook
                let inserted: UUID
                switch action {
                case "child":
                    inserted = store.addChild(edit: false)
                case "sibling-before":
                    inserted = store.addSibling(edit: false, before: true)
                case "sibling-after":
                    inserted = store.addSibling(edit: false)
                default:
                    store.addParent()
                    inserted = try XCTUnwrap(store.selectedID)
                }
                XCTAssertEqual(store.revision, 1, action)
                XCTAssertEqual(store.sheet.allTopics.count, sheet.allTopics.count + 1, action)
                XCTAssertEqual(store.sheet.root.collapsed, floating, action)
                XCTAssertEqual(store.sheet.find(ancestor.id)?.collapsed, false, action)
                XCTAssertEqual(store.sheet.find(target.id)?.collapsed, action != "child", action)
                XCTAssertEqual(store.sheet.find(unrelated.id), unrelated, action)
                XCTAssertEqual(store.query, "Hidden target")
                XCTAssertEqual(store.selection, [inserted])
                let changed = store.workbook

                store.undo()
                XCTAssertEqual(store.workbook, original, action)
                XCTAssertEqual(store.selection, [target.id], action)
                XCTAssertFalse(store.canUndo, "Insertion and reveal must share one history entry")
                XCTAssertFalse(store.isDirty)
                store.redo()
                XCTAssertEqual(store.workbook, changed, action)
                XCTAssertEqual(store.selection, [inserted], action)
            }
        }
    }

    @MainActor
    func testAddingCalloutPreservesExistingTextAndRedoIncludingWhitespace() {
        for text in ["Decision details", " \t\n ", "Callout", "  Keep spacing  "] {
            var topic = Topic(title: "Topic")
            topic.callout = text
            let store = MindStore(workbook: Workbook(sheets: [Sheet(root: topic)]))
            store.rename(topic.id, "Renamed")
            store.undo()
            let before = store.workbook
            let revision = store.revision
            store.addCallout()
            XCTAssertEqual(store.workbook, before)
            XCTAssertEqual(store.sheet.root.callout, text)
            XCTAssertEqual(store.revision, revision)
            XCTAssertTrue(store.canRedo)
        }
    }

    @MainActor
    func testEmptyCalloutInsertionCanBeUndoneAsOneStep() {
        let absentValues: [String?] = [nil, ""]
        for value in absentValues {
            var topic = Topic(title: "Topic")
            topic.callout = value
            let original = Workbook(sheets: [Sheet(root: topic)])
            let store = MindStore(workbook: original)
            store.addCallout()
            store.addCallout()
            XCTAssertEqual(store.sheet.root.callout, "Callout")
            XCTAssertEqual(store.revision, 1)
            store.undo()
            XCTAssertEqual(store.workbook, original)
            XCTAssertFalse(store.canUndo)
            XCTAssertFalse(store.isDirty)
        }
    }

    @MainActor
    func testTemplateAttachmentRebasePreservesGraphsManifestAndAtomicHistory() throws {
        let path = "attachments/quarter plan.pdf"
        let reservedPath = "attachments/quarter plan-import-2.pdf"
        let reservedDescriptor: JSONValue = .object(["vendor": .string("Unloaded target entry")])
        let sourceLink = "xap:attachments/quarter%20plan.pdf"
        let existingBytes = Data([0x41, 0x10])
        let importedBytes = Data([0x42, 0x20])
        let existingDescriptor: JSONValue = .object([
            "media-type": .string("application/existing"),
            "vendor": .string("Keep destination descriptor")
        ])
        let importedDescriptor: JSONValue = .object([
            "media-type": .string("application/pdf"),
            "vendor": .object(["source": .string("Imported attachment")])
        ])

        let selected = Topic(title: "Selected before import")
        var existingRoot = Topic(title: "Existing root", children: [selected])
        existingRoot.link = sourceLink
        var destination = Workbook(sheets: [Sheet(title: "Existing", root: existingRoot)])
        destination.resources[path] = existingBytes
        destination.metadata["vendor"] = .string("Destination metadata")
        destination.manifest = [
            "creator": .string("Destination creator"),
            "vendor": .object(["keep": .bool(true)]),
            "file-entries": .object([path: existingDescriptor, reservedPath: reservedDescriptor])
        ]

        var detailRoot = Topic(title: "Details")
        detailRoot.foreignID = "source detail root"
        var jump = Topic(title: "Jump to details")
        jump.link = "xmind:#source%20detail%20root"
        var importedRoot = Topic(title: "Imported root", children: [jump])
        importedRoot.link = sourceLink
        importedRoot.notes = "Literal text containing " + sourceLink
        importedRoot.extras["vendor"] = .object(["literal": .string(sourceLink)])
        importedRoot.extras["notes"] = .object([
            "html": .object(["content": .string("<p>" + sourceLink + "</p>")]),
            "vendor": .string(sourceLink)
        ])
        var firstSheet = Sheet(title: "Imported first", root: importedRoot)
        firstSheet.extras["vendor-sheet"] = .array([.string(sourceLink), .null])
        let secondSheet = Sheet(title: "Imported second", root: detailRoot)
        var source = Workbook(sheets: [firstSheet, secondSheet])
        source.resources[path] = importedBytes
        source.metadata["vendor"] = .string("Source metadata")
        source.manifest = [
            "creator": .string("Source creator"),
            "source-only": .string("Do not merge workbook metadata"),
            "file-entries": .object([
                path: importedDescriptor,
                "untransferred.bin": .object(["vendor": .string("No matching resource")])
            ])
        ]
        let originalSource = source
        let store = MindStore(workbook: destination)
        store.select(selected.id)
        let originalSelection = store.selection

        store.appendTemplate(source)

        let once = store.workbook
        XCTAssertEqual(once.sheets.count, 3)
        let copiedFirst = once.sheets[1]
        let copiedSecond = once.sheets[2]
        let copiedLink = try XCTUnwrap(copiedFirst.root.link)
        let copiedPath = try XCTUnwrap(consumedResourcePath(copiedLink, in: once.resources))
        XCTAssertNotEqual(copiedPath, path)
        XCTAssertNotEqual(copiedPath, reservedPath, "Target manifest-only names reserve resource destinations")
        XCTAssertEqual(once.resources[copiedPath], importedBytes)
        XCTAssertEqual(once.resources[path], existingBytes)
        XCTAssertEqual(once.sheets[0], destination.sheets[0])
        XCTAssertEqual(copiedFirst.root.notes, importedRoot.notes)
        XCTAssertEqual(copiedFirst.root.extras["notes"], importedRoot.extras["notes"])
        XCTAssertEqual(copiedFirst.root.extras["vendor"], importedRoot.extras["vendor"])
        XCTAssertEqual(copiedFirst.extras["vendor-sheet"], firstSheet.extras["vendor-sheet"])
        XCTAssertEqual(copiedFirst.root.children.first?.link, "xmind:#" + copiedSecond.root.id.uuidString)
        XCTAssertNotEqual(copiedFirst.root.id, importedRoot.id)
        XCTAssertNotEqual(copiedSecond.root.id, detailRoot.id)
        XCTAssertEqual(once.metadata, destination.metadata)
        XCTAssertEqual(once.manifest["creator"], destination.manifest["creator"])
        XCTAssertEqual(once.manifest["vendor"], destination.manifest["vendor"])
        XCTAssertNil(once.manifest["source-only"])
        let entries = try XCTUnwrap(manifestEntries(in: once))
        XCTAssertEqual(entries[path], existingDescriptor)
        XCTAssertEqual(entries[reservedPath], reservedDescriptor)
        XCTAssertNil(once.resources[reservedPath])
        XCTAssertEqual(entries[copiedPath], importedDescriptor)
        XCTAssertNil(entries["untransferred.bin"])
        XCTAssertEqual(source, originalSource)
        XCTAssertEqual(store.sheetIndex, 1)
        XCTAssertEqual(store.selection, [copiedFirst.root.id])
        XCTAssertEqual(store.revision, 1)
        XCTAssertTrue(store.isDirty)

        store.undo()
        XCTAssertEqual(store.workbook, destination)
        XCTAssertEqual(store.sheetIndex, 0)
        XCTAssertEqual(store.selection, originalSelection)
        XCTAssertFalse(store.canUndo, "Graph, resource bytes and manifest form one edit")
        XCTAssertFalse(store.isDirty)
        store.redo()
        XCTAssertEqual(store.workbook, once)
        XCTAssertEqual(store.selection, [copiedFirst.root.id])
        XCTAssertEqual(store.sheet.id, copiedFirst.id)

        store.appendTemplate(source)

        let twice = store.workbook
        XCTAssertEqual(twice.sheets.count, 5)
        let repeatedFirst = twice.sheets[3]
        let repeatedSecond = twice.sheets[4]
        let repeatedLink = try XCTUnwrap(repeatedFirst.root.link)
        let repeatedPath = try XCTUnwrap(consumedResourcePath(repeatedLink, in: twice.resources))
        XCTAssertEqual(twice.resources[repeatedPath], importedBytes)
        XCTAssertEqual(twice.resources[path], existingBytes)
        XCTAssertEqual(Array(twice.sheets.prefix(3)), once.sheets)
        XCTAssertNotEqual(repeatedFirst.root.id, copiedFirst.root.id)
        XCTAssertNotEqual(repeatedSecond.root.id, copiedSecond.root.id)
        XCTAssertEqual(repeatedFirst.root.children.first?.link,
                       "xmind:#" + repeatedSecond.root.id.uuidString)
        let repeatedEntries = try XCTUnwrap(manifestEntries(in: twice))
        XCTAssertEqual(repeatedEntries[path], existingDescriptor)
        XCTAssertEqual(repeatedEntries[reservedPath], reservedDescriptor)
        XCTAssertNil(twice.resources[reservedPath])
        XCTAssertEqual(repeatedEntries[repeatedPath], importedDescriptor)
        XCTAssertEqual(source, originalSource)
        XCTAssertEqual(store.selection, [repeatedFirst.root.id])
        store.undo()
        XCTAssertEqual(store.workbook, once)
        XCTAssertEqual(store.selection, [copiedFirst.root.id])
        store.redo()
        XCTAssertEqual(store.workbook, twice)
        XCTAssertEqual(store.selection, [repeatedFirst.root.id])
    }

    @MainActor
    func testTemplateReusesEqualAttachmentBytesWithoutChangingLink() throws {
        let path = "attachments/shared report.pdf"
        let link = "xap:attachments/shared%20report.pdf"
        let bytes = Data([0x44, 0x55, 0x66])
        var destination = Workbook()
        destination.resources[path] = bytes
        var topic = Topic(title: "Shared attachment")
        topic.link = link
        var source = Workbook(sheets: [Sheet(root: topic)])
        source.resources[path] = bytes
        let originalSource = source
        let store = MindStore(workbook: destination)

        store.appendTemplate(source)

        let imported = store.workbook.sheets[1].root
        XCTAssertEqual(imported.link, link)
        XCTAssertEqual(store.workbook.resources, destination.resources)
        let resolved = try XCTUnwrap(consumedResourcePath(link, in: store.workbook.resources))
        XCTAssertEqual(resolved, path)
        XCTAssertEqual(store.workbook.resources[resolved], bytes)
        XCTAssertEqual(source, originalSource)
        store.undo()
        XCTAssertEqual(store.workbook, destination)
        XCTAssertFalse(store.isDirty)
    }

    @MainActor
    func testTemplateLiteralPercentEntryWinsBeforeDecodedSpaceEntry() throws {
        let literalPath = "attachments/report%20name.pdf"
        let spacePath = "attachments/report name.pdf"
        let literalBytes = Data([0x11, 0x22])
        let spaceBytes = Data([0x33, 0x44])
        let oldLiteralBytes = Data([0x55, 0x66])
        let oldSpaceBytes = Data([0x77, 0x88])
        var spaceTopic = Topic(title: "Raw space reference")
        spaceTopic.link = "xap:" + spacePath
        var root = Topic(title: "Exact literal-percent reference", children: [spaceTopic])
        root.link = "xap:" + literalPath
        var source = Workbook(sheets: [Sheet(root: root)])
        source.resources = [literalPath: literalBytes, spacePath: spaceBytes]
        let originalSource = source
        var destination = Workbook()
        destination.resources = [literalPath: oldLiteralBytes, spacePath: oldSpaceBytes]
        let store = MindStore(workbook: destination)

        XCTAssertEqual(consumedResourcePath("xap:" + literalPath, in: source.resources), literalPath)
        XCTAssertEqual(consumedResourcePath("xap:" + spacePath, in: source.resources), spacePath)
        store.appendTemplate(source)

        let imported = store.workbook.sheets[1].root
        let literalLink = try XCTUnwrap(imported.link)
        let importedLiteralPath = try XCTUnwrap(consumedResourcePath(literalLink, in: store.workbook.resources))
        let spaceLink = try XCTUnwrap(imported.children.first?.link)
        let importedSpacePath = try XCTUnwrap(consumedResourcePath(spaceLink, in: store.workbook.resources))
        XCTAssertEqual(store.workbook.resources[importedLiteralPath], literalBytes)
        XCTAssertEqual(store.workbook.resources[importedSpacePath], spaceBytes)
        XCTAssertNotEqual(importedLiteralPath, importedSpacePath)
        XCTAssertEqual(store.workbook.resources[literalPath], oldLiteralBytes)
        XCTAssertEqual(store.workbook.resources[spacePath], oldSpaceBytes)
        XCTAssertEqual(source, originalSource)
    }

    @MainActor
    func testTemplateAttachmentURIsDoNotResolveToEncodedAliasesAfterMerge() throws {
        let incomingBytes = Data([0x12, 0x34])
        let existingBytes = Data([0x56, 0x78])
        let aliasBytes = Data([0x9A, 0xBC])
        let spacePath = "attachments/a b.pdf"
        let encodedPath = "attachments/a%20b.pdf"
        let scenarios: [(name: String, resources: [String: Data], link: String,
                         existing: [String: Data], existingLink: String?)] = [
            ("Renamed path is shadowed by an encoded destination key",
             [spacePath: incomingBytes], "xap:" + encodedPath,
             [spacePath: existingBytes, "attachments/a%20b-import-2.pdf": aliasBytes], nil),
            ("Encoded destination key shadows an otherwise unused raw path",
             [spacePath: incomingBytes], "xap:" + encodedPath,
             [encodedPath: aliasBytes], nil),
            ("Noncanonical escape shadows an otherwise unused raw path",
             ["attachments/a.pdf": incomingBytes], "xap:attachments/%61.pdf",
             ["attachments/%61.pdf": aliasBytes], nil),
            ("Raw space reference remains distinct from a source literal-percent key",
             [spacePath: incomingBytes, encodedPath: aliasBytes], "xap:" + spacePath,
             [:], nil),
            ("An incoming literal-percent key must not retarget the destination link",
             [encodedPath: incomingBytes], "xap:" + encodedPath,
             [spacePath: existingBytes], "xap:" + encodedPath)
        ]

        for scenario in scenarios {
            var root = Topic(title: scenario.name)
            root.link = scenario.link
            var source = Workbook(sheets: [Sheet(root: root)])
            source.resources = scenario.resources
            let originalSource = source
            let sourcePath = try XCTUnwrap(consumedResourcePath(scenario.link, in: source.resources))
            XCTAssertEqual(source.resources[sourcePath], incomingBytes, scenario.name)
            var destinationRoot = Topic(title: "Existing attachment owner")
            destinationRoot.link = scenario.existingLink
            var destination = Workbook(sheets: [Sheet(root: destinationRoot)])
            destination.resources = scenario.existing
            if let link = scenario.existingLink {
                let beforePath = try XCTUnwrap(consumedResourcePath(link, in: destination.resources))
                XCTAssertEqual(destination.resources[beforePath], existingBytes, scenario.name)
            }
            let store = MindStore(workbook: destination)

            store.appendTemplate(source)

            let imported = store.workbook.sheets[1].root
            let link = try XCTUnwrap(imported.link)
            let resolved = try XCTUnwrap(consumedResourcePath(link, in: store.workbook.resources))
            XCTAssertEqual(store.workbook.resources[resolved], incomingBytes, scenario.name)
            for (path, bytes) in scenario.existing {
                XCTAssertEqual(store.workbook.resources[path], bytes, scenario.name)
            }
            XCTAssertEqual(store.workbook.sheets[0], destination.sheets[0], scenario.name)
            if let originalLink = scenario.existingLink {
                let retainedLink = try XCTUnwrap(store.workbook.sheets[0].root.link)
                XCTAssertEqual(retainedLink, originalLink, scenario.name)
                let retainedPath = try XCTUnwrap(consumedResourcePath(retainedLink, in: store.workbook.resources))
                XCTAssertEqual(store.workbook.resources[retainedPath], existingBytes, scenario.name)
            }
            XCTAssertEqual(source, originalSource, scenario.name)
        }
    }

    /// Independent archive-consumer oracle: exact spelling precedes one percent
    /// decode, both before and after removing leading slashes. Do not call the
    /// transfer helper here: these regressions verify what a saved link consumes.
    private func consumedResourcePath(_ reference: String, in resources: [String: Data]) -> String? {
        let path = reference.hasPrefix("xap:") ? String(reference.dropFirst(4)) : reference
        let relative = String(path.drop(while: { $0 == "/" }))
        for candidate in [path, relative] {
            if resources[candidate] != nil { return candidate }
            if let decoded = candidate.removingPercentEncoding, resources[decoded] != nil {
                return decoded
            }
        }
        return nil
    }

    private func manifestEntries(in book: Workbook) -> [String: JSONValue]? {
        guard case .object(let entries)? = book.manifest["file-entries"] else { return nil }
        return entries
    }
}
