import XCTest
import Foundation
import CoreGraphics
import ImageIO
@testable import MindMapCore
@testable import MindMapCodec

final class V11CodecParityTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v11-codec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testMarkdownCleanURLsLatexProseAndCheckboxes() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }

        var subDone = Topic(title: "Ship v2.0 release.")
        subDone.link = "https://example.com/q4-launch"
        var doneTask = TaskInfo()
        doneTask.progress = 100
        doneTask.due = "2026-12-15"
        doneTask.assignee = "Alice"
        subDone.task = doneTask
        subDone.notes = "Ready for launch.\nCheck https://docs.example.com/v2-notes."
        subDone.equation = "ARR = N \\times ARPU"
        subDone.callout = "Verify metrics before release."

        var subTodo = Topic(title: "Pending review")
        var todoTask = TaskInfo()
        todoTask.progress = 40
        subTodo.task = todoTask

        let main = Topic(title: "Launch Plan", children: [subDone, subTodo])
        let root = Topic(title: "Q4 Roadmap", children: [main])
        let book = Workbook(sheets: [Sheet(title: "Q4 Roadmap", root: root)])

        let mdURL = folder.appendingPathComponent("roadmap.md")
        try MindMapExport.write(book, format: "markdown", to: mdURL)
        let md = try String(contentsOf: mdURL, encoding: .utf8)

        // P0 escaping checks: never mangle URLs, LaTeX backslashes, or prose periods/hyphens
        XCTAssertTrue(md.contains("# Q4 Roadmap\n"), md)
        XCTAssertTrue(md.contains("## Launch Plan\n"), md)
        XCTAssertTrue(md.contains("- [x] [Ship v2.0 release.](https://example.com/q4-launch) [100%, due: 2026-12-15, @Alice]"), md)
        XCTAssertTrue(md.contains("- [ ] Pending review [40%]"), md)
        XCTAssertTrue(md.contains("ARR = N \\times ARPU"), md)
        XCTAssertFalse(md.contains("example\\.com"), md)
        XCTAssertFalse(md.contains("launch\\."), md)
        XCTAssertFalse(md.contains("\\\\times"), md)
        XCTAssertTrue(md.contains("> Ready for launch."), md)
        XCTAssertTrue(md.contains("> **Callout:** Verify metrics before release."), md)
    }

    func testOfficialSheetThemeObjectAndThumbnailGeneration() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }

        // Build an native mind-map-style archive with nested sheet.theme JSON object & mathjax/task extensions
        let themeObject: JSONValue = .object([
            "id": .string("custom-dark-theme"),
            "map": .object(["properties": .object([
                "svg:fill": .string("#191D27"),
                "multi-line-colors": .string("#7D9DF6 #64C5B3 #E2AB76")
            ])]),
            "centralTopic": .object(["properties": .object(["svg:fill": .string("#5269C7")])])
        ])
        let content: JSONValue = .array([.object([
            "id": .string("sheet-1"),
            "class": .string("sheet"),
            "title": .string("Official Sheet"),
            "theme": themeObject,
            "topicOverlapping": .string("overlap"),
            "rootTopic": .object([
                "id": .string("root-1"),
                "title": .string("Physics"),
                "extensions": .array([
                    .object([
                        "provider": .string("org.xmind.ui.mathjax"),
                        "content": .array([.object(["name": .string("mathjax"), "content": .string("E = mc^2")])])
                    ]),
                    .object([
                        "provider": .string("org.xmind.ui.task"),
                        "content": .object([
                            "progress": .number(75),
                            "due": .string("2026-11-30"),
                            "assignee": .string("Bob")
                        ])
                    ])
                ])
            ])
        ])])

        let zipURL = folder.appendingPathComponent("official.xmind")
        let contentData = try DeepArchiveJSON.write(content)
        try ArchiveZIP.save(["content.json": contentData], to: zipURL)

        let loaded = try MindMapArchive.load(zipURL)
        let sheet = try XCTUnwrap(loaded.sheets.first)
        XCTAssertEqual(sheet.options.background, "#191D27")
        XCTAssertEqual(sheet.theme, "midnight")
        XCTAssertTrue(sheet.options.rainbow)
        XCTAssertTrue(sheet.allowOverlap)
        XCTAssertEqual(sheet.root.equation, "E = mc^2")
        XCTAssertEqual(sheet.root.task?.progress, 75)
        XCTAssertEqual(sheet.root.task?.due, "2026-11-30")
        XCTAssertEqual(sheet.root.task?.assignee, "Bob")
        // Original theme JSON preserved in extras
        XCTAssertEqual(sheet.extras["theme"], themeObject)

        // Save back out and verify Thumbnails/thumbnail.png + manifest.json + extensions round-trip
        let savedURL = folder.appendingPathComponent("resaved.xmind")
        try MindMapArchive.save(loaded, to: savedURL)
        let entries = try ArchiveZIP.load(savedURL)
        let thumbData = try XCTUnwrap(entries["Thumbnails/thumbnail.png"])
        let imgSrc = try XCTUnwrap(CGImageSourceCreateWithData(thumbData as CFData, nil))
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imgSrc, 0, nil))
        XCTAssertEqual(img.width, 640)
        XCTAssertEqual(img.height, 400)

        let manifestData = try XCTUnwrap(entries["manifest.json"])
        let manifest = try JSONDecoder().decode([String: JSONValue].self, from: manifestData)
        XCTAssertNotNil(manifest["file-entries"]?.dict?["Thumbnails/thumbnail.png"])
    }

    func testWave2AFieldsRoundTripInXmindArchive() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }

        var child1 = Topic(title: "Alpha")
        child1.style.fixedWidth = 220
        child1.style.branchColor = "#FF5500"
        child1.style.fontWeight = "semibold"
        child1.style.textCase = "uppercase"
        child1.style.shadow = true
        child1.style.quickStyle = "important"
        child1.sticker = "rocket"
        child1.callout = "Note bubble"
        child1.calloutOffset = CGPoint(x: 24, y: -18)
        var cStyle = TopicStyle()
        cStyle.fill = "#FFF0CC"
        child1.calloutStyle = cStyle
        child1.imagePlacement = "left"
        child1.attachmentName = "spec.pdf"
        child1.attachmentResource = "resources/spec.pdf"

        let child2 = Topic(title: "Beta")
        let root = Topic(title: "Root", children: [child1, child2])
        var sheet = Sheet(title: "Wave2A", root: root)
        sheet.numberingStyle = "1.1"
        sheet.globalFont = "Helvetica Neue"
        sheet.allowOverlap = true
        sheet.showLegend = true
        sheet.taperedDefault = false

        var boundary = Boundary(topics: [child1.id, child2.id], title: "Phase 1")
        boundary.shape = "cloud"
        boundary.fillColor = "#EEF4FF"
        boundary.borderColor = "#3B82F6"
        boundary.borderWidth = 2.5
        sheet.boundaries = [boundary]

        var summary = Summary(topics: [child1.id, child2.id], title: "Core KPIs")
        summary.braceShape = "square"
        summary.lineColor = "#10B981"
        sheet.summaries = [summary]

        var rel = Relationship(source: child1.id, target: child2.id, title: "Blocks release")
        rel.lineStyle = "solid"
        rel.lineShape = "straight"
        rel.lineWidth = 2.5
        rel.lineColor = "#E64833"
        rel.startArrow = "dot"
        rel.endArrow = "diamond"
        sheet.relationships = [rel]

        let archiveURL = folder.appendingPathComponent("wave2a.xmind")
        try MindMapArchive.save(Workbook(sheets: [sheet]), to: archiveURL)
        let restored = try XCTUnwrap(try MindMapArchive.load(archiveURL).sheets.first)

        let rChild1 = restored.root.children[0]
        XCTAssertEqual(rChild1.style.fixedWidth, 220)
        XCTAssertEqual(rChild1.style.branchColor, "#FF5500")
        XCTAssertEqual(rChild1.style.fontWeight, "semibold")
        XCTAssertEqual(rChild1.style.textCase, "uppercase")
        XCTAssertEqual(rChild1.style.shadow, true)
        XCTAssertEqual(rChild1.style.quickStyle, "important")
        XCTAssertEqual(rChild1.sticker, "rocket")
        XCTAssertEqual(rChild1.calloutOffset, CGPoint(x: 24, y: -18))
        XCTAssertEqual(rChild1.calloutStyle?.fill, "#FFF0CC")
        XCTAssertEqual(rChild1.imagePlacement, "left")
        XCTAssertEqual(rChild1.attachmentName, "spec.pdf")
        XCTAssertEqual(rChild1.attachmentResource, "resources/spec.pdf")

        XCTAssertEqual(restored.numberingStyle, "1.1")
        XCTAssertEqual(restored.globalFont, "Helvetica Neue")
        XCTAssertEqual(restored.allowOverlap, true)
        XCTAssertEqual(restored.showLegend, true)
        XCTAssertEqual(restored.taperedDefault, false)

        let rBoundary = try XCTUnwrap(restored.boundaries.first)
        XCTAssertEqual(rBoundary.shape, "cloud")
        XCTAssertEqual(rBoundary.fillColor, "#EEF4FF")
        XCTAssertEqual(rBoundary.borderColor, "#3B82F6")
        XCTAssertEqual(rBoundary.borderWidth, 2.5)

        let rSummary = try XCTUnwrap(restored.summaries.first)
        XCTAssertEqual(rSummary.braceShape, "square")
        XCTAssertEqual(rSummary.lineColor, "#10B981")

        let rRel = try XCTUnwrap(restored.relationships.first)
        XCTAssertEqual(rRel.lineStyle, "solid")
        XCTAssertEqual(rRel.lineShape, "straight")
        XCTAssertEqual(rRel.lineWidth, 2.5)
        XCTAssertEqual(rRel.lineColor, "#E64833")
        XCTAssertEqual(rRel.startArrow, "dot")
        XCTAssertEqual(rRel.endArrow, "diamond")
    }

    func testVisualExportOpaquePillsVectorBadgesScopeAndJPEG() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }

        var branchA = Topic(title: "Strategy & Goals", children: [Topic(title: "Detail")])
        branchA.style.fill = "#4D96FF"
        branchA.notes = "Important note"
        branchA.link = "https://example.com"
        var task = TaskInfo(); task.progress = 75; task.due = "2026-12-15"; task.assignee = "Alice"
        branchA.task = task

        let branchB = Topic(title: "Execution")
        let root = Topic(title: "Launch", children: [branchA, branchB])
        var sheet1 = Sheet(title: "Main", root: root)
        sheet1.relationships = [Relationship(source: branchA.id, target: branchB.id, title: "Gate")]
        sheet1.summaries = [Summary(topics: [branchA.id, branchB.id], title: "Core KPIs")]
        let sheet2 = Sheet(title: "Second", root: Topic(title: "Other"))
        let book = Workbook(sheets: [sheet1, sheet2])

        // SVG check: opaque label pills, vector badges (no raw ≡ or ↗), white text on #4D96FF
        let svgURL = folder.appendingPathComponent("parity.svg")
        try MindMapExport.write(book, format: "svg", to: svgURL, sheetID: sheet1.id)
        let svg = try String(contentsOf: svgURL, encoding: .utf8)
        XCTAssertTrue(svg.contains("data-structure=\"relationship-label-bg\""))
        XCTAssertTrue(svg.contains("data-structure=\"summary-label-bg\""))
        XCTAssertTrue(svg.contains("data-structure=\"badge-note\""))
        XCTAssertTrue(svg.contains("data-structure=\"badge-link\""))
        XCTAssertTrue(svg.contains("data-structure=\"task-meta-pill\""))
        XCTAssertFalse(svg.contains(">≡<"))
        XCTAssertFalse(svg.contains(">↗<"))
        XCTAssertFalse(svg.contains("Other")) // sheet1 scope excluded sheet2

        // Saturated sky blue #4D96FF (relative luminance ~0.306) receives WCAG 2.1 AA dark ink #17171B (~6.1:1 vs 2.95:1 for white)
        let doc = try XMLDocument(contentsOf: svgURL, options: [])
        let textNodes = try doc.nodes(forXPath: "//*[local-name()='text']").compactMap { $0 as? XMLElement }
        let strategyNode = try XCTUnwrap(textNodes.first { $0.stringValue == "Strategy & Goals" })
        let strategyFill = try XCTUnwrap(strategyNode.attribute(forName: "fill")?.stringValue)
        XCTAssertEqual(strategyFill, "#17171B")
        XCTAssertGreaterThanOrEqual(ThemePalette.contrastRatio(foregroundHex: strategyFill, backgroundHex: "#4D96FF"), 4.5)

        // Branch scope export
        let branchMD = folder.appendingPathComponent("branch.md")
        try MindMapExport.write(book, format: "md", to: branchMD, sheetID: sheet1.id, branchID: branchA.id)
        let branchText = try String(contentsOf: branchMD, encoding: .utf8)
        XCTAssertTrue(branchText.contains("Strategy & Goals"))
        XCTAssertTrue(branchText.contains("Detail"))
        XCTAssertFalse(branchText.contains("Execution"))

        // JPEG export
        let jpgURL = folder.appendingPathComponent("map.jpg")
        try MindMapExport.write(book, format: "jpg", to: jpgURL, scale: 1, sheetID: sheet1.id)
        let jpgData = try Data(contentsOf: jpgURL)
        XCTAssertTrue(jpgData.starts(with: [0xFF, 0xD8, 0xFF]))
    }

    func testExpandedExportAndImportFormatsRoundTrip() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }

        var child = Topic(title: "Design", children: [Topic(title: "Wireframes")])
        child.notes = "Review with team."
        child.link = "https://example.com/design"
        child.labels = ["ux", "q4"]
        child.markers = ["priority-1"]
        let root = Topic(title: "Product", children: [child, Topic(title: "Engineering")])
        var sheet = Sheet(title: "Product", root: root)
        sheet.skeleton = .organization
        let book = Workbook(sheets: [sheet])

        // Mermaid exports standard `mindmap` with skeleton directive and round-trips losslessly
        let mmdURL = folder.appendingPathComponent("org.mmd")
        try MindMapExport.write(book, format: "mermaid", to: mmdURL)
        let mmdText = try String(contentsOf: mmdURL, encoding: .utf8)
        XCTAssertTrue(mmdText.contains("mindmap\n"))
        XCTAssertTrue(mmdText.contains("%% skeleton: org"))
        let fromMMD = try MindMapArchive.importFile(url: mmdURL)
        XCTAssertEqual(fromMMD.sheets[0].root.title, "Product")
        XCTAssertEqual(fromMMD.sheets[0].root.children.map(\.title), ["Design", "Engineering"])
        XCTAssertEqual(fromMMD.sheets[0].root.children.first?.children.map(\.title), ["Wireframes"])
        XCTAssertEqual(fromMMD.sheets[0].skeleton, .organization)

        // HTML & CSV export
        let htmlURL = folder.appendingPathComponent("map.html")
        try MindMapExport.write(book, format: "html", to: htmlURL)
        let html = try String(contentsOf: htmlURL, encoding: .utf8)
        XCTAssertTrue(html.contains("<!DOCTYPE html>"))
        XCTAssertTrue(html.contains("Wireframes"))

        let csvURL = folder.appendingPathComponent("map.csv")
        try MindMapExport.write(book, format: "csv", to: csvURL)
        let csv = try String(contentsOf: csvURL, encoding: .utf8)
        XCTAssertTrue(csv.hasPrefix("Sheet,Depth,Path,Title,"))
        XCTAssertTrue(csv.contains("Product / Design / Wireframes"))

        // Markdown export -> importFile round-trip
        let mdURL = folder.appendingPathComponent("map.md")
        try MindMapExport.write(book, format: "md", to: mdURL)
        let fromMD = try MindMapArchive.importFile(url: mdURL)
        XCTAssertEqual(fromMD.sheets[0].root.title, "Product")
        XCTAssertEqual(fromMD.sheets[0].root.children.first?.title, "Design")
        XCTAssertEqual(fromMD.sheets[0].root.children.first?.link, "https://example.com/design")

        // OPML export -> importFile round-trip
        let opmlURL = folder.appendingPathComponent("map.opml")
        try MindMapExport.write(book, format: "opml", to: opmlURL)
        let fromOPML = try MindMapArchive.importFile(url: opmlURL)
        XCTAssertTrue(fromOPML.sheets[0].allTopics.contains { $0.title == "Wireframes" })

        // Plain Text export -> importFile round-trip
        let txtURL = folder.appendingPathComponent("map.txt")
        try MindMapExport.write(book, format: "txt", to: txtURL)
        let fromTXT = try MindMapArchive.importFile(url: txtURL)
        XCTAssertTrue(fromTXT.sheets[0].allTopics.contains { $0.title == "Engineering" })

        // FreeMind export -> importFile round-trip
        let mmURL = folder.appendingPathComponent("map.mm")
        try MindMapExport.write(book, format: "mm", to: mmURL)
        let fromMM = try MindMapArchive.importFile(url: mmURL)
        XCTAssertEqual(fromMM.sheets[0].root.title, "Product")
        XCTAssertEqual(fromMM.sheets[0].root.children.first?.markers, ["priority-1"])
        XCTAssertEqual(fromMM.sheets[0].root.children.first?.notes, "Review with team.")
    }
}
