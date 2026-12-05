import SwiftUI
import AppKit
import XmindCore

/// Inspector feedback follows the shared timing tokens and settles immediately
/// in the Manager's hidden snapshot host.
@MainActor
private enum InspectorControlMotion {
    static func isSuppressed(_ reduceMotion: Bool) -> Bool {
        reduceMotion || NSApp?.activationPolicy() == .prohibited
    }
}

@MainActor
struct InspectorMenuLabel: View {
    let title: String
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.xmindSurfacePalette) private var surface

    init(title: String) {
        self.title = title
    }

    var body: some View {
        let suppressMotion = InspectorControlMotion.isSuppressed(reduceMotion || snapshotRecorder != nil)
        HStack(spacing: XmindTheme.Spacing.sm) {
            Text(title)
                .font(.system(size: 12))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            XmindIcon(.chevronDown, size: 12)
                .foregroundStyle(surface.secondaryText)
        }
        .padding(.horizontal, XmindTheme.Spacing.sm)
        .frame(minHeight: 26)
        .foregroundStyle(surface.primaryText)
        .background(hovered && enabled ? surface.hoverFill : surface.controlFill,
                    in: RoundedRectangle(cornerRadius: XmindTheme.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: XmindTheme.Radius.control, style: .continuous)
                .strokeBorder(surface.border, lineWidth: XmindTheme.hairline(for: displayScale))
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: XmindTheme.Radius.control, style: .continuous))
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovered = $0 && enabled }
        .xmindPointingHand(enabled)
        .onChange(of: enabled) { _, value in
            if !value { hovered = false }
        }
        .onDisappear { hovered = false }
        .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: suppressMotion), value: hovered)
        .transaction { transaction in
            if suppressMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }
}

@MainActor
struct InspectorTileStyle: ButtonStyle {
    let selected: Bool
    let cornerRadius: CGFloat
    let segmented: Bool

    init(selected: Bool, cornerRadius: CGFloat = XmindTheme.Radius.control, segmented: Bool = false) {
        self.selected = selected
        self.cornerRadius = cornerRadius
        self.segmented = segmented
    }

    func makeBody(configuration: Configuration) -> some View {
        InspectorControlTileBody(label: configuration.label, selected: selected,
                                 pressed: configuration.isPressed,
                                 cornerRadius: cornerRadius, segmented: segmented)
    }
}

@MainActor
private struct InspectorControlTileBody<Label: View>: View {
    let label: Label
    let selected: Bool
    let pressed: Bool
    let cornerRadius: CGFloat
    let segmented: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.xmindSurfacePalette) private var hostSurface

    private var tileSurface: Color {
        let baseControlFill = hostSurface != nil ? hostSurface.activeTab : Color(nsColor: .controlBackgroundColor)
        if selected {
            return segmented ? baseControlFill
                : hostSurface.selectionSurface
        }
        return segmented ? .clear : baseControlFill
    }

    private var outline: Color {
        if segmented { return selected ? hostSurface.separator : .clear }
        return selected ? hostSurface.selection : hostSurface.border
    }

    var body: some View {
        let suppressMotion = InspectorControlMotion.isSuppressed(reduceMotion || snapshotRecorder != nil)
        let isPressed = pressed && enabled
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        label
            .font(.system(size: 12))
            .frame(minHeight: 26)
            .foregroundStyle(hostSurface.primaryText)
            .background {
                shape.fill(tileSurface)
                    .overlay {
                        shape.fill(isPressed ? hostSurface.pressedFill
                                   : hovered && enabled ? hostSurface.hoverFill : .clear)
                    }
                    .shadow(color: selected && segmented ? XmindTheme.shadow : .clear,
                            radius: XmindTheme.Shadow.radius, y: XmindTheme.Shadow.y)
            }
            .overlay {
                shape.strokeBorder(outline, lineWidth: selected && !segmented
                                   ? XmindTheme.Stroke.border : XmindTheme.hairline(for: displayScale))
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .scaleEffect(isPressed && !suppressMotion ? 0.985 : 1)
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 && enabled }
            .xmindPointingHand(enabled)
            .onChange(of: enabled) { _, value in
                if !value { hovered = false }
            }
            .onDisappear { hovered = false }
            .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: suppressMotion), value: hovered)
            .animation(XmindMotion.animation(XmindMotion.press, reduceMotion: suppressMotion), value: pressed)
            .animation(XmindMotion.animation(XmindMotion.panel, reduceMotion: suppressMotion), value: selected)
            .transaction { transaction in
                if suppressMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }
}

