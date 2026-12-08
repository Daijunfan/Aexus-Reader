import SwiftUI
import AppKit
import MindMapCore
import MindMapCanvas

/// A synchronous acknowledgement belongs to one store in one native host.
@MainActor
final class WorkspaceTransientDismissRequest: NSObject {
    let store: MindStore
    let hostWindow: NSWindow
    var handled = false

    init(store: MindStore, hostWindow: NSWindow) {
        self.store = store
        self.hostWindow = hostWindow
        super.init()
    }
}

/// Gives the workspace's deepest transient the first opportunity to consume Escape.
@MainActor
public enum WorkspaceTransientRouting {
    fileprivate static let dismissalNotification = Notification.Name("AexusMindWorkspaceDismissTransient")

    @discardableResult
    public static func dismiss(in window: NSWindow? = nil, store: MindStore) -> Bool {
        guard let host = WorkspaceInputCommit.hostWindow(in: window, store: store),
              host.attachedSheet == nil, host.sheetParent == nil,
              NSApp?.modalWindow == nil,
              WorkspaceInputCommit.activeTextEditor(in: host, store: store) == nil else { return false }
        let request = WorkspaceTransientDismissRequest(store: store, hostWindow: host)
        NotificationCenter.default.post(name: dismissalNotification, object: request)
        if request.handled { return true }
        // Closing a native field can leave the window as first responder. Keep
        // Escape on the actual canvas gesture/focus route without taking focus.
        guard store.workspaceMode == "map", let content = host.contentView else { return false }
        return cancelCanvasTransient(in: content, store: store)
    }

    private static func cancelCanvasTransient(in view: NSView, store: MindStore) -> Bool {
        guard !view.isHiddenOrHasHiddenAncestor else { return false }
        if let canvas = view as? MapCanvas {
            guard canvas.store === store, canvas.workspaceRole == .map else { return false }
            return canvas.cancelTransientInteraction()
        }
        return view.subviews.contains { cancelCanvasTransient(in: $0, store: store) }
    }

    /// Explicitly restores native `MapCanvas` firstResponder when returning to
    /// Map/Zen from Outliner, Tasks, Pitch, Find, Quick Popovers, or tab switches.
    public static func restoreCanvasFocus(in window: NSWindow? = nil, store: MindStore, force: Bool = false) {
        let targetRole = store.workspaceMode
        guard targetRole == "map" || targetRole == "zen" else { return }
        let apply: @MainActor (Bool) -> Void = { allowResignNonCanvasEditor in
            guard store.workspaceMode == targetRole,
                  store.editingID == nil,
                  let host = WorkspaceInputCommit.hostWindow(in: window, store: store),
                  host.attachedSheet == nil, host.sheetParent == nil,
                  NSApp?.modalWindow == nil,
                  let content = host.contentView else { return }
            if let editor = WorkspaceInputCommit.activeTextEditor(in: host, store: store) {
                guard allowResignNonCanvasEditor, !editor.hasMarkedText() else { return }
            }
            guard let canvas = findCanvas(in: content, store: store, role: targetRole) else { return }
            if host.firstResponder !== canvas {
                _ = host.makeFirstResponder(canvas)
            }
        }
        apply(force)
        DispatchQueue.main.async {
            apply(force)
        }
    }

    private static func findCanvas(in view: NSView, store: MindStore, role: String) -> MapCanvas? {
        guard !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0.01 else { return nil }
        if let canvas = view as? MapCanvas, canvas.store === store,
           canvas.workspaceRole.rawValue == role { return canvas }
        for child in view.subviews {
            if let canvas = findCanvas(in: child, store: store, role: role) { return canvas }
        }
        return nil
    }
}

/// Its native attachment scopes commands and dismissal to the actual workspace host.
/// Retained document hosts unregister while detached, including on the Home screen.
@MainActor
struct WorkspaceTransientObserver: NSViewRepresentable {
    let store: MindStore
    let onDismiss: @MainActor () -> Bool
    let onAction: @MainActor (String) -> Void
    let onOpenURL: (@MainActor (URL) -> Void)?
    let onCommitInput: (@MainActor () -> Void)?

