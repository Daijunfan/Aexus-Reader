import XCTest
import AppKit
import Foundation
import CoreGraphics
import ImageIO
@testable import MindMapCore
@testable import MindMapCodec
@testable import MindMapUI

final class MindCodeDSLTests: XCTestCase {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-mindcodedsl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Language Detection & Examples

    func testLanguageDetection() {
        XCTAssertEqual(MindCodeDSL.detectLanguage("# Hello\n- World"), .markdown)
        XCTAssertEqual(MindCodeDSL.detectLanguage("mindmap\n  root((Central))"), .mermaid)
        XCTAssertEqual(MindCodeDSL.detectLanguage("%% theme: ocean\nmindmap\n  root((Central))"), .mermaid)
        XCTAssertEqual(MindCodeDSL.detectLanguage("```mermaid\nmindmap\n  root((Central))\n```"), .mermaid)
        XCTAssertEqual(MindCodeDSL.detectLanguage("   \n```MERMAID\n  mindmap\n    Root\n```"), .mermaid)
        XCTAssertEqual(MindCodeDSL.detectLanguage("---\ntheme: aurora\n---\n# Title"), .markdown)
        XCTAssertEqual(MindCodeLanguage.markdown.displayLabel, "Markdown")
        XCTAssertEqual(MindCodeLanguage.markdown.fileExtension, "md")
        XCTAssertEqual(MindCodeLanguage.mermaid.displayLabel, "Mermaid")
        XCTAssertEqual(MindCodeLanguage.mermaid.fileExtension, "mmd")
    }

    func testBuiltInExamplesParseCleanlyInBothLanguages() {
        XCTAssertEqual(MindCodeDSL.examples.count, 6)
        let expectedTitles = [
            "Product Roadmap",
            "System Architecture",
            "Study Notes",
            "Org Chart",
            "Fishbone Analysis",
            "Project Timeline"
        ]
        XCTAssertEqual(MindCodeDSL.examples.map(\.title), expectedTitles)

        for example in MindCodeDSL.examples {
            let md = MindCodeDSL.parse(example.markdown, language: .markdown)
            XCTAssertTrue(md.diagnostics.allSatisfy { !$0.isError }, "\(example.title) MD errors: \(md.diagnostics)")
            XCTAssertGreaterThanOrEqual(md.topicCount, 5, "\(example.title) MD should have rich topics")

            let mmd = MindCodeDSL.parse(example.mermaid, language: .mermaid)
            XCTAssertTrue(mmd.diagnostics.allSatisfy { !$0.isError }, "\(example.title) Mermaid errors: \(mmd.diagnostics)")
            XCTAssertGreaterThanOrEqual(mmd.topicCount, 5, "\(example.title) Mermaid should have rich topics")
        }

        let orgParsed = MindCodeDSL.parse(MindCodeDSL.examples[3].markdown)
        XCTAssertEqual(orgParsed.sheet.skeleton, .organization)
        let fishboneParsed = MindCodeDSL.parse(MindCodeDSL.examples[4].markdown)
        XCTAssertEqual(fishboneParsed.sheet.skeleton, .fishboneRight)
        let timelineParsed = MindCodeDSL.parse(MindCodeDSL.examples[5].markdown)
        XCTAssertEqual(timelineParsed.sheet.skeleton, .timelineHorizontal)
    }

    // MARK: - Markdown Frontmatter & Alias Resolution

    func testMarkdownFrontmatterThemesSkeletonsAndDiagnostics() {
        let md = """
        ---
        title: Launch Map
        theme: Night Neon
        skeleton: fishbone-left
        rainbow: false
        tapered: false
        compact: true
        numbering: roman
        ---
        # Core Launch
        ## Phase 1
        - Item A
        """
        let parsed = MindCodeDSL.parse(md)
        XCTAssertEqual(parsed.language, .markdown)
        XCTAssertTrue(parsed.diagnostics.isEmpty)
        XCTAssertTrue(parsed.hasExplicitTheme)
        XCTAssertTrue(parsed.hasExplicitSkeleton)
        XCTAssertTrue(parsed.hasExplicitRainbow)
        XCTAssertTrue(parsed.hasExplicitTapered)
        XCTAssertTrue(parsed.hasExplicitCompact)
        XCTAssertTrue(parsed.hasExplicitNumbering)
        XCTAssertEqual(parsed.sheet.title, "Launch Map")
        XCTAssertEqual(parsed.sheet.theme, "neon")
        XCTAssertEqual(parsed.sheet.skeleton, .fishboneLeft)
        XCTAssertFalse(parsed.sheet.options.rainbow)
        XCTAssertFalse(parsed.sheet.taperedDefault)
        XCTAssertTrue(parsed.sheet.options.compact)
        XCTAssertTrue(parsed.sheet.options.numbering)
        XCTAssertEqual(parsed.sheet.numberingStyle, "I.i")

        // Verify all 15 ThemePalette names resolve case-insensitively
        for palette in ThemePalette.all {
            XCTAssertEqual(MindCodeDSL.resolveTheme(palette.name.uppercased())?.id, palette.id)
            XCTAssertEqual(MindCodeDSL.resolveTheme(palette.id.uppercased())?.id, palette.id)
        }

        // Verify friendly skeleton aliases
        let aliasChecks: [(String, Skeleton)] = [
            ("mindmap", .mindmap), ("clockwise", .clockwise), ("counterclockwise", .counterclockwise),
            ("logic", .logic), ("logic-left", .logicLeft), ("brace", .bracket), ("brace-left", .bracketLeft),
            ("org", .organization), ("org-up", .organizationUp), ("tree", .tree), ("tree-left", .treeLeft),
            ("timeline", .timelineHorizontal), ("timeline-v", .timelineVertical),
            ("fishbone", .fishboneRight), ("fishbone-left", .fishboneLeft),
            ("treetable", .treeTable), ("matrix", .matrix), ("matrix-cols", .matrixColumn)
        ]
        for (alias, expected) in aliasChecks {
            XCTAssertEqual(MindCodeDSL.resolveSkeleton(alias), expected, "Alias \(alias) failed")
        }

        // Unknown theme / skeleton emit non-blocking warnings with exact line numbers
        let badFM = """
        ---
        theme: non-existent-theme
        skeleton: impossible-layout
        ---
        # Still Valid
        """
        let badParsed = MindCodeDSL.parse(badFM)
        XCTAssertEqual(badParsed.sheet.root.title, "Still Valid")
        XCTAssertEqual(badParsed.diagnostics.count, 2)
        XCTAssertEqual(badParsed.diagnostics[0].line, 2)
        XCTAssertFalse(badParsed.diagnostics[0].isError)
        XCTAssertEqual(badParsed.diagnostics[1].line, 3)
        XCTAssertFalse(badParsed.diagnostics[1].isError)
    }

