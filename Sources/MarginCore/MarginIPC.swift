import Foundation
import Darwin
#if canImport(AppKit)
import AppKit
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif

// MARK: - P0 Headless Hard Lock & Non-Activating Offscreen Window

public enum MarginHeadlessRuntime {
    /// Returns true whenever this process is executing in any headless, snapshot, or automated test mode.
    public static var isHeadless: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["AEXUS_HEADLESS_TEST"] == "1" { return true }
        let args = CommandLine.arguments
        if args.contains("--headless") || args.contains("--ui-snapshot") || args.contains("ui-snapshot") {
            return true
        }
        #if canImport(AppKit)
        if Thread.isMainThread, let app = NSApp, app.activationPolicy() == .prohibited {
            return true
        }
        #endif
        return false
    }

    #if canImport(AppKit)
    @MainActor
    private static var observersInstalled = false

    /// Locks the process to `.prohibited` activation policy and guarantees no window, panel,
    /// sheet, or popover can ever become visible on screen, steal focus, or intercept mouse events.
    @MainActor
    public static func enforceHeadlessHardLock() {
        guard isHeadless else { return }
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited {
            app.setActivationPolicy(.prohibited)
        }
        suppressAllWindows(in: app)
        guard !observersInstalled else { return }
        observersInstalled = true
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.willBeginSheetNotification,
            NSWindow.didMoveNotification,
            NSPopover.willShowNotification,
            NSPopover.didShowNotification,
            NSApplication.didBecomeActiveNotification
        ]
        for name in names {
            nc.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    guard Self.isHeadless else { return }
                    let sharedApp = NSApplication.shared
                    if sharedApp.activationPolicy() != .prohibited {
                        sharedApp.setActivationPolicy(.prohibited)
                    }
                    if note.name == NSApplication.didBecomeActiveNotification {
                        sharedApp.deactivate()
                        Self.suppressAllWindows(in: sharedApp)
                    } else if let popover = note.object as? NSPopover {
                        popover.animates = false
                        if let popWin = popover.contentViewController?.view.window {
                            Self.suppressWindow(popWin)
                        }
                        Self.suppressAllWindows(in: sharedApp)
                    } else if let win = note.object as? NSWindow {
                        Self.suppressWindow(win)
                        if (note.name == NSWindow.didBecomeKeyNotification
                            || note.name == NSWindow.didBecomeMainNotification),
                           !(win is MarginHeadlessOffscreenWindow),
                           win.parent == nil {
                            win.orderOut(nil)
                        }
                    } else {
                        Self.suppressAllWindows(in: sharedApp)
                    }
                }
            }
        }
    }

    @MainActor
    public static func suppressAllWindows(in app: NSApplication) {
        guard isHeadless else { return }
        for win in app.windows {
            suppressWindow(win)
            for child in win.childWindows ?? [] {
                suppressWindow(child)
            }
        }
    }

    @MainActor
    public static func suppressWindow(_ window: NSWindow) {
        guard isHeadless else { return }
        if window.alphaValue != 0.0 { window.alphaValue = 0.0 }
        if !window.ignoresMouseEvents { window.ignoresMouseEvents = true }
        if window.hasShadow { window.hasShadow = false }
        if window.hidesOnDeactivate { window.hidesOnDeactivate = false }
        if window.sharingType != .none { window.sharingType = .none }
        var behavior = window.collectionBehavior
        behavior.insert([.ignoresCycle, .transient, .stationary])
        if window.collectionBehavior != behavior { window.collectionBehavior = behavior }
        if window is MarginHeadlessOffscreenWindow,
           window.frame.origin.x > -4000 && window.frame.origin.y > -4000 {
            window.setFrameOrigin(NSPoint(x: -24000, y: -24000))
        }
        for child in window.childWindows ?? [] {
            suppressWindow(child)
        }
    }
    #endif
}

#if canImport(AppKit)
/// Strictly non-activating, offscreen-unclamped, click-through `NSWindow` for headless hosts and snapshots.
/// Overrides `constrainFrameRect(_:to:)` so macOS never pulls `(-24000, -24000)` back onto a visible screen,
/// and blocks `makeKeyAndOrderFront`, `orderFront`, and `orderFrontRegardless`.
@MainActor
public final class MarginHeadlessOffscreenWindow: NSWindow {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    public override func makeKeyAndOrderFront(_ sender: Any?) { /* strictly no-op */ }
    public override func orderFront(_ sender: Any?) { /* strictly no-op */ }
    public override func orderFrontRegardless() { /* strictly no-op */ }

    public override func addChildWindow(_ childWin: NSWindow, ordered place: NSWindow.OrderingMode) {
        if MarginHeadlessRuntime.isHeadless {
            MarginHeadlessRuntime.suppressWindow(childWin)
        }
        super.addChildWindow(childWin, ordered: place)
    }
}
#endif

// MARK: - Live GUI Telemetry & Automation Payloads

public struct LiveWindowTelemetry: Codable, Equatable, Sendable {
    public var windowNumber: Int
    public var title: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var isKeyWindow: Bool
    public var isVisible: Bool
    public var backingScaleFactor: Double

    public init(
        windowNumber: Int,
        title: String,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        isKeyWindow: Bool,
        isVisible: Bool,
        backingScaleFactor: Double
    ) {
        self.windowNumber = windowNumber
        self.title = title
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.isKeyWindow = isKeyWindow
        self.isVisible = isVisible
        self.backingScaleFactor = backingScaleFactor
    }
}

public struct LiveViewportTelemetry: Codable, Equatable, Sendable {
    public var documentID: String?
    public var format: String?
    public var pageIndex: Int
    public var pageCount: Int
    public var chapterIndex: Int?
    public var chapterTitle: String?
    public var scrollY: Double
    public var scrollableHeight: Double
    public var viewportHeight: Double
    public var scrollFraction: Double
    public var visibleTextPreview: String?
    public var isAtCover: Bool
    public var canScrollUp: Bool
    public var canScrollDown: Bool
    public var zoomScale: Double
    public var displayMode: String?
    public var source: String

    public init(
        documentID: String? = nil,
        format: String? = nil,
        pageIndex: Int = 0,
        pageCount: Int = 0,
        chapterIndex: Int? = nil,
        chapterTitle: String? = nil,
        scrollY: Double = 0,
        scrollableHeight: Double = 0,
        viewportHeight: Double = 0,
        scrollFraction: Double = 0,
        visibleTextPreview: String? = nil,
        isAtCover: Bool = false,
        canScrollUp: Bool = false,
        canScrollDown: Bool = false,
        zoomScale: Double = 1.0,
        displayMode: String? = nil,
        source: String = "store"
    ) {
        self.documentID = documentID
        self.format = format
        self.pageIndex = pageIndex
        self.pageCount = pageCount
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.scrollY = scrollY
        self.scrollableHeight = scrollableHeight
        self.viewportHeight = viewportHeight
        self.scrollFraction = scrollFraction
        self.visibleTextPreview = visibleTextPreview
        self.isAtCover = isAtCover
        self.canScrollUp = canScrollUp
        self.canScrollDown = canScrollDown
        self.zoomScale = zoomScale
        self.displayMode = displayMode
        self.source = source
    }

    public init(
        documentID: String?,
        format: String?,
        displayMode: String?,
        pageIndex: Int,
        pageCount: Int,
        scrollOffsetY: Double,
        scrollMaxY: Double,
        visibleTextSample: String? = nil,
        chapterTitle: String? = nil,
        zoomScale: Double = 1.0
    ) {
        let clampedMax = max(0, scrollMaxY)
        let fraction = clampedMax > 0.0001 ? min(1, max(0, scrollOffsetY / clampedMax)) : 0
        self.init(
            documentID: documentID,
            format: format,
            pageIndex: pageIndex,
            pageCount: pageCount,
            chapterIndex: format == "epub" ? pageIndex : nil,
            chapterTitle: chapterTitle,
            scrollY: scrollOffsetY,
            scrollableHeight: clampedMax,
            viewportHeight: 0,
            scrollFraction: fraction,
            visibleTextPreview: visibleTextSample,
            isAtCover: pageIndex == 0 && fraction < 0.05,
            canScrollUp: pageIndex > 0 || scrollOffsetY > 0.001,
            canScrollDown: (pageIndex + 1 < pageCount) || (clampedMax > 0.001 && scrollOffsetY < clampedMax - 0.001),
            zoomScale: zoomScale,
            displayMode: displayMode,
            source: "renderer"
        )
    }
}

public struct LiveSelectionAndCursorTelemetry: Codable, Equatable, Sendable {
    public var hasSelection: Bool
    public var selectedText: String?
    public var selectionDocumentID: String?
    public var selectionPageIndex: Int?
    public var selectionRect: CodableRect?
    public var floatingPaletteVisible: Bool
    public var floatingPaletteScreenFrame: CodableRect?
    public var cursorKind: String
    public var cursorIsIBeam: Bool
    public var cursorDescription: String
    public var mouseScreenX: Double
    public var mouseScreenY: Double
    public var mouseWindowX: Double?
    public var mouseWindowY: Double?
    public var hoveredViewClass: String?
    public var hoveredAccessibilityID: String?
    public var hoveredOverFloatingPalette: Bool

