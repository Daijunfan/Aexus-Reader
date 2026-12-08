import AppKit
import MindMapCore

public extension Notification.Name {
    /// Synchronous, store-scoped commit of a SwiftUI-owned inline draft.
    static let xmindCommitInput = Notification.Name("AexusMindCommitInput")
}

/// A SwiftUI topic field explicitly identifies its live draft without depending
/// on where SwiftUI chooses to expose accessibility metadata.
@MainActor
protocol WorkspaceTopicInputOwner: AnyObject {
    var topicInputStore: MindStore? { get }
    var topicInputView: NSView { get }
    func ownsPristineTopicEditor(_ editor: NSTextView) -> Bool
}

@MainActor
protocol WorkspaceLiveCodeOwner: AnyObject {
    var liveCodeStore: MindStore? { get }
    var hasPendingLiveCodeEdit: Bool { get }
    var hasUncommittedLiveCodeDraft: Bool { get }
    func flushLiveCodeForHistory(store: MindStore)
    @discardableResult
    func undoUncommittedLiveCodeDraftOrFlush(store: MindStore) -> Bool
}

/// Commits the existing native input responder without activating any window.
/// A caller may pass its hidden host explicitly for isolated responder validation.
@MainActor public enum WorkspaceInputCommit {
    private struct WindowContext {
        let store: MindStore
        let window: NSWindow
    }
    private static var windowContexts: [ObjectIdentifier: WindowContext] = [:]
    private static var activeWindowContext: WindowContext?

    private final class WeakTopicInputOwner {
        weak var value: (any WorkspaceTopicInputOwner)?
        init(_ value: any WorkspaceTopicInputOwner) { self.value = value }
    }
    private static var topicInputOwners: [WeakTopicInputOwner] = []

    private final class WeakLiveCodeOwner {
        weak var value: (any WorkspaceLiveCodeOwner)?
        init(_ value: any WorkspaceLiveCodeOwner) { self.value = value }
    }
    private static var liveCodeOwners: [WeakLiveCodeOwner] = []

    static func registerTopicInputOwner(_ owner: any WorkspaceTopicInputOwner) {
        topicInputOwners.removeAll { $0.value == nil || $0.value === owner }
        topicInputOwners.append(WeakTopicInputOwner(owner))
    }

    static func unregisterTopicInputOwner(_ owner: any WorkspaceTopicInputOwner) {
        topicInputOwners.removeAll { $0.value == nil || $0.value === owner }
    }

    static func registerLiveCodeOwner(_ owner: any WorkspaceLiveCodeOwner) {
        liveCodeOwners.removeAll { $0.value == nil || $0.value === owner }
        liveCodeOwners.append(WeakLiveCodeOwner(owner))
    }

    static func unregisterLiveCodeOwner(_ owner: any WorkspaceLiveCodeOwner) {
        liveCodeOwners.removeAll { $0.value == nil || $0.value === owner }
    }

    private static func liveCodeOwner(for store: MindStore) -> (any WorkspaceLiveCodeOwner)? {
        liveCodeOwners.removeAll { $0.value == nil }
        return liveCodeOwners.last(where: { $0.value?.liveCodeStore === store })?.value
    }

    private static func isLiveCodeEditor(_ editor: NSTextView) -> Bool {
        editor.accessibilityIdentifier() == "livecode.editor"
    }

    /// The innermost synchronous command target, without a key-window fallback.
    /// Receivers use this identity before considering an unscoped shared action.
    public static var explicitWindowContext: (window: NSWindow, store: MindStore)? {
        guard let context = activeWindowContext else { return nil }
        return (window: context.window, store: context.store)
    }