    func testMarkdownRichMetadataIndentationAndMultiSheet() {
        let md = """
        # Master Plan
        > Top level note.

        ## Engineering
        > [!NOTE] Keep latency under 16ms.
        - [x] [Parser Engine](https://example.com/parser) [P1] (core, swift) due:2026-12-01 @Alice
          > Supports live typing.
          $$
          O(n)
          $$
        - [ ] Canvas Sync [P2] #perf (2026-12-15, @Bob)
            - Four-space nested child
        \t\t- Tab nested grandchild
        1. Numbered item
          Callout: Watch memory footprint

        ---

        # Second Sheet
        ## Beta
        - Single line equation
          $$E = mc^2$$
        """
        let parsed = MindCodeDSL.parse(md)
        XCTAssertEqual(parsed.sheets.count, 2)
        let s1 = parsed.sheets[0]
        XCTAssertEqual(s1.root.title, "Master Plan")
        XCTAssertEqual(s1.root.notes, "Top level note.")
        XCTAssertEqual(s1.root.children.count, 1)

        let eng = s1.root.children[0]
        XCTAssertEqual(eng.title, "Engineering")
        XCTAssertEqual(eng.callout, "Keep latency under 16ms.")
        XCTAssertEqual(eng.children.count, 3)

        let parserTopic = eng.children[0]
        XCTAssertEqual(parserTopic.title, "Parser Engine")
        XCTAssertEqual(parserTopic.link, "https://example.com/parser")
        XCTAssertEqual(parserTopic.markers, ["priority-1"])
        XCTAssertEqual(parserTopic.labels, ["core", "swift"])
        XCTAssertEqual(parserTopic.task?.progress, 100)
        XCTAssertEqual(parserTopic.task?.due, "2026-12-01")
        XCTAssertEqual(parserTopic.task?.assignee, "Alice")
        XCTAssertEqual(parserTopic.notes, "Supports live typing.")
        XCTAssertEqual(parserTopic.equation, "O(n)")

        let syncTopic = eng.children[1]
        XCTAssertEqual(syncTopic.title, "Canvas Sync")
        XCTAssertEqual(syncTopic.markers, ["priority-2"])
        XCTAssertEqual(syncTopic.labels, ["perf"])
        XCTAssertEqual(syncTopic.task?.progress, 0)
        XCTAssertEqual(syncTopic.task?.due, "2026-12-15")
        XCTAssertEqual(syncTopic.task?.assignee, "Bob")
        XCTAssertEqual(syncTopic.children.count, 1)
        XCTAssertEqual(syncTopic.children[0].title, "Four-space nested child")
        XCTAssertEqual(syncTopic.children[0].children.count, 1)
        XCTAssertEqual(syncTopic.children[0].children[0].title, "Tab nested grandchild")

        let numbered = eng.children[2]
        XCTAssertEqual(numbered.title, "Numbered item")
        XCTAssertEqual(numbered.callout, "Watch memory footprint")

        let s2 = parsed.sheets[1]
        XCTAssertEqual(s2.title, "Second Sheet")
        XCTAssertEqual(s2.root.title, "Second Sheet")
        XCTAssertEqual(s2.root.children[0].children[0].equation, "E = mc^2")
    }

    func testResilientLiveTypingAndBaseSheetPreservation() {
        var base = Sheet(title: "Existing", root: Topic(title: "Existing"))
        base.theme = "midnight"
        base.skeleton = .logic
        base.options.rainbow = false
        base.taperedDefault = false
        base.options.compact = true
        base.options.numbering = true
        base.numberingStyle = "A.a"

        // Partial typing with unclosed frontmatter and empty heading/bullet
        let partial = """
        ---
        title: Draft
        # Live Root
        ## 
        - 
        - Real Child
        """
        let parsed = MindCodeDSL.parse(partial, language: .markdown, baseSheet: base)
        XCTAssertEqual(parsed.sheet.root.title, "Live Root")
        XCTAssertEqual(parsed.sheet.root.children.map(\.title), ["Real Child"])
        XCTAssertFalse(parsed.hasExplicitTheme)
        XCTAssertFalse(parsed.hasExplicitSkeleton)
        XCTAssertEqual(parsed.sheet.theme, "midnight")
        XCTAssertEqual(parsed.sheet.skeleton, .logic)
        XCTAssertFalse(parsed.sheet.options.rainbow)
        XCTAssertFalse(parsed.sheet.taperedDefault)
        XCTAssertTrue(parsed.sheet.options.compact)
        XCTAssertTrue(parsed.sheet.options.numbering)
        XCTAssertEqual(parsed.sheet.numberingStyle, "A.a")
        XCTAssertTrue(parsed.diagnostics.allSatisfy { !$0.isError })
        XCTAssertFalse(parsed.diagnostics.isEmpty)

        // Empty input never crashes or produces empty sheet
        let empty = MindCodeDSL.parse("   \n\n  ", language: .markdown, baseSheet: base)
        XCTAssertEqual(empty.sheet.root.title, "Existing")
        XCTAssertEqual(empty.topicCount, 1)
    }

    // MARK: - Mermaid Mindmap Parsing & Roundtrip

    func testMermaidShapesFencesDirectivesIconsAndRoundtrip() {
        let mmd = """
        ```mermaid
        %% theme: ocean
        %% skeleton: org
        %% rainbow: false
        %% tapered: false
        mindmap
          root((Architecture))
            id1[Compute]
              ::icon(fa fa-star)
              (Workers)
            id2))Cloud Storage((
              {{Vector DB}}
            Plain Node
        ```
        """
        let parsed = MindCodeDSL.parse(mmd)
        XCTAssertEqual(parsed.language, .mermaid)
        XCTAssertTrue(parsed.diagnostics.isEmpty)
        XCTAssertEqual(parsed.sheet.theme, "ocean")
        XCTAssertEqual(parsed.sheet.skeleton, .organization)
        XCTAssertFalse(parsed.sheet.options.rainbow)
        XCTAssertFalse(parsed.sheet.taperedDefault)

        let root = parsed.sheet.root
        XCTAssertEqual(root.title, "Architecture")
        XCTAssertEqual(root.style.shape, "ellipse")
        XCTAssertEqual(root.children.count, 3)

        XCTAssertEqual(root.children[0].title, "Compute")
        XCTAssertEqual(root.children[0].style.shape, "rectangle")
        XCTAssertEqual(root.children[0].markers, ["star-yellow"])
        XCTAssertEqual(root.children[0].children[0].title, "Workers")
        XCTAssertEqual(root.children[0].children[0].style.shape, "rounded")

        XCTAssertEqual(root.children[1].title, "Cloud Storage")
        XCTAssertEqual(root.children[1].style.shape, "cloud")
        XCTAssertEqual(root.children[1].children[0].title, "Vector DB")
        XCTAssertEqual(root.children[1].children[0].style.shape, "hexagon")

        XCTAssertEqual(root.children[2].title, "Plain Node")

        // Roundtrip serialize -> parse
        let serialized = MindCodeDSL.serialize(parsed.sheet, language: .mermaid, includeFrontmatter: true)
        let reparsed = MindCodeDSL.parse(serialized, language: .mermaid)
        XCTAssertEqual(reparsed.sheet.theme, "ocean")
        XCTAssertEqual(reparsed.sheet.skeleton, .organization)
        XCTAssertEqual(reparsed.sheet.root.title, "Architecture")
        XCTAssertEqual(reparsed.sheet.root.children.map(\.title), ["Compute", "Cloud Storage", "Plain Node"])
        XCTAssertEqual(reparsed.sheet.root.children[0].style.shape, "rectangle")
        XCTAssertEqual(reparsed.sheet.root.children[1].style.shape, "cloud")
        XCTAssertEqual(reparsed.sheet.root.children[1].children[0].style.shape, "hexagon")
    }

