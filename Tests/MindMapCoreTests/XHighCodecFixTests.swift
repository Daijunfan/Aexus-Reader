import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import MindMapCore
@testable import MindMapCodec

final class XHighCodecFixTests: XCTestCase {

    private func tempURL(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("xhigh-codec-\(UUID().uuidString).\(ext)")
    }

    private func makeTask(progress: Int, due: String? = nil, assignee: String = "") -> TaskInfo {
        var t = TaskInfo()
        t.progress = progress
        t.due = due
        t.assignee = assignee
        return t
    }

    private func tinyPNGData(width: Int = 32, height: Int = 24) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = ctx.makeImage()!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    // MARK: - 1. Cleared Boundary/Summary/Relationship Styles & branchDash Round-Trip

    func testClearedBoundarySummaryRelationshipStylesAndBranchDashDoNotResurrect() throws {
        var childA = Topic(title: "Alpha")
        childA.style.branchDash = "dashed"
        let childB = Topic(title: "Beta")
        var sheet = Sheet(title: "Styles", root: Topic(title: "Root", children: [childA, childB]))

        var boundary = Boundary(topics: [childA.id, childB.id], title: "Group")
        boundary.shape = "cloud"
        boundary.fillColor = "#EEF4FF"
        boundary.borderColor = "#3B82F6"
        boundary.borderWidth = 2.5
        boundary.lineStyle = "dotted"
        sheet.boundaries = [boundary]

        var summary = Summary(topics: [childA.id, childB.id], title: "Sum")
        summary.braceShape = "round"
        summary.lineColor = "#10B981"
        sheet.summaries = [summary]

        var rel = Relationship(source: childA.id, target: childB.id, title: "Link")
        rel.lineStyle = "solid"
        rel.lineShape = "straight"
        rel.lineWidth = 2.5
        rel.lineColor = "#E64833"
        rel.startArrow = "dot"
        rel.endArrow = "arrow"
        sheet.relationships = [rel]

        let url1 = tempURL("xmind")
        defer { try? FileManager.default.removeItem(at: url1) }
        try MindMapArchive.save(Workbook(sheets: [sheet]), to: url1)

        var loaded = try MindMapArchive.load(url1)
        XCTAssertEqual(loaded.sheets[0].root.children[0].style.branchDash, "dashed")
        XCTAssertEqual(loaded.sheets[0].boundaries[0].shape, "cloud")
        XCTAssertEqual(loaded.sheets[0].boundaries[0].fillColor, "#EEF4FF")
        XCTAssertEqual(loaded.sheets[0].summaries[0].braceShape, "round")
        XCTAssertEqual(loaded.sheets[0].relationships[0].lineShape, "straight")

        // Clear all styled fields to nil and save/reload again
        loaded.sheets[0].root.children[0].style.branchDash = nil
        loaded.sheets[0].boundaries[0].shape = nil
        loaded.sheets[0].boundaries[0].fillColor = nil
        loaded.sheets[0].boundaries[0].borderColor = nil
        loaded.sheets[0].boundaries[0].borderWidth = nil
        loaded.sheets[0].boundaries[0].lineStyle = nil
        loaded.sheets[0].summaries[0].braceShape = nil
        loaded.sheets[0].summaries[0].lineColor = nil
        loaded.sheets[0].relationships[0].lineStyle = nil
        loaded.sheets[0].relationships[0].lineShape = nil
        loaded.sheets[0].relationships[0].lineWidth = nil
        loaded.sheets[0].relationships[0].lineColor = nil
        loaded.sheets[0].relationships[0].startArrow = nil
        loaded.sheets[0].relationships[0].endArrow = nil

        let url2 = tempURL("xmind")
        defer { try? FileManager.default.removeItem(at: url2) }
        try MindMapArchive.save(loaded, to: url2)

        let reloaded = try MindMapArchive.load(url2)
        XCTAssertNil(reloaded.sheets[0].root.children[0].style.branchDash)
        let b = reloaded.sheets[0].boundaries[0]
        XCTAssertNil(b.shape)
        XCTAssertNil(b.fillColor)
        XCTAssertNil(b.borderColor)
        XCTAssertNil(b.borderWidth)
        XCTAssertNil(b.lineStyle)
        let s = reloaded.sheets[0].summaries[0]
        XCTAssertNil(s.braceShape)
        XCTAssertNil(s.lineColor)
        let r = reloaded.sheets[0].relationships[0]
        XCTAssertNil(r.lineStyle)
        XCTAssertNil(r.lineShape)
        XCTAssertNil(r.lineWidth)
        XCTAssertNil(r.lineColor)
        XCTAssertNil(r.startArrow)
        XCTAssertNil(r.endArrow)
    }

