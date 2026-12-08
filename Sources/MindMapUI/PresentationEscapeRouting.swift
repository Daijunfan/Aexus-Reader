import AppKit
import SwiftUI
import MindMapCore
import MindMapCanvas

/// One synchronous Escape path for native events and hidden production replay.
/// A native editor or dialog keeps cancellation before presentation controls.
@MainActor
public enum PresentationEscapeRouting {
    private final class WeakObserver {
        weak var value: PresentationEscapeObserver.NativeView?
        init(_ value: PresentationEscapeObserver.NativeView) { self.value = value }
    }

    private static var observers: [WeakObserver] = []

    fileprivate static func register(_ view: PresentationEscapeObserver.NativeView) {
        observers.removeAll { $0.value == nil }
        if !observers.contains(where: { $0.value === view }) {
            observers.append(WeakObserver(view))
        }
    }

    fileprivate static func unregister(_ view: PresentationEscapeObserver.NativeView) {
        observers.removeAll { $0.value == nil || $0.value === view }
    }

    /// Returns true only when this presentation (or its deeper canvas state)
    /// consumed Escape. The caller must not send a handled event again.
    @discardableResult
    public static func dismiss(in window: NSWindow, store: MindStore) -> Bool {
        guard ["pitch", "zen"].contains(store.workspaceMode),
              window.attachedSheet == nil, window.sheetParent == nil,
              NSApp?.modalWindow == nil,
              WorkspaceInputCommit.activeTextEditor(in: window, store: store) == nil else {
            return false
        }
        observers.removeAll { $0.value == nil }
        // Select exactly one attached recipient. During a native replacement the
        // newest attachment wins; a detached retained tab can never participate.
        guard let recipient = observers.reversed().compactMap(\.value).first(where: {
            $0.matches(window: window, store: store)
        }) else { return false }
        return recipient.dismiss(in: window, store: store)
    }

    fileprivate static func activeZenCanvas(in view: NSView, window: NSWindow,
                                            store: MindStore) -> MapCanvas? {
        guard !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0 else { return nil }
        if let canvas = view as? MapCanvas,
           canvas.window === window, canvas.store === store,
           canvas.workspaceRole == .zen, canvas.bounds.width > 0, canvas.bounds.height > 0 {
            return canvas
        }
        for child in view.subviews {
            if let canvas = activeZenCanvas(in: child, window: window, store: store) {
                return canvas
            }
        }
        return nil
    }
}

/// Registration follows the actual native attachment, including retained tabs.
/// No global notification or event synthesis is involved in delivery.
@MainActor
struct PresentationEscapeObserver: NSViewRepresentable {
    let store: MindStore
    let onDismiss: @MainActor () -> Bool

    init(store: MindStore, onDismiss: @escaping @MainActor () -> Bool) {
        self.store = store
        self.onDismiss = onDismiss
    }

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.configure(store: store, onDismiss: onDismiss)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ nsView: NativeView, context: Context) {
        nsView.configure(store: store, onDismiss: onDismiss)
    }

    static func dismantleNSView(_ nsView: NativeView, coordinator: Void) {
        nsView.invalidate()
    }

    @MainActor
    final class NativeView: NSView {
        private weak var store: MindStore?
        private var onDismiss: (@MainActor () -> Bool)?
        private var isDismissing = false

        override var acceptsFirstResponder: Bool { false }
        override var intrinsicContentSize: NSSize { .zero }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(store: MindStore, onDismiss: @escaping @MainActor () -> Bool) {
            self.store = store
            self.onDismiss = onDismiss
            updateRegistration()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow { PresentationEscapeRouting.unregister(self) }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateRegistration()
        }

        private func updateRegistration() {
            if window != nil, store != nil, onDismiss != nil {
                PresentationEscapeRouting.register(self)
            } else {
                PresentationEscapeRouting.unregister(self)
            }
        }

        func invalidate() {
            PresentationEscapeRouting.unregister(self)
            onDismiss = nil
            store = nil
        }

        fileprivate func matches(window: NSWindow, store: MindStore) -> Bool {
            self.window === window && self.store === store && onDismiss != nil &&
                !isHiddenOrHasHiddenAncestor && alphaValue > 0
        }

        fileprivate func dismiss(in window: NSWindow, store: MindStore) -> Bool {
            guard matches(window: window, store: store), let onDismiss else { return false }
            // A close handler may briefly pump the run loop while committing a
            // field. Consume re-entry instead of running a second close action.
            guard !isDismissing else { return true }
            isDismissing = true
            defer { isDismissing = false }
            return WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                if store.workspaceMode == "zen", let content = window.contentView,
                   let canvas = PresentationEscapeRouting.activeZenCanvas(
                    in: content, window: window, store: store
                   ), canvas.cancelTransientInteraction() {
                    return true
                }
                return onDismiss()
            }
        }
    }
}
