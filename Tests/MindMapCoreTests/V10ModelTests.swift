import XCTest
import Foundation
@testable import MindMapCore

final class V10ModelTests: XCTestCase {
    func testTopicUpdateBacktracksAndInvokesChangeOnlyAtTheTarget() {
        let untouched = Topic(title: "Untouched", children: [
            Topic(title: "First leaf"), Topic(title: "Second leaf")
        ])
        let target = Topic(title: "Target")
        let preceding = Topic(title: "Preceding", children: [Topic(title: "Nested miss")])
        let branch = Topic(title: "Last branch", children: [preceding, target])
        var root = Topic(title: "Root", children: [untouched, branch])
        let original = root
        var calls = 0

        XCTAssertFalse(root.update(UUID()) { _ in calls += 1 })
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(root, original)
        let rootID = root.id
        XCTAssertNil(root.remove(rootID))

        let replacementID = UUID()
        let added = Topic(title: "Added child")
        XCTAssertTrue(root.update(target.id) {
            calls += 1
            $0.id = replacementID
            $0.title = "Updated"
            $0.children = [added]
        })
        XCTAssertEqual(calls, 1)
        XCTAssertNil(root.find(target.id))
        XCTAssertEqual(root.find(replacementID)?.title, "Updated")
        XCTAssertEqual(root.parent(of: replacementID), branch.id)
        XCTAssertEqual(root.count, original.count + 1)
        XCTAssertEqual(root.children[0], untouched)
        XCTAssertEqual(root.children[1].children[0], preceding)
        XCTAssertEqual(original.find(target.id), target)

        let removed = root.remove(replacementID)
        XCTAssertEqual(removed?.children, [added])
        XCTAssertEqual(root.children[1].children, [preceding])
        XCTAssertNil(root.find(replacementID))
    }

    func testSheetEditingFindsLaterFloatingTreesAndProtectsTheCentralRoot() {
        let attached = Topic(title: "Attached", children: [Topic(title: "Attached leaf")])
        let untouched = Topic(title: "Floating one", children: [Topic(title: "Floating leaf")])
        let target = Topic(title: "Target", children: [Topic(title: "Kept child")])
        let branch = Topic(title: "Floating two", children: [target])
        var sheet = Sheet(root: Topic(title: "Root", children: [attached]))
        sheet.floating = [untouched, branch]
        let original = sheet
        var calls = 0

        XCTAssertFalse(sheet.update(UUID()) { _ in calls += 1 })
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(sheet, original)
        let rootID = sheet.root.id
        XCTAssertNil(sheet.remove(rootID))
        XCTAssertNil(sheet.remove(UUID()))
        XCTAssertTrue(sheet.update(target.id) { $0.notes = "Preserved note"; calls += 1 })
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(sheet.root, original.root)
        XCTAssertEqual(sheet.floating[0], untouched)

        let removed = sheet.remove(target.id)
        XCTAssertEqual(removed?.notes, "Preserved note")
        XCTAssertEqual(removed?.children, target.children)
        XCTAssertTrue(sheet.floating[1].children.isEmpty)
        XCTAssertEqual(sheet.remove(branch.id)?.id, branch.id)
        XCTAssertEqual(sheet.floating, [untouched])
        XCTAssertEqual(original.floating, [untouched, branch])
    }

