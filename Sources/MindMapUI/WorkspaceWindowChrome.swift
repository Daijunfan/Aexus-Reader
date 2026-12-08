import SwiftUI
import AppKit

/// The production app and its prohibited-activation snapshot driver share these
/// exact native window semantics. Interactive content never lives underneath
/// AppKit's titlebar container, which owns a higher drawing and hit-test layer.
@MainActor
public enum WorkspaceWindowConfiguration {
    public static let styleMask: NSWindow.StyleMask = [
        .titled, .closable, .miniaturizable, .resizable, .fullSizeContentView
    ]
    public static let documentBarHeight: CGFloat = 38
    public static let titlebarHeight: CGFloat = 38
    public static let documentControlHeight: CGFloat = 30
    public static let defaultTrafficLightLeadingInset: CGFloat = 74
    public static let tabMinWidth: CGFloat = 120
    public static let tabIdealWidth: CGFloat = 200
    public static let tabMaxWidth: CGFloat = 260
    public static let tabTopCornerRadius: CGFloat = 8

    public static func configure(_ window: NSWindow) {
        guard window.styleMask.contains(.titled) else { return }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // The native blank titlebar remains draggable. The content background,
        // document tabs and Home button must always receive their own events.
        window.isMovableByWindowBackground = false
        window.standardWindowButton(.documentIconButton)?.isHidden = true
    }

    /// Native titlebar container bounds in NSWindow base coordinates. This is
    /// deliberately measured from AppKit's real hierarchy, not a synthetic bar.
    public static func nativeTitlebarFrame(in window: NSWindow) -> NSRect? {
        guard window.styleMask.contains(.titled),
              let content = window.contentView,
              let frameView = content.superview else { return nil }
        var result: NSRect?
        func visit(_ view: NSView) {
            guard !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0 else { return }
            if String(describing: type(of: view)).contains("TitlebarContainer") {
                let rect = view.convert(view.bounds, to: nil)
                if !rect.isEmpty, !rect.isInfinite,
                   rect.minY.isFinite, rect.maxY.isFinite {
                    result = result.map { $0.union(rect) } ?? rect
                }
                return
            }
            // The app content cannot contain a native titlebar. Avoid walking
            // thousands of SwiftUI/AppKit canvas descendants on every resize.
            guard view !== content else { return }
            for child in view.subviews { visit(child) }
        }
        visit(frameView)
        return result
    }

    /// Distance from the full content top to the first unobstructed content
    /// pixel. Includes a single backing pixel of clearance from native chrome.
    public static func reservedTopInset(in window: NSWindow) -> CGFloat {
        guard window.styleMask.contains(.titled), let content = window.contentView else { return 0 }
        let contentFrame = content.convert(content.bounds, to: nil)
        guard contentFrame.height.isFinite, contentFrame.height > 0 else { return 0 }
        let layoutInset = max(0, contentFrame.maxY - window.contentLayoutRect.maxY)
        let nativeInset: CGFloat
        if let titlebar = nativeTitlebarFrame(in: window),
           titlebar.maxY > contentFrame.minY, titlebar.minY < contentFrame.maxY {
            nativeInset = max(0, contentFrame.maxY - titlebar.minY)
        } else {
            nativeInset = 0
        }
        let inset = min(contentFrame.height, max(layoutInset, nativeInset))
        guard inset.isFinite, inset > 0 else { return 0 }
        let scale = max(1, window.backingScaleFactor)
        return min(contentFrame.height, ceil(inset * scale) / scale + 1 / scale)
    }

    /// Align document controls after the native traffic-light group while
    /// leaving all three buttons at their original system-managed positions.
    public static func leadingInset(in window: NSWindow) -> CGFloat {
        guard window.styleMask.contains(.titled), let content = window.contentView else { return 0 }
        var trailingEdge: CGFloat?
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type),
                  button.window === window, !button.isHiddenOrHasHiddenAncestor,
                  button.alphaValue > 0 else { continue }
            let rect = content.convert(button.bounds, from: button)
            guard !rect.isEmpty, !rect.isInfinite, rect.maxX.isFinite else { continue }
            trailingEdge = max(trailingEdge ?? rect.maxX, rect.maxX)
        }
        guard let trailingEdge else { return 0 }
        return min(content.bounds.width, max(0, trailingEdge - content.bounds.minX) + 12)
    }

    /// Unified native mind-map titlebar places DocumentTabsBar directly at y = 0
    /// inside the 38pt macOS titlebar row alongside the traffic lights.
    public static func unifiedTopInset(in window: NSWindow) -> CGFloat {
        0
    }

    /// Leading clearance required to clear the traffic-light buttons when
    /// DocumentTabsBar lives inside the native macOS 38pt titlebar row.
    public static func titlebarLeadingInset(in window: NSWindow) -> CGFloat {
        guard window.styleMask.contains(.titled) else { return 0 }
        let measured = leadingInset(in: window)
        return measured > 0 ? measured : defaultTrafficLightLeadingInset
    }
}

