import SwiftUI
import AppKit
import MarginCore
import ReaderEngine

/// Shared immersive chrome popover state so top and bottom capsules coordinate
/// auto-hide without duplicating or breaking the `V16ChromeImmersiveControls` initializer.
@MainActor
final class V16ImmersiveChromeState: ObservableObject {
    static let shared = V16ImmersiveChromeState()
    @Published var isPageFinderPresented: Bool = false
    private init() {}
}

/// The MN4 Mac immersive reference retains two floating capsules while the
/// document itself fills the window. This view is scoped to standalone readers.
@MainActor
struct V16ChromeImmersiveControls: View {
    enum Placement {
        case top
        case bottom
    }

    static let topCapsuleHeight: CGFloat = 44
    static let bottomDockHeight: CGFloat = 44
    static let bottomDockPadding: CGFloat = MarginTokens.Motion.immersiveDockBottomPadding
    static let bottomDockSafeContentInset: CGFloat = bottomDockHeight + bottomDockPadding + MarginTokens.Spacing.lg
    static let bottomRevealHoverZoneHeight: CGFloat = MarginTokens.Motion.immersiveDockHoverZoneHeight
    private static let autoHideIdleDelayNanos: UInt64 = 2_200_000_000

    /// Top safe inset below the floating immersive navigation capsule so document headers and
    /// titles are never clipped by the top capsule in windowed or fullscreen immersive mode.
    static func topSafeContentInset(isWindowFullScreen: Bool) -> CGFloat {
        // Top capsule sits at y=38..82 (reading) or y=34..78 (writing).
        // Windowed mode already reserves a 32pt titlebar rail above ReaderAnnotationWorkbenchView.
        let capsuleBottomY: CGFloat = 38 + topCapsuleHeight
        let titlebarOffset: CGFloat = isWindowFullScreen ? 0 : DocumentReaderTopToolbarView.titlebarRailHeight
        return max(0, capsuleBottomY - titlebarOffset + MarginTokens.Spacing.sm)
    }

    @ObservedObject var store: MarginWorkspaceStore
    let placement: Placement
    @ObservedObject private var undoManager = MarginUndoManager.shared
    @ObservedObject private var session = ReaderAnnotationSessionController.shared
    @ObservedObject private var chromeState = V16ImmersiveChromeState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isThemePopoverPresented: Bool
    @Binding var isBottomDockVisible: Bool
    let onAttachToStudySet: () -> Void

    @State private var isBottomCollapsed = false
    @State private var isBottomZoneHovered = false
    @State private var isBottomCapsuleHovered = false
    @State private var autoHideTask: Task<Void, Never>? = nil

    init(
        store: MarginWorkspaceStore,
        placement: Placement,
        isThemePopoverPresented: Binding<Bool>,
        isBottomDockVisible: Binding<Bool> = .constant(true),
        onAttachToStudySet: @escaping () -> Void
    ) {
        self.store = store
        self.placement = placement
        self._isThemePopoverPresented = isThemePopoverPresented
        self._isBottomDockVisible = isBottomDockVisible
        self.onAttachToStudySet = onAttachToStudySet
    }

    private enum InteractionMode: Equatable { case reading, writing, recall }
    private var palette: MarginThemePalette { store.palette }
    private var hasDocument: Bool { store.activeDocument?.isTrashed == false }
    private var mode: InteractionMode {
        if store.recallMaskEnabled { return .recall }
        if session.isPenBoxPinnedVisible { return .writing }
        switch store.readerToolMode {
        case .pen, .highlighter, .shapeRect, .shapeArrow, .eraser: return .writing
        default: return .reading
        }
    }