    func testBulkRemovalKeepsNestedPlanIndicesAndAnnotationMembershipStable() {
        let firstLeaf = Topic(title: "First leaf")
        let first = Topic(title: "First", children: [firstLeaf])
        let second = Topic(title: "Second")
        let deepLeaf = Topic(title: "Deep leaf")
        let deep = Topic(title: "Remove deeply", children: [deepLeaf])
        let keptChild = Topic(title: "Kept child")
        let keptBranch = Topic(title: "Kept branch", children: [keptChild, deep])
        let last = Topic(title: "Last")
        let floatingLeaf = Topic(title: "Floating leaf")
        let floating = Topic(title: "Remove floating", children: [floatingLeaf])
        let keptFloating = Topic(title: "Keep floating", children: [Topic(title: "Stay")])
        var sheet = Sheet(root: Topic(title: "Root", children: [first, second, keptBranch, last]))
        sheet.floating = [floating, keptFloating]

        let survivingRelation = Relationship(source: keptChild.id, target: last.id, title: "Keep")
        sheet.relationships = [
            Relationship(source: deepLeaf.id, target: last.id),
            survivingRelation
        ]
        var partialBoundary = Boundary(topics: [first.id, keptBranch.id, deep.id, last.id], title: "Keep boundary")
        partialBoundary.lineStyle = "dotted"
        sheet.boundaries = [partialBoundary, Boundary(topics: [second.id, floatingLeaf.id])]
        let partialSummary = Summary(topics: [deep.id, last.id], title: "Keep summary")
        sheet.summaries = [partialSummary, Summary(topics: [floating.id])]
        let original = sheet
        let protectedRoot = sheet.root.id

        let removed = sheet.removeTopics([
            protectedRoot, first.id, second.id, deep.id, deepLeaf.id,
            floating.id, floatingLeaf.id, UUID()
        ])
        XCTAssertEqual(removed, Set([
            first.id, firstLeaf.id, second.id, deep.id, deepLeaf.id,
            floating.id, floatingLeaf.id
        ]))
        XCTAssertEqual(sheet.root.id, protectedRoot)
        XCTAssertEqual(sheet.root.children.map(\.id), [keptBranch.id, last.id])
        XCTAssertEqual(sheet.root.children[0].children, [keptChild])
        XCTAssertEqual(sheet.floating, [keptFloating])
        XCTAssertEqual(sheet.relationships, [survivingRelation])
        XCTAssertEqual(sheet.boundaries.map(\.id), [partialBoundary.id])
        XCTAssertEqual(sheet.boundaries[0].topics, [keptBranch.id, last.id])
        XCTAssertEqual(sheet.boundaries[0].lineStyle, "dotted")
        XCTAssertEqual(sheet.summaries.map(\.id), [partialSummary.id])
        XCTAssertEqual(sheet.summaries[0].topics, [last.id])
        XCTAssertEqual(original.root.children, [first, second, keptBranch, last])
    }

    func testMissingEditsAndVisibleAncestorPathsLeaveTheSheetUntouched() {
        var target = Topic(title: "Folded target", children: [Topic(title: "Hidden child")])
        target.collapsed = true
        var sheet = Sheet(root: Topic(title: "Root", children: [target]))
        // Unknown annotations must not be opportunistically rewritten by a no-op.
        sheet.boundaries = [Boundary(topics: [UUID()], title: "Opaque membership")]
        sheet.summaries = [Summary(topics: [], title: "Retain until an actual edit")]
        let original = sheet
        let rootID = sheet.root.id

        XCTAssertTrue(sheet.removeTopics([rootID, UUID()]).isEmpty)
        XCTAssertFalse(sheet.revealAncestors(of: target.id))
        XCTAssertFalse(sheet.revealAncestors(of: UUID()))
        XCTAssertEqual(sheet, original)
    }

    func testWorkbookCloneCarriesCrossSheetOpaqueAliasesThroughUnsavedCopies() {
        let rawSummary: JSONValue = .object([
            "id": .string("native-summary"),
            "href": .string("xmind:#vendor%20target"),
            "custom": .object(["retain": .bool(true)])
        ])
        var first = Sheet(title: "First")
        first.root.link = " XmInD:#vendor%20target\n"
        first.root.extras["children"] = .object(["summary": .array([rawSummary])])
        first.extras["vendor-sheet-data"] = .string("Unchanged")
        var second = Sheet(title: "Second")
        second.root.foreignID = "vendor target"
        second.root.link = "xmind:#" + first.root.id.uuidString
        let source = Workbook(sheets: [first, second])

        let copied = source.reidentified()
        let copiedTarget = copied.sheets[1].root.id
        XCTAssertEqual(copied.sheets[0].root.link, "xmind:#" + copiedTarget.uuidString)
        XCTAssertEqual(references(in: copied.sheets[0])["vendor target"], .string(copiedTarget.uuidString))
        XCTAssertEqual(copied.sheets[0].root.extras, first.root.extras)
        XCTAssertEqual(copied.sheets[0].extras["vendor-sheet-data"], first.extras["vendor-sheet-data"])
        XCTAssertNil(copied.sheets[1].root.foreignID)

        let copiedAgain = copied.reidentified()
        let newestTarget = copiedAgain.sheets[1].root.id
        let aliases = references(in: copiedAgain.sheets[0])
        XCTAssertEqual(aliases["vendor target"], .string(newestTarget.uuidString))
        XCTAssertEqual(aliases[second.root.id.uuidString], .string(newestTarget.uuidString))
        XCTAssertEqual(aliases[copiedTarget.uuidString], .string(newestTarget.uuidString))
        XCTAssertEqual(copiedAgain.sheets[0].root.extras, first.root.extras)

        let singleSheet = copied.sheets[0].duplicated()
        XCTAssertNil(references(in: singleSheet)["vendor target"])
        XCTAssertEqual(singleSheet.root.link, copied.sheets[0].root.link,
                       "Copying only one sheet must retain links outside that copy graph")
        XCTAssertEqual(source.sheets, [first, second])
    }

