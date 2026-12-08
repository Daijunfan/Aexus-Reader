import SwiftUI
import AppKit
import Combine
import QuartzCore
import MindMapCore

/// A local, pointer-transparent presenter aid. Only a moving tail owns a display
/// link; a stationary pointer, Reduce Motion, and hidden hosts schedule no frames.
@MainActor
struct PresentationLaserOverlay: NSViewRepresentable {
    let enabled: Bool
    let reduceMotion: Bool

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.setAccessibilityElement(false)
        view.configure(enabled: enabled, reduceMotion: reduceMotion)
        return view
    }

    func updateNSView(_ view: NativeView, context: Context) {
        view.configure(enabled: enabled, reduceMotion: reduceMotion)
    }

    static func dismantleNSView(_ view: NativeView, coordinator: Void) {
        view.invalidate()
    }

    @MainActor
    final class NativeView: NSView {
        private struct Sample {
            let point: CGPoint
            let time: CFTimeInterval
        }

        @MainActor
        private final class DisplayLinkTarget: NSObject {
            weak var owner: NativeView?

            init(owner: NativeView) {
                self.owner = owner
                super.init()
            }

            @objc func tick(_ link: CADisplayLink) {
                guard let owner else { link.invalidate(); return }
                owner.advanceTail(at: link.targetTimestamp)
            }
        }

        private let tailDuration: CFTimeInterval = 0.24
        private let sampleInterval: CFTimeInterval = 1.0 / 120.0
        private let maximumSamples = 48
        private var laserEnabled = false
        private var reducedMotion = true
        private var samples: [Sample] = []
        private var pointer: CGPoint?
        private var tracking: NSTrackingArea?
        private weak var observedWindow: NSWindow?
        private var animationLink: CADisplayLink?
        private lazy var animationTarget = DisplayLinkTarget(owner: self)

        override var isFlipped: Bool { true }
        override var isOpaque: Bool { false }
        override var acceptsFirstResponder: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var canTrack: Bool {
            guard laserEnabled, NSApp?.activationPolicy() != .prohibited,
                  NSApp?.isActive == true, let window,
                  window.isVisible, window.isKeyWindow, !window.isMiniaturized,
                  window.occlusionState.contains(.visible),
                  window.attachedSheet == nil, NSApp?.modalWindow == nil,
                  !bounds.isEmpty, !visibleRect.isEmpty else { return false }
            var ancestor: NSView? = self
            while let view = ancestor {
                guard !view.isHidden, view.alphaValue > 0 else { return false }
                ancestor = view.superview
            }
            return true
        }

        func configure(enabled: Bool, reduceMotion: Bool) {
            let changed = laserEnabled != enabled || reducedMotion != reduceMotion
            laserEnabled = enabled
            reducedMotion = reduceMotion
            if changed { clearPointer() }
            synchronizeEnvironment()
        }

        private func synchronizeEnvironment() {
            guard laserEnabled, NSApp?.activationPolicy() != .prohibited,
                  let window else {
                clearPointer()
                removeTracking()
                stopObserving()
                return
            }
            if observedWindow !== window {
                stopObserving()
                observedWindow = window
                let center = NotificationCenter.default
                for name in [
                    NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                    NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                    NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification
                ] {
                    center.addObserver(self, selector: #selector(environmentChanged(_:)),
                                       name: name, object: window)
                }
                for name in [
                    NSApplication.didBecomeActiveNotification,
                    NSApplication.didResignActiveNotification
                ] {
                    center.addObserver(self, selector: #selector(environmentChanged(_:)),
                                       name: name, object: nil)
                }
            }
            guard canTrack else {
                clearPointer()
                removeTracking()
                return
            }
            if !wantsLayer {
                wantsLayer = true
                layerContentsRedrawPolicy = .onSetNeedsDisplay
            }
            if tracking == nil { updateTrackingAreas() }
            if pointer == nil {
                record(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            }
        }

        @objc private func environmentChanged(_ notification: Notification) {
            // Closing can be delivered before isVisible becomes false.
            if notification.name == NSWindow.willCloseNotification {
                invalidate()
            } else {
                synchronizeEnvironment()
            }
        }

        private func stopObserving() {
            NotificationCenter.default.removeObserver(self)
            observedWindow = nil
        }

        private func removeTracking() {
            if let tracking { removeTrackingArea(tracking) }
            tracking = nil
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            removeTracking()
            guard canTrack else { clearPointer(); return }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                owner: self, userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow {
                clearPointer()
                removeTracking()
                stopObserving()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            synchronizeEnvironment()
        }

        override func viewDidHide() {
            super.viewDidHide()
            clearPointer()
            removeTracking()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            synchronizeEnvironment()
        }

        override func setFrameSize(_ newSize: NSSize) {
            let changed = frame.size != newSize
            super.setFrameSize(newSize)
            if changed {
                clearPointer()
                synchronizeEnvironment()
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            if pointer != nil || samples.count > 1 { needsDisplay = true }
        }

        override func mouseEntered(with event: NSEvent) {
            guard event.window === window else { return }
            // Never join a new visit to an unrelated residual stroke.
            clearPointer()
            record(convert(event.locationInWindow, from: nil))
        }

        override func mouseMoved(with event: NSEvent) {
            guard event.window === window else { return }
            record(convert(event.locationInWindow, from: nil))
        }

        override func mouseExited(with event: NSEvent) {
            let damage = inkBounds
            pointer = nil
            invalidateInk(previous: damage)
            updateAnimationLink()
        }

        private func record(_ point: CGPoint) {
            guard canTrack, point.x.isFinite, point.y.isFinite,
                  bounds.contains(point), visibleRect.contains(point) else { return }
            let damage = inkBounds
            let now = CACurrentMediaTime()
            pointer = point
            prune(at: now)
            if reducedMotion {
                samples.removeAll(keepingCapacity: true)
            } else if let last = samples.last, now - last.time < sampleInterval {
                // Keep the bucket's timestamp so high-rate mice cannot perpetually
                // replace one point without ever advancing the stroke.
                samples[samples.count - 1] = Sample(point: point, time: last.time)
            } else if samples.last?.point != point {
                samples.append(Sample(point: point, time: now))
                if samples.count > maximumSamples {
                    samples.removeFirst(samples.count - maximumSamples)
                }
            }
            invalidateInk(previous: damage)
            updateAnimationLink()
        }

        private func prune(at time: CFTimeInterval) {
            samples.removeAll { time - $0.time >= tailDuration }
        }

        private var inkBounds: CGRect {
            var rect = CGRect.null
            for sample in samples {
                rect = rect.union(CGRect(origin: sample.point, size: .zero))
            }
            if let pointer { rect = rect.union(CGRect(origin: pointer, size: .zero)) }
            return rect.isNull ? .null : rect.insetBy(dx: -MindMapTheme.Spacing.md,
                                                    dy: -MindMapTheme.Spacing.md)
        }

        private func invalidateInk(previous: CGRect) {
            let damage = previous.union(inkBounds).intersection(bounds)
            if !damage.isNull, !damage.isEmpty { setNeedsDisplay(damage) }
        }

        private func updateAnimationLink() {
            guard canTrack, !reducedMotion, samples.count > 1 else {
                stopAnimationLink()
                return
            }
            guard animationLink == nil else { return }
            let link = displayLink(target: animationTarget,
                                   selector: #selector(DisplayLinkTarget.tick(_:)))
            let maximum = Float(max(30, min(120, window?.screen?.maximumFramesPerSecond ?? 60)))
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: min(60, maximum), maximum: maximum, preferred: maximum
            )
            link.add(to: .main, forMode: .common)
            animationLink = link
        }

        private func advanceTail(at time: CFTimeInterval) {
            guard canTrack, !reducedMotion, time.isFinite else { clearPointer(); return }
            let damage = inkBounds
            prune(at: time)
            invalidateInk(previous: damage)
            if samples.count < 2 { stopAnimationLink() }
        }

        private func stopAnimationLink() {
            animationLink?.invalidate()
            animationLink = nil
        }

        private func clearPointer() {
            let damage = inkBounds
            stopAnimationLink()
            samples.removeAll(keepingCapacity: true)
            pointer = nil
            invalidateInk(previous: damage)
        }

        func invalidate() {
            laserEnabled = false
            clearPointer()
            removeTracking()
            stopObserving()
        }

        override func draw(_ dirtyRect: NSRect) {
            guard canTrack, let context = NSGraphicsContext.current?.cgContext else { return }
            // AppKit redraws this nonopaque view's backing. Explicitly clearing
            // here would erase underlying content in a shared cacheDisplay bitmap.
            let now = CACurrentMediaTime()
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let accent = NSColor(MindMapTheme.accent)
                let core = NSColor(MindMapTheme.onAccent)
                context.saveGState()
                context.clip(to: bounds)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.setStrokeColor(accent.cgColor)
                if !reducedMotion, samples.count > 1 {
                    for index in 1..<samples.count {
                        let previous = samples[index - 1]
                        let sample = samples[index]
                        let remaining = CGFloat(max(0, min(1, 1 - (now - sample.time) / tailDuration)))
                        context.setAlpha(remaining * remaining * 0.78)
                        context.setLineWidth(MindMapTheme.Stroke.selection * (0.6 + remaining * 1.4))
                        context.move(to: previous.point)
                        context.addLine(to: sample.point)
                        context.strokePath()
                    }
                }
                if let pointer {
                    let halo = MindMapTheme.Spacing.sm
                    context.setAlpha(0.16)
                    context.setFillColor(accent.cgColor)
                    context.fillEllipse(in: CGRect(x: pointer.x - halo, y: pointer.y - halo,
                                                   width: halo * 2, height: halo * 2))
                    let radius = MindMapTheme.Stroke.selection * 2
                    context.setAlpha(1)
                    context.fillEllipse(in: CGRect(x: pointer.x - radius, y: pointer.y - radius,
                                                   width: radius * 2, height: radius * 2))
                    let highlight = MindMapTheme.Stroke.selection
                    context.setFillColor(core.cgColor)
                    context.fillEllipse(in: CGRect(x: pointer.x - highlight, y: pointer.y - highlight,
                                                   width: highlight * 2, height: highlight * 2))
                }
                context.restoreGState()
            }
        }
    }
}

private struct PresentationChromeDarkKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    var presentationChromeDark: Bool? {
        get { self[PresentationChromeDarkKey.self] }
        set { self[PresentationChromeDarkKey.self] = newValue }
    }
}