/// Draggable empty titlebar region that moves the host window on single-click drag
/// and optionally triggers a double-click action (e.g., creating a new blank map).
@MainActor
public struct TitlebarDragRegion: NSViewRepresentable {
    public var onDoubleClick: (() -> Void)?

    public init(onDoubleClick: (() -> Void)? = nil) {
        self.onDoubleClick = onDoubleClick
    }

    public func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.onDoubleClick = onDoubleClick
        view.setAccessibilityElement(false)
        return view
    }

    public func updateNSView(_ nsView: NativeView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    @MainActor
    public final class NativeView: NSView {
        var onDoubleClick: (() -> Void)?

        public override var mouseDownCanMoveWindow: Bool { true }
        public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        public override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2, let onDoubleClick {
                onDoubleClick()
                return
            }
            window?.performDrag(with: event)
        }
    }
}

/// Keeps appearance and document metadata on the workspace's actual host window.
@MainActor
struct WorkspaceWindowChrome: NSViewRepresentable {
    let background: Color
    let title: String
    let isDocumentEdited: Bool
    let representedURL: URL?

    init(background: Color, title: String = "Untitled — Aexus Reader",
         isDocumentEdited: Bool = false, representedURL: URL? = nil) {
        self.background = background
        self.title = title
        self.isDocumentEdited = isDocumentEdited
        self.representedURL = representedURL
    }

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.update(background: background, title: title,
                    isDocumentEdited: isDocumentEdited, representedURL: representedURL)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ nsView: NativeView, context: Context) {
        nsView.update(background: background, title: title,
                      isDocumentEdited: isDocumentEdited, representedURL: representedURL)
    }

    @MainActor
    final class NativeView: NSView {
        private struct WindowState {
            let background: NSColor
            let title: String
            let isDocumentEdited: Bool
            let representedURL: URL?
        }
        private var state: WindowState?

        override var acceptsFirstResponder: Bool { false }
        override var intrinsicContentSize: NSSize { .zero }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(background: Color, title: String,
                    isDocumentEdited: Bool, representedURL: URL?) {
            state = WindowState(background: NSColor(background), title: title,
                                isDocumentEdited: isDocumentEdited, representedURL: representedURL)
            applyToHostWindow()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyToHostWindow()
        }

        private func applyToHostWindow() {
            guard let window, let state else { return }
            WorkspaceWindowConfiguration.configure(window)
            if !state.background.isEqual(window.backgroundColor) { window.backgroundColor = state.background }
            if window.representedURL != state.representedURL { window.representedURL = state.representedURL }
            if window.title != state.title { window.title = state.title }
            if window.isDocumentEdited != state.isDocumentEdited { window.isDocumentEdited = state.isDocumentEdited }
        }
    }
}

/// NSObject's selector queries are nonisolated. Only the weak forwarding
/// reference needs synchronization; all delegate work stays on MainActor.
private final class WeakWindowDelegateBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var value: (any NSWindowDelegate)?

    init(_ value: (any NSWindowDelegate)?) { self.value = value }

    func read() -> (any NSWindowDelegate)? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func update(_ value: (any NSWindowDelegate)?) {
        lock.lock()
        defer { lock.unlock() }
        self.value = value
    }
}

