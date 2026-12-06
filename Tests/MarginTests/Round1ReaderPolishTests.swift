import AppKit
import CoreGraphics
import Foundation
import PDFKit
import XCTest
@testable import MarginCore
@testable import MarginUI
@testable import ReaderEngine

@MainActor
final class Round1ReaderPolishTests: XCTestCase {

    // MARK: - 1. Two-page spread badge formatting

    func testTwoPageSpreadBadgeFormatsRangeAndSingleLastPage() {
        XCTAssertEqual(
            ReaderPageNavigationModel.pageRangeText(pageIndex: 0, pageCount: 3, isTwoPage: true),
            "1-2 / 3"
        )
        XCTAssertEqual(
            ReaderPageNavigationModel.pageRangeText(pageIndex: 1, pageCount: 3, isTwoPage: true),
            "1-2 / 3"
        )
        XCTAssertEqual(
            ReaderPageNavigationModel.pageRangeText(pageIndex: 2, pageCount: 3, isTwoPage: true),
            "3 / 3"
        )
        XCTAssertEqual(
            ReaderPageNavigationModel.pageRangeText(pageIndex: 0, pageCount: 1, isTwoPage: true),
            "1 / 1"
        )
        XCTAssertEqual(
            ReaderPageNavigationModel.pageRangeText(pageIndex: 2, pageCount: 4, isTwoPage: true),
            "3-4 / 4"
        )
        XCTAssertEqual(
            ReaderPageNavigationModel.pageRangeText(pageIndex: 0, pageCount: 3, isTwoPage: false),
            "1 / 3"
        )
    }

    func testTwoPageSpreadBookModeCoverStandsAlone() {
        XCTAssertEqual(
            ReaderPageNavigationModel.pageRangeText(pageIndex: 0, pageCount: 4, isTwoPage: true, displaysAsBook: true),
            "1 / 4"
        )
        XCTAssertEqual(
            ReaderPageNavigationModel.pageRangeText(pageIndex: 1, pageCount: 4, isTwoPage: true, displaysAsBook: true),
            "2-3 / 4"
        )
        XCTAssertEqual(
            ReaderPageNavigationModel.pageRangeText(pageIndex: 3, pageCount: 4, isTwoPage: true, displaysAsBook: true),
            "4 / 4"
        )
    }

    // MARK: - 2. Dark mode color image preservation

    func testDarkModePreservesColorImageWithWhiteBackground() throws {
        let colorScreenshot = try makeTestImage(width: 64, height: 64) { ctx in
            // White background border (triggers hasLightPaperBackground == true)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            // Vibrant color UI / chart content inside
            ctx.setFillColor(CGColor(red: 0.15, green: 0.45, blue: 0.95, alpha: 1))
            ctx.fill(CGRect(x: 12, y: 12, width: 20, height: 40))
            ctx.setFillColor(CGColor(red: 0.95, green: 0.25, blue: 0.20, alpha: 1))
            ctx.fill(CGRect(x: 34, y: 12, width: 18, height: 40))
        }

        XCTAssertTrue(PDFThemeFilterPipeline.hasLightPaperBackground(colorScreenshot))
        XCTAssertFalse(PDFThemeFilterPipeline.isPredominantlyMonochrome(colorScreenshot))
        XCTAssertFalse(
            PDFThemeFilterPipeline.shouldFilterStandaloneImage(
                colorScreenshot, for: .darkBlack, preserveImageColors: true
            ),
            "Colorful image with white border must NOT be inverted in dark mode when preserveImageColors is true."
        )
        XCTAssertTrue(
            PDFThemeFilterPipeline.shouldFilterStandaloneImage(
                colorScreenshot, for: .darkBlack, preserveImageColors: false
            ),
            "When user explicitly disables preserveImageColors in dark mode, filtering is allowed."
        )
    }