    func testUUIDReferencesTakePrecedenceOverLowercaseForeignAliases() {
        let nativeID = UUID(uuidString: "ABCDEF01-2345-6789-ABCD-EF0123456789")!
        let target = Topic(id: nativeID, title: "UUID target")
        let alias = nativeID.uuidString.lowercased()
        var first = Sheet(root: Topic(title: "Reference", children: [target]))
        first.root.link = "xmind:#" + alias
        first.root.extras["native-link"] = .string("xmind:#" + alias)
        var second = Sheet(title: "Alias collision")
        second.root.foreignID = alias

        let copied = Workbook(sheets: [first, second]).reidentified()
        let expected = copied.sheets[0].root.children[0].id
        let aliases = references(in: copied.sheets[0])
        XCTAssertEqual(copied.sheets[0].root.link, "xmind:#" + expected.uuidString)
        XCTAssertEqual(aliases[alias], .string(expected.uuidString))
        XCTAssertEqual(aliases[nativeID.uuidString], .string(expected.uuidString))
        XCTAssertNotEqual(expected, copied.sheets[1].root.id)
    }

    func testResourceTransferReusesBytesAndReservesEveryIncomingName() {
        let original = Data([1]), imported = Data([2]), sibling = Data([3]), shared = Data([4])
        let incoming = [
            "attachments/report.pdf": imported,
            "attachments/report-import-2.pdf": sibling,
            "resources/shared.bin": shared
        ]
        let existing = [
            "attachments/report.pdf": original,
            "resources/shared.bin": shared
        ]
        let transfer = WorkbookResourceTransfer(resources: incoming, existing: existing)
        XCTAssertEqual(transfer.remappedPaths, [
            "attachments/report.pdf": "attachments/report-import-3.pdf"
        ])
        XCTAssertEqual(transfer.resources["attachments/report-import-3.pdf"], imported)
        XCTAssertEqual(transfer.resources["attachments/report-import-2.pdf"], sibling)
        XCTAssertEqual(transfer.resources["resources/shared.bin"], shared)
        XCTAssertNil(transfer.resources["attachments/report.pdf"],
                     "The transfer contains only incoming bytes, not the destination document")

        let merged = existing.merging(transfer.resources) { current, _ in current }
        let repeated = WorkbookResourceTransfer(resources: incoming, existing: merged)
        XCTAssertEqual(repeated.remappedPaths, transfer.remappedPaths)
        XCTAssertEqual(repeated.resources, transfer.resources,
                       "Repeated imports reuse an already identical suffixed resource")
        XCTAssertEqual(merged["attachments/report.pdf"], original)
    }

    func testResourceReferencesKeepLiteralPercentPriorityAndOrdinaryText() {
        let incoming = [
            "attachments/a%20b.pdf": Data([1]),
            "attachments/a b.pdf": Data([2]),
            "docs/meeting notes.pdf": Data([3]),
            "images/pic 1.png": Data([4])
        ]
        let existing = incoming.mapValues { _ in Data([9]) }
        let transfer = WorkbookResourceTransfer(resources: incoming, existing: existing)
        var encoded = Topic(title: "Encoded")
        encoded.link = "xap:docs/meeting%20notes.pdf"
        var image = Topic(title: "Image")
        image.image = incoming["images/pic 1.png"]
        image.extras["image"] = .object([
            "src": .string("/images/pic%201.png"),
            "vendor": .string("xap:attachments/a%20b.pdf")
        ])
        var ordinary = Topic(title: "Ordinary hyperlink")
        ordinary.link = "attachments/a%20b.pdf"
        var root = Topic(title: "xap:attachments/a%20b.pdf", children: [encoded, image, ordinary])
        root.link = "xap:/attachments/a%20b.pdf"
        root.notes = "Keep xap:attachments/a%20b.pdf as literal prose."
        root.extras["vendor"] = .object(["href": .string("xap:attachments/a%20b.pdf")])
        let original = root

        let rewritten = transfer.rewriting(root)
        XCTAssertEqual(rewritten.link, "xap:attachments/a%2520b-import-3.pdf",
                       "The exact literal-percent entry wins before percent decoding")
        XCTAssertEqual(rewritten.children[0].link, "xap:docs/meeting%20notes-import-2.pdf")
        XCTAssertEqual(object(rewritten.children[1].extras["image"])["src"],
                       .string("xap:images/pic%201-import-2.png"))
        XCTAssertEqual(object(rewritten.children[1].extras["image"])["vendor"],
                       object(image.extras["image"])["vendor"])
        XCTAssertEqual(rewritten.children[2].link, ordinary.link)
        XCTAssertEqual(rewritten.title, root.title)
        XCTAssertEqual(rewritten.notes, root.notes)
        XCTAssertEqual(rewritten.extras["vendor"], root.extras["vendor"])
        XCTAssertEqual(root, original)
    }