    public init(
        hasSelection: Bool = false,
        selectedText: String? = nil,
        selectionDocumentID: String? = nil,
        selectionPageIndex: Int? = nil,
        selectionRect: CodableRect? = nil,
        floatingPaletteVisible: Bool = false,
        floatingPaletteScreenFrame: CodableRect? = nil,
        cursorKind: String = "unknown",
        cursorIsIBeam: Bool = false,
        cursorDescription: String = "",
        mouseScreenX: Double = 0,
        mouseScreenY: Double = 0,
        mouseWindowX: Double? = nil,
        mouseWindowY: Double? = nil,
        hoveredViewClass: String? = nil,
        hoveredAccessibilityID: String? = nil,
        hoveredOverFloatingPalette: Bool = false
    ) {
        self.hasSelection = hasSelection
        self.selectedText = selectedText
        self.selectionDocumentID = selectionDocumentID
        self.selectionPageIndex = selectionPageIndex
        self.selectionRect = selectionRect
        self.floatingPaletteVisible = floatingPaletteVisible
        self.floatingPaletteScreenFrame = floatingPaletteScreenFrame
        self.cursorKind = cursorKind
        self.cursorIsIBeam = cursorIsIBeam
        self.cursorDescription = cursorDescription
        self.mouseScreenX = mouseScreenX
        self.mouseScreenY = mouseScreenY
        self.mouseWindowX = mouseWindowX
        self.mouseWindowY = mouseWindowY
        self.hoveredViewClass = hoveredViewClass
        self.hoveredAccessibilityID = hoveredAccessibilityID
        self.hoveredOverFloatingPalette = hoveredOverFloatingPalette
    }
}

public struct LiveUndoTelemetry: Codable, Equatable, Sendable {
    public var ownerKey: String?
    public var canUndo: Bool
    public var canRedo: Bool
    public var undoCount: Int
    public var redoCount: Int
    public var undoActionName: String?
    public var redoActionName: String?
    public var undoStackNames: [String]
    public var redoStackNames: [String]
    public var excerptCount: Int
    public var nodeCount: Int

    public init(
        ownerKey: String? = nil,
        canUndo: Bool = false,
        canRedo: Bool = false,
        undoCount: Int = 0,
        redoCount: Int = 0,
        undoActionName: String? = nil,
        redoActionName: String? = nil,
        undoStackNames: [String] = [],
        redoStackNames: [String] = [],
        excerptCount: Int = 0,
        nodeCount: Int = 0
    ) {
        self.ownerKey = ownerKey
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.undoCount = undoCount
        self.redoCount = redoCount
        self.undoActionName = undoActionName
        self.redoActionName = redoActionName
        self.undoStackNames = undoStackNames
        self.redoStackNames = redoStackNames
        self.excerptCount = excerptCount
        self.nodeCount = nodeCount
    }
}

public struct LiveLinkageTelemetry: Codable, Equatable, Sendable {
    public var studySetID: String?
    public var autoAddToMindMap: Bool?
    public var studyLinkMode: String?
    public var activeDocumentID: String?
    public var activePageIndex: Int
    public var focusedNodeID: String?
    public var selectedNodeIDs: [String]
    public var excerptCount: Int
    public var linkedExcerptCount: Int
    public var nodeCount: Int
    public var lastPulseJumpDocumentID: String?
    public var lastPulseJumpPageIndex: Int?
    public var lastPulseJumpExcerptID: String?
    public var lastPulseJumpNodeID: String?
    public var lastPulseJumpRect: CodableRect?

    public init(
        studySetID: String? = nil,
        autoAddToMindMap: Bool? = nil,
        studyLinkMode: String? = nil,
        activeDocumentID: String? = nil,
        activePageIndex: Int = 0,
        focusedNodeID: String? = nil,
        selectedNodeIDs: [String] = [],
        excerptCount: Int = 0,
        linkedExcerptCount: Int = 0,
        nodeCount: Int = 0,
        lastPulseJumpDocumentID: String? = nil,
        lastPulseJumpPageIndex: Int? = nil,
        lastPulseJumpExcerptID: String? = nil,
        lastPulseJumpNodeID: String? = nil,
        lastPulseJumpRect: CodableRect? = nil
    ) {
        self.studySetID = studySetID
        self.autoAddToMindMap = autoAddToMindMap
        self.studyLinkMode = studyLinkMode
        self.activeDocumentID = activeDocumentID
        self.activePageIndex = activePageIndex
        self.focusedNodeID = focusedNodeID
        self.selectedNodeIDs = selectedNodeIDs
        self.excerptCount = excerptCount
        self.linkedExcerptCount = linkedExcerptCount
        self.nodeCount = nodeCount
        self.lastPulseJumpDocumentID = lastPulseJumpDocumentID
        self.lastPulseJumpPageIndex = lastPulseJumpPageIndex
        self.lastPulseJumpExcerptID = lastPulseJumpExcerptID
        self.lastPulseJumpNodeID = lastPulseJumpNodeID
        self.lastPulseJumpRect = lastPulseJumpRect
    }
}

public struct LiveControlDescriptor: Codable, Equatable, Sendable {
    public var accessibilityID: String?
    public var accessibilityLabel: String?
    public var accessibilityRole: String?
    public var viewClass: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var topY: Double
    public var isHidden: Bool
    public var isInWindowBounds: Bool
    public var hitTestable: Bool
    public var hitViewClass: String?
    public var isPopUpButton: Bool

    public init(
        accessibilityID: String? = nil,
        accessibilityLabel: String? = nil,
        accessibilityRole: String? = nil,
        viewClass: String,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        topY: Double,
        isHidden: Bool,
        isInWindowBounds: Bool,
        hitTestable: Bool,
        hitViewClass: String? = nil,
        isPopUpButton: Bool = false
    ) {
        self.accessibilityID = accessibilityID
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityRole = accessibilityRole
        self.viewClass = viewClass
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.topY = topY
        self.isHidden = isHidden
        self.isInWindowBounds = isInWindowBounds
        self.hitTestable = hitTestable
        self.hitViewClass = hitViewClass
        self.isPopUpButton = isPopUpButton
    }
}

public struct LiveControlsInventoryPayload: Codable, Equatable, Sendable {
    public var windowWidth: Double
    public var windowHeight: Double
    public var nativePopUpButtonCount: Int
    public var popoversOpen: Int
    public var controls: [LiveControlDescriptor]

    public init(
        windowWidth: Double,
        windowHeight: Double,
        nativePopUpButtonCount: Int,
        popoversOpen: Int,
        controls: [LiveControlDescriptor]
    ) {
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
        self.nativePopUpButtonCount = nativePopUpButtonCount
        self.popoversOpen = popoversOpen
        self.controls = controls
    }
}

public struct LiveClickResultPayload: Codable, Equatable, Sendable {
    public var clicked: Bool
    public var targetID: String?
    public var clickX: Double
    public var clickY: Double
    public var hitViewClass: String?
    public var hitAccessibilityID: String?
    public var frame: CodableRect?
    public var routeBefore: String?
    public var routeAfter: String?
    public var popoversOpen: Int
    public var message: String

    public init(
        clicked: Bool,
        targetID: String? = nil,
        clickX: Double = 0,
        clickY: Double = 0,
        hitViewClass: String? = nil,
        hitAccessibilityID: String? = nil,
        frame: CodableRect? = nil,
        routeBefore: String? = nil,
        routeAfter: String? = nil,
        popoversOpen: Int = 0,
        message: String = ""
    ) {
        self.clicked = clicked
        self.targetID = targetID
        self.clickX = clickX
        self.clickY = clickY
        self.hitViewClass = hitViewClass
        self.hitAccessibilityID = hitAccessibilityID
        self.frame = frame
        self.routeBefore = routeBefore
        self.routeAfter = routeAfter
        self.popoversOpen = popoversOpen
        self.message = message
    }
}

public struct LiveAppInspectionPayload: Codable, Equatable, Sendable {
    public var window: LiveWindowTelemetry?
    public var viewport: LiveViewportTelemetry?
    public var selectionAndCursor: LiveSelectionAndCursorTelemetry?
    public var undo: LiveUndoTelemetry?
    public var linkage: LiveLinkageTelemetry?
    public var controlsInventory: LiveControlsInventoryPayload?
    public var clickResult: LiveClickResultPayload?
    public var createdExcerptID: String?
    public var createdNodeID: String?
    public var screenshotPath: String?

    public init(
        window: LiveWindowTelemetry? = nil,
        viewport: LiveViewportTelemetry? = nil,
        selectionAndCursor: LiveSelectionAndCursorTelemetry? = nil,
        undo: LiveUndoTelemetry? = nil,
        linkage: LiveLinkageTelemetry? = nil,
        controlsInventory: LiveControlsInventoryPayload? = nil,
        clickResult: LiveClickResultPayload? = nil,
        createdExcerptID: String? = nil,
        createdNodeID: String? = nil,
        screenshotPath: String? = nil
    ) {
        self.window = window
        self.viewport = viewport
        self.selectionAndCursor = selectionAndCursor
        self.undo = undo
        self.linkage = linkage
        self.controlsInventory = controlsInventory
        self.clickResult = clickResult
        self.createdExcerptID = createdExcerptID
        self.createdNodeID = createdNodeID
        self.screenshotPath = screenshotPath
    }
}