struct PresentationChromePalette {
    let surface: Color
    let separator: Color
    let border: Color
    let controlFill: Color
    let hoverFill: Color
    let pressedFill: Color
    let selectionFill: Color
    let accent: Color
    let primaryText: Color
    let secondaryText: Color
    let shadow: Color

    static func resolve(dark: Bool?) -> PresentationChromePalette {
        switch dark {
        case true:
            return PresentationChromePalette(
                surface: Color(red: 0.13, green: 0.15, blue: 0.19).opacity(0.95),
                separator: Color.white.opacity(0.14),
                border: Color.white.opacity(0.18),
                controlFill: Color.white.opacity(0.08),
                hoverFill: Color.white.opacity(0.11),
                pressedFill: Color.white.opacity(0.17),
                selectionFill: Color(red: 0.25, green: 0.56, blue: 0.98).opacity(0.24),
                accent: Color(red: 0.44, green: 0.74, blue: 1.0),
                primaryText: Color(red: 0.95, green: 0.96, blue: 0.98),
                secondaryText: Color(red: 0.65, green: 0.69, blue: 0.76),
                shadow: Color.black.opacity(0.45)
            )
        case false:
            return PresentationChromePalette(
                surface: Color(red: 0.985, green: 0.988, blue: 0.995).opacity(0.96),
                separator: Color.black.opacity(0.10),
                border: Color.black.opacity(0.13),
                controlFill: Color.black.opacity(0.045),
                hoverFill: Color.black.opacity(0.06),
                pressedFill: Color.black.opacity(0.11),
                selectionFill: Color(red: 0.17, green: 0.49, blue: 0.91).opacity(0.14),
                accent: Color(red: 0.15, green: 0.45, blue: 0.88),
                primaryText: Color(red: 0.11, green: 0.13, blue: 0.17),
                secondaryText: Color(red: 0.42, green: 0.46, blue: 0.52),
                shadow: Color.black.opacity(0.14)
            )
        case nil:
            return PresentationChromePalette(
                surface: MindMapTheme.panel,
                separator: MindMapTheme.separator,
                border: MindMapTheme.border,
                controlFill: MindMapTheme.controlFill,
                hoverFill: MindMapTheme.hoverFill,
                pressedFill: MindMapTheme.pressedFill,
                selectionFill: MindMapTheme.controlSelectionFill,
                accent: MindMapTheme.controlAccent,
                primaryText: MindMapTheme.primaryText,
                secondaryText: MindMapTheme.secondaryText,
                shadow: MindMapTheme.shadow
            )
        }
    }
}

