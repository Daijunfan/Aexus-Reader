import XCTest
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import MindMapCore
import MindMapCodec

/// Source-only regressions authored by M4; the Manager owns execution.
final class V10ExportTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v10-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func tracked(_ title: String, progress: Int, children: [Topic] = []) -> Topic {
        var topic = Topic(title: title, children: children)
        var task = TaskInfo()
        task.progress = progress
        topic.task = task
        return topic
    }

    func testMarkdownUsesTerminalTaskRollupWithoutChangingRawJSON() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let group = tracked("Tracked group", progress: 91, children: [
            tracked("Done", progress: 100), tracked("Pending", progress: 0)
        ])
        let bridge = Topic(title: "Untracked bridge", children: [group])
        let root = tracked("Parent", progress: 99, children: [
            bridge, tracked("Independent", progress: 100), Topic(title: "Plain topic")
        ])
        var first = Sheet(title: "Tasks", root: root)
        first.floating = [tracked("Floating", progress: 8, children: [
            tracked("Floating done", progress: 100), tracked("Floating half", progress: 50)
        ])]
        let second = Sheet(title: "Other sheet", root: tracked("Other parent", progress: 90, children: [
            tracked("Other pending", progress: 0), tracked("Other half", progress: 50)
        ]))
        let original = Workbook(sheets: [first, second])

        for format in ["md", "markdown"] {
            let url = folder.appendingPathComponent("tasks.\(format)")
            try MindMapExport.write(original, format: format, to: url)
            let text = try String(contentsOf: url, encoding: .utf8)
            // Three terminal tasks contribute equally: (100 + 0 + 100) / 3.
            // Averaging intermediate parents instead would incorrectly yield 75.
            XCTAssertTrue(text.contains("## Parent [66%]\n"), text)
            XCTAssertTrue(text.contains("- [ ] Tracked group [50%]\n"), text)
            XCTAssertTrue(text.contains("- [ ] Floating [75%]\n"), text)
            XCTAssertTrue(text.contains("## Other parent [25%]\n"), text)
            XCTAssertTrue(text.contains("### Untracked bridge\n"), text)
            XCTAssertTrue(text.contains("### Plain topic\n"), text)
            XCTAssertFalse(text.contains("Untracked bridge ["), text)
        }

        // Presentation normalization must not become an implicit raw-data edit.
        let rawURL = folder.appendingPathComponent("raw.json")
        try MindMapExport.write(original, format: "json", to: rawURL)
        let decoded = try JSONDecoder().decode(Workbook.self, from: Data(contentsOf: rawURL))
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.sheets[0].root.task?.progress, 99)
        XCTAssertEqual(decoded.sheets[0].root.children[0].children[0].task?.progress, 91)
        XCTAssertNil(decoded.sheets[0].root.children[0].task)
    }

    func testSVGPreservesAuthoredIndentationAndAnnotationBlankLines() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let children = [Topic(title: "A"), Topic(title: "B")]
        var root = Topic(title: "  Topic\r\n\u{3000}Indented", children: children)
        root.style.textAlignment = "left"
        root.callout = "Parent\n    Child\n\u{3000}Wide\n\nTail"
        var sheet = Sheet(root: root)
        sheet.boundaries = [Boundary(topics: children.map(\.id), title: "  Boundary")]
        sheet.summaries = [Summary(topics: children.map(\.id), title: "\tSummary")]

        let url = folder.appendingPathComponent("whitespace.svg")
        try MindMapExport.write(Workbook(sheets: [sheet]), format: "svg", to: url)
        let document = try XMLDocument(contentsOf: url, options: [.nodePreserveWhitespace])
        let elements = try document.nodes(forXPath: "//*[local-name()='text']")
            .compactMap { $0 as? XMLElement }
        let strings = elements.compactMap(\.stringValue)
        for expected in ["  Topic", "\u{3000}Indented", "Parent", "    Child",
                         "\u{3000}Wide", "Tail", "  Boundary", "\tSummary"] {
            XCTAssertTrue(strings.contains(expected),
                          "Export must preserve the authored characters in \(String(reflecting: expected)): \(strings)")
            let element = try XCTUnwrap(elements.first { $0.stringValue == expected })
            XCTAssertEqual(element.attribute(forName: "xml:space")?.stringValue, "preserve")
        }

        func baseline(_ text: String) throws -> Double {
            let element = try XCTUnwrap(elements.first { $0.stringValue == text })
            return try XCTUnwrap(element.attribute(forName: "y")?.stringValue.flatMap(Double.init))
        }
        let lineGap = try baseline("    Child") - baseline("Parent")
        XCTAssertGreaterThan(lineGap, 0)
        // The empty paragraph between Wide and Tail still occupies one full line.
        XCTAssertEqual(try baseline("Tail") - baseline("\u{3000}Wide"),
                       2 * lineGap, accuracy: 0.01)
    }

    func testWhitespaceOnlyLinesDoNotCreateDecorationDots() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var root = Topic(title: "Title\n   \nTail")
        root.style.underline = true
        root.style.strikethrough = true
        let url = folder.appendingPathComponent("decorated-whitespace.svg")
        try MindMapExport.write(Workbook(sheets: [Sheet(root: root)]), format: "svg", to: url)
        let document = try XMLDocument(contentsOf: url, options: [.nodePreserveWhitespace])
        let text = try document.nodes(forXPath: "//*[local-name()='text']").compactMap(\.stringValue)
        let serialized = try String(contentsOf: url, encoding: .utf8)
        let diagnostic = text.map { String(reflecting: $0) }.joined(separator: ", ")
        // Check the actual bytes of the whitespace-only text node; XML DOM
        // stringValue is not the representation this fidelity assertion targets.
        XCTAssertTrue(serialized.contains(">   </text>"),
                      "The authored whitespace line must be serialized intact; text nodes: \(diagnostic)")
        XCTAssertTrue(text.contains("Tail"), "The following paragraph must not be truncated; \(diagnostic)")
        for role in ["text-underline", "text-strikethrough"] {
            let rules = try document.nodes(forXPath: "//*[@data-structure='\(role)']")
            XCTAssertEqual(rules.count, 2, "Only the two nonempty glyph lines receive \(role)")
        }
    }

    private func fixturePNG() throws -> Data {
        let width = 40, height = 20
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmapInfo
        ))
        // Fix the source colors as well as the destination buffer's encoding.
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: colorSpace, components: [1, 0, 1, 1])))
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: colorSpace, components: [0, 1, 1, 1])))
        context.fill(CGRect(x: 20, y: 0, width: 20, height: 20))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func assertFixtureColors(
        size: CGSize, file: StaticString = #filePath, line: UInt = #line,
        draw: (CGContext) -> Void
    ) throws {
        let width = max(1, Int(ceil(size.width))), height = max(1, Int(ceil(size.height)))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB), file: file, line: line)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue
                | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmapInfo
            ) else { return false }
            draw(context)
            return true
        }
        XCTAssertTrue(rendered, "Could not inspect the rendered image", file: file, line: line)
        var magenta = 0, cyan = 0
        for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] > 220 {
            if pixels[index] > 220, pixels[index + 1] < 35, pixels[index + 2] > 220 { magenta += 1 }
            if pixels[index] < 35, pixels[index + 1] > 220, pixels[index + 2] > 220 { cyan += 1 }
        }
        var diagnostic = ""
        if magenta <= 20 || cyan <= 20 {
            var colors: [UInt32: Int] = [:]
            for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] > 220 {
                let rgb = UInt32(pixels[index]) << 16
                    | UInt32(pixels[index + 1]) << 8 | UInt32(pixels[index + 2])
                colors[rgb, default: 0] += 1
            }
            diagnostic = colors.sorted { $0.value > $1.value }.prefix(8).map { entry in
                "(\((entry.key >> 16) & 255),\((entry.key >> 8) & 255),\(entry.key & 255)):\(entry.value)"
            }.joined(separator: ", ")
        }
        XCTAssertGreaterThan(magenta, 20, "Authored magenta image region is missing; sRGB pixels: \(diagnostic)", file: file, line: line)
        XCTAssertGreaterThan(cyan, 20, "Authored cyan image region is missing; sRGB pixels: \(diagnostic)", file: file, line: line)
    }

    private func assertFixtureColors(in image: CGImage, file: StaticString = #filePath, line: UInt = #line) throws {
        let size = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        try assertFixtureColors(size: size, file: file, line: line) { context in
            context.draw(image, in: CGRect(origin: .zero, size: size))
        }
    }

    func testImageWorkbookPreservesMediaAcrossSVGPNGPDF() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let png = try fixturePNG()
        // Establish the fixture's own color contract before diagnosing an exporter.
        let fixtureSource = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        try assertFixtureColors(in: XCTUnwrap(CGImageSourceCreateImageAtIndex(fixtureSource, 0, nil)))
        func imageSheet(_ title: String) -> Sheet {
            var root = Topic(title: title)
            root.image = png
            root.setImageIntrinsicSize(CGSize(width: 40, height: 20))
            return Sheet(title: title, root: root)
        }
        let book = Workbook(sheets: [imageSheet("First image"), imageSheet("Second image")])

        let svgURL = folder.appendingPathComponent("images.svg")
        try MindMapExport.write(book, format: "svg", to: svgURL)
        let svg = try XMLDocument(contentsOf: svgURL, options: [])
        let images = try svg.nodes(forXPath: "//*[local-name()='image']")
            .compactMap { $0 as? XMLElement }
        XCTAssertEqual(images.count, 2)
        for element in images {
            let href = try XCTUnwrap(
                (element.attribute(forName: "xlink:href") ?? element.attribute(forName: "href"))?.stringValue
            )
            let prefix = "data:image/png;base64,"
            XCTAssertTrue(href.hasPrefix(prefix))
            let data = try XCTUnwrap(Data(base64Encoded: String(href.dropFirst(prefix.count))))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(image.width, image.height * 2)
            try assertFixtureColors(in: image)
        }

        let pngURL = folder.appendingPathComponent("images.png")
        try MindMapExport.write(book, format: "png", to: pngURL)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(pngURL as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        let raster = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        // These equal-height sheets straddle the central page gap. Inspect each
        // half so retaining only the first sheet's media cannot satisfy the test.
        let split = raster.height / 2
        let regions = [
            CGRect(x: 0, y: 0, width: CGFloat(raster.width), height: CGFloat(split)),
            CGRect(x: 0, y: CGFloat(split), width: CGFloat(raster.width),
                   height: CGFloat(raster.height - split))
        ]
        for region in regions {
            try assertFixtureColors(in: XCTUnwrap(raster.cropping(to: region)))
        }

        let pdfURL = folder.appendingPathComponent("images.pdf")
        try MindMapExport.write(book, format: "pdf", to: pdfURL)
        let pdf = try XCTUnwrap(CGPDFDocument(pdfURL as CFURL))
        XCTAssertEqual(pdf.numberOfPages, 2)
        for index in 1...2 {
            let page = try XCTUnwrap(pdf.page(at: index))
            let bounds = page.getBoxRect(.mediaBox)
            XCTAssertGreaterThan(bounds.width, 0)
            XCTAssertGreaterThan(bounds.height, 0)
            try assertFixtureColors(size: bounds.size) { context in
                context.translateBy(x: -bounds.minX, y: -bounds.minY)
                context.drawPDFPage(page)
            }
        }
    }
}
