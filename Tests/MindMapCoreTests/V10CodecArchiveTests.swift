import XCTest
import Foundation
import CoreGraphics
import ImageIO
import MindMapCore
import MindMapCodec

/// Native content.json is independently inspected and edited between saves.
/// Manager runs this suite; it never depends on a running application.
final class V10CodecArchiveTests: XCTestCase {
    private typealias Object = [String: JSONValue]

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v10-archive-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func object(_ value: JSONValue?, file: StaticString = #filePath,
                        line: UInt = #line) throws -> Object {
        let result: Object?
        if case .object(let fields)? = value { result = fields } else { result = nil }
        return try XCTUnwrap(result, "Expected native object", file: file, line: line)
    }

    private func array(_ value: JSONValue?, file: StaticString = #filePath,
                       line: UInt = #line) throws -> [JSONValue] {
        let result: [JSONValue]?
        if case .array(let values)? = value { result = values } else { result = nil }
        return try XCTUnwrap(result, "Expected native array", file: file, line: line)
    }

    private func archiveTool(_ executable: String, _ args: [String], in folder: URL? = nil) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.currentDirectoryURL = folder
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw MindMapArchiveError.zipFailure(String(decoding: data, as: UTF8.self))
        }
        return data
    }

    private func nativeSheet(at archive: URL) throws -> Object {
        let data = try archiveTool("/usr/bin/unzip", ["-p", archive.path, "content.json"])
        return try XCTUnwrap(try JSONDecoder().decode([Object].self, from: data).first)
    }

    private func editNativeSheet(at archive: URL, in folder: URL,
                                 _ change: (inout Object) throws -> Void) throws {
        var sheet = try nativeSheet(at: archive)
        try change(&sheet)
        let edit = folder.appendingPathComponent("native-edit-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: edit, withIntermediateDirectories: true)
        try JSONEncoder().encode([sheet]).write(to: edit.appendingPathComponent("content.json"))
        _ = try archiveTool("/usr/bin/zip", ["-q", "-X", archive.path, "content.json"], in: edit)
    }

    func testExternalNativeCalloutRenameOutranksStaleExtension() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("callout.xmind")
        var root = Topic(title: "交接")
        root.callout = "Original note"
        try MindMapArchive.save(Workbook(sheets: [Sheet(root: root)]), to: archive)

        try editNativeSheet(at: archive, in: folder) { sheet in
            var topic = try object(sheet["rootTopic"])
            var children = try object(topic["children"])
            var callouts = try array(children["callout"])
            var first = try object(callouts[0])
            first["title"] = .string("来自 Xmind 的新标注")
            first["vendor"] = .object(["revision": .number(2)])
            callouts[0] = .object(first)
            children["callout"] = .array(callouts)
            topic["children"] = .object(children)
            // Retain the stale Aexus extension exactly as another editor would.
            sheet["rootTopic"] = .object(topic)
        }

        var imported = try MindMapArchive.load(archive)
        for _ in 0..<2 {
            XCTAssertEqual(imported.sheets[0].root.callout, "来自 Xmind 的新标注")
            try MindMapArchive.save(imported, to: archive)
            let root = try object(try nativeSheet(at: archive)["rootTopic"])
            let children = try object(root["children"])
            let native = try object(try array(children["callout"]).first)
            XCTAssertEqual(native["title"], .string("来自 Xmind 的新标注"))
            XCTAssertEqual(native["vendor"], .object(["revision": .number(2)]))
            imported = try MindMapArchive.load(archive)
        }
    }

    func testExternalNativeCalloutDeletionDoesNotResurrectFromExtension() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("deleted-callout.xmind")
        var root = Topic(title: "Delete in another editor")
        root.callout = "Remove this"
        try MindMapArchive.save(Workbook(sheets: [Sheet(root: root)]), to: archive)
        try editNativeSheet(at: archive, in: folder) { sheet in
            var root = try object(sheet["rootTopic"])
            var children = try object(root["children"])
            children["callout"] = nil
            root["children"] = .object(children)
            sheet["rootTopic"] = .object(root)
        }

        var imported = try MindMapArchive.load(archive)
        for _ in 0..<2 {
            XCTAssertNil(imported.sheets[0].root.callout)
            try MindMapArchive.save(imported, to: archive)
            imported = try MindMapArchive.load(archive)
        }
    }

    func testExplicitCalloutClearKeepsOpaqueTailWithoutRevivingIt() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("retained-tail.xmind")
        let tail: JSONValue = .object([
            "id": .string("second-callout"), "title": .string("Retained opaque tail"),
            "vendor": .array([.bool(true), .number(42)])
        ])
        var root = Topic(title: "Explicit clear")
        root.callout = "Primary"
        root.extras["children"] = .object(["callout": .array([
            .object(["id": .string("primary-callout"), "title": .string("Primary")]), tail
        ])])
        try MindMapArchive.save(Workbook(sheets: [Sheet(root: root)]), to: archive)
        var imported = try MindMapArchive.load(archive)
        imported.sheets[0].root.callout = nil
        for _ in 0..<3 {
            try MindMapArchive.save(imported, to: archive)
            let rawRoot = try object(try nativeSheet(at: archive)["rootTopic"])
            XCTAssertEqual(try object(rawRoot["children"])["callout"], .array([tail]))
            imported = try MindMapArchive.load(archive)
            XCTAssertNil(imported.sheets[0].root.callout)
        }
    }

    func testAnnotationOwnerIndexKeepsAttachedFloatingAndDeferredGroups() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("owners.xmind")
        let a = Topic(title: "A"), b = Topic(title: "B")
        let c = Topic(title: "C"), d = Topic(title: "D")
        let f = Topic(title: "F"), g = Topic(title: "G")
        let first = Topic(title: "First", children: [a, b])
        let second = Topic(title: "Second", children: [c, d])
        let floating = Topic(title: "Floating", children: [f, g])
        var sheet = Sheet(root: Topic(title: "Root", children: [first, second]))
        sheet.floating = [floating]
        sheet.boundaries = [
            Boundary(topics: [a.id, b.id], title: "First boundary"),
            Boundary(topics: [g.id, f.id], title: "Floating boundary"),
            Boundary(topics: [a.id, d.id], title: "Cross-parent boundary")
        ]
        sheet.summaries = [
            Summary(topics: [c.id, d.id], title: "Second summary"),
            Summary(topics: [f.id, g.id], title: "Floating summary"),
            Summary(topics: [b.id, c.id], title: "Cross-parent summary")
        ]
        var workbook = Workbook(sheets: [sheet])
        for _ in 0..<2 {
            try MindMapArchive.save(workbook, to: archive)
            let nativeRoot = try object(try nativeSheet(at: archive)["rootTopic"])
            let children = try object(nativeRoot["children"])
            let attached = try array(children["attached"])
            let firstNative = try object(attached[0])
            let secondNative = try object(attached[1])
            let floatingNative = try object(try array(children["detached"]).first)
            XCTAssertEqual(try array(firstNative["boundaries"]).count, 1)
            XCTAssertNil(firstNative["summaries"])
            XCTAssertEqual(try array(secondNative["summaries"]).count, 1)
            XCTAssertNil(secondNative["boundaries"])
            XCTAssertEqual(try array(floatingNative["boundaries"]).count, 1)
            XCTAssertEqual(try array(floatingNative["summaries"]).count, 1)
            workbook = try MindMapArchive.load(archive)
            XCTAssertEqual(workbook.sheets[0].boundaries, sheet.boundaries)
            XCTAssertEqual(workbook.sheets[0].summaries, sheet.summaries)
        }
    }
}

