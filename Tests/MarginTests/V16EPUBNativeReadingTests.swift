import AppKit
import SwiftUI
import XCTest
import ReviewEngine
import ImageIO
@testable import MarginCore
@testable import ReaderEngine

@MainActor
final class V16EPUBNativeReadingTests: XCTestCase {
    func testNativeSpreadPaginiatesEverySourceCharacterWithoutDuplicatingRanges() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.4
        paragraph.paragraphSpacing = 8
        let source = (1...90).map { "Paragraph \($0). 阅读位置必须在窗口改变之后保留。 A stable source anchor survives native reflow.\n" }.joined()
        let attributed = NSAttributedString(string: source, attributes: [.font: NSFont.systemFont(ofSize: 16), .paragraphStyle: paragraph])
        let compact = EPUBSpreadTextLayout(content: attributed, pageSize: NSSize(width: 320, height: 420))
        XCTAssertGreaterThan(compact.containers.count, 2)
        XCTAssertEqual(compact.containers.count, compact.characterRanges.count)
        var cursor = 0
        for range in compact.characterRanges {
            XCTAssertEqual(range.location, cursor, "Each native page begins exactly after the preceding page.")
            XCTAssertGreaterThan(range.length, 0)
            cursor = NSMaxRange(range)
        }
        XCTAssertEqual(cursor, attributed.length, "No text may disappear at a spread boundary.")
        let wider = EPUBSpreadTextLayout(content: attributed, pageSize: NSSize(width: 520, height: 620))
        XCTAssertLessThan(wider.containers.count, compact.containers.count)
        let anchor = compact.characterRanges[2].location + 10
        let newPage = wider.page(containing: anchor)
        XCTAssertTrue(NSLocationInRange(anchor, wider.characterRanges[newPage]))
        XCTAssertTrue(NSApplication.shared.windows.allSatisfy { !$0.isVisible })
    }

    func testRealSpreadHostsTwoDisjointNativePages() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let source = (1...80).map { "Section text \($0): two visible pages share one source, with independent line layout and preserved selection offsets.\n" }.joined()
        let content = NSAttributedString(string: source, attributes: [.font: NSFont.systemFont(ofSize: 16)])
        var config = NativeRichTextSelectableSheet(
            attributedContent: content, contentCacheKey: "v16-spread", paperColor: .white,
            backdropColor: .lightGray, horizontalInset: 30, verticalInset: 28, bottomReadingInset: 73,
            documentID: "spread-fixture", readerDisplayMode: .twoPage,
            sectionIdentity: "spread-fixture#0", onSelectionChanged: { _, _ in }
        )
        let size = NSSize(width: 1_000, height: 620)
        let host = NSHostingView(rootView: NativeEPUBTextSheet(sheet: config))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        for _ in 0..<10 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        func allTextViews(_ view: NSView) -> [NSTextView] {
            (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(allTextViews)
        }
        let pages = allTextViews(host).filter { !$0.isHidden && ($0.identifier?.rawValue.hasPrefix("reader.epub.page.") ?? false) }
        XCTAssertEqual(pages.count, 2, "Two-page mode must create two visible text pages, not merely rename vertical paging.")
        guard pages.count == 2 else { return }
        let first = try XCTUnwrap(pages[0].textContainer)
        let second = try XCTUnwrap(pages[1].textContainer)
        let manager = try XCTUnwrap(pages[0].layoutManager)
        XCTAssertTrue(manager === pages[1].layoutManager)
        let left = manager.characterRange(forGlyphRange: manager.glyphRange(for: first), actualGlyphRange: nil)
        let right = manager.characterRange(forGlyphRange: manager.glyphRange(for: second), actualGlyphRange: nil)
        XCTAssertGreaterThan(left.length, 0)
        XCTAssertGreaterThan(right.length, 0)
        XCTAssertEqual(NSIntersectionRange(left, right).length, 0)
        let firstFrame = host.convert(pages[0].bounds, from: pages[0])
        let secondFrame = host.convert(pages[1].bounds, from: pages[1])
        XCTAssertLessThanOrEqual(firstFrame.maxX, secondFrame.minX)
        for page in pages {
            let container = try XCTUnwrap(page.textContainer)
            let used = manager.usedRect(for: container)
            XCTAssertEqual(page.frame.height, size.height - 24, accuracy: 0.5, "Each facing paper sheet leaves 12pt vertical desk margin for physical sheet elevation.")
            XCTAssertLessThanOrEqual(page.frame.minY + page.textContainerOrigin.y + used.maxY, size.height - config.bottomReadingInset + 0.5,
                                     "Every laid-out glyph must remain above the floating badge and rail.")
        }
        let readerScroll = try XCTUnwrap(pages[0].enclosingScrollView as? MarginReaderScrollView)
        let surfaces = readerScroll.readerTextSurfaces
        XCTAssertEqual(surfaces.count, 2)
        XCTAssertEqual(surfaces[0].utf16Length, content.length)
        XCTAssertEqual(surfaces[0].sourceTextDigest.count, 64)
        XCTAssertEqual(surfaces[0].sourceTextDigest, surfaces[1].sourceTextDigest)
        XCTAssertEqual(surfaces.map(\.sourceRange), [left, right])
        XCTAssertEqual(surfaces[0].chapterSize, surfaces[1].chapterSize)
        XCTAssertEqual(surfaces[0].chapterFrame.maxY, surfaces[1].chapterFrame.minY, accuracy: 0.5)
        let oldChapterPoint = CGPoint(x: surfaces[0].chapterFrame.midX, y: surfaces[0].chapterFrame.midY)
        let oldRevision = readerScroll.readerTextLayoutRevision
        readerScroll.pageViewport(1)
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let nextSurfaces = readerScroll.readerTextSurfaces
        XCTAssertEqual(nextSurfaces.count, 2)
        XCTAssertEqual(nextSurfaces[0].sourceTextDigest, surfaces[0].sourceTextDigest)
        XCTAssertNotEqual(readerScroll.readerTextLayoutRevision, oldRevision)
        XCTAssertGreaterThanOrEqual(nextSurfaces[0].sourceRange.location, NSMaxRange(right))
        XCTAssertTrue(nextSurfaces.allSatisfy { $0.viewPoint(fromChapter: oldChapterPoint, in: host) == nil },
                      "An earlier spread's coordinates must not reappear at the same screen position.")
        let geometry = ReaderTextGeometryAnchor(sectionIndex: 0, utf16Length: content.length,
            sourceTextDigest: surfaces[0].sourceTextDigest, points: [], rectCorners: [[
                ReaderTextAnchorPoint(utf16Offset: 10, dxInLineHeights: 0, dyInLineHeights: 0),
                ReaderTextAnchorPoint(utf16Offset: 10, dxInLineHeights: 3, dyInLineHeights: 0),
                ReaderTextAnchorPoint(utf16Offset: 10, dxInLineHeights: 3, dyInLineHeights: 1),
                ReaderTextAnchorPoint(utf16Offset: 10, dxInLineHeights: 0, dyInLineHeights: 1)
            ]])
        var pulseRect: CGRect?
        config.scrollToSubstring = ""
        config.scrollToCharacterRange = try XCTUnwrap(EPUBGeometryJumpTarget.range(for: geometry, sectionIndex: 0,
            utf16Length: content.length, sourceTextDigest: surfaces[0].sourceTextDigest))
        config.scrollToGeometryAnchor = geometry
        config.scrollTrigger = UUID()
        config.onResolvedPulseRectInSheet = { rect, _ in pulseRect = rect }
        host.rootView = NativeEPUBTextSheet(sheet: config)
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(readerScroll.readerTextSurfaces.first?.pageOrdinal, 0,
                       "An image/geometry excerpt without search text must return to its exact source page.")
        XCTAssertGreaterThan(try XCTUnwrap(pulseRect).width, 20)
        XCTAssertFalse(window.isVisible)
    }

    func testParserCacheRejectsSameSizePreservedDateAtomicReplacement() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v16-epub-replacement-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("book.epub")
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        func archive(_ text: String) throws -> Data {
            let entries = [
                ("mimetype", "application/epub+zip"),
                ("META-INF/container.xml", "<container><rootfiles><rootfile full-path='OPS/package.opf'/></rootfiles></container>"),
                ("OPS/package.opf", "<package><metadata><title>Cache fixture</title></metadata><manifest><item id='one' href='one.xhtml' media-type='application/xhtml+xml'/></manifest><spine><itemref idref='one'/></spine></package>"),
                ("OPS/one.xhtml", "<html><body><h1>Chapter</h1><p>\(text)</p></body></html>")
            ]
            return try MarginZipArchive.archive(entries: entries.map { MarginZipEntry(path: $0.0, data: Data($0.1.utf8), modifiedAt: stamp) }, compress: false)
        }
        let firstBytes = try archive("AAAA source")
        let secondBytes = try archive("BBBB source")
        XCTAssertEqual(firstBytes.count, secondBytes.count)
        try firstBytes.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        let before = try XCTUnwrap(NativeReaderSourceVersion(url: file))
        XCTAssertTrue(try XCTUnwrap(NativeEPUBParser.parseBook(at: file)).sections[0].plainText.contains("AAAA source"))
        try secondBytes.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        let after = try XCTUnwrap(NativeReaderSourceVersion(url: file))
        XCTAssertEqual(before.byteCount, after.byteCount)
        XCTAssertEqual(before.modifiedAt, after.modifiedAt)
        XCTAssertNotEqual(before.inode, after.inode)
        let replaced = try XCTUnwrap(NativeEPUBParser.parseBook(at: file))
        XCTAssertTrue(replaced.sections[0].plainText.contains("BBBB source"))
        XCTAssertFalse(replaced.sections[0].plainText.contains("AAAA source"))
    }

    func testWeightedRailSeekRoundTripsAtChapterBoundariesAndWithinChapter() throws {
        let center = EPUBReaderNavigationCenter()
        let sections = [100, 900, 300].enumerated().map { index, length in
            EPUBSection(id: "s\(index)", index: index, title: "Chapter \(index + 1)", archivePath: "s\(index).xhtml",
                        blocks: [], plainText: String(repeating: "a", count: length))
        }
        center.register(documentID: "book", sections: sections)
        let metadata = try XCTUnwrap(center.sections["book"])
        XCTAssertEqual(metadata.count, 3)
        XCTAssertEqual(metadata[0].endFraction, 100.0 / 1_300, accuracy: 0.000_001)
        XCTAssertEqual(metadata.last?.endFraction, 1)
        for entry in metadata {
            for fraction in [0.0, 0.2, 0.5, 0.99] {
                let global = entry.startFraction + (entry.endFraction - entry.startFraction) * fraction
                let destination = try XCTUnwrap(center.destination(documentID: "book", bookProgress: global))
                XCTAssertEqual(destination.sectionIndex, entry.sectionIndex)
                XCTAssertEqual(destination.fraction, fraction, accuracy: 0.000_001)
            }
        }
        XCTAssertEqual(center.destination(documentID: "book", bookProgress: 1)?.sectionIndex, 2)
        XCTAssertEqual(center.destination(documentID: "book", bookProgress: 1)?.fraction, 1)
        center.seek(documentID: "book", bookProgress: 0.5)
        guard case let .seek(index, fraction) = center.request?.action else { return XCTFail("Missing native seek request") }
        XCTAssertEqual(index, 1)
        XCTAssertEqual(fraction, 550.0 / 900, accuracy: 0.000_001)
    }

    func testViewportPageMapPreservesOverlapAndIncludesPartialFinalPage() {
        let layout = EPUBViewportPagination(contentHeight: 2_400, viewportHeight: 240)
        XCTAssertEqual(layout.maximumOffset, 2_160)
        XCTAssertLessThan(layout.stride, 240)
        XCTAssertEqual(layout.pageIndex(at: layout.maximumOffset), layout.pageCount - 1)
        XCTAssertEqual(layout.offset(for: layout.pageCount - 1), layout.maximumOffset)
        XCTAssertEqual(layout.fraction(at: 1_080), 0.5, accuracy: 0.000_001)
        XCTAssertEqual(EPUBViewportPagination(contentHeight: 10, viewportHeight: 240).pageCount, 1)
        XCTAssertEqual(EPUBViewportPagination(contentHeight: .nan, viewportHeight: .infinity).pageCount, 1)
    }

    func testOrderedListPreservesExtremeStartAndExplicitValues() {
        let html = "<ol START='\(Int.min)'><li>A</li><li>B</li><li VALUE=\(Int.max)>C</li><li>D</li><li value='-2'>E</li></ol>"
        let parsed = NativeEPUBParser.parseXHTMLSection(html: html, sectionArchivePath: "chapter.xhtml")
        let numbers = parsed.blocks.compactMap { block -> Int? in
            guard case let .listItem(true, index, _) = block.kind else { return nil }
            return index
        }
        XCTAssertEqual(numbers, [Int.min, Int.min + 1, Int.max, Int.max, -2])
    }

    func testCompressedEPUBMemberRoundTripsAcrossBufferGrowth() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        defer { try? FileManager.default.removeItem(at: url) }
        let content = Data(String(repeating: "章节段落\n", count: 25_000).utf8)
        let archive = try MarginZipArchive.archive(entries: [
            MarginZipEntry(path: "chapter.xhtml", data: content),
            MarginZipEntry(path: "empty.xhtml", data: Data())
        ], compress: true)
        XCTAssertLessThan(archive.count, content.count)
        try archive.write(to: url)
        let reader = try XCTUnwrap(EPUBArchiveReader(url: url))
        XCTAssertEqual(reader.extractData(at: "chapter.xhtml"), content)
        XCTAssertEqual(reader.extractData(at: "empty.xhtml"), Data())
    }

    func testOrderedListStartAndOverridesAndScientificInlineFormattingSurviveParsing() throws {
        let html = "<ol start='5'><li><p>Five</p></li><li value='9'>Nine</li><li>Ten</li></ol><p>H<sub>2</sub>O, x<sup>2</sup>, <del>removed</del> and normal.</p>"
        let parsed = NativeEPUBParser.parseXHTMLSection(html: html, sectionArchivePath: "OPS/chapter.xhtml")
        let numbers = parsed.blocks.compactMap { block -> Int? in
            guard case let .listItem(ordered, index, _) = block.kind, ordered else { return nil }
            return index
        }
        XCTAssertEqual(numbers, [5, 9, 10])
        let runs = try XCTUnwrap(parsed.blocks.last).runs
        XCTAssertTrue(runs.contains { $0.text == "2" && $0.baselineShift < 0 && $0.fontScale < 1 })
        XCTAssertTrue(runs.contains { $0.text == "2" && $0.baselineShift > 0 && $0.fontScale < 1 })
        XCTAssertTrue(runs.contains { $0.text == "removed" && $0.isStrikethrough })
        XCTAssertEqual(runs.last?.baselineShift, 0)
        XCTAssertEqual(runs.last?.fontScale, 1)
        XCTAssertEqual(runs.last?.isStrikethrough, false)
    }
    func testRepeatedSentenceSelectionKeepsItsExactUTF16SourceAnchor() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v16-epub-anchor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("source.epub")
        try Data("revision one".utf8).write(to: file)
        let version = try XCTUnwrap(NativeReaderSourceVersion(url: file))
        let text = "repeat\nsecond repeat and 🙂" as NSString
        let selected = text.range(of: " repeat ", options: .backwards)
        let anchor = try XCTUnwrap(EPUBExcerptTextAnchor.capture(selection: selected, selectedText: text.substring(with: selected),
                                                                sectionIndex: 2, version: version))
        let range = try XCTUnwrap(anchor.verifiedRange(in: text, excerptText: "repeat", sectionIndex: 2, version: version))
        XCTAssertEqual(range, text.range(of: "repeat", options: .backwards))
        XCTAssertNotEqual(range.location, text.range(of: "repeat").location)
        XCTAssertNil(anchor.verifiedRange(in: text, excerptText: "repeat", sectionIndex: 1, version: version))
        let database = try MarginDatabase(path: directory.appendingPathComponent("anchors.sqlite").path)
        anchor.save(excerptID: "repeated-sentence", database: database)
        XCTAssertEqual(EPUBExcerptTextAnchor.load(excerptID: "repeated-sentence", database: database), anchor)
        try Data("changed source bytes".utf8).write(to: file)
        XCTAssertNil(anchor.verifiedRange(in: text, excerptText: "repeat", sectionIndex: 2, version: NativeReaderSourceVersion(url: file)))
    }

    func testListContinuationDoesNotAcquireASecondBullet() {
        let parsed = NativeEPUBParser.parseXHTMLSection(
            html: "<ul><li><p>One item.</p><p>A continuation.</p></li><li>Next item.</li></ul>",
            sectionArchivePath: "chapter.xhtml"
        )
        XCTAssertEqual(parsed.blocks.map(\.isListContinuation), [false, true, false])
        XCTAssertEqual(parsed.blocks.map(\.plainText), ["One item.", "A continuation.", "Next item."])
    }

    func testTallImageAttachmentPreservesLogicalWidthWhileRasterIsBounded() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 4_000, bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 4_000))
        let source = try XCTUnwrap(context.makeImage())
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: source).representation(using: .png, properties: [:]))
        try await withEPUBBuilderFixture(entries: [MarginZipEntry(path: "portrait.png", data: png)]) { reader, archive, store in
            let downsampled = try XCTUnwrap(archive.extractImage(at: "portrait.png", maxPixelDimension: 1_000))
            XCTAssertEqual(downsampled.size.width, 400, accuracy: 0.5)
            XCTAssertEqual(downsampled.size.height, 4_000, accuracy: 0.5)
            XCTAssertLessThanOrEqual(downsampled.representations.map { max($0.pixelsWide, $0.pixelsHigh) }.max() ?? 0, 1_000)
            let retainedDecode = try XCTUnwrap(downsampled.representations.first as? NSBitmapImageRep)
            let retainedDecodeCG = try XCTUnwrap(retainedDecode.cgImage)
            XCTAssertEqual(downsampled.representations.count, 1)
            XCTAssertLessThanOrEqual(max(retainedDecodeCG.width, retainedDecodeCG.height), 1_000)
            XCTAssertEqual(downsampled.cacheMode, .never)
            let section = EPUBSection(id: "portrait", index: 0, title: "Portrait", archivePath: "one.xhtml",
                blocks: [EPUBContentBlock(kind: .image(archivePath: "portrait.png", alt: ""))], plainText: "")
            for theme in [ThemePreset.lightWhite, .darkBlack] {
                let rendered = reader.buildSectionAttributedString(section: section, archive: archive, excerpts: [],
                    palette: MarginTokens.palette(for: theme), paperBackground: MarginTokens.readerPaperBackground(for: theme),
                    theme: theme, preserveImageColors: false, zoomScale: 1, typography: EPUBTypographySettings(store: store),
                    contentWidth: 500 / 0.9, imageMaxHeight: .greatestFiniteMagnitude, searchQuery: "", recallMaskEnabled: false)
                let attachment = try XCTUnwrap(rendered.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
                let image = try XCTUnwrap(attachment.image)
                XCTAssertEqual(image.size.width, 400, accuracy: 0.5)
                XCTAssertEqual(image.size.height, 4_000, accuracy: 0.5)
                XCTAssertLessThanOrEqual(image.representations.map { max($0.pixelsWide, $0.pixelsHigh) }.max() ?? 0, 4_096)
                let retainedAttachment = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
                let retainedAttachmentCG = try XCTUnwrap(retainedAttachment.cgImage)
                XCTAssertEqual(image.representations.count, 1)
                XCTAssertLessThanOrEqual(max(retainedAttachmentCG.width, retainedAttachmentCG.height), 4_096)
                XCTAssertEqual(image.cacheMode, .never)
                let storage = NSTextStorage(attributedString: rendered)
                let manager = NSLayoutManager()
                let container = NSTextContainer(size: NSSize(width: 600, height: 5_000))
                container.lineFragmentPadding = 0
                storage.addLayoutManager(manager)
                manager.addTextContainer(container)
                manager.ensureLayout(for: container)
                let actualGlyphBounds = manager.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container)
                XCTAssertEqual(actualGlyphBounds.width, 400, accuracy: 1,
                               "The actual native attachment glyph must use logical width, not thumbnail pixels.")
            }
        }
        let jpeg = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, source, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let rotated = try XCTUnwrap(EPUBImageDecoder.image(data: jpeg as Data, maximumPixelDimension: 1_000,
            fitting: CGSize(width: 500, height: 5_000)))
        XCTAssertEqual(rotated.size.width, 500, accuracy: 0.5)
        XCTAssertEqual(rotated.size.height, 50, accuracy: 0.5)
    }

    func testEPUBRecallMaskWinsOverSearchAndLinksWithoutChangingSourceInEveryTheme() async throws {
        try await withEPUBBuilderFixture { reader, archive, store in
            let answer = "masked answer"
            let blocks = [
                EPUBContentBlock(kind: .paragraph, runs: [EPUBInlineRun(text: "Before "),
                    EPUBInlineRun(text: answer, isUnderline: true, linkHref: "https://example.org/one", isStrikethrough: true),
                    EPUBInlineRun(text: " after.")]),
                EPUBContentBlock(kind: .paragraph, runs: [EPUBInlineRun(text: "Again "),
                    EPUBInlineRun(text: answer, isUnderline: true, linkHref: "https://example.org/two", isStrikethrough: true),
                    EPUBInlineRun(text: " end.")])
            ]
            let plain = "Before \(answer) after.\nAgain \(answer) end.\n"
            let section = EPUBSection(id: "recall", index: 0, title: "Recall", archivePath: "one.xhtml",
                                      blocks: blocks, plainText: plain)
            let excerpt = Excerpt(studySetID: "fixture", documentID: "fixture", pageIndex: 0, text: answer, colorIndex: 2)
            let first = (plain as NSString).range(of: answer)
            let second = (plain as NSString).range(of: answer, options: .backwards)
            let originalDigest = EPUBRichTextSourceFingerprint(plainText: plain).digest
            for theme in ThemePreset.allCases {
                @MainActor func render(_ recall: Bool) -> NSAttributedString {
                    reader.buildSectionAttributedString(section: section, archive: archive, excerpts: [excerpt],
                        palette: MarginTokens.palette(for: theme), paperBackground: MarginTokens.readerPaperBackground(for: theme),
                        theme: theme, preserveImageColors: true, zoomScale: 1, typography: EPUBTypographySettings(store: store),
                        contentWidth: 600, imageMaxHeight: .greatestFiniteMagnitude, searchQuery: answer,
                        recallMaskEnabled: recall, anchoredRanges: [excerpt.id: second])
                }
                let masked = render(true)
                XCTAssertEqual(masked.string, plain)
                XCTAssertEqual(EPUBRichTextSourceFingerprint(plainText: masked.string).digest, originalDigest)
                for offset in second.location..<NSMaxRange(second) {
                    let attributes = masked.attributes(at: offset, effectiveRange: nil)
                    let foreground = try XCTUnwrap(attributes[.foregroundColor] as? NSColor)
                    let background = try XCTUnwrap(attributes[.backgroundColor] as? NSColor)
                    XCTAssertTrue(foreground.isEqual(background), "Search must not expose an answer in \(theme).")
                    XCTAssertNil(attributes[.link])
                    XCTAssertEqual(attributes[.underlineStyle] as? Int, 0)
                    XCTAssertEqual(attributes[.strikethroughStyle] as? Int, 0)
                    XCTAssertNil(attributes[.underlineColor])
                    XCTAssertNil(attributes[.strikethroughColor])
                }
                XCTAssertNotNil(masked.attribute(.link, at: first.location, effectiveRange: nil),
                                "An exact anchor must not mask the first repeated occurrence.")
                let restored = render(false)
                XCTAssertNotNil(restored.attribute(.link, at: second.location, effectiveRange: nil))
                XCTAssertNotEqual(restored.attribute(.strikethroughStyle, at: second.location, effectiveRange: nil) as? Int, 0)
                XCTAssertEqual(EPUBRichTextSourceFingerprint(plainText: restored.string).digest, originalDigest)
            }
        }
    }

    func testGeometryExcerptJumpRejectsMismatchedSourceAndPreservesPersistedOffset() throws {
        let text = "first paragraph\nsecond source anchor 🙂"
        let fingerprint = EPUBRichTextSourceFingerprint(plainText: text)
        let offset = (text as NSString).range(of: "source").location
        let geometry = ReaderTextGeometryAnchor(sectionIndex: 3, utf16Length: fingerprint.utf16Length,
            sourceTextDigest: fingerprint.digest, points: [], rectCorners: [[
                ReaderTextAnchorPoint(utf16Offset: offset, dxInLineHeights: 0, dyInLineHeights: 0)
            ]])
        let excerpt = Excerpt(studySetID: "fixture", documentID: "fixture", pageIndex: 3,
                              kind: .rectImage, text: "", textGeometryAnchor: geometry)
        let decoded = try JSONDecoder().decode(Excerpt.self, from: JSONEncoder().encode(excerpt))
        let restored = try XCTUnwrap(decoded.textGeometryAnchor)
        XCTAssertEqual(EPUBGeometryJumpTarget.range(for: restored, sectionIndex: 3,
            utf16Length: fingerprint.utf16Length, sourceTextDigest: fingerprint.digest)?.location, offset)
        XCTAssertNil(EPUBGeometryJumpTarget.range(for: restored, sectionIndex: 2,
            utf16Length: fingerprint.utf16Length, sourceTextDigest: fingerprint.digest))
        XCTAssertNil(EPUBGeometryJumpTarget.range(for: restored, sectionIndex: 3,
            utf16Length: fingerprint.utf16Length + 1, sourceTextDigest: fingerprint.digest))
        XCTAssertNil(EPUBGeometryJumpTarget.range(for: restored, sectionIndex: 3,
            utf16Length: fingerprint.utf16Length, sourceTextDigest: "replaced"))
    }

    private func withEPUBBuilderFixture(
        entries: [MarginZipEntry] = [],
        body: (NativeEPUBRendererView, EPUBArchiveReader, MarginWorkspaceStore) throws -> Void
    ) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v16-epub-build-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("fixture.epub")
        try MarginZipArchive.archive(entries: entries, compress: false).write(to: file)
        let archive = try XCTUnwrap(EPUBArchiveReader(url: file))
        let document = MarginDocument(title: "EPUB builder fixture", filePath: file.path, format: .epub, pageCount: 1)
        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        try database.upsertDocument(document)
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        do {
            try body(NativeEPUBRendererView(store: store, document: document), archive, store)
            try await store.flushPendingPreferences()
            try await store.flushPendingReaderProgress()
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        } catch {
            try? await store.flushPendingPreferences()
            try? await store.flushPendingReaderProgress()
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
            throw error
        }
    }

}
