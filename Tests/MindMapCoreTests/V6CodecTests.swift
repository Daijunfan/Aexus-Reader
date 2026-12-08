import XCTest
import Foundation
import CoreGraphics
import ImageIO
@testable import MindMapCore
@testable import MindMapCodec

final class V6CodecTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v6-codec-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func workbook() -> Workbook {
        var root = Topic(title: "项目计划", children: [Topic(title: "设计"), Topic(title: "交付")])
        root.children[0].notes = "方案与评审\nSecond line"
        root.children[0].labels = ["设计", "R&D"]
        root.children[1].markers = ["priority-2", "task-half"]
        return Workbook(sheets: [Sheet(title: "计划", root: root)])
    }

    func testMermaidRetainsEscapedRelationshipCaptions() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var book = workbook()
        let topics = book.sheets[0].root.children
        book.sheets[0].relationships = [
            Relationship(source: topics[0].id, target: topics[1].id,
                         title: "依赖 | \"A\" & <B>\nnext"),
            Relationship(source: topics[1].id, target: topics[0].id)
        ]
        let url = folder.appendingPathComponent("relationships.mmd")
        try MindMapExport.write(book, format: "mermaid", to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("mindmap\n"))
        let imported = try MindMapArchive.importFile(url: url)
        XCTAssertEqual(imported.sheets[0].root.title, book.sheets[0].root.title)
        XCTAssertEqual(imported.sheets[0].root.children.map(\.title), book.sheets[0].root.children.map(\.title))

        // Legacy flowchart syntax remains importable for backward compatibility.
        let legacyFlowchart = """
        flowchart LR
            s0n0["Central"]
            s0n1["Branch A"]
            s0n2["Branch B"]
            s0n0 --> s0n1
            s0n0 --> s0n2
            s0n1 -.->|"依赖 #124; #quot;A#quot; #38; #60;B#62;<br/>next"| s0n2
            s0n2 -.-> s0n1
        """
        let fromLegacy = MindMapArchive.importMermaid(legacyFlowchart)
        XCTAssertEqual(fromLegacy.sheets[0].root.title, "Central")
        XCTAssertEqual(fromLegacy.sheets[0].root.children.map(\.title), ["Branch A", "Branch B"])
        XCTAssertEqual(fromLegacy.sheets[0].relationships.count, 2)
        XCTAssertEqual(fromLegacy.sheets[0].relationships[0].title, "依赖 | \"A\" & <B>\nnext")
    }

    func testPNGScaleAndTransparentPaperAreRealPixels() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let book = workbook()
        var baseSize: CGSize?
        for scale in [1, 2, 3] {
            for transparent in [false, true] {
                let url = folder.appendingPathComponent("map-\(scale)-\(transparent).png")
                try MindMapExport.write(book, format: "png", to: url,
                                      scale: Double(scale), transparent: transparent)
                let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
                let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                if baseSize == nil { baseSize = CGSize(width: CGFloat(image.width), height: CGFloat(image.height)) }
                let base = try XCTUnwrap(baseSize)
                XCTAssertEqual(image.width, Int(base.width) * scale)
                XCTAssertEqual(image.height, Int(base.height) * scale)
                // Decode into a defined RGBA buffer: metadata alone does not prove transparency.
                let context = try XCTUnwrap(CGContext(
                    data: nil, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
                                CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
                let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
                XCTAssertEqual(bytes[3], transparent ? 0 : 255,
                               "Paper corner opacity must match requested export mode")
                let pixelCount = image.width * image.height
                XCTAssertTrue((0..<pixelCount).contains { bytes[$0 * 4 + 3] > 0 },
                              "Transparent export must still contain the map")
            }
        }
    }

    func testBoundaryLineVariantsSurviveArchiveAndVectorExport() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        for (pattern, expectedDash) in [("solid", [Double]()), ("dashed", [6.0, 4.0]), ("dotted", [1.0, 4.0])] {
            var book = workbook()
            var boundary = Boundary(topics: [book.sheets[0].root.children[0].id], title: "阶段")
            boundary.lineStyle = pattern
            book.sheets[0].boundaries = [boundary]
            let archive = folder.appendingPathComponent(pattern + ".xmind")
            try MindMapArchive.save(book, to: archive)
            let restored = try MindMapArchive.load(archive)
            XCTAssertEqual(restored.sheets[0].boundaries.first?.lineStyle, pattern)
            XCTAssertEqual(restored.sheets[0].boundaries.first?.topics, boundary.topics)
            let svg = folder.appendingPathComponent(pattern + ".svg")
            try MindMapExport.write(restored, format: "svg", to: svg)
            let xml = try XMLDocument(contentsOf: svg, options: [])
            let path = try XCTUnwrap(try xml.nodes(forXPath: "//*[@data-structure='boundary']").first as? XMLElement)
            let actualDash = (path.attribute(forName: "stroke-dasharray")?.stringValue ?? "")
                .split(separator: " ").compactMap { Double($0) }
            XCTAssertEqual(actualDash, expectedDash)
        }
    }

    func testImportedBoundaryPatternCanBeChangedAndClearedWithoutLosingVendorData() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var book = workbook()
        book.sheets[0].root.extras["boundaries"] = .array([.object([
            "id": .string("vendor-boundary"),
            "title": .string("Imported boundary"),
            "range": .string("(0,0)"),
            "style": .object(["id": .string("vendor-style"), "properties": .object([
                "line-pattern": .string("dot"),
                "vendor-detail": .string("preserve")
            ])])
        ])])
        let url = folder.appendingPathComponent("native-pattern.xmind")
        try MindMapArchive.save(book, to: url)
        var imported = try MindMapArchive.load(url)
        XCTAssertEqual(imported.sheets[0].boundaries.first?.lineStyle, "dotted")
        imported.sheets[0].boundaries[0].lineStyle = "solid"
        try MindMapArchive.save(imported, to: url)
        imported = try MindMapArchive.load(url)
        XCTAssertEqual(imported.sheets[0].boundaries.first?.lineStyle, "solid")
        imported.sheets[0].boundaries[0].lineStyle = nil
        try MindMapArchive.save(imported, to: url)
        imported = try MindMapArchive.load(url)
        XCTAssertNil(imported.sheets[0].boundaries.first?.lineStyle)
        guard case .array(let records)? = imported.sheets[0].root.extras["boundaries"],
              case .object(let record)? = records.first,
              case .object(let style)? = record["style"],
              case .object(let properties)? = style["properties"] else {
            return XCTFail("Expected retained native boundary style payload")
        }
        XCTAssertEqual(properties["vendor-detail"], .string("preserve"))
        XCTAssertNil(properties["line-pattern"])
    }

    func testMultiSheetPDFAndXmindRoundTripKeepIndependentPages() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var book = workbook()
        var second = Sheet(title: "第二画布", root: Topic(title: "独立画布", children: [Topic(title: "跟进")]))
        second.skeleton = .logicLeft
        second.floating = [Topic(title: "自由主题")]
        book.sheets.append(second)
        book.metadata["activeSheetId"] = .string(second.id.uuidString)
        book.resources["resources/retained.txt"] = Data("keep custom asset".utf8)
        let archive = folder.appendingPathComponent("pages.xmind")
        try MindMapArchive.save(book, to: archive)
        let restored = try MindMapArchive.load(archive)
        XCTAssertEqual(restored.sheets.map(\.title), book.sheets.map(\.title))
        XCTAssertEqual(restored.sheets.map { $0.allTopics.map(\.title) },
                       book.sheets.map { $0.allTopics.map(\.title) })
        XCTAssertEqual(restored.sheets[1].skeleton, .logicLeft)
        XCTAssertEqual(restored.metadata["activeSheetId"], .string(second.id.uuidString))
        XCTAssertEqual(restored.resources["resources/retained.txt"], book.resources["resources/retained.txt"])
        let pdfURL = folder.appendingPathComponent("pages.pdf")
        try MindMapExport.write(restored, format: "pdf", to: pdfURL, scale: 2)
        let pdf = try XCTUnwrap(CGPDFDocument(pdfURL as CFURL))
        XCTAssertEqual(pdf.numberOfPages, 2)
        for index in 1...pdf.numberOfPages {
            let bounds = try XCTUnwrap(pdf.page(at: index)).getBoxRect(.mediaBox)
            XCTAssertTrue(bounds.width.isFinite && bounds.height.isFinite)
            XCTAssertGreaterThan(bounds.width, 0)
            XCTAssertGreaterThan(bounds.height, 0)
        }
    }
}
