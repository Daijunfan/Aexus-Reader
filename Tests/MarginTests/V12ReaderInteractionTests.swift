import XCTest
import AppKit
import CoreGraphics
import PDFKit
@testable import ReaderEngine
@testable import MarginCore

final class V12ReaderInteractionTests: XCTestCase {
    @MainActor
    func testNativePDFAndOverlayEventDelivery() throws {
        let report = try ReaderInteractionDiagnostics.run(pageCount: 12)
        for check in report.checks {
            XCTAssertTrue(check.passed, "\(check.name): \(check.detail), \(check.measurements)")
        }
        XCTAssertTrue(report.passed)
        XCTAssertEqual(report.pageCount, 12)
        XCTAssertGreaterThan(report.scaleAfter, report.scaleBefore)
        XCTAssertFalse(report.nativeHitTarget.contains("MarginInteractivePDFView"))
        XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)
        XCTAssertTrue(NSApplication.shared.windows.allSatisfy { !$0.isVisible })
    }

    @MainActor
    func testZoomKeyEquivalentBelongsOnlyToFocusedNoneditableReader() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 820, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 820, height: 600))
        window.contentView = host
        defer { window.contentView = nil; window.close() }

        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 900, height: 1_200)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let left = MarginInteractivePDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        let right = MarginInteractivePDFView(frame: CGRect(x: 420, y: 0, width: 400, height: 600))
        for pdf in [left, right] {
            pdf.document = try XCTUnwrap(PDFDocument(data: data as Data))
            pdf.minScaleFactor = 0.25
            pdf.maxScaleFactor = 5
            host.addSubview(pdf)
            pdf.beginManualZoom()
            pdf.scaleFactor = 1
            pdf.layoutDocumentView()
        }
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "+", charactersIgnoringModifiers: "+", isARepeat: false, keyCode: 24
        ))

        XCTAssertTrue(window.makeFirstResponder(right))
        let leftBefore = left.scaleFactor
        let rightBefore = right.scaleFactor
        XCTAssertFalse(left.performKeyEquivalent(with: event))
        XCTAssertEqual(left.scaleFactor, leftBefore, accuracy: 0.0001)
        XCTAssertTrue(right.performKeyEquivalent(with: event))
        XCTAssertGreaterThan(right.scaleFactor, rightBefore)

        XCTAssertTrue(window.makeFirstResponder(left))
        XCTAssertTrue(left.performKeyEquivalent(with: event))
        XCTAssertGreaterThan(left.scaleFactor, leftBefore)

        let editor = NSTextView(frame: CGRect(x: 20, y: 20, width: 200, height: 80))
        editor.isEditable = true
        left.addSubview(editor)
        XCTAssertTrue(window.makeFirstResponder(editor))
        let editedPaneScale = left.scaleFactor
        XCTAssertFalse(left.performKeyEquivalent(with: event), "Editable PDF widgets keep their own shortcuts.")
        XCTAssertFalse(right.performKeyEquivalent(with: event))
        XCTAssertEqual(left.scaleFactor, editedPaneScale, accuracy: 0.0001)

        let search = NSTextView(frame: CGRect(x: 20, y: 510, width: 300, height: 30))
        search.isEditable = true
        host.addSubview(search)
        XCTAssertTrue(window.makeFirstResponder(search))
        XCTAssertFalse(left.performKeyEquivalent(with: event), "Reader must not consume a search-field shortcut.")
        XCTAssertFalse(right.performKeyEquivalent(with: event))
        XCTAssertFalse(window.isVisible)
    }

    @MainActor
    func testSpacePanResetsOnFocusLossAndRebindsAfterWindowMove() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let frame = CGRect(x: 0, y: 0, width: 600, height: 480)
        let first = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let second = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        first.isReleasedWhenClosed = false
        second.isReleasedWhenClosed = false
        let firstHost = NSView(frame: frame), secondHost = NSView(frame: frame)
        first.contentView = firstHost
        second.contentView = secondHost
        defer {
            first.contentView = nil; second.contentView = nil
            first.close(); second.close()
        }
        let pdf = MarginInteractivePDFView(frame: frame)
        firstHost.addSubview(pdf)
        @MainActor func holdSpace(in window: NSWindow) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ",
                isARepeat: false, keyCode: 49
            ))
            pdf.keyDown(with: event)
            XCTAssertTrue(pdf.isHandPanActive)
        }
        let center = NotificationCenter.default
        try holdSpace(in: first)
        center.post(name: NSWindow.didResignKeyNotification, object: second)
        XCTAssertTrue(pdf.isHandPanActive, "Unrelated window must not reset held space.")
        center.post(name: NSWindow.didResignKeyNotification, object: first)
        XCTAssertFalse(pdf.isHandPanActive)
        try holdSpace(in: first)
        center.post(name: NSApplication.didResignActiveNotification, object: app)
        XCTAssertFalse(pdf.isHandPanActive, "Application focus loss must reset without keyUp.")
        pdf.removeFromSuperview()
        secondHost.addSubview(pdf)
        try holdSpace(in: second)
        center.post(name: NSWindow.didResignKeyNotification, object: first)
        XCTAssertTrue(pdf.isHandPanActive, "The old window observer must be removed.")
        center.post(name: NSWindow.didResignKeyNotification, object: second)
        XCTAssertFalse(pdf.isHandPanActive)
        XCTAssertFalse(first.isVisible)
        XCTAssertFalse(second.isVisible)
        XCTAssertEqual(app.activationPolicy(), .prohibited)
    }

    func testTileCacheNeverRetainsOversizedRaster() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v12-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("large-page.pdf")
        var box = CGRect(x: 0, y: 0, width: 1_000, height: 1_000)
        let consumer = try XCTUnwrap(CGDataConsumer(url: url as CFURL))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
        let cache = AsyncPDFTileCache(maxCostMegabytes: 8, laneCount: 1)
        let done = expectation(description: "background raster completes")
        let key = PDFTileKey(filePath: url.path, pageIndex: 0, scale: 3, backingScale: 2)
        cache.renderTileAsync(key: key) { image in
            XCTAssertNotNil(image, "The consumer still receives an oversized requested image.")
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 15)
        XCTAssertLessThanOrEqual(cache.cacheStats.totalBytes, 8 * 1_024 * 1_024)
        XCTAssertNil(cache.cachedImage(for: key), "Oversized imagery must not exceed the hard cache budget.")
        cache.purgeAll()
    }
}
