import XCTest
import Foundation
import CoreGraphics
import ImageIO
import MindMapCore
import MindMapCodec

/// Manager executes these archive and export regressions. Members author and
/// statically inspect source only; fixtures are independent native JSON.
final class V7CodecTests: XCTestCase {
    private typealias Object = [String: JSONValue]

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v7-codec-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func object(
        _ value: JSONValue?, file: StaticString = #filePath, line: UInt = #line
    ) throws -> Object {
        let fields: Object?
        if case .object(let raw)? = value { fields = raw } else { fields = nil }
        return try XCTUnwrap(fields, "Expected native JSON object", file: file, line: line)
    }

    private func array(
        _ value: JSONValue?, file: StaticString = #filePath, line: UInt = #line
    ) throws -> [JSONValue] {
        let values: [JSONValue]?
        if case .array(let raw)? = value { values = raw } else { values = nil }
        return try XCTUnwrap(values, "Expected native JSON array", file: file, line: line)
    }

    private func archiveTool(
        _ executable: String, arguments: [String], directory: URL? = nil
    ) throws -> Data {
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
        return data
    }

    private func fixture(_ sheet: Object, in folder: URL,
                         resources: [String: Data] = [:]) throws -> URL {
        let contents = folder.appendingPathComponent("fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try JSONEncoder().encode([sheet]).write(to: contents.appendingPathComponent("content.json"))
        for (path, data) in resources {
            let url = contents.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let archive = folder.appendingPathComponent("input.xmind")
        _ = try archiveTool("/usr/bin/zip", arguments: ["-q", "-r", archive.path, "."],
                            directory: contents)
        return archive
    }

    private func nativeSheet(at url: URL) throws -> Object {
        let data = try archiveTool("/usr/bin/unzip", arguments: ["-p", url.path, "content.json"])
        return try XCTUnwrap(try JSONDecoder().decode([Object].self, from: data).first)
    }

    private func editNativeSheet(at url: URL, in folder: URL,
                                 _ change: (inout Object) throws -> Void) throws {
        var sheet = try nativeSheet(at: url)
        try change(&sheet)
        let edit = folder.appendingPathComponent("external-edit-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: edit, withIntermediateDirectories: true)
        try JSONEncoder().encode([sheet]).write(to: edit.appendingPathComponent("content.json"))
        _ = try archiveTool("/usr/bin/zip", arguments: ["-q", "-X", url.path, "content.json"],
                            directory: edit)
    }

    func testCoordinateMetadataSurvivesNoOpMoveAndClearWithoutResurrection() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let vendor: JSONValue = .object([
            "mode": .string("grid"), "opaque": .array([.number(7), .bool(true), .null])
        ])
        let attachedPosition: JSONValue = .object([
            "x": .string("24pt"), "y": .number(16), "vendor": vendor
        ])
        let floatingPosition: JSONValue = .object([
            "x": .number(-64), "y": .string("32"), "vendor": vendor
        ])
        let firstControl: JSONValue = .object([
            "x": .string("72pt"), "y": .number(36), "vendor": vendor
        ])
        let secondControl: JSONValue = .object([
            "x": .number(84), "y": .string("48"), "vendor": vendor
        ])
        let sheet: Object = [
            "id": .string("native-sheet"),
            "rootTopic": .object([
                "id": .string("root"), "title": .string("Root"),
                "children": .object([
                    "attached": .array([.object([
                        "id": .string("attached"), "title": .string("Attached"),
                        "position": attachedPosition
                    ])]),
                    "detached": .array([.object([
                        "id": .string("floating"), "title": .string("Floating"),
                        "position": floatingPosition
                    ])])
                ])
            ]),
            "relationships": .array([.object([
                "id": .string("relationship"),
                "end1Id": .string("attached"), "end2Id": .string("floating"),
                "controlPoints": .object(["0": firstControl, "1": secondControl]),
                "control1": firstControl, "control2": secondControl
            ])])
        ]
        var book = try MindMapArchive.load(fixture(sheet, in: folder))
        XCTAssertEqual(book.sheets[0].root.children[0].position, CGPoint(x: 24, y: 16))
        XCTAssertEqual(book.sheets[0].floating[0].position, CGPoint(x: -64, y: 32))
        XCTAssertEqual(book.sheets[0].relationships[0].control1, CGPoint(x: 72, y: 36))
        let url = folder.appendingPathComponent("saved.xmind")

        // Inspect the emitted native JSON rather than trusting a paired loader.
        try MindMapArchive.save(book, to: url)
        let unchanged = try nativeSheet(at: url)
        let children = try object(try object(unchanged["rootTopic"])["children"])
        XCTAssertEqual(try object(try array(children["attached"]).first)["position"], attachedPosition)
        XCTAssertEqual(try object(try array(children["detached"]).first)["position"], floatingPosition)
        let relationship = try object(try array(unchanged["relationships"]).first)
        XCTAssertEqual(try object(relationship["controlPoints"])["0"], firstControl)
        XCTAssertEqual(try object(relationship["controlPoints"])["1"], secondControl)
        XCTAssertEqual(relationship["control1"], firstControl)
        XCTAssertEqual(relationship["control2"], secondControl)

        book.sheets[0].root.children[0].position = CGPoint(x: 40, y: 16)
        book.sheets[0].floating[0].position = nil
        book.sheets[0].relationships[0].control1 = CGPoint(x: 90, y: 36)
        book.sheets[0].relationships[0].control2 = nil
        for _ in 0..<2 {
            try MindMapArchive.save(book, to: url)
            let native = try nativeSheet(at: url)
            let childGroups = try object(try object(native["rootTopic"])["children"])
            let attached = try object(try array(childGroups["attached"]).first)
            let floating = try object(try array(childGroups["detached"]).first)
            XCTAssertEqual(attached["position"], .object([
                "x": .number(40), "y": .number(16), "vendor": vendor
            ]))
            XCTAssertEqual(floating["position"], .object(["vendor": vendor]))
            let edge = try object(try array(native["relationships"]).first)
            let controls = try object(edge["controlPoints"])
            let moved: JSONValue = .object([
                "x": .number(90), "y": .number(36), "vendor": vendor
            ])
            XCTAssertEqual(controls["0"], moved)
            XCTAssertEqual(edge["control1"], moved)
            XCTAssertEqual(controls["1"], .object(["vendor": vendor]))
            XCTAssertEqual(edge["control2"], .object(["vendor": vendor]))
            book = try MindMapArchive.load(url)
            XCTAssertEqual(book.sheets[0].root.children[0].position, CGPoint(x: 40, y: 16))
            XCTAssertNil(book.sheets[0].floating[0].position)
            XCTAssertEqual(book.sheets[0].relationships[0].control1, CGPoint(x: 90, y: 36))
            XCTAssertNil(book.sheets[0].relationships[0].control2)
        }
    }

    func testOpaqueCoordinatePayloadsAndResourceBytesRemainUntouched() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let opaquePosition: JSONValue = .object([
            "x": .string("automatic"), "y": .number(12), "vendor-unit": .string("grid")
        ])
        let opaqueArray: JSONValue = .array([.string("future-format"), .number(17)])
        let polar: JSONValue = .object(["angle": .number(0.75), "amount": .number(0.5)])
        let controls: JSONValue = .object(["0": polar, "1": .string("automatic")])
        let sheet: Object = [
            "id": .string("opaque-sheet"),
            "rootTopic": .object([
                "id": .string("root"), "title": .string("Opaque coordinates"),
                "children": .object(["attached": .array([
                    .object(["id": .string("a"), "title": .string("A"), "position": opaquePosition]),
                    .object(["id": .string("b"), "title": .string("B"), "position": opaqueArray])
                ])])
            ]),
            "relationships": .array([.object([
                "id": .string("polar"), "end1Id": .string("a"), "end2Id": .string("b"),
                "controlPoints": controls, "control1": polar
            ])])
        ]
        let resources = [
            "resources/opaque.bin": Data([0, 1, 127, 128, 255]),
            "vendor/preferences.json": Data("{\"keep\":\"原样\"}".utf8)
        ]
        var book = try MindMapArchive.load(fixture(sheet, in: folder, resources: resources))
        let url = folder.appendingPathComponent("opaque.xmind")
        for _ in 0..<2 {
            XCTAssertTrue(book.sheets[0].root.children.allSatisfy { $0.position == nil })
            XCTAssertNil(book.sheets[0].relationships[0].control1)
            XCTAssertNil(book.sheets[0].relationships[0].control2)
            try MindMapArchive.save(book, to: url)
            let native = try nativeSheet(at: url)
            let groups = try object(try object(native["rootTopic"])["children"])
            let children = try array(groups["attached"])
            XCTAssertEqual(try object(children[0])["position"], opaquePosition)
            XCTAssertEqual(try object(children[1])["position"], opaqueArray)
            let edge = try object(try array(native["relationships"]).first)
            XCTAssertEqual(edge["controlPoints"], controls)
            XCTAssertEqual(edge["control1"], polar)
            book = try MindMapArchive.load(url)
            for (path, bytes) in resources { XCTAssertEqual(book.resources[path], bytes) }
        }
    }

    private func string(_ value: JSONValue?) throws -> String {
        let text: String?
        if case .string(let raw)? = value { text = raw } else { text = nil }
        return try XCTUnwrap(text, "Expected native string")
    }

    private func objects(_ value: JSONValue?) -> [Object] {
        guard case .array(let values)? = value else { return [] }
        return values.compactMap {
            if case .object(let fields) = $0 { return fields }
            return nil
        }
    }

    private func nativeTopics(in root: Object) -> [Object] {
        var result: [Object] = []
        var pending = [root]
        while let topic = pending.popLast() {
            result.append(topic)
            guard case .object(let groups)? = topic["children"] else { continue }
            for key in ["attached", "detached", "summary", "callout"] {
                pending.append(contentsOf: objects(groups[key]))
            }
        }
        return result
    }

    private func nativeTopic(_ id: String, in sheet: Object) throws -> Object {
        try XCTUnwrap(nativeTopics(in: object(sheet["rootTopic"])).first { $0["id"] == .string(id) })
    }

    private func topicID(_ title: String, in sheet: Sheet) throws -> UUID {
        try XCTUnwrap(sheet.allTopics.first { $0.title == title }?.id)
    }

    private func annotationFixture(in folder: URL, shared: Bool = false,
                                   transformRich: ((inout Object) throws -> Void)? = nil) throws
        -> (book: Workbook, rich: Object, boundaryStyle: JSONValue, summaryStyle: JSONValue) {
        let vendor: JSONValue = .object([
            "literal-id": .string("rich-summary"),
            "payload": .array([.string("rich-leaf"), .number(17), .bool(true)])
        ])
        let boundaryStyle: JSONValue = .object([
            "id": .string("boundary-style"),
            "properties": .object(["line-pattern": .string("dash"), "vendor": vendor])
        ])
        let summaryStyle: JSONValue = .object([
            "id": .string("summary-style"),
            "properties": .object(["line-width": .string("2.75pt"), "vendor": vendor])
        ])
        var rich: Object = [
            "id": .string("rich-summary"), "title": .string("Rich summary"),
            "href": .string("xmind:#rich-leaf"),
            "notes": .object(["plain": .object(["content": .string("Preserve rich notes")])]),
            "image": .object(["src": .string("xap:resources/summary.bin"), "vendor": vendor]),
            "style": .object(["id": .string("rich-style"),
                              "properties": .object(["svg:fill": .string("#DDEEFF"), "vendor": vendor])]),
            "vendor": vendor,
            "__aexusArchiveImport": .object([
                "version": .number(1), "scope": .string("topic"), "groups": .object([:])
            ]),
            "boundaries": .array([.object([
                "id": .string("inner-boundary"), "range": .string("(0,0)"),
                "style": .object(["id": .string("rich-style")])
            ])]),
            "summaries": .array([.object([
                "id": .string("inner-summary"), "range": .string("(0,0)"),
                "topicId": .string("inner-summary-topic")
            ])]),
            "children": .object([
                "attached": .array([.object([
                    "id": .string("rich-leaf"), "title": .string("Detail"),
                    "href": .string("xmind:#rich-summary"),
                    "style": .object(["id": .string("rich-style")])
                ])]),
                "callout": .array([.object([
                    "id": .string("rich-callout"), "title": .string("Callout"),
                    "href": .string("xmind:#a")
                ])]),
                "summary": .array([.object([
                    "id": .string("inner-summary-topic"), "title": .string("Inner summary"),
                    "href": .string("https://example.com/unchanged")
                ])]),
                "vendor-kind": .array([.object(["id": .string("opaque-id-must-not-change")])])
            ])
        ]
        try transformRich?(&rich)
        var summaries: [JSONValue] = [.object([
            "id": .string("native-summary"), "range": .string(shared ? "(0,0)" : "(0,1)"),
            "topicId": .string("rich-summary"), "style": summaryStyle, "vendor": vendor
        ])]
        if shared {
            summaries.append(.object([
                "id": .string("native-summary-b"), "range": .string("(1,1)"),
                "topicId": .string("rich-summary"), "vendor": vendor
            ]))
        }
        let origin: Object = [
            "id": .string("p"), "title": .string("Origin"),
            "children": .object([
                "attached": .array([
                    .object(["id": .string("a"), "title": .string("A")]),
                    .object(["id": .string("b"), "title": .string("B")])
                ]),
                "summary": .array([.object(rich)])
            ]),
            "boundaries": .array([.object([
                "id": .string("native-boundary"), "title": .string("Native boundary"),
                "range": .string("(0,1)"), "style": boundaryStyle, "vendor": vendor
            ])]),
            "summaries": .array(summaries)
        ]
        let sheet: Object = [
            "id": .string("annotation-sheet"),
            "rootTopic": .object([
                "id": .string("root"), "title": .string("Root"),
                "children": .object(["attached": .array([
                    .object(origin),
                    .object([
                        "id": .string("q"), "title": .string("Destination"),
                        "children": .object(["attached": .array([
                            .object(["id": .string("gap"), "title": .string("Gap")])
                        ])])
                    ])
                ])])
            ])
        ]
        let book = try MindMapArchive.load(fixture(sheet, in: folder, resources: [
            "resources/summary.bin": Data([11, 22, 33, 0, 255])
        ]))
        return (book, rich, boundaryStyle, summaryStyle)
    }

    private func assertRichClone(_ clone: Object, of original: Object,
                                 externalTarget: String = "a") throws {
        let originalTopics = nativeTopics(in: original)
        let copiedTopics = nativeTopics(in: clone)
        let originalIDs = try Set(originalTopics.map { try string($0["id"]) })
        let copiedIDs = try Set(copiedTopics.map { try string($0["id"]) })
        XCTAssertEqual(copiedIDs.count, copiedTopics.count)
        XCTAssertTrue(originalIDs.isDisjoint(with: copiedIDs), "Cloned native definitions must have new IDs")
        let cloneID = try string(clone["id"])
        let groups = try object(clone["children"])
        let leaf = try XCTUnwrap(objects(groups["attached"]).first)
        let leafID = try string(leaf["id"])
        XCTAssertEqual(clone["href"], .string("xmind:#" + leafID))
        XCTAssertEqual(leaf["href"], .string("xmind:#" + cloneID))
        XCTAssertEqual(try XCTUnwrap(objects(groups["callout"]).first)["href"], .string("xmind:#" + externalTarget))
        let innerChild = try XCTUnwrap(objects(groups["summary"]).first)
        XCTAssertEqual(innerChild["href"], .string("https://example.com/unchanged"))
        let nestedSummary = try XCTUnwrap(objects(clone["summaries"]).first)
        XCTAssertEqual(nestedSummary["topicId"], innerChild["id"])
        XCTAssertNotEqual(nestedSummary["id"], try XCTUnwrap(objects(original["summaries"]).first)["id"])
        XCTAssertNotEqual(try XCTUnwrap(objects(clone["boundaries"]).first)["id"],
                          try XCTUnwrap(objects(original["boundaries"]).first)["id"])
        let style = try object(clone["style"])
        XCTAssertNotEqual(style["id"], try object(original["style"])["id"])
        XCTAssertEqual(style["id"], try object(leaf["style"])["id"])
        XCTAssertEqual(style["id"], try object(try XCTUnwrap(objects(clone["boundaries"]).first)["style"])["id"])
        XCTAssertEqual(style["properties"], try object(original["style"])["properties"])
        for key in ["notes", "image", "vendor", "__aexusArchiveImport"] {
            XCTAssertEqual(clone[key], original[key], key)
        }
        XCTAssertEqual(groups["vendor-kind"], try object(original["children"])["vendor-kind"])
    }

    func testImportedAnnotationsSurviveParentDeletionAndDiscontinuousSaveCycles() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try annotationFixture(in: folder)
        var book = source.book
        let origin = try topicID("Origin", in: book.sheets[0])
        let destination = try topicID("Destination", in: book.sheets[0])
        let first = try topicID("A", in: book.sheets[0])
        let second = try topicID("B", in: book.sheets[0])
        let gap = try topicID("Gap", in: book.sheets[0])
        XCTAssertTrue(book.sheets[0].move(first, to: destination, index: 0))
        XCTAssertTrue(book.sheets[0].move(second, to: destination, index: 1))
        // The old owner's extras disappear before the first save.
        XCTAssertEqual(book.sheets[0].removeTopics([origin]), Set([origin]))
        let url = folder.appendingPathComponent("relocated.xmind")
        try MindMapArchive.save(book, to: url)
        var native = try nativeSheet(at: url)
        var owner = try nativeTopic("q", in: native)
        XCTAssertEqual(try XCTUnwrap(objects(owner["boundaries"]).first)["id"], .string("native-boundary"))
        XCTAssertEqual(try XCTUnwrap(objects(owner["boundaries"]).first)["style"], source.boundaryStyle)
        XCTAssertEqual(try XCTUnwrap(objects(owner["summaries"]).first)["id"], .string("native-summary"))
        XCTAssertEqual(try XCTUnwrap(objects(owner["summaries"]).first)["style"], source.summaryStyle)
        XCTAssertEqual(try nativeTopic("rich-summary", in: native), source.rich)
        XCTAssertEqual(nativeTopics(in: try object(native["rootTopic"])).filter { $0["id"] == .string("rich-summary") }.count, 1)
        book = try MindMapArchive.load(url)

        XCTAssertTrue(book.sheets[0].move(gap, to: destination, index: 1))
        for _ in 0..<2 {
            try MindMapArchive.save(book, to: url)
            native = try nativeSheet(at: url)
            owner = try nativeTopic("q", in: native)
            XCTAssertFalse(objects(owner["boundaries"]).contains { $0["id"] == .string("native-boundary") })
            XCTAssertFalse(objects(owner["summaries"]).contains { $0["id"] == .string("native-summary") })
            book = try MindMapArchive.load(url)
            XCTAssertEqual(book.sheets[0].boundaries.count, 1)
            XCTAssertEqual(book.sheets[0].summaries.count, 1)
            XCTAssertEqual(Set(book.sheets[0].boundaries[0].topics), Set([first, second]))
        }

        // Deleting while the group is extension-only must also remove its cache.
        var deleted = book
        deleted.sheets[0].boundaries.removeAll()
        deleted.sheets[0].summaries.removeAll()
        let deletedURL = folder.appendingPathComponent("deleted-while-deferred.xmind")
        try MindMapArchive.save(deleted, to: deletedURL)
        deleted = try MindMapArchive.load(deletedURL)
        XCTAssertTrue(deleted.sheets[0].move(second, to: destination, index: 1))
        for _ in 0..<2 {
            try MindMapArchive.save(deleted, to: deletedURL)
            deleted = try MindMapArchive.load(deletedURL)
            XCTAssertTrue(deleted.sheets[0].boundaries.isEmpty)
            XCTAssertTrue(deleted.sheets[0].summaries.isEmpty)
        }

        XCTAssertTrue(book.sheets[0].move(second, to: destination, index: 1))
        try MindMapArchive.save(book, to: url)
        native = try nativeSheet(at: url)
        owner = try nativeTopic("q", in: native)
        XCTAssertEqual(try XCTUnwrap(objects(owner["boundaries"]).first)["style"], source.boundaryStyle)
        XCTAssertEqual(try XCTUnwrap(objects(owner["summaries"]).first)["style"], source.summaryStyle)
        XCTAssertEqual(try nativeTopic("rich-summary", in: native), source.rich)
        book = try MindMapArchive.load(url)
        XCTAssertEqual(book.resources["resources/summary.bin"], Data([11, 22, 33, 0, 255]))

        book.sheets[0].boundaries.removeAll()
        book.sheets[0].summaries.removeAll()
        for _ in 0..<2 {
            try MindMapArchive.save(book, to: url)
            book = try MindMapArchive.load(url)
            XCTAssertTrue(book.sheets[0].boundaries.isEmpty)
            XCTAssertTrue(book.sheets[0].summaries.isEmpty)
            let all = nativeTopics(in: try object(nativeSheet(at: url)["rootTopic"]))
            XCTAssertFalse(all.contains { objects($0["boundaries"]).contains { $0["id"] == .string("native-boundary") } })
            XCTAssertFalse(all.contains { objects($0["summaries"]).contains { $0["id"] == .string("native-summary") } })
        }
    }