    init(store: MindStore, onDismiss: @escaping @MainActor () -> Bool,
         onAction: @escaping @MainActor (String) -> Void,
         onOpenURL: (@MainActor (URL) -> Void)? = nil,
         onCommitInput: (@MainActor () -> Void)? = nil) {
        self.store = store
        self.onDismiss = onDismiss
        self.onAction = onAction
        self.onOpenURL = onOpenURL
        self.onCommitInput = onCommitInput
    }

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.configure(store: store, onDismiss: onDismiss, onAction: onAction,
                       onOpenURL: onOpenURL, onCommitInput: onCommitInput)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ nsView: NativeView, context: Context) {
        nsView.configure(store: store, onDismiss: onDismiss, onAction: onAction,
                         onOpenURL: onOpenURL, onCommitInput: onCommitInput)
    }

    static func dismantleNSView(_ nsView: NativeView, coordinator: Void) {
        nsView.invalidate()
    }

    @MainActor
    final class NativeView: NSView {
        private final class WeakView {
            weak var value: NativeView?
            init(_ value: NativeView) { self.value = value }
        }
        private static var attachedViews: [WeakView] = []

        private weak var store: MindStore?
        private var onDismiss: (@MainActor () -> Bool)?
        private var onAction: (@MainActor (String) -> Void)?
        private var onOpenURL: (@MainActor (URL) -> Void)?
        private var onCommitInput: (@MainActor () -> Void)?
        private var observing = false
        private var isDismissing = false

        override var acceptsFirstResponder: Bool { false }
        override var intrinsicContentSize: NSSize { .zero }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(store: MindStore, onDismiss: @escaping @MainActor () -> Bool,
                       onAction: @escaping @MainActor (String) -> Void,
                       onOpenURL: (@MainActor (URL) -> Void)?,
                       onCommitInput: (@MainActor () -> Void)?) {
            self.store = store
            self.onDismiss = onDismiss
            self.onAction = onAction
            self.onOpenURL = onOpenURL
            self.onCommitInput = onCommitInput
            updateObservation()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow { stopObserving() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateObservation()
        }

        func invalidate() {
            stopObserving()
            onDismiss = nil
            onAction = nil
            onOpenURL = nil
            onCommitInput = nil
            store = nil
        }

        private func updateObservation() {
            guard window != nil, store != nil, onDismiss != nil, onAction != nil else {
                stopObserving()
                return
            }
            guard !observing else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(receiveDismiss(_:)),
                name: WorkspaceTransientRouting.dismissalNotification, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(receiveAction(_:)), name: .mindMapAction, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(receiveOpenURL(_:)), name: .xmindOpenURL, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(receiveCommitInput(_:)), name: .xmindCommitInput, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(receiveTopicDetails(_:)),
                name: CanvasTopicDetailsRequest.notificationName, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(receiveOpenTopicPopover(_:)),
                name: Notification.Name("AexusOpenTopicPopover"), object: nil
            )
            observing = true
            Self.attachedViews.removeAll { $0.value == nil || $0.value === self }
            Self.attachedViews.append(WeakView(self))
        }

        private func stopObserving() {
            Self.attachedViews.removeAll { $0.value == nil || $0.value === self }
            guard observing else { return }
            observing = false
            NotificationCenter.default.removeObserver(
                self, name: WorkspaceTransientRouting.dismissalNotification, object: nil
            )
            NotificationCenter.default.removeObserver(self, name: .mindMapAction, object: nil)
            NotificationCenter.default.removeObserver(self, name: .xmindOpenURL, object: nil)
            NotificationCenter.default.removeObserver(self, name: .xmindCommitInput, object: nil)
            NotificationCenter.default.removeObserver(self, name: CanvasTopicDetailsRequest.notificationName, object: nil)
            NotificationCenter.default.removeObserver(self, name: Notification.Name("AexusOpenTopicPopover"), object: nil)
        }

        private static func uniqueActionReceiver(_ candidates: [NativeView]) -> NativeView? {
            guard let first = candidates.first, let host = first.window, let store = first.store,
                  candidates.allSatisfy({ $0.window === host && $0.store === store }) else { return nil }
            return first
        }

        /// Deferred commands may resume only while their original document is
        /// still mounted in the same native window.
        static func isAttached(in window: NSWindow, store: MindStore) -> Bool {
            attachedViews.contains { entry in
                guard let view = entry.value else { return false }
                return view.observing && view.window === window && view.store === store
            }
        }

        /// Distinguish a standalone/headless fallback from a window that already
        /// belongs to another document. Hidden offscreen windows remain valid hosts.
        static func hasAttachedWorkspace(in window: NSWindow? = nil, for store: MindStore? = nil) -> Bool {
            attachedViews.contains { entry in
                guard let view = entry.value, view.observing,
                      let host = view.window, let owner = view.store else { return false }
                return (window == nil || host === window) && (store == nil || owner === store)
            }
        }

        /// Popovers and sheets can own keyWindow without owning this store.
        /// Resolve its actual mount; an explicit mismatched target never falls back.
        static func hostWindow(for store: MindStore) -> NSWindow? {
            if let context = WorkspaceInputCommit.explicitWindowContext {
                guard context.store === store,
                      isAttached(in: context.window, store: store) else { return nil }
                return context.window
            }
            let attached = attachedViews.compactMap(\.value).filter {
                $0.observing && $0.store === store && $0.window != nil
            }
            return uniqueActionReceiver(attached)?.window
        }

        private static func actionReceiver() -> NativeView? {
            let attached = attachedViews.compactMap(\.value).filter {
                $0.observing && $0.window != nil && $0.store != nil && $0.onAction != nil
            }
            // An explicit target wins globally, including when another workspace
            // is key. A hidden native host remains a valid command destination.
            if let target = WorkspaceInputCommit.explicitWindowContext {
                return attached.first { $0.window === target.window && $0.store === target.store }
            }
            if let host = WorkspaceInputCommit.hostWindow() {
                return uniqueActionReceiver(attached.filter { $0.window === host })
            }
            return uniqueActionReceiver(attached)
        }

        @objc private func receiveAction(_ notification: Notification) {
            guard let action = notification.object as? String,
                  Self.actionReceiver() === self,
                  let host = window, let store, let onAction else { return }
            WorkspaceInputCommit.withWindowContext(in: host, store: store) {
                onAction(action)
            }
        }

        @objc private func receiveTopicDetails(_ notification: Notification) {
            guard let request = notification.object as? CanvasTopicDetailsRequest,
                  !request.handled, observing,
                  let host = window, let store, onAction != nil,
                  request.window === host, request.store === store,
                  ["map", "zen"].contains(store.workspaceMode),
                  host.attachedSheet == nil, host.sheetParent == nil,
                  NSApp?.modalWindow == nil,
                  store.sheet.find(request.topicID) != nil else { return }
            request.handled = true
            let sheetID = store.sheet.id
            let mode = store.workspaceMode
            WorkspaceInputCommit.withWindowContext(in: host, store: store) {
                do { try WorkspaceInputCommit.commit(in: host, store: store) }
                catch { return }
                guard self.observing, self.window === host, self.store === store,
                      store.sheet.id == sheetID, store.workspaceMode == mode,
                      host.attachedSheet == nil, host.sheetParent == nil,
                      NSApp?.modalWindow == nil,
                      store.sheet.find(request.topicID) != nil,
                      let onAction = self.onAction else { return }
                store.select(request.topicID)
                onAction(request.action.rawValue)
            }
        }

        @objc private func receiveOpenTopicPopover(_ notification: Notification) {
            guard observing, let host = window, let store, let onAction,
                  Self.actionReceiver() === self else { return }
            let info = notification.userInfo
            let kind = (info?["kind"] as? String ?? notification.object as? String ?? "notes").lowercased()
            let mappedAction: String
            switch kind {
            case "label", "labels": mappedAction = "badge-popover-labels"
            case "link", "hyperlink", "links": mappedAction = "badge-popover-hyperlink"
            case "equation", "math": mappedAction = "badge-popover-equation"
            case "task", "tasks": mappedAction = "task"
            case "attachment", "attachments", "media": mappedAction = "media"
            default: mappedAction = "badge-popover-notes"
            }
            WorkspaceInputCommit.withWindowContext(in: host, store: store) {
                do { try WorkspaceInputCommit.commit(in: host, store: store) }
                catch { return }
                if let topicID = info?["topicID"] as? UUID, store.sheet.find(topicID) != nil {
                    store.select(topicID)
                } else if let rawID = info?["topicID"] as? String, let topicID = UUID(uuidString: rawID),
                          store.sheet.find(topicID) != nil {
                    store.select(topicID)
                }
                onAction(mappedAction)
            }
        }

        @objc private func receiveOpenURL(_ notification: Notification) {
            guard let url = notification.object as? URL,
                  Self.actionReceiver() === self,
                  let host = window, let store, let onOpenURL else { return }
            WorkspaceInputCommit.withWindowContext(in: host, store: store) {
                onOpenURL(url)
            }
        }

        @objc private func receiveCommitInput(_ notification: Notification) {
            guard observing, let source = notification.object as? MindStore,
                  let host = window, let store, source === store,
                  let onCommitInput else { return }
            if let target = WorkspaceInputCommit.explicitWindowContext {
                guard target.store === store, target.window === host else { return }
            }
            WorkspaceInputCommit.withWindowContext(in: host, store: store) {
                onCommitInput()
            }
        }

        @objc private func receiveDismiss(_ notification: Notification) {
            guard !isDismissing,
                  let request = notification.object as? WorkspaceTransientDismissRequest,
                  !request.handled, let host = window, let store, let onDismiss,
                  request.store === store, request.hostWindow === host else { return }
            isDismissing = true
            defer { isDismissing = false }
            request.handled = WorkspaceInputCommit.withWindowContext(in: host, store: store) {
                onDismiss()
            }
        }
    }
}
