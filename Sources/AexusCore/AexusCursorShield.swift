import SwiftUI
import AppKit

private struct ReaderSuppressAppKitCursorShieldKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    /// Set to `true` inside `ImageRenderer` snapshot trees (`ReaderHeadlessCompactHUDHost`) so
    /// SwiftUI never renders a yellow `🚫` placeholder for `NSViewRepresentable` cursor shields.
    var readerSuppressAppKitCursorShield: Bool {
        get { self[ReaderSuppressAppKitCursorShieldKey.self] }
        set { self[ReaderSuppressAppKitCursorShieldKey.self] = newValue }
    }
}

/// Process-wide AppKit cursor shield registry shared across `AexusCore`, `ReaderEngine`,
/// `AexusUI`, and `MindMapEngine`. Queried by `PDFView.setCursorFor(_:)`, `cursorUpdate(with:)`,
/// and `AexusReaderSelectableTextView` so underlying document views NEVER overwrite floating
/// chrome/palette/toolbar cursors with `.iBeam`.
@MainActor
public final class AexusCursorShieldRegistry {
    public static let shared = AexusCursorShieldRegistry()

    private let shields = NSHashTable<AexusCursorShieldNSView>.weakObjects()

    private init() {}

    public func register(_ view: AexusCursorShieldNSView) {
        shields.add(view)
    }

    public func unregister(_ view: AexusCursorShieldNSView) {
        shields.remove(view)
    }

    /// Returns the highest-priority shield cursor if `windowPoint` lies inside any enabled,
    /// visible `AexusCursorShieldNSView` in `window`, or `nil` if outside all shields or over
    /// an editable `NSTextView` / `NSTextField`.
    public func cursorForWindowPoint(_ windowPoint: NSPoint, in window: NSWindow) -> NSCursor? {
        if Self.isEditableTextInputAt(windowPoint: windowPoint, in: window) {
            return nil
        }
        var bestCursor: NSCursor?
        var bestPriority = Int.min
        for shield in shields.allObjects {
            guard shield.isShieldEnabled,
                  shield.window === window,
                  !shield.isHiddenOrHasHiddenAncestor,
                  shield.alphaValue > 0.01,
                  shield.bounds.width > 0.5,
                  shield.bounds.height > 0.5 else { continue }
            let local = shield.convert(windowPoint, from: nil)
            guard shield.bounds.contains(local) else { continue }
            if shield.priority >= bestPriority {
                bestPriority = shield.priority
                bestCursor = shield.cursor
            }
        }
        return bestCursor
    }

    public static func isEditableTextInputAt(windowPoint: NSPoint, in window: NSWindow) -> Bool {
        guard let contentView = window.contentView else { return false }
        let local = contentView.convert(windowPoint, from: nil)
        guard let hit = contentView.hitTest(local) else { return false }
        if let tv = hit as? NSTextView, tv.isEditable { return true }
        if let tf = hit as? NSTextField, tf.isEditable { return true }
        var cur: NSView? = hit.superview
        while let v = cur {
            if let tv = v as? NSTextView, tv.isEditable { return true }
            if let tf = v as? NSTextField, tf.isEditable { return true }
            cur = v.superview
        }
        return false
    }
}

/// Native AppKit cursor shield (`hitTest -> nil`) that overrides underlying `PDFView` /
/// `NSTextView` I-beam cursor rects and `cursorUpdate` events without intercepting clicks.
@MainActor
public final class AexusCursorShieldNSView: NSView {
    public var cursor: NSCursor = .arrow {
        didSet {
            if oldValue !== cursor {
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    public var isShieldEnabled: Bool = true {
        didSet {
            if oldValue != isShieldEnabled {
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    /// Higher priority wins when nested (e.g., `.pointingHand` button inside `.arrow` HUD backdrop).
    public var priority: Int = 0
    private var trackingArea: NSTrackingArea?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        AexusCursorShieldRegistry.shared.register(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        MainActor.assumeIsolated {
            AexusCursorShieldRegistry.shared.unregister(self)
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            AexusCursorShieldRegistry.shared.register(self)
            window?.invalidateCursorRects(for: self)
        } else {
            AexusCursorShieldRegistry.shared.unregister(self)
        }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        guard !AexusHeadlessRuntime.isHeadless else { return }
        guard isShieldEnabled, !isHiddenOrHasHiddenAncestor, bounds.width > 0, bounds.height > 0 else { return }
        addCursorRect(bounds, cursor: cursor)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
            trackingArea = nil
        }
        guard !AexusHeadlessRuntime.isHeadless else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func cursorUpdate(with event: NSEvent) {
        applyResolvedCursor(for: event)
    }

    public override func mouseEntered(with event: NSEvent) {
        applyResolvedCursor(for: event)
    }

    public override func mouseMoved(with event: NSEvent) {
        applyResolvedCursor(for: event)
    }

    public override func mouseExited(with event: NSEvent) {
        guard !AexusHeadlessRuntime.isHeadless else { return }
        guard let win = window else { return }
        if let next = AexusCursorShieldRegistry.shared.cursorForWindowPoint(event.locationInWindow, in: win) {
            next.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func applyResolvedCursor(for event: NSEvent) {
        guard !AexusHeadlessRuntime.isHeadless else { return }
        guard isShieldEnabled, let win = window else { return }
        if let resolved = AexusCursorShieldRegistry.shared.cursorForWindowPoint(event.locationInWindow, in: win) {
            resolved.set()
        } else if !AexusCursorShieldRegistry.isEditableTextInputAt(windowPoint: event.locationInWindow, in: win) {
            cursor.set()
        }
    }

    public static func cursorForWindowPoint(_ windowPoint: NSPoint, in window: NSWindow) -> NSCursor? {
        AexusCursorShieldRegistry.shared.cursorForWindowPoint(windowPoint, in: window)
    }
}

public struct AexusCursorShieldRepresentable: NSViewRepresentable {
    public let cursor: NSCursor
    public let enabled: Bool
    public let priority: Int

    public init(cursor: NSCursor, enabled: Bool = true, priority: Int = 10) {
        self.cursor = cursor
        self.enabled = enabled
        self.priority = priority
    }

    public func makeNSView(context: Context) -> AexusCursorShieldNSView {
        let view = AexusCursorShieldNSView(frame: .zero)
        view.cursor = cursor
        view.isShieldEnabled = enabled
        view.priority = priority
        return view
    }

    public func updateNSView(_ nsView: AexusCursorShieldNSView, context: Context) {
        nsView.cursor = cursor
        nsView.isShieldEnabled = enabled
        nsView.priority = priority
    }
}

private struct AexusCursorShieldModifier: ViewModifier {
    let cursor: NSCursor
    let enabled: Bool
    let priority: Int
    @Environment(\.isEnabled) private var environmentIsEnabled
    @Environment(\.readerSuppressAppKitCursorShield) private var suppressAppKitShield

    func body(content: Content) -> some View {
        if suppressAppKitShield {
            content
        } else {
            content.background(
                AexusCursorShieldRepresentable(
                    cursor: cursor,
                    enabled: enabled && environmentIsEnabled,
                    priority: priority
                )
                .allowsHitTesting(false)
            )
        }
    }
}

public extension View {
    func readerAppKitCursorShield(_ cursor: NSCursor, enabled: Bool = true, priority: Int = 10) -> some View {
        modifier(AexusCursorShieldModifier(cursor: cursor, enabled: enabled, priority: priority))
    }
}