    func testBoundaryAndSummaryCanonicalShapesRoundTrip() throws {
        let a = Topic(title: "A")
        var sheet = Sheet(title: "Canon", root: Topic(title: "Root", children: [a]))
        var boundary = Boundary(topics: [a.id], title: "B")
        boundary.shape = "rect"
        sheet.boundaries = [boundary]
        var summary = Summary(topics: [a.id], title: "S")
        summary.braceShape = "angled"
        sheet.summaries = [summary]

        let url = tempURL("xmind")
        defer { try? FileManager.default.removeItem(at: url) }
        try MindMapArchive.save(Workbook(sheets: [sheet]), to: url)

        let loaded = try MindMapArchive.load(url)
        XCTAssertEqual(loaded.sheets[0].boundaries[0].shape, "rectangle")
        XCTAssertEqual(loaded.sheets[0].summaries[0].braceShape, "angled")

        let url2 = tempURL("xmind")
        defer { try? FileManager.default.removeItem(at: url2) }
        try MindMapArchive.save(loaded, to: url2)
        let reloaded = try MindMapArchive.load(url2)
        XCTAssertEqual(reloaded.sheets[0].boundaries[0].shape, "rectangle")
        XCTAssertEqual(reloaded.sheets[0].summaries[0].braceShape, "angled")
    }

    // MARK: - 2. Official Scalar Todo ("checked") & Cleared Task Non-Resurrection

    func testOfficialScalarCheckedTodoAndClearedTaskNeverResurrects() throws {
        let contentJSON = """
        [
          {
            "id": "sheet-1",
            "class": "sheet",
            "title": "Todo Test",
            "rootTopic": {
              "id": "root-1",
              "class": "topic",
              "title": "Root",
              "children": {
                "attached": [
                  {
                    "id": "t-checked",
                    "title": "Scalar Checked",
                    "extensions": [
                      { "provider": "org.xmind.ui.todo", "content": "checked" }
                    ]
                  },
                  {
                    "id": "t-unchecked",
                    "title": "Scalar Unchecked",
                    "extensions": [
                      { "provider": "org.xmind.ui.todo", "content": "unchecked" }
                    ]
                  },
                  {
                    "id": "t-top-todo",
                    "title": "Top Level Todo",
                    "todo": { "status": "done", "due": "2026-11-15" }
                  }
                ]
              }
            }
          }
        ]
        """
        let entries: [String: Data] = [
            "content.json": Data(contentJSON.utf8),
            "manifest.json": Data("{\"file-entries\":{\"content.json\":{}}}".utf8),
            "metadata.json": Data("{}".utf8)
        ]
        let url1 = tempURL("xmind")
        defer { try? FileManager.default.removeItem(at: url1) }
        try ArchiveZIP.save(entries, to: url1)

        var book = try MindMapArchive.load(url1)
        let kids = book.sheets[0].root.children
        XCTAssertEqual(kids[0].task?.progress, 100)
        XCTAssertEqual(kids[1].task?.progress, 0)
        XCTAssertEqual(kids[2].task?.progress, 100)
        XCTAssertEqual(kids[2].task?.due, "2026-11-15")

        // Clear all tasks, save, reload -> must stay nil!
        book.sheets[0].root.children[0].task = nil
        book.sheets[0].root.children[1].task = nil
        book.sheets[0].root.children[2].task = nil

        let url2 = tempURL("xmind")
        defer { try? FileManager.default.removeItem(at: url2) }
        try MindMapArchive.save(book, to: url2)

        let reloaded = try MindMapArchive.load(url2)
        XCTAssertNil(reloaded.sheets[0].root.children[0].task)
        XCTAssertNil(reloaded.sheets[0].root.children[1].task)
        XCTAssertNil(reloaded.sheets[0].root.children[2].task)
    }