    func testMarkdownRoundtripAndBranchSerialize() {
        var child = Topic(title: "Ship SDK")
        child.link = "https://example.com/sdk"
        child.labels = ["release", "p0"]
        child.markers = ["priority-1"]
        var task = TaskInfo()
        task.progress = 80
        task.due = "2026-12-20"
        task.assignee = "Alice"
        child.task = task
        child.notes = "Check macOS 14 compatibility."
        child.equation = "a^2 + b^2 = c^2"
        child.callout = "Freeze API on Friday"

        var sheet = Sheet(title: "Release", root: Topic(title: "Release", children: [Topic(title: "Engineering", children: [child])]))
        sheet.theme = "forest"
        sheet.skeleton = .logic
        sheet.options.compact = true

        let md = MindCodeDSL.serialize(sheet, language: .markdown, includeFrontmatter: true)
        let reparsed = MindCodeDSL.parse(md, language: .markdown)
        XCTAssertEqual(reparsed.sheet.theme, "forest")
        XCTAssertEqual(reparsed.sheet.skeleton, .logic)
        XCTAssertTrue(reparsed.sheet.options.compact)

        let reChild = reparsed.sheet.root.children[0].children[0]
        XCTAssertEqual(reChild.title, "Ship SDK")
        XCTAssertEqual(reChild.link, "https://example.com/sdk")
        XCTAssertEqual(reChild.labels, ["release", "p0"])
        XCTAssertEqual(reChild.markers, ["priority-1"])
        XCTAssertEqual(reChild.task?.progress, 80)
        XCTAssertEqual(reChild.task?.due, "2026-12-20")
        XCTAssertEqual(reChild.task?.assignee, "Alice")
        XCTAssertEqual(reChild.notes, "Check macOS 14 compatibility.")
        XCTAssertEqual(reChild.equation, "a^2 + b^2 = c^2")
        XCTAssertEqual(reChild.callout, "Freeze API on Friday")

        let branchMD = MindCodeDSL.serializeBranch(child, language: .markdown)
        XCTAssertTrue(branchMD.hasPrefix("# [Ship SDK](https://example.com/sdk)"))
    }

    // MARK: - parseSubtrees

    func testParseSubtreesDetectsStructuredAndIgnoresPlainText() {
        XCTAssertNil(MindCodeDSL.parseSubtrees("Just a normal sentence"))
        XCTAssertNil(MindCodeDSL.parseSubtrees("   "))
        XCTAssertNil(MindCodeDSL.parseSubtrees("Line one\nLine two"))

        let bullets = """
        - Alpha
          - Alpha 1
        - Beta
        """
        let bulletTopics = MindCodeDSL.parseSubtrees(bullets)
        XCTAssertEqual(bulletTopics?.count, 2)
        XCTAssertEqual(bulletTopics?[0].title, "Alpha")
        XCTAssertEqual(bulletTopics?[0].children.map(\.title), ["Alpha 1"])
        XCTAssertEqual(bulletTopics?[1].title, "Beta")

        let mermaid = """
        mindmap
          root((Ideas))
            Idea A
            Idea B
        """
        let mermaidTopics = MindCodeDSL.parseSubtrees(mermaid)
        XCTAssertEqual(mermaidTopics?.count, 1)
        XCTAssertEqual(mermaidTopics?[0].title, "Ideas")
        XCTAssertEqual(mermaidTopics?[0].children.map(\.title), ["Idea A", "Idea B"])
    }

    // MARK: - Store Live Code Sync & Smart Paste

    @MainActor
    func testStoreApplyLiveCodeSheetPreservesUUIDsSettingsAndSingleUndo() {
        let childA = Topic(title: "Alpha", children: [Topic(title: "A1")])
        let childB = Topic(title: "Beta")
        var sheet = Sheet(title: "Live", root: Topic(title: "Root", children: [childA, childB]))
        sheet.theme = "ocean"
        sheet.skeleton = .logic
        sheet.options.rainbow = false
        sheet.taperedDefault = false
        sheet.boundaries = [Boundary(topics: [childA.id], title: "KeepMe")]
        sheet.relationships = [Relationship(source: childA.id, target: childB.id, title: "Rel")]

        let store = MindStore(workbook: Workbook(sheets: [sheet]))
        let originalRootID = store.sheet.root.id
        let originalAlphaID = childA.id
        let originalA1ID = childA.children[0].id
        let originalBetaID = childB.id
        store.selection = [originalAlphaID]

        // Live edit: rename Beta -> Beta Renamed, add Gamma, keep Alpha/A1
        let parsed = MindCodeDSL.parse("""
        # Root
        ## Alpha
        - A1
        ## Beta Renamed
        ## Gamma
        """)
        store.applyLiveCodeSheet(
            parsed.sheet,
            preserveTheme: !parsed.hasExplicitTheme,
            preserveSkeleton: !parsed.hasExplicitSkeleton,
            preserveRainbow: !parsed.hasExplicitRainbow,
            preserveTapered: !parsed.hasExplicitTapered,
            preserveCompact: !parsed.hasExplicitCompact,
            preserveNumbering: !parsed.hasExplicitNumbering,
            recordUndo: true
        )

        XCTAssertEqual(store.sheet.root.id, originalRootID)
        XCTAssertEqual(store.sheet.root.children[0].id, originalAlphaID)
        XCTAssertEqual(store.sheet.root.children[0].children[0].id, originalA1ID)
        // Positional fallback keeps Beta's UUID even when renamed in-place!
        XCTAssertEqual(store.sheet.root.children[1].id, originalBetaID)
        XCTAssertEqual(store.sheet.root.children[1].title, "Beta Renamed")
        XCTAssertEqual(store.sheet.root.children[2].title, "Gamma")
        // Non-overridden settings & surviving annotations preserved!
        XCTAssertEqual(store.sheet.theme, "ocean")
        XCTAssertEqual(store.sheet.skeleton, .logic)
        XCTAssertFalse(store.sheet.options.rainbow)
        XCTAssertFalse(store.sheet.taperedDefault)
        XCTAssertEqual(store.sheet.boundaries.count, 1)
        XCTAssertEqual(store.sheet.relationships.count, 1)
        XCTAssertEqual(store.selection, [originalAlphaID])

        // Single-step Undo restores exact previous state
        XCTAssertTrue(store.canUndo)
        store.undo()
        XCTAssertEqual(store.sheet.root.children.map(\.title), ["Alpha", "Beta"])
        XCTAssertFalse(store.canUndo)
    }

    @MainActor
    func testStorePasteTopicsSingleUndo() {
        var parent = Topic(title: "Target")
        parent.collapsed = true
        let sheet = Sheet(title: "Paste", root: Topic(title: "Root", children: [parent]))
        let store = MindStore(workbook: Workbook(sheets: [sheet]))
        store.selection = [parent.id]

        let subtrees = MindCodeDSL.parseSubtrees("- One\n  - One-A\n- Two")!
        let inserted = store.pasteTopics(subtrees)
        XCTAssertEqual(inserted.count, 2)
        let updatedParent = store.sheet.find(parent.id)!
        XCTAssertFalse(updatedParent.collapsed)
        XCTAssertEqual(updatedParent.children.map(\.title), ["One", "Two"])
        XCTAssertEqual(updatedParent.children[0].children.map(\.title), ["One-A"])
        XCTAssertEqual(store.selection, Set(inserted))

        store.undo()
        XCTAssertEqual(store.sheet.find(parent.id)?.children.count, 0)
    }

