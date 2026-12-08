import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MindMapCore
@testable import MindMapCodec

final class XHighRound2FixTests: XCTestCase {

    // MARK: - Helper: Minimal 160x100 PNG

    private func makeTestPNG(width: Int = 160, height: Int = 100) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "Test", code: 1)
        }
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cg = ctx.makeImage() else { throw NSError(domain: "Test", code: 2) }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "Test", code: 3)
        }
        CGImageDestinationAddImage(dst, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dst))
        return out as Data
    }

    private func exportString(_ book: Workbook, format: String) throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("r2-export-\(UUID().uuidString).\(format)")
        defer { try? FileManager.default.removeItem(at: url) }
        try MindMapExport.write(book, format: format, to: url)
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - 1. Boundary Bottom Envelope Clears Below-Title Task Pills

    func testBoundaryEnvelopeClearsBelowTitleTaskPills() throws {
        var task = TaskInfo()
        task.progress = 50
        task.due = "2026-12-08"
        task.assignee = "Carol"

        var leafWithPill = Topic(title: "Export Parity Audit")
        leafWithPill.task = task

        let plainLeaf = Topic(title: "Plain Sibling")
        let branch = Topic(title: "Engineering Sprint", children: [plainLeaf, leafWithPill])
        let root = Topic(title: "Engineering Delivery", children: [branch])
        var sheet = Sheet(title: "Focus Sheet", root: root)
        sheet.boundaries = [Boundary(topics: [branch.id], title: "Sprint Scope")]

        let layout = MindLayout.compute(sheet)
        let leafFrame = try XCTUnwrap(layout.frames[leafWithPill.id])
        let plainFrame = try XCTUnwrap(layout.frames[plainLeaf.id])

        XCTAssertTrue(AnnotationLayout.hasBelowTitleTaskPills(leafWithPill))
        XCTAssertFalse(AnnotationLayout.hasBelowTitleTaskPills(plainLeaf))
        XCTAssertTrue(AnnotationLayout.hasBelowTitleTaskPills(branch, descendantTaskCount: 1))

        let expandedLeaf = AnnotationLayout.envelopeFrame(for: leafWithPill, frame: leafFrame)
        XCTAssertEqual(expandedLeaf.maxY, leafFrame.maxY + 20, accuracy: 0.01)

        let unexpandedPlain = AnnotationLayout.envelopeFrame(for: plainLeaf, frame: plainFrame)
        XCTAssertEqual(unexpandedPlain.maxY, plainFrame.maxY, accuracy: 0.01)

        let groupEnv = AnnotationLayout.groupEnvelope(for: [branch.id], in: sheet, layout: layout)
        // Pill bottom sits at leafFrame.maxY + 18; envelope maxY must be >= leafFrame.maxY + 20
        XCTAssertGreaterThanOrEqual(groupEnv.maxY, leafFrame.maxY + 20 - 0.01)

        // Verify Export SVG boundary clears the task pill cleanly
        let svg = try exportString(Workbook(sheets: [sheet]), format: "svg")
        XCTAssertTrue(svg.contains("2026-12-08"))
        XCTAssertTrue(svg.contains("@Carol"))
        XCTAssertTrue(svg.contains("data-structure=\"boundary\""))
        let boundaryBox = try XCTUnwrap(firstSVGPathBBox(in: svg, semantic: "boundary"))
        let pillBoxes = allSVGPathBBoxes(in: svg, semantic: "task-meta-pill")
        XCTAssertFalse(pillBoxes.isEmpty)
        for pillBox in pillBoxes {
            XCTAssertGreaterThan(boundaryBox.maxY, pillBox.maxY + 4,
                                 "Boundary bottom \(boundaryBox.maxY) must cleanly clear task pill bottom \(pillBox.maxY)")
        }
    }

    // MARK: - 2. Narrow fixedWidth + Side imagePlacement Title Clearance

    func testNarrowFixedWidthSideImageWithMarkersKeepsTitleVisibleAndCompact() throws {
        let png = try makeTestPNG(width: 160, height: 100)

        var targetMilestone = Topic(title: "Target Milestone")
        targetMilestone.style.fixedWidth = 280
        targetMilestone.image = png
        targetMilestone.imagePlacement = "left"
        targetMilestone.markers = ["priority-1", "task-half", "symbol-star", "flag-red", "symbol-check"]

        var narrowRight = Topic(title: "Narrow Default Fixed Width")
        narrowRight.style.fixedWidth = 220
        narrowRight.image = png
        narrowRight.imagePlacement = "right"
        narrowRight.markers = ["priority-1", "priority-2", "priority-3", "priority-4", "priority-5"]
        var t = TaskInfo(); t.progress = 50
        narrowRight.task = t

        let root = Topic(title: "Root", children: [targetMilestone, narrowRight])
        let sheet = Sheet(title: "Side Image Test", root: root)
        let layout = MindLayout.compute(sheet)

        let tmFrame = try XCTUnwrap(layout.frames[targetMilestone.id])
        XCTAssertEqual(tmFrame.width, 280, accuracy: 1.0)
        // Must NOT stretch into a 350pt vertical balloon!
        XCTAssertLessThan(tmFrame.height, 160, "Target Milestone height should stay compact, got \(tmFrame.height)")

        let tmSplit = targetMilestone.imageAndContentRects(in: tmFrame.insetBy(dx: 8, dy: 8))
        let tmImage = try XCTUnwrap(tmSplit.image)
        // Side image width capped to <= floor(264 * 0.40) = 105pt while preserving 1.6 aspect ratio
        XCTAssertLessThanOrEqual(tmImage.width, 105.01)
        XCTAssertEqual(tmImage.width / tmImage.height, 1.6, accuracy: 0.05)
        XCTAssertFalse(tmImage.intersects(tmSplit.content))
        XCTAssertGreaterThanOrEqual(tmSplit.content.width, 72)

        let nrFrame = try XCTUnwrap(layout.frames[narrowRight.id])
        XCTAssertEqual(nrFrame.width, 220, accuracy: 1.0)
        XCTAssertLessThan(nrFrame.height, 180, "Narrow 220pt topic should stay compact, got \(nrFrame.height)")
        let nrSplit = narrowRight.imageAndContentRects(in: nrFrame.insetBy(dx: 8, dy: 8))
        let nrImage = try XCTUnwrap(nrSplit.image)
        XCTAssertLessThanOrEqual(nrImage.width, 81.01)
        XCTAssertGreaterThanOrEqual(nrSplit.content.width, 72)

        // Export SVG must contain visible title text for BOTH topics and both embedded images!
        let svg = try exportString(Workbook(sheets: [sheet]), format: "svg")
        XCTAssertTrue(svg.contains("Target"), "SVG must contain Target Milestone title text")
        XCTAssertTrue(svg.contains("Milestone"), "SVG must contain Target Milestone title text")
        XCTAssertTrue(svg.contains("Narrow"), "SVG must contain Narrow Default Fixed Width title text")
        XCTAssertTrue(svg.contains("<image "), "SVG must render side images")
    }

    // MARK: - 3. Export Non-Top imagePlacement Equation & Label Disjoint Layout

    func testExportNonTopImagePlacementEquationsAndLabelsDisjointFromImages() throws {
        let png = try makeTestPNG(width: 160, height: 100)

        for placement in ["bottom", "left", "right"] {
            var topic = Topic(title: "Topic \(placement)")
            topic.image = png
            topic.imagePlacement = placement
            topic.equation = "x^2 + y^2 = r^2"
            topic.labels = ["tagA"]

            let sheet = Sheet(title: "Placement \(placement)", root: Topic(title: "Root", children: [topic]))
            let svg = try exportString(Workbook(sheets: [sheet]), format: "svg")

            let imageRect = try XCTUnwrap(firstSVGRect(in: svg, tag: "image"), "Missing <image> for \(placement)")
            let eqBox = try XCTUnwrap(firstSVGPathBBox(in: svg, semantic: "equation"), "Missing equation path for \(placement)")
            let labelBox = try XCTUnwrap(firstSVGPathBBox(in: svg, semantic: "topic-label"), "Missing topic-label path for \(placement)")

            XCTAssertFalse(
                imageRect.intersects(eqBox),
                "imagePlacement=\(placement): image \(imageRect) collided with equation \(eqBox)"
            )
            XCTAssertFalse(
                imageRect.intersects(labelBox),
                "imagePlacement=\(placement): image \(imageRect) collided with label \(labelBox)"
            )
        }
    }

    // MARK: - 4. Export Relationship Arch Clearance Over Task Pills

    func testExportRelationshipArchClearsTaskMetadataPills() throws {
        var blockerTask = TaskInfo()
        blockerTask.progress = 50
        blockerTask.due = "2026-12-01"
        blockerTask.assignee = "Alice"

        var topNode = Topic(title: "Executive Sign-off")
        topNode.task = blockerTask

        let sourceNode = Topic(title: "Verification Suite")
        let targetNode = Topic(title: "Canvas Rendering Engine")

        let root = Topic(title: "Product Launch", children: [topNode, sourceNode, targetNode])
        var sheet = Sheet(title: "Rel Clearance", root: root)
        sheet.relationships = [
            Relationship(source: sourceNode.id, target: targetNode.id, title: "Verifies 1:1")
        ]

        let layout = MindLayout.compute(sheet)
        let topFrame = try XCTUnwrap(layout.frames[topNode.id])
        let pillRect = try XCTUnwrap(AnnotationLayout.taskMetadataPillRect(for: topNode, frame: topFrame))
        XCTAssertEqual(pillRect.minY, topFrame.maxY + 2, accuracy: 0.01)
        XCTAssertEqual(pillRect.height, 18, accuracy: 0.01)

        let svg = try exportString(Workbook(sheets: [sheet]), format: "svg")
        XCTAssertTrue(svg.contains("Verifies 1:1"))
        XCTAssertTrue(svg.contains("data-structure=\"relationship\""))
        XCTAssertTrue(svg.contains("2026-12-01"))
        XCTAssertTrue(svg.contains("@Alice"))
    }

    // MARK: - 5. Plain Text .txt Sheet Title Underline vs Divider Collision

    func testPlainTextLongSheetTitlesRoundTripWithoutPhantomSheets() throws {
        let sheet1 = Sheet(
            title: "Product Roadmap Q4 2026",
            root: Topic(title: "Launch Plan", children: [Topic(title: "Alpha"), Topic(title: "Beta")])
        )
        let sheet2 = Sheet(
            title: "Engineering Architecture Review and Release Checklist",
            root: Topic(title: "Systems", children: [Topic(title: "API"), Topic(title: "Storage")])
        )
        let book = Workbook(sheets: [sheet1, sheet2])

        let txt = try exportString(book, format: "txt")
        let txtData = Data(txt.utf8)

        // Export must underline sheet titles with `-`, keeping `===` exclusively for the sheet divider
        XCTAssertTrue(txt.contains("Product Roadmap Q4 2026\n-----------------------\n"))
        XCTAssertTrue(txt.contains("Engineering Architecture Review and Release Checklist\n----------------------------------------\n"))
        XCTAssertTrue(txt.contains("\n========================================\n\n"))

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("r2-long-titles-\(UUID().uuidString).txt")
        try txtData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let imported = try MindMapArchive.importFile(url: tempURL)
        XCTAssertEqual(imported.sheets.count, 2, "Must round-trip 2 sheets with zero phantom shell sheets")
        XCTAssertEqual(imported.sheets[0].title, "Product Roadmap Q4 2026")
        XCTAssertEqual(imported.sheets[0].root.title, "Launch Plan")
        XCTAssertEqual(imported.sheets[0].root.children.map(\.title), ["Alpha", "Beta"])
        XCTAssertEqual(imported.sheets[1].title, "Engineering Architecture Review and Release Checklist")
        XCTAssertEqual(imported.sheets[1].root.title, "Systems")
        XCTAssertEqual(imported.sheets[1].root.children.map(\.title), ["API", "Storage"])
    }

    func testPlainTextLegacyEqualsUnderlineImportsCleanlyWithoutSplitting() throws {
        let legacyTXT = """
        Product Roadmap Q4 2026
        =======================

        Launch Plan
        \tAlpha
        \tBeta

        ========================================

        Engineering Architecture Review and Release Checklist
        ========================================

        Systems
        \tAPI
        """
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("r2-legacy-titles-\(UUID().uuidString).txt")
        try legacyTXT.data(using: .utf8)!.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let imported = try MindMapArchive.importFile(url: tempURL)
        XCTAssertEqual(imported.sheets.count, 2, "Legacy === title underlines must NOT split into phantom sheets")
        XCTAssertEqual(imported.sheets[0].title, "Product Roadmap Q4 2026")
        XCTAssertEqual(imported.sheets[0].root.title, "Launch Plan")
        XCTAssertEqual(imported.sheets[1].title, "Engineering Architecture Review and Release Checklist")
        XCTAssertEqual(imported.sheets[1].root.title, "Systems")
    }

    // MARK: - SVG Geometry Inspection Helpers

    private func firstSVGRect(in svg: String, tag: String) -> CGRect? {
        let pattern = "<\(tag)\\b[^>]*?x=\"([0-9.\\-]+)\"[^>]*?y=\"([0-9.\\-]+)\"[^>]*?width=\"([0-9.\\-]+)\"[^>]*?height=\"([0-9.\\-]+)\""
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: svg, range: NSRange(svg.startIndex..., in: svg)),
              match.numberOfRanges == 5 else { return nil }
        func num(_ i: Int) -> CGFloat? {
            guard let range = Range(match.range(at: i), in: svg), let v = Double(svg[range]) else { return nil }
            return CGFloat(v)
        }
        guard let x = num(1), let y = num(2), let w = num(3), let h = num(4) else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func firstSVGPathBBox(in svg: String, semantic: String) -> CGRect? {
        allSVGPathBBoxes(in: svg, semantic: semantic).first
    }

    private func allSVGPathBBoxes(in svg: String, semantic: String) -> [CGRect] {
        let pattern = "<path[^>]*?data-structure=\"\(semantic)\"[^>]*?d=\"([^\"]+)\""
        let altPattern = "<path[^>]*?d=\"([^\"]+)\"[^>]*?data-structure=\"\(semantic)\""
        var dStrings: [String] = []
        for p in [pattern, altPattern] {
            if let regex = try? NSRegularExpression(pattern: p) {
                for match in regex.matches(in: svg, range: NSRange(svg.startIndex..., in: svg)) {
                    if let range = Range(match.range(at: 1), in: svg) {
                        dStrings.append(String(svg[range]))
                    }
                }
            }
        }
        let numRegex = try? NSRegularExpression(pattern: "-?[0-9]+(?:\\.[0-9]+)?")
        var boxes: [CGRect] = []
        for d in dStrings {
            let matches = numRegex?.matches(in: d, range: NSRange(d.startIndex..., in: d)) ?? []
            var nums: [CGFloat] = []
            for m in matches {
                if let r = Range(m.range, in: d), let v = Double(d[r]) {
                    nums.append(CGFloat(v))
                }
            }
            guard nums.count >= 2 else { continue }
            var minX = CGFloat.infinity, minY = CGFloat.infinity
            var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
            var i = 0
            while i + 1 < nums.count {
                let x = nums[i], y = nums[i + 1]
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
                i += 2
            }
            if minX.isFinite, minY.isFinite, maxX > minX, maxY > minY {
                boxes.append(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
            }
        }
        return boxes
    }
}