extension V10CodecArchiveTests {
    private func portraitPNG() throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 600, height: 900, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 900))
        let image = try XCTUnwrap(context.makeImage())
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            bytes, "public.png" as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return bytes as Data
    }

    private func imageTopic(title: String, image: Data, path: String,
                            cachedSize: CGSize) -> Topic {
        var topic = Topic(title: title)
        topic.image = image
        topic.extras["image"] = .object(["src": .string("xap:" + path)])
        topic.setImageIntrinsicSize(cachedSize)
        return topic
    }

    func testCurrentResourceDimensionsRefreshStaleIntrinsicCacheForEveryReference() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("replaced-image.xmind")
        let image = try portraitPNG()
        let path = "resources/shared-portrait.png"
        let topics = (0..<3).map { index in
            imageTopic(title: "Reference \(index)", image: image, path: path,
                       cachedSize: CGSize(width: 600, height: 300))
        }
        var workbook = Workbook(sheets: [Sheet(root: Topic(title: "Shared image", children: topics))])
        workbook.resources[path] = image
        try MindMapArchive.save(workbook, to: archive)

        for _ in 0..<2 {
            workbook = try MindMapArchive.load(archive)
            XCTAssertEqual(workbook.sheets[0].root.children.count, 3)
            for topic in workbook.sheets[0].root.children {
                XCTAssertEqual(topic.image, image)
                XCTAssertEqual(topic.imageIntrinsicSize, CGSize(width: 600, height: 900))
                let size = try XCTUnwrap(topic.imageDisplaySize)
                XCTAssertEqual(size.width, 80, accuracy: 0.000_001)
                XCTAssertEqual(size.height, 120, accuracy: 0.000_001)
            }
            try MindMapArchive.save(workbook, to: archive)
        }
    }

    func testExplicitNativeDisplaySizeWinsWhenIntrinsicCacheIsRefreshed() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("explicit-display-size.xmind")
        let image = try portraitPNG()
        let path = "resources/portrait.png"
        var topic = imageTopic(title: "Explicit dimensions", image: image, path: path,
                               cachedSize: CGSize(width: 600, height: 300))
        let nativeImage: Object = [
            "src": .string("xap:" + path), "width": .string("240px"),
            "height": .string("60pt"), "vendor": .object(["keep": .bool(true)])
        ]
        topic.extras["image"] = .object(nativeImage)
        var workbook = Workbook(sheets: [Sheet(root: topic)])
        workbook.resources[path] = image
        try MindMapArchive.save(workbook, to: archive)

        let imported = try MindMapArchive.load(archive)
        XCTAssertEqual(imported.sheets[0].root.imageIntrinsicSize, CGSize(width: 600, height: 900))
        XCTAssertEqual(imported.sheets[0].root.imageDisplaySize, CGSize(width: 240, height: 60))
        XCTAssertEqual(imported.sheets[0].root.extras["image"], .object(nativeImage))
        try MindMapArchive.save(imported, to: archive)
        XCTAssertEqual(try object(try nativeSheet(at: archive)["rootTopic"])["image"], .object(nativeImage))
    }

    func testUnreadableSharedImageKeepsEachTopicsFallbackCache() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("unsupported-image.xmind")
        let data = Data("opaque future image format".utf8)
        let path = "resources/future.img"
        let first = imageTopic(title: "Landscape fallback", image: data, path: path,
                               cachedSize: CGSize(width: 600, height: 300))
        let second = imageTopic(title: "Portrait fallback", image: data, path: path,
                                cachedSize: CGSize(width: 200, height: 400))
        var workbook = Workbook(sheets: [Sheet(root: Topic(title: "Fallbacks", children: [first, second]))])
        workbook.resources[path] = data
        try MindMapArchive.save(workbook, to: archive)

        for _ in 0..<2 {
            workbook = try MindMapArchive.load(archive)
            let topics = workbook.sheets[0].root.children
            XCTAssertEqual(topics[0].imageIntrinsicSize, CGSize(width: 600, height: 300))
            XCTAssertEqual(topics[1].imageIntrinsicSize, CGSize(width: 200, height: 400))
            XCTAssertEqual(topics[0].imageDisplaySize, CGSize(width: 160, height: 80))
            XCTAssertEqual(topics[1].imageDisplaySize, CGSize(width: 60, height: 120))
            XCTAssertTrue(topics.allSatisfy { $0.image == data })
            try MindMapArchive.save(workbook, to: archive)
        }
    }
}