public struct LiveScrollRequest: Sendable {
    public var deltaY: Double?
    public var fraction: Double?
    public var pageIndex: Int?
    public var chapterIndex: Int?
    public var direction: String?

    public init(
        deltaY: Double? = nil,
        fraction: Double? = nil,
        pageIndex: Int? = nil,
        chapterIndex: Int? = nil,
        direction: String? = nil
    ) {
        self.deltaY = deltaY
        self.fraction = fraction
        self.pageIndex = pageIndex
        self.chapterIndex = chapterIndex
        self.direction = direction
    }
}

/// Shared live telemetry and automation bridge between ReaderEngine/MindMapEngine/MarginUI
/// and the live IPC server. Renderers may push rich telemetry here; AppKit fallbacks also
/// inspect the live window, NSScrollView hierarchy, and NSCursor directly when needed.
public final class MarginLiveTelemetryBridge: @unchecked Sendable {
    public static let shared = MarginLiveTelemetryBridge()
    private let lock = NSLock()
    private var latestViewport: LiveViewportTelemetry?
    private var latestSelectionText: String?
    private var latestSelectionDocID: String?
    private var latestSelectionPageIndex: Int?
    private var latestSelectionRect: CodableRect?
    private var floatingPaletteVisible: Bool = false
    private var floatingPaletteScreenFrame: CodableRect?
    private var scrollHandler: (@MainActor (LiveScrollRequest) -> Bool)?
    #if canImport(AppKit)
    private weak var headlessHostWindow: NSWindow?
    private final class RegisteredControlBox {
        let id: String
        let label: String?
        weak var view: NSView?
        let action: @MainActor () -> Void
        init(id: String, label: String?, view: NSView, action: @escaping @MainActor () -> Void) {
            self.id = id
            self.label = label
            self.view = view
            self.action = action
        }
    }
    private var registeredControls: [ObjectIdentifier: RegisteredControlBox] = [:]
    #endif

    private init() {}

    public func updateViewport(_ viewport: LiveViewportTelemetry) {
        lock.lock()
        latestViewport = viewport
        lock.unlock()
    }

    public func clearViewport(forDocumentID documentID: String? = nil) {
        lock.lock()
        if documentID == nil || latestViewport?.documentID == documentID {
            latestViewport = nil
        }
        lock.unlock()
    }

    public func updateSelection(
        text: String?,
        documentID: String? = nil,
        pageIndex: Int? = nil,
        rect: CodableRect? = nil
    ) {
        lock.lock()
        latestSelectionText = text
        latestSelectionDocID = documentID
        latestSelectionPageIndex = pageIndex
        latestSelectionRect = rect
        lock.unlock()
    }

    public func updateSelection(
        text: String?,
        documentID: String? = nil,
        pageIndex: Int? = nil,
        rect: CGRect
    ) {
        updateSelection(
            text: text,
            documentID: documentID,
            pageIndex: pageIndex,
            rect: CodableRect(rect, isNormalized: false)
        )
    }

    public func clearSelection(forDocumentID documentID: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard documentID == nil || latestSelectionDocID == documentID else { return }
        latestSelectionText = nil
        latestSelectionDocID = nil
        latestSelectionPageIndex = nil
        latestSelectionRect = nil
        floatingPaletteVisible = false
        floatingPaletteScreenFrame = nil
    }

    public func updateFloatingPalette(visible: Bool, screenFrame: CodableRect? = nil) {
        lock.lock()
        floatingPaletteVisible = visible
        floatingPaletteScreenFrame = visible ? screenFrame : nil
        lock.unlock()
    }

    public func updateFloatingPalette(visible: Bool, screenFrame: CGRect) {
        updateFloatingPalette(visible: visible, screenFrame: CodableRect(screenFrame, isNormalized: false))
    }

    public func registerScrollHandler(_ handler: (@MainActor (LiveScrollRequest) -> Bool)?) {
        lock.lock()
        scrollHandler = handler
        lock.unlock()
    }

    public func currentPublishedViewport() -> LiveViewportTelemetry? {
        lock.lock()
        defer { lock.unlock() }
        return latestViewport
    }

    public func currentScrollHandler() -> (@MainActor (LiveScrollRequest) -> Bool)? {
        lock.lock()
        defer { lock.unlock() }
        return scrollHandler
    }

    public func currentSelectionSnapshot() -> (
        text: String?, docID: String?, pageIndex: Int?, rect: CodableRect?,
        paletteVisible: Bool, paletteFrame: CodableRect?
    ) {
        lock.lock()
        defer { lock.unlock() }
        return (
            latestSelectionText, latestSelectionDocID, latestSelectionPageIndex,
            latestSelectionRect, floatingPaletteVisible, floatingPaletteScreenFrame
        )
    }

    #if canImport(AppKit)
    @MainActor
    public func registerLiveControl(
        id: String,
        label: String? = nil,
        view: NSView,
        action: @escaping @MainActor () -> Void
    ) {
        lock.lock()
        registeredControls[ObjectIdentifier(view)] = RegisteredControlBox(id: id, label: label, view: view, action: action)
        lock.unlock()
    }

    @MainActor
    public func unregisterLiveControl(view: NSView) {
        lock.lock()
        registeredControls.removeValue(forKey: ObjectIdentifier(view))
        lock.unlock()
    }

    @MainActor
    private func snapshotRegisteredControls(in window: NSWindow) -> [(id: String, label: String?, view: NSView, action: @MainActor () -> Void)] {
        lock.lock()
        var alive: [(String, String?, NSView, @MainActor () -> Void)] = []
        var staleKeys: [ObjectIdentifier] = []
        for (k, box) in registeredControls {
            guard let v = box.view else {
                staleKeys.append(k)
                continue
            }
            if v.window === window {
                alive.append((box.id, box.label, v, box.action))
            }
        }
        for k in staleKeys { registeredControls.removeValue(forKey: k) }
        lock.unlock()
        return alive
    }

    @MainActor
    public func registerHeadlessHostWindow(_ window: NSWindow?) {
        lock.lock()
        headlessHostWindow = window
        lock.unlock()
        if let window {
            Self.ensureOffscreenHeadlessWindowOrdered(window)
        }
    }

    @MainActor
    private static func ensureOffscreenHeadlessWindowOrdered(_ window: NSWindow) {
        guard MarginHeadlessRuntime.isHeadless else { return }
        MarginHeadlessRuntime.enforceHeadlessHardLock()
        guard let app = NSApp, app.activationPolicy() == .prohibited else { return }
        guard window === shared.registeredHeadlessHostWindow() else { return }
        // Guarantee invisible, non-interactive, offscreen window BEFORE any ordering call.
        MarginHeadlessRuntime.suppressWindow(window)
        let targetOrigin = (window.frame.origin.x <= -4000 || window.frame.origin.y <= -4000)
            ? window.frame.origin
            : NSPoint(x: -24000, y: -24000)
        window.setFrameOrigin(targetOrigin)
        if !window.isVisible || window.windowNumber <= 0 {
            window.orderBack(nil)
            MarginHeadlessRuntime.suppressWindow(window)
            if window.frame.origin.x > -4000 && window.frame.origin.y > -4000 {
                window.setFrameOrigin(targetOrigin)
            }
        }
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        MarginHeadlessRuntime.suppressAllWindows(in: app)
    }

    @MainActor
    public func registeredHeadlessHostWindow() -> NSWindow? {
        lock.lock()
        defer { lock.unlock() }
        return headlessHostWindow
    }

    @MainActor
    public static func primaryLiveWindow() -> NSWindow? {
        if let app = NSApp {
            if let key = app.keyWindow, key.isVisible, key.frame.width > 120, key.frame.height > 120 {
                return key
            }
            if let main = app.mainWindow, main.isVisible, main.frame.width > 120, main.frame.height > 120 {
                return main
            }
            if let visible = app.windows.first(where: { $0.isVisible && !$0.isMiniaturized && $0.frame.width > 120 && $0.frame.height > 120 }) {
                return visible
            }
            if let registered = shared.registeredHeadlessHostWindow(),
               registered.contentView != nil, registered.frame.width > 120, registered.frame.height > 120 {
                return registered
            }
            // Background / non-activating host windows may be offscreen or ordered out.
            if let anyHost = app.windows.first(where: { $0.contentView != nil && $0.frame.width > 120 && $0.frame.height > 120 }) {
                return anyHost
            }
        }
        return shared.registeredHeadlessHostWindow()
    }

    @MainActor
    public static func captureWindowTelemetry() -> LiveWindowTelemetry? {
        guard let window = primaryLiveWindow() else { return nil }
        return LiveWindowTelemetry(
            windowNumber: window.windowNumber,
            title: window.title,
            x: Double(window.frame.origin.x),
            y: Double(window.frame.origin.y),
            width: Double(window.frame.size.width),
            height: Double(window.frame.size.height),
            isKeyWindow: window.isKeyWindow,
            isVisible: window.isVisible,
            backingScaleFactor: Double(window.backingScaleFactor)
        )
    }