    func testResourceTransferAvoidsDestinationEncodedAliasShadows() {
        let sourcePath = "attachments/a b.pdf"
        let incoming = [sourcePath: Data([2])]
        let cases: [(existing: [String: Data], destination: String)] = [
            ([
                sourcePath: Data([1]),
                "attachments/a%20b-import-2.pdf": Data([3])
            ], "attachments/a b-import-3.pdf"),
            ([
                "attachments/a%20b.pdf": Data([3])
            ], "attachments/a b-import-2.pdf"),
            ([
                sourcePath: Data([2]),
                "attachments/a%20b.pdf": Data([3])
            ], "attachments/a b-import-2.pdf")
        ]
        var source = Topic(title: "Incoming attachment")
        source.link = "xap:attachments/a%20b.pdf"

        for entry in cases {
            let transfer = WorkbookResourceTransfer(resources: incoming, existing: entry.existing)
            XCTAssertEqual(transfer.remappedPaths[sourcePath], entry.destination)
            let rewritten = transfer.rewriting(source)
            let merged = entry.existing.merging(transfer.resources) { current, _ in current }
            XCTAssertEqual(
                WorkbookResourceTransfer.referencedResources(in: [rewritten], from: merged),
                [entry.destination: Data([2])],
                "A canonical encoded reference must still resolve to the incoming bytes")
            for (path, bytes) in entry.existing {
                XCTAssertEqual(merged[path], bytes, "Import must retain every destination byte entry")
            }
        }
        XCTAssertEqual(source.link, "xap:attachments/a%20b.pdf")
    }

    func testResourceTransferDoesNotHijackDestinationEncodedReferences() {
        let names: [(raw: String, encoded: String)] = [
            ("a b.pdf", "a%20b.pdf"),
            ("a?b.pdf", "a%3Fb.pdf"),
            ("a#b.pdf", "a%23b.pdf"),
            ("a%b.pdf", "a%25b.pdf")
        ]
        for name in names {
            let existingPath = "attachments/" + name.raw
            let incomingPath = "attachments/" + name.encoded
            let existing = [existingPath: Data([1])]
            let incoming = [incomingPath: Data([2])]
            var originalTopic = Topic(title: "Destination attachment")
            originalTopic.link = "xap:" + incomingPath
            var source = Topic(title: "Incoming literal-percent attachment")
            source.link = "xap:" + incomingPath.replacingOccurrences(of: "%", with: "%25")

            let transfer = WorkbookResourceTransfer(resources: incoming, existing: existing)
            let expectedPath = "attachments/" + String(name.encoded.dropLast(4)) + "-import-2.pdf"
            XCTAssertEqual(transfer.remappedPaths[incomingPath], expectedPath)
            let merged = existing.merging(transfer.resources) { current, _ in current }
            XCTAssertEqual(
                WorkbookResourceTransfer.referencedResources(in: [originalTopic], from: merged),
                existing,
                "A new literal-percent key must not capture the destination's existing encoded href")
            XCTAssertEqual(
                WorkbookResourceTransfer.referencedResources(in: [transfer.rewriting(source)], from: merged),
                [expectedPath: Data([2])])

            let completeNamespace = existing.merging(incoming) { current, _ in current }
            let unchanged = WorkbookResourceTransfer(
                resources: completeNamespace, existing: completeNamespace)
            XCTAssertTrue(unchanged.remappedPaths.isEmpty,
                          "An identical namespace keeps its existing exact-key precedence")
            XCTAssertEqual(unchanged.resources, completeNamespace)
            XCTAssertEqual(unchanged.rewriting(source), source)
        }
    }