extension V10CodecArchiveTests {
    func testRepeatedNativeBoundaryIDsRetainEachOwnersPayload() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("repeated-boundary-id.xmind")
        try MindMapArchive.save(Workbook(), to: archive)
        try editNativeSheet(at: archive, in: folder) { native in
            func parent(_ name: String) -> JSONValue {
                .object([
                    "id": .string(name), "title": .string(name),
                    "children": .object(["attached": .array([
                        .object(["id": .string(name + "-child"), "title": .string(name + " child")])
                    ])]),
                    "boundaries": .array([.object([
                        "id": .string("shared-boundary"), "range": .string("(0,0)"),
                        "title": .string(name + " boundary"), "vendorTag": .string(name + "-payload")
                    ])])
                ])
            }
            native["aexus"] = nil
            native["rootTopic"] = .object([
                "id": .string("root"), "title": .string("Distinct owners"),
                "children": .object(["attached": .array([parent("left"), parent("right")])])
            ])
        }
        let workbook = try MindMapArchive.load(archive)
        XCTAssertEqual(workbook.sheets[0].boundaries.count, 2)
        XCTAssertEqual(workbook.sheets[0].boundaries[0].id, workbook.sheets[0].boundaries[1].id)
        XCTAssertNotEqual(workbook.sheets[0].boundaries[0].topics, workbook.sheets[0].boundaries[1].topics)
        try MindMapArchive.save(workbook, to: archive)