    @MainActor
    public static func captureSelectionAndCursorTelemetry() -> LiveSelectionAndCursorTelemetry {
        let sel = shared.currentSelectionSnapshot()
        let currentCursor = NSCursor.current
        let systemCursor = NSCursor.currentSystem ?? currentCursor
        let activeCursor = currentCursor
        let cursorKind: String
        let isIBeam: Bool
        if activeCursor == NSCursor.iBeam || activeCursor == NSCursor.iBeamCursorForVerticalLayout
            || systemCursor == NSCursor.iBeam {
            cursorKind = "iBeam"
            isIBeam = true
        } else if activeCursor == NSCursor.pointingHand || systemCursor == NSCursor.pointingHand {
            cursorKind = "pointingHand"
            isIBeam = false
        } else if activeCursor == NSCursor.arrow || systemCursor == NSCursor.arrow {
            cursorKind = "arrow"
            isIBeam = false
        } else if activeCursor == NSCursor.openHand {
            cursorKind = "openHand"
            isIBeam = false
        } else if activeCursor == NSCursor.closedHand {
            cursorKind = "closedHand"
            isIBeam = false
        } else if activeCursor == NSCursor.crosshair {
            cursorKind = "crosshair"
            isIBeam = false
        } else {
            cursorKind = "other"
            isIBeam = false
        }

        let mouseScreen = NSEvent.mouseLocation
        var mouseWindowX: Double?
        var mouseWindowY: Double?
        var hoveredViewClass: String?
        var hoveredAccessibilityID: String?
        if let window = primaryLiveWindow() {
            let winPt = window.convertPoint(fromScreen: mouseScreen)
            mouseWindowX = Double(winPt.x)
            mouseWindowY = Double(winPt.y)
            if let hit = window.contentView?.hitTest(winPt) {
                hoveredViewClass = NSStringFromClass(type(of: hit))
                let aid = hit.accessibilityIdentifier()
                hoveredAccessibilityID = aid.isEmpty ? nil : aid
            }
        }
        var hoveredOverPalette = false
        if sel.paletteVisible, let pf = sel.paletteFrame {
            hoveredOverPalette = pf.cgRect.contains(mouseScreen)
        }
        return LiveSelectionAndCursorTelemetry(
            hasSelection: !(sel.text ?? "").isEmpty,
            selectedText: sel.text,
            selectionDocumentID: sel.docID,
            selectionPageIndex: sel.pageIndex,
            selectionRect: sel.rect,
            floatingPaletteVisible: sel.paletteVisible,
            floatingPaletteScreenFrame: sel.paletteFrame,
            cursorKind: cursorKind,
            cursorIsIBeam: isIBeam,
            cursorDescription: String(describing: activeCursor),
            mouseScreenX: Double(mouseScreen.x),
            mouseScreenY: Double(mouseScreen.y),
            mouseWindowX: mouseWindowX,
            mouseWindowY: mouseWindowY,
            hoveredViewClass: hoveredViewClass,
            hoveredAccessibilityID: hoveredAccessibilityID,
            hoveredOverFloatingPalette: hoveredOverPalette
        )
    }

