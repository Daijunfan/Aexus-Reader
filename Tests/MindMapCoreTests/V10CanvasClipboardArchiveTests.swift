import XCTest
import Foundation
import AppKit
import MindMapCore
import MindMapCanvas
@testable import MindMapCodec

/// Clipboard is the public action under test. Native fixtures and emitted JSON
/// independently check rich summaries that the modeled title cannot represent.
final class V10CanvasClipboardArchiveTests: XCTestCase {
    private typealias Object = [String: JSONValue]
    private let attachmentPath = "resources/summary.bin"
    private let imagePath = "resources/summary-image.bin"
    private let attachmentBytes = Data([1, 7, 13, 255])
    private let imageBytes = Data([2, 8, 14, 254])
    private let oldAttachmentBytes = Data([31, 32, 33])
    private let oldImageBytes = Data([41, 42, 43])
    private let vendor: JSONValue = .object([
        "literal-id": .string("rich-summary"),
        "literal-link": .string("xmind:#a"),
        "opaque": .array([.number(17), .bool(true), .null])
    ])

    private func object(_ value: JSONValue?) throws -> Object {
        guard case .object(let fields)? = value else {
            XCTFail("Expected native JSON object")
            throw MindMapArchiveError.invalidContent("Expected native JSON object")
        }
        return fields
    }

    private func objects(_ value: JSONValue?) -> [Object] {
        guard case .array(let values)? = value else { return [] }
        return values.compactMap { if case .object(let fields) = $0 { return fields }; return nil }
    }

    private func string(_ value: JSONValue?) throws -> String {
        guard case .string(let value)? = value else {
            XCTFail("Expected native JSON string")
            throw MindMapArchiveError.invalidContent("Expected native JSON string")
        }
        return value
    }

    private func nativeTopics(_ sheet: Object) throws -> [Object] {
        var result: [Object] = [], pending = [try object(sheet["rootTopic"])]
        while let topic = pending.popLast() {
            result.append(topic)
            if case .object(let groups)? = topic["children"] {
                for key in ["attached", "detached", "summary", "callout"] {
                    pending.append(contentsOf: objects(groups[key]))
                }
            }
        }
        return result
    }

    private func fixture(deferred: Bool) throws -> Workbook {
        let rich: Object = [
            "id": .string("rich-summary"), "title": .string("Rich summary"),
            "href": .string("xap:" + attachmentPath),
            "image": .object(["src": .string("xap:" + imagePath), "vendor": vendor]),
            "notes": .object(["plain": .object(["content": .string("Retained rich notes")])]),
            "vendor": vendor,
            "__aexusArchiveImport": .object([
                "version": .number(1), "scope": .string("topic"), "groups": .object([:])
            ]),
            "children": .object(["attached": .array([.object([
                "id": .string("rich-leaf"), "title": .string("Native detail"),
                "href": .string("xmind:#a"), "vendor": vendor
            ])])])
        ]
        let owner: Object = [
            "id": .string("owner"), "title": .string("Owner"),
            "children": .object([
                "attached": .array([
                    .object(["id": .string("a"), "title": .string("A")]),
                    .object(["id": .string("b"), "title": .string("B")])
                ]),
                "summary": .array([.object(rich)])
            ]),
            "summaries": .array([.object([
                "id": .string("summary"), "range": .string("(0,1)"),
                "topicId": .string("rich-summary"), "vendor": vendor,
                "style": .object([
                    "id": .string("summary-style"),
                    "properties": .object(["line-width": .string("2.75pt"), "vendor": vendor])
                ])
            ])])
        ]
        let native: Object = [
            "id": .string("source-sheet"),
            "rootTopic": .object([
                "id": .string("root"), "title": .string("Root"),
                "children": .object(["attached": .array([.object(owner)])])
            ])
        ]
        let resources = [attachmentPath: attachmentBytes, imagePath: imageBytes,
                         "resources/unused.bin": Data([99])]
        var reader = XmindJSONReader(resources: resources)
        var sheet = try reader.sheet(native)
        if deferred {
            let second = try XCTUnwrap(sheet.allTopics.first { $0.title == "B" }?.id)
            XCTAssertTrue(sheet.move(second, to: sheet.root.id))
            // Native ranges cannot describe members under different parents.
            // Round-trip through the actual writer/reader to exercise its stored
            // origin carrier rather than retaining the original owning parent.
            var writer = XmindJSONWriter(resources: resources)
            let saved = writer.sheet(sheet)
            reader = XmindJSONReader(resources: writer.resources)
            sheet = try reader.sheet(saved)
        }
        var workbook = Workbook(sheets: [sheet])
        workbook.resources = resources
        workbook.manifest["file-entries"] = .object([
            attachmentPath: .object(["media-type": .string("application/octet-stream"), "vendor": vendor]),
            imagePath: .object(["vendor": vendor]),
            "resources/unused.bin": .object(["unused": .bool(true)])
        ])
        return workbook
    }