    func testDarkModeAdaptsMonochromeWhitePaperScan() throws {
        let bwScan = try makeTestImage(width: 64, height: 64) { ctx in
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            ctx.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1))
            ctx.fill(CGRect(x: 10, y: 20, width: 44, height: 6))
            ctx.fill(CGRect(x: 10, y: 34, width: 38, height: 6))
        }

        XCTAssertTrue(PDFThemeFilterPipeline.hasLightPaperBackground(bwScan))
        XCTAssertTrue(PDFThemeFilterPipeline.isPredominantlyMonochrome(bwScan))
        XCTAssertTrue(
            PDFThemeFilterPipeline.shouldFilterStandaloneImage(
                bwScan, for: .darkBlack, preserveImageColors: true
            )
        )
    }

    // MARK: - 3. Immersive top safe content inset

    func testImmersiveTopSafeContentInsetClearsFloatingCapsule() {
        let windowedInset = V16ChromeImmersiveControls.topSafeContentInset(isWindowFullScreen: false)
        let fullscreenInset = V16ChromeImmersiveControls.topSafeContentInset(isWindowFullScreen: true)
        XCTAssertGreaterThanOrEqual(windowedInset, 50)
        XCTAssertGreaterThanOrEqual(fullscreenInset, 82)
        XCTAssertGreaterThan(fullscreenInset, windowedInset)
    }

    // MARK: - 4. Synchronous thumbnail first-paint for headless/snapshot grids

    func testThumbnailSynchronousIfNeededRendersAllPagesImmediately() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("round1-thumb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let pdfURL = tmpDir.appendingPathComponent("three-page.pdf")
        try writeThreePagePDF(to: pdfURL)

        let cache = ReaderPageThumbnailCache.shared
        cache.invalidate(filePath: pdfURL.path)

        for page in 0..<3 {
            let image = cache.thumbnailSynchronousIfNeeded(
                for: pdfURL.path,
                pageIndex: page,
                theme: .lightWhite,
                preserveImageColors: true
            )
            XCTAssertNotNil(image, "Page \(page) thumbnail must render synchronously on first switch without blank placeholder.")
        }
        cache.invalidate(filePath: pdfURL.path)
    }

    // MARK: - 5. TOC active chapter highlight with same-page multiple headings

    func testTOCActiveChapterHighlightsFirstHeadingOnSamePage() {
        let toc: [TOCItem] = [
            TOCItem(id: "h1", title: "Chapter 1", pageIndex: 0, level: 0, children: [
                TOCItem(id: "h1-1", title: "1.1 Intro", pageIndex: 0, level: 1),
                TOCItem(id: "h1-2", title: "1.2 Details", pageIndex: 0, level: 1)
            ]),
            TOCItem(id: "h2", title: "Chapter 2", pageIndex: 2, level: 0)
        ]
        let allVisible: Set<String> = ["h1", "h1-1", "h1-2", "h2"]

        // On page 0 (which has 3 headings), highlight the FIRST heading on page 0.
        XCTAssertEqual(
            ReaderSideDrawerView.resolveActiveChapterID(in: toc, currentPage: 0, visibleItemIDs: allVisible),
            "h1"
        )

        // On page 1 (which has no headings of its own), highlight the LAST heading from preceding page 0.
        XCTAssertEqual(
            ReaderSideDrawerView.resolveActiveChapterID(in: toc, currentPage: 1, visibleItemIDs: allVisible),
            "h1-2"
        )

        // When children on page 0 are collapsed, highlight visible parent "h1".
        XCTAssertEqual(
            ReaderSideDrawerView.resolveActiveChapterID(in: toc, currentPage: 1, visibleItemIDs: ["h1", "h2"]),
            "h1"
        )

        // On page 2, highlight Chapter 2.
        XCTAssertEqual(
            ReaderSideDrawerView.resolveActiveChapterID(in: toc, currentPage: 2, visibleItemIDs: allVisible),
            "h2"
        )
    }

    // MARK: - Helpers

    private func makeTestImage(
        width: Int,
        height: Int,
        draw: (CGContext) -> Void
    ) throws -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "Round1ReaderPolishTests", code: 1)
        }
        draw(ctx)
        return try XCTUnwrap(ctx.makeImage())
    }

    private func writeThreePagePDF(to url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 320, height: 420)
        guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "Round1ReaderPolishTests", code: 2)
        }
        for page in 0..<3 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(mediaBox)
            ctx.setFillColor(CGColor(red: 0.12, green: 0.12, blue: 0.15, alpha: 1))
            ctx.fill(CGRect(x: 32, y: 340 - CGFloat(page * 20), width: 220, height: 18))
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }
}
