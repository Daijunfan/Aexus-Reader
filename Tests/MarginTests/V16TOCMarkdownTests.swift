import Foundation
import XCTest
@testable import MarginCore
@testable import ReaderEngine

/// Authored statically by M11. Only Manager executes the V16 regression suites.
final class V16TOCMarkdownTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v16-toc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
        directory = nil
        try super.tearDownWithError()
    }

    func testLongMarkdownKeepsHierarchicalOutlineOnOneContinuousPage() throws {
        let content = "# Root\n" + String(repeating: "body line\n", count: 90)
            + "## Child\n##### Deep\n###### Deeper\n# Final\n"
        let url = try fixture(Data(content.utf8), pathExtension: "md")
        let document = MarginDocument(
            id: "v16-markdown-outline",
            title: "Continuous Markdown",
            filePath: url.path,
            format: .markdown,
            pageCount: 1
        )
        let first = DocumentTOCEngine.loadSourceTOC(
            for: document, includeHeuristicFallback: false
        )
        let second = DocumentTOCEngine.loadSourceTOC(
            for: document, includeHeuristicFallback: false
        )
        XCTAssertEqual(first, second, "Document-scoped source IDs must survive a reload.")
        XCTAssertEqual(first.map(\.title), ["Root", "Final"])
        let root = try XCTUnwrap(first.first)
        XCTAssertEqual(root.children.map(\.title), ["Child"])
        let all = flatten(first)
        XCTAssertEqual(all.map(\.title), ["Root", "Child", "Deep", "Deeper", "Final"])
        XCTAssertTrue(all.allSatisfy { $0.pageIndex == 0 })
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        XCTAssertTrue(all.allSatisfy { $0.id.hasPrefix("source-toc:v16-markdown-outline:") })
    }

    func testFlatHeadingContractPreservesLevelsAndValidatesATXMarkers() {
        let input = [
            "# Root ###",
            "##\tChild\t## \t",
            "##### Fifth",
            "###### Sixth",
            "####### Too many",
            "#hashtag",
            "    # Indented code",
            "\t# Tab-indented code",
            "   ### Accepted ###",
            "# C#",
            "# Escaped \\###",
            "# ###",
            "#"
        ].joined(separator: "\n")
        let headings = DocumentTOCEngine.extractMarkdownHeadings(from: input)
        XCTAssertEqual(
            headings.map(\.title),
            ["Root", "Child", "Fifth", "Sixth", "Accepted", "C#", "Escaped \\###"]
        )
        XCTAssertEqual(headings.map(\.level), [0, 1, 4, 5, 2, 0, 0])
        XCTAssertTrue(headings.allSatisfy { $0.pageIndex == 0 && $0.children.isEmpty })
    }

    func testFencesRequireMatchingMarkerLengthIndentationAndCleanSuffix() {
        let input = [
            "# Before",
            "````swift",
            "# Hidden",
            "```",
            "# Hidden after short fence",
            "~~~~",
            "# Hidden after wrong marker",
            "```` trailing",
            "# Hidden after suffix",
            "    ````",
            "# Hidden after indentation",
            " ````\t",
            "## After backticks",
            "~~~text",
            "### Hidden in tildes",
            "```",
            "### Still hidden",
            "~~~~ ",
            "### After tildes"
        ].joined(separator: "\n")
        let headings = DocumentTOCEngine.extractMarkdownHeadings(from: input)
        XCTAssertEqual(headings.map(\.title), ["Before", "After backticks", "After tildes"])
    }

    func testUnclosedFenceHidesRemainingHeadingLookingContent() {
        let input = "# Before\n~~~\n## Hidden\n```\n### Still hidden\n"
        XCTAssertEqual(
            DocumentTOCEngine.extractMarkdownHeadings(from: input).map(\.title),
            ["Before"]
        )
    }

    func testBacktickInFenceInfoDoesNotOpenACodeFence() {
        let input = "```swift`invalid\n# Visible\n"
        XCTAssertEqual(
            DocumentTOCEngine.extractMarkdownHeadings(from: input).map(\.title),
            ["Visible"]
        )
    }

    func testMathBlocksDoNotCreateHeadingsOrOpenCodeFences() {
        let input = "# Before\n$$\n# Literal math\n```\n$$\n## After math\n"
            + "```\n$$\n# Literal code\n```\n### After code\n"
        XCTAssertEqual(
            DocumentTOCEngine.extractMarkdownHeadings(from: input).map(\.title),
            ["Before", "After math", "After code"]
        )
    }

    func testOnlyFileStartBOMIsRemovedAcrossMixedLineEndings() {
        let input = "\u{FEFF}# First\r\n## Child\r# Last\n\u{FEFF}# Not a file BOM\n# Later"
        XCTAssertEqual(
            DocumentTOCEngine.extractMarkdownHeadings(from: input).map(\.title),
            ["First", "Child", "Last", "Later"]
        )
    }

    func testNativeMarkdownOutlineUsesTheReadersTextDecoder() throws {
        let content = "# 首章\n## 第二节\n"
        let utf16 = try XCTUnwrap(content.data(using: .utf16))
        var utf8WithBOM = Data([0xEF, 0xBB, 0xBF])
        utf8WithBOM.append(contentsOf: content.utf8)
        for data in [utf16, utf8WithBOM] {
            let url = try fixture(data, pathExtension: "md")
            let outline = DocumentTOCEngine.extractNativeTOC(filePath: url.path, format: .markdown)
            XCTAssertEqual(flatten(outline).map(\.title), ["首章", "第二节"])
            XCTAssertTrue(flatten(outline).allSatisfy { $0.pageIndex == 0 })
        }
    }

    func testPlainTextDoesNotInventAMarkdownOutline() throws {
        let url = try fixture(Data("# Plain heading-looking text\n## Literal text\n".utf8), pathExtension: "TXT")
        XCTAssertTrue(
            DocumentTOCEngine.extractNativeTOC(filePath: url.path, format: .markdown).isEmpty
        )
    }

    private func fixture(_ data: Data, pathExtension: String) throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(pathExtension)
        try data.write(to: url, options: .atomic)
        return url
    }

    private func flatten(_ items: [TOCItem]) -> [TOCItem] {
        items.flatMap { [$0] + flatten($0.children) }
    }
}