    /// Supplies the actual host for a synchronous action whose shared handler
    /// normally resolves the key window. This does not focus or activate it.
    /// Nested calls restore the previous context, including when the action throws.
    public static func withWindowContext<Result>(
        in window: NSWindow, store: MindStore, perform: () throws -> Result
    ) rethrows -> Result {
        let key = ObjectIdentifier(store)
        let context = WindowContext(store: store, window: window)
        let previous = windowContexts.updateValue(context, forKey: key)
        let previousActiveContext = activeWindowContext
        activeWindowContext = context
        defer {
            activeWindowContext = previousActiveContext
            if let previous { windowContexts[key] = previous }
            else { windowContexts.removeValue(forKey: key) }
        }
        return try perform()
    }

    private static func failure(_ message: String, code: Int) -> NSError {
        NSError(domain: "AexusMind.InputCommit", code: code,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// Marked-text refusal must not be followed by a focus-taking error alert.
    public static func isCompositionInProgress(_ error: Error) -> Bool {
        let value = error as NSError
        return value.domain == "AexusMind.InputCommit" && value.code == 1
    }

    /// Resolve the same host for menus, native replay and input commits. A
    /// supplied hidden host always wins without becoming key or taking focus.
    public static func hostWindow(in window: NSWindow? = nil, store: MindStore? = nil) -> NSWindow? {
        if let window { return window }
        if let store {
            if let context = windowContexts[ObjectIdentifier(store)], context.store === store {
                return context.window
            }
            // A different explicitly scoped document must not borrow keyWindow.
            guard activeWindowContext == nil else { return nil }
            if let mounted = WorkspaceTransientObserver.NativeView.hostWindow(for: store) {
                return mounted
            }
        } else if let context = activeWindowContext {
            // A nested responder/menu lookup may not carry a store argument.
            // Keep it on the explicitly scoped host, including hidden replay,
            // instead of redirecting it to an unrelated key document window.
            return context.window
        }
        let fallback = NSApp?.keyWindow ?? NSApp?.mainWindow
        if let store, let fallback,
           WorkspaceTransientObserver.NativeView.hasAttachedWorkspace(in: fallback),
           !WorkspaceTransientObserver.NativeView.isAttached(in: fallback, store: store) {
            return nil
        }
        // Standalone canvases and Home have no workspace observer to resolve.
        return fallback
    }

    public static func activeTextEditor(in window: NSWindow? = nil, store: MindStore? = nil) -> NSTextView? {
        guard var target = hostWindow(in: window, store: store) else { return nil }
        // App menus keep Undo/Redo in an owned sheet or popover's native editor.
        // Explicit window/context queries still address exactly their given host.
        if window == nil, activeWindowContext == nil,
           let key = NSApp?.keyWindow, key !== target,
           key.sheetParent === target || target.childWindows?.contains(where: { $0 === key }) == true {
            target = key
        }
        let editor = (target.firstResponder as? NSTextView) ??
            ((target.firstResponder as? NSControl)?.currentEditor() as? NSTextView)
        guard let editor, editor.isEditable else { return nil }
        return editor
    }

    /// Structural menu accelerators belong to the map, never a field editor.
    /// Check again in the action because focus may change after menu validation.
    public static func allowsStructuralCommands(in window: NSWindow? = nil, store: MindStore) -> Bool {
        guard ["map", "outline", "tasks", "zen"].contains(store.workspaceMode),
              store.editingID == nil,
              let target = hostWindow(in: window, store: store),
              target.attachedSheet == nil, target.sheetParent == nil,
              NSApp?.modalWindow == nil else { return false }
        return activeTextEditor(in: window, store: store) == nil
    }

    /// Native text history stays local. An untouched topic title may finish its
    /// editing session so Undo can reach the document action that opened it.
    /// The Live Code editor shares MindStore's unified Undo/Redo stack.
    public static func canChangeHistory(redo: Bool, in window: NSWindow? = nil, store: MindStore) -> Bool {
        if let editor = activeTextEditor(in: window, store: store) {
            guard !editor.hasMarkedText() else { return false }
            if isLiveCodeEditor(editor) {
                let owner = liveCodeOwner(for: store)
                let hasDraft = owner?.hasPendingLiveCodeEdit == true || owner?.hasUncommittedLiveCodeDraft == true
                if redo {
                    return !hasDraft && store.canRedo
                }
                return store.canUndo || hasDraft
            }
            if let history = editor.undoManager, (redo ? history.canRedo : history.canUndo) {
                return true
            }
            guard isPristineTopicEditor(editor, in: window, store: store) else { return false }
        }
        return redo ? store.canRedo : store.canUndo
    }

    @discardableResult
    public static func changeHistory(redo: Bool, in window: NSWindow? = nil, store: MindStore) -> Bool {
        if let editor = activeTextEditor(in: window, store: store) {
            guard !editor.hasMarkedText() else { return false }
            if isLiveCodeEditor(editor) {
                if !redo, let owner = liveCodeOwner(for: store) {
                    if owner.undoUncommittedLiveCodeDraftOrFlush(store: store) {
                        return true
                    }
                }
                guard redo ? store.canRedo : store.canUndo else { return false }
                if redo { store.redo() } else { store.undo() }
                return true
            }
            if let history = editor.undoManager, (redo ? history.canRedo : history.canUndo) {
                if redo { history.redo() } else { history.undo() }
                return true
            }
            guard isPristineTopicEditor(editor, in: window, store: store),
                  redo ? store.canRedo : store.canUndo,
                  let target = hostWindow(in: window, store: store) else { return false }
            let revision = store.revision
            let wasAttached = WorkspaceTransientObserver.NativeView.isAttached(in: target, store: store)
            do {
                try withWindowContext(in: target, store: store) {
                    try commit(in: target, store: store)
                }
            } catch { return false }
            // Native blur can switch documents without changing this store's
            // revision. A previously mounted workspace must still own its host;
            // standalone canvases without an observer retain their history path.
            guard store.revision == revision,
                  !wasAttached || WorkspaceTransientObserver.NativeView.isAttached(in: target, store: store)
            else { return false }
        }
        guard redo ? store.canRedo : store.canUndo else { return false }
        if redo { store.redo() } else { store.undo() }
        return true
    }

    private static func isPristineTopicEditor(_ editor: NSTextView, in window: NSWindow?, store: MindStore) -> Bool {
        guard ["map", "outline", "zen"].contains(store.workspaceMode),
              let id = store.editingID, let topic = store.sheet.find(id),
              editor.string == topic.title, !editor.hasMarkedText(),
              let target = hostWindow(in: window, store: store),
              editor.window === target, target.attachedSheet == nil,
              target.sheetParent == nil, NSApp?.modalWindow == nil else { return false }

        topicInputOwners.removeAll { $0.value == nil }
        if topicInputOwners.contains(where: { entry in
            guard let owner = entry.value,
                  owner.topicInputStore === store,
                  owner.topicInputView.window === target,
                  !owner.topicInputView.isHiddenOrHasHiddenAncestor else { return false }
            return owner.ownsPristineTopicEditor(editor)
        }) { return true }

        func ownsTopicTitle(_ view: NSView) -> Bool {
            var candidate: NSView? = view
            while let current = candidate {
                if current.identifier?.rawValue == "AexusTopicTitleEditor" ||
                    current.accessibilityIdentifier() == "AexusTopicTitleEditor" ||
                    current.accessibilityLabel() == "Edit topic title" {
                    return true
                }
                candidate = current.superview
            }
            return false
        }

        if ownsTopicTitle(editor) { return true }
        if let control = editor.delegate as? NSControl,
           control.currentEditor() === editor, ownsTopicTitle(control) { return true }
        // AppKit shares a field editor; its owner can carry the SwiftUI
        // accessibility identifier even when the NSTextView itself does not.
        func hasOwningControl(_ view: NSView) -> Bool {
            guard !view.isHiddenOrHasHiddenAncestor else { return false }
            if let control = view as? NSControl,
               control.currentEditor() === editor, ownsTopicTitle(control) { return true }
            return view.subviews.contains { hasOwningControl($0) }
        }
        return target.contentView.map { hasOwningControl($0) } ?? false
    }

    public static func commit(in window: NSWindow? = nil, store: MindStore? = nil) throws {
        let target = hostWindow(in: window, store: store)
        if let store, target == nil,
           activeWindowContext != nil || WorkspaceTransientObserver.NativeView.hasAttachedWorkspace(for: store) {
            throw failure("The input target is not the requested document's host. Retry the command in that workspace.", code: 4)
        }
        let initialSheetID = store?.sheet.id
        let initialMode = store?.workspaceMode
        let initialAttachedSheet = target?.attachedSheet
        let initialSheetParent = target?.sheetParent
        let initialModalWindow = NSApp?.modalWindow
        let initiallyAttached: Bool
        if let target, let store {
            initiallyAttached = WorkspaceTransientObserver.NativeView.isAttached(in: target, store: store)
        } else {
            initiallyAttached = false
        }
        var resignedEditor = false

        @MainActor func validateTarget() throws {
            guard let target else { return }
            let currentEditor = resignedEditor ? activeTextEditor(in: target, store: store) : nil
            // Composition refusal wins even if the workspace changed during blur:
            // a generic context error could present an alert over the new IME draft.
            guard currentEditor?.hasMarkedText() != true else {
                throw failure("Finish the current text composition before saving or replacing the document.", code: 1)
            }
            if let store {
                guard store.sheet.id == initialSheetID, store.workspaceMode == initialMode,
                      !initiallyAttached || WorkspaceTransientObserver.NativeView.isAttached(in: target, store: store)
                else {
                    throw failure("The workspace changed while finishing its input. Retry the command in the current document.", code: 4)
                }
            }
            guard target.attachedSheet === initialAttachedSheet,
                  target.sheetParent === initialSheetParent,
                  NSApp?.modalWindow === initialModalWindow else {
                throw failure("The active dialog changed while finishing input. Complete it and try again.", code: 4)
            }
            if currentEditor != nil {
                throw failure("A text field started editing while the previous input was finishing. Complete the edit and try again.", code: 2)
            }
        }

        if let target, let editor = activeTextEditor(in: target, store: store) {
            // Resigning a marked editor can cancel or accept an unfinished IME
            // composition. Leave both its text and focus untouched instead.
            guard !editor.hasMarkedText() else {
                throw failure("Finish the current text composition before saving or replacing the document.", code: 1)
            }
            // Use the normal NSTextView/control end-editing path exactly once.
            // CanvasTextEditor commits its topic in resignFirstResponder.
            guard target.makeFirstResponder(nil) else {
                throw failure("The active text field could not finish editing. Complete or cancel the edit and try again.", code: 2)
            }
            resignedEditor = true
            try validateTarget()
            // SwiftUI field bindings and FocusState blur observers can finish
            // on the next main-run-loop turn. Revalidate after each turn before
            // notifying drafts; never resign a newly focused editor a second time.
            for _ in 0..<4 {
                target.contentView?.layoutSubtreeIfNeeded()
                _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
                try validateTarget()
            }
            target.contentView?.layoutSubtreeIfNeeded()
        }
        try validateTarget()
        if let store {
            // Scope only synchronous notification delivery, not the run-loop
            // settling above, so unrelated reentrant commands keep their own host.
            if let target {
                withWindowContext(in: target, store: store) {
                    NotificationCenter.default.post(name: .xmindCommitInput, object: store)
                }
            } else {
                NotificationCenter.default.post(name: .xmindCommitInput, object: store)
            }
        }
        // No window is valid for a headless session. A pending canvas draft,
        // however, must never be silently serialized as the previous title.
        guard store?.editingID == nil else {
            throw failure("The topic title is still being edited. Finish the edit before saving or replacing the document.", code: 3)
        }
    }
}

/// One source of truth for the menu-equivalent zoom keys. Native event replay
/// calls this same route; handled events never continue through another menu.
@MainActor public enum WorkspaceKeyboardRouting {
    /// Give overlapping document accelerators to the active native editor
    /// before the application menu can claim them. This also preserves Cmd-B
    /// formatting when SwiftUI menu enablement still reflects the old focus.
    @discardableResult
    public static func performShortcut(_ event: NSEvent, in window: NSWindow, store: MindStore) -> Bool {
        guard event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if event.keyCode == 53, modifiers.isEmpty {
            // Each scoped route preserves native editor/sheet cancellation and
            // resolves its deeper transient states before leaving the mode.
            guard NSApp?.modalWindow == nil else { return false }
            return WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                if ["pitch", "zen"].contains(store.workspaceMode) {
                    return PresentationEscapeRouting.dismiss(in: window, store: store)
                }
                return WorkspaceTransientRouting.dismiss(in: window, store: store)
            }
        }
        if let editor = WorkspaceInputCommit.activeTextEditor(in: window, store: store) {
            if key == "z", modifiers == .command || modifiers == [.command, .shift] {
                if editor.hasMarkedText() {
                    if !editor.performKeyEquivalent(with: event) { editor.keyDown(with: event) }
                } else {
                    WorkspaceInputCommit.changeHistory(redo: modifiers.contains(.shift), in: window, store: store)
                }
                return true
            }
            if key == "g", modifiers == .command || modifiers == [.command, .shift] {
                guard !editor.hasMarkedText() else { return false }
                let action = modifiers.contains(.shift) ? "find-previous" : "find-next"
                WorkspaceInputCommit.withWindowContext(in: window, store: store) {
                    NotificationCenter.default.post(name: .mindMapAction, object: action)
                }
                return true
            }
            if modifiers == .command, ["b", "l", "]"].contains(key) {
                if !editor.performKeyEquivalent(with: event) { editor.keyDown(with: event) }
                return true
            }
        }
        return performZoomShortcut(event, in: window, store: store)
    }

    public static func zoomAction(for event: NSEvent) -> String? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard modifiers.contains(.command) else { return nil }
        let key = event.charactersIgnoringModifiers ?? ""
        // Shift remains meaningful in charactersIgnoringModifiers: Shift-0 is
        // normally ")". Match the native number-row/keypad codes as well.
        if key == "0" || event.keyCode == 29 || event.keyCode == 82 {
            if modifiers == [.command, .shift] { return "zoom-reset" }
            if modifiers == .command || modifiers == [.command, .option] { return "fit" }
            return nil
        }
        if modifiers == .command || modifiers == [.command, .shift] {
            if key == "=" || key == "+" || event.keyCode == 69 || event.keyCode == 81 {
                return "zoom-in"
            }
        }
        if modifiers == .command, key == "-" || event.keyCode == 78 {
            return "zoom-out"
        }
        return nil
    }

    public static func canZoom(in window: NSWindow? = nil, store: MindStore) -> Bool {
        guard ["map", "zen"].contains(store.workspaceMode),
              let target = WorkspaceInputCommit.hostWindow(in: window, store: store),
              target.attachedSheet == nil, target.sheetParent == nil,
              NSApp?.modalWindow == nil else { return false }
        return true
    }

    /// Zoom changes only the camera. Keep native text selection, composition,
    /// undo state and the existing first responder intact.
    @discardableResult
    public static func performZoomShortcut(_ event: NSEvent, in window: NSWindow, store: MindStore) -> Bool {
        guard let action = zoomAction(for: event), canZoom(in: window, store: store) else { return false }
        WorkspaceInputCommit.withWindowContext(in: window, store: store) {
            NotificationCenter.default.post(name: .mindMapAction, object: action)
        }
        return true
    }
}
