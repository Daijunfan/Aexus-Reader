import AppKit
import CoreGraphics
import PDFKit
import SwiftUI
import XCTest
@testable import MarginCore
@testable import ReaderEngine

final class V16PDFReaderNavigationTests: XCTestCase {
    func testScrubEndpointsAndMalformedNumbersStayWithinActualDocument() {
        XCTAssertEqual(ReaderPageNavigationModel.pageIndex(fraction: 0, pageCount: 400), 0)
        XCTAssertEqual(ReaderPageNavigationModel.pageIndex(fraction: 1, pageCount: 400), 399)
        XCTAssertEqual(ReaderPageNavigationModel.pageIndex(fraction: .nan, pageCount: 400), 0)
        XCTAssertEqual(ReaderPageNavigationModel.pageIndex(fraction: -.infinity, pageCount: 400), 0)
        XCTAssertEqual(ReaderPageNavigationModel.pageIndex(fraction: 0.5, pageCount: 1), 0)
        XCTAssertEqual(ReaderPageNavigationModel.pageIndex(fraction: 0.5, pageCount: 0), 0)
        XCTAssertEqual(ReaderPageNavigationModel.pageIndex(fraction: 0.5, pageCount: .min), 0)
        XCTAssertEqual(ReaderPageNavigationModel.pageIndex(fraction: 1, pageCount: .max), Int.max - 1)
        for page in [0, 1, 17, 138, 399] {
            let fraction = ReaderPageNavigationModel.fraction(pageIndex: page, pageCount: 400)
            XCTAssertEqual(ReaderPageNavigationModel.pageIndex(fraction: fraction, pageCount: 400), page)
        }
        XCTAssertEqual(ReaderPageNavigationModel.input(" 50％ ", pageCount: 20), .progress(0.5))
        XCTAssertEqual(ReaderPageNavigationModel.input("100%", pageCount: 20), .progress(1))
        XCTAssertEqual(ReaderPageNavigationModel.input("0%", pageCount: 20), .progress(0))
        XCTAssertEqual(ReaderPageNavigationModel.input("999", pageCount: 20), .page(19))
        XCTAssertNil(ReaderPageNavigationModel.input("101%", pageCount: 20))
        XCTAssertNil(ReaderPageNavigationModel.input("NaN%", pageCount: 20))
        XCTAssertNil(ReaderPageNavigationModel.input("chapter", pageCount: 20))
    }

    func testChapterPreviewUsesDeepestHeadingAtSamePageAndDoesNotJumpAhead() {
        let child = TOCItem(id: "child", title: "Inner section", pageIndex: 4, level: 1)
        let toc = [
            TOCItem(id: "a", title: "Opening", pageIndex: 0),
            TOCItem(id: "b", title: "Chapter", pageIndex: 4, children: [child]),
            TOCItem(id: "c", title: "Later", pageIndex: 12)
        ]
        XCTAssertEqual(ReaderPageNavigationModel.chapterTitle(pageIndex: 3, toc: toc), "Opening")
        XCTAssertEqual(ReaderPageNavigationModel.chapterTitle(pageIndex: 4, toc: toc), "Inner section")
        XCTAssertEqual(ReaderPageNavigationModel.chapterTitle(pageIndex: 11, toc: toc), "Inner section")
        XCTAssertEqual(ReaderPageNavigationModel.chapterTitle(pageIndex: 12, toc: toc), "Later")
    }

    func testRotatedNoteZonesFollowPhysicalExpansionAndIncludeAllEdges() {
        let right = PageMarginExpansion.rightNoteMargin
        let ninety = SmartCropEngine.pageSpaceMargins(right, rotation: 90)
        XCTAssertEqual(ninety.top, 160)
        XCTAssertEqual(ninety.right, 0)
        let twoSeventy = SmartCropEngine.pageSpaceMargins(right, rotation: 270)
        XCTAssertEqual(twoSeventy.bottom, 160)
        let bounds = CGRect(x: -20, y: -30, width: 600, height: 900)
        let zones = ReaderPDFGeometry.marginZones(in: bounds, margins: .wideBilateralMargin)
        XCTAssertEqual(zones.count, 4)
        for zone in zones {
            XCTAssertTrue(bounds.contains(zone.rect))
            XCTAssertTrue(bounds.contains(zone.separatorStart))
            XCTAssertTrue(bounds.contains(zone.separatorEnd))
        }
    }