        let root = try object(try nativeSheet(at: archive)["rootTopic"])
        let children = try array(try object(root["children"])["attached"])
        XCTAssertEqual(children.count, 2)
        for (index, name) in ["left", "right"].enumerated() {
            let parent = try object(children[index])
            let boundaries = try array(parent["boundaries"])
            XCTAssertEqual(boundaries.count, 1)
            let boundary = try object(boundaries.first)
            XCTAssertEqual(boundary["id"], .string("shared-boundary"))
            XCTAssertEqual(boundary["title"], .string(name + " boundary"))
            XCTAssertEqual(boundary["vendorTag"], .string(name + "-payload"))
        }
    }
}

extension V10CodecArchiveTests {
    func testNativeSummaryAndCalloutLowercaseUUIDLinksFollowClonedGraph() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("native-uuid-links.xmind")
        let copiedArchive = folder.appendingPathComponent("copied-native-links.xmind")
        let target = UUID(uuidString: "ABCDEF12-3456-7890-ABCD-EF1234567890")!
        let originalLink = "xmind:#" + target.uuidString.lowercased()
        try MindMapArchive.save(Workbook(), to: archive)
        try editNativeSheet(at: archive, in: folder) { native in
            native["aexus"] = nil
            native["rootTopic"] = .object([
                "id": .string("root"), "title": .string("Native link fixture"),
                "children": .object([
                    "attached": .array([
                        .object(["id": .string(target.uuidString), "title": .string("UUID target")]),
                        .object(["id": .string("VendorTarget"), "title": .string("Case-sensitive target")])
                    ]),
                    "summary": .array([.object([
                        "id": .string("rich-summary"), "title": .string("Summary"),
                        "href": .string(originalLink),
                        "vendor": .object(["ordinaryString": .string(originalLink)]),
                        "notes": .object(["plain": .object(["content": .string(originalLink)])])
                    ])]),
                    "callout": .array([
                        .object(["id": .string("primary-callout"), "title": .string("Callout"),
                                 "href": .string(" XMIND:#" + target.uuidString.lowercased() + " ")]),
                        .object(["id": .string("case-mismatch"), "title": .string("Retained tail"),
                                 "href": .string("xmind:#vendortarget")]),
                        .object(["id": .string("case-match"), "title": .string("Matching foreign ID"),
                                 "href": .string("xmind:#VendorTarget")])
                    ])
                ]),
                "summaries": .array([.object([
                    "id": .string("summary-record"), "range": .string("(0,0)"),
                    "topicId": .string("rich-summary")
                ])])
            ])
        }
        let imported = try MindMapArchive.load(archive)
        var copied = imported.reidentified()
        let expectedUUIDLink = "xmind:#" + copied.sheets[0].root.children[0].id.uuidString
        let expectedForeignLink = "xmind:#" + copied.sheets[0].root.children[1].id.uuidString
        for _ in 0..<2 {
            try MindMapArchive.save(copied, to: copiedArchive)
            let root = try object(try nativeSheet(at: copiedArchive)["rootTopic"])
            let children = try object(root["children"])
            let summary = try object(try array(children["summary"]).first)
            XCTAssertEqual(summary["href"], .string(expectedUUIDLink))
            XCTAssertEqual(summary["vendor"], .object(["ordinaryString": .string(originalLink)]))
            XCTAssertEqual(try object(try object(summary["notes"])["plain"])["content"], .string(originalLink))
            let callouts = try array(children["callout"])
            XCTAssertEqual(callouts.count, 3)
            XCTAssertEqual(try object(callouts[0])["href"], .string(expectedUUIDLink))
            XCTAssertEqual(try object(callouts[1])["href"], .string("xmind:#vendortarget"))
            XCTAssertEqual(try object(callouts[2])["href"], .string(expectedForeignLink))
            copied = try MindMapArchive.load(copiedArchive)
        }
        XCTAssertEqual(imported.sheets[0].root.children[0].id, target)
    }
}