    // MARK: - 3. ArchiveNativeBaseline Completeness

    func testArchiveNativeBaselineRebasesExternalNativeEdits() throws {
        var child = Topic(title: "Styled")
        child.style.branchColor = "#111111"
        child.style.branchDash = "solid"
        child.style.textCase = "lowercase"
        child.style.fixedWidth = 180
        let sheet = Sheet(title: "Baseline", root: Topic(title: "Root", children: [child]))

        let url1 = tempURL("xmind")
        defer { try? FileManager.default.removeItem(at: url1) }
        try MindMapArchive.save(Workbook(sheets: [sheet]), to: url1)

        // Simulate external edit in native mind-map changing native style.properties while leaving aexus.style untouched
        var zipEntries = try ArchiveZIP.load(url1)
        let rawContent = try JSONDecoder().decode([JSONValue].self, from: zipEntries["content.json"]!)
        var sheetsJSON = rawContent
        var s0 = sheetsJSON[0].dict!
        var rootObj = s0["rootTopic"]!.dict!
        var childrenObj = rootObj["children"]!.dict!
        var attached = childrenObj["attached"]!.list!
        var c0 = attached[0].dict!
        var styleObj = c0["style"]!.dict!
        var props = styleObj["properties"]!.dict!
        props["line-color"] = .string("#FF0000")
        props["line-pattern"] = .string("dash")
        props["fo:text-transform"] = .string("uppercase")
        props["svg:width"] = .string("260")
        styleObj["properties"] = .object(props)
        c0["style"] = .object(styleObj)
        attached[0] = .object(c0)
        childrenObj["attached"] = .array(attached)
        rootObj["children"] = .object(childrenObj)
        s0["rootTopic"] = .object(rootObj)
        sheetsJSON[0] = .object(s0)
        zipEntries["content.json"] = try JSONEncoder().encode(sheetsJSON)

        let url2 = tempURL("xmind")
        defer { try? FileManager.default.removeItem(at: url2) }
        try ArchiveZIP.save(zipEntries, to: url2)

        let loaded = try MindMapArchive.load(url2)
        let loadedStyle = loaded.sheets[0].root.children[0].style
        XCTAssertEqual(loadedStyle.branchColor, "#FF0000")
        XCTAssertEqual(loadedStyle.branchDash, "dashed")
        XCTAssertEqual(loadedStyle.textCase, "uppercase")
        XCTAssertEqual(loadedStyle.fixedWidth, 260)
    }

    // MARK: - 4. Export Visual Parity (SVG Font, Tasks, Fold Count, Relationships, Legend, Image Placement)

