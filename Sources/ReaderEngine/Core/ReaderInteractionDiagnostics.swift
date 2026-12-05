import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import MarginCore

public struct ReaderInteractionDiagnosticCheck: Codable, Sendable {
    public let name: String
    public let passed: Bool
    public let detail: String
    public let measurements: [String: Double]
}

/// Measured native-view results. Dispatch time is CPU-side event handling, not display refresh time.
public struct ReaderInteractionDiagnosticReport: Codable, Sendable {
    public let passed: Bool
    public let pageCount: Int
    public let nativeHitTarget: String
    public let viewportStart: CodablePoint
    public let viewportEnd: CodablePoint
    public let scaleBefore: Double
    public let scaleAfter: Double
    public let wheelDispatchP95Milliseconds: Double
    public let wheelDispatchP99Milliseconds: Double
    public let elapsedMilliseconds: Double
    public let checks: [ReaderInteractionDiagnosticCheck]
    public let eventSource: String
    public let timingScope: String
}

public enum ReaderInteractionDiagnosticError: Error, LocalizedError {
    case visibleWindowPresent
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .visibleWindowPresent:
            return "Reader diagnostics require a headless process without visible windows."
        case .unavailable(let reason):
            return reason
        }
    }
}

@MainActor
public enum ReaderInteractionDiagnostics {
    /// Creates an isolated PDFKit document and never-shown window. No system events are posted,
    /// no real pointer/keyboard input is synthesized, and no live workspace is opened or modified.
    public static func run(pageCount requestedPages: Int = 500) throws -> ReaderInteractionDiagnosticReport {
        let started = DispatchTime.now().uptimeNanoseconds
        let app = NSApplication.shared
        guard app.windows.allSatisfy({ !$0.isVisible }) else {
            throw ReaderInteractionDiagnosticError.visibleWindowPresent
        }
        app.setActivationPolicy(.prohibited)
        let count = min(2_000, max(3, requestedPages))
        let document = try makeDocument(pageCount: count)
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSView(frame: frame)
        window.contentView = host
        let pdf = MarginInteractivePDFView(frame: frame)
        pdf.autoresizingMask = [.width, .height]
        pdf.displayMode = .singlePageContinuous
        pdf.displayDirection = .vertical
        pdf.displaysPageBreaks = true
        pdf.minScaleFactor = 0.25
        pdf.maxScaleFactor = 5
        pdf.document = document
        host.addSubview(pdf)
        pdf.beginManualZoom()
        pdf.scaleFactor = 1.5
        pdf.layoutDocumentView()
        host.layoutSubtreeIfNeeded()
        pump()
        guard let scroll = pdf.nativeContentScrollView else {
            window.close()
            throw ReaderInteractionDiagnosticError.unavailable("PDFKit did not create its internal NSScrollView.")
        }
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = false
        scroll.usesPredominantAxisScrolling = false
        scroll.scrollerStyle = .legacy
        scroll.layoutSubtreeIfNeeded()
        defer {
            pdf.document = nil
            window.contentView = nil
            window.close()
        }

        var checks: [ReaderInteractionDiagnosticCheck] = []
        func record(_ name: String, _ passed: Bool, _ detail: String,
                    _ measurements: [String: Double] = [:]) {
            checks.append(.init(name: name, passed: passed, detail: detail, measurements: measurements))
        }
        func resetViewport() {
            var bounds = scroll.contentView.bounds
            let content = scroll.documentView?.bounds ?? bounds
            bounds.origin = CGPoint(
                x: min(160, max(0, content.width - bounds.width) / 2),
                y: min(1_500, max(0, content.height - bounds.height) / 2)
            )
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        func origin() -> CGPoint { scroll.contentView.bounds.origin }
        func movement(from start: CGPoint) -> Double {
            hypot(Double(origin().x - start.x), Double(origin().y - start.y))
        }
        func configure(_ mode: ReaderToolMode, external: Bool) {
            pdf.syncOverlayData(
                excerpts: [], annotations: [], recallMaskEnabled: false, revealedMaskIDs: [],
                toolMode: mode, activeColorIndex: 0, theme: .lightWhite,
                preserveImageColors: true, excerptFillStyle: .borderAndFill,
                activeMarginExpansion: .none, externalOverlayActive: external
            )
        }
        configure(.selectText, external: false)
        resetViewport()
        let initialOrigin = origin()
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        let nativeHit = pdf.hitTest(host.convert(centre, from: pdf))
        let nativeHitName = nativeHit.map { NSStringFromClass(type(of: $0)) } ?? "nil"
        record("native-text-hit-target", nativeHit != nil && nativeHit !== pdf,
               "Text mode keeps the PDFKit descendant as the native event target: \(nativeHitName).")
        let beforeOuterWheel = origin()
        pdf.scrollWheel(with: try wheel(precise: true, vertical: -72, horizontal: 0))
        pump()
        record("outer-pdf-wheel", movement(from: beforeOuterWheel) > 0.5,
               "A pixel wheel NSEvent delivered to the production outer PDFView changes its clip origin.",
               ["movementPoints": movement(from: beforeOuterWheel)])

        resetViewport()
        let beforeNativeWheel = origin()
        nativeHit?.scrollWheel(with: try wheel(precise: true, vertical: -48, horizontal: 0))
        pump()
        record("native-hit-wheel", movement(from: beforeNativeWheel) > 0.5,
               "The same event delivered to the natural hit target reaches native scrolling.",
               ["movementPoints": movement(from: beforeNativeWheel)])

        for precise in [false, true] {
            resetViewport()
            let before = origin()
            pdf.scrollWheel(with: try wheel(precise: precise, vertical: precise ? -64 : -3, horizontal: 0))
            pump()
            record(precise ? "trackpad-vertical" : "mouse-wheel", movement(from: before) > 0.5,
                   precise ? "Precise two-finger delta is preserved." : "Line-based mouse wheel delta is preserved.",
                   ["movementPoints": movement(from: before)])
        }
        resetViewport()
        let horizontalStart = origin()
        pdf.scrollWheel(with: try wheel(precise: true, vertical: 0, horizontal: -56))
        pump()
        record("trackpad-horizontal", abs(origin().x - horizontalStart.x) > 0.5,
               "Horizontal pixel scrolling moves the horizontally oversized PDF.",
               ["movementX": Double(origin().x - horizontalStart.x)])

        resetViewport()
        let momentumStart = origin()
        pdf.scrollWheel(with: try wheel(precise: true, vertical: -32, horizontal: 0, phase: 1))
        pdf.scrollWheel(with: try wheel(precise: true, vertical: -48, horizontal: 0, phase: 2))
        pdf.scrollWheel(with: try wheel(precise: true, vertical: 0, horizontal: 0, phase: 4))
        pdf.scrollWheel(with: try wheel(precise: true, vertical: -28, horizontal: 0, momentum: 1))
        pdf.scrollWheel(with: try wheel(precise: true, vertical: -16, horizontal: 0, momentum: 2))
        pdf.scrollWheel(with: try wheel(precise: true, vertical: 0, horizontal: 0, momentum: 3))
        pump()
        record("trackpad-momentum", movement(from: momentumStart) > 0.5,
               "Began/changed/ended scroll and momentum NSEvents remain routable.",
               ["movementPoints": movement(from: momentumStart)])

        let firstScale = pdf.scaleFactor
        pdf.magnify(with: GestureEvent(kind: .magnify, amount: 0.12, window: window, location: centre))
        pump()
        let magnifiedScale = pdf.scaleFactor
        record("outer-pdf-pinch", magnifiedScale > firstScale + 0.01,
               "An NSEvent magnification delivered to the production PDFView changes PDFKit scale.",
               ["before": Double(firstScale), "after": Double(magnifiedScale)])

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-reader-events-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let database = try MarginDatabase(path: temp.appendingPathComponent("diagnostics.sqlite").path)
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        let session = ReaderAnnotationSessionController()
        let overlay = ReaderInteractiveOverlayNSView(frame: frame)
        overlay.store = store
        overlay.session = session
        overlay.explicitPDFView = pdf
        overlay.targetDocument = MarginDocument(title: "Reader event fixture", filePath: "",
                                                format: .pdf, pageCount: count)
        host.addSubview(overlay)
        overlay.rebindSiblingPDFViewIfNeeded()
        defer { overlay.detachAllObservers(); overlay.removeFromSuperview() }

        for mode in ReaderToolMode.allCases {
            store.readerToolMode = mode
            configure(mode, external: true)
            pdf.beginManualZoom()
            pdf.scaleFactor = 1.5
            pdf.layoutDocumentView()
            resetViewport()
            let start = origin()
            overlay.scrollWheel(with: try wheel(precise: true, vertical: -64, horizontal: 0))
            pump()
            record("overlay-wheel-\(mode.rawValue)", movement(from: start) > 0.5,
                   "An in-progress wheel event over this actual tool overlay still scrolls the PDF.",
                   ["movementPoints": movement(from: start)])
        }
        store.readerToolMode = .pen
        configure(.pen, external: true)
        let overlayScale = pdf.scaleFactor
        overlay.magnify(with: GestureEvent(kind: .magnify, amount: 0.1, window: window, location: centre))
        pump()
        record("overlay-pinch-pen", pdf.scaleFactor > overlayScale + 0.01,
               "Pinch over the ink canvas reaches the PDF scale.",
               ["before": Double(overlayScale), "after": Double(pdf.scaleFactor)])

        overlay.removeFromSuperview()
        configure(.selectText, external: false)
        pdf.goToFirstPage(nil)
        let pageZero = document.page(at: 0)
        if let pageZero, let selection = pageZero.selection(for: NSRange(location: 0, length: 12)) {
            pdf.setCurrentSelection(selection, animate: false)
            record("native-text-selection", !(pdf.currentSelection?.string ?? "").isEmpty,
                   "The real PDF retains selectable text after wheel/gesture dispatch.")
        } else {
            record("native-text-selection", false, "The PDF fixture unexpectedly had no selectable page text.")
        }
        let zoomBeforeKeys = pdf.scaleFactor
        pdf.keyDown(with: try key("+", code: 24, modifiers: [.command], window: window))
        let zoomAfterPlus = pdf.scaleFactor
        pdf.keyDown(with: try key("-", code: 27, modifiers: [.command], window: window))
        record("keyboard-zoom", zoomAfterPlus > zoomBeforeKeys && pdf.scaleFactor < zoomAfterPlus,
               "Cmd+ and Cmd− change the production PDFView scale.")
        pdf.keyDown(with: try key("0", code: 29, modifiers: [.command], window: window))
        record("keyboard-fit", pdf.fitsDocumentWidth, "Cmd0 restores width fitting.")
        pdf.goToFirstPage(nil)
        pdf.keyDown(with: try key("", code: 121, window: window))
        let pageAfterDown = pdf.currentPage.map { document.index(for: $0) } ?? -1
        pdf.keyDown(with: try key("", code: 116, window: window))
        let pageAfterUp = pdf.currentPage.map { document.index(for: $0) } ?? -1
        record("keyboard-page", pageAfterDown > 0 && pageAfterUp < pageAfterDown,
               "PageDown and PageUp navigate the actual PDF.",
               ["afterDown": Double(pageAfterDown), "afterUp": Double(pageAfterUp)])

        pdf.beginManualZoom()
        pdf.scaleFactor = 1.5
        pdf.layoutDocumentView()
        resetViewport()
        configure(.hand, external: false)
        let handStart = origin()
        pdf.mouseDown(with: try mouse(.leftMouseDown, at: centre, window: window))
        pdf.mouseDragged(with: try mouse(.leftMouseDragged,
                                        at: CGPoint(x: centre.x + 25, y: centre.y + 35), window: window))
        pdf.mouseUp(with: try mouse(.leftMouseUp, at: centre, window: window))
        record("hand-pan", movement(from: handStart) > 0.5,
               "Hand-tool native mouse events pan the internal clip view.",
               ["movementPoints": movement(from: handStart)])
        configure(.selectText, external: false)
        resetViewport()
        let spaceStart = origin()
        pdf.keyDown(with: try key(" ", code: 49, window: window))
        pdf.mouseDown(with: try mouse(.leftMouseDown, at: centre, window: window))
        pdf.mouseDragged(with: try mouse(.leftMouseDragged,
                                        at: CGPoint(x: centre.x + 20, y: centre.y + 24), window: window))
        pdf.mouseUp(with: try mouse(.leftMouseUp, at: centre, window: window))
        pdf.keyUp(with: try key(" ", code: 49, window: window, type: .keyUp))
        record("space-pan", movement(from: spaceStart) > 0.5 && !pdf.isHandPanActive,
               "Holding space pans and key-up cleanly restores text mode.",
               ["movementPoints": movement(from: spaceStart)])

        if let scroller = scroll.verticalScroller {
            let point = scroller.convert(CGPoint(x: scroller.bounds.midX, y: scroller.bounds.midY), to: host)
            let hit = pdf.hitTest(point)
            record("scroller-native-hit-target", hit === scroller || hit?.isDescendant(of: scroller) == true,
                   "The scrollbar retains its native drag target; no outer/custom canvas captures it.")
        } else {
            record("scroller-native-hit-target", false, "PDFKit did not create a vertical scrollbar.")
        }
        if let targetPage = document.page(at: min(2, count - 1)) {
            let box = targetPage.bounds(for: .cropBox)
            pdf.go(to: PDFDestination(page: targetPage, at: CGPoint(x: box.minX, y: box.maxY)))
            pump()
            record("pdf-destination-navigation", pdf.currentPage === targetPage,
                   "The PDFDestination path used by TOC, thumbnails and excerpt links reaches its target page.")
        }

        resetViewport()
        var samples: [Double] = []
        for index in 0..<240 {
            let event = try wheel(precise: true, vertical: index < 120 ? -3 : 3, horizontal: 0)
            let start = DispatchTime.now().uptimeNanoseconds
            pdf.scrollWheel(with: event)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        let lastOrigin = origin()
        samples.sort()
        func percentile(_ quantile: Double) -> Double {
            samples[min(samples.count - 1, max(0, Int(Double(samples.count - 1) * quantile)))]
        }
        record("headless-isolation", !window.isVisible && app.activationPolicy() == .prohibited
               && app.windows.allSatisfy({ !$0.isVisible }),
               "The diagnostic never displayed or activated any window.")
        return ReaderInteractionDiagnosticReport(
            passed: checks.allSatisfy(\.passed), pageCount: count, nativeHitTarget: nativeHitName,
            viewportStart: CodablePoint(initialOrigin), viewportEnd: CodablePoint(lastOrigin),
            scaleBefore: Double(firstScale), scaleAfter: Double(magnifiedScale),
            wheelDispatchP95Milliseconds: percentile(0.95),
            wheelDispatchP99Milliseconds: percentile(0.99),
            elapsedMilliseconds: Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000,
            checks: checks,
            eventSource: "CGEvent-backed pixel/line/momentum NSEvents; public NSEvent subclass for gesture fields; AppKit key/mouse factories. Delivered only inside this process.",
            timingScope: "Offscreen CPU event-dispatch time for a generated text PDF. This does not measure physical trackpad fidelity, rendered frames, GPU work, or ProMotion refresh cadence."
        )
    }

    private static func pump() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.025))
    }

    private static func wheel(precise: Bool, vertical: Int32, horizontal: Int32,
                              phase: Int64 = 0, momentum: Int64 = 0) throws -> NSEvent {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                               wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0) else {
            throw ReaderInteractionDiagnosticError.unavailable("Cannot construct a native scroll wheel event.")
        }
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        guard let event = NSEvent(cgEvent: cg) else {
            throw ReaderInteractionDiagnosticError.unavailable("Cannot bridge CGEvent to NSEvent.")
        }
        return event
    }

    private static func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [],
                            window: NSWindow, type: NSEvent.EventType = .keyDown) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil,
                                          characters: characters, charactersIgnoringModifiers: characters,
                                          isARepeat: false, keyCode: code) else {
            throw ReaderInteractionDiagnosticError.unavailable("Cannot construct a native key event.")
        }
        return event
    }

    private static func mouse(_ type: NSEvent.EventType, at point: CGPoint, window: NSWindow) throws -> NSEvent {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 0, clickCount: 1, pressure: 1) else {
            throw ReaderInteractionDiagnosticError.unavailable("Cannot construct a native mouse event.")
        }
        return event
    }

    private static func makeDocument(pageCount: Int) throws -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 900, height: 1_200)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw ReaderInteractionDiagnosticError.unavailable("Cannot create the PDF fixture.")
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 20, nil)
        for page in 0..<pageCount {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(box)
            let text = NSAttributedString(
                string: "Aexus reader event diagnostic — page \(page + 1)",
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
            context.textPosition = CGPoint(x: 72, y: 1_100)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPDFPage()
        }
        context.closePDF()
        guard let document = PDFDocument(data: data as Data), document.pageCount == pageCount else {
            throw ReaderInteractionDiagnosticError.unavailable("Cannot reopen the generated PDF fixture.")
        }
        return document
    }

    /// AppKit has no public factory for a magnification payload. Override only event fields;
    /// the production responder performs all zoom work and the resulting PDF scale is measured.
    private final class GestureEvent: NSEvent {
        private let kind: NSEvent.EventType
        private let amount: CGFloat
        private weak var targetWindow: NSWindow?
        private let point: CGPoint
        private let targetWindowNumber: Int

        @MainActor
        init(kind: NSEvent.EventType, amount: CGFloat, window: NSWindow, location: CGPoint) {
            self.kind = kind
            self.amount = amount
            self.targetWindow = window
            self.targetWindowNumber = window.windowNumber
            self.point = location
            super.init()
        }

        required init?(coder: NSCoder) { return nil }
        override var type: NSEvent.EventType { kind }
        override var magnification: CGFloat { amount }
        override var phase: NSEvent.Phase { .changed }
        override var momentumPhase: NSEvent.Phase { [] }
        override var modifierFlags: NSEvent.ModifierFlags { [] }
        override var locationInWindow: NSPoint { point }
        override var window: NSWindow? { targetWindow }
        override var windowNumber: Int { targetWindowNumber }
        override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
    }
}
