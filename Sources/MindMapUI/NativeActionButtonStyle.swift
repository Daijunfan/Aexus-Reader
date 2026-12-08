import SwiftUI
import AppKit

/// Native controls that consume AppKit's separate down/drag/up responder calls,
/// rather than running a synchronous NSCell tracking loop.
@MainActor public protocol NativeEventSequenceControl: AnyObject {}

/// SwiftUI supplies the label and action; AppKit owns the actual hit target.
/// This keeps navigation, keyboard activation and accessibility on one native
/// control even when a retained hosting view moves between Home and an editor.
@MainActor
struct NativeActionButtonStyle: PrimitiveButtonStyle {
    enum Kind { case plain, control, tab, card }
    struct MenuItem {
        let title: String
        let action: () -> Void
    }

    let identifier: String
    let title: String
    var kind: Kind = .control
    var selected = false
    var doubleAction: (() -> Void)? = nil
    var menuItems: [MenuItem] = []

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, style: self)
    }

    @MainActor private struct Surface: View {
        let configuration: PrimitiveButtonStyleConfiguration
        let style: NativeActionButtonStyle
        @State private var hovered = false
        @State private var pressed = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.displayScale) private var displayScale
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder

        private var quiet: Bool {
            reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
        }
        private var card: Bool { style.kind == .card }
        private var shape: RoundedRectangle {
            RoundedRectangle(cornerRadius: card ? MindMapTheme.Radius.card : MindMapTheme.Radius.control,
                             style: .continuous)
        }
        private var fill: Color {
            if card { return MindMapTheme.panel }
            if style.kind == .plain { return .clear }
            if enabled && pressed { return MindMapTheme.pressedFill }
            if style.selected { return MindMapTheme.selectionFill }
            return enabled && hovered ? MindMapTheme.hoverFill : .clear
        }
        private var ink: Color {
            if style.kind == .tab {
                return style.selected ? MindMapTheme.primaryText : MindMapTheme.secondaryText
            }
            return MindMapTheme.primaryText
        }

        var body: some View {
            configuration.label
                .foregroundStyle(ink)
                .background(fill, in: shape)
                .clipShape(shape)
                .overlay {
                    if card {
                        shape.strokeBorder(style.selected ? MindMapTheme.selection : MindMapTheme.border,
                            lineWidth: style.selected ? MindMapTheme.Stroke.selection :
                                MindMapTheme.hairline(for: displayScale))
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .overlay {
                    NativeControl(identifier: style.identifier, title: style.title,
                                  enabled: enabled, selected: style.selected, action: configuration.trigger,
                                  doubleAction: style.doubleAction, menuItems: style.menuItems,
                                  onHover: { hovered = enabled && $0 },
                                  onPress: { pressed = enabled && $0 })
                }
                .shadow(color: card && hovered && enabled ? MindMapTheme.shadow : .clear,
                        radius: card ? MindMapTheme.Shadow.radius : 0,
                        y: card ? MindMapTheme.Shadow.y : 0)
                .offset(y: card && hovered && enabled && !quiet ? -2 : 0)
                .opacity(enabled ? (card && pressed ? 0.92 : 1) : 0.45)
                .scaleEffect(!card && pressed && enabled && !quiet ? 0.98 : 1)
                .animation(quiet ? nil : MindMapMotion.hover, value: hovered)
                .animation(quiet ? nil : MindMapMotion.press, value: pressed)
                .animation(quiet ? nil : MindMapMotion.panel, value: style.selected)
                .onChange(of: enabled) { _, value in
                    if !value { hovered = false; pressed = false }
                }
                .onChange(of: style.identifier) { _, _ in
                    hovered = false; pressed = false
                }
                .onDisappear { hovered = false; pressed = false }
        }
    }

    @MainActor private struct NativeControl: NSViewRepresentable {
        let identifier: String
        let title: String
        let enabled: Bool
        let selected: Bool
        let action: () -> Void
        let doubleAction: (() -> Void)?
        let menuItems: [MenuItem]
        let onHover: (Bool) -> Void
        let onPress: (Bool) -> Void

        func makeNSView(context: Context) -> ActionButton {
            let button = ActionButton(frame: .zero)
            button.setButtonType(.momentaryPushIn)
            button.isBordered = false
            button.isTransparent = true
            button.title = ""
            button.focusRingType = .none
            button.target = button
            button.action = #selector(ActionButton.activate(_:))
            button.setAccessibilityElement(true)
            button.setAccessibilityRole(.button)
            return button
        }

        func updateNSView(_ button: ActionButton, context: Context) {
            if !enabled || button.representedIdentifier != identifier {
                // Surface handles visual state after the SwiftUI update; do not
                // synchronously mutate its State from this representable update.
                button.cancelPointerPress(notify: false)
            }
            button.representedIdentifier = identifier
            button.isEnabled = enabled
            button.state = selected ? .on : .off
            button.setAccessibilityValue(selected)
            button.invoke = action
            button.doubleInvoke = doubleAction
            button.onHover = onHover
            button.onPress = onPress
            button.setAccessibilityIdentifier(identifier)
            button.setAccessibilityLabel(title)
            button.menuTargets = menuItems.map { MenuTarget($0.action) }
            if menuItems.isEmpty { button.menu = nil }
            else {
                let menu = NSMenu()
                for (item, target) in zip(menuItems, button.menuTargets) {
                    let entry = NSMenuItem(title: item.title, action: #selector(MenuTarget.activate(_:)), keyEquivalent: "")
                    entry.target = target
                    menu.addItem(entry)
                }
                button.menu = menu
            }
        }

        static func dismantleNSView(_ button: ActionButton, coordinator: Void) {
            button.invalidate()
        }

        @MainActor final class MenuTarget: NSObject {
            let invoke: () -> Void
            init(_ invoke: @escaping () -> Void) { self.invoke = invoke }
            @objc func activate(_ sender: Any?) { invoke() }
        }

        @MainActor final class ActionButton: NSButton, NativeEventSequenceControl {
            var invoke: (() -> Void)?
            var doubleInvoke: (() -> Void)?
            var onHover: ((Bool) -> Void)?
            var onPress: ((Bool) -> Void)?
            var menuTargets: [MenuTarget] = []
            var representedIdentifier = ""
            private var tracking: NSTrackingArea?
            private weak var pointerWindow: NSWindow?
            private var pointerClickCount = 0
            private var escapeMonitor: Any?

            override var intrinsicContentSize: NSSize {
                NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
            }
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func updateTrackingAreas() {
                super.updateTrackingAreas()
                if let tracking { removeTrackingArea(tracking) }
                let next = NSTrackingArea(rect: bounds,
                    options: [.mouseEnteredAndExited, .activeInKeyWindow,
                              .inVisibleRect, .enabledDuringMouseDrag],
                    owner: self, userInfo: nil)
                addTrackingArea(next)
                tracking = next
            }
            override func mouseEntered(with event: NSEvent) { if isEnabled { onHover?(true) } }
            override func mouseExited(with event: NSEvent) { onHover?(false) }

            /// Use AppKit's normal down/drag/up delivery for every window. The
            /// actual release point, not a global pointer query, decides a click.
            override func mouseDown(with event: NSEvent) {
                cancelPointerPress()
                if event.modifierFlags.contains(.control) {
                    rightMouseDown(with: event)
                    return
                }
                guard let owner = window, pointerIsInside(event, in: owner) else { return }
                pointerWindow = owner
                pointerClickCount = max(1, event.clickCount)
                observePointerCancellation(in: owner)
                onPress?(true)
            }

            override func mouseDragged(with event: NSEvent) {
                guard pointerClickCount > 0, let owner = pointerWindow else { return }
                guard isEnabled, !isHiddenOrHasHiddenAncestor, window === owner else {
                    cancelPointerPress()
                    return
                }
                // Leave the press armed outside, so dragging back in can click.
                onPress?(pointerIsInside(event, in: owner))
            }

            override func mouseUp(with event: NSEvent) {
                guard pointerClickCount > 0, let owner = pointerWindow else {
                    cancelPointerPress()
                    return
                }
                let doubleAction = pointerClickCount > 1 ? doubleInvoke : nil
                let pressedIdentifier = representedIdentifier
                // Clear press state and observers before an action switches documents.
                cancelPointerPress()
                guard representedIdentifier == pressedIdentifier,
                      pointerIsInside(event, in: owner) else { return }
                if let doubleAction { doubleAction() }
                else { _ = sendAction(action, to: target) }
            }

            private func pointerIsInside(_ event: NSEvent, in owner: NSWindow) -> Bool {
                guard isEnabled, !isHiddenOrHasHiddenAncestor, window === owner,
                      event.windowNumber == owner.windowNumber else { return false }
                if let eventWindow = event.window, eventWindow !== owner { return false }
                let point = convert(event.locationInWindow, from: nil)
                return bounds.contains(point) && visibleRect.contains(point)
            }

            private func observePointerCancellation(in owner: NSWindow) {
                let center = NotificationCenter.default
                center.addObserver(self, selector: #selector(cancelPointerNotification(_:)),
                                   name: NSWindow.didResignKeyNotification, object: owner)
                center.addObserver(self, selector: #selector(cancelPointerNotification(_:)),
                                   name: NSWindow.willCloseNotification, object: owner)
                center.addObserver(self, selector: #selector(cancelPointerNotification(_:)),
                                   name: NSApplication.didResignActiveNotification, object: nil)
                // AppKit invokes local event monitors on the main thread. Keep
                // Escape flowing to the current text/IME/canvas responder.
                escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    MainActor.assumeIsolated {
                        guard event.keyCode == 53, let self,
                              self.pointerClickCount > 0, let owner = self.pointerWindow,
                              event.windowNumber == owner.windowNumber else { return }
                        self.cancelPointerPress()
                    }
                    return event
                }
            }

            func cancelPointerPress(notify: Bool = true) {
                guard pointerClickCount > 0 || escapeMonitor != nil else { return }
                let wasPressed = pointerClickCount > 0
                pointerClickCount = 0
                pointerWindow = nil
                let center = NotificationCenter.default
                center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
                center.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
                center.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
                if let monitor = escapeMonitor {
                    escapeMonitor = nil
                    NSEvent.removeMonitor(monitor)
                }
                if wasPressed && notify { onPress?(false) }
            }

            @objc private func cancelPointerNotification(_ notification: Notification) {
                cancelPointerPress()
            }

            override func viewWillMove(toWindow newWindow: NSWindow?) {
                if window !== newWindow { cancelPointerPress() }
                super.viewWillMove(toWindow: newWindow)
            }

            override func viewDidHide() {
                cancelPointerPress()
                super.viewDidHide()
            }

            override func cancelOperation(_ sender: Any?) {
                if pointerClickCount > 0 { cancelPointerPress() }
                else { super.cancelOperation(sender) }
            }

            func invalidate() {
                cancelPointerPress(notify: false)
                invoke = nil
                doubleInvoke = nil
                onHover = nil
                onPress = nil
                menu = nil
                menuTargets = []
            }

            override func rightMouseDown(with event: NSEvent) {
                cancelPointerPress()
                if menu != nil { super.rightMouseDown(with: event) }
                else { nextResponder?.rightMouseDown(with: event) }
            }
            override func accessibilityPerformPress() -> Bool {
                guard isEnabled, !isHiddenOrHasHiddenAncestor else { return false }
                cancelPointerPress()
                return sendAction(action, to: target)
            }
            @objc func activate(_ sender: Any?) {
                guard isEnabled else { return }
                cancelPointerPress()
                invoke?()
            }
        }
    }
}