/// Shared presentation chrome; document colors remain owned by the scene.
@MainActor
struct PresentationSurface: ViewModifier {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.presentationChromeDark) private var chromeDark
    private let elevated: Bool
    private let pill: Bool

    init(elevated: Bool = true, pill: Bool = false) {
        self.elevated = elevated
        self.pill = pill
    }

    func body(content: Content) -> some View {
        let palette = PresentationChromePalette.resolve(dark: chromeDark)
        let shape = RoundedRectangle(cornerRadius: pill ? MindMapTheme.Radius.pill : MindMapTheme.Radius.popover,
                                     style: .continuous)
        return content
            .background(palette.surface, in: shape)
            .overlay {
                shape.strokeBorder(palette.separator,
                                   lineWidth: MindMapTheme.hairline(for: displayScale))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .shadow(color: elevated ? palette.shadow : .clear,
                    radius: elevated ? MindMapTheme.Shadow.radius : 0,
                    x: 0, y: elevated ? MindMapTheme.Shadow.y : 0)
    }
}

/// Keeps hover state with each control while preserving its caller's label.
@MainActor
struct PresentationControlStyle: ButtonStyle {
    private let selected: Bool

    init(selected: Bool = false) {
        self.selected = selected
    }

    func makeBody(configuration: Configuration) -> some View {
        PresentationControlBody(label: configuration.label, selected: selected,
                                pressed: configuration.isPressed)
    }
}