/// Explicit semantic tint keeps mixed/on/off states legible in inactive windows.
@MainActor
struct InspectorSwitchStyle: ToggleStyle {
    let mixed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.xmindSurfacePalette) private var surface

    init(mixed: Bool) {
        self.mixed = mixed
    }

    func makeBody(configuration: Configuration) -> some View {
        let suppressMotion = InspectorControlMotion.isSuppressed(reduceMotion || snapshotRecorder != nil)
        return Button {
            configuration.isOn = mixed || !configuration.isOn
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(configuration.isOn || mixed
                              ? surface.selection
                              : XmindTheme.checkboxUncheckedFill)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(configuration.isOn || mixed
                                      ? surface.selection
                                      : XmindTheme.checkboxUncheckedBorder, lineWidth: 1.5)
                    if mixed || configuration.isOn {
                        XmindIcon(mixed ? .minus : .check, size: 10)
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 15, height: 15)
                .accessibilityHidden(true)
                configuration.label
                    .font(.system(size: 12))
                    .foregroundStyle(surface.primaryText)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(InspectorSwitchPressStyle())
        .accessibilityValue(mixed ? "Mixed" : configuration.isOn ? "On" : "Off")
        .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: suppressMotion), value: configuration.isOn)
        .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: suppressMotion), value: mixed)
        .transaction { transaction in
            if suppressMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }
}

@MainActor
private struct InspectorSwitchPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        InspectorSwitchPressBody(label: configuration.label, pressed: configuration.isPressed)
    }
}

@MainActor
private struct InspectorSwitchPressBody<Label: View>: View {
    let label: Label
    let pressed: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.xmindSurfacePalette) private var surface

    var body: some View {
        let suppressMotion = InspectorControlMotion.isSuppressed(reduceMotion || snapshotRecorder != nil)
        let isPressed = pressed && enabled
        label
            .background(isPressed ? surface.pressedFill
                        : hovered && enabled ? surface.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: XmindTheme.Radius.control, style: .continuous))
            .scaleEffect(isPressed && !suppressMotion ? 0.985 : 1)
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 && enabled }
            .xmindPointingHand(enabled)
            .onChange(of: enabled) { _, value in
                if !value { hovered = false }
            }
            .onDisappear { hovered = false }
            .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: suppressMotion), value: hovered)
            .animation(XmindMotion.animation(XmindMotion.press, reduceMotion: suppressMotion), value: pressed)
            .transaction { transaction in
                if suppressMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }
}

@MainActor
struct InspectorCommitField: View {
    let store: MindStore
    let label: String
    @Binding var value: String
    let prompt: String
    let multiline: Bool
    let validation: ((String) -> String?)?
    @State private var draft = ""
    @State private var baseline = ""
    @State private var validationMessage: String?
    @State private var hovered = false
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder

    init(store: MindStore, label: String, value: Binding<String>, prompt: String, multiline: Bool,
         validation: ((String) -> String?)? = nil) {
        self.store = store
        self.label = label
        self._value = value
        self.prompt = prompt
        self.multiline = multiline
        self.validation = validation
    }