extension V10CodecArchiveTests {
    private func importedNativeNotes(_ notes: JSONValue, in folder: URL) throws -> (URL, Workbook) {
        let archive = folder.appendingPathComponent("native-notes-" + UUID().uuidString + ".xmind")
        try MindMapArchive.save(Workbook(), to: archive)
        try editNativeSheet(at: archive, in: folder) { native in
            var root = try object(native["rootTopic"])
            root["notes"] = notes
            native["rootTopic"] = .object(root)
        }
        return (archive, try MindMapArchive.load(archive))
    }

    func testHTMLOnlyNotesStayEditableWithoutLosingOriginalHTMLOnNoOpSave() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let html: JSONValue = .object([
            "content": .string("<html><body><p>标题 &amp; 范例</p><p>Second<br/>Line</p></body></html>"),
            "vendor": .array([.number(17), .string("preserve markup metadata")])
        ])
        let vendor: JSONValue = .object(["opaque": .bool(true)])
        let initial = try importedNativeNotes(.object(["html": html, "vendor": vendor]), in: folder)
        let archive = initial.0
        var book = initial.1
        let projected = book.sheets[0].root.notes
        XCTAssertTrue(projected.contains("标题 & 范例"))
        XCTAssertTrue(projected.contains("Second\nLine"))
        for _ in 0..<2 {
            XCTAssertEqual(book.sheets[0].root.notes, projected)
            try MindMapArchive.save(book, to: archive)
            let root = try object(try nativeSheet(at: archive)["rootTopic"])
            let notes = try object(root["notes"])
            XCTAssertEqual(notes["html"], html)
            XCTAssertEqual(notes["vendor"], vendor)
            XCTAssertEqual(try object(notes["plain"])["content"], .string(projected))
            book = try MindMapArchive.load(archive)
        }
    }

    func testEditingAndClearingHTMLNotesDropsStaleMarkupButKeepsUnknownFields() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let initial = try importedNativeNotes(.object([
            "html": .object(["content": .string("<p>Original<br/>Body</p>")]),
            "plain": .object(["vendor": .string("plain metadata")]),
            "vendor": .number(29)
        ]), in: folder)
        let archive = initial.0
        var book = initial.1
        XCTAssertFalse(book.sheets[0].root.notes.isEmpty)
        book.sheets[0].root.notes = "Changed locally"
        try MindMapArchive.save(book, to: archive)
        var notes = try object(try object(try nativeSheet(at: archive)["rootTopic"])["notes"])
        XCTAssertNil(notes["html"])
        XCTAssertEqual(notes["vendor"], .number(29))
        XCTAssertEqual(try object(notes["plain"])["vendor"], .string("plain metadata"))
        book = try MindMapArchive.load(archive)
        XCTAssertEqual(book.sheets[0].root.notes, "Changed locally")
        book.sheets[0].root.notes = ""
        try MindMapArchive.save(book, to: archive)
        notes = try object(try object(try nativeSheet(at: archive)["rootTopic"])["notes"])
        XCTAssertNil(notes["html"])
        XCTAssertNil(try object(notes["plain"])["content"])
        XCTAssertEqual(notes["vendor"], .number(29))
        XCTAssertEqual(try object(notes["plain"])["vendor"], .string("plain metadata"))
        XCTAssertEqual(try MindMapArchive.load(archive).sheets[0].root.notes, "")
    }

    func testExplicitPlainNotesOutrankHTMLIncludingAnEmptyValue() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let html: JSONValue = .object(["content": .string("<p>HTML fallback must stay hidden</p>")])
        for plain in ["Authoritative plain text", ""] {
            let initial = try importedNativeNotes(.object([
                "plain": .object(["content": .string(plain)]), "html": html
            ]), in: folder)
            XCTAssertEqual(initial.1.sheets[0].root.notes, plain)
            try MindMapArchive.save(initial.1, to: initial.0)
            let notes = try object(try object(try nativeSheet(at: initial.0)["rootTopic"])["notes"])
            XCTAssertEqual(try object(notes["plain"])["content"], .string(plain))
            XCTAssertEqual(notes["html"], html)
            XCTAssertEqual(try MindMapArchive.load(initial.0).sheets[0].root.notes, plain)
        }
    }
}