@MainActor
private struct PresentationControlBody<Label: View>: View {
    let label: Label
    let selected: Bool
    let pressed: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.displayScale) private var displayScale
    @Environment(\.presentationChromeDark) private var chromeDark
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder

    init(label: Label, selected: Bool, pressed: Bool) {
        self.label = label
        self.selected = selected
        self.pressed = pressed
    }

    private var immediate: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    private func fill(using palette: PresentationChromePalette) -> Color {
        if enabled && pressed { return palette.pressedFill }
        if selected { return palette.selectionFill }
        return enabled && hovered ? palette.hoverFill : .clear
    }

    var body: some View {
        let palette = PresentationChromePalette.resolve(dark: chromeDark)
        label
            .font(MindMapTheme.Typography.control)
            .foregroundStyle(selected ? palette.accent : palette.primaryText)
            .background(fill(using: palette), in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control,
                                                   style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control,
                                           style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .strokeBorder(selected ? palette.accent.opacity(0.28) : .clear,
                                  lineWidth: MindMapTheme.hairline(for: displayScale))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(enabled && pressed && !immediate ? 0.98 : 1)
            .animation(immediate ? nil : MindMapMotion.hover, value: hovered)
            .animation(immediate ? nil : MindMapMotion.hover, value: selected)
            .animation(immediate ? nil : MindMapMotion.press, value: pressed)
            .transaction { transaction in
                if immediate {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .onHover { hovered = enabled && $0 }
            .onChange(of: enabled) { _, isEnabled in
                if !isEnabled { hovered = false }
            }
            .onDisappear { hovered = false }
    }
}

@MainActor
struct PresentationIconButton: View {
    private let title: String
    private let icon: MindMapIcon.Name
    private let selected: Bool
    private let action: () -> Void

    init(_ title: String, icon: MindMapIcon.Name, selected: Bool = false,
         action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.selected = selected
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            MindMapIcon(icon, size: MindMapTheme.Metrics.opticalIcon)
                .frame(width: MindMapTheme.Metrics.minimumHitTarget,
                       height: MindMapTheme.Metrics.minimumHitTarget)
        }
        .buttonStyle(PresentationControlStyle(selected: selected))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor
struct PresentationControlDivider: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.presentationChromeDark) private var chromeDark

    init() {}

    var body: some View {
        let palette = PresentationChromePalette.resolve(dark: chromeDark)
        Rectangle()
            .fill(palette.separator)
            .frame(width: MindMapTheme.hairline(for: displayScale),
                   height: MindMapTheme.Spacing.xl)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}


/// Resolves editing against the presentation's own native host. Text history
/// changes are observed only by the small controls that display them.
@MainActor
final class PresentationInputState: ObservableObject {
    struct Capabilities: Equatable {
        var hasTextEditor = false
        var canUndo = false
        var canRedo = false
    }

    @Published private(set) var capabilities = Capabilities()
    private weak var host: NSView?
    private weak var store: MindStore?
    private weak var observedWindow: NSWindow?
    private weak var observedEditor: NSTextView?
    private weak var observedHistory: UndoManager?
    private var responderObservation: NSKeyValueObservation?
    private var textNotifications: AnyCancellable?
    private var pendingRefresh: Task<Void, Never>?

    func attach(to host: NSView, store: MindStore) {
        let changed = self.host !== host || self.store !== store || observedWindow !== host.window
        self.host = host
        self.store = store
        if changed {
            stopObserving()
            if let window = host.window {
                observedWindow = window
                responderObservation = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor [weak self] in self?.scheduleRefresh() }
                }
            }
        }
        scheduleRefresh()
    }

    func detach(from host: NSView) {
        guard self.host === host else { return }
        stopObserving()
        self.host = nil
        store = nil
    }

    private func stopObserving() {
        pendingRefresh?.cancel()
        pendingRefresh = nil
        responderObservation?.invalidate()
        responderObservation = nil
        textNotifications = nil
        observedWindow = nil
        observedEditor = nil
        observedHistory = nil
    }

    private func context(for store: MindStore) -> NSWindow? {
        guard self.store === store, let window = host?.window,
              window.attachedSheet == nil, window.sheetParent == nil,
              NSApp?.modalWindow == nil else { return nil }
        return window
    }

    func canChangeHistory(redo: Bool, store: MindStore) -> Bool {
        guard let window = context(for: store) else { return false }
        return WorkspaceInputCommit.canChangeHistory(redo: redo, in: window, store: store)
    }

    func changeHistory(redo: Bool, store: MindStore) {
        guard let window = context(for: store) else { return }
        defer { scheduleRefresh() }
        WorkspaceInputCommit.changeHistory(redo: redo, in: window, store: store)
    }

    @discardableResult
    func commit(store: MindStore) -> Bool {
        guard let window = context(for: store) else { return false }
        defer { scheduleRefresh() }
        do {
            try WorkspaceInputCommit.commit(in: window, store: store)
            return self.store === store && host?.window === window
        } catch {
            // In particular, refusing marked text must not present a sheet,
            // change first responder, or cancel the input method's composition.
            return false
        }
    }

    func edit(store: MindStore, _ mutation: () -> Void) {
        let sheetID = store.sheet.id
        let selection = store.selection
        let targetID = store.selectedID ?? store.sheet.root.id
        // Committing a native editor can process queued selection or model edits.
        // A toolbar insertion belongs to the target the user originally chose.
        guard commit(store: store),
              store.sheet.id == sheetID, store.selection == selection,
              store.sheet.find(targetID) != nil else { return }
        mutation()
        scheduleRefresh()
    }

    private func scheduleRefresh() {
        guard pendingRefresh == nil, host != nil, store != nil else { return }
        pendingRefresh = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            self.pendingRefresh = nil
            self.refresh()
        }
    }

    private func refresh() {
        let window = host?.window
        let editor = window.flatMap { WorkspaceInputCommit.activeTextEditor(in: $0, store: store) }
        let history = editor?.undoManager
        if observedEditor !== editor || observedHistory !== history {
            textNotifications = nil
            observedEditor = editor
            observedHistory = history
            if let editor {
                var events = [
                    NSText.didBeginEditingNotification, NSText.didChangeNotification,
                    NSText.didEndEditingNotification
                ].map { NotificationCenter.default.publisher(for: $0, object: editor).eraseToAnyPublisher() }
                if let history {
                    // Reading canRedo can emit a checkpoint. Observe only
                    // completed changes, scoped to this editor's UndoManager.
                    events += [
                        Notification.Name.NSUndoManagerDidCloseUndoGroup,
                        .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange
                    ].map { NotificationCenter.default.publisher(for: $0, object: history).eraseToAnyPublisher() }
                }
                textNotifications = Publishers.MergeMany(events).sink { [weak self] _ in
                    Task { @MainActor [weak self] in self?.scheduleRefresh() }
                }
            }
        }
        let next = Capabilities(
            hasTextEditor: editor != nil,
            canUndo: store.map { canChangeHistory(redo: false, store: $0) } ?? false,
            canRedo: store.map { canChangeHistory(redo: true, store: $0) } ?? false
        )
        if next != capabilities { capabilities = next }
    }
}