    // MARK: - In-Memory PNG / SVG Export & Mermaid File Import

    func testInMemoryPNGDataAndSVGStringAndMermaidImport() throws {
        let parsed = MindCodeDSL.parse(MindCodeDSL.examples[0].markdown)
        let book = Workbook(sheets: parsed.sheets)

        let png1x = try MindMapExport.pngData(for: book, scale: 1.0, transparent: false)
        let png2x = try MindMapExport.pngData(for: book, scale: 2.0, transparent: true)
        XCTAssertGreaterThan(png1x.count, 500)
        XCTAssertGreaterThan(png2x.count, png1x.count)

        let src1 = try XCTUnwrap(CGImageSourceCreateWithData(png1x as CFData, nil))
        let img1 = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src1, 0, nil))
        let src2 = try XCTUnwrap(CGImageSourceCreateWithData(png2x as CFData, nil))
        let img2 = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src2, 0, nil))
        XCTAssertGreaterThan(img2.width, img1.width)

        let svg = try MindMapExport.svgString(for: book, transparent: false)
        XCTAssertTrue(svg.contains("<svg "))
        XCTAssertTrue(svg.contains("Q4 Product Roadmap"))

        // Import .mmd via MindMapArchive.importFile(url:)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mmdURL = dir.appendingPathComponent("diagram.mmd")
        try MindCodeDSL.examples[1].mermaid.write(to: mmdURL, atomically: true, encoding: .utf8)
        let imported = try MindMapArchive.importFile(url: mmdURL)
        XCTAssertEqual(imported.sheets.count, 1)
        XCTAssertEqual(imported.sheets[0].root.title, "Distributed Sync Architecture")
        XCTAssertEqual(imported.sheets[0].skeleton, .logic)
    }

    // MARK: - CLI `render` End-to-End Test

    func testCLIRenderCommandFileAndStdin() throws {
        let cliBinary = ProcessInfo.processInfo.environment["AEXUS_MIND_CLI_BIN"].map { URL(fileURLWithPath: $0) }
            ?? Bundle(for: MindCodeDSLTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("aexus-mind")
        guard FileManager.default.isExecutableFile(atPath: cliBinary.path) else {
            throw XCTSkip("CLI binary not built at \(cliBinary.path)")
        }

        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdFile = dir.appendingPathComponent("input.md")
        try MindCodeDSL.examples[0].markdown.write(to: mdFile, atomically: true, encoding: .utf8)

        let pngOut = dir.appendingPathComponent("out.png")
        let svgOut = dir.appendingPathComponent("out.svg")
        let xmindOut = dir.appendingPathComponent("out.xmind")

        func runCLI(_ args: [String], stdinData: Data? = nil) throws -> (status: Int32, stdout: String, stderr: String) {
            let proc = Process()
            proc.executableURL = cliBinary
            proc.arguments = args
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            if let stdinData {
                let inPipe = Pipe()
                proc.standardInput = inPipe
                try proc.run()
                inPipe.fileHandleForWriting.write(stdinData)
                try inPipe.fileHandleForWriting.close()
            } else {
                try proc.run()
            }
            proc.waitUntilExit()
            let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (proc.terminationStatus, out, err)
        }

        // 1. Render Markdown file -> PNG with --theme, --skeleton, --scale, --json
        let r1 = try runCLI([
            "render", mdFile.path,
            "--output", pngOut.path,
            "--theme", "ocean",
            "--skeleton", "logic",
            "--scale", "2",
            "--json"
        ])
        XCTAssertEqual(r1.status, 0, "stderr: \(r1.stderr)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pngOut.path))
        let json1 = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r1.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(json1["ok"] as? Bool, true)
        XCTAssertEqual(json1["format"] as? String, "png")
        XCTAssertEqual(json1["language"] as? String, "markdown")

        // 2. Render Mermaid from stdin (`-`) -> SVG
        let r2 = try runCLI(
            ["render", "-", "--output", svgOut.path, "--transparent", "--json"],
            stdinData: Data(MindCodeDSL.examples[3].mermaid.utf8)
        )
        XCTAssertEqual(r2.status, 0, "stderr: \(r2.stderr)")
        let svgContent = try String(contentsOf: svgOut, encoding: .utf8)
        XCTAssertTrue(svgContent.contains("<svg "))
        XCTAssertTrue(svgContent.contains("Engineering Organization"))

        // 3. Render Markdown -> .xmind archive
        let r3 = try runCLI(["render", mdFile.path, "--output", xmindOut.path, "--force"])
        XCTAssertEqual(r3.status, 0, "stderr: \(r3.stderr)")
        let loaded = try MindMapArchive.load(xmindOut)
        XCTAssertEqual(loaded.sheets[0].root.title, "Q4 Product Roadmap")

        // 4. (#16) Unsupported --copy format fails BEFORE creating output file
        let badPdfOut = dir.appendingPathComponent("should_not_exist.pdf")
        let r4 = try runCLI(["render", mdFile.path, "--output", badPdfOut.path, "--copy"])
        XCTAssertNotEqual(r4.status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: badPdfOut.path), "Output file must not be created when --copy format is unsupported")

        // 5. (#17) Default SVG scale is 1.0 (width/height match viewBox)
        let vecSvgOut = dir.appendingPathComponent("vec.svg")
        let r5 = try runCLI(["render", mdFile.path, "--output", vecSvgOut.path])
        XCTAssertEqual(r5.status, 0, "stderr: \(r5.stderr)")
        let vecSvg = try String(contentsOf: vecSvgOut, encoding: .utf8)
        if let vbRange = vecSvg.range(of: #"viewBox="0 0 ([0-9.]+) ([0-9.]+)""#, options: .regularExpression) {
            let vbMatch = String(vecSvg[vbRange])
            let nums = vbMatch.split(separator: " ").compactMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "\""))) }
            if nums.count >= 4 {
                XCTAssertTrue(vecSvg.contains("width=\"\(nums[2])\"") || vecSvg.contains("width=\"\(String(format: "%.1f", nums[2]))\""), "Expected 1x SVG width matching viewBox in: \(vecSvg.prefix(240))")
            }
        } else {
            XCTFail("Expected viewBox in SVG output")
        }

        // 6. (#18) Reject extra positional arguments when --stdin is passed with --output
        let extraOut = dir.appendingPathComponent("extra.png")
        let r6 = try runCLI(
            ["render", "--stdin", mdFile.path, "--output", extraOut.path],
            stdinData: Data("# Root\n".utf8)
        )
        XCTAssertNotEqual(r6.status, 0, "Expected error for extra positional argument with --stdin and --output")
        XCTAssertTrue(r6.stderr.contains("Cannot combine --stdin with an input file"), "stderr: \(r6.stderr)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: extraOut.path))

        // 7. (R2 #1) --input / -i / --file / --stdin - all work cleanly, and --stdin --input NEVER overwrites input
        let ioPng = dir.appendingPathComponent("io.png")
        let r7a = try runCLI(["render", "--input", mdFile.path, "--output", ioPng.path])
        XCTAssertEqual(r7a.status, 0, "stderr: \(r7a.stderr)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ioPng.path))

        let shortIoPng = dir.appendingPathComponent("short_io.png")
        let r7b = try runCLI(["render", "-i", mdFile.path, "-o", shortIoPng.path])
        XCTAssertEqual(r7b.status, 0, "stderr: \(r7b.stderr)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: shortIoPng.path))

        let filePosPng = dir.appendingPathComponent("file_pos.png")
        let r7c = try runCLI(["render", "--file", mdFile.path, filePosPng.path])
        XCTAssertEqual(r7c.status, 0, "stderr: \(r7c.stderr)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: filePosPng.path))

        let stdinDashPng = dir.appendingPathComponent("stdin_dash.png")
        let r7d = try runCLI(
            ["render", "--stdin", "-", "--output", stdinDashPng.path],
            stdinData: Data("# Stdin Dash\n- Branch\n".utf8)
        )
        XCTAssertEqual(r7d.status, 0, "stderr: \(r7d.stderr)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: stdinDashPng.path))

        let stdinOnlyPng = dir.appendingPathComponent("stdin_only.png")
        let r7e = try runCLI(
            ["render", "--stdin", "--output", stdinOnlyPng.path],
            stdinData: Data("# Stdin Only\n- Branch\n".utf8)
        )
        XCTAssertEqual(r7e.status, 0, "stderr: \(r7e.stderr)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: stdinOnlyPng.path))

        let protectedSource = dir.appendingPathComponent("protected_source.md")
        let originalMarkdown = "# Do Not Overwrite\n- Safe\n"
        try originalMarkdown.write(to: protectedSource, atomically: true, encoding: .utf8)
        let r7f = try runCLI(
            ["render", "--stdin", "--input", protectedSource.path, "--format", "png", "--force"],
            stdinData: Data("# Stdin Payload\n".utf8)
        )
        XCTAssertNotEqual(r7f.status, 0, "Must reject --stdin combined with --input")
        XCTAssertTrue(r7f.stderr.contains("Cannot combine --stdin with an input file"), "stderr: \(r7f.stderr)")
        let afterBytes = try String(contentsOf: protectedSource, encoding: .utf8)
        XCTAssertEqual(afterBytes, originalMarkdown, "Source file must never be overwritten when --stdin and --input are combined")
    }

    // MARK: - Regression Tests for Fixes #4, #5, #7, #8, #9, #11, #13

    @MainActor
    func testNonDestructiveMarkdownAndMermaidLiveEditPreservesRichMetadata() {
        var rich = Topic(title: "Engine")
        rich.notes = "Deep architectural note."
        rich.link = "https://example.com/engine"
        rich.labels = ["core", "v2"]
        rich.markers = ["priority-1", "flag-red", "star-yellow"]
        rich.sticker = "rocket"
        rich.skeleton = .logic
        rich.equation = "E = mc^2"
        rich.callout = "Check latency"
        rich.calloutOffset = CGPoint(x: 14, y: -8)
        var cStyle = TopicStyle()
        cStyle.fill = "#FFF3CD"
        rich.calloutStyle = cStyle
        rich.image = Data([0x89, 0x50, 0x4E, 0x47])
        rich.imagePlacement = "top"
        rich.attachmentName = "spec.pdf"
        rich.attachmentResource = "xap:resources/spec.pdf"
        rich.style.fill = "#DDEEFF"
        rich.style.shape = "rectangle"
        var task = TaskInfo()
        task.start = "2026-11-01"
        task.due = "2026-12-01"
        task.progress = 50
        task.assignee = "Alice"
        rich.task = task

        let floating = Topic(title: "Floating Idea")
        var sheet = Sheet(title: "Arch", root: Topic(title: "Arch", children: [rich]))
        sheet.floating = [floating]

        let store = MindStore(workbook: Workbook(sheets: [sheet]))

        // 1. Markdown serialization must NOT dump floating topics as an attached branch
        let md = MindCodeDSL.serialize(store.sheet, language: .markdown)
        XCTAssertFalse(md.contains("## Floating Topics"))

        // 2. 1-char Markdown live edit preserves floating topics & all rich properties
        let editedMD = md.replacingOccurrences(of: "# Arch", with: "# Arch2")
        let parsedMD = MindCodeDSL.parse(editedMD, language: .markdown, baseSheet: store.sheet)
        store.applyLiveCodeSheet(
            parsedMD.sheet,
            preserveTheme: !parsedMD.hasExplicitTheme,
            preserveSkeleton: !parsedMD.hasExplicitSkeleton,
            preserveRainbow: !parsedMD.hasExplicitRainbow,
            preserveTapered: !parsedMD.hasExplicitTapered,
            preserveCompact: !parsedMD.hasExplicitCompact,
            preserveNumbering: !parsedMD.hasExplicitNumbering,
            recordUndo: true
        )
        XCTAssertEqual(store.sheet.root.title, "Arch2")
        XCTAssertEqual(store.sheet.floating.map(\.title), ["Floating Idea"])
        let afterMD = store.sheet.root.children[0]
        XCTAssertEqual(afterMD.sticker, "rocket")
        XCTAssertEqual(afterMD.skeleton, .logic)
        XCTAssertEqual(afterMD.markers, ["priority-1", "flag-red", "star-yellow"])
        XCTAssertEqual(afterMD.task?.start, "2026-11-01")
        XCTAssertEqual(afterMD.image, Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(afterMD.imagePlacement, "top")
        XCTAssertEqual(afterMD.attachmentName, "spec.pdf")
        XCTAssertEqual(afterMD.attachmentResource, "xap:resources/spec.pdf")
        XCTAssertEqual(afterMD.calloutOffset, CGPoint(x: 14, y: -8))
        XCTAssertEqual(afterMD.calloutStyle?.fill, "#FFF3CD")
        XCTAssertEqual(afterMD.style.fill, "#DDEEFF")
        XCTAssertEqual(afterMD.style.shape, "rectangle")

        // 3. 1-char Mermaid live edit preserves ALL rich metadata & floating topics
        let mmd = MindCodeDSL.serialize(store.sheet, language: .mermaid)
        let editedMMD = mmd.replacingOccurrences(of: "Arch2", with: "Arch3")
        let parsedMMD = MindCodeDSL.parse(editedMMD, language: .mermaid, baseSheet: store.sheet)
        store.applyLiveCodeSheet(
            parsedMMD.sheet,
            preserveTheme: !parsedMMD.hasExplicitTheme,
            preserveSkeleton: !parsedMMD.hasExplicitSkeleton,
            preserveRainbow: !parsedMMD.hasExplicitRainbow,
            preserveTapered: !parsedMMD.hasExplicitTapered,
            preserveCompact: !parsedMMD.hasExplicitCompact,
            preserveNumbering: !parsedMMD.hasExplicitNumbering,
            recordUndo: true
        )
        XCTAssertEqual(store.sheet.root.title, "Arch3")
        XCTAssertEqual(store.sheet.floating.map(\.title), ["Floating Idea"])
        let afterMMD = store.sheet.root.children[0]
        XCTAssertEqual(afterMMD.notes, "Deep architectural note.")
        XCTAssertEqual(afterMMD.link, "https://example.com/engine")
        XCTAssertEqual(afterMMD.labels, ["core", "v2"])
        XCTAssertEqual(afterMMD.markers, ["priority-1", "flag-red", "star-yellow"])
        XCTAssertEqual(afterMMD.task?.start, "2026-11-01")
        XCTAssertEqual(afterMMD.task?.due, "2026-12-01")
        XCTAssertEqual(afterMMD.task?.progress, 50)
        XCTAssertEqual(afterMMD.task?.assignee, "Alice")
        XCTAssertEqual(afterMMD.callout, "Check latency")
        XCTAssertEqual(afterMMD.equation, "E = mc^2")
        XCTAssertEqual(afterMMD.image, Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(afterMMD.sticker, "rocket")
        XCTAssertEqual(afterMMD.skeleton, .logic)
        XCTAssertEqual(afterMMD.style.fill, "#DDEEFF")
        XCTAssertEqual(afterMMD.style.shape, "rectangle")
    }

    func testParseSubtreesSmartPasteGuardsAndDetectLanguage() {
        // Plain tab- and space-indented outlines must NOT be hijacked by parseSubtrees
        XCTAssertNil(MindCodeDSL.parseSubtrees("Parent\n\tChild 1\n\tChild 2\n\t\tGrandchild"))
        XCTAssertNil(MindCodeDSL.parseSubtrees("Parent\n  Child 1\n    Grandchild"))

        // Prose starting with "Mindmap ..." must NOT be misclassified as Mermaid
        XCTAssertEqual(MindCodeDSL.detectLanguage("Mindmap ideas for Q4 planning"), .markdown)
        XCTAssertNil(MindCodeDSL.parseSubtrees("Mindmap ideas for Q4 planning"))

        // Valid Mermaid headers still detected cleanly
        XCTAssertEqual(MindCodeDSL.detectLanguage("mindmap\n  Root"), .mermaid)
        XCTAssertEqual(MindCodeDSL.detectLanguage("mindmap   %% trailing comment\n  Root"), .mermaid)
    }

    func testMarkdownRoundtripParenthesesEscapedBracketsAndURLAnchors() {
        var urlTopic = Topic(title: "Array [v2]")
        urlTopic.link = "https://example.com/path#anchor"
        urlTopic.labels = ["perf"]
        urlTopic.markers = ["priority-1"]

        let sheet = Sheet(title: "Root", root: Topic(title: "Root", children: [
            Topic(title: "API Gateway (v2)"),
            Topic(title: "(Draft)"),
            Topic(title: "Discount [50%, extra]"),
            urlTopic
        ]))

        let md = MindCodeDSL.serialize(sheet, language: .markdown)
        let reparsed = MindCodeDSL.parse(md, language: .markdown)
        let children = reparsed.sheet.root.children
        XCTAssertEqual(children.count, 4)

        XCTAssertEqual(children[0].title, "API Gateway (v2)")
        XCTAssertEqual(children[0].labels, [])

        XCTAssertEqual(children[1].title, "(Draft)")
        XCTAssertEqual(children[1].labels, [])

        XCTAssertEqual(children[2].title, "Discount [50%, extra]")
        XCTAssertNil(children[2].task)

        XCTAssertEqual(children[3].title, "Array [v2]")
        XCTAssertEqual(children[3].link, "https://example.com/path#anchor")
        XCTAssertEqual(children[3].labels, ["perf"])
        XCTAssertEqual(children[3].markers, ["priority-1"])

        // Unescaped lone `(Draft)` must not become an empty title
        let rawDraft = MindCodeDSL.parse("# Root\n## (Draft)", language: .markdown)
        XCTAssertEqual(rawDraft.sheet.root.children[0].title, "(Draft)")
        XCTAssertEqual(rawDraft.sheet.root.children[0].labels, [])

        // `#anchor` inside plain URL must never be extracted as a `#tag`
        let plainURL = MindCodeDSL.parse("# Root\n- Visit https://example.com/a#anchor #realtag", language: .markdown)
        XCTAssertEqual(plainURL.sheet.root.children[0].title, "Visit https://example.com/a#anchor")
        XCTAssertEqual(plainURL.sheet.root.children[0].labels, ["realtag"])
    }

    func testMermaidSpecialCharactersEscapingAndOfficialCloud() {
        var rectSpecial = Topic(title: "Say \"hi\"")
        rectSpecial.style.shape = "rectangle"
        let sheet = Sheet(title: "Root", root: Topic(title: "Root", children: [
            Topic(title: "API(v2)"),
            Topic(title: "O(n)"),
            Topic(title: "Task[1]"),
            Topic(title: "(Draft)"),
            Topic(title: "%% Secret"),
            Topic(title: ":::Special"),
            Topic(title: "\"Quoted\""),
            rectSpecial
        ]))

        let mmd = MindCodeDSL.serialize(sheet, language: .mermaid)
        let reparsed = MindCodeDSL.parse(mmd, language: .mermaid)
        XCTAssertEqual(reparsed.sheet.root.children.map(\.title), [
            "API(v2)", "O(n)", "Task[1]", "(Draft)", "%% Secret", ":::Special", "\"Quoted\"", "Say \"hi\""
        ])
        XCTAssertEqual(reparsed.sheet.root.children[7].style.shape, "rectangle")

        // Official Mermaid cloud syntax `)text(` and bang syntax `))text((` plus escaped quotes
        let official = """
        mindmap
          root(Center)
            id3)Official Cloud(
            id2))Bang Cloud((
            id5["Say \\"hi\\""]
            foo(bar)(baz)
        """
        let parsed = MindCodeDSL.parse(official, language: .mermaid)
        XCTAssertEqual(parsed.sheet.root.children.count, 4)
        XCTAssertEqual(parsed.sheet.root.children[0].title, "Official Cloud")
        XCTAssertEqual(parsed.sheet.root.children[0].style.shape, "cloud")
        XCTAssertEqual(parsed.sheet.root.children[1].title, "Bang Cloud")
        XCTAssertEqual(parsed.sheet.root.children[1].style.shape, "cloud")
        XCTAssertEqual(parsed.sheet.root.children[2].title, "Say \"hi\"")
        XCTAssertEqual(parsed.sheet.root.children[2].style.shape, "rectangle")
        XCTAssertEqual(parsed.sheet.root.children[3].title, "foo(bar)(baz)")
    }

    @MainActor
    func testMermaidRootShapePreservedAndRevertingShapeToRounded() {
        // 1. Default rounded root must NOT mutate to ellipse on Mermaid round-trip
        let defaultSheet = Sheet(title: "Arch", root: Topic(title: "Arch", children: [Topic(title: "Child")]))
        XCTAssertEqual(defaultSheet.root.style.shape, "rounded")
        let mmd = MindCodeDSL.serialize(defaultSheet, language: .mermaid)
        let reparsed = MindCodeDSL.parse(mmd, language: .mermaid)
        XCTAssertEqual(reparsed.sheet.root.style.shape, "rounded")

        // 2. Reverting [Compute] -> (Compute) or Compute in Mermaid must revert shape to "rounded" while preserving fill
        var compute = Topic(title: "Compute")
        compute.style.shape = "rectangle"
        compute.style.fill = "#CCE5FF"
        let store = MindStore(workbook: Workbook(sheets: [Sheet(title: "Arch", root: Topic(title: "Arch", children: [compute]))]))

        let revertedCode = """
        mindmap
          root(Arch)
            (Compute)
        """
        let parsed = MindCodeDSL.parse(revertedCode, language: .mermaid, baseSheet: store.sheet)
        store.applyLiveCodeSheet(
            parsed.sheet,
            preserveTheme: !parsed.hasExplicitTheme,
            preserveSkeleton: !parsed.hasExplicitSkeleton,
            preserveRainbow: !parsed.hasExplicitRainbow,
            preserveTapered: !parsed.hasExplicitTapered,
            preserveCompact: !parsed.hasExplicitCompact,
            preserveNumbering: !parsed.hasExplicitNumbering,
            recordUndo: true
        )
        XCTAssertEqual(store.sheet.root.children[0].style.shape, "rounded")
        XCTAssertEqual(store.sheet.root.children[0].style.fill, "#CCE5FF")
    }

    func testFrontmatterThemeTitleAndMermaidNumberingRoundtrip() {
        // 1. Aurora stays aurora on baseSheet: nil roundtrip
        var auroraSheet = Sheet(title: "Custom Sheet", root: Topic(title: "Root Node"))
        auroraSheet.theme = "aurora"
        let auroraMD = MindCodeDSL.serialize(auroraSheet, language: .markdown)
        let reparsedAuroraMD = MindCodeDSL.parse(auroraMD, language: .markdown, baseSheet: nil)
        XCTAssertEqual(reparsedAuroraMD.sheet.theme.lowercased(), "aurora")
        XCTAssertEqual(reparsedAuroraMD.sheet.title, "Custom Sheet")

        // 2. Classic emits explicit `theme: classic` and never flips to Aurora
        var classicSheet = Sheet(title: "Classic Sheet", root: Topic(title: "Root Node"))
        classicSheet.theme = "classic"
        classicSheet.options.numbering = true
        classicSheet.numberingStyle = "A.a"
        let classicMD = MindCodeDSL.serialize(classicSheet, language: .markdown)
        XCTAssertTrue(classicMD.contains("theme: classic"))
        XCTAssertTrue(classicMD.contains("title: Classic Sheet"))
        let reparsedClassicMD = MindCodeDSL.parse(classicMD, language: .markdown, baseSheet: Sheet())
        XCTAssertEqual(reparsedClassicMD.sheet.theme, "classic")
        XCTAssertEqual(reparsedClassicMD.sheet.title, "Classic Sheet")

        // 3. Mermaid emits %% title:, %% theme: classic, and %% numbering:
        let classicMMD = MindCodeDSL.serialize(classicSheet, language: .mermaid)
        XCTAssertTrue(classicMMD.contains("%% title: Classic Sheet"))
        XCTAssertTrue(classicMMD.contains("%% theme: classic"))
        XCTAssertTrue(classicMMD.contains("%% numbering: alpha"))
        let reparsedClassicMMD = MindCodeDSL.parse(classicMMD, language: .mermaid, baseSheet: Sheet())
        XCTAssertEqual(reparsedClassicMMD.sheet.title, "Classic Sheet")
        XCTAssertEqual(reparsedClassicMMD.sheet.theme, "classic")
        XCTAssertTrue(reparsedClassicMMD.sheet.options.numbering)
        XCTAssertEqual(reparsedClassicMMD.sheet.numberingStyle, "A.a")
    }

    func testMarkdownFencedCodeBlocksStayInsideTopicNotes() {
        let md = """
        # Doc
        ## Code
        ```bash
        # Install
        - flag
        ---
        ```
        ## Config
        ~~~yaml
        # Comment
        - item
        ~~~
        """
        let parsed = MindCodeDSL.parse(md, language: .markdown)
        XCTAssertEqual(parsed.sheets.count, 1)
        XCTAssertEqual(parsed.sheet.root.title, "Doc")
        XCTAssertEqual(parsed.sheet.root.children.map(\.title), ["Code", "Config"])
        XCTAssertTrue(parsed.sheet.root.children[0].notes.contains("# Install"))
        XCTAssertTrue(parsed.sheet.root.children[0].notes.contains("- flag"))
        XCTAssertTrue(parsed.sheet.root.children[1].notes.contains("# Comment"))
        XCTAssertTrue(parsed.sheet.root.children[1].notes.contains("- item"))
    }

    // MARK: - Round 2 Surgical Regression Tests

    func testMarkdownRoundtripEscapesHashAtDueAndPreservesParentheticalTitles() {
        // 1. Canvas -> Markdown -> Canvas round-trip for literal `#`, `@`, `due:`
        let sheet = Sheet(title: "Root", root: Topic(title: "Root", children: [
            Topic(title: "Fix #42"),
            Topic(title: "Assign @alice due:2026-05-01"),
            Topic(title: "Email alice@example.com #tag1")
        ]))
        let md = MindCodeDSL.serialize(sheet, language: .markdown)
        let reparsed = MindCodeDSL.parse(md, language: .markdown)
        let kids = reparsed.sheet.root.children
        XCTAssertEqual(kids.count, 3)

        XCTAssertEqual(kids[0].title, "Fix #42")
        XCTAssertEqual(kids[0].labels, [])
        XCTAssertNil(kids[0].task)

        XCTAssertEqual(kids[1].title, "Assign @alice due:2026-05-01")
        XCTAssertEqual(kids[1].labels, [])
        XCTAssertNil(kids[1].task)

        XCTAssertEqual(kids[2].title, "Email alice@example.com #tag1")
        XCTAssertEqual(kids[2].labels, [])
        XCTAssertNil(kids[2].task)

        // 2. Hand-typed natural parentheticals `(Q3)` and `(v2)` stay inside topic.title
        let handTyped = """
        # Product Roadmap (Q3)
        - [x] API Gateway (v2) @Alice due:2026-05-01 #backend
        """
        let parsed = MindCodeDSL.parse(handTyped, language: .markdown)
        XCTAssertEqual(parsed.sheet.root.title, "Product Roadmap (Q3)")
        XCTAssertEqual(parsed.sheet.root.labels, [])

        XCTAssertEqual(parsed.sheet.root.children.count, 1)
        let api = parsed.sheet.root.children[0]
        XCTAssertEqual(api.title, "API Gateway (v2)")
        XCTAssertEqual(api.task?.progress, 100)
        XCTAssertEqual(api.task?.assignee, "Alice")
        XCTAssertEqual(api.task?.due, "2026-05-01")
        XCTAssertEqual(api.labels, ["backend"])
    }

    @MainActor
    func testLiveCodeNoOpDraftUndoAndPendingSyncPreservation() {
        let store = MindStore(workbook: Workbook(sheets: [
            Sheet(title: "Root", root: Topic(title: "Root", children: [Topic(title: "Frontend")]))
        ]))
        let controller = LiveCodeController(initialLanguage: .markdown, initialSheet: store.sheet)
        controller.enterCodeMode(store: store)
        defer { controller.exitCodeMode() }

        let baselineCode = controller.code

        // 1. Clean doc + no-op `- ` -> undo reverts draft cleanly without requiring store.canUndo
        controller.userDidEditCode(baselineCode + "\n- ", store: store)
        XCTAssertTrue(controller.hasUncommittedLiveCodeDraft)
        XCTAssertTrue(controller.undoUncommittedLiveCodeDraftOrFlush(store: store))
        XCTAssertEqual(controller.code, baselineCode)
        XCTAssertFalse(store.canUndo)

        // 2. Dirty doc: commit `KeepMe`, then type no-op `- ` (even after debounce) -> undo reverts `- ` and preserves `KeepMe`
        controller.userDidEditCode(baselineCode + "\n## KeepMe\n", store: store)
        controller.flushPendingSync(store: store)
        XCTAssertTrue(store.sheet.root.children.contains { $0.title == "KeepMe" })
        XCTAssertTrue(store.canUndo)
        let afterKeepMeCode = controller.code

        controller.userDidEditCode(afterKeepMeCode + "\n- ", store: store)
        controller.flushPendingSync(store: store) // no-op to MindStore
        XCTAssertTrue(controller.hasUncommittedLiveCodeDraft)
        XCTAssertTrue(controller.undoUncommittedLiveCodeDraftOrFlush(store: store))
        XCTAssertEqual(controller.code, afterKeepMeCode)
        XCTAssertTrue(store.sheet.root.children.contains { $0.title == "KeepMe" }, "KeepMe must survive undoing no-op `- ` draft")

        // 3. Pending Live Code edit <150ms + non-code sheet toggle -> syncFromStore flushes draft instead of wiping it
        controller.userDidEditCode(afterKeepMeCode + "\n## TypedBeforeInspectorToggle\n", store: store)
        store.modifySheet { $0.options.compact = true }
        controller.syncFromStore(store)
        XCTAssertTrue(store.sheet.options.compact)
        XCTAssertTrue(store.sheet.root.children.contains { $0.title == "TypedBeforeInspectorToggle" })
        XCTAssertTrue(controller.code.contains("TypedBeforeInspectorToggle"))
    }

    @MainActor
    func testSingleLineDisplayMathSyntaxHighlighting() {
        let storage = NSTextStorage(string: "# Root\n- Formula\n  $$E = mc^2$$\n")
        MindCodeSyntaxHighlighter.highlight(textStorage: storage, language: .markdown, isDark: false)
        let ns = storage.string as NSString
        let mathRange = ns.range(of: "$$E = mc^2$$")
        XCTAssertNotEqual(mathRange.location, NSNotFound)
        let mathColor = storage.attribute(.foregroundColor, at: mathRange.location, effectiveRange: nil) as? NSColor
        let plainRange = ns.range(of: "Formula")
        let plainColor = storage.attribute(.foregroundColor, at: plainRange.location, effectiveRange: nil) as? NSColor
        XCTAssertNotNil(mathColor)
        XCTAssertNotEqual(mathColor, plainColor, "Single-line $$E = mc^2$$ must be highlighted with the math token color")
    }

    // MARK: - Round 3 Single Multi-Word / Punctuated Label Regression Tests

    func testMarkdownSingleMultiWordAndPunctuatedLabelRoundtrip() {
        var needsReview = Topic(title: "Design Spec")
        needsReview.labels = ["Needs Review"]

        var versioned = Topic(title: "Release Notes")
        versioned.labels = ["v1.0"]

        var uiux = Topic(title: "Onboarding Flow")
        uiux.labels = ["UI/UX"]

        var inProgress = Topic(title: "Sync Engine")
        inProgress.labels = ["In Progress"]

        var hashLabel = Topic(title: "Urgent Patch")
        hashLabel.labels = ["#hotfix"]

        var commaLabel = Topic(title: "Quarterly Plan")
        commaLabel.labels = ["Q1, Q2"]

        let sheet = Sheet(title: "Labels", root: Topic(title: "Labels", children: [
            needsReview,
            versioned,
            uiux,
            inProgress,
            hashLabel,
            commaLabel
        ]))

        let md = MindCodeDSL.serialize(sheet, language: .markdown)
        XCTAssertTrue(md.contains("Design Spec (#Needs Review)"), "Expected explicit (#Needs Review) in:\n\(md)")
        XCTAssertTrue(md.contains("Release Notes (#v1.0)"), "Expected explicit (#v1.0) in:\n\(md)")
        XCTAssertTrue(md.contains("Onboarding Flow (#UI/UX)"), "Expected explicit (#UI/UX) in:\n\(md)")
        XCTAssertTrue(md.contains("Sync Engine (#In Progress)"), "Expected explicit (#In Progress) in:\n\(md)")

        let reparsed = MindCodeDSL.parse(md, language: .markdown)
        let kids = reparsed.sheet.root.children
        XCTAssertEqual(kids.count, 6)

        XCTAssertEqual(kids[0].title, "Design Spec")
        XCTAssertEqual(kids[0].labels, ["Needs Review"])

        XCTAssertEqual(kids[1].title, "Release Notes")
        XCTAssertEqual(kids[1].labels, ["v1.0"])

        XCTAssertEqual(kids[2].title, "Onboarding Flow")
        XCTAssertEqual(kids[2].labels, ["UI/UX"])

        XCTAssertEqual(kids[3].title, "Sync Engine")
        XCTAssertEqual(kids[3].labels, ["In Progress"])

        XCTAssertEqual(kids[4].title, "Urgent Patch")
        XCTAssertEqual(kids[4].labels, ["#hotfix"])

        XCTAssertEqual(kids[5].title, "Quarterly Plan")
        XCTAssertEqual(kids[5].labels, ["Q1, Q2"])

        // Hand-typed explicit `(#tag 1, #tag 2)` + preserved natural parenthetical titles `(Q3)`, `(v2)`, `(Draft)`, `(\#42)`
        let handTyped = """
        # Product Roadmap (Q3)
        - API Gateway (v2)
        - (Draft)
        - Multi Tag (#tag 1, #tag 2)
        - Issue (\\#42)
        """
        let parsed = MindCodeDSL.parse(handTyped, language: .markdown)
        XCTAssertEqual(parsed.sheet.root.title, "Product Roadmap (Q3)")
        XCTAssertEqual(parsed.sheet.root.labels, [])

        let parsedKids = parsed.sheet.root.children
        XCTAssertEqual(parsedKids.count, 4)

        XCTAssertEqual(parsedKids[0].title, "API Gateway (v2)")
        XCTAssertEqual(parsedKids[0].labels, [])

        XCTAssertEqual(parsedKids[1].title, "(Draft)")
        XCTAssertEqual(parsedKids[1].labels, [])

        XCTAssertEqual(parsedKids[2].title, "Multi Tag")
        XCTAssertEqual(parsedKids[2].labels, ["tag 1", "tag 2"])

        XCTAssertEqual(parsedKids[3].title, "Issue (#42)")
        XCTAssertEqual(parsedKids[3].labels, [])
    }
}
