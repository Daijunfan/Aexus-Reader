import XCTest
import AppKit
import SQLite3
import SwiftUI
@testable import MarginCore
@testable import ReaderEngine

@MainActor
final class V3M11MultiFormatAndMN4ImporterTests: XCTestCase {

    override func setUp() {
        super.setUp()
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.prohibited)
    }

    private func render2xRetinaPNG<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 920, height: 640),
        palette: MarginThemePalette,
        saveTo outURL: URL? = nil
    ) throws -> NSBitmapImageRep {
        let wrapped = view
            .frame(width: size.width, height: size.height)
            .preferredColorScheme(palette.isDark ? .dark : .light)
        let host = NSHostingView(rootView: wrapped)
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
        host.wantsLayer = true

        let win = NSWindow(
            contentRect: NSRect(x: -25000, y: -25000, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.backgroundColor = palette.readerBackdrop.nsColor
        win.appearance = host.appearance
        win.contentView = host

        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.10))
        host.layoutSubtreeIfNeeded()

        let pxW = Int(size.width * 2)
        let pxH = Int(size.height * 2)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            win.close()
            throw NSError(domain: "M11Snapshot", code: 1)
        }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)

        if let outURL, let png = rep.representation(using: .png, properties: [:]) {
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: outURL, options: .atomic)
        }

        win.contentView = nil
        win.close()
        return rep
    }

    // MARK: - 1. Genuine MarginNote 4.app Sample Bundle SQLite Import Compatibility

    private func withMN4Fixture(_ rows: String, check: (URL, MarginDatabase) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("fixture.marginnotes")
        var handle: OpaquePointer?
        let openResult = sqlite3_open(source.path, &handle)
        defer { sqlite3_close(handle) }
        guard openResult == SQLITE_OK else { throw NSError(domain: "MN4Fixture", code: Int(openResult)) }
        let sql = """
        CREATE TABLE ZBOOKNOTE (
            ZNOTEID TEXT, ZTOPICID TEXT, ZBOOKMD5 TEXT, ZSTARTPAGE INTEGER, ZNOTETITLE TEXT,
            ZHIGHLIGHT_TEXT TEXT, ZNOTES_TEXT TEXT, ZHIGHLIGHT_STYLE TEXT, ZSTARTPOS TEXT,
            ZENDPOS TEXT, ZMINDLINKS TEXT, ZCHILDMAPNOTEID TEXT, ZMINDCLOSE INTEGER,
            ZMINDPOS TEXT, ZMEDIA_LIST TEXT
        );
        \(rows)
        """
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw MarginDatabaseError.stepFailed(String(cString: sqlite3_errmsg(handle)))
        }
        let db = try MarginDatabase(path: dir.appendingPathComponent("destination.sqlite").path)
        try check(source, db)
    }

    func testDuplicateMN4NoteIDsFailBeforePersistingMediaOrStudy() throws {
        try withMN4Fixture("""
        CREATE TABLE ZMEDIA (ZMD5 TEXT, ZDATA BLOB);
        INSERT INTO ZMEDIA VALUES ('sample', X'89504E470D0A1A0A');
        INSERT INTO ZBOOKNOTE (ZNOTEID, ZNOTETITLE) VALUES ('same','First'), ('same','Second');
        """) { source, db in
            let media = source.deletingLastPathComponent().appendingPathComponent("Media/mn4_sample.png")
            let studies = db.listStudySets().map(\.id)
            XCTAssertThrowsError(try MarginNote4Importer.importMarginNotesFile(from: source, into: db)) { error in
                XCTAssertTrue(error.localizedDescription.contains("Duplicate ZNOTEID"), "\(error)")
            }
            XCTAssertEqual(db.listStudySets().map(\.id), studies)
            XCTAssertFalse(FileManager.default.fileExists(atPath: media.path))
        }
    }

    func testMN4LayoutPreservesDeepBranchesCollapsedChildrenAndRootlessCycles() throws {
        let depth = 2048
        try withMN4Fixture("""
        INSERT INTO ZBOOKNOTE (ZNOTEID, ZNOTETITLE, ZMINDLINKS, ZMINDCLOSE, ZMINDPOS) VALUES
            ('r','root','n1|fold',0,NULL), ('fold','fold','hidden',1,NULL),
            ('hidden','hidden',NULL,0,'80,120'), ('a','a','b',0,'112,160'), ('b','b','a',0,'144,192');
        WITH RECURSIVE chain(n) AS (VALUES(1) UNION ALL SELECT n + 1 FROM chain WHERE n < \(depth))
        INSERT INTO ZBOOKNOTE (ZNOTEID, ZNOTETITLE, ZMINDLINKS)
        SELECT 'n' || n, 'n' || n, CASE WHEN n < \(depth) THEN 'n' || (n + 1) END FROM chain;
        """) { source, db in
            let study = try MarginNote4Importer.importMarginNotesFile(from: source, into: db)
            let nodes = db.listNodes(studySetID: study.id)
            XCTAssertEqual(nodes.count, depth + 5)
            // The importer proposes 136×40 title cards, then MindMapNode enforces 140×54.
            // Legacy layout uses 58 horizontal and 16 vertical points between cards.
            // The two child spans total 54 + 16 + 54 = 124, centering the root at y = 99.
            let expected: [(String, Double, Double)] = [
                ("root", 72, 99), ("n1", 270, 64), ("n\(depth)", 72 + Double(depth) * 198, 64),
                ("fold", 270, 134), ("hidden", 20, 30), ("a", 28, 40), ("b", 36, 48)
            ]
            for (title, x, y) in expected {
                let node = try XCTUnwrap(nodes.first { $0.title == title })
                XCTAssertEqual(node.x, x, title)
                XCTAssertEqual(node.y, y, title)
            }
        }
    }

    func testGenuineMarginNote4GuideBundleImportCompatibility() throws {
        let guidePath = "/Applications/MarginNote 4.app/Contents/Resources/MN4GuideNew/引导：你的第一个实验(2026-03-10-21-38-26).marginnotes"
        guard FileManager.default.fileExists(atPath: guidePath) else { return }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("m11_mn4_imp_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let db = try MarginDatabase(path: tempDir.appendingPathComponent("test.sqlite").path)
        let importedStudySet = try MarginNote4Importer.importMarginNotesFile(
            from: URL(fileURLWithPath: guidePath),
            into: db
        )

        XCTAssertEqual(importedStudySet.title, "引导：你的第一个实验")
        XCTAssertGreaterThanOrEqual(importedStudySet.documentIDs.count, 6)

        let docs = db.listDocuments()
        let resolvedPDFCount = docs.filter { FileManager.default.fileExists(atPath: $0.filePath) }.count
        XCTAssertGreaterThanOrEqual(resolvedPDFCount, 5)

        let nodes = db.listNodes(studySetID: importedStudySet.id)
        let excerpts = db.listExcerpts(studySetID: importedStudySet.id)
        XCTAssertGreaterThanOrEqual(nodes.count, 20)
        XCTAssertGreaterThanOrEqual(excerpts.count, 30)

        let titles = Set(nodes.map { $0.title })
        XCTAssertTrue(titles.contains("拆") || titles.contains("想") || titles.contains("忘"))
        // Verify 1:1 MN4 color index fidelity (card '拆' is mbooks-annotation22 -> swatch 2 Sky Blue!)
        if let chaiNode = nodes.first(where: { $0.title == "拆" }) {
            XCTAssertEqual(chaiNode.colorIndex, 2, "Genuine MN4 card '拆' (mbooks-annotation22) must map 1:1 to swatch 2 (Light Sky Blue)")
        }
        let childNodes = nodes.filter { $0.parentID != nil }
        XCTAssertGreaterThan(childNodes.count, 5)

        let mergedNodes = nodes.filter { !$0.mergedExcerptIDs.isEmpty }
        XCTAssertGreaterThanOrEqual(mergedNodes.count, 1)
    }

    // MARK: - 2. Markdown Structured Rendering (Math + Tables + Lists + 5 Themes 2x Retina Export & Zero-White-Leak Check)

    func testMarkdownStructuredMathTableAnd5ThemeOffscreenParity() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("m11_md_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mdURL = tempDir.appendingPathComponent("sample_research.md")
        let mdContent = """
        # 第一章 认知负荷与间隔重复

        ## 1.1 核心数学模型

        在主动回忆中，记忆稳定性 $S_t$ 与可提取性 $R(t) = e^{-\\frac{t}{S_t}}$ 满足如下演化关系：

        $$
        \\int_{0}^{T} \\sum_{i=1}^{n} \\frac{\\alpha_i \\cdot x_i^{2}}{\\sigma_i + \\epsilon} \\leq \\infty
        $$

        | 主题模式 | 背景色设计 | 护眼一致性 |
        | --- | --- | --- |
        | 浅色白 | 纯净护眼纸面 | 1:1 对齐 |
        | 暖黄羊皮纸 | 古籍柔和暖调 | 零硬编码漏白 |

        - [x] 支持表格等宽对齐排版
        - [ ] 支持行内公式与页边留白卡片
        1. 划词即摘录
        2. 留白即卡片

        > 真正的学习发生在你合上书尝试回忆与连接的那一刻。
        """
        try mdContent.write(to: mdURL, atomically: true, encoding: .utf8)

        let toc = NativeMarkdownReaderView.extractMarkdownTOC(from: mdContent)
        XCTAssertEqual(toc.count, 2)
        XCTAssertEqual(toc[0].title, "第一章 认知负荷与间隔重复")

        let db = try MarginDatabase(path: tempDir.appendingPathComponent("md.sqlite").path)
        let store = MarginWorkspaceStore(database: db)
        let imported = store.importDocuments(urls: [mdURL])
        guard let doc = imported.first else {
            XCTFail("Failed to import Markdown document")
            return
        }
        _ = store.createStudySet(title: "MD 测试学习集", documentIDs: [doc.id], openImmediately: true)
        _ = store.createExcerpt(documentID: doc.id, pageIndex: 0, kind: .text, text: "真正的学习发生在你合上书", colorIndex: 2)

        let snapOutDir = tempDir.appendingPathComponent("snapshots", isDirectory: true)

        for preset in ThemePreset.allCases {
            store.theme = preset
            let palette = MarginTokens.palette(for: preset)
            let attr = NativeMarkdownReaderView.renderMarkdownAttributedString(
                markdown: mdContent,
                excerpts: store.excerpts,
                palette: palette,
                zoomScale: 1.0,
                searchQuery: "间隔重复",
                recallMaskEnabled: false,
                baseDirectoryURL: tempDir,
                theme: preset,
                preserveImageColors: true
            )
            let plain = attr.string
            XCTAssertTrue(plain.contains("∫"))
            XCTAssertTrue(plain.contains("∑"))
            XCTAssertTrue(plain.contains("≤"))
            var hasNativeTextTable = false
            attr.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: attr.length), options: []) { val, _, stop in
                if let ps = val as? NSParagraphStyle, !ps.textBlocks.isEmpty {
                    hasNativeTextTable = true
                    stop.pointee = true
                }
            }
            XCTAssertTrue(hasNativeTextTable, "Markdown tables must render using native AppKit NSTextTableBlock")
            XCTAssertTrue(plain.contains("☑"))

            let outPNG = snapOutDir.appendingPathComponent("m11_markdown__\(preset.rawValue)@2x.png")
            let rep = try render2xRetinaPNG(
                NativeMarkdownReaderView(store: store, document: doc, searchQuery: "间隔重复"),
                palette: palette,
                saveTo: outPNG
            )
            XCTAssertEqual(rep.pixelsWide, 1840)
            XCTAssertEqual(rep.pixelsHigh, 1280)

            if preset != .lightWhite {
                if let c = rep.colorAt(x: 900, y: 640)?.usingColorSpace(NSColorSpace.sRGB) {
                    let isPureWhite = c.redComponent > 0.99 && c.greenComponent > 0.99 && c.blueComponent > 0.99
                    XCTAssertFalse(isPureWhite, "\(preset.rawValue) Markdown paper surface must not leak pure #FFFFFF")
                }
            }
        }
    }

    // MARK: - 3. Pure-Swift Zero-WebView EPUB & Image Readers 5-Theme 2x Retina Export

    func testEPUBAndImageZeroWebViewReaders5ThemeOffscreenRender() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("m11_epub_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let epubURL = tempDir.appendingPathComponent("mini_book.epub")
        try Self.writeMinimalUncompressedEPUB(to: epubURL)

        let imgURL = tempDir.appendingPathComponent("diagram.png")
        try Self.writeSampleDiagramPNG(to: imgURL)

        guard let parsed = NativeEPUBParser.parseBook(at: epubURL) else {
            XCTFail("NativeEPUBParser should parse uncompressed store-mode EPUB")
            return
        }
        XCTAssertEqual(parsed.title, "MarginNote 离线精读指南")
        XCTAssertEqual(parsed.sections.count, 2)

        let db = try MarginDatabase(path: tempDir.appendingPathComponent("epub.sqlite").path)
        let store = MarginWorkspaceStore(database: db)
        let docs = store.importDocuments(urls: [epubURL, imgURL])
        XCTAssertEqual(docs.count, 2)
        let epubDoc = docs[0]
        let imgDoc = docs[1]
        _ = store.createStudySet(title: "EPUB 与插图测试集", documentIDs: [epubDoc.id, imgDoc.id], openImmediately: true)

        let snapOutDir = tempDir.appendingPathComponent("snapshots", isDirectory: true)

        for preset in ThemePreset.allCases {
            store.theme = preset
            let palette = MarginTokens.palette(for: preset)
            let epubView = NativeEPUBRendererView(store: store, document: epubDoc)
            let epubRep = try render2xRetinaPNG(
                epubView,
                palette: palette,
                saveTo: snapOutDir.appendingPathComponent("m11_epub__\(preset.rawValue)@2x.png")
            )
            XCTAssertEqual(epubRep.pixelsWide, 1840)

            let imgView = NativeImageDocumentReaderView(store: store, document: imgDoc)
            let imgRep = try render2xRetinaPNG(
                imgView,
                palette: palette,
                saveTo: snapOutDir.appendingPathComponent("m11_image__\(preset.rawValue)@2x.png")
            )
            XCTAssertEqual(imgRep.pixelsWide, 1840)
        }
    }

    private static func writeSampleDiagramPNG(to url: URL) throws {
        let size = NSSize(width: 600, height: 420)
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            NSColor(srgbRed: 0.20, green: 0.48, blue: 0.92, alpha: 1.0).setStroke()
            let box = NSBezierPath(roundedRect: NSRect(x: 60, y: 120, width: 480, height: 180), xRadius: 12, yRadius: 12)
            box.lineWidth = 3
            box.stroke()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: NSColor(srgbRed: 0.12, green: 0.14, blue: 0.18, alpha: 1.0)
            ]
            NSString(string: "FSRS v5 记忆衰减与知识图谱结构图").draw(at: NSPoint(x: 110, y: 195), withAttributes: attrs)
            return true
        }
        guard let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try png.write(to: url)
    }

    private static func writeMinimalUncompressedEPUB(to url: URL) throws {
        let files: [(String, Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.utf8)),
            ("OEBPS/content.opf", Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:title>MarginNote 离线精读指南</dc:title>
                <dc:creator>Aexus</dc:creator>
                <dc:language>zh-CN</dc:language>
              </metadata>
              <manifest>
                <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
                <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine>
                <itemref idref="ch1"/>
                <itemref idref="ch2"/>
              </spine>
            </package>
            """.utf8)),
            ("OEBPS/ch1.xhtml", Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>第一节 拆读</title></head>
            <body><h1>第一节 拆读</h1><p>通过结构化摘录将长文档拆解为原子知识卡片。</p></body></html>
            """.utf8)),
            ("OEBPS/ch2.xhtml", Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>第二节 重组</title></head>
            <body><h1>第二节 重组</h1><p>在脑图与大纲双视图中建立跨章节连接。</p></body></html>
            """.utf8))
        ]

        var archive = Data()
        var centralDir = Data()

        func appendU16(_ d: inout Data, _ v: UInt16) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
        }
        func appendU32(_ d: inout Data, _ v: UInt32) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8((v >> 16) & 0xFF))
            d.append(UInt8((v >> 24) & 0xFF))
        }

        for (path, payload) in files {
            let nameBytes = Data(path.utf8)
            let localOffset = UInt32(archive.count)
            let size = UInt32(payload.count)

            appendU32(&archive, 0x04034B50)
            appendU16(&archive, 20); appendU16(&archive, 0); appendU16(&archive, 0)
            appendU16(&archive, 0); appendU16(&archive, 0); appendU32(&archive, 0)
            appendU32(&archive, size); appendU32(&archive, size)
            appendU16(&archive, UInt16(nameBytes.count)); appendU16(&archive, 0)
            archive.append(nameBytes); archive.append(payload)

            appendU32(&centralDir, 0x02014B50)
            appendU16(&centralDir, 20); appendU16(&centralDir, 20); appendU16(&centralDir, 0)
            appendU16(&centralDir, 0); appendU16(&centralDir, 0); appendU16(&centralDir, 0)
            appendU32(&centralDir, 0); appendU32(&centralDir, size); appendU32(&centralDir, size)
            appendU16(&centralDir, UInt16(nameBytes.count))
            appendU16(&centralDir, 0); appendU16(&centralDir, 0)
            appendU16(&centralDir, 0); appendU16(&centralDir, 0)
            appendU32(&centralDir, 0); appendU32(&centralDir, localOffset)
            centralDir.append(nameBytes)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDir.count)
        archive.append(centralDir)

        appendU32(&archive, 0x06054B50)
        appendU16(&archive, 0); appendU16(&archive, 0)
        appendU16(&archive, UInt16(files.count)); appendU16(&archive, UInt16(files.count))
        appendU32(&archive, cdSize); appendU32(&archive, cdOffset)
        appendU16(&archive, 0)

        try archive.write(to: url)
    }
}