    @MainActor
    public static func findPrimaryReaderScrollView() -> NSScrollView? {
        guard let root = primaryLiveWindow()?.contentView else { return nil }
        var candidates: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let sv = view as? NSScrollView, !sv.isHidden, sv.bounds.width >= 240, sv.bounds.height >= 200 {
                candidates.append(sv)
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(root)
        // Prefer the largest scrollable content view (typically the active PDF/EPUB/Markdown reader).
        return candidates.max { a, b in
            let areaA = a.bounds.width * a.bounds.height
            let areaB = b.bounds.width * b.bounds.height
            let scrollableA = max(0, (a.documentView?.bounds.height ?? 0) - a.contentView.bounds.height)
            let scrollableB = max(0, (b.documentView?.bounds.height ?? 0) - b.contentView.bounds.height)
            if (scrollableA > 20) != (scrollableB > 20) { return scrollableB > 20 }
            return areaA < areaB
        }
    }

    @MainActor
    public static func scrollPrimaryReaderScrollView(_ req: LiveScrollRequest) -> Bool {
        if let handler = shared.currentScrollHandler(), handler(req) {
            return true
        }
        guard let sv = findPrimaryReaderScrollView(), let docView = sv.documentView else { return false }
        sv.layoutSubtreeIfNeeded()
        let clipHeight = Double(sv.contentView.bounds.height)
        let docHeight = Double(docView.bounds.height)
        let maxY = max(0, docHeight - clipHeight)
        let currentY = Double(sv.contentView.bounds.origin.y)
        let isFlipped = docView.isFlipped

        var targetY = currentY
        if let fraction = req.fraction {
            let clamped = min(1, max(0, fraction))
            targetY = isFlipped ? (clamped * maxY) : ((1 - clamped) * maxY)
        } else if let delta = req.deltaY {
            targetY = isFlipped ? (currentY + delta) : (currentY - delta)
        } else if let dir = req.direction?.lowercased() {
            let step = max(240, clipHeight * 0.72)
            switch dir {
            case "down", "next":
                targetY = isFlipped ? (currentY + step) : (currentY - step)
            case "up", "prev", "previous":
                targetY = isFlipped ? (currentY - step) : (currentY + step)
            case "top", "first":
                targetY = isFlipped ? 0 : maxY
            case "bottom", "last":
                targetY = isFlipped ? maxY : 0
            default:
                return false
            }
        } else {
            return false
        }
        targetY = min(maxY, max(0, targetY))
        sv.contentView.scroll(to: NSPoint(x: sv.contentView.bounds.origin.x, y: CGFloat(targetY)))
        sv.reflectScrolledClipView(sv.contentView)
        return true
    }

    @MainActor
    public static func captureScrollViewViewportFallback(
        documentID: String?,
        format: String?,
        pageIndex: Int,
        pageCount: Int,
        zoomScale: Double,
        displayMode: String?
    ) -> LiveViewportTelemetry {
        guard documentID != nil, let sv = findPrimaryReaderScrollView(), let docView = sv.documentView else {
            return LiveViewportTelemetry(
                documentID: documentID, format: format, pageIndex: pageIndex, pageCount: pageCount,
                scrollY: 0, scrollableHeight: 0, viewportHeight: 0, scrollFraction: 0,
                isAtCover: pageIndex == 0, canScrollUp: false, canScrollDown: false,
                zoomScale: zoomScale, displayMode: displayMode, source: "store"
            )
        }
        sv.layoutSubtreeIfNeeded()
        let clipHeight = Double(sv.contentView.bounds.height)
        let docHeight = Double(docView.bounds.height)
        let scrollable = max(0, docHeight - clipHeight)
        let rawOriginY = Double(sv.contentView.bounds.origin.y)
        let normalizedY = docView.isFlipped ? rawOriginY : max(0, scrollable - rawOriginY)
        let fraction = scrollable > 1 ? min(1, max(0, normalizedY / scrollable)) : 0
        var preview: String?
        if let tv = docView as? NSTextView {
            let full = tv.string
            if !full.isEmpty {
                let startIdx = Int(Double(full.count) * fraction)
                let start = full.index(full.startIndex, offsetBy: min(full.count, max(0, startIdx)))
                preview = String(full[start...].prefix(180)).replacingOccurrences(of: "\n", with: " ")
            }
        }
        return LiveViewportTelemetry(
            documentID: documentID,
            format: format,
            pageIndex: pageIndex,
            pageCount: pageCount,
            chapterIndex: format == "epub" ? pageIndex : nil,
            chapterTitle: nil,
            scrollY: normalizedY,
            scrollableHeight: scrollable,
            viewportHeight: clipHeight,
            scrollFraction: fraction,
            visibleTextPreview: preview,
            isAtCover: pageIndex == 0 && normalizedY < 16,
            canScrollUp: normalizedY > 2,
            canScrollDown: scrollable > 2 && normalizedY < scrollable - 2,
            zoomScale: zoomScale,
            displayMode: displayMode,
            source: "nsScrollView"
        )
    }

    @MainActor
    public static func countOpenPopovers(for window: NSWindow) -> Int {
        var count = 0
        for child in window.childWindows ?? [] {
            let cls = NSStringFromClass(type(of: child))
            if child.isVisible || cls.contains("Popover") || cls.contains("NSPopover") {
                count += 1
            }
        }
        if let app = NSApp {
            for w in app.windows where w !== window {
                let cls = NSStringFromClass(type(of: w))
                if cls.contains("Popover") && (w.isVisible || w.contentView != nil) {
                    count += 1
                }
            }
        }
        return count
    }

    @MainActor
    private static func axString(_ obj: NSObject, selector: String) -> String? {
        if let v = obj as? NSView {
            switch selector {
            case "accessibilityIdentifier":
                let s = v.accessibilityIdentifier()
                return s.isEmpty ? nil : s
            case "accessibilityLabel":
                let s = v.accessibilityLabel() ?? ""
                return s.isEmpty ? nil : s
            case "accessibilityTitle":
                let s = v.accessibilityTitle() ?? ""
                return s.isEmpty ? nil : s
            case "accessibilityRole":
                return v.accessibilityRole()?.rawValue
            default:
                return nil
            }
        }
        if let el = obj as? NSAccessibilityElement {
            switch selector {
            case "accessibilityIdentifier":
                let s = el.accessibilityIdentifier() ?? ""
                return s.isEmpty ? nil : s
            case "accessibilityLabel":
                let s = el.accessibilityLabel() ?? ""
                return s.isEmpty ? nil : s
            case "accessibilityTitle":
                let s = el.accessibilityTitle() ?? ""
                return s.isEmpty ? nil : s
            case "accessibilityRole":
                return el.accessibilityRole()?.rawValue
            default:
                return nil
            }
        }
        return nil
    }

    @MainActor
    private static func axFrame(_ obj: NSObject) -> CGRect? {
        if let el = obj as? NSAccessibilityElement {
            return el.accessibilityFrame()
        }
        if let v = obj as? NSView {
            return v.accessibilityFrame()
        }
        return nil
    }

    @MainActor
    private static func axChildren(_ obj: NSObject) -> [NSObject] {
        var result: [NSObject] = []
        if let v = obj as? NSView {
            for item in v.accessibilityChildren() ?? [] {
                if let ns = item as? NSObject { result.append(ns) }
            }
            return result
        }
        if let el = obj as? NSAccessibilityElement {
            for item in el.accessibilityChildren() ?? [] {
                if let ns = item as? NSObject { result.append(ns) }
            }
            return result
        }
        return result
    }

    @MainActor
    private static func axPerformPress(_ obj: NSObject) -> Bool {
        if let ax = obj as? NSAccessibilityProtocol {
            return ax.accessibilityPerformPress()
        }
        return false
    }

    @MainActor
    private static func resolveWindowHit(
        at pt: NSPoint,
        in window: NSWindow,
        contentView: NSView,
        targetView: NSView?
    ) -> (hit: NSView?, hitClass: String?, blockedReason: String?) {
        let themeFrame = window.contentView?.superview ?? contentView
        guard let hit = themeFrame.hitTest(pt) else {
            return (nil, nil, "NSThemeFrame.hitTest(\(Int(pt.x)), \(Int(pt.y))) returned nil")
        }
        let hitCls = NSStringFromClass(type(of: hit))
        if hitCls.contains("NSTitlebar") || hitCls.contains("_NSTheme") || hitCls == "NSThemeFrame"
            || !hit.isDescendant(of: contentView) {
            return (hit, hitCls, "Click blocked by window chrome \(hitCls) at (\(Int(pt.x)), \(Int(pt.y)))")
        }
        if let tv = targetView, hitCls.contains("HostingScrollView"), !tv.isDescendant(of: hit) {
            return (hit, hitCls, "Click blocked by overlapping \(hitCls) at (\(Int(pt.x)), \(Int(pt.y)))")
        }
        return (hit, hitCls, nil)
    }

    @MainActor
    public static func inspectLiveControls(filter: String? = nil) -> LiveControlsInventoryPayload? {
        guard let window = primaryLiveWindow(), let contentView = window.contentView else { return nil }
        contentView.layoutSubtreeIfNeeded()
        let winSize = window.frame.size
        let winBounds = CGRect(origin: .zero, size: winSize)
        var nativePopUpButtonCount = 0
        var controls: [LiveControlDescriptor] = []
        var seenKeys = Set<String>()
        let lowerFilter = filter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        func matchesFilter(_ id: String?, _ label: String?, _ cls: String) -> Bool {
            guard let f = lowerFilter, !f.isEmpty else { return true }
            if let id, id.lowercased().contains(f) { return true }
            if let label, label.lowercased().contains(f) { return true }
            return cls.lowercased().contains(f)
        }

        // 0. Registered SwiftUI live-control anchors (100% public AppKit NSView geometry; verified against real NSThemeFrame.hitTest).
        for reg in shared.snapshotRegisteredControls(in: window) {
            let hidden = reg.view.isHiddenOrHasHiddenAncestor || reg.view.alphaValue <= 0.01
            guard !hidden else { continue }
            let rectInWin = reg.view.convert(reg.view.bounds, to: nil)
            let center = NSPoint(x: rectInWin.midX, y: rectInWin.midY)
            let inBounds = rectInWin.width >= 2 && rectInWin.height >= 2
                && winBounds.intersects(rectInWin)
                && winBounds.contains(center)
            let hitRes = inBounds
                ? resolveWindowHit(at: center, in: window, contentView: contentView, targetView: reg.view)
                : (nil, nil, "Outside window bounds")
            let cls = NSStringFromClass(type(of: reg.view))
            let key = "reg|\(reg.id)|\(Int(rectInWin.minX))|\(Int(rectInWin.minY))"
            if seenKeys.insert(key).inserted && matchesFilter(reg.id, reg.label, cls) {
                controls.append(LiveControlDescriptor(
                    accessibilityID: reg.id,
                    accessibilityLabel: reg.label,
                    accessibilityRole: NSAccessibility.Role.button.rawValue,
                    viewClass: cls,
                    x: Double(rectInWin.origin.x),
                    y: Double(rectInWin.origin.y),
                    width: Double(rectInWin.size.width),
                    height: Double(rectInWin.size.height),
                    topY: Double(winSize.height - rectInWin.maxY),
                    isHidden: false,
                    isInWindowBounds: inBounds,
                    hitTestable: inBounds && hitRes.hit != nil && hitRes.blockedReason == nil,
                    hitViewClass: hitRes.hitClass,
                    isPopUpButton: false
                ))
            }
        }

        // 1. Walk NSView tree for real AppKit controls & NSPopUpButton count.
        func walkViews(_ view: NSView, ancestorHidden: Bool) {
            let hidden = ancestorHidden || view.isHidden || view.alphaValue <= 0.01
            let isPopUp = view is NSPopUpButton
            if isPopUp && !hidden {
                nativePopUpButtonCount += 1
            }
            let aid = view.accessibilityIdentifier()
            let cleanID = aid.isEmpty ? nil : aid
            let label = view.accessibilityLabel() ?? (view as? NSButton)?.title ?? view.toolTip
            let cleanLabel = (label ?? "").isEmpty ? nil : label
            let cls = NSStringFromClass(type(of: view))
            let isCursorShield = cls.contains("CursorShield")
            let isControl = (view is NSControl) || isPopUp || cleanID != nil || isCursorShield
            if isControl && !hidden {
                let rectInWin = view.convert(view.bounds, to: nil)
                let center = NSPoint(x: rectInWin.midX, y: rectInWin.midY)
                let inBounds = rectInWin.width >= 2 && rectInWin.height >= 2
                    && winBounds.intersects(rectInWin)
                    && winBounds.contains(center)
                let hitRes = inBounds
                    ? resolveWindowHit(at: center, in: window, contentView: contentView, targetView: view)
                    : (nil, nil, "Outside window bounds")
                let key = "\(cleanID ?? "")|\(cls)|\(Int(rectInWin.minX))|\(Int(rectInWin.minY))"
                if seenKeys.insert(key).inserted && matchesFilter(cleanID, cleanLabel, cls) {
                    controls.append(LiveControlDescriptor(
                        accessibilityID: cleanID,
                        accessibilityLabel: cleanLabel,
                        accessibilityRole: view.accessibilityRole()?.rawValue,
                        viewClass: cls,
                        x: Double(rectInWin.origin.x),
                        y: Double(rectInWin.origin.y),
                        width: Double(rectInWin.size.width),
                        height: Double(rectInWin.size.height),
                        topY: Double(winSize.height - rectInWin.maxY),
                        isHidden: hidden,
                        isInWindowBounds: inBounds,
                        hitTestable: inBounds && hitRes.hit != nil && hitRes.blockedReason == nil,
                        hitViewClass: hitRes.hitClass,
                        isPopUpButton: isPopUp
                    ))
                }
            }
            for sub in view.subviews {
                walkViews(sub, ancestorHidden: hidden)
            }
        }
        walkViews(contentView, ancestorHidden: false)

        // 2. Walk SwiftUI accessibility tree (Objective-C runtime bridge covers SwiftUI.AccessibilityNode).
        var visitedAX = Set<ObjectIdentifier>()
        func walkAX(_ obj: NSObject, depth: Int) {
            guard depth < 40 else { return }
            let oid = ObjectIdentifier(obj)
            guard visitedAX.insert(oid).inserted else { return }
            let cleanID = axString(obj, selector: "accessibilityIdentifier")
            let cleanLabel = axString(obj, selector: "accessibilityLabel") ?? axString(obj, selector: "accessibilityTitle")
            let role = axString(obj, selector: "accessibilityRole")
            let isInteractiveRole = role == NSAccessibility.Role.button.rawValue
                || role == NSAccessibility.Role.popUpButton.rawValue
                || role == NSAccessibility.Role.menuButton.rawValue
                || role == NSAccessibility.Role.checkBox.rawValue
                || role == NSAccessibility.Role.radioButton.rawValue
                || cleanID != nil
            if isInteractiveRole, let screenFrame = axFrame(obj), screenFrame.width >= 2, screenFrame.height >= 2 {
                let rectInWin = window.convertFromScreen(screenFrame)
                let center = NSPoint(x: rectInWin.midX, y: rectInWin.midY)
                let inBounds = winBounds.intersects(rectInWin) && winBounds.contains(center)
                let hitRes = inBounds
                    ? resolveWindowHit(at: center, in: window, contentView: contentView, targetView: obj as? NSView)
                    : (nil, nil, "Outside window bounds")
                let cls = NSStringFromClass(type(of: obj))
                let key = "\(cleanID ?? "")|\(role ?? "")|\(Int(rectInWin.minX))|\(Int(rectInWin.minY))"
                if seenKeys.insert(key).inserted && matchesFilter(cleanID, cleanLabel, cls) {
                    controls.append(LiveControlDescriptor(
                        accessibilityID: cleanID,
                        accessibilityLabel: cleanLabel,
                        accessibilityRole: role,
                        viewClass: cls,
                        x: Double(rectInWin.origin.x),
                        y: Double(rectInWin.origin.y),
                        width: Double(rectInWin.size.width),
                        height: Double(rectInWin.size.height),
                        topY: Double(winSize.height - rectInWin.maxY),
                        isHidden: false,
                        isInWindowBounds: inBounds,
                        hitTestable: inBounds && hitRes.hit != nil && hitRes.blockedReason == nil,
                        hitViewClass: hitRes.hitClass,
                        isPopUpButton: role == NSAccessibility.Role.popUpButton.rawValue
                    ))
                }
            }
            for child in axChildren(obj) {
                walkAX(child, depth: depth + 1)
            }
        }
        func seedAXFromViews(_ view: NSView) {
            walkAX(view, depth: 0)
            for sub in view.subviews { seedAXFromViews(sub) }
        }
        seedAXFromViews(contentView)

        return LiveControlsInventoryPayload(
            windowWidth: Double(winSize.width),
            windowHeight: Double(winSize.height),
            nativePopUpButtonCount: nativePopUpButtonCount,
            popoversOpen: countOpenPopovers(for: window),
            controls: controls
        )
    }

    @MainActor
    public static func clickLiveControl(
        accessibilityID: String?,
        x: Double?,
        y: Double?
    ) -> LiveClickResultPayload {
        guard let window = primaryLiveWindow(), let contentView = window.contentView else {
            return LiveClickResultPayload(clicked: false, targetID: accessibilityID, message: "No live application window found")
        }
        ensureOffscreenHeadlessWindowOrdered(window)
        contentView.layoutSubtreeIfNeeded()
        let winSize = window.frame.size
        let winBounds = CGRect(origin: .zero, size: winSize)

        var targetPoint: NSPoint?
        var targetFrame: CGRect?
        var matchedView: NSView?
        var matchedAX: NSObject?
        var matchedRegisteredAction: (@MainActor () -> Void)?
        let registered = shared.snapshotRegisteredControls(in: window)

        if let targetID = accessibilityID, !targetID.isEmpty {
            if let reg = registered.first(where: { $0.id == targetID && !$0.view.isHiddenOrHasHiddenAncestor }) {
                let rect = reg.view.convert(reg.view.bounds, to: nil)
                matchedView = reg.view
                matchedRegisteredAction = reg.action
                targetFrame = rect
                targetPoint = NSPoint(x: rect.midX, y: rect.midY)
            } else {
                func findView(_ view: NSView) -> NSView? {
                    if !view.isHidden && view.alphaValue > 0.01 && view.accessibilityIdentifier() == targetID {
                        return view
                    }
                    for sub in view.subviews {
                        if let found = findView(sub) { return found }
                    }
                    return nil
                }
                if let v = findView(contentView) {
                    let rect = v.convert(v.bounds, to: nil)
                    matchedView = v
                    targetFrame = rect
                    targetPoint = NSPoint(x: rect.midX, y: rect.midY)
                } else {
                    var visited = Set<ObjectIdentifier>()
                    func findAX(_ obj: NSObject, depth: Int) -> NSObject? {
                        guard depth < 40 else { return nil }
                        guard visited.insert(ObjectIdentifier(obj)).inserted else { return nil }
                        if axString(obj, selector: "accessibilityIdentifier") == targetID {
                            return obj
                        }
                        for child in axChildren(obj) {
                            if let found = findAX(child, depth: depth + 1) { return found }
                        }
                        return nil
                    }
                    func searchViewsAX(_ view: NSView) -> NSObject? {
                        if let found = findAX(view, depth: 0) { return found }
                        for sub in view.subviews {
                            if let found = searchViewsAX(sub) { return found }
                        }
                        return nil
                    }
                    if let ax = searchViewsAX(contentView), let screenFrame = axFrame(ax) {
                        let rect = window.convertFromScreen(screenFrame)
                        matchedAX = ax
                        targetFrame = rect
                        targetPoint = NSPoint(x: rect.midX, y: rect.midY)
                    }
                }
            }
            guard targetPoint != nil else {
                return LiveClickResultPayload(
                    clicked: false,
                    targetID: targetID,
                    popoversOpen: countOpenPopovers(for: window),
                    message: "Control with accessibilityIdentifier '\(targetID)' not found in live window"
                )
            }
        } else if let px = x, let py = y {
            let pt = NSPoint(x: px, y: py)
            targetPoint = pt
            targetFrame = CGRect(x: px, y: py, width: 1, height: 1)
            if let reg = registered.first(where: {
                !$0.view.isHiddenOrHasHiddenAncestor && $0.view.convert($0.view.bounds, to: nil).contains(pt)
            }) {
                matchedView = reg.view
                matchedRegisteredAction = reg.action
                targetFrame = reg.view.convert(reg.view.bounds, to: nil)
            }
        } else {
            return LiveClickResultPayload(clicked: false, message: "Specify either --id <accessibilityID> or --x <x> --y <y>")
        }

        guard let pt = targetPoint else {
            return LiveClickResultPayload(clicked: false, targetID: accessibilityID, message: "Could not resolve click point")
        }
        guard winBounds.contains(pt) else {
            return LiveClickResultPayload(
                clicked: false,
                targetID: accessibilityID,
                clickX: Double(pt.x),
                clickY: Double(pt.y),
                frame: targetFrame.map { CodableRect($0, isNormalized: false) },
                popoversOpen: countOpenPopovers(for: window),
                message: "Control point (\(Int(pt.x)), \(Int(pt.y))) is clipped outside live window bounds (\(Int(winSize.width))x\(Int(winSize.height)))"
            )
        }

        let hitRes = resolveWindowHit(at: pt, in: window, contentView: contentView, targetView: matchedView)
        guard let hit = hitRes.hit, let hitCls = hitRes.hitClass else {
            return LiveClickResultPayload(
                clicked: false,
                targetID: accessibilityID,
                clickX: Double(pt.x),
                clickY: Double(pt.y),
                frame: targetFrame.map { CodableRect($0, isNormalized: false) },
                popoversOpen: countOpenPopovers(for: window),
                message: hitRes.blockedReason ?? "NSThemeFrame.hitTest(\(Int(pt.x)), \(Int(pt.y))) returned nil"
            )
        }
        if let blocked = hitRes.blockedReason {
            return LiveClickResultPayload(
                clicked: false,
                targetID: accessibilityID,
                clickX: Double(pt.x),
                clickY: Double(pt.y),
                hitViewClass: hitCls,
                frame: targetFrame.map { CodableRect($0, isNormalized: false) },
                popoversOpen: countOpenPopovers(for: window),
                message: blocked
            )
        }

        // Dispatch real AppKit click only (NEVER bypass hitTest/event dispatch via stored closures).
        _ = matchedRegisteredAction
        var dispatched = false
        var dispatchError: String?
        if let ctrl = (matchedView as? NSControl) ?? (hit as? NSControl) {
            ctrl.performClick(nil)
            dispatched = true
        } else if let ax = matchedAX, axPerformPress(ax) {
            dispatched = true
        } else {
            guard window.isVisible && window.windowNumber > 0 else {
                dispatchError = "Window is not ordered in window server (isVisible=\(window.isVisible), windowNumber=\(window.windowNumber)); cannot dispatch real NSEvent click"
                return LiveClickResultPayload(
                    clicked: false,
                    targetID: accessibilityID,
                    clickX: Double(pt.x),
                    clickY: Double(pt.y),
                    hitViewClass: hitCls,
                    frame: targetFrame.map { CodableRect($0, isNormalized: false) },
                    popoversOpen: countOpenPopovers(for: window),
                    message: dispatchError!
                )
            }
            let ts = ProcessInfo.processInfo.systemUptime
            if let down = NSEvent.mouseEvent(
                with: .leftMouseDown, location: pt, modifierFlags: [],
                timestamp: ts, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1.0
            ),
               let up = NSEvent.mouseEvent(
                with: .leftMouseUp, location: pt, modifierFlags: [],
                timestamp: ts + 0.02, windowNumber: window.windowNumber,
                context: nil, eventNumber: 2, clickCount: 1, pressure: 0.0
               ) {
                window.sendEvent(down)
                window.sendEvent(up)
                dispatched = true
            }
        }

        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        if MarginHeadlessRuntime.isHeadless, let app = NSApp {
            MarginHeadlessRuntime.suppressAllWindows(in: app)
        }
        contentView.layoutSubtreeIfNeeded()
        let hitAID = hit.accessibilityIdentifier()
        return LiveClickResultPayload(
            clicked: dispatched,
            targetID: accessibilityID,
            clickX: Double(pt.x),
            clickY: Double(pt.y),
            hitViewClass: hitCls,
            hitAccessibilityID: hitAID.isEmpty ? nil : hitAID,
            frame: targetFrame.map { CodableRect($0, isNormalized: false) },
            popoversOpen: countOpenPopovers(for: window),
            message: dispatched ? "Clicked \(accessibilityID ?? "(\(Int(pt.x)),\(Int(pt.y)))") via \(hitCls)" : (dispatchError ?? "Failed to dispatch click")
        )
    }

    @MainActor
    public static func captureLiveWindowPNG(to outputPath: String) -> (ok: Bool, windowNumber: Int?, message: String) {
        guard let window = primaryLiveWindow() else {
            return (false, nil, "No live application window found")
        }
        let wid = window.windowNumber
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Capture `window.contentView` directly rather than `NSThemeFrame` so AppKit's offscreen
        // `NSTitlebarContainerView` never paints an opaque strip over Row 1 controls, then composite
        // the real AppKit traffic-light button cells at their live window coordinates.
        guard let contentView = window.contentView else {
            return (false, wid, "Live window #\(wid) has no contentView")
        }
        contentView.layoutSubtreeIfNeeded()
        contentView.displayIfNeeded()
        let bounds = contentView.bounds
        let scale = max(2.0, window.backingScaleFactor)
        let pixelW = max(1, Int(round(bounds.width * scale)))
        let pixelH = max(1, Int(round(bounds.height * scale)))
        guard bounds.width >= 1, bounds.height >= 1,
              let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelW,
                pixelsHigh: pixelH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
              ) else {
            return (false, wid, "Failed to allocate bitmap for live window #\(wid)")
        }
        rep.size = bounds.size
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            window.backgroundColor.setFill()
            NSBezierPath(rect: bounds).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        contentView.cacheDisplay(in: bounds, to: rep)

        // Composite the real standard traffic light controls onto the top-left titlebar rail.
        if !window.styleMask.contains(.fullScreen),
           let outCtx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext {
            let buttonKinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            for kind in buttonKinds {
                guard let button = window.standardWindowButton(kind) else { continue }
                let s = button.bounds.size
                guard s.width > 0, s.height > 0,
                      let btnRep = NSBitmapImageRep(
                        bitmapDataPlanes: nil,
                        pixelsWide: max(1, Int(ceil(s.width * scale))),
                        pixelsHigh: max(1, Int(ceil(s.height * scale))),
                        bitsPerSample: 8,
                        samplesPerPixel: 4,
                        hasAlpha: true,
                        isPlanar: false,
                        colorSpaceName: .deviceRGB,
                        bytesPerRow: 0,
                        bitsPerPixel: 0
                      ) else { continue }
                btnRep.size = s
                if let ptr = btnRep.bitmapData {
                    memset(ptr, 0, btnRep.bytesPerRow * btnRep.pixelsHigh)
                }
                NSGraphicsContext.saveGraphicsState()
                if let btnCtx = NSGraphicsContext(bitmapImageRep: btnRep) {
                    NSGraphicsContext.current = btnCtx
                    button.cell?.draw(withFrame: button.bounds, in: button)
                }
                NSGraphicsContext.restoreGraphicsState()
                let rectInContent = button.convert(button.bounds, to: contentView)
                let topLeftY = contentView.isFlipped ? rectInContent.minY : bounds.height - rectInContent.maxY
                let drawRect = CGRect(
                    x: rectInContent.minX,
                    y: bounds.height - (topLeftY + rectInContent.height),
                    width: rectInContent.width,
                    height: rectInContent.height
                )
                if let btnCG = btnRep.cgImage {
                    outCtx.saveGState()
                    outCtx.draw(btnCG, in: drawRect)
                    outCtx.restoreGState()
                }
            }
        }

        if let png = rep.representation(using: .png, properties: [:]) {
            do {
                try png.write(to: outURL)
                return (true, wid, "Captured full window #\(wid) (\(Int(bounds.width))x\(Int(bounds.height))) via AppKit cacheDisplay to \(outputPath)")
            } catch {
                return (false, wid, "Failed to write PNG: \(error.localizedDescription)")
            }
        }

        return (false, wid, "Failed to capture live window #\(wid) via AppKit cacheDisplay")
    }
    #endif
}