/// Attaching this zero-size view discovers the exact host without key-window
/// fallback. All observations end when its native attachment is dismantled.
@MainActor
struct PresentationInputHost: NSViewRepresentable {
    let store: MindStore
    let input: PresentationInputState

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.configure(store: store, input: input)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: NativeView, context: Context) {
        view.configure(store: store, input: input)
    }

    static func dismantleNSView(_ view: NativeView, coordinator: Void) {
        view.invalidate()
    }

    @MainActor
    final class NativeView: NSView {
        private weak var store: MindStore?
        private weak var input: PresentationInputState?
        override var acceptsFirstResponder: Bool { false }
        override var intrinsicContentSize: NSSize { .zero }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(store: MindStore, input: PresentationInputState) {
            if self.input !== input { self.input?.detach(from: self) }
            self.store = store
            self.input = input
            input.attach(to: self, store: store)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow { input?.detach(from: self) }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let store, let input { input.attach(to: self, store: store) }
        }

        func invalidate() {
            input?.detach(from: self)
            input = nil
            store = nil
        }
    }
}

@MainActor
struct PresentationZenDocumentControls: View {
    @ObservedObject var store: MindStore
    @ObservedObject var input: PresentationInputState
    @Environment(\.mindMapLocalizedChinese) private var zh