    var body: some View {
        Group {
            switch placement {
            case .top:
                topCapsule(availableHeight: 720)
                    .padding(.top, mode == .writing ? 34 : 38)
                    .padding(.horizontal, 16)
            case .bottom:
                ZStack(alignment: .bottom) {
                    // True pass-through AppKit NSTrackingArea bottom proximity zone (hitTest -> nil):
                    // detects pointer entry/movement without ever blocking clicks or text selection.
                    V16ImmersiveBottomProximityTracker(enabled: true) { hovering in
                        handleBottomZoneHover(hovering)
                    }
                    .frame(maxWidth: .infinity, minHeight: Self.bottomRevealHoverZoneHeight, maxHeight: Self.bottomRevealHoverZoneHeight)

                    bottomCapsule
                        .padding(.bottom, Self.bottomDockPadding)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .opacity(isBottomDockVisible ? 1 : 0)
                        .offset(y: reduceMotion ? 0 : (isBottomDockVisible ? 0 : MarginTokens.Motion.immersiveDockHiddenOffsetY))
                        .allowsHitTesting(isBottomDockVisible)
                        .onHover { hovering in
                            handleBottomCapsuleHover(hovering)
                        }
                        .animation(
                            MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion),
                            value: isBottomDockVisible
                        )
                }
                .onAppear {
                    if isBottomDockVisible {
                        scheduleBottomDockAutoHide()
                    }
                }
                .onChange(of: isThemePopoverPresented) { _, presented in
                    if presented {
                        revealBottomDock(scheduleHideAfter: false)
                    } else {
                        scheduleBottomDockAutoHide()
                    }
                }
                .onChange(of: chromeState.isPageFinderPresented) { _, presented in
                    if presented {
                        revealBottomDock(scheduleHideAfter: false)
                    } else {
                        scheduleBottomDockAutoHide()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSScrollView.willStartLiveScrollNotification)) { _ in
                    hideBottomDockForActiveReading()
                }
            }
        }
        .onChange(of: store.activeDocument?.id) { _, _ in
            isThemePopoverPresented = false
            chromeState.isPageFinderPresented = false
        }
        .onDisappear {
            autoHideTask?.cancel()
            autoHideTask = nil
            isThemePopoverPresented = false
            chromeState.isPageFinderPresented = false
        }
    }

    private var isHeadlessSnapshotProcess: Bool {
        NSApplication.shared.activationPolicy() == .prohibited
    }

    private var isAnyBottomDockGuardActive: Bool {
        isBottomZoneHovered || isBottomCapsuleHovered || isThemePopoverPresented || chromeState.isPageFinderPresented
    }

    private func handleBottomZoneHover(_ hovering: Bool) {
        isBottomZoneHovered = hovering
        if hovering {
            revealBottomDock(scheduleHideAfter: false)
        } else {
            scheduleBottomDockAutoHide()
        }
    }

    private func handleBottomCapsuleHover(_ hovering: Bool) {
        isBottomCapsuleHovered = hovering
        if hovering {
            revealBottomDock(scheduleHideAfter: false)
        } else {
            scheduleBottomDockAutoHide()
        }
    }

    private func revealBottomDock(scheduleHideAfter: Bool) {
        autoHideTask?.cancel()
        autoHideTask = nil
        if !isBottomDockVisible {
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                isBottomDockVisible = true
            }
        }
        if scheduleHideAfter {
            scheduleBottomDockAutoHide()
        }
    }

    private func hideBottomDockForActiveReading() {
        guard !isHeadlessSnapshotProcess, !isAnyBottomDockGuardActive else { return }
        autoHideTask?.cancel()
        autoHideTask = nil
        if isBottomDockVisible {
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                isBottomDockVisible = false
            }
        }
    }

    private func scheduleBottomDockAutoHide() {
        autoHideTask?.cancel()
        autoHideTask = nil
        guard !isHeadlessSnapshotProcess, !isAnyBottomDockGuardActive else { return }
        autoHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.autoHideIdleDelayNanos)
            guard !Task.isCancelled, !isAnyBottomDockGuardActive else { return }
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                isBottomDockVisible = false
            }
        }
    }

    private func topCapsule(availableHeight: CGFloat) -> some View {
        capsule {
            HStack(spacing: 4) {
                capsuleButton(.homeHouse, title: "返回文档资料库", identifier: "document.immersive.home", systemImage: "house") {
                    store.openLibrary(section: .documents)
                }
                divider
                capsuleButton(.collapseDiagonalArrows, title: "退出沉浸模式", identifier: "document.immersive.exit") {
                    store.isReaderImmersive = false
                }
                divider
                MN4CustomPopoverButton(
                    palette: palette,
                    arrowEdge: .bottom,
                    minWidth: 210,
                    isDisabled: !hasDocument,
                    sections: {
                        [
                            MN4PopoverMenuSection(id: "docs", title: "已打开文档", items: store.openReaderDocuments.filter { !$0.isTrashed }.map { document in
                                MN4PopoverMenuItem(
                                    id: "imm.doc.\(document.id)",
                                    title: document.title,
                                    iconKind: .singleDocument,
                                    isSelected: store.activeDocument?.id == document.id
                                ) {
                                    store.selectReaderDocument(document.id)
                                }
                            }),
                            MN4PopoverMenuSection(id: "finder", title: "书页查找", items: ReaderDrawerTab.allCases.map { tab in
                                MN4PopoverMenuItem(
                                    id: "imm.tab.\(tab.rawValue)",
                                    title: tab.displayTitle,
                                    iconKind: .readerPageFinder
                                ) {
                                    store.activeDrawerTab = tab
                                    chromeState.isPageFinderPresented = true
                                }
                            })
                        ]
                    }
                ) {
                    menuGlyph(.singleDocument)
                }
                .accessibilityLabel("切换文档或查看书页")
                .accessibilityIdentifier("document.immersive.documents")
                .help("切换文档、目录、缩略图与书签")
                divider
                capsuleButton(.studySegmentMindMap, title: "加入学习集", identifier: "document.immersive.studySet") {
                    onAttachToStudySet()
                }
                divider
                capsuleButton(.search, title: "文档内查找", identifier: "document.immersive.search") {
                    isThemePopoverPresented = false
                    if let find = ReaderEngineBridgeRegistry.shared.showFindHandler {
                        find()
                    } else {
                        store.showToast("阅读器正在准备，请稍后重试文档内查找")
                    }
                }
                .contextMenu {
                    Button("书页查找") { chromeState.isPageFinderPresented = true }
                    Button("搜索全部文档与摘录") { store.isOmniSearchPresented = true }
                }
            }
        }
        .disabled(!hasDocument)
        .popover(isPresented: $chromeState.isPageFinderPresented, arrowEdge: .bottom) {
            ReaderSideDrawerView(store: store)
                .frame(height: min(540, max(280, availableHeight - 160)))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("document.immersive.navigation")
        .background {
            V16ChromeImmersiveBoundsMarker(identifier: "document.immersive.navigation")
                .allowsHitTesting(false)
        }
    }

    private var bottomCapsule: some View {
        capsule {
            HStack(spacing: 3) {
                if !isBottomCollapsed {
                    // Reference shapes: curved open book, upright nib and brain profile.
                    // Only the nib has a confirmed bundled PNG match; the two SF
                    // symbols match the observed shapes, not a decoded native binding.
                    modeButton(.reading, systemImage: "book", fallback: .studySegmentReader, title: "阅读模式")
                    modeButton(.writing, asset: "pentip", fallback: .inkPen, title: "书写与编辑模式")
                    modeButton(.recall, systemImage: "brain.head.profile", fallback: .excerptRecallMask, title: "回忆模式")
                    divider
                    switch mode {
                    case .reading:
                        themeButton
                        capsuleButton(.setAsTitle, title: "标题摘录", identifier: "document.immersive.titleLink", selected: false, systemImage: "text.bubble") {
                            session.pendingSelection = nil
                            store.readerToolMode = store.readerToolMode == .selectText ? .hand : .selectText
                        }
                        capsuleButton(.marqueeSelect, title: "框选摘录", identifier: "document.immersive.excerpt", selected: store.readerToolMode == .rectExcerpt) {
                            session.pendingSelection = nil
                            store.readerToolMode = store.readerToolMode == .rectExcerpt ? .hand : .rectExcerpt
                        }
                    case .writing:
                        writingToolsMenu
                        capsuleButton(.chevronLeft, title: "撤销", identifier: "document.immersive.undo", asset: "undo2") {
                            session.unifiedUndo(in: store)
                        }
                        .disabled(!session.canUnifiedUndo(in: store))
                        capsuleButton(.chevronRight, title: "重做", identifier: "document.immersive.redo", asset: "redo2") {
                            session.unifiedRedo(in: store)
                        }
                        .disabled(!session.canUnifiedRedo(in: store))
                    case .recall:
                        capsuleButton(.refresh, title: "重新遮挡已揭示的摘录", identifier: "document.immersive.recall.reset") {
                            session.revealedRecallExcerptIDs.removeAll()
                        }
                        themeButton
                    }
                }
                capsuleButton(.ellipsis, title: isBottomCollapsed ? "展开沉浸工具栏" : "收起沉浸工具栏", identifier: "document.immersive.tools.collapse") {
                    isThemePopoverPresented = false
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.segmentEase, reduceMotion: reduceMotion)) {
                        isBottomCollapsed.toggle()
                    }
                }
            }
        }
        .disabled(!hasDocument)
        .popover(isPresented: $isThemePopoverPresented, arrowEdge: .top) {
            ThemeAppearancePopoverView(store: store, initiallyExpanded: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("document.immersive.tools")
        .background {
            V16ChromeImmersiveBoundsMarker(identifier: "document.immersive.tools")
                .allowsHitTesting(false)
        }
    }

    private func modeButton(_ target: InteractionMode, asset: String? = nil, systemImage: String? = nil, fallback: MarginMN4IconKind, title: String) -> some View {
        capsuleButton(fallback, title: title, identifier: "document.immersive.mode.\(String(describing: target))", selected: mode == target, asset: asset, systemImage: systemImage) {
            session.pendingSelection = nil
            store.recallMaskEnabled = target == .recall
            session.isPenBoxPinnedVisible = target == .writing
            switch target {
            case .reading, .recall: store.readerToolMode = .hand
            case .writing: store.readerToolMode = .pen
            }
        }
    }

    private var themeButton: some View {
        Button {
            let themes = ThemePreset.canonicalPickerOrder
            let index = themes.firstIndex(of: store.theme) ?? 0
            store.theme = themes[(index + 1) % themes.count]
        } label: {
            Image(systemName: "circle.lefthalf.filled")
                .font(.system(size: 20, weight: .regular))
                .frame(width: 36, height: 34)
                .contentShape(Capsule())
        }
        .buttonStyle(MarginTactileButtonStyle(palette: palette, cornerRadius: 17))
        .accessibilityLabel("切换阅读主题")
        .accessibilityValue(store.theme.canonicalShortTitle)
        .accessibilityIdentifier("document.immersive.theme")
        .help("切换阅读主题；右键打开阅读设置")
        .contextMenu {
            ForEach(ThemePreset.canonicalPickerOrder, id: \.self) { theme in
                Toggle(theme.canonicalShortTitle, isOn: Binding(
                    get: { store.theme == theme },
                    set: { selected in if selected { store.theme = theme } }
                ))
            }
            Divider()
            Button("阅读设置…") { isThemePopoverPresented = true }
        }
    }

    private var writingToolsMenu: some View {
        MN4CustomPopoverButton(
            palette: palette,
            arrowEdge: .top,
            minWidth: 196,
            isDisabled: !hasDocument,
            sections: {
                [
                    MN4PopoverMenuSection(id: "tools", items: ReaderToolMode.allCases.filter { $0.supports(documentFormat: store.activeDocument?.format) }.map { tool in
                        MN4PopoverMenuItem(
                            id: "imm.tool.\(tool.rawValue)",
                            title: tool.displayTitle,
                            isSelected: store.readerToolMode == tool
                        ) {
                            session.pendingSelection = nil
                            store.readerToolMode = tool
                        }
                    }),
                    MN4PopoverMenuSection(id: "settings", items: [
                        MN4PopoverMenuItem(id: "imm.settings", title: "阅读设置…", iconKind: .colorPalette) {
                            isThemePopoverPresented = true
                        }
                    ])
                ]
            }
        ) {
            MN4ReaderVectorIcon(MN4ReaderVectorGlyphKind.forTool(store.readerToolMode), size: 20, isSelected: true)
                .frame(width: 36, height: 34)
        }
        .accessibilityLabel("选择摘录或手写工具")
        .accessibilityIdentifier("document.immersive.writing.tools")
    }

    private func capsuleButton(
        _ kind: MarginMN4IconKind,
        title: String,
        identifier: String,
        selected: Bool = false,
        asset: String? = nil,
        systemImage: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            glyph(kind, asset: asset, systemImage: systemImage)
                .frame(width: 36, height: 34)
                .contentShape(Capsule())
        }
        .buttonStyle(MarginTactileButtonStyle(palette: palette, isSelected: selected, cornerRadius: 17))
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "已选择" : "")
        .accessibilityIdentifier(identifier)
        .help(title)
    }

    private func menuGlyph(_ kind: MarginMN4IconKind) -> some View {
        HStack(spacing: 4) {
            MarginMN4Icon(kind, size: 19)
            MarginMN4Icon(.chevronDown, size: 8)
        }
        .frame(width: 44, height: 34)
    }

    @ViewBuilder
    private func glyph(_ kind: MarginMN4IconKind, asset: String?, systemImage: String?) -> some View {
        if let systemImage {
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .regular))
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
        } else {
            MarginMN4Icon(kind, size: 20)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(palette.primaryText.color.opacity(palette.isDark ? 0.28 : 0.22))
            .frame(width: 1.0, height: 18)
            .padding(.horizontal, 2)
            .accessibilityHidden(true)
    }

    private func capsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        MN4HeadlessCompactHUDHost(palette: palette) {
            content()
                .foregroundStyle(palette.primaryText.color)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(palette.cardElevatedBackground.color, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            palette.cardBorder.withOpacity(palette.isDark ? 0.90 : 0.85).color,
                            lineWidth: MarginTokens.Stroke.hairline
                        )
                )
                .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
        }
        .fixedSize()
        .workspaceArrowCursor()
    }
}