    func testSVGExportVisualParityAndNoAppleSystemUIFont() throws {
        var subDone = Topic(title: "Done Sub")
        subDone.task = makeTask(progress: 100)
        var subTodo = Topic(title: "Todo Sub")
        subTodo.task = makeTask(progress: 25)
        var parentWithTasks = Topic(title: "sprint work", children: [subDone, subTodo])
        parentWithTasks.style.textCase = "uppercase"
        parentWithTasks.style.branchDash = "dashed"
        parentWithTasks.markers = ["priority-1"]

        var folded = Topic(title: "Folded", children: [Topic(title: "F1"), Topic(title: "F2"), Topic(title: "F3")])
        folded.collapsed = true

        var sheet = Sheet(title: "Visual", root: Topic(title: "Center", children: [parentWithTasks, folded]))
        sheet.options.numbering = true
        sheet.numberingStyle = "I.i"
        sheet.globalFont = "Georgia"
        sheet.showLegend = true

        var boundary = Boundary(topics: [parentWithTasks.id], title: "Phase 1")
        boundary.shape = "tension"
        sheet.boundaries = [boundary]

        var summary = Summary(topics: [parentWithTasks.id], title: "Sum Note")
        summary.braceShape = "round"
        var sumStyle = TopicStyle()
        sumStyle.fill = "#FFE4E6"
        summary.topicStyle = sumStyle
        sheet.summaries = [summary]

        var rel = Relationship(source: parentWithTasks.id, target: folded.id, title: "Depends")
        rel.lineShape = "straight"
        sheet.relationships = [rel]

        let svgURL = tempURL("svg")
        defer { try? FileManager.default.removeItem(at: svgURL) }
        try MindMapExport.write(Workbook(sheets: [sheet]), format: "svg", to: svgURL)
        let svg = try String(contentsOf: svgURL, encoding: .utf8)

        // 1. Never emit .AppleSystemUIFont
        XCTAssertFalse(svg.contains(".AppleSystemUIFont"), "SVG must never emit private .AppleSystemUIFont")
        XCTAssertTrue(svg.contains("-apple-system"))
        // 2. Global font honored
        XCTAssertTrue(svg.contains("Georgia"))
        // 3. Numbering style I.i & textCase uppercase honored
        XCTAssertTrue(svg.contains("I  SPRINT WORK"))
        // 4. Fold count badge with count "3"
        XCTAssertTrue(svg.contains("data-structure=\"fold-badge\""))
        XCTAssertTrue(svg.contains(">3</text>"))
        // 5. Inline task checkbox, checkmark, strikethrough, parent rollup "1/2", and NO phantom task-track
        XCTAssertTrue(svg.contains("data-structure=\"task-checkbox\""))
        XCTAssertTrue(svg.contains("data-structure=\"task-checkmark\""))
        XCTAssertTrue(svg.contains("data-structure=\"text-strikethrough\""))
        XCTAssertTrue(svg.contains("data-structure=\"task-meta-pill\""))
        XCTAssertTrue(svg.contains(">1/2</text>"))
        XCTAssertFalse(svg.contains("data-structure=\"task-track\""))
        XCTAssertFalse(svg.contains("data-structure=\"task-progress\""))
        // 6. Filled default arrowhead on relationship
        XCTAssertTrue(svg.contains("data-structure=\"relationship-arrow-end\""))
        XCTAssertFalse(svg.contains("fill=\"none\" stroke=\"#") && svg.contains("relationship-arrow-end") && !svg.contains("fill=\"#"))
        // 7. Summary topicStyle fill honored
        XCTAssertTrue(svg.contains("#FFE4E6"))
        // 8. Marker Legend rendered
        XCTAssertTrue(svg.contains("data-structure=\"marker-legend\""))
        XCTAssertTrue(svg.contains(">Legend</text>"))
        XCTAssertTrue(svg.contains(">Priority 1</text>"))
    }