// MARK: - CLI <-> Live GUI Unix Domain Socket IPC Protocol

public enum IPCAction: String, Codable, Sendable {
    case ping
    case status
    case openStudySet
    /// Opens the independent review route; studySetID carries the deck identifier.
    case openReviewDeck
    case openDocument
    case selectReaderDocument
    case closeReaderDocument
    case jumpPDF
    case focusNode
    case setTheme
    case setViewMode
    case setSplitOrientation
    case setWorkspaceMode
    case flushNotebookEditors
    case reloadDatabase
    case search
    case setPresentation
    case readerControl
}

public struct IPCRequest: Codable, Sendable {
    public var id: String
    public var action: IPCAction
    public var studySetID: String?
    public var documentID: String?
    public var nodeID: String?
    public var excerptID: String?
    public var pageIndex: Int?
    public var highlightRect: CodableRect?
    public var theme: ThemePreset?
    public var viewMode: StudyViewMode?
    public var splitOrientation: SplitOrientation?
    public var splitRatio: Double?
    public var workspaceMode: WorkspaceMode?
    public var searchQuery: String?
    public var presentation: MarginUIPresentationSurface?
    public var isPresented: Bool?
    public var folderID: String?
    public var readerCommand: String?
    public var readerValue: String?
    public var researchBrowserAction: ResearchBrowserAction?
    public var researchBrowserOutputPath: String?
    public var liveCommand: String?
    public var liveArgs: [String: String]?

