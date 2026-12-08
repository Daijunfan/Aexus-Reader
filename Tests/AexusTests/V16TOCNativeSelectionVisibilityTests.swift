import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import XCTest
@testable import ReaderEngine

/// Real PDFKit selections in an unattached PDFView; no NSWindow is created or displayed.
/// Authored by static inspection for M11. Only Manager executes these tests.
@MainActor
final class V16TOCNativeSelectionVisibilityTests: XCTestCase {
    func testNativeCurrentSelectionRejectsAnOffscreenUnionGap() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let document = try makeThreeLinePDF()
        let page = try XCTUnwrap(document.page(at: 0))
        let upper = try selection(named: "UpperOnly", on: page)
        let middle = try selection(named: "MiddleOnly", on: page)
        let lower = try selection(named: "LowerOnly", on: page)
        let view = makePDFView(document: document)

        // Navigate to real middle text before replacing the native selection. The
        // outer lines are 1,000 page points away, well outside this 280-point view.
        view.go(to: middle)
        view.layoutSubtreeIfNeeded()
        view.layoutDocumentView()
        let outer = PDFSelection(document: document)
        outer.add([upper, lower])
        view.setCurrentSelection(outer, animate: false)

        let current = try XCTUnwrap(view.currentSelection)
        let currentText = try XCTUnwrap(current.string)
        XCTAssertTrue(currentText.contains("UpperOnly"))
        XCTAssertTrue(currentText.contains("LowerOnly"))
        XCTAssertFalse(currentText.contains("MiddleOnly"), "The native selection must stay disjoint.")
        XCTAssertTrue(view.currentPage === page)
        XCTAssertEqual(view.scaleFactor, 1, accuracy: 0.0001)

        // Check the actual native geometry after setCurrentSelection, so a broken
        // fixture or a navigation/layout change cannot make the regression pass.
        let viewport = view.bounds
        XCTAssertGreaterThan(viewport.width, 1)
        XCTAssertGreaterThan(viewport.height, 1)
        let middleInView = view.convert(middle.bounds(for: page), from: page)
        XCTAssertTrue(viewport.intersects(middleInView), "The viewport must be in the unselected gap.")
        let lines = current.selectionsByLine()
        XCTAssertGreaterThanOrEqual(lines.count, 2)
        for line in lines {
            XCTAssertTrue(line.pages.contains(where: { $0 === page }))
            let rect = line.bounds(for: page)
            XCTAssertFalse(rect.isNull)
            XCTAssertGreaterThan(rect.width, 0)
            XCTAssertGreaterThan(rect.height, 0)
            XCTAssertFalse(viewport.intersects(view.convert(rect, from: page)),
                           "Every actual selected line must be outside the viewport.")
        }
        let enclosingBounds = view.convert(current.bounds(for: page), from: page)
        XCTAssertTrue(viewport.intersects(enclosingBounds),
                      "The old whole-selection bounds must cross the viewport for this regression.")

        XCTAssertNil(view.firstVisibleSelectedPage,
                     "An empty gap inside a selection's enclosing bounds is not selected text.")
        XCTAssertFalse(view.hasVisibleCurrentSelection)

        // A genuine visible line must still accept its page, including when other
        // selected lines on that same page remain offscreen.
        view.setCurrentSelection(middle, animate: false)
        XCTAssertTrue(view.firstVisibleSelectedPage === page)
        XCTAssertTrue(view.hasVisibleCurrentSelection)

        let mixed = PDFSelection(document: document)
        mixed.add([upper, middle, lower])
        view.setCurrentSelection(mixed, animate: false)
        XCTAssertTrue(view.firstVisibleSelectedPage === page)
        XCTAssertTrue(view.hasVisibleCurrentSelection)

        view.clearSelection()
        XCTAssertNil(view.currentSelection)
        XCTAssertNil(view.firstVisibleSelectedPage)
        XCTAssertFalse(view.hasVisibleCurrentSelection)
    }

    private func selection(named marker: String, on page: PDFPage) throws -> PDFSelection {
        let pageText = try XCTUnwrap(page.string) as NSString
        let range = pageText.range(of: marker)
        let selected = range.location == NSNotFound ? nil : page.selection(for: range)
        return try XCTUnwrap(selected, "The CoreText fixture must contain searchable text: \(marker)")
    }

    private func makePDFView(document: PDFDocument) -> PDFView {
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 420, height: 280))
        view.displayMode = .singlePage
        view.displaysPageBreaks = false
        view.autoScales = false
        view.minScaleFactor = 0.25
        view.maxScaleFactor = 5
        view.document = document
        view.scaleFactor = 1
        if let firstPage = document.page(at: 0) { view.go(to: firstPage) }
        view.layoutSubtreeIfNeeded()
        view.layoutDocumentView()
        return view
    }

    private func makeThreeLinePDF() throws -> PDFDocument {
        let bytes = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 600, height: 2_400)
        let consumer = try XCTUnwrap(CGDataConsumer(data: bytes as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 16, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        let lines: [(String, CGFloat)] = [
            ("UpperOnly", 2_200),
            ("MiddleOnly", 1_200),
            ("LowerOnly", 200)
        ]
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(mediaBox)
        for (text, baseline) in lines {
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: 48, y: baseline)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            CTLineDraw(line, context)
        }
        context.endPDFPage()
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: bytes as Data))
        XCTAssertEqual(document.pageCount, 1)
        return document
    }
}