/// Scopes close requests and native geometry observation to the document shell
/// while preserving SwiftUI's other NSWindowDelegate behavior.
@MainActor
struct DocumentWindowLifecycle: NSViewRepresentable {
    let documents: WorkspaceDocuments

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.configure(documents: documents)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ nsView: NativeView, context: Context) {
        nsView.configure(documents: documents)
    }

    static func dismantleNSView(_ nsView: NativeView, coordinator: Void) { nsView.invalidate() }

    @MainActor
    final class NativeView: NSView {
        private struct TitlebarState {
            let addedFullSizeContentView: Bool
            let titleVisibility: NSWindow.TitleVisibility
            let titlebarAppearsTransparent: Bool
            let movableByBackground: Bool
            let documentIconHidden: Bool?
        }

        @MainActor
        private final class GeometryObservation {
            weak var view: NSView?
            let postedFrameChanges: Bool
            let postedBoundsChanges: Bool

            init(view: NSView) {
                self.view = view
                postedFrameChanges = view.postsFrameChangedNotifications
                postedBoundsChanges = view.postsBoundsChangedNotifications
            }
        }

        private static let windowNotifications: [Notification.Name] = [
            NSWindow.didResizeNotification,
            NSWindow.didChangeBackingPropertiesNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification
        ]

        private weak var documents: WorkspaceDocuments?
        private weak var attachedWindow: NSWindow?
        private var delegateProxy: DelegateProxy?
        private var titlebarState: TitlebarState?
        private var observations: [GeometryObservation] = []
        private var detaching = false
        private var measurementQueued = false
        private var measurementGeneration: UInt64 = 0

        override var acceptsFirstResponder: Bool { false }
        override var intrinsicContentSize: NSSize { .zero }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(documents: WorkspaceDocuments) {
            if self.documents !== documents {
                detach()
                self.documents = documents
            }
            attach()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if attachedWindow !== newWindow { detach() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        override func layout() {
            super.layout()
            if let attachedWindow { scheduleMeasurement(in: attachedWindow) }
        }

        func invalidate() {
            detach()
            documents = nil
        }

        private func attach() {
            guard !detaching, let window, let documents else { return }
            if attachedWindow === window, let delegateProxy {
                delegateProxy.documents = documents
                documents.hostWindow = window
                if window.delegate !== delegateProxy {
                    delegateProxy.updateOriginalDelegate(window.delegate)
                    window.delegate = delegateProxy
                }
                applyTitlebar(to: window)
                scheduleMeasurement(in: window)
                return
            }

            detach()
            let proxy = DelegateProxy(originalDelegate: window.delegate, documents: documents)
            attachedWindow = window
            delegateProxy = proxy
            documents.hostWindow = window
            window.delegate = proxy
            for name in Self.windowNotifications {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(windowGeometryChanged(_:)), name: name, object: window
                )
            }
            applyTitlebar(to: window)
            scheduleMeasurement(in: window, force: true)
        }

        private func applyTitlebar(to window: NSWindow) {
            guard window.styleMask.contains(.titled) else { return }
            if titlebarState == nil {
                titlebarState = TitlebarState(
                    addedFullSizeContentView: !window.styleMask.contains(.fullSizeContentView),
                    titleVisibility: window.titleVisibility,
                    titlebarAppearsTransparent: window.titlebarAppearsTransparent,
                    movableByBackground: window.isMovableByWindowBackground,
                    documentIconHidden: window.standardWindowButton(.documentIconButton)?.isHidden
                )
            }
            WorkspaceWindowConfiguration.configure(window)
        }

        private func restoreTitlebar(on window: NSWindow) {
            guard let titlebarState else { return }
            if let hidden = titlebarState.documentIconHidden {
                window.standardWindowButton(.documentIconButton)?.isHidden = hidden
            }
            if titlebarState.addedFullSizeContentView { window.styleMask.remove(.fullSizeContentView) }
            window.titleVisibility = titlebarState.titleVisibility
            window.titlebarAppearsTransparent = titlebarState.titlebarAppearsTransparent
            window.isMovableByWindowBackground = titlebarState.movableByBackground
        }

        private func observe(_ view: NSView) {
            guard !observations.contains(where: { $0.view === view }) else { return }
            observations.append(GeometryObservation(view: view))
            for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification] {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(nativeGeometryChanged(_:)), name: name, object: view
                )
            }
            view.postsFrameChangedNotifications = true
            view.postsBoundsChangedNotifications = true
        }

        private func observeNativeHierarchy(in window: NSWindow) {
            if let content = window.contentView { observe(content) }
            // These ancestry chains include the genuine titlebar/container and
            // theme frame. Merely observe them; never reposition native buttons.
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                var ancestor: NSView? = window.standardWindowButton(type)
                while let view = ancestor, view.window === window {
                    observe(view)
                    ancestor = view.superview
                }
            }
        }

        @objc private func nativeGeometryChanged(_ notification: Notification) {
            guard !detaching, let window = attachedWindow,
                  let view = notification.object as? NSView, view.window === window else { return }
            scheduleMeasurement(in: window)
        }

        private func scheduleMeasurement(in window: NSWindow, force: Bool = false) {
            guard !detaching, let documents, attachedWindow === window,
                  documents.hostWindow === window, !measurementQueued else { return }
            observeNativeHierarchy(in: window)
            let leading = WorkspaceWindowConfiguration.titlebarLeadingInset(in: window)
            let top = WorkspaceWindowConfiguration.unifiedTopInset(in: window)
            guard force || abs(leading - documents.titlebarLeadingInset) > 0.25
                    || abs(top - documents.titlebarTopInset) > 0.25 else { return }
            measurementQueued = true
            let generation = measurementGeneration
            // Publish after native layout instead of mutating SwiftUI state
            // during updateNSView or an AppKit frame notification.
            Task { @MainActor [weak self, weak documents, weak window] in
                guard let self, self.measurementGeneration == generation else { return }
                defer { self.measurementQueued = false }
                guard let documents, let window,
                      self.documents === documents, self.attachedWindow === window,
                      documents.hostWindow === window else { return }
                window.contentView?.layoutSubtreeIfNeeded()
                documents.updateTitlebarInsets(
                    leading: WorkspaceWindowConfiguration.titlebarLeadingInset(in: window),
                    top: WorkspaceWindowConfiguration.unifiedTopInset(in: window)
                )
            }
        }

        @objc private func windowGeometryChanged(_ notification: Notification) {
            guard let window = notification.object as? NSWindow, attachedWindow === window else { return }
            applyTitlebar(to: window)
            scheduleMeasurement(in: window, force: true)
        }

        private func detach() {
            guard !detaching else { return }
            detaching = true
            defer { detaching = false }
            measurementGeneration &+= 1
            measurementQueued = false
            for observation in observations {
                guard let view = observation.view else { continue }
                NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: view)
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: view)
                view.postsFrameChangedNotifications = observation.postedFrameChanges
                view.postsBoundsChangedNotifications = observation.postedBoundsChanges
            }
            observations.removeAll()
            if let attachedWindow {
                for name in Self.windowNotifications {
                    NotificationCenter.default.removeObserver(self, name: name, object: attachedWindow)
                }
                restoreTitlebar(on: attachedWindow)
                if let delegateProxy, attachedWindow.delegate === delegateProxy {
                    attachedWindow.delegate = delegateProxy.originalDelegate
                }
            }
            if let attachedWindow, let documents, documents.hostWindow === attachedWindow {
                documents.hostWindow = nil
                Task { @MainActor [weak documents] in
                    guard let documents, documents.hostWindow == nil else { return }
                    documents.updateTitlebarInsets(leading: 0, top: 32)
                }
            }
            delegateProxy?.documents = nil
            delegateProxy = nil
            titlebarState = nil
            attachedWindow = nil
        }
    }

    @MainActor
    private final class DelegateProxy: NSObject, NSWindowDelegate {
        weak var documents: WorkspaceDocuments?
        nonisolated private let forwardingDelegate: WeakWindowDelegateBox
        private var handlingClose = false

        init(originalDelegate: (any NSWindowDelegate)?, documents: WorkspaceDocuments) {
            forwardingDelegate = WeakWindowDelegateBox(originalDelegate)
            self.documents = documents
            super.init()
        }

        var originalDelegate: (any NSWindowDelegate)? { forwardingDelegate.read() }

        func updateOriginalDelegate(_ delegate: (any NSWindowDelegate)?) {
            forwardingDelegate.update(delegate)
        }

        nonisolated override func responds(to aSelector: Selector!) -> Bool {
            if super.responds(to: aSelector) { return true }
            return forwardingDelegate.read()?.responds(to: aSelector) ?? false
        }

        nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
            if let target = forwardingDelegate.read(), target.responds(to: aSelector) { return target }
            return super.forwardingTarget(for: aSelector)
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard !handlingClose else { return false }
            handlingClose = true
            defer { handlingClose = false }
            guard let documents else { return originalDelegate?.windowShouldClose?(sender) ?? true }
            if documents.activeID != nil {
                do { _ = try documents.closeActive() }
                catch { documents.presentError(error) }
                // A close of the last document returns into the retained Home.
                // Never let AppKit close the actual window for that operation.
                return false
            }
            guard originalDelegate?.windowShouldClose?(sender) ?? true else { return false }
            return documents.prepareToCloseWindow()
        }
    }
}