    func testResourceTransferAvoidsDecodedAbsolutePathShadowing() {
        let sourcePath = "/attachments/a/b.pdf"
        let existingPath = "attachments/a%2fb.pdf"
        let existing = [existingPath: Data([1])]
        let incoming = [sourcePath: Data([2])]
        var originalTopic = Topic(title: "Destination attachment")
        originalTopic.link = "xap:/attachments/a%2fb.pdf"
        var source = Topic(title: "Incoming absolute resource path")
        source.link = "xap:" + sourcePath

        let transfer = WorkbookResourceTransfer(resources: incoming, existing: existing)
        let expectedPath = "/attachments/a/b-import-2.pdf"
        XCTAssertEqual(transfer.remappedPaths[sourcePath], expectedPath)
        let merged = existing.merging(transfer.resources) { current, _ in current }
        XCTAssertEqual(
            WorkbookResourceTransfer.referencedResources(in: [originalTopic], from: merged),
            existing,
            "An absolute decoded key must not preempt the relative exact-key fallback")
        XCTAssertEqual(
            WorkbookResourceTransfer.referencedResources(in: [transfer.rewriting(source)], from: merged),
            [expectedPath: Data([2])])
    }

    func testReferencedResourcesFollowOnlyLiveAndKnownNativeFields() {
        let attached = "attachments/report.pdf"
        let nativeImage = "resources/native image.png"
        let unused = "resources/unused.bin"
        let available = [attached: Data([1]), nativeImage: Data([2]), unused: Data([3])]
        var linked = Topic(title: "Attached")
        linked.link = "xap:" + attached
        var clearedImage = Topic(title: "Cleared")
        clearedImage.extras["image"] = .object(["src": .string("xap:" + unused)])
        var text = Topic(title: "xap:" + unused)
        text.link = unused
        text.notes = "xap:" + unused
        text.extras["vendor"] = .object(["href": .string("xap:" + unused)])
        var parent = Topic(title: "Native children")
        parent.extras["children"] = .object([
            "summary": .array([.object([
                "id": .string("summary"),
                "image": .object(["src": .string("resources/native%20image.png")]),
                "__aexusArchiveImport": .object(["href": .string("xap:" + unused)])
            ])]),
            "vendor-children": .array([.object(["href": .string("xap:" + unused)])])
        ])

        let collected = WorkbookResourceTransfer.referencedResources(
            in: [linked, clearedImage, text, parent], from: available)
        XCTAssertEqual(collected, [attached: Data([1]), nativeImage: Data([2])])
        XCTAssertNil(collected[unused])

        var sheetOnly = Sheet(title: "Sheet-level native children")
        sheetOnly.extras["children"] = .object([
            "callout": .array([.object(["href": .string("xap:" + attached)])]),
            "vendor-children": .array([.object(["href": .string("xap:" + unused)])])
        ])
        sheetOnly.extras["href"] = .string("xap:" + unused)
        sheetOnly.extras["image"] = .object(["src": .string(unused)])
        XCTAssertEqual(
            WorkbookResourceTransfer.referencedResources(in: sheetOnly, from: available),
            [attached: Data([1])],
            "Sheet-level native child topics are known; sheet href/image and vendor fields are opaque")
    }