    func testNonTopImagePlacementDisjointFromTextInSVGExport() throws {
        let png = tinyPNGData(width: 80, height: 60)
        var bottomTopic = Topic(title: "Bottom Image Title")
        bottomTopic.image = png
        bottomTopic.imagePlacement = "bottom"
        var leftTopic = Topic(title: "Left Image Title")
        leftTopic.image = png
        leftTopic.imagePlacement = "left"
        var rightTopic = Topic(title: "Right Image Title")
        rightTopic.image = png
        rightTopic.imagePlacement = "right"

        let sheet = Sheet(title: "Images", root: Topic(title: "Root", children: [bottomTopic, leftTopic, rightTopic]))
        let svgURL = tempURL("svg")
        defer { try? FileManager.default.removeItem(at: svgURL) }
        try MindMapExport.write(Workbook(sheets: [sheet]), format: "svg", to: svgURL)
        let svg = try String(contentsOf: svgURL, encoding: .utf8)

        // Verify all 3 images and titles are present and parse their coordinates to verify non-overlap
        XCTAssertTrue(svg.contains("Bottom Image Title"))
        XCTAssertTrue(svg.contains("Left Image Title"))
        XCTAssertTrue(svg.contains("Right Image Title"))

        let lines = svg.components(separatedBy: "\n")
        func attr(_ name: String, in line: String) -> Double? {
            guard let range = line.range(of: "\(name)=\"") else { return nil }
            let rest = line[range.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { return nil }
            return Double(rest[..<end])
        }
        // For bottom image: text y must be ABOVE image y
        if let idx = lines.firstIndex(where: { $0.contains("Bottom Image Title") }),
           let imgLine = lines[..<idx].last(where: { $0.contains("<image ") }),
           let imgY = attr("y", in: imgLine),
           let textY = attr("y", in: lines[idx]) {
            XCTAssertLessThan(textY, imgY, "Bottom-placed image must sit below title text")
        } else {
            XCTFail("Expected bottom image and title in SVG")
        }
        // For left image: text x must be to the RIGHT of image maxX
        if let idx = lines.firstIndex(where: { $0.contains("Left Image Title") }),
           let imgLine = lines[..<idx].last(where: { $0.contains("<image ") }),
           let imgX = attr("x", in: imgLine), let imgW = attr("width", in: imgLine),
           let textX = attr("x", in: lines[idx]) {
            XCTAssertGreaterThanOrEqual(textX, imgX + imgW, "Left-placed image must sit left of title text")
        } else {
            XCTFail("Expected left image and title in SVG")
        }
        // For right image: text x must be to the LEFT of image x
        if let idx = lines.firstIndex(where: { $0.contains("Right Image Title") }),
           let imgLine = lines[..<idx].last(where: { $0.contains("<image ") }),
           let imgX = attr("x", in: imgLine),
           let textX = attr("x", in: lines[idx]) {
            XCTAssertLessThan(textX, imgX, "Right-placed image must sit right of title text")
        } else {
            XCTFail("Expected right image and title in SVG")
        }
    }

    func testRelationshipExportDoesNotGenerateHorizontalHairpinLoop() throws {
        // Right branch and left branch at nearly identical Y coordinates
        let rightChild = Topic(title: "Right Far Node", children: [Topic(title: "Right Deep Leaf")])
        let leftChild = Topic(title: "Left Far Node", children: [Topic(title: "Left Deep Leaf")])
        var sheet = Sheet(title: "Wide", root: Topic(title: "Central Topic", children: [rightChild, leftChild]))
        let rel = Relationship(source: rightChild.children[0].id, target: leftChild.children[0].id, title: "Cross")
        sheet.relationships = [rel]

        let svgURL = tempURL("svg")
        defer { try? FileManager.default.removeItem(at: svgURL) }
        try MindMapExport.write(Workbook(sheets: [sheet]), format: "svg", to: svgURL)
        let svg = try String(contentsOf: svgURL, encoding: .utf8)

        guard let relLine = svg.components(separatedBy: "\n").first(where: { $0.contains("data-structure=\"relationship\"") }),
              let dStart = relLine.range(of: "d=\"")?.upperBound,
              let dEnd = relLine[dStart...].firstIndex(of: "\"") else {
            return XCTFail("Missing relationship path in SVG")
        }
        let d = String(relLine[dStart..<dEnd])
        // Extract cubic control points: M ax ay C c1x c1y c2x c2y bx by
        let tokens = d.replacingOccurrences(of: "M", with: "")
            .replacingOccurrences(of: "C", with: "")
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { Double($0) }
        XCTAssertEqual(tokens.count, 8, "Expected cubic Bezier with 8 coordinates")
        if tokens.count == 8 {
            let ax = tokens[0], c1x = tokens[2], c2x = tokens[4], bx = tokens[6]
            let maxEndpointX = max(ax, bx)
            let minEndpointX = min(ax, bx)
            // Control points must NOT shoot far beyond the horizontal endpoints (hairpin loop)
            XCTAssertLessThanOrEqual(c1x, maxEndpointX + 40)
            XCTAssertLessThanOrEqual(c2x, maxEndpointX + 40)
            XCTAssertGreaterThanOrEqual(c1x, minEndpointX - 40)
            XCTAssertGreaterThanOrEqual(c2x, minEndpointX - 40)
        }
    }

    // MARK: - 5. HTML, FreeMind, XXE, Markdown, TXT & OPML Interop Fixes

    func testHTMLExportIncludesCentralAndMainTopicMetadata() throws {
        var main = Topic(title: "Main Topic")
        main.link = "https://example.com/main"
        main.labels = ["main-tag"]
        main.task = makeTask(progress: 50, due: "2026-12-01", assignee: "Bob")
        main.equation = "E=mc^2"
        main.callout = "Main callout"

        var root = Topic(title: "Central Topic", children: [main])
        root.link = "https://example.com/root"
        root.labels = ["root-tag"]
        root.task = makeTask(progress: 100)
        root.equation = "a^2+b^2=c^2"
        root.callout = "Root callout"

        let html = ExportTextFormats.html(Workbook(sheets: [Sheet(title: "S1", root: root)]))
        XCTAssertTrue(html.contains("href=\"https://example.com/root\""))
        XCTAssertTrue(html.contains("root-tag"))
        XCTAssertTrue(html.contains("a^2+b^2=c^2"))
        XCTAssertTrue(html.contains("Root callout"))
        XCTAssertTrue(html.contains("href=\"https://example.com/main\""))
        XCTAssertTrue(html.contains("main-tag"))
        XCTAssertTrue(html.contains("E=mc^2"))
        XCTAssertTrue(html.contains("Main callout"))
        XCTAssertTrue(html.contains("@Bob"))
    }

    func testFreeMindExportPreservesRootAttributesAndMultipleSheets() throws {
        var root1 = Topic(title: "Root One", children: [Topic(title: "Child 1")])
        root1.link = "https://example.com/one"
        root1.style.fill = "#FFEEEE"
        root1.style.textColor = "#112233"
        root1.markers = ["priority-1"]

        let root2 = Topic(title: "Root Two", children: [Topic(title: "Sheet Two Child")])
        let book = Workbook(sheets: [
            Sheet(title: "Sheet 1", root: root1),
            Sheet(title: "Sheet 2", root: root2)
        ])

        let mm = ExportTextFormats.freeMind(book)
        XCTAssertTrue(mm.contains("LINK=\"https://example.com/one\""))
        XCTAssertTrue(mm.contains("BACKGROUND_COLOR=\"#FFEEEE\""))
        XCTAssertTrue(mm.contains("COLOR=\"#112233\""))
        XCTAssertTrue(mm.contains("<icon BUILTIN=\"priority-1\"/>"))
        XCTAssertTrue(mm.contains("TEXT=\"Root Two\""))
        XCTAssertTrue(mm.contains("TEXT=\"Sheet Two Child\""))
    }

    func testXXEGuardBlocksExternalEntitiesInOPMLAndFreeMind() throws {
        let opmlXXE = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE opml [<!ENTITY xxe SYSTEM "file:///etc/hosts">]>
        <opml version="2.0"><head><title>Safe</title></head><body>
          <outline text="&xxe;"/>
        </body></opml>
        """
        if let book = try? MindMapArchive.importOPML(Data(opmlXXE.utf8)) {
            XCTAssertFalse(book.sheets[0].root.title.contains("localhost"), "OPML import must not expand external entities")
        }

        let mmXXE = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE map [<!ENTITY xxe SYSTEM "file:///etc/hosts">]>
        <map version="1.0.1"><node TEXT="&xxe;"/></map>
        """
        if let book = try? MindMapArchive.importFreeMind(Data(mmXXE.utf8)) {
            XCTAssertFalse(book.sheets[0].root.title.contains("localhost"), "FreeMind import must not expand external entities")
        }
    }

    func testMarkdownImportMultilineCalloutEscapedBracketsAndNonLinkedLabels() throws {
        let md = """
        # Root

        ## Branch
        > **Callout:** Watch latency
        > Line 2 of callout

        - [API Docs \\[v2\\]](https://example.com/api%28v2%29)
        - Pure Label Topic (alpha, beta)
        """
        let book = MindMapArchive.importMarkdown(md)
        let branch = book.sheets[0].root.children[0]
        XCTAssertEqual(branch.callout, "Watch latency\nLine 2 of callout")
        XCTAssertEqual(branch.notes, "")
        XCTAssertEqual(branch.children.count, 2)
        XCTAssertEqual(branch.children[0].title, "API Docs [v2]")
        XCTAssertEqual(branch.children[0].link, "https://example.com/api%28v2%29")
        XCTAssertEqual(branch.children[1].title, "Pure Label Topic")
        XCTAssertEqual(branch.children[1].labels, ["alpha", "beta"])
    }

    func testPlainTextAndOPMLRoundTripFidelity() throws {
        var child1 = Topic(title: "Task Node")
        child1.task = makeTask(progress: 75)
        child1.link = "https://example.com/task"
        child1.labels = ["p1", "backend"]
        child1.notes = "Line one\nLine two"
        child1.equation = "x^2 + y^2 = z^2"
        child1.callout = "Important note"

        let child2 = Topic(title: "Leaf Node")
        var s1 = Sheet(title: "Comprehensive", root: Topic(title: "Master Map", children: [child1, child2]))
        s1.floating = [Topic(title: "Floating Idea")]

        let s2 = Sheet(title: "Second Sheet", root: Topic(title: "Sheet Two Root", children: [Topic(title: "S2 Child")]))
        let original = Workbook(sheets: [s1, s2])
        let originalTopicCount = original.sheets.reduce(0) { $0 + $1.allTopics.count }

        // Plain Text round-trip: exact sheet count and topic count (zero phantom topics!)
        let txt = ExportTextFormats.plainText(original)
        let fromTxt = MindMapArchive.importPlainText(txt)
        XCTAssertEqual(fromTxt.sheets.count, 2)
        let txtTopicCount = fromTxt.sheets.reduce(0) { $0 + $1.allTopics.count }
        XCTAssertEqual(txtTopicCount, originalTopicCount, "Plain text round-trip must not create phantom child topics")
        let importedTask = fromTxt.sheets[0].root.children[0]
        XCTAssertEqual(importedTask.title, "Task Node")
        XCTAssertEqual(importedTask.link, "https://example.com/task")
        XCTAssertEqual(importedTask.labels, ["p1", "backend"])
        XCTAssertEqual(importedTask.notes, "Line one\nLine two")
        XCTAssertEqual(importedTask.equation, "x^2 + y^2 = z^2")
        XCTAssertEqual(importedTask.callout, "Important note")

        // OPML round-trip: exact sheet count (2) and exact topic count (zero extra wrapper roots!)
        let opml = ExportTextFormats.opml(original)
        let fromOPML = try MindMapArchive.importOPML(Data(opml.utf8))
        XCTAssertEqual(fromOPML.sheets.count, 2)
        let opmlTopicCount = fromOPML.sheets.reduce(0) { $0 + $1.allTopics.count }
        XCTAssertEqual(opmlTopicCount, originalTopicCount, "OPML round-trip must preserve exact sheet & topic hierarchy")
        XCTAssertEqual(fromOPML.sheets[0].title, "Comprehensive")
        XCTAssertEqual(fromOPML.sheets[0].root.title, "Master Map")
        XCTAssertEqual(fromOPML.sheets[0].floating.map(\.title), ["Floating Idea"])
        XCTAssertEqual(fromOPML.sheets[1].title, "Second Sheet")
        XCTAssertEqual(fromOPML.sheets[1].root.title, "Sheet Two Root")
    }
}