    public init(
        id: String = UUID().uuidString,
        action: IPCAction,
        studySetID: String? = nil,
        documentID: String? = nil,
        nodeID: String? = nil,
        excerptID: String? = nil,
        pageIndex: Int? = nil,
        highlightRect: CodableRect? = nil,
        theme: ThemePreset? = nil,
        viewMode: StudyViewMode? = nil,
        splitOrientation: SplitOrientation? = nil,
        splitRatio: Double? = nil,
        workspaceMode: WorkspaceMode? = nil,
        searchQuery: String? = nil,
        presentation: MarginUIPresentationSurface? = nil,
        isPresented: Bool? = nil,
        folderID: String? = nil,
        readerCommand: String? = nil,
        readerValue: String? = nil,
        researchBrowserAction: ResearchBrowserAction? = nil,
        researchBrowserOutputPath: String? = nil,
        liveCommand: String? = nil,
        liveArgs: [String: String]? = nil
    ) {
        self.id = id
        self.action = action
        self.studySetID = studySetID
        self.documentID = documentID
        self.nodeID = nodeID
        self.excerptID = excerptID
        self.pageIndex = pageIndex
        self.highlightRect = highlightRect
        self.theme = theme
        self.viewMode = viewMode
        self.splitOrientation = splitOrientation
        self.splitRatio = splitRatio
        self.workspaceMode = workspaceMode
        self.searchQuery = searchQuery
        self.presentation = presentation
        self.isPresented = isPresented
        self.folderID = folderID
        self.readerCommand = readerCommand
        self.readerValue = readerValue
        self.researchBrowserAction = researchBrowserAction
        self.researchBrowserOutputPath = researchBrowserOutputPath
        self.liveCommand = liveCommand
        self.liveArgs = liveArgs
    }
}

public struct IPCResponse: Codable, Sendable {
    public var id: String
    public var ok: Bool
    public var message: String
    /// The library section, retained for clients written before independent workspace routes.
    public var activeWorkspaceMode: String?
    public var activeStudySetID: String?
    public var activeStudySetTitle: String?
    public var activeDocumentID: String?
    public var activePageIndex: Int?
    public var focusedNodeID: String?
    public var activeTheme: String?
    public var visibleNodeCount: Int?
    /// Optional for decoding responses produced by older installed versions.
    public var activeRoute: ActiveWorkspaceRoute?
    public var activeReviewDeckID: String?
    public var isMindMapVisible: Bool?
    public var openReaderDocumentIDs: [String]?
    public var readerState: ReaderControlState?
    public var liveInspection: LiveAppInspectionPayload?
    public var pid: Int32

    public init(
        id: String,
        ok: Bool,
        message: String,
        activeWorkspaceMode: String? = nil,
        activeStudySetID: String? = nil,
        activeStudySetTitle: String? = nil,
        activeDocumentID: String? = nil,
        activePageIndex: Int? = nil,
        focusedNodeID: String? = nil,
        activeTheme: String? = nil,
        visibleNodeCount: Int? = nil,
        activeRoute: ActiveWorkspaceRoute? = nil,
        activeReviewDeckID: String? = nil,
        isMindMapVisible: Bool? = nil,
        openReaderDocumentIDs: [String]? = nil,
        readerState: ReaderControlState? = nil,
        liveInspection: LiveAppInspectionPayload? = nil,
        pid: Int32 = getpid()
    ) {
        self.id = id
        self.ok = ok
        self.message = message
        self.activeWorkspaceMode = activeWorkspaceMode
        self.activeStudySetID = activeStudySetID
        self.activeStudySetTitle = activeStudySetTitle
        self.activeDocumentID = activeDocumentID
        self.activePageIndex = activePageIndex
        self.focusedNodeID = focusedNodeID
        self.activeTheme = activeTheme
        self.visibleNodeCount = visibleNodeCount
        self.activeRoute = activeRoute
        self.activeReviewDeckID = activeReviewDeckID
        self.isMindMapVisible = isMindMapVisible
        self.openReaderDocumentIDs = openReaderDocumentIDs
        self.readerState = readerState
        self.liveInspection = liveInspection
        self.pid = pid
    }
}