    func testWorkbookResourceRebasePreservesNativeCarriersAndManifestDescriptors() {
        let attachment = "attachments/report.pdf"
        let imagePath = "resources/photo.png"
        let untouchedVendor: JSONValue = .object([
            "href": .string("xap:" + attachment),
            "image": .object(["src": .string(imagePath)])
        ])
        let nativeChild: JSONValue = .object([
            "id": .string("native-summary"),
            "href": .string("xap:" + attachment),
            "image": .object(["src": .string(imagePath)]),
            "__aexusArchiveImport": untouchedVendor
        ])
        var sheet = Sheet(title: "Import")
        let summaryID = UUID()
        let origin: JSONValue = .object([
            "owner": .string(sheet.root.id.uuidString),
            "record": .object(["vendor-record": untouchedVendor]),
            "child": nativeChild,
            "vendor-origin": untouchedVendor
        ])
        let origins: JSONValue = .object([
            "boundaries": .object([:]),
            "summaries": .object([summaryID.uuidString: origin]),
            "vendor-origins": untouchedVendor
        ])
        sheet.root.extras["children"] = .object(["summary": .array([nativeChild])])
        sheet.extras["children"] = .object([
            "callout": .array([nativeChild]),
            "vendor-children": .array([untouchedVendor])
        ])
        sheet.extras["href"] = .string("xap:" + attachment)
        sheet.extras["image"] = .object(["src": .string(imagePath)])
        sheet.extras["__aexusArchiveImport"] = .object([
            "version": .number(1), "scope": .string("sheet"),
            "groups": .object([:]), "annotationOrigins": origins,
            "original": untouchedVendor
        ])
        sheet.extras["aexus"] = .object(["nativeAnnotationPayloads": .object([
            "format": .string("org.aexus.mindmap.native-annotation-payloads"),
            "version": .number(1), "records": origins, "original": untouchedVendor
        ])])
        var book = Workbook(sheets: [sheet])
        book.resources = [attachment: Data([1]), imagePath: Data([2])]
        let descriptor: JSONValue = .object([
            "media-type": .string("application/pdf"), "vendor": untouchedVendor
        ])
        let reservedDescriptor: JSONValue = .object(["vendor-reservation": .bool(true)])
        book.manifest = [
            "file-entries": .object([
                attachment: descriptor,
                "attachments/report-import-2.pdf": reservedDescriptor,
                imagePath: .object(["image-vendor": .number(2)])
            ]),
            "vendor-manifest": untouchedVendor
        ]
        book.metadata["vendor-metadata"] = untouchedVendor
        let original = book
        let destination = [attachment: Data([8]), imagePath: Data([9])]

        let rebased = book.rebasingResources(against: destination)
        XCTAssertEqual(rebased.resources["attachments/report-import-3.pdf"], Data([1]),
                       "An existing source manifest entry also reserves its path")
        XCTAssertEqual(rebased.resources["resources/photo-import-2.png"], Data([2]))
        let importState = object(rebased.sheets[0].extras["__aexusArchiveImport"])
        let changedOrigins = object(importState["annotationOrigins"])
        let changedOrigin = object(object(changedOrigins["summaries"])[summaryID.uuidString])
        let changedChild = object(changedOrigin["child"])
        XCTAssertEqual(changedChild["href"], .string("xap:attachments/report-import-3.pdf"))
        XCTAssertEqual(object(changedChild["image"])["src"], .string("xap:resources/photo-import-2.png"))
        XCTAssertEqual(changedChild["__aexusArchiveImport"], untouchedVendor)
        XCTAssertEqual(changedOrigin["record"], object(origin)["record"])
        XCTAssertEqual(changedOrigin["vendor-origin"], untouchedVendor)
        XCTAssertEqual(changedOrigins["vendor-origins"], untouchedVendor)
        XCTAssertEqual(importState["original"], untouchedVendor)
        let sheetChildren = object(rebased.sheets[0].extras["children"])
        if case .array(let callouts)? = sheetChildren["callout"] {
            XCTAssertEqual(object(callouts.first)["href"],
                           .string("xap:attachments/report-import-3.pdf"))
        } else {
            XCTFail("The native sheet-level callout must survive resource rebasing")
        }
        XCTAssertEqual(sheetChildren["vendor-children"], .array([untouchedVendor]))
        XCTAssertEqual(rebased.sheets[0].extras["href"], sheet.extras["href"])
        XCTAssertEqual(rebased.sheets[0].extras["image"], sheet.extras["image"])

        let app = object(rebased.sheets[0].extras["aexus"])
        let persisted = object(app["nativeAnnotationPayloads"])
        XCTAssertEqual(persisted["records"], importState["annotationOrigins"])
        XCTAssertEqual(persisted["original"], untouchedVendor)
        let entries = object(rebased.manifest["file-entries"])
        XCTAssertNil(entries[attachment])
        XCTAssertEqual(entries["attachments/report-import-3.pdf"], descriptor)
        XCTAssertEqual(entries["attachments/report-import-2.pdf"], reservedDescriptor)
        XCTAssertEqual(entries["resources/photo-import-2.png"], .object(["image-vendor": .number(2)]))
        XCTAssertEqual(rebased.manifest["vendor-manifest"], untouchedVendor)
        XCTAssertEqual(rebased.metadata, book.metadata)
        XCTAssertEqual(book, original)
        XCTAssertEqual(book.rebasingResources(against: book.resources), original)
    }