    func testInvalidPulseGeometryNeverProducesNonfiniteDestination() throws {
        let page = CGRect(x: 0, y: 0, width: 600, height: 900)
        let invalid = CodableRect(x: Double.infinity, y: 0, width: 30, height: 40, isNormalized: false)
        XCTAssertNil(ReaderPDFGeometry.resolvedHighlight(invalid, mediaBounds: page))
        let outside = CodableRect(x: 4, y: 4, width: 0.2, height: 0.2, isNormalized: true)
        XCTAssertNil(ReaderPDFGeometry.resolvedHighlight(outside, mediaBounds: page))
        let huge = CodableRect(x: Double.greatestFiniteMagnitude, y: 0,
                               width: Double.greatestFiniteMagnitude, height: 1, isNormalized: true)
        XCTAssertNil(ReaderPDFGeometry.resolvedHighlight(huge, mediaBounds: page))
        let focus = try XCTUnwrap(ReaderPDFGeometry.focusRect(CGRect(x: -400, y: 990, width: 20, height: 20), within: page))
        let point = ReaderPDFGeometry.destination(for: focus, within: page)
        XCTAssertTrue(point.x.isFinite && point.y.isFinite)
        XCTAssertTrue(page.contains(point))
    }

    @MainActor
    func testNativeProgressKeyboardAndVoiceOverCommitExactlyOnce() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let slider = ReaderProgressSliderNSView(frame: CGRect(x: 0, y: 0, width: 480, height: 28))
        slider.minValue = 0
        slider.maxValue = 1
        slider.doubleValue = 0.5
        slider.keyboardStep = 0.1
        slider.isEnabled = true
        var committed: [Double] = []
        slider.onCommit = { committed.append($0) }
        XCTAssertTrue(slider.accessibilityPerformIncrement())
        XCTAssertEqual(slider.doubleValue, 0.6, accuracy: 0.00001)
        XCTAssertTrue(slider.accessibilityPerformDecrement())
        XCTAssertEqual(slider.doubleValue, 0.5, accuracy: 0.00001)
        XCTAssertEqual(committed.count, 2)