private struct V16ChromeImmersiveBoundsMarker: NSViewRepresentable {
    let identifier: String

    func makeNSView(context: Context) -> NSView {
        let view = PassiveView(frame: .zero)
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class PassiveView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// True pass-through AppKit pointer proximity tracker (`hitTest(_:) -> nil`) matching
/// Presentation mode's `PresentationPointerActivityOverlay`. Detects mouse entry,
/// movement, and exit in the bottom reveal zone without ever intercepting clicks,
/// scroll wheels, or text selection on the underlying document canvas.
@MainActor
struct V16ImmersiveBottomProximityTracker: NSViewRepresentable {
    let enabled: Bool
    let onHoverChanged: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.setAccessibilityElement(false)
        view.configure(enabled: enabled, onHoverChanged: onHoverChanged)
        return view
    }

    func updateNSView(_ view: NativeView, context: Context) {
        view.configure(enabled: enabled, onHoverChanged: onHoverChanged)
    }

    static func dismantleNSView(_ view: NativeView, coordinator: Void) {
        view.invalidate()
    }

    @MainActor
    final class NativeView: NSView {
        private var trackingEnabled = false
        private var onHoverChanged: (@MainActor (Bool) -> Void)?
        private var trackingArea: NSTrackingArea?
        private var isPointerInside = false

        override var isOpaque: Bool { false }
        override var acceptsFirstResponder: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(enabled: Bool, onHoverChanged: @escaping @MainActor (Bool) -> Void) {
            self.onHoverChanged = onHoverChanged
            let changed = trackingEnabled != enabled
            trackingEnabled = enabled
            if changed {
                updateTrackingAreas()
            }
        }

        func invalidate() {
            trackingEnabled = false
            onHoverChanged = nil
            isPointerInside = false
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
                options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            guard trackingEnabled else { return }
            if !isPointerInside {
                isPointerInside = true
                onHoverChanged?(true)
            }
        }

        override func mouseMoved(with event: NSEvent) {
            guard trackingEnabled else { return }
            let local = convert(event.locationInWindow, from: nil)
            let inside = bounds.contains(local)
            if inside != isPointerInside {
                isPointerInside = inside
                onHoverChanged?(inside)
            } else if inside {
                onHoverChanged?(true)
            }
        }

        override func mouseExited(with event: NSEvent) {
            guard trackingEnabled else { return }
            if isPointerInside {
                isPointerInside = false
                onHoverChanged?(false)
            }
        }
    }
}