    func testEditingSharedRichSummaryReidentifiesOnlyTheCopiedNativeSubgraph() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try annotationFixture(in: folder, shared: true)
        var book = source.book
        XCTAssertEqual(book.sheets[0].summaries.count, 2)
        book.sheets[0].summaries[0].title = "Edited summary"
        let url = folder.appendingPathComponent("split-summary.xmind")
        var stableIDs: Set<String>?
        for _ in 0..<2 {
            try MindMapArchive.save(book, to: url)
            let native = try nativeSheet(at: url)
            let owner = try nativeTopic("p", in: native)
            let children = objects(try object(owner["children"])["summary"])
            XCTAssertEqual(children.count, 2)
            let original = try XCTUnwrap(children.first { $0["id"] == .string("rich-summary") })
            let clone = try XCTUnwrap(children.first { $0["title"] == .string("Edited summary") })
            XCTAssertEqual(original, source.rich)
            try assertRichClone(clone, of: source.rich)
            let ids = try Set(nativeTopics(in: object(native["rootTopic"])).map { try string($0["id"]) })
            if let stableIDs { XCTAssertEqual(ids, stableIDs) } else { stableIDs = ids }
            book = try MindMapArchive.load(url)
            XCTAssertEqual(book.resources["resources/summary.bin"], Data([11, 22, 33, 0, 255]))
        }
    }

    func testMovingOneSharedSummaryKeepsOriginalAndClonesTheOtherOwner() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try annotationFixture(in: folder, shared: true)
        var book = source.book
        let first = try topicID("A", in: book.sheets[0])
        let destination = try topicID("Destination", in: book.sheets[0])
        XCTAssertTrue(book.sheets[0].move(first, to: destination, index: 0))
        let url = folder.appendingPathComponent("shared-owners.xmind")
        try MindMapArchive.save(book, to: url)
        let native = try nativeSheet(at: url)
        let origin = try nativeTopic("p", in: native)
        let target = try nativeTopic("q", in: native)
        let original = try XCTUnwrap(objects(try object(origin["children"])["summary"]).first)
        let clone = try XCTUnwrap(objects(try object(target["children"])["summary"]).first)
        XCTAssertEqual(original, source.rich)
        try assertRichClone(clone, of: source.rich)
        let definitions = nativeTopics(in: try object(native["rootTopic"]))
        let ids = try definitions.map { try string($0["id"]) }
        XCTAssertEqual(Set(ids).count, ids.count, "Moving one shared summary cannot duplicate native IDs")
        book = try MindMapArchive.load(url)
        XCTAssertEqual(book.sheets[0].summaries.count, 2)
        XCTAssertEqual(book.sheets[0].summaries.map(\.title), ["Rich summary", "Rich summary"])
    }

    func testDeferredAnnotationPayloadsFollowRepeatedUnsavedSheetCopies() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try annotationFixture(in: folder)
        var book = source.book
        let origin = try topicID("Origin", in: book.sheets[0])
        let gap = try topicID("Gap", in: book.sheets[0])
        XCTAssertTrue(book.sheets[0].move(gap, to: origin, index: 1))
        let url = folder.appendingPathComponent("deferred-copies.xmind")
        try MindMapArchive.save(book, to: url)
        book = try MindMapArchive.load(url)
        let firstCopy = book.sheets[0].duplicated()
        let secondCopy = firstCopy.duplicated() // No intervening save of the first copy.
        book.sheets.append(contentsOf: [firstCopy, secondCopy])
        for index in 1...2 {
            let parent = try topicID("Origin", in: book.sheets[index])
            let child = try topicID("B", in: book.sheets[index])
            XCTAssertTrue(book.sheets[index].move(child, to: parent, index: 1))
        }
        var previousIDs: [Set<String>]?
        for _ in 0..<2 {
            try MindMapArchive.save(book, to: url)
            let data = try archiveTool("/usr/bin/unzip", arguments: ["-p", url.path, "content.json"])
            let sheets = try JSONDecoder().decode([Object].self, from: data)
            XCTAssertEqual(sheets.count, 3)
            var definitionIDs: [Set<String>] = []
            for index in sheets.indices {
                let topics = nativeTopics(in: try object(sheets[index]["rootTopic"]))
                let ids = try topics.map { try string($0["id"]) }
                XCTAssertEqual(ids.count, Set(ids).count)
                definitionIDs.append(Set(ids))
            }
            XCTAssertTrue(definitionIDs[0].isDisjoint(with: definitionIDs[1]))
            XCTAssertTrue(definitionIDs[0].isDisjoint(with: definitionIDs[2]))
            XCTAssertTrue(definitionIDs[1].isDisjoint(with: definitionIDs[2]))
            if let previousIDs { XCTAssertEqual(definitionIDs, previousIDs) }
            else { previousIDs = definitionIDs }
            for index in 1...2 {
                let parentID = try topicID("Origin", in: book.sheets[index]).uuidString
                let owner = try nativeTopic(parentID, in: sheets[index])
                let boundary = try XCTUnwrap(objects(owner["boundaries"]).first)
                let summary = try XCTUnwrap(objects(owner["summaries"]).first)
                XCTAssertEqual(boundary["id"], .string(book.sheets[index].boundaries[0].id.uuidString))
                XCTAssertEqual(summary["id"], .string(book.sheets[index].summaries[0].id.uuidString))
                XCTAssertEqual(try object(boundary["style"])["properties"],
                               try object(source.boundaryStyle)["properties"])
                XCTAssertEqual(try object(summary["style"])["properties"],
                               try object(source.summaryStyle)["properties"])
                let child = try nativeTopic(string(summary["topicId"]), in: sheets[index])
                let externalTarget = try topicID("A", in: book.sheets[index]).uuidString
                try assertRichClone(child, of: source.rich, externalTarget: externalTarget)
            }
            book = try MindMapArchive.load(url)
            XCTAssertEqual(book.sheets[0].boundaries.count, 1)
            XCTAssertEqual(book.sheets[0].summaries.count, 1)
            XCTAssertEqual(book.resources["resources/summary.bin"], Data([11, 22, 33, 0, 255]))
        }
    }

    func testExternalNativeAnnotationEditsWinBeforeDeferralAndDeletion() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try annotationFixture(in: folder)
        var book = source.book
        let url = folder.appendingPathComponent("external-annotations.xmind")
        try MindMapArchive.save(book, to: url)
        var boundaryStyle = try object(source.boundaryStyle)
        var boundaryProperties = try object(boundaryStyle["properties"])
        boundaryProperties["line-pattern"] = .string("dot")
        boundaryProperties["external-revision"] = .string("new boundary payload")
        boundaryStyle["properties"] = .object(boundaryProperties)
        var summaryStyle = try object(source.summaryStyle)
        summaryStyle["external-revision"] = .number(2)
        var rich = source.rich
        rich["notes"] = .object(["plain": .object(["content": .string("Externally revised notes")])])
        let vendorCollision: JSONValue = .array([.string("opaque vendor value"), .number(17)])
        try editNativeSheet(at: url, in: folder) { sheet in
            var root = try object(sheet["rootTopic"])
            var groups = try object(root["children"])
            var attached = try array(groups["attached"])
            var owner = try object(attached.first)
            var boundary = try XCTUnwrap(objects(owner["boundaries"]).first)
            boundary["style"] = .object(boundaryStyle)
            owner["boundaries"] = .array([.object(boundary)])
            var summary = try XCTUnwrap(objects(owner["summaries"]).first)
            summary["style"] = .object(summaryStyle)
            owner["summaries"] = .array([.object(summary)])
            var children = try object(owner["children"])
            children["summary"] = .array([.object(rich)])
            owner["children"] = .object(children)
            attached[0] = .object(owner)
            groups["attached"] = .array(attached)
            root["children"] = .object(groups)
            sheet["rootTopic"] = .object(root)
            var app = try object(sheet["aexus"])
            app["nativeAnnotationPayloads"] = vendorCollision
            sheet["aexus"] = .object(app)
        }
        book = try MindMapArchive.load(url)
        XCTAssertEqual(book.sheets[0].boundaries.first?.lineStyle, "dotted")
        let origin = try topicID("Origin", in: book.sheets[0])
        let gap = try topicID("Gap", in: book.sheets[0])
        let second = try topicID("B", in: book.sheets[0])
        XCTAssertTrue(book.sheets[0].move(gap, to: origin, index: 1))
        for _ in 0..<2 {
            try MindMapArchive.save(book, to: url)
            book = try MindMapArchive.load(url)
        }
        XCTAssertTrue(book.sheets[0].move(second, to: origin, index: 1))
        try MindMapArchive.save(book, to: url)
        let native = try nativeSheet(at: url)
        let owner = try nativeTopic("p", in: native)
        XCTAssertEqual(try XCTUnwrap(objects(owner["boundaries"]).first)["style"], .object(boundaryStyle))
        XCTAssertEqual(try XCTUnwrap(objects(owner["summaries"]).first)["style"], .object(summaryStyle))
        XCTAssertEqual(try nativeTopic("rich-summary", in: native), rich)
        let payload = try object(native["aexus"])["nativeAnnotationPayloads"]
        if payload != vendorCollision {
            // A carrier may keep its envelope to prevent a same-format vendor
            // original from being mistaken for live bookkeeping on later loads.
            XCTAssertEqual(try object(payload)["original"], vendorCollision)
        }

        // Keep stale extension/baseline data while an external native editor
        // deletes both emitted groups. Import bookkeeping must honor deletion.
        try editNativeSheet(at: url, in: folder) { sheet in
            var root = try object(sheet["rootTopic"])
            var groups = try object(root["children"])
            var attached = try array(groups["attached"])
            var owner = try object(attached.first)
            owner["boundaries"] = .array([])
            owner["summaries"] = .array([])
            attached[0] = .object(owner)
            groups["attached"] = .array(attached)
            root["children"] = .object(groups)
            sheet["rootTopic"] = .object(root)
        }
        book = try MindMapArchive.load(url)
        for _ in 0..<2 {
            XCTAssertTrue(book.sheets[0].boundaries.isEmpty)
            XCTAssertTrue(book.sheets[0].summaries.isEmpty)
            try MindMapArchive.save(book, to: url)
            book = try MindMapArchive.load(url)
        }
        XCTAssertTrue(book.sheets[0].boundaries.isEmpty)
        XCTAssertTrue(book.sheets[0].summaries.isEmpty)
        XCTAssertEqual(book.resources["resources/summary.bin"], Data([11, 22, 33, 0, 255]))
    }

    func testDeferredSharedSummaryRefreshesExternalRichChildBeforeLastNativeOwnerIsDeleted() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try annotationFixture(in: folder, shared: true)
        var book = source.book
        let first = try topicID("A", in: book.sheets[0])
        let gap = try topicID("Gap", in: book.sheets[0])
        let deferredID = try XCTUnwrap(book.sheets[0].summaries.first?.id)
        let nativeID = try XCTUnwrap(book.sheets[0].summaries.last?.id)
        book.sheets[0].summaries[0].topics = [first, gap] // Different parents: extension-only.
        let url = folder.appendingPathComponent("shared-native-refresh.xmind")
        try MindMapArchive.save(book, to: url)
        var revised = source.rich
        revised["notes"] = .object(["plain": .object(["content": .string("New shared native notes")])])
        revised["external-revision"] = .number(3)
        try editNativeSheet(at: url, in: folder) { sheet in
            var root = try object(sheet["rootTopic"])
            var groups = try object(root["children"])
            var attached = try array(groups["attached"])
            var owner = try object(attached.first)
            var children = try object(owner["children"])
            children["summary"] = .array([.object(revised)])
            owner["children"] = .object(children)
            attached[0] = .object(owner)
            groups["attached"] = .array(attached)
            root["children"] = .object(groups)
            sheet["rootTopic"] = .object(root)
        }
        book = try MindMapArchive.load(url)
        // The deferred group's payload must refresh before its only remaining
        // native peer is deleted, and then survive another disk round-trip.
        try MindMapArchive.save(book, to: url)
        book = try MindMapArchive.load(url)
        book.sheets[0].summaries.removeAll { $0.id == nativeID }
        try MindMapArchive.save(book, to: url)
        book = try MindMapArchive.load(url)
        XCTAssertEqual(book.sheets[0].summaries.count, 1)
        let index = try XCTUnwrap(book.sheets[0].summaries.firstIndex { $0.id == deferredID })
        book.sheets[0].summaries[index].topics = [first]
        try MindMapArchive.save(book, to: url)
        XCTAssertEqual(try nativeTopic("rich-summary", in: nativeSheet(at: url)), revised)
        book = try MindMapArchive.load(url)
        XCTAssertEqual(book.sheets[0].summaries.map(\.id), [deferredID])
        XCTAssertEqual(book.resources["resources/summary.bin"], Data([11, 22, 33, 0, 255]))
    }

    private func deferredSummaryOrigin(_ id: UUID, in native: Object) throws -> Object {
        let app = try object(native["aexus"])
        let carrier = try object(app["nativeAnnotationPayloads"])
        let records = try object(carrier["records"])
        let summaries = try object(records["summaries"])
        return try object(summaries[id.uuidString])
    }

    func testSharedRichSummaryCloneNormalizesOnlyMappedInternalLinks() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wrongCase = " \tXmInD:#rich-leaf%2FCase%25Token\n "
        let unmapped = " \nXMIND:#Missing%2FCase%25Token\t "
        let external = " \nhttps://example.com/Keep%2FPath?Case=Mixed%25Token#Anchor\t "
        let source = try annotationFixture(in: folder, shared: true) { [self] rich in
            rich["href"] = .string(" \nXMIND:#Rich-Leaf%2FCase%25Token\t ")
            var groups = try object(rich["children"])
            var leaf = try XCTUnwrap(objects(groups["attached"]).first)
            leaf["id"] = .string("Rich-Leaf/Case%Token")
            leaf["href"] = .string(" \tXmInD:#rich-summary\r\n ")
            leaf["children"] = .object(["attached": .array([.object([
                "id": .string("Deep-Return/Case%Token"), "title": .string("Deep return"),
                "href": .string(" \nXmInD:#rich-summary\t ")
            ])])])
            groups["attached"] = .array([
                .object(leaf),
                .object(["id": .string("case-mismatch"), "title": .string("Wrong case"),
                         "href": .string(wrongCase)]),
                .object(["id": .string("unmapped-link"), "title": .string("Unmapped"),
                         "href": .string(unmapped)]),
                .object(["id": .string("external-link"), "title": .string("External"),
                         "href": .string(external)])
            ])
            rich["children"] = .object(groups)
        }
        var book = source.book
        XCTAssertEqual(book.sheets[0].summaries.count, 2)
        book.sheets[0].summaries[0].title = "Scheme-normalized clone"
        let url = folder.appendingPathComponent("normalized-clone-links.xmind")
        var stableIDs: Set<String>?
        var stableClone: Object?
        for _ in 0..<2 {
            try MindMapArchive.save(book, to: url)
            let native = try nativeSheet(at: url)
            let owner = try nativeTopic("p", in: native)
            let children = objects(try object(owner["children"])["summary"])
            XCTAssertEqual(children.count, 2)
            let original = try XCTUnwrap(children.first { $0["id"] == .string("rich-summary") })
            let clone = try XCTUnwrap(children.first { $0["title"] == .string("Scheme-normalized clone") })
            XCTAssertEqual(original, source.rich, "The shared original must retain every raw href and payload")
            try assertRichClone(clone, of: source.rich)
            let copiedTopics = nativeTopics(in: clone)
            let cloneID = try string(clone["id"])
            XCTAssertEqual(try XCTUnwrap(copiedTopics.first { $0["title"] == .string("Deep return") })["href"],
                           .string("xmind:#" + cloneID))
            for (title, href) in [("Wrong case", wrongCase), ("Unmapped", unmapped), ("External", external)] {
                XCTAssertEqual(try XCTUnwrap(copiedTopics.first { $0["title"] == .string(title) })["href"],
                               .string(href), title)
            }
            let ids = try nativeTopics(in: object(native["rootTopic"])).map { try string($0["id"]) }
            XCTAssertEqual(ids.count, Set(ids).count)
            if let stableIDs { XCTAssertEqual(Set(ids), stableIDs) } else { stableIDs = Set(ids) }
            if let stableClone { XCTAssertEqual(clone, stableClone) } else { stableClone = clone }
            book = try MindMapArchive.load(url)
            XCTAssertEqual(book.resources["resources/summary.bin"], Data([11, 22, 33, 0, 255]))
        }
    }

    func testDeferredSharedSummaryFollowsMovedNativePeerBeforeDeletionAndRestoration() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try annotationFixture(in: folder, shared: true)
        var book = source.book
        let first = try topicID("A", in: book.sheets[0])
        let gap = try topicID("Gap", in: book.sheets[0])
        let destination = try topicID("Destination", in: book.sheets[0])
        let deferredID = try XCTUnwrap(book.sheets[0].summaries.first?.id)
        let nativeID = try XCTUnwrap(book.sheets[0].summaries.last?.id)
        book.sheets[0].summaries[0].topics = [first, gap]
        let url = folder.appendingPathComponent("moved-native-peer.xmind")
        try MindMapArchive.save(book, to: url)
        let originalOrigin = try deferredSummaryOrigin(deferredID, in: nativeSheet(at: url))
        let originalRecord = try object(originalOrigin["record"])
        var revised = source.rich
        revised["notes"] = .object(["plain": .object(["content": .string("Moved peer revision 3 notes")])])
        var vendor = try object(revised["vendor"])
        vendor["external-revision"] = .number(3)
        revised["vendor"] = .object(vendor)
        revised["external-revision"] = .object(["owner": .string("q"), "revision": .number(3)])
        var revisedGroups = try object(revised["children"])
        var revisedLeaf = try XCTUnwrap(objects(revisedGroups["attached"]).first)
        revisedLeaf["notes"] = .object(["plain": .object(["content": .string("Nested revision 3 notes")])])
        revisedGroups["attached"] = .array([.object(revisedLeaf)])
        revised["children"] = .object(revisedGroups)
        try editNativeSheet(at: url, in: folder) { sheet in
            var root = try object(sheet["rootTopic"])
            var groups = try object(root["children"])
            var attached = try array(groups["attached"])
            var origin = try object(attached[0])
            var target = try object(attached[1])
            var records = objects(origin["summaries"])
            let peerIndex = try XCTUnwrap(records.firstIndex { $0["id"] == .string("native-summary-b") })
            var peer = records.remove(at: peerIndex)
            peer["range"] = .string("(0,0)") // q contains only Gap.
            origin["summaries"] = .array(records.map { .object($0) })
            var originChildren = try object(origin["children"])
            originChildren["summary"] = .array([])
            origin["children"] = .object(originChildren)
            target["summaries"] = .array([.object(peer)])
            var targetChildren = try object(target["children"])
            targetChildren["summary"] = .array([.object(revised)])
            target["children"] = .object(targetChildren)
            attached[0] = .object(origin)
            attached[1] = .object(target)
            groups["attached"] = .array(attached)
            root["children"] = .object(groups)
            sheet["rootTopic"] = .object(root)
        }
        book = try MindMapArchive.load(url)
        XCTAssertEqual(Set(book.sheets[0].summaries.map(\.id)), Set([deferredID, nativeID]))
        XCTAssertEqual(try XCTUnwrap(book.sheets[0].summaries.first { $0.id == nativeID }).topics, [gap])
        try MindMapArchive.save(book, to: url)
        let refreshed = try deferredSummaryOrigin(deferredID, in: nativeSheet(at: url))
        XCTAssertEqual(refreshed["owner"], .string(destination.uuidString))
        XCTAssertEqual(refreshed["child"], .object(revised))
        XCTAssertEqual(refreshed["record"], .object(originalRecord))
        book = try MindMapArchive.load(url)
        book.sheets[0].summaries.removeAll { $0.id == nativeID }
        try MindMapArchive.save(book, to: url)
        let deleted = try nativeSheet(at: url)
        let remainingTopics = nativeTopics(in: try object(deleted["rootTopic"]))
        XCTAssertFalse(remainingTopics.contains { $0["id"] == .string("rich-summary") })
        XCTAssertFalse(remainingTopics.contains {
            objects($0["summaries"]).contains { $0["id"] == .string("native-summary-b") }
        })
        let retained = try deferredSummaryOrigin(deferredID, in: deleted)
        XCTAssertEqual(retained["owner"], .string(destination.uuidString))
        XCTAssertEqual(retained["child"], .object(revised))
        XCTAssertEqual(retained["record"], .object(originalRecord))
        book = try MindMapArchive.load(url)
        XCTAssertEqual(book.sheets[0].summaries.map(\.id), [deferredID])
        let index = try XCTUnwrap(book.sheets[0].summaries.firstIndex { $0.id == deferredID })
        book.sheets[0].summaries[index].topics = [first]
        for _ in 0..<2 {
            try MindMapArchive.save(book, to: url)
            let native = try nativeSheet(at: url)
            XCTAssertEqual(try nativeTopic("rich-summary", in: native), revised)
            let restored = try XCTUnwrap(objects(try nativeTopic("p", in: native)["summaries"]).first)
            XCTAssertEqual(restored["id"], .string("native-summary"))
            XCTAssertEqual(restored["style"], source.summaryStyle)
            XCTAssertEqual(restored["vendor"], originalRecord["vendor"])
            XCTAssertFalse(nativeTopics(in: try object(native["rootTopic"])).contains {
                objects($0["summaries"]).contains { $0["id"] == .string("native-summary-b") }
            })
            book = try MindMapArchive.load(url)
            XCTAssertEqual(book.sheets[0].summaries.map(\.id), [deferredID])
            XCTAssertEqual(book.resources["resources/summary.bin"], Data([11, 22, 33, 0, 255]))
        }
    }

    private enum DeferredPeerFixture: String {
        case exactOwner = "exact-owner"
        case differentOwners = "different-owners"
        case sameOwner = "same-owner"
    }

    private func assertDeferredSummaryCandidateSelection(_ placement: DeferredPeerFixture) throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try annotationFixture(in: folder, shared: true)
        var book = source.book
        let first = try topicID("A", in: book.sheets[0])
        let gap = try topicID("Gap", in: book.sheets[0])
        let ownerID = try topicID("Origin", in: book.sheets[0])
        let deferredID = try XCTUnwrap(book.sheets[0].summaries.first?.id)
        let nativeID = try XCTUnwrap(book.sheets[0].summaries.last?.id)
        book.sheets[0].summaries[0].topics = [first, gap]
        let url = folder.appendingPathComponent("candidate-\(placement.rawValue).xmind")
        try MindMapArchive.save(book, to: url)
        let originalOrigin = try deferredSummaryOrigin(deferredID, in: nativeSheet(at: url))
        let originalRecord = try object(originalOrigin["record"])
        var candidate = source.rich
        candidate["notes"] = .object(["plain": .object(["content": .string("Preferred native candidate")])])
        var candidateVendor = try object(candidate["vendor"])
        candidateVendor["candidate"] = .string("preferred")
        candidate["vendor"] = .object(candidateVendor)
        var rival = source.rich
        rival["notes"] = .object(["plain": .object(["content": .string("Conflicting native candidate")])])
        var rivalVendor = try object(rival["vendor"])
        rivalVendor["candidate"] = .string("rival")
        rival["vendor"] = .object(rivalVendor)
        let expectedChild = placement == .exactOwner ? candidate : source.rich
        try editNativeSheet(at: url, in: folder) { sheet in
            var root = try object(sheet["rootTopic"])
            var groups = try object(root["children"])
            var attached = try array(groups["attached"])
            var origin = try object(attached[0])
            var target = try object(attached[1])
            let peer = try XCTUnwrap(objects(origin["summaries"]).first {
                $0["id"] == .string("native-summary-b")
            })
            var originChildren = try object(origin["children"])
            var targetChildren = try object(target["children"])
            if placement == .exactOwner {
                // One exact-owner definition must beat a same-ID opaque child elsewhere.
                originChildren["summary"] = .array([.object(candidate)])
                targetChildren["summary"] = .array([.object(rival)])
            } else {
                origin["summaries"] = .array([])
                originChildren["summary"] = .array([])
                var movedPeer = peer
                movedPeer["range"] = .string("(0,0)")
                target["summaries"] = .array([.object(movedPeer)])
                if placement == .sameOwner {
                    // Only the first duplicate has the modeled peer's child slot.
                    targetChildren["summary"] = .array([.object(candidate), .object(rival)])
                } else {
                    targetChildren["summary"] = .array([.object(candidate)])
                    attached.append(.object([
                        "id": .string("r"), "title": .string("Alternate owner"),
                        "children": .object(["summary": .array([.object(rival)])])
                    ]))
                }
            }
            origin["children"] = .object(originChildren)
            target["children"] = .object(targetChildren)
            attached[0] = .object(origin)
            attached[1] = .object(target)
            groups["attached"] = .array(attached)
            root["children"] = .object(groups)
            sheet["rootTopic"] = .object(root)
        }
        book = try MindMapArchive.load(url)
        XCTAssertEqual(Set(book.sheets[0].summaries.map(\.id)), Set([deferredID, nativeID]))
        for cycle in 0..<2 {
            try MindMapArchive.save(book, to: url)
            let native = try nativeSheet(at: url)
            let carrier = try deferredSummaryOrigin(deferredID, in: native)
            XCTAssertEqual(carrier["owner"], .string(ownerID.uuidString), placement.rawValue)
            XCTAssertEqual(carrier["record"], .object(originalRecord), placement.rawValue)
            XCTAssertEqual(carrier["child"], .object(expectedChild), placement.rawValue)
            if placement == .sameOwner {
                let target = try nativeTopic("q", in: native)
                let peer = try XCTUnwrap(objects(target["summaries"]).first {
                    $0["id"] == .string("native-summary-b")
                })
                XCTAssertNotEqual(peer["topicId"], .string("rich-summary"),
                                  "Saving splits the modeled duplicate away from the opaque original")
                let children = objects(try object(target["children"])["summary"])
                let orphans = children.filter { $0["id"] == .string("rich-summary") }
                XCTAssertEqual(orphans.count, 1)
                XCTAssertEqual(orphans.first, rival)
                XCTAssertEqual(children.count, 2)
            }
            // Keep peers and raw duplicate/orphan definitions through this reload.
            // The next save must not absorb a newly unique but unreferenced orphan.
            book = try MindMapArchive.load(url)
            XCTAssertEqual(Set(book.sheets[0].summaries.map(\.id)), Set([deferredID, nativeID]),
                           "\(placement.rawValue), cycle \(cycle)")
            XCTAssertEqual(book.resources["resources/summary.bin"], Data([11, 22, 33, 0, 255]))
        }
        book.sheets[0].summaries.removeAll { $0.id == nativeID }
        try MindMapArchive.save(book, to: url)
        let afterDeletion = try deferredSummaryOrigin(deferredID, in: nativeSheet(at: url))
        XCTAssertEqual(afterDeletion["owner"], .string(ownerID.uuidString))
        XCTAssertEqual(afterDeletion["record"], .object(originalRecord))
        XCTAssertEqual(afterDeletion["child"], .object(expectedChild))
        // Only now remove all remaining native peers and opaque same-ID children,
        // so restoration must use the persisted deferred payload rather than a live child.
        try editNativeSheet(at: url, in: folder) { sheet in
            var root = try object(sheet["rootTopic"])
            var groups = try object(root["children"])
            var attached = try array(groups["attached"])
            for index in attached.indices {
                var owner = try object(attached[index])
                owner["summaries"] = .array([])
                var children = try object(owner["children"])
                children["summary"] = .array([])
                owner["children"] = .object(children)
                attached[index] = .object(owner)
            }
            groups["attached"] = .array(attached)
            root["children"] = .object(groups)
            sheet["rootTopic"] = .object(root)
        }
        book = try MindMapArchive.load(url)
        XCTAssertEqual(book.sheets[0].summaries.map(\.id), [deferredID])
        let index = try XCTUnwrap(book.sheets[0].summaries.firstIndex { $0.id == deferredID })
        book.sheets[0].summaries[index].topics = [first]
        for _ in 0..<2 {
            try MindMapArchive.save(book, to: url)
            let native = try nativeSheet(at: url)
            let topics = nativeTopics(in: try object(native["rootTopic"]))
            let restored = topics.filter { $0["id"] == .string("rich-summary") }
            XCTAssertEqual(restored.count, 1)
            XCTAssertEqual(restored.first, expectedChild)
            let record = try XCTUnwrap(objects(try nativeTopic("p", in: native)["summaries"]).first)
            XCTAssertEqual(record["id"], .string("native-summary"))
            XCTAssertEqual(record["style"], source.summaryStyle)
            XCTAssertEqual(record["vendor"], originalRecord["vendor"])
            XCTAssertFalse(topics.contains {
                objects($0["summaries"]).contains { $0["id"] == .string("native-summary-b") }
            })
            book = try MindMapArchive.load(url)
            XCTAssertEqual(book.sheets[0].summaries.map(\.id), [deferredID])
            XCTAssertEqual(book.resources["resources/summary.bin"], Data([11, 22, 33, 0, 255]))
        }
    }

    func testDeferredSharedSummaryPrefersExactOwnerOverDuplicateElsewhere() throws {
        try assertDeferredSummaryCandidateSelection(.exactOwner)
    }

    func testDeferredSharedSummaryRejectsDuplicateChildIDsAcrossOwners() throws {
        try assertDeferredSummaryCandidateSelection(.differentOwners)
    }

    func testDeferredSharedSummaryRejectsSameOwnerDuplicatesAndLaterOpaqueOrphan() throws {
        try assertDeferredSummaryCandidateSelection(.sameOwner)
    }

    private struct PathSample {
        let path: CGPath
        let commands: [String]
        let points: [CGPoint]
    }

    /// Parse only the explicit absolute commands emitted by our SVG serializer.
    /// Expected shape coordinates below come from the independently drawn Canvas.
    private func parsedPath(_ data: String) throws -> PathSample {
        let expression = try NSRegularExpression(pattern: #"[MLCQZ]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?"#)
        let source = data as NSString
        let tokens = expression.matches(in: data, range: NSRange(location: 0, length: source.length))
            .map { source.substring(with: $0.range) }
        var offset = 0
        var commands: [String] = []
        var points: [CGPoint] = []
        let path = CGMutablePath()
        func point() throws -> CGPoint {
            guard offset + 1 < tokens.count, let x = Double(tokens[offset]),
                  let y = Double(tokens[offset + 1]), x.isFinite, y.isFinite else {
                throw NSError(domain: "V7CodecTests.SVG", code: 1)
            }
            offset += 2
            let value = CGPoint(x: x, y: y)
            points.append(value)
            return value
        }
        while offset < tokens.count {
            let command = tokens[offset]
            offset += 1
            commands.append(command)
            switch command {
            case "M": path.move(to: try point())
            case "L": path.addLine(to: try point())
            case "Q":
                let control = try point(), end = try point()
                path.addQuadCurve(to: end, control: control)
            case "C":
                let first = try point(), second = try point(), end = try point()
                path.addCurve(to: end, control1: first, control2: second)
            case "Z": path.closeSubpath()
            default: throw NSError(domain: "V7CodecTests.SVG", code: 2)
            }
        }
        return PathSample(path: path, commands: commands, points: points)
    }

    private func xmlElement(_ path: String, in node: XMLNode) throws -> XMLElement {
        try XCTUnwrap(try node.nodes(forXPath: path).first as? XMLElement)
    }

    func testExportedPolygonAndCloudOutlinesMatchCanvasGeometryAndFitArtboard() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        for shape in ["parallelogram", "hexagon", "cloud"] {
            var topic = Topic(title: shape == "cloud" ? String(repeating: "Tall cloud\n", count: 8) : "Shape")
            topic.style.shape = shape
            topic.style.borderWidth = 12
            if shape == "cloud" { topic.style.fontSize = 30 }
            let sheet = Sheet(root: topic)
            let frame = try XCTUnwrap(MindLayout.compute(sheet).frames[topic.id])
            let url = folder.appendingPathComponent(shape + ".svg")
            try MindMapExport.write(Workbook(sheets: [sheet]), format: "svg", to: url)
            let xml = try XMLDocument(contentsOf: url, options: [])
            let outline = try xmlElement("//*[@data-structure='topic-shape-\(shape)']", in: xml)
            let sample = try parsedPath(XCTUnwrap(outline.attribute(forName: "d")?.stringValue))
            XCTAssertEqual(sample.commands.first, "M")
            XCTAssertEqual(sample.commands.last, "Z")
            if shape == "cloud" {
                let normalized: [(Double, Double)] = [
                    (0.09, 0.68),
                    (-0.02, 0.68), (-0.02, 0.21), (0.15, 0.21),
                    (0.13, -0.01), (0.31, -0.03), (0.38, 0.12),
                    (0.43, -0.02), (0.58, -0.03), (0.65, 0.12),
                    (0.72, -0.03), (0.89, 0.01), (0.87, 0.21),
                    (1.04, 0.20), (1.03, 0.62), (0.92, 0.69),
                    (0.96, 0.91), (0.78, 1.01), (0.68, 0.89),
                    (0.62, 1.03), (0.45, 1.02), (0.40, 0.89),
                    (0.31, 1.02), (0.09, 0.98), (0.09, 0.68)
                ]
                XCTAssertEqual(sample.commands.filter { $0 == "C" }.count, 8)
                XCTAssertEqual(sample.points.count, normalized.count)
                let first = try XCTUnwrap(sample.points.first)
                for (point, expected) in zip(sample.points, normalized) {
                    XCTAssertEqual(Double((point.x - first.x) / frame.width), expected.0 - 0.09, accuracy: 0.0001)
                    XCTAssertEqual(Double((point.y - first.y) / frame.height), expected.1 - 0.68, accuracy: 0.0001)
                }
            } else {
                let bounds = sample.path.boundingBoxOfPath
                XCTAssertEqual(bounds.width, frame.width, accuracy: 0.002)
                XCTAssertEqual(bounds.height, frame.height, accuracy: 0.002)
                let cut = min(bounds.height * 0.25, bounds.width * 0.20)
                let expected: [CGPoint] = shape == "parallelogram"
                    ? [CGPoint(x: bounds.minX + cut, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
                       CGPoint(x: bounds.maxX - cut, y: bounds.maxY), CGPoint(x: bounds.minX, y: bounds.maxY)]
                    : [CGPoint(x: bounds.minX + cut, y: bounds.minY), CGPoint(x: bounds.maxX - cut, y: bounds.minY),
                       CGPoint(x: bounds.maxX, y: bounds.midY), CGPoint(x: bounds.maxX - cut, y: bounds.maxY),
                       CGPoint(x: bounds.minX + cut, y: bounds.maxY), CGPoint(x: bounds.minX, y: bounds.midY)]
                XCTAssertEqual(sample.points.count, expected.count)
                for (point, target) in zip(sample.points, expected) {
                    XCTAssertEqual(point.x, target.x, accuracy: 0.002)
                    XCTAssertEqual(point.y, target.y, accuracy: 0.002)
                }
            }
            let viewBox = try XCTUnwrap(xml.rootElement()?.attribute(forName: "viewBox")?.stringValue)
                .split(separator: " ").compactMap { Double($0) }
            guard viewBox.count == 4 else {
                XCTFail("Expected four viewBox coordinates")
                continue
            }
            let paint = sample.path.boundingBoxOfPath.insetBy(dx: -6, dy: -6)
            XCTAssertGreaterThanOrEqual(paint.minX, 39.99)
            XCTAssertGreaterThanOrEqual(paint.minY, 39.99)
            XCTAssertLessThanOrEqual(paint.maxX, CGFloat(viewBox[2]) - 39.99)
            XCTAssertLessThanOrEqual(paint.maxY, CGFloat(viewBox[3]) - 39.99)
        }
    }

    func testTaskClipsUseActualOutlineAndUniqueIDsAcrossSheets() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var topic = Topic(title: "Task")
        topic.style.shape = "diamond"
        var task = TaskInfo()
        task.progress = 50
        topic.task = task
        // Deliberately reuse the topic UUID across independent sheets.
        let book = Workbook(sheets: [Sheet(title: "First", root: topic), Sheet(title: "Second", root: topic)])
        let url = folder.appendingPathComponent("clips.svg")
        try MindMapExport.write(book, format: "svg", to: url)
        let firstOutput = try Data(contentsOf: url)
        let xml = try XMLDocument(data: firstOutput, options: [])
        let definitions = try xml.nodes(forXPath: "//*[local-name()='clipPath']").compactMap { $0 as? XMLElement }
        XCTAssertEqual(definitions.count, 4)
        let identifiers = try definitions.map { try XCTUnwrap($0.attribute(forName: "id")?.stringValue) }
        XCTAssertEqual(Set(identifiers).count, identifiers.count)
        let pages = try xml.nodes(forXPath: "/*[local-name()='svg']/*[local-name()='g']")
        XCTAssertEqual(pages.count, 2)
        for (pageIndex, page) in pages.enumerated() {
            let outline = try xmlElement(".//*[@data-structure='topic-shape-diamond']", in: page)
            let outlineData = try XCTUnwrap(outline.attribute(forName: "d")?.stringValue)
            let paths = try page.nodes(forXPath: ".//*[@data-structure='task-track' or @data-structure='task-progress']")
                .compactMap { $0 as? XMLElement }
            XCTAssertEqual(paths.count, 2)
            for path in paths {
                let reference = try XCTUnwrap(path.attribute(forName: "clip-path")?.stringValue)
                XCTAssertTrue(reference.hasPrefix("url(#aexus-clip-p\(pageIndex)-i"))
                XCTAssertTrue(reference.hasSuffix(")"))
                let identifier = String(reference.dropFirst(5).dropLast())
                let matches = definitions.filter { $0.attribute(forName: "id")?.stringValue == identifier }
                XCTAssertEqual(matches.count, 1)
                let definition = try XCTUnwrap(matches.first)
                XCTAssertEqual(definition.attribute(forName: "clipPathUnits")?.stringValue, "userSpaceOnUse")
                let geometry = try xmlElement("./*[local-name()='path']", in: definition)
                XCTAssertNil(geometry.attribute(forName: "data-structure"))
                XCTAssertEqual(geometry.attribute(forName: "clip-rule")?.stringValue, "nonzero")
                XCTAssertEqual(geometry.attribute(forName: "d")?.stringValue, outlineData)
            }
        }
        try MindMapExport.write(book, format: "svg", to: url)
        XCTAssertEqual(try Data(contentsOf: url), firstOutput, "Clip IDs must be deterministic")

        for shape in ["none", "underline", "bracket"] {
            topic.style.shape = shape
            task.progress = 0
            topic.task = task
            try MindMapExport.write(Workbook(sheets: [Sheet(root: topic)]), format: "svg", to: url)
            let plain = try XMLDocument(contentsOf: url, options: [])
            let track = try xmlElement("//*[@data-structure='task-track']", in: plain)
            XCTAssertNil(track.attribute(forName: "clip-path"), shape)
            XCTAssertTrue(try plain.nodes(forXPath: "//*[@data-structure='task-progress']").isEmpty)
        }
    }

    func testPNGTaskTrackCannotLeakOutsideDiamond() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var topic = Topic(title: "Task")
        topic.style.shape = "diamond"
        topic.style.fill = "#FFFFFF"
        topic.style.border = "#FF0000"
        var task = TaskInfo()
        task.progress = 50
        topic.task = task
        var sheet = Sheet(root: topic)
        sheet.options.background = "#FFFFFF"
        let book = Workbook(sheets: [sheet])
        let svgURL = folder.appendingPathComponent("task.svg")
        try MindMapExport.write(book, format: "svg", to: svgURL)
        let xml = try XMLDocument(contentsOf: svgURL, options: [])
        let shape = try xmlElement("//*[@data-structure='topic-shape-diamond']", in: xml)
        let outline = try parsedPath(XCTUnwrap(shape.attribute(forName: "d")?.stringValue))
        let track = try xmlElement("//*[@data-structure='task-track']", in: xml)
        let trackBounds = try parsedPath(XCTUnwrap(track.attribute(forName: "d")?.stringValue))
            .path.boundingBoxOfPath
        let scale: CGFloat = 2
        let pngURL = folder.appendingPathComponent("task.png")
        try MindMapExport.write(book, format: "png", to: pngURL, scale: Double(scale))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(Data(contentsOf: pngURL) as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let x = Int(floor((trackBounds.maxX - 3) * scale))
        let completedX = Int(floor((trackBounds.midX - 2) * scale))
        let y = Int(floor(trackBounds.midY * scale))
        guard x >= 0, x < image.width, completedX >= 0, completedX < image.width,
              y >= 0, y < image.height else {
            return XCTFail("Expected task samples inside exported image")
        }
        let rows = Set([y, image.height - 1 - y])
        XCTAssertTrue(rows.contains { row in
            let offset = row * context.bytesPerRow + completedX * 4
            return bytes[offset] > 200 && bytes[offset + 1] < 80 &&
                bytes[offset + 2] < 80 && bytes[offset + 3] > 250
        }, "Clipping must retain completed progress inside the diamond")
        // Check both row orientations after decoding into an explicit RGBA layout.
        // Both samples are outside the diamond; an unclipped track colors one.
        for row in rows {
            let point = CGPoint(x: (CGFloat(x) + 0.5) / scale,
                                y: (CGFloat(row) + 0.5) / scale)
            XCTAssertFalse(outline.path.contains(point))
            let offset = row * context.bytesPerRow + x * 4
            XCTAssertGreaterThanOrEqual(bytes[offset], 250)
            XCTAssertGreaterThanOrEqual(bytes[offset + 1], 250)
            XCTAssertGreaterThanOrEqual(bytes[offset + 2], 250)
            XCTAssertEqual(bytes[offset + 3], 255)
        }
    }

    func testLongTitleExportsEveryReservedMarkerForEachAlignment() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        for alignment in ["center", "left", "right"] {
            var topic = Topic(title: String(repeating: "W", count: 64))
            topic.style.fontSize = 15
            topic.style.textAlignment = alignment
            topic.markers = (1...8).map { "priority-\($0)" }
            let book = Workbook(sheets: [Sheet(root: Topic(title: "Root", children: [topic]))])
            let url = folder.appendingPathComponent("markers-\(alignment).svg")
            try MindMapExport.write(book, format: "svg", to: url)
            let xml = try XMLDocument(contentsOf: url, options: [])
            for priority in 1...8 {
                let paths = try xml.nodes(forXPath: "//*[@data-structure='marker-priority-\(priority)']")
                XCTAssertFalse(paths.isEmpty, "\(alignment) export dropped priority \(priority)")
            }
        }
    }

    func testSVGTopicWeightsRespectHierarchyAndExplicitOverrides() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let leaf = Topic(title: "LeafWeight400")
        var boldLeaf = Topic(title: "BoldWeight700")
        boldLeaf.style.bold = true
        boldLeaf.style.italic = true
        let branch = Topic(title: "BranchWeight500", children: [leaf, boldLeaf])
        var regularBranch = Topic(title: "RegularBranch400")
        regularBranch.style.bold = false
        let root = Topic(title: "RootWeight600", children: [branch, regularBranch])
        var regularRoot = Topic(title: "RegularRoot400")
        regularRoot.style.bold = false
        let book = Workbook(sheets: [Sheet(root: root), Sheet(root: regularRoot)])
        let url = folder.appendingPathComponent("weights.svg")
        try MindMapExport.write(book, format: "svg", to: url)
        let xml = try XMLDocument(contentsOf: url, options: [])
        let expected = [
            "RootWeight600": "600", "BranchWeight500": "500", "LeafWeight400": "400",
            "BoldWeight700": "700", "RegularBranch400": "400", "RegularRoot400": "400"
        ]
        for (title, weight) in expected {
            let node = try XCTUnwrap(try xml.nodes(forXPath: "//*[local-name()='text' and text()='\(title)']")
                .first as? XMLElement, "Missing title: \(title)")
            XCTAssertEqual(node.attribute(forName: "font-weight")?.stringValue, weight, title)
            if title == "BoldWeight700" {
                XCTAssertEqual(node.attribute(forName: "font-style")?.stringValue, "italic")
            }
        }
    }
}