        let end = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 119
        ))
        slider.keyDown(with: end)
        XCTAssertEqual(slider.doubleValue, 1)
        XCTAssertEqual(committed.count, 3)

        slider.isEnabled = false
        XCTAssertFalse(slider.accessibilityPerformDecrement())
        slider.keyDown(with: end)
        XCTAssertEqual(committed.count, 3, "A one-page/disabled rail must not navigate.")
        XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)
    }

    @MainActor
    func testNativeProgressMouseDragPreviewsContinuouslyAndCommitsOnce() async throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        for vertical in [false, true] {
            var previews: [Double] = []
            var commits: [Double] = []
            let controlSize = vertical ? CGSize(width: 22, height: 320) : CGSize(width: 480, height: 28)
            let representation = ReaderProgressNativeSlider(
                value: 0.2, isEnabled: true, keyboardStep: 0.1,
                trackColor: .gray, knobColor: .darkGray, valueDescription: "Native drag fixture",
                onPreview: { previews.append($0) }, onCommit: { commits.append($0) },
                onHover: { _ in }, onCancel: {}, vertical: vertical)
            let host = NSHostingView(rootView: representation.frame(width: controlSize.width, height: controlSize.height))
            host.frame = CGRect(x: 0, y: 0, width: 500, height: 360)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            func findSlider(_ view: NSView) -> ReaderProgressSliderNSView? {
                if let slider = view as? ReaderProgressSliderNSView { return slider }
                for child in view.subviews {
                    if let slider = findSlider(child) { return slider }
                }
                return nil
            }
            let slider = try XCTUnwrap(findSlider(host))
            let cell = try XCTUnwrap(slider.cell as? NSSliderCell)
            XCTAssertEqual(slider.isVertical, vertical)
            func knobCenter(at progress: Double) throws -> CGPoint {
                slider.doubleValue = vertical ? 1 - progress : progress
                let bitmap = try XCTUnwrap(slider.bitmapImageRepForCachingDisplay(in: slider.bounds))
                slider.cacheDisplay(in: slider.bounds, to: bitmap)
                let knob = cell.knobRect(flipped: slider.isFlipped)
                return slider.convert(CGPoint(x: knob.midX, y: knob.midY), to: nil)
            }
            let start = try knobCenter(at: 0.2)
            let middle = try knobCenter(at: 0.5)
            let end = try knobCenter(at: 0.85)
            _ = try knobCenter(at: 0.2)
            let stamp = ProcessInfo.processInfo.systemUptime
            func event(_ type: NSEvent.EventType, point: CGPoint, number: Int) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: stamp + Double(number) * 0.001,
                    windowNumber: window.windowNumber, context: nil, eventNumber: number,
                    clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            }
            let down = try event(.leftMouseDown, point: start, number: 1)
            XCTAssertGreaterThan(hypot(end.x - start.x, end.y - start.y),
                                 max(controlSize.width, controlSize.height) * 0.5,
                                 "The fixture must drag between distinct native knob positions.")
            if vertical { XCTAssertEqual(start.x, end.x, accuracy: 0.5) }
            else { XCTAssertEqual(start.y, end.y, accuracy: 0.5) }

            // Exercise the production responder callbacks with local native events.
            // The view stays hidden and no event enters the system-wide queue.
            let began = ProcessInfo.processInfo.systemUptime
            slider.mouseDown(with: down)
            XCTAssertTrue(slider.isTrackingScrub, "Pointer tracking must remain active until a local release.")
            XCTAssertTrue(commits.isEmpty, "Pressing the knob must only begin previewing.")
            slider.mouseDragged(with: try event(.leftMouseDragged, point: middle, number: 2))
            XCTAssertEqual(try XCTUnwrap(previews.last), 0.5, accuracy: 0.035,
                           "The actual native track midpoint must update the preview.")
            XCTAssertTrue(commits.isEmpty, "Intermediate drag events must not commit page navigation.")
            slider.mouseDragged(with: try event(.leftMouseDragged, point: end, number: 3))
            XCTAssertTrue(commits.isEmpty, "Even the final drag position remains a preview until release.")
            slider.mouseUp(with: try event(.leftMouseUp, point: end, number: 4))
            let duration = ProcessInfo.processInfo.systemUptime - began
            let diagnostic = "axis=\(vertical ? "vertical" : "horizontal"), start=\(start), end=\(end), previews=\(previews), seconds=\(duration)"
            XCTAssertLessThan(duration, 0.75, "Local pointer handling must not enter a blocking tracking loop: \(diagnostic)")
            XCTAssertGreaterThanOrEqual(previews.count, 3, "Native drag must publish changed intermediate previews: \(diagnostic)")
            XCTAssertEqual(commits.count, 1, "A drag commits only after mouse-up, never for each preview.")
            XCTAssertTrue(previews.allSatisfy { $0.isFinite && (0...1).contains($0) })
            XCTAssertEqual(try XCTUnwrap(previews.first), 0.2, accuracy: 0.02)
            XCTAssertEqual(try XCTUnwrap(previews.last), 0.85, accuracy: 0.035, diagnostic)
            XCTAssertEqual(try XCTUnwrap(commits.first), 0.85, accuracy: 0.035, diagnostic)
            XCTAssertEqual(slider.doubleValue, vertical ? 0.15 : 0.85, accuracy: 0.035, diagnostic)
            XCTAssertFalse(slider.isTrackingScrub)

            let previewCount = previews.count
            slider.isEnabled = false
            slider.mouseDown(with: down)
            slider.mouseDragged(with: try event(.leftMouseDragged, point: middle, number: 5))
            slider.mouseUp(with: try event(.leftMouseUp, point: middle, number: 6))
            XCTAssertEqual(previews.count, previewCount)
            XCTAssertEqual(commits.count, 1, "Disabled pointer input must match disabled keyboard and VoiceOver behavior.")
            XCTAssertFalse(window.isVisible)
        }
        XCTAssertEqual(application.activationPolicy(), .prohibited)
    }

    @MainActor
    func testHostedImmersiveSliderMovesAlongVerticalTrackAndKeepsIdleAlpha() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        func makeSlider(_ progress: Double) -> ReaderProgressNativeSlider {
            ReaderProgressNativeSlider(
                value: progress, isEnabled: true, keyboardStep: 0.1,
                trackColor: NSColor.black.withAlphaComponent(0.078),
                knobColor: NSColor.black.withAlphaComponent(0.12),
                valueDescription: "Immersive progress", onPreview: { _ in },
                onCommit: { _ in }, onHover: { _ in }, onCancel: {}, vertical: true)
        }
        let host = NSHostingView(rootView: makeSlider(0).frame(width: 22, height: 320))
        host.frame = CGRect(x: 0, y: 0, width: 80, height: 360)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        func findSlider(_ view: NSView) -> ReaderProgressSliderNSView? {
            if let slider = view as? ReaderProgressSliderNSView { return slider }
            for child in view.subviews {
                if let slider = findSlider(child) { return slider }
            }
            return nil
        }
        let slider = try XCTUnwrap(findSlider(host))
        let cell = try XCTUnwrap(slider.cell as? NSSliderCell)
        XCTAssertTrue(slider.isVertical, "The native cell must track vertically, not just draw a vertical line.")
        XCTAssertEqual(slider.doubleValue, 1, accuracy: 0.00001)
        func drawnKnobRect() throws -> CGRect {
            let bitmap = try XCTUnwrap(slider.bitmapImageRepForCachingDisplay(in: slider.bounds))
            slider.cacheDisplay(in: slider.bounds, to: bitmap)
            return cell.knobRect(flipped: slider.isFlipped)
        }
        let start = try drawnKnobRect()
        host.rootView = makeSlider(1).frame(width: 22, height: 320)
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(slider.doubleValue, 0, accuracy: 0.00001)
        let end = try drawnKnobRect()
        XCTAssertEqual(start.midX, end.midX, accuracy: 0.5)
        XCTAssertGreaterThan(abs(start.midY - end.midY), slider.bounds.height * 0.8,
                             "Beginning and end must occupy opposite ends of the vertical rail.")
        if slider.isFlipped {
            XCTAssertLessThan(start.midY, end.midY)
        } else {
            XCTAssertGreaterThan(start.midY, end.midY)
        }

        // Sample the actual cell's supplied idle color on a transparent bitmap.
        // An opaque thumb would otherwise defeat the locator's idle fade.
        func drawnKnobAlpha() throws -> CGFloat {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            graphics.cgContext.clear(CGRect(x: 0, y: 0, width: 32, height: 32))
            cell.drawKnob(CGRect(x: 8, y: 8, width: 16, height: 16))
            NSGraphicsContext.restoreGraphicsState()
            return try XCTUnwrap(bitmap.colorAt(x: 16, y: 16)).alphaComponent
        }
        XCTAssertEqual(try drawnKnobAlpha(), 0.12, accuracy: 0.015)
        slider.isEnabled = false
        XCTAssertEqual(try drawnKnobAlpha(), 0.12 * 0.45, accuracy: 0.015)
        XCTAssertFalse(window.isVisible)
    }

    @MainActor
    func testPDFZoomRetainsViewportPointAndHistoryRestoresNativeScale() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 560),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let pdf = MarginInteractivePDFView(frame: CGRect(x: 0, y: 0, width: 640, height: 560))
        window.contentView = pdf
        defer { window.contentView = nil; window.close() }
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 900, height: 2400)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(media)
        context.endPDFPage()
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        let page = try XCTUnwrap(document.page(at: 0))
        pdf.document = document
        pdf.displayMode = .singlePageContinuous
        pdf.minScaleFactor = 0.25
        pdf.maxScaleFactor = 5
        pdf.beginManualZoom()
        pdf.scaleFactor = 1
        pdf.layoutSubtreeIfNeeded()
        pdf.layoutDocumentView()
        pdf.go(to: PDFDestination(page: page, at: CGPoint(x: 120, y: 1800)))

        let center = CGPoint(x: pdf.bounds.midX, y: pdf.bounds.midY)
        let before = pdf.convert(center, to: page)
        pdf.applyAnchoredZoom(1.4, at: center)
        let after = pdf.convert(center, to: page)
        XCTAssertEqual(after.x, before.x, accuracy: 3)
        XCTAssertEqual(after.y, before.y, accuracy: 3)

        let destination = try XCTUnwrap(pdf.currentDestination)
        let anchor = ReaderViewportAnchor(kind: "pdf", x: Double(destination.point.x),
                                          y: Double(destination.point.y), zoom: Double(pdf.scaleFactor))
        pdf.applyAnchoredZoom(0.9, at: center)
        pdf.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: 800)))
        pdf.restoreViewportLocation(anchor, on: page)
        let restored = try XCTUnwrap(pdf.currentDestination)
        XCTAssertEqual(pdf.scaleFactor, 1.4, accuracy: 0.0001)
        XCTAssertEqual(restored.point.x, anchor.x, accuracy: 3)
        XCTAssertEqual(restored.point.y, anchor.y, accuracy: 3)
        XCTAssertFalse(window.isVisible)
    }

    @MainActor
    func testRotatedNonzeroCropPageEntryBeginsAtDisplayedTop() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 1800, height: 1800)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let frame = CGRect(x: 0, y: 0, width: 540, height: 420)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        for mode in [PDFDisplayMode.singlePageContinuous, .singlePage] {
            for rotation in [0, 90, 180, 270, -90] {
                let document = try XCTUnwrap(PDFDocument(data: data as Data))
                let page = try XCTUnwrap(document.page(at: 0))
                let rotated = abs(rotation % 180) == 90
                let crop = CGRect(x: 80, y: 120,
                                  width: rotated ? 1400 : 640,
                                  height: rotated ? 640 : 1400)
                page.setBounds(crop, for: .cropBox)
                page.rotation = rotation
                let pdf = MarginInteractivePDFView(frame: frame)
                window.contentView = pdf
                pdf.displayMode = mode
                pdf.displayDirection = mode == .singlePageContinuous ? .vertical : .horizontal
                pdf.displayBox = .cropBox
                pdf.minScaleFactor = 0.25
                pdf.maxScaleFactor = 5
                pdf.document = document
                pdf.layoutSubtreeIfNeeded()
                pdf.fitDocumentToWidth()
                pdf.layoutDocumentView()
                pdf.goToVisualPageStart(page)

                let clip = try XCTUnwrap(pdf.nativeContentScrollView?.contentView)
                let pageInClip = clip.convert(pdf.convert(crop, from: page), from: pdf)
                let topGap = clip.isFlipped
                    ? pageInClip.minY - clip.bounds.minY
                    : clip.bounds.maxY - pageInClip.maxY
                XCTAssertGreaterThan(pageInClip.height, clip.bounds.height + 100,
                                     "The fixture must require vertical scrolling at every rotation.")
                XCTAssertEqual(topGap, 0, accuracy: max(2, pdf.pageBreakMargins.top + 2),
                               "Default entry must show the displayed top for rotation \(rotation), mode \(mode).")
                XCTAssertEqual(pageInClip.minX, clip.bounds.minX,
                               accuracy: max(2, pdf.pageBreakMargins.left + 2))
            }
        }
        XCTAssertFalse(window.isVisible)
    }

    @MainActor
    func testActualSizeShortcutOnlyChangesFocusedPDFPane() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 820, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 820, height: 600))
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        let left = MarginInteractivePDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        let right = MarginInteractivePDFView(frame: CGRect(x: 420, y: 0, width: 400, height: 600))
        host.addSubview(left)
        host.addSubview(right)
        for pane in [left, right] {
            pane.minScaleFactor = 0.25
            pane.maxScaleFactor = 5
            pane.beginManualZoom()
            pane.scaleFactor = 1.7
        }
        XCTAssertTrue(window.makeFirstResponder(right))
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "9", charactersIgnoringModifiers: "9", isARepeat: false, keyCode: 25
        ))
        XCTAssertFalse(left.performKeyEquivalent(with: event))
        XCTAssertTrue(right.performKeyEquivalent(with: event))
        XCTAssertEqual(left.scaleFactor, 1.7, accuracy: 0.0001)
        XCTAssertEqual(right.scaleFactor, 1, accuracy: 0.0001)
    }
}