extension V10CodecArchiveTests {
    func testNewHTMLOnlyPayloadSurvivesWithoutAnImportedNotesBaseline() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("seeded-rich-notes.xmind")
        let html: JSONValue = .object([
            "content": .string("<p>Seed rich note</p>"),
            "vendor": .string("HTML metadata")
        ])
        var root = Topic(title: "Seeded notes")
        root.extras["notes"] = .object([
            "html": html,
            "plain": .object(["vendor": .string("plain metadata")]),
            "vendor": .number(31)
        ])
        // An unrelated native baseline must not be mistaken for imported notes.
        root.extras["aexus"] = .object([
            "nativeBaseline": .object(["version": .number(1), "vendor": .bool(true)])
        ])
        try MindMapArchive.save(Workbook(sheets: [Sheet(root: root)]), to: archive)
        var notes = try object(try object(try nativeSheet(at: archive)["rootTopic"])["notes"])
        XCTAssertEqual(notes["html"], html)
        XCTAssertNil(try object(notes["plain"])["content"])
        XCTAssertEqual(notes["vendor"], .number(31))

        var book = try MindMapArchive.load(archive)
        XCTAssertEqual(book.sheets[0].root.notes, "Seed rich note")
        try MindMapArchive.save(book, to: archive)
        notes = try object(try object(try nativeSheet(at: archive)["rootTopic"])["notes"])
        XCTAssertEqual(notes["html"], html)
        book = try MindMapArchive.load(archive)
        book.sheets[0].root.notes = "Replacement plain note"
        try MindMapArchive.save(book, to: archive)
        notes = try object(try object(try nativeSheet(at: archive)["rootTopic"])["notes"])
        XCTAssertNil(notes["html"])
        XCTAssertEqual(try object(notes["plain"])["content"], .string("Replacement plain note"))
        XCTAssertEqual(try object(notes["plain"])["vendor"], .string("plain metadata"))
        XCTAssertEqual(notes["vendor"], .number(31))
    }

    func testClearedImportedHTMLDoesNotReturnWhenSavedOrClonedBeforeFirstSave() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let initial = try importedNativeNotes(.object([
            "html": .object(["content": .string("<p>Imported note</p>")]),
            "plain": .object(["vendor": .string("keep plain metadata")]),
            "vendor": .number(32)
        ]), in: folder)
        var cleared = initial.1
        XCTAssertEqual(cleared.sheets[0].root.notes, "Imported note")
        cleared.sheets[0].root.notes = ""
        for (name, source) in [("original", cleared), ("clone", cleared.reidentified())] {
            let archive = folder.appendingPathComponent(name + "-cleared-notes.xmind")
            var book = source
            for _ in 0..<2 {
                try MindMapArchive.save(book, to: archive)
                let notes = try object(try object(try nativeSheet(at: archive)["rootTopic"])["notes"])
                XCTAssertNil(notes["html"])
                XCTAssertNil(try object(notes["plain"])["content"])
                XCTAssertEqual(try object(notes["plain"])["vendor"], .string("keep plain metadata"))
                XCTAssertEqual(notes["vendor"], .number(32))
                book = try MindMapArchive.load(archive)
                XCTAssertEqual(book.sheets[0].root.notes, "")
            }
        }
    }
}