    var body: some View {
        let suppressMotion = InspectorControlMotion.isSuppressed(reduceMotion || snapshotRecorder != nil)
        VStack(alignment: .leading, spacing: XmindTheme.Spacing.xxs) {
            Text(label)
                .foregroundStyle(XmindTheme.secondaryText)
                .font(XmindTheme.Typography.caption)
            TextField(prompt, text: $draft, axis: multiline ? .vertical : .horizontal)
                .font(.system(size: 12))
                .foregroundStyle(XmindTheme.primaryText)
                .textFieldStyle(.plain)
                .lineLimit(multiline ? 3...7 : 1...1)
                .padding(.horizontal, XmindTheme.Spacing.sm)
                .padding(.vertical, multiline ? XmindTheme.Spacing.sm : XmindTheme.Spacing.xs)
                .frame(minHeight: XmindTheme.Metrics.minimumHitTarget,
                       alignment: multiline ? .topLeading : .leading)
                .background(hovered && enabled ? XmindTheme.hoverFill : XmindTheme.controlFill,
                            in: RoundedRectangle(cornerRadius: XmindTheme.Radius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: XmindTheme.Radius.control, style: .continuous)
                        .strokeBorder(focused || validationMessage != nil ? XmindTheme.selection : XmindTheme.border,
                                      lineWidth: focused || validationMessage != nil
                                      ? XmindTheme.Stroke.border : XmindTheme.hairline(for: displayScale))
                        .allowsHitTesting(false)
                }
                .focused($focused)
                .onSubmit { if !multiline { commit() } }
                .onChange(of: focused) { _, active in
                    if active {
                        // Keep a rejected draft available for correction after blur.
                        if validationMessage == nil { synchronize(value) }
                        else { validationMessage = validation?(draft) }
                    } else { commit() }
                }
                // Undo, live edits and load are authoritative model changes.
                // A stale focused field must not restore its old value on blur.
                .onChange(of: value) { _, next in
                    // Leave the native candidate session untouched. The baseline
                    // check adopts an external edit when composition finishes.
                    guard !focused || WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else {
                        return
                    }
                    synchronize(next)
                }
                .onChange(of: draft) { _, next in
                    if validationMessage != nil { validationMessage = validation?(next) }
                }
                .onAppear { synchronize(value) }
                .onDisappear { if focused { commit() } }
                .onExitCommand {
                    // Escape first belongs to the input method's candidate session.
                    guard WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else {
                        return
                    }
                    synchronize(value)
                    focused = false
                }
                .accessibilityLabel(label)
                .onHover { hovered = $0 && enabled }
                .onChange(of: enabled) { _, value in
                    if !value { hovered = false }
                }
                .onDisappear { hovered = false }
                .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: suppressMotion), value: hovered)
                .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: suppressMotion), value: focused)
            if let validationMessage {
                HStack(alignment: .top, spacing: XmindTheme.Spacing.xxs) {
                    XmindIcon(.warning, size: 12)
                    Text(validationMessage)
                        .font(XmindTheme.Typography.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Color(nsColor: .controlAccentColor))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label + ": " + validationMessage)
            }
        }
        .opacity(enabled ? 1 : 0.45)
        .background {
            InspectorInputCommitRelay(store: store, commit: commit)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .transaction { transaction in
            if suppressMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private func synchronize(_ current: String) {
        baseline = current
        draft = current
        validationMessage = nil
    }

    private func commit() {
        guard enabled,
              WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else { return }
        guard draft != baseline else {
            validationMessage = nil
            return
        }
        guard value == baseline else {
            synchronize(value)
            return
        }
        if let message = validation?(draft) {
            validationMessage = message
            return
        }
        value = draft
        // Normalize comma-separated lists and optional empty strings immediately.
        synchronize(value)
    }
}

/// A native observer delivers the commit before Save or document navigation
/// continues. SwiftUI focus callbacks may still be pending after native blur.
@MainActor
private struct InspectorInputCommitRelay: NSViewRepresentable {
    let store: MindStore
    let commit: @MainActor () -> Void

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.configure(store: store, commit: commit)
        return view
    }

    func updateNSView(_ nsView: NativeView, context: Context) {
        nsView.configure(store: store, commit: commit)
    }

    static func dismantleNSView(_ nsView: NativeView, coordinator: Void) {
        nsView.invalidate()
    }

    @MainActor
    final class NativeView: NSView {
        private weak var store: MindStore?
        private var commit: (@MainActor () -> Void)?
        private var observing = false

        override var acceptsFirstResponder: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(store: MindStore, commit: @escaping @MainActor () -> Void) {
            self.store = store
            self.commit = commit
            updateObservation()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateObservation()
        }

        func invalidate() {
            stopObserving()
            commit = nil
            store = nil
        }

        private func updateObservation() {
            guard window != nil, store != nil, commit != nil else {
                stopObserving()
                return
            }
            guard !observing else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(receiveCommit(_:)),
                name: .xmindCommitInput, object: nil
            )
            observing = true
        }

        private func stopObserving() {
            guard observing else { return }
            observing = false
            NotificationCenter.default.removeObserver(self, name: .xmindCommitInput, object: nil)
        }

        @objc private func receiveCommit(_ notification: Notification) {
            guard let host = window, let store,
                  let source = notification.object as? MindStore,
                  source === store else { return }
            if let target = WorkspaceInputCommit.explicitWindowContext {
                guard target.store === store, target.window === host else { return }
            }
            // Do not gate on focus: the normal commit path has already resigned
            // the editor. The draft's baseline check makes repeated delivery safe.
            commit?()
        }
    }
}

/// Routes inline Inspector pages through the existing workspace Escape order.
/// Only the currently mounted native tree is searched; retained document hosts
/// and hidden inspector pages cannot receive another document's dismissal.
@MainActor
enum InspectorTransientRouting {
    @discardableResult
    static func dismiss(in window: NSWindow? = nil, store: MindStore) -> Bool {
        guard ["map", "outline"].contains(store.workspaceMode),
              let host = WorkspaceInputCommit.hostWindow(in: window, store: store),
              host.attachedSheet == nil, host.sheetParent == nil,
              NSApp?.modalWindow == nil,
              WorkspaceInputCommit.activeTextEditor(in: host, store: store) == nil,
              let content = host.contentView else { return false }
        return dismiss(in: content, store: store)
    }

    private static func dismiss(in view: NSView, store: MindStore) -> Bool {
        guard !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0.01 else { return false }
        if let observer = view as? InspectorTransientObserver.NativeView,
           observer.dismiss(for: store) {
            return true
        }
        return view.subviews.contains { dismiss(in: $0, store: store) }
    }
}

/// A passive native attachment exposes local SwiftUI navigation state without
/// taking keyboard focus or registering global event monitors.
@MainActor
struct InspectorTransientObserver: NSViewRepresentable {
    let store: MindStore
    let onDismiss: @MainActor () -> Bool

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

        override var acceptsFirstResponder: Bool { false }
        override var intrinsicContentSize: NSSize { .zero }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(store: MindStore, onDismiss: @escaping @MainActor () -> Bool) {
            self.store = store
            self.onDismiss = onDismiss
        }

        func dismiss(for source: MindStore) -> Bool {
            guard store === source, window != nil else { return false }
            return onDismiss?() ?? false
        }

        func invalidate() {
            onDismiss = nil
            store = nil
        }
    }
}