    var body: some View {
        HStack(spacing: MindMapTheme.Spacing.xs) {
            HStack(spacing: MindMapTheme.Spacing.xxs) {
                PresentationIconButton(zh ? "撤销 — ⌘Z" : "Undo — ⌘Z", icon: .undo) {
                    input.changeHistory(redo: false, store: store)
                }
                .disabled(!input.canChangeHistory(redo: false, store: store))
                .snapshotGeometry("zen.undo")
                PresentationIconButton(zh ? "重做 — ⇧⌘Z" : "Redo — ⇧⌘Z", icon: .redo) {
                    input.changeHistory(redo: true, store: store)
                }
                .disabled(!input.canChangeHistory(redo: true, store: store))
                .snapshotGeometry("zen.redo")
            }

            PresentationControlDivider()

            HStack(spacing: MindMapTheme.Spacing.xxs) {
                PresentationIconButton(zh ? "添加同级主题 — Return" : "Add topic — Return", icon: .topic) {
                    input.edit(store: store) { _ = store.addSibling() }
                }
                .snapshotGeometry("zen.add-topic")
                PresentationIconButton(zh ? "添加子主题 — Tab" : "Add subtopic — Tab", icon: .subtopic) {
                    input.edit(store: store) { _ = store.addChild() }
                }
                .snapshotGeometry("zen.add-subtopic")
            }
        }
    }
}