    private func destination() -> Workbook {
        var sheet = Sheet(root: Topic(title: "Destination"))
        sheet.extras["destination-vendor"] = vendor
        var book = Workbook(sheets: [sheet])
        book.resources = [attachmentPath: oldAttachmentBytes, imagePath: oldImageBytes]
        book.manifest["file-entries"] = .object([
            attachmentPath: .object(["destination-original": .bool(true)]),
            "resources/summary-import-2.bin": .object(["reserved-without-bytes": .bool(true)])
        ])
        return book
    }

    @discardableResult private func assertRichNative(_ book: Workbook, copies: Int) throws -> Set<String> {
        let sheet = try XCTUnwrap(book.sheets.first)
        var writer = XmindJSONWriter(resources: book.resources)
        let native = writer.sheet(sheet)
        let topics = try nativeTopics(native)
        let ids = try topics.map { try string($0["id"]) }
        XCTAssertEqual(Set(ids).count, ids.count, "Every pasted native definition must have its own identity")
        let summaries = topics.filter { $0["title"] == .string("Rich summary") }
        XCTAssertEqual(summaries.count, copies)
        let records = topics.flatMap { objects($0["summaries"]) }
        let manifest = try object(book.manifest["file-entries"])
        for summary in summaries {
            let id = try string(summary["id"])
            XCTAssertNotEqual(id, "rich-summary")
            XCTAssertEqual(summary["vendor"], vendor)
            XCTAssertEqual(summary["__aexusArchiveImport"], .object([
                "version": .number(1), "scope": .string("topic"), "groups": .object([:])
            ]), "Private-looking vendor payload inside an opaque native child must stay opaque")
            XCTAssertEqual(try object(try object(summary["notes"])["plain"])["content"], .string("Retained rich notes"))
            let href = try string(summary["href"])
            let image = try object(summary["image"])
            XCTAssertEqual(image["vendor"], vendor)
            for (reference, originalPath, bytes) in [
                (href, attachmentPath, attachmentBytes),
                (try string(image["src"]), imagePath, imageBytes)
            ] {
                XCTAssertTrue(reference.hasPrefix("xap:"))
                let raw = String(reference.dropFirst(4))
                let path = raw.removingPercentEncoding ?? raw
                XCTAssertNotEqual(path, originalPath)
                XCTAssertEqual(writer.resources[path], bytes)
                XCTAssertEqual(try object(manifest[path])["vendor"], vendor,
                               "Selected resource descriptors must follow their remapped entry")
            }
            let record = try XCTUnwrap(records.first { $0["topicId"] == .string(id) })
            XCTAssertEqual(record["vendor"], vendor)
            XCTAssertEqual(try object(try object(record["style"])["properties"])["vendor"], vendor)
            XCTAssertEqual(try object(try object(record["style"])["properties"])["line-width"], .string("2.75pt"))
            let modeledID = try XCTUnwrap(UUID(uuidString: string(record["id"])))
            let modeled = try XCTUnwrap(sheet.summaries.first { $0.id == modeledID })
            let member = try XCTUnwrap(modeled.topics.first { sheet.find($0)?.title == "A" })
            let detail = try XCTUnwrap(objects(try object(summary["children"])["attached"]).first)
            XCTAssertEqual(detail["href"], .string("xmind:#" + member.uuidString))
            XCTAssertEqual(detail["vendor"], vendor)
        }
        XCTAssertEqual(writer.resources[attachmentPath], oldAttachmentBytes)
        XCTAssertEqual(writer.resources[imagePath], oldImageBytes)
        XCTAssertNil(writer.resources["resources/unused.bin"])
        XCTAssertNil(manifest["resources/unused.bin"])
        XCTAssertEqual(manifest[attachmentPath], .object(["destination-original": .bool(true)]))
        XCTAssertEqual(manifest["resources/summary-import-2.bin"], .object(["reserved-without-bytes": .bool(true)]))
        XCTAssertEqual(sheet.extras["destination-vendor"], vendor)
        return Set(try summaries.map { try string($0["id"]) })
    }