    func testWorkbookResourceRebaseReservesDestinationManifestOnlyEntries() {
        let path = "resources/a.bin"
        let sourceDescriptor: JSONValue = .object(["source-vendor": .number(1)])
        let targetDescriptor: JSONValue = .object(["target-vendor": .number(2)])
        var sourceSheet = Sheet(title: "Import")
        sourceSheet.root.link = "xap:" + path
        var source = Workbook(sheets: [sourceSheet])
        source.resources = [path: Data([2])]
        source.manifest["file-entries"] = .object([path: sourceDescriptor])
        let originalSource = source

        var destination = Workbook(sheets: [Sheet(title: "Destination")])
        destination.resources = [path: Data([1])]
        destination.manifest["file-entries"] = .object([
            "resources/a-import-2.bin": targetDescriptor
        ])
        let originalDestination = destination
        let rebased = source.rebasingResources(against: destination)
        XCTAssertEqual(rebased.resources, ["resources/a-import-3.bin": Data([2])])
        XCTAssertEqual(rebased.sheets[0].root.link, "xap:resources/a-import-3.bin")
        XCTAssertEqual(object(rebased.manifest["file-entries"]),
                       ["resources/a-import-3.bin": sourceDescriptor])
        XCTAssertEqual(destination, originalDestination)
        XCTAssertEqual(source, originalSource)

        var reservedOriginal = Workbook(sheets: [Sheet(title: "Manifest-only destination")])
        reservedOriginal.manifest["file-entries"] = .object([path: targetDescriptor])
        let originalReservation = reservedOriginal
        let rebasedOriginal = source.rebasingResources(against: reservedOriginal)
        XCTAssertEqual(rebasedOriginal.resources, ["resources/a-import-2.bin": Data([2])],
                       "An incoming original path must also avoid a destination manifest-only key")
        XCTAssertEqual(rebasedOriginal.sheets[0].root.link, "xap:resources/a-import-2.bin")
        XCTAssertEqual(object(rebasedOriginal.manifest["file-entries"]),
                       ["resources/a-import-2.bin": sourceDescriptor])
        XCTAssertEqual(reservedOriginal, originalReservation)

        let clipboardTransfer = WorkbookResourceTransfer(
            resources: source.resources, existing: reservedOriginal)
        XCTAssertEqual(clipboardTransfer.resources, rebasedOriginal.resources)
        XCTAssertEqual(clipboardTransfer.rewriting(sourceSheet).root.link,
                       rebasedOriginal.sheets[0].root.link,
                       "Topic clipboard imports must also avoid target manifest-only entries")
    }

    func testResourceTransferKeepsDistinctDescriptorsWhenSuffixCandidatesConverge() {
        let firstPath = "a-import-2."
        let secondPath = "a.-import-2"
        let reusedPath = "a-import-2.-import-2"
        let secondDestination = "a-import-3.-import-2"
        let firstDescriptor: JSONValue = .object(["origin": .string("first")])
        let secondDescriptor: JSONValue = .object(["origin": .string("second")])
        var source = Workbook(sheets: [Sheet(title: "Import")])
        source.resources = [firstPath: Data([2]), secondPath: Data([2])]
        source.manifest["file-entries"] = .object([
            firstPath: firstDescriptor, secondPath: secondDescriptor
        ])
        let existing = [
            firstPath: Data([1]), secondPath: Data([1]), reusedPath: Data([2])
        ]

        let rebased = source.rebasingResources(against: existing)
        XCTAssertEqual(rebased.resources, [
            reusedPath: Data([2]), secondDestination: Data([2])
        ])
        XCTAssertEqual(object(rebased.manifest["file-entries"]), [
            reusedPath: firstDescriptor, secondDestination: secondDescriptor
        ], "Same-byte reuse must not merge two source entries with distinct opaque descriptors")
    }

    private func object(_ value: JSONValue?) -> [String: JSONValue] {
        guard case .object(let result)? = value else {
            XCTFail("Expected a retained native object")
            return [:]
        }
        return result
    }

    private func references(in sheet: Sheet) -> [String: JSONValue] {
        guard case .object(let state)? = sheet.extras["__aexusCloneProvenance"],
              case .object(let references)? = state["topics"] else {
            XCTFail("A copied sheet must retain its versioned native-reference bridge")
            return [:]
        }
        return references
    }
}