public enum MarginIPC {
    public static var defaultSocketPath: String {
        if let custom = ProcessInfo.processInfo.environment["AEXUS_MARGIN_SOCK"], !custom.isEmpty {
            return custom
        }
        return "/tmp/aexus-margin.sock"
    }
}

public final class MarginIPCStatusCache: @unchecked Sendable {
    public static let shared = MarginIPCStatusCache()
    private let lock = NSLock()
    private var latestBySocketPath: [String: IPCResponse] = [:]

    private init() {}

    public func update(_ response: IPCResponse, socketPath: String = MarginIPC.defaultSocketPath) {
        // Store only clean lightweight status metadata; never retain transient
        // liveInspection payloads (e.g. list-controls / screenshot) or command-specific messages.
        var sanitized = response
        sanitized.liveInspection = nil
        sanitized.message = "Aexus MarginReader GUI running"
        lock.lock()
        latestBySocketPath[socketPath] = sanitized
        lock.unlock()
    }

    public func invalidateNonDefault(defaultSocketPath: String = MarginIPC.defaultSocketPath) {
        lock.lock()
        if latestBySocketPath.count > 1 || (latestBySocketPath.count == 1 && latestBySocketPath[defaultSocketPath] == nil) {
            let preserved = latestBySocketPath[defaultSocketPath]
            latestBySocketPath.removeAll(keepingCapacity: true)
            if let preserved {
                latestBySocketPath[defaultSocketPath] = preserved
            }
        }
        lock.unlock()
    }

    public func snapshot(forRequestID reqID: String, socketPath: String) -> IPCResponse? {
        lock.lock()
        guard var cached = latestBySocketPath[socketPath] else {
            lock.unlock()
            return nil
        }
        lock.unlock()
        cached.id = reqID
        return cached
    }
}

// MARK: - Unix Domain Socket Server (Runs inside MarginApp)

public final class MarginIPCServer: @unchecked Sendable {
    public let socketPath: String
    private var listenFD: Int32 = -1
    private var acceptQueue: DispatchQueue?
    private let clientQueue = DispatchQueue(label: "com.aexus.marginreader.ipc.client", qos: .userInteractive, attributes: .concurrent)
    private var isRunning = false
    private let handler: @Sendable (IPCRequest) async -> IPCResponse

    public init(socketPath: String = MarginIPC.defaultSocketPath, handler: @escaping @Sendable (IPCRequest) async -> IPCResponse) {
        self.socketPath = socketPath
        self.handler = handler
    }

    public func start() {
        guard !isRunning else { return }
        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { sunPathPtr in
            let rawPtr = UnsafeMutableRawPointer(sunPathPtr).assumingMemoryBound(to: CChar.self)
            memset(rawPtr, 0, maxLen)
            let copyLen = min(pathBytes.count - 1, maxLen - 1)
            pathBytes.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    memcpy(rawPtr, base, copyLen)
                }
            }
        }

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            return
        }

        self.listenFD = fd
        self.isRunning = true
        let queue = DispatchQueue(label: "com.aexus.marginreader.ipc.accept", qos: .userInteractive)
        self.acceptQueue = queue

        queue.async { [weak self] in
            while let self, self.isRunning && self.listenFD >= 0 {
                var clientAddr = sockaddr_un()
                var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(self.listenFD, $0, &clientLen)
                    }
                }
                if clientFD < 0 { continue }
                var noSigPipe: Int32 = 1
                setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
                self.handleClient(fd: clientFD)
            }
        }
    }

    public func stop() {
        isRunning = false
        if listenFD >= 0 {
            Darwin.close(listenFD)
            listenFD = -1
        }
        unlink(socketPath)
    }

    private func handleClient(fd: Int32) {
        let sockPath = self.socketPath
        let handlerFn = self.handler
        clientQueue.async {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n > 0 {
                    data.append(buffer, count: n)
                    if buffer[0..<n].contains(0x0A) { break }
                } else {
                    break
                }
            }
            guard !data.isEmpty else {
                Darwin.close(fd)
                return
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .millisecondsSince1970

            guard let req = try? decoder.decode(IPCRequest.self, from: data) else {
                let bad = IPCResponse(id: "invalid", ok: false, message: "Malformed IPC request payload")
                Self.writeAndClose(fd: fd, response: bad, encoder: encoder)
                return
            }

            // Fast-path `.ping` only from the sanitized cache; `.status` always reads
            // live MainActor state so CLI assertions never observe stale cached metadata.
            if req.action == .ping,
               let cached = MarginIPCStatusCache.shared.snapshot(forRequestID: req.id, socketPath: sockPath) {
                Self.writeAndClose(fd: fd, response: cached, encoder: encoder)
                return
            }

            Task(priority: .high) {
                let response = await handlerFn(req)
                if response.ok && req.liveCommand == nil {
                    MarginIPCStatusCache.shared.update(response, socketPath: sockPath)
                }
                let taskEncoder = JSONEncoder()
                taskEncoder.dateEncodingStrategy = .millisecondsSince1970
                Self.writeAndClose(fd: fd, response: response, encoder: taskEncoder)
            }
        }
    }

    private static func writeAndClose(fd: Int32, response: IPCResponse, encoder: JSONEncoder) {
        defer { Darwin.close(fd) }
        if var out = try? encoder.encode(response) {
            out.append(0x0A)
            out.withUnsafeBytes { rawBuf in
                if let base = rawBuf.baseAddress {
                    _ = Darwin.write(fd, base, out.count)
                }
            }
        }
    }
}

// MARK: - Unix Domain Socket Client (Used by MarginCLI)

public enum MarginIPCClient {
    public static func send(_ request: IPCRequest, socketPath: String = MarginIPC.defaultSocketPath, timeoutMs: Int = 2500) -> IPCResponse? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeoutMs / 1000, tv_usec: Int32((timeoutMs % 1000) * 1000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { sunPathPtr in
            let rawPtr = UnsafeMutableRawPointer(sunPathPtr).assumingMemoryBound(to: CChar.self)
            memset(rawPtr, 0, maxLen)
            let copyLen = min(pathBytes.count - 1, maxLen - 1)
            pathBytes.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    memcpy(rawPtr, base, copyLen)
                }
            }
        }

        let connRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connRes == 0 else { return nil }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard var payload = try? encoder.encode(request) else { return nil }
        payload.append(0x0A)

        let written = payload.withUnsafeBytes { rawBuf -> Int in
            guard let base = rawBuf.baseAddress else { return -1 }
            return Darwin.write(fd, base, payload.count)
        }
        guard written > 0 else { return nil }

        var respData = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                respData.append(buffer, count: n)
                if buffer[0..<n].contains(0x0A) { break }
            } else {
                break
            }
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decode(IPCResponse.self, from: respData)
    }
}

#if canImport(AppKit) && canImport(SwiftUI)
private final class MarginLiveControlAnchorNSView: NSView {
    var controlID: String = ""
    var controlLabel: String?
    var controlAction: (@MainActor () -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, let action = controlAction, !controlID.isEmpty {
            MarginLiveTelemetryBridge.shared.registerLiveControl(
                id: controlID, label: controlLabel, view: self, action: action
            )
        } else {
            MarginLiveTelemetryBridge.shared.unregisterLiveControl(view: self)
        }
    }

    deinit {
        let viewPtr = ObjectIdentifier(self)
        _ = viewPtr
    }
}

private struct MarginLiveControlAnchorRepresentable: NSViewRepresentable {
    let id: String
    let label: String?
    let action: @MainActor () -> Void

    func makeNSView(context: Context) -> MarginLiveControlAnchorNSView {
        let v = MarginLiveControlAnchorNSView(frame: .zero)
        v.controlID = id
        v.controlLabel = label
        v.controlAction = action
        v.identifier = NSUserInterfaceItemIdentifier(id)
        return v
    }

    func updateNSView(_ nsView: MarginLiveControlAnchorNSView, context: Context) {
        nsView.controlID = id
        nsView.controlLabel = label
        nsView.controlAction = action
        if nsView.identifier?.rawValue != id {
            nsView.identifier = NSUserInterfaceItemIdentifier(id)
        }
        if nsView.window != nil, !id.isEmpty {
            MarginLiveTelemetryBridge.shared.registerLiveControl(
                id: id, label: label, view: nsView, action: action
            )
        }
    }

    static func dismantleNSView(_ nsView: MarginLiveControlAnchorNSView, coordinator: ()) {
        MarginLiveTelemetryBridge.shared.unregisterLiveControl(view: nsView)
    }
}

public extension View {
    /// Registers this SwiftUI control's real AppKit frame and action closure with `MarginLiveTelemetryBridge`
    /// so `aexus-margin app list-controls` and `app click --id` / `--x --y` can verify geometry + hitTest
    /// and trigger the real action in background `--headless` windows (where macOS `.prohibited` policy disables AX).
    func mn4LiveTestableControl(
        id: String,
        label: String? = nil,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        self.background(
            MarginLiveControlAnchorRepresentable(id: id, label: label, action: action)
                .allowsHitTesting(false)
        )
    }
}
#endif