    @MainActor private func exercise(copyParent: Bool, deferred: Bool) throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let source = MindStore(workbook: try fixture(deferred: deferred))
        source.selection = Set(source.sheet.allTopics.filter {
            copyParent ? $0.title == "Owner" : ["A", "B"].contains($0.title)
        }.map(\.id))
        let sourceBefore = source.workbook
        let target = MindStore(workbook: destination())
        target.selection = [target.sheet.root.id]
        let before = target.workbook
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        TopicClipboard.withPasteboard(pasteboard) {
            XCTAssertTrue(TopicClipboard.copy(from: source))
            TopicClipboard.paste(into: target)
        }
        let firstSelection = target.selection
        let firstIDs = try assertRichNative(target.workbook, copies: 1)
        let after = target.workbook
        target.undo()
        XCTAssertEqual(target.workbook, before, "Undo must restore topics, origins and resource bytes together")
        XCTAssertFalse(target.canUndo)
        target.redo()
        XCTAssertEqual(target.workbook, after)
        target.selection = [target.sheet.root.id]
        TopicClipboard.withPasteboard(pasteboard) { TopicClipboard.paste(into: target) }
        let repeatedIDs = try assertRichNative(target.workbook, copies: 2)
        XCTAssertTrue(firstIDs.isSubset(of: repeatedIDs))
        XCTAssertEqual(target.workbook.resources, after.resources, "Repeat paste must reuse identical transferred bytes")

        // Copy an unsaved pasted selection: no disk round-trip may be required to
        // resolve its fresh native definitions and origin records a second time.
        target.selection = firstSelection
        let third = MindStore(workbook: destination())
        third.selection = [third.sheet.root.id]
        TopicClipboard.withPasteboard(pasteboard) {
            XCTAssertTrue(TopicClipboard.copy(from: target))
            TopicClipboard.paste(into: third)
        }
        let thirdIDs = try assertRichNative(third.workbook, copies: 1)
        XCTAssertTrue(thirdIDs.isDisjoint(with: repeatedIDs))
        XCTAssertEqual(source.workbook, sourceBefore)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v10-clipboard-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("clipboard.xmind")
        try MindMapArchive.save(target.workbook, to: url)
        let reloaded = try MindMapArchive.load(url)
        XCTAssertEqual(reloaded.sheets[0].summaries.count, 2)
        _ = try assertRichNative(reloaded, copies: 2)
    }

    @MainActor func testSiblingSelectionRetainsRichSummaryWithoutOwningParent() async throws {
        try exercise(copyParent: false, deferred: false)
    }

    @MainActor func testWholeParentSelectionRetainsRichSummaryAndFreshNativeIdentities() async throws {
        try exercise(copyParent: true, deferred: false)
    }

    @MainActor func testDeferredSummaryCarrierSurvivesClipboardAndRepeatedPaste() async throws {
        try exercise(copyParent: false, deferred: true)
    }
}