@MainActor
struct PresentationZenExitButton: View {
    let action: () -> Void
    @Environment(\.mindMapLocalizedChinese) private var zh

    var body: some View {
        let label = zh ? "退出禅模式" : "Exit Zen"
        Button(action: action) {
            HStack(spacing: MindMapTheme.Spacing.xs) {
                MindMapIcon(.close, size: MindMapTheme.Metrics.opticalIcon)
                Text(label)
                    .font(MindMapTheme.Typography.control.weight(.medium))
            }
            .padding(.horizontal, MindMapTheme.Spacing.sm)
            .frame(height: MindMapTheme.Metrics.minimumHitTarget)
        }
        .buttonStyle(NativeActionButtonStyle(identifier: "zen.close", title: label))
        // Escape belongs to the native shared route so an editor, canvas
        // gesture, relation or branch focus can consume it before mode exit.
        // Clicking this visible button uses the workspace's guarded exit.
        .help(zh ? "退出禅模式 (Esc)" : "Exit Zen mode (Esc)")
        .accessibilityLabel(label)
    }
}

/// Pass-through pointer activity detector for auto-hiding presentation chrome.
/// Uses NSTrackingArea without stealing clicks or first responder.
@MainActor
struct PresentationPointerActivityOverlay: NSViewRepresentable {
    let enabled: Bool
    let onActivity: @MainActor () -> Void

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.setAccessibilityElement(false)
        view.configure(enabled: enabled, onActivity: onActivity)
        return view
    }

    func updateNSView(_ view: NativeView, context: Context) {
        view.configure(enabled: enabled, onActivity: onActivity)
    }

    static func dismantleNSView(_ view: NativeView, coordinator: Void) {
        view.invalidate()
    }

    @MainActor
    final class NativeView: NSView {
        private var trackingEnabled = false
        private var onActivity: (@MainActor () -> Void)?
        private var trackingArea: NSTrackingArea?
        private var lastLocation: CGPoint?

        override var isOpaque: Bool { false }
        override var acceptsFirstResponder: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(enabled: Bool, onActivity: @escaping @MainActor () -> Void) {
            self.onActivity = onActivity
            let changed = trackingEnabled != enabled
            trackingEnabled = enabled
            if changed {
                updateTrackingAreas()
            }
        }

        func invalidate() {
            trackingEnabled = false
            onActivity = nil
            if let trackingArea {
                removeTrackingArea(trackingArea)
                self.trackingArea = nil
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
                self.trackingArea = nil
            }
            guard trackingEnabled, NSApp?.activationPolicy() != .prohibited else { return }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseMoved(with event: NSEvent) {
            guard trackingEnabled, event.window === window else { return }
            let loc = event.locationInWindow
            if let lastLocation, abs(lastLocation.x - loc.x) < 0.5 && abs(lastLocation.y - loc.y) < 0.5 {
                return
            }
            lastLocation = loc
            onActivity?()
        }

        override func mouseEntered(with event: NSEvent) {
            guard trackingEnabled, event.window === window else { return }
            lastLocation = event.locationInWindow
            onActivity?()
        }
    }
}
