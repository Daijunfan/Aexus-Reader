import SwiftUI
import AppKit
import PDFKit
import MarginCore

// MARK: - Pen-Box Dock Edge

public enum MN4PenBoxDockEdge: String, CaseIterable, Sendable {
    case top
    case trailing
    case leading
    case bottom

    var displayTitle: String {
        switch self {
        case .top: return "顶部横向停靠"
        case .trailing: return "右侧竖向停靠"
        case .leading: return "左侧竖向停靠"
        case .bottom: return "底部横向停靠"
        }
    }

    var isVertical: Bool {
        self == .leading || self == .trailing
    }

    var popoverArrowEdge: Edge {
        switch self {
        case .top: return .bottom
        case .bottom: return .top
        case .leading: return .trailing
        case .trailing: return .leading
        }
    }
}

/// Production pen-box surfaces exposed for offscreen visual verification.
public enum ReaderPenBoxSnapshotSurface: String, CaseIterable, Sendable {
    case expanded
    case collapsed
    case palette
    case toolOptions = "tool-options"
    case readingOptions = "reading-options"
    case optionsOverview = "options-overview"
    case optionsBrush = "options-brush"
    case optionsRules = "options-rules"
    case optionsDock = "options-dock"
    case dockMenu = "dock-menu"
    case moreTools = "more-tools"
    case penWidth = "pen-width"
    case highlighterWidth = "highlighter-width"
}

// MARK: - Dockable Ink Pen-Box (`AnnotationToolbarCapsule`)
// V9 official MN4 handwriting references show a compact charcoal tool rail with light glyphs.
// The same controls reflow between horizontal and vertical docks; advanced excerpt tools,
// sixteen colors, fill styles, stroke widths and margin actions stay available in popovers.

public struct AnnotationToolbarCapsule: View {
    private enum VerticalPenBoxOptionsPage: Equatable {
        case overview, brush, tools, rules, dock

        var title: String {
            switch self {
            case .overview: return "笔盒设置"
            case .brush: return "颜色与笔刷"
            case .tools: return "标注与浏览工具"
            case .rules: return "摘录与阅读辅助"
            case .dock: return "停靠与磁吸"
            }
        }

        var preferredHeight: CGFloat {
            switch self {
            case .overview: return 236
            case .brush: return 444
            case .tools: return 320
            case .rules: return 480
            case .dock: return 220
            }
        }
    }

    @State private var verticalOptionsPage: VerticalPenBoxOptionsPage = .overview
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject public var session: ReaderAnnotationSessionController
    @ObservedObject private var undoManager: MarginUndoManager = .shared

    @AppStorage("mn4.readerPenBoxDockEdge") private var dockEdgeRaw: String = MN4PenBoxDockEdge.top.rawValue
    @State private var isCollapsedToMiniCapsule: Bool = false
    @State private var showPalettePopover: Bool = false
    @State private var showOptionsPopover: Bool = false
    @State private var showDockPopover: Bool = false
    @State private var showMoreToolsPopover: Bool = false
    @State private var showStrokeWidthPopover: Bool = false
    @State private var dragBaseOffset: CGSize = .zero
    @State private var measuredPenBoxSize: CGSize = .zero
    @GestureState private var liveDragDelta: CGSize = .zero
    @State private var snapCandidateEdge: MN4PenBoxDockEdge? = nil
    @State private var hoveredControlID: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var snapshotPresentation: ReaderPenBoxSnapshotSurface? = nil
    private var snapshotContainerSize = CGSize(width: 800, height: 600)

    public init(store: MarginWorkspaceStore, session: ReaderAnnotationSessionController) {
        self.store = store
        self.session = session
    }

    @MainActor
    public static func snapshotView(
        _ surface: ReaderPenBoxSnapshotSurface,
        store: MarginWorkspaceStore,
        session: ReaderAnnotationSessionController,
        containerSize: CGSize = CGSize(width: 800, height: 600)
    ) -> AnnotationToolbarCapsule {
        var view = AnnotationToolbarCapsule(store: store, session: session)
        view.snapshotPresentation = surface
        view.snapshotContainerSize = containerSize
        switch surface {
        case .toolOptions:
            view._verticalOptionsPage = State(initialValue: .tools)
        case .optionsBrush:
            view._verticalOptionsPage = State(initialValue: .brush)
        case .optionsRules:
            view._verticalOptionsPage = State(initialValue: .rules)
        case .optionsDock:
            view._verticalOptionsPage = State(initialValue: .dock)
        default:
            break
        }
        return view
    }

    private var palette: MarginThemePalette { store.palette }

    // Theme-adaptive floating ink palette tokens (adapts seamlessly across Light, Parchment, Green, Gray, Dark)
    private var penBoxSurfaceFill: Color { palette.cardElevatedBackground.color }
    private var penBoxBorderColor: Color { palette.cardBorder.color }
    private var penBoxPrimaryInk: Color { palette.primaryText.color }
    private var penBoxSecondaryInk: Color { palette.secondaryText.color }
    private var penBoxHoverFill: Color { palette.hoverFill.color }

    private var dockEdge: MN4PenBoxDockEdge {
        if let transientDock = ReaderSnapshotRenderingContext.penBoxDockOverride { return transientDock }
        if snapshotPresentation != nil { return .top }
        return MN4PenBoxDockEdge(rawValue: dockEdgeRaw) ?? .top
    }

    private var shouldShowPenBox: Bool {
        // Keep the toolbar toggle, keyboard close and this view on the same shared state.
        store.readerToolMode != .selectText || session.isPenBoxPinnedVisible
    }

    private var combinedDragOffset: CGSize {
        CGSize(
            width: dragBaseOffset.width + liveDragDelta.width,
            height: dragBaseOffset.height + liveDragDelta.height
        )
    }

    private var auxiliaryTools: [ReaderToolMode] {
        [.selectText, .rectExcerpt, .ocrBox, .shapeRect, .shapeArrow]
    }

    private var inkPrimaryTools: [ReaderToolMode] {
        [.pen, .highlighter, .eraser]
    }

    @ViewBuilder
    public var body: some View {
        if let surface = snapshotPresentation {
            switch surface {
            case .expanded:
                horizontalPenBox(in: snapshotContainerSize)
            case .collapsed:
                miniCollapsedPenBoxCapsule
            case .palette:
                mn4BrushAndSwatchPopover
            case .toolOptions, .optionsOverview, .optionsBrush, .optionsRules, .optionsDock:
                verticalPenOptionsPopover(in: snapshotContainerSize)
            case .readingOptions:
                mn4ExcerptAndOCRPopover
            case .dockMenu:
                dockOptionsPopover
            case .moreTools:
                moreToolsPopover
            case .penWidth:
                strokeWidthPopover(isHighlighter: false)
            case .highlighterWidth:
                strokeWidthPopover(isHighlighter: true)
            }
        } else {
            interactiveContent
        }
    }

    private var interactiveContent: some View {
        GeometryReader { geo in
            ZStack {
                if let candidate = snapCandidateEdge, liveDragDelta != .zero {
                    magneticSnapPreviewGuide(for: candidate, in: geo.size)
                        .allowsHitTesting(false)
                }

                if shouldShowPenBox {
                    dockedPenBoxContainer(in: geo.size)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else if session.isRunningBatchOCR {
                    batchOCRRunningMicroBadge
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: geo.size) { _, size in
                constrainCommittedPenBoxOffset(in: size)
            }
            .onChange(of: measuredPenBoxSize) { _, _ in
                constrainCommittedPenBoxOffset(in: geo.size)
            }
        }
        .onChange(of: shouldShowPenBox) { _, isVisible in
            if !isVisible {
                isCollapsedToMiniCapsule = false
                dismissPenBoxPopovers()
            }
        }
        .onChange(of: store.activeDocument?.id) { _, _ in
            dismissPenBoxPopovers()
            hoveredControlID = nil
        }
        .onDisappear {
            dismissPenBoxPopovers()
            hoveredControlID = nil
            snapCandidateEdge = nil
        }
    }

    private func togglePenBoxPopover(_ presentation: Binding<Bool>) {
        let shouldPresent = !presentation.wrappedValue
        dismissPenBoxPopovers()
        presentation.wrappedValue = shouldPresent
    }

    private func dismissPenBoxPopovers() {
        showPalettePopover = false
        showOptionsPopover = false
        showDockPopover = false
        showMoreToolsPopover = false
        showStrokeWidthPopover = false
        verticalOptionsPage = .overview
    }

    @ViewBuilder
    private func magneticSnapPreviewGuide(for edge: MN4PenBoxDockEdge, in containerSize: CGSize) -> some View {
        let pillFill = palette.accent.color.opacity(0.18)
        let pillStroke = palette.accent.color.opacity(0.65)
        switch edge {
        case .top:
            VStack {
                Capsule()
                    .fill(pillFill)
                    .overlay(Capsule().strokeBorder(pillStroke, lineWidth: MarginTokens.Stroke.hairline))
                    .frame(width: min(320, max(140, containerSize.width * 0.56)), height: 8)
                    .padding(.top, MarginTokens.Spacing.xs)
                Spacer()
            }
        case .bottom:
            VStack {
                Spacer()
                Capsule()
                    .fill(pillFill)
                    .overlay(Capsule().strokeBorder(pillStroke, lineWidth: MarginTokens.Stroke.hairline))
                    .frame(width: min(320, max(140, containerSize.width * 0.56)), height: 8)
                    .padding(.bottom, MarginTokens.Spacing.md)
            }
        case .leading:
            HStack {
                Capsule()
                    .fill(pillFill)
                    .overlay(Capsule().strokeBorder(pillStroke, lineWidth: MarginTokens.Stroke.hairline))
                    .frame(width: 8, height: min(260, max(120, containerSize.height * 0.44)))
                    .padding(.leading, MarginTokens.Spacing.xs)
                Spacer()
            }
        case .trailing:
            HStack {
                Spacer()
                Capsule()
                    .fill(pillFill)
                    .overlay(Capsule().strokeBorder(pillStroke, lineWidth: MarginTokens.Stroke.hairline))
                    .frame(width: 8, height: min(260, max(120, containerSize.height * 0.44)))
                    .padding(.trailing, MarginTokens.Spacing.xs)
            }
        }
    }

    private let penBoxCapsuleHeight: CGFloat = MarginTokens.floatingToolCapsuleHeight
    private let penBoxCornerRadius: CGFloat = MarginTokens.Radius.panel
    private var penBoxBottomClearance: CGFloat { store.activeDocument?.format == .epub ? 36 : 12 }

    private var penBoxMeasurement: some View {
        GeometryReader { geometry in
            Color.clear
                .onAppear { measuredPenBoxSize = geometry.size }
                .onChange(of: geometry.size) { _, size in measuredPenBoxSize = size }
                .allowsHitTesting(false)
        }
    }

    private func constrainedPenBoxOffset(_ proposed: CGSize, in containerSize: CGSize) -> CGSize {
        guard measuredPenBoxSize.width > 0, measuredPenBoxSize.height > 0 else { return proposed }
        return ReaderPenBoxPlacement.clampedOffset(
            proposed,
            anchor: resolveAnchorCenter(for: dockEdge, in: containerSize),
            toolbarSize: measuredPenBoxSize,
            containerSize: containerSize,
            inset: MarginTokens.Spacing.xs
        )
    }

    private func constrainCommittedPenBoxOffset(in containerSize: CGSize) {
        let constrained = constrainedPenBoxOffset(dragBaseOffset, in: containerSize)
        if constrained != dragBaseOffset { dragBaseOffset = constrained }
    }

    @ViewBuilder
    private func dockedPenBoxContainer(in containerSize: CGSize) -> some View {
        let bottomClearance = penBoxBottomClearance
        switch dockEdge {
        case .top:
            VStack(spacing: 0) {
                MN4HeadlessCompactHUDHost(palette: palette) {
                    Group {
                        if isCollapsedToMiniCapsule {
                            miniCollapsedPenBoxCapsule
                        } else {
                            horizontalPenBox(in: containerSize)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 5)
                }
                .background(penBoxMeasurement)
                .offset(constrainedPenBoxOffset(combinedDragOffset, in: containerSize))
                .padding(.top, MarginTokens.Spacing.xs)
                .padding(.horizontal, 12)
                Spacer(minLength: 0)
            }
        case .bottom:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                MN4HeadlessCompactHUDHost(palette: palette) {
                    Group {
                        if isCollapsedToMiniCapsule {
                            miniCollapsedPenBoxCapsule
                        } else {
                            horizontalPenBox(in: containerSize)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 5)
                }
                .background(penBoxMeasurement)
                .offset(constrainedPenBoxOffset(combinedDragOffset, in: containerSize))
                .padding(.bottom, bottomClearance)
                .padding(.horizontal, 12)
            }
        case .trailing:
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                MN4HeadlessCompactHUDHost(palette: palette) {
                    Group {
                        if isCollapsedToMiniCapsule {
                            miniCollapsedPenBoxCapsule
                        } else {
                            verticalPenBox(in: containerSize)
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 4)
                }
                .background(penBoxMeasurement)
                .offset(constrainedPenBoxOffset(combinedDragOffset, in: containerSize))
                .padding(.trailing, MarginTokens.Spacing.sm)
            }
            .frame(maxHeight: .infinity, alignment: .center)
        case .leading:
            HStack(spacing: 0) {
                MN4HeadlessCompactHUDHost(palette: palette) {
                    Group {
                        if isCollapsedToMiniCapsule {
                            miniCollapsedPenBoxCapsule
                        } else {
                            verticalPenBox(in: containerSize)
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 4)
                }
                .background(penBoxMeasurement)
                .offset(constrainedPenBoxOffset(combinedDragOffset, in: containerSize))
                .padding(.leading, MarginTokens.Spacing.sm)
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
    }

    private var miniCollapsedPenBoxCapsule: some View {
        let swatch = MarginTokens.swatch(store.activeColorIndex)
        return Button {
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.snappySpring, reduceMotion: reduceMotion)) {
                isCollapsedToMiniCapsule = false
            }
        } label: {
            HStack(spacing: 6) {
                MN4ReaderVectorIcon(
                    MN4ReaderVectorGlyphKind.forTool(store.readerToolMode),
                    size: 18,
                    lineWidth: 1.50
                )
                .foregroundStyle(penBoxPrimaryInk)

                Circle()
                    .fill(swatch.base.color)
                    .overlay(
                        Circle()
                            .strokeBorder(swatch.cardHeader.color, lineWidth: 1.0)
                    )
                    .frame(width: 9.5, height: 9.5)
            }
            .padding(.horizontal, 11)
            .frame(height: 36)
            .background(penBoxSurfaceShape)
            .contentShape(RoundedRectangle(cornerRadius: penBoxCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .help("展开悬浮摘录与手写笔盒（当前：\(store.readerToolMode.displayTitle)）")
    }

    private var batchOCRRunningMicroBadge: some View {
        VStack(spacing: 0) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(penBoxPrimaryInk)
                Text(session.batchOCRProgressText ?? "离线 OCR 识别中…")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(penBoxPrimaryInk)
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: 28)
            .background(penBoxSurfaceShape)
            .padding(.top, MarginTokens.Spacing.sm)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Compact Horizontal & Vertical Pen-Box Layouts

    private func horizontalPenBox(in containerSize: CGSize) -> some View {
        let maxCapsuleW = containerSize.width > 0 ? max(260, containerSize.width - 32) : 440
        return ViewThatFits(in: .horizontal) {
            horizontalPenBoxContent(in: containerSize, compact: false)
                .background(penBoxSurfaceShape)

            horizontalPenBoxContent(in: containerSize, compact: true)
                .background(penBoxSurfaceShape)

            ScrollView(.horizontal, showsIndicators: false) {
                horizontalPenBoxContent(in: containerSize, compact: true)
            }
            .frame(maxWidth: maxCapsuleW)
            .frame(height: penBoxCapsuleHeight)
            .background(penBoxSurfaceShape)
            .clipShape(RoundedRectangle(cornerRadius: penBoxCornerRadius, style: .continuous))
        }
        .mn4ReaderArrowCursor()
    }

    private func horizontalPenBoxContent(in containerSize: CGSize, compact: Bool) -> some View {
        HStack(spacing: compact ? 0.5 : 1.0) {
            gripAndDockMenuButton(in: containerSize)
            penBoxHairline(vertical: true)

            ForEach(inkPrimaryTools, id: \.self) { tool in
                penToolButton(tool, compact: compact)
            }
            penToolButton(.lassoExcerpt, compact: compact)
            penToolButton(.hand, compact: compact)
            moreToolsPopoverButton(compact: compact)

            penBoxHairline(vertical: true)

            if compact {
                strokeWidthPopoverButton(compact: true)
            } else {
                strokePresetDotsRow(vertical: false)
            }

            penBoxHairline(vertical: true)

            let swatchIndices = compact
                ? Array(MarginTokens.quickExcerptSwatchIndices.prefix(4))
                : Array(MarginTokens.quickExcerptSwatchIndices.prefix(5))
            ForEach(swatchIndices, id: \.self) { swatchIdx in
                inlineQuickSwatchDot(swatchIdx, compact: compact)
            }
            activeSwatchPopoverTrigger

            penBoxHairline(vertical: true)

            penBoxUndoButton
            penOptionsMenuTrigger
            if !compact {
                collapseToMiniCapsuleButton
            }
            closePenBoxButton
        }
        .padding(.horizontal, compact ? 5 : 7)
        .frame(height: penBoxCapsuleHeight)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func verticalPenBox(in containerSize: CGSize) -> some View {
        let availableHeight = max(penBoxCapsuleHeight, containerSize.height - 32)
        return ViewThatFits(in: .vertical) {
            verticalPenBoxControls(in: containerSize)
                .fixedSize(horizontal: false, vertical: true)
                .background(penBoxSurfaceShape)
                .clipShape(RoundedRectangle(cornerRadius: penBoxCornerRadius, style: .continuous))

            ScrollView(.vertical, showsIndicators: false) {
                verticalPenBoxControls(in: containerSize)
            }
            .frame(height: availableHeight)
            .background(penBoxSurfaceShape)
            .clipShape(RoundedRectangle(cornerRadius: penBoxCornerRadius, style: .continuous))
        }
        .frame(width: penBoxCapsuleHeight)
        .popover(isPresented: $showOptionsPopover, arrowEdge: dockEdge.popoverArrowEdge) {
            verticalPenOptionsPopover(in: containerSize)
        }
        .onChange(of: showOptionsPopover) { _, isVisible in
            if !isVisible { verticalOptionsPage = .overview }
        }
        .frame(maxHeight: availableHeight)
        .mn4ReaderArrowCursor()
    }

    private func verticalPenBoxControls(in containerSize: CGSize) -> some View {
        // Nine compact entries match the official docked rail; settings remain in the real popover.
        VStack(spacing: 1.5) {
            gripAndDockMenuButton(in: containerSize)
            penBoxHairline(vertical: false)

            ForEach(inkPrimaryTools, id: \.self) { tool in
                penToolButton(tool)
            }
            penToolButton(.lassoExcerpt)
            penToolButton(.hand)

            penBoxHairline(vertical: false)
            activeSwatchPopoverTrigger
            verticalPenOptionsButton
            closePenBoxButton
        }
        .padding(.vertical, MarginTokens.Spacing.sm)
        .frame(width: penBoxCapsuleHeight)
    }

    private var penBoxSurfaceShape: some View {
        RoundedRectangle(cornerRadius: penBoxCornerRadius, style: .continuous)
            .fill(penBoxSurfaceFill)
            .overlay(
                RoundedRectangle(cornerRadius: penBoxCornerRadius, style: .continuous)
                    .strokeBorder(penBoxBorderColor, lineWidth: MarginTokens.Stroke.hairline)
            )
            .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
    }

    private func penBoxHairline(vertical: Bool) -> some View {
        Rectangle()
            .fill(penBoxBorderColor)
            .frame(width: vertical ? MarginTokens.Stroke.hairline : 20,
                   height: vertical ? 20 : MarginTokens.Stroke.hairline)
            .padding(vertical ? .horizontal : .vertical, 1.5)
    }

    // MARK: - Pen-Box Controls & 4-Edge Magnetic Snap

    private func resolveAnchorCenter(for edge: MN4PenBoxDockEdge, in size: CGSize) -> CGPoint {
        let halfWidth = max(1, measuredPenBoxSize.width) * 0.5
        let halfHeight = max(1, measuredPenBoxSize.height) * 0.5
        switch edge {
        case .top:
            return CGPoint(x: size.width * 0.5, y: MarginTokens.Spacing.xs + halfHeight)
        case .bottom:
            return CGPoint(x: size.width * 0.5, y: size.height - penBoxBottomClearance - halfHeight)
        case .leading:
            return CGPoint(x: MarginTokens.Spacing.sm + halfWidth, y: size.height * 0.5)
        case .trailing:
            return CGPoint(x: size.width - MarginTokens.Spacing.sm - halfWidth, y: size.height * 0.5)
        }
    }

    private func detectMagneticEdge(at point: CGPoint, in size: CGSize) -> MN4PenBoxDockEdge? {
        guard size.width > 160, size.height > 160 else { return nil }
        let sideSnap: CGFloat = 78
        let topBottomSnap: CGFloat = 82
        if point.x <= sideSnap { return .leading }
        if point.x >= size.width - sideSnap { return .trailing }
        if point.y <= topBottomSnap { return .top }
        if point.y >= size.height - topBottomSnap { return .bottom }
        return nil
    }

    private func gripAndDockMenuButton(in containerSize: CGSize) -> some View {
        Button {
            if dockEdge.isVertical {
                dismissPenBoxPopovers()
                verticalOptionsPage = .dock
                showOptionsPopover = true
            } else {
                togglePenBoxPopover($showDockPopover)
            }
        } label: {
            MarginMN4Icon(.ellipsis, size: 15, lineWidth: 1.5)
                .rotationEffect(.degrees(dockEdge.isVertical ? 0 : 90))
                .foregroundStyle(penBoxSecondaryInk)
                .frame(width: dockEdge.isVertical ? 28 : 15, height: dockEdge.isVertical ? 18 : 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .popover(isPresented: $showDockPopover, arrowEdge: dockEdge.popoverArrowEdge) {
            dockOptionsPopover
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 3)
                .updating($liveDragDelta) { value, state, _ in
                    state = value.translation
                }
                .onChanged { value in
                    let base = resolveAnchorCenter(for: dockEdge, in: containerSize)
                    let cur = CGPoint(
                        x: base.x + dragBaseOffset.width + value.translation.width,
                        y: base.y + dragBaseOffset.height + value.translation.height
                    )
                    let detected = detectMagneticEdge(at: cur, in: containerSize)
                    if snapCandidateEdge != detected {
                        snapCandidateEdge = detected
                    }
                }
                .onEnded { value in
                    let base = resolveAnchorCenter(for: dockEdge, in: containerSize)
                    let finalPt = CGPoint(
                        x: base.x + dragBaseOffset.width + value.translation.width,
                        y: base.y + dragBaseOffset.height + value.translation.height
                    )
                    let snap = detectMagneticEdge(at: finalPt, in: containerSize)
                    snapCandidateEdge = nil
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.panelSpring, reduceMotion: reduceMotion)) {
                        if let snap {
                            dockEdgeRaw = snap.rawValue
                            dragBaseOffset = .zero
                        } else {
                            dragBaseOffset = constrainedPenBoxOffset(
                                CGSize(
                                    width: dragBaseOffset.width + value.translation.width,
                                    height: dragBaseOffset.height + value.translation.height
                                ),
                                in: containerSize
                            )
                        }
                    }
                }
        )
        .help("拖拽磁吸至顶/左/右/底部边缘，或点击切换停靠方向")
    }

    private var dockOptionsPopover: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
            Text("停靠与磁吸边缘")
                .font(MarginTokens.Typography.sectionHeader)
                .foregroundStyle(palette.secondaryText.color)
                .padding(MarginTokens.Spacing.xs)
            ForEach(MN4PenBoxDockEdge.allCases, id: \.rawValue) { edge in
                penBoxPopoverRow(edge.displayTitle, isSelected: dockEdge == edge) {
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.panelSpring, reduceMotion: reduceMotion)) {
                        dockEdgeRaw = edge.rawValue
                        dragBaseOffset = .zero
                    }
                    showDockPopover = false
                }
            }
            if dragBaseOffset != .zero {
                penBoxPopoverRow("居中复位笔盒坐标", icon: .mindMapFocusTarget) {
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.snappySpring, reduceMotion: reduceMotion)) {
                        dragBaseOffset = .zero
                    }
                    showDockPopover = false
                }
            }
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
            penBoxPopoverRow("收起为迷你胶囊", icon: .collapseDiagonalArrows) {
                withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.snappySpring, reduceMotion: reduceMotion)) {
                    isCollapsedToMiniCapsule = true
                }
                showDockPopover = false
            }
        }
        .padding(MarginTokens.Spacing.xs)
        .frame(width: 196)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .mn4ReaderArrowCursor()
    }

    private func penToolButton(_ tool: ReaderToolMode, compact: Bool = false) -> some View {
        let isActive = store.readerToolMode == tool
        let hoverID = "tool-\(tool.rawValue)"
        let isHovered = hoveredControlID == hoverID
        let activeSwatch = MarginTokens.swatch(store.activeColorIndex)
        let slotW: CGFloat = dockEdge.isVertical ? 30 : (compact ? 28 : 30)
        let slotH: CGFloat = 30

        return Button {
            activateAdditionalTool(tool)
        } label: {
            MN4ReaderVectorIcon(
                MN4ReaderVectorGlyphKind.forTool(tool),
                size: 19,
                lineWidth: 1.50,
                isSelected: isActive
            )
            .foregroundStyle(isActive ? penBoxPrimaryInk : penBoxSecondaryInk)
            .overlay(alignment: .bottomTrailing) {
                if tool == .pen || tool == .highlighter {
                    Circle()
                        .fill(activeSwatch.base.color)
                        .frame(width: 5, height: 5)
                        .overlay(Circle().strokeBorder(penBoxSurfaceFill, lineWidth: MarginTokens.Stroke.hairline))
                        .offset(x: 3, y: 2)
                }
            }
            .frame(width: slotW, height: slotH)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(isActive || isHovered ? penBoxHoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in hoveredControlID = h ? hoverID : (hoveredControlID == hoverID ? nil : hoveredControlID) }
        .mn4ReaderPointingHand()
        .accessibilityLabel(tool.displayTitle)
        .accessibilityValue(isActive ? "已选中" : "")
        .help(tool.displayTitle)
    }

    private func moreToolsPopoverButton(compact: Bool) -> some View {
        let activeAuxTool = auxiliaryTools.first(where: { $0 == store.readerToolMode })
        let isActive = activeAuxTool != nil || showMoreToolsPopover
        let hoverID = "more-tools-btn"
        let isHovered = hoveredControlID == hoverID
        let slotW: CGFloat = dockEdge.isVertical ? 30 : (compact ? 28 : 30)

        return Button {
            togglePenBoxPopover($showMoreToolsPopover)
        } label: {
            HStack(spacing: 1) {
                MN4ReaderVectorIcon(
                    MN4ReaderVectorGlyphKind.forTool(activeAuxTool ?? .rectExcerpt),
                    size: 16.0,
                    lineWidth: 1.58
                )
                MarginMN4Icon(.chevronDown, size: 8.0, lineWidth: 1.45)
                    .foregroundStyle(penBoxSecondaryInk)
            }
            .foregroundStyle(isActive ? penBoxPrimaryInk : penBoxSecondaryInk)
            .frame(width: slotW, height: 30)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(isActive || isHovered ? penBoxHoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in hoveredControlID = h ? hoverID : (hoveredControlID == hoverID ? nil : hoveredControlID) }
        .mn4ReaderPointingHand()
        .help(activeAuxTool.map { "更多标注工具（当前：\($0.displayTitle)）" } ?? "更多标注工具（自由套索 / 矩形框 / 箭头 / 抓手平移）")
        .popover(isPresented: $showMoreToolsPopover, arrowEdge: dockEdge.popoverArrowEdge) {
            moreToolsPopover
        }
    }

    private var moreToolsPopover: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
            Text("标注与浏览工具")
                .font(MarginTokens.Typography.sectionHeader)
                .foregroundStyle(palette.secondaryText.color)
                .padding(MarginTokens.Spacing.xs)
            if let document = store.activeDocument {
                ReaderInkLayerPicker(store: store, documentID: document.id)
                    .padding(.horizontal, MarginTokens.Spacing.xs)
            }
            penBoxPopoverRow("文本划选", icon: .textCursor, isSelected: store.readerToolMode == .selectText) {
                activateAdditionalTool(.selectText)
                showMoreToolsPopover = false
            }
            penBoxPopoverRow("矩形摘录", icon: .marqueeSelect, isSelected: store.readerToolMode == .rectExcerpt) {
                activateAdditionalTool(.rectExcerpt)
                showMoreToolsPopover = false
            }
            penBoxPopoverRow("文字识别摘录", icon: .excerptVisionOCR, isSelected: store.readerToolMode == .ocrBox) {
                activateAdditionalTool(.ocrBox)
                showMoreToolsPopover = false
            }
            penBoxPopoverRow("自由套索摘录", icon: .lassoSelect, isSelected: store.readerToolMode == .lassoExcerpt) {
                activateAdditionalTool(.lassoExcerpt)
                showMoreToolsPopover = false
            }
            penBoxPopoverRow("文本框批注", icon: .textCursor, isSelected: store.readerToolMode == .textbox) {
                activateAdditionalTool(.textbox)
                showMoreToolsPopover = false
            }
            penBoxPopoverRow("矩形标注框", icon: .shapeRect, isSelected: store.readerToolMode == .shapeRect) {
                activateAdditionalTool(.shapeRect)
                showMoreToolsPopover = false
            }
            penBoxPopoverRow("指示箭头", icon: .shapeArrow, isSelected: store.readerToolMode == .shapeArrow) {
                activateAdditionalTool(.shapeArrow)
                showMoreToolsPopover = false
            }
            penBoxPopoverRow("抓手平移页面", icon: .handPan, isSelected: store.readerToolMode == .hand) {
                activateAdditionalTool(.hand)
                showMoreToolsPopover = false
            }
            if store.activeDocument?.format == .pdf {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)
                let expansion = session.activeMarginExpansion
                penBoxPopoverRow("右侧批注留白 +160pt (⌃⇧E)", icon: .extendMargin, isSelected: expansion == .rightNoteMargin) {
                    session.activeMarginExpansion = (expansion == .rightNoteMargin) ? .none : .rightNoteMargin
                    showMoreToolsPopover = false
                }
                penBoxPopoverRow("双侧宽幅批注留白", icon: .extendMargin, isSelected: expansion == .wideBilateralMargin) {
                    session.activeMarginExpansion = (expansion == .wideBilateralMargin) ? .none : .wideBilateralMargin
                    showMoreToolsPopover = false
                }
            }
        }
        .padding(MarginTokens.Spacing.xs)
        .frame(width: 224)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .mn4ReaderArrowCursor()
    }

    private func strokeWidthPopoverButton(compact: Bool) -> some View {
        let isHighlighter = store.readerToolMode == .highlighter
        let presets = strokeWidthPresets(isHighlighter: isHighlighter)
        let currentWidth = isHighlighter ? session.highlighterLineWidth : session.strokeLineWidth
        let selectedPreset = selectedStrokeWidthPresetIndex(isHighlighter: isHighlighter)
        let currentDotSize: CGFloat = selectedPreset.map { presets[$0].dotSize } ?? 6.5
        let hoverID = "stroke-width-btn"
        let isHovered = hoveredControlID == hoverID

        return Button {
            togglePenBoxPopover($showStrokeWidthPopover)
        } label: {
            ZStack {
                Circle()
                    .fill(penBoxPrimaryInk)
                    .frame(width: currentDotSize, height: currentDotSize)
            }
            .frame(width: dockEdge.isVertical ? 30 : (compact ? 21 : 23), height: 28)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(showStrokeWidthPopover || isHovered ? penBoxHoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in hoveredControlID = h ? hoverID : (hoveredControlID == hoverID ? nil : hoveredControlID) }
        .mn4ReaderPointingHand()
        .help("笔触粗细：\(String(format: "%.1f", currentWidth))pt（点击切换 3 档线宽）")
        .popover(isPresented: $showStrokeWidthPopover, arrowEdge: dockEdge.popoverArrowEdge) {
            strokeWidthPopover(isHighlighter: isHighlighter)
        }
    }

    private func strokeWidthPopover(isHighlighter: Bool) -> some View {
        let presets = strokeWidthPresets(isHighlighter: isHighlighter)
        let selectedPreset = selectedStrokeWidthPresetIndex(isHighlighter: isHighlighter)
        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
            Text(isHighlighter ? "荧光笔粗细" : "钢笔线宽")
                .font(MarginTokens.Typography.sectionHeader)
                .foregroundStyle(palette.secondaryText.color)
                .padding(.horizontal, MarginTokens.Spacing.xs)
            HStack(spacing: MarginTokens.Spacing.xs) {
                ForEach(Array(presets.enumerated()), id: \.offset) { index, preset in
                    let selected = selectedPreset == index
                    Button {
                        if isHighlighter {
                            session.highlighterLineWidth = preset.value
                        } else {
                            session.strokeLineWidth = preset.value
                        }
                        showStrokeWidthPopover = false
                    } label: {
                        VStack(spacing: 4) {
                            Circle()
                                .fill(selected ? palette.accent.color : palette.primaryText.color.opacity(0.82))
                                .frame(width: preset.dotSize, height: preset.dotSize)
                                .frame(height: 12)
                            Text(preset.label)
                                .font(MarginTokens.Typography.caption.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? palette.accent.color : palette.secondaryText.color)
                        }
                        .frame(width: 52, height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(selected ? palette.selectionFill.color : palette.subtleSurface.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .strokeBorder(selected ? palette.accent.color.opacity(0.45) : Color.clear, lineWidth: MarginTokens.Stroke.hairline)
                        )
                    }
                    .buttonStyle(.plain)
                    .mn4ReaderPointingHand()
                }
            }
        }
        .padding(MarginTokens.Spacing.sm)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .mn4ReaderArrowCursor()
    }

    private func selectedStrokeWidthPresetIndex(isHighlighter: Bool) -> Int? {
        ReaderStrokeWidthSelection.selectedIndex(
            width: isHighlighter ? session.highlighterLineWidth : session.strokeLineWidth,
            presetWidths: strokeWidthPresets(isHighlighter: isHighlighter).map { $0.value },
            tolerance: isHighlighter ? 2.8 : 0.9
        )
    }

    private func strokeWidthPresets(isHighlighter: Bool) -> [(label: String, value: Double, dotSize: CGFloat)] {
        isHighlighter
            ? [("细荧光", 10.0, 4.5), ("中荧光", 16.0, 6.8), ("粗荧光", 24.0, 9.5)]
            : [("细笔", 1.5, 4.2), ("中笔", 3.0, 6.5), ("粗笔", 6.0, 9.2)]
    }

    private func inlineQuickSwatchDot(_ index: Int, compact: Bool = false) -> some View {
        let isSelected = store.activeColorIndex == index
        return Button {
            store.activeColorIndex = index
        } label: {
            MarginMN4SwatchDot(
                colorIndex: index,
                size: 14.5,
                isSelected: isSelected,
                onDarkSurface: true
            )
            .frame(width: dockEdge.isVertical ? 30 : (compact ? 17.5 : 18.5), height: dockEdge.isVertical ? 22 : 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .help(MarginTokens.swatch(index).name)
    }

    private var activeSwatchPopoverTrigger: some View {
        Button {
            togglePenBoxPopover($showPalettePopover)
        } label: {
            HStack(spacing: 2) {
                MarginMN4SwatchDot(
                    colorIndex: store.activeColorIndex,
                    size: 16,
                    isSelected: false,
                    onDarkSurface: true
                )
                MarginMN4Icon(.chevronDown, size: 8, lineWidth: 1.4)
                    .foregroundStyle(penBoxSecondaryInk)
            }
            .frame(width: 30, height: 30)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(showPalettePopover ? penBoxHoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .help("颜色与笔刷：16 色、填充样式和粗细")
        .popover(isPresented: $showPalettePopover, arrowEdge: dockEdge.popoverArrowEdge) {
            mn4BrushAndSwatchPopover
        }
    }

    private func penBoxPopoverRow(
        _ title: String,
        icon: MarginMN4IconKind? = nil,
        isSelected: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                if let icon { MarginMN4Icon(icon, size: 15, lineWidth: 1.5) }
                Text(title)
                    .font(MarginTokens.Typography.toolbarItem(selected: isSelected))
                Spacer(minLength: MarginTokens.Spacing.xs)
                if isSelected { MarginMN4Icon(.checkmark, size: 13, lineWidth: 1.55) }
            }
            .foregroundStyle(isSelected ? palette.accent.color : palette.primaryText.color)
            .padding(MarginTokens.Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(isSelected ? palette.selectionFill.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
    }

    private func activateAdditionalTool(_ tool: ReaderToolMode) {
        if tool == .selectText {
            session.setPenBoxVisible(true, in: store)
        } else {
            session.pendingSelection = nil
            ReaderAnnotationShortcutHotkeysView.clearAllWindowPDFSelections()
            ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
        }
        store.readerToolMode = tool
        dismissPenBoxPopovers()
    }

    @ViewBuilder
    private func strokePresetDotsRow(vertical: Bool) -> some View {
        let isHighlighter = store.readerToolMode == .highlighter
        let presets: [(label: String, value: Double, dotSize: CGFloat)] = isHighlighter
            ? [("细荧光", 10.0, 4.0), ("中荧光", 16.0, 6.5), ("粗荧光", 24.0, 9.5)]
            : [("细笔", 1.5, 3.8), ("中笔", 3.0, 6.2), ("粗笔", 6.0, 9.0)]
        let selectedPreset = selectedStrokeWidthPresetIndex(isHighlighter: isHighlighter)

        let content = ForEach(Array(presets.enumerated()), id: \.offset) { index, preset in
            let selected = selectedPreset == index
            Button {
                if isHighlighter {
                    session.highlighterLineWidth = preset.value
                } else {
                    session.strokeLineWidth = preset.value
                }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .fill(selected ? penBoxHoverFill : Color.clear)
                        .frame(width: vertical ? 26 : 18, height: vertical ? 19 : 26)
                    Circle()
                        .fill(selected ? penBoxPrimaryInk : penBoxSecondaryInk)
                        .frame(width: preset.dotSize, height: preset.dotSize)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mn4ReaderPointingHand()
            .help("\(preset.label) (\(String(format: "%.1f", preset.value))pt)")
        }

        if vertical {
            VStack(spacing: 1) { content }
        } else {
            HStack(spacing: 0.5) { content }
        }
    }

    private var penBoxUndoButton: some View {
        let canUndo = undoManager.canUndo(in: store)
        let isHovered = hoveredControlID == "undo-penbox"
        let actionLabel = undoManager.latestUndoActionName(in: store)
        return Button {
            guard canUndo else { return }
            session.unifiedUndo(in: store)
        } label: {
            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let stroke = StrokeStyle(lineWidth: 1.58, lineCap: .round, lineJoin: .round)
                var p = Path()
                p.move(to: CGPoint(x: w * 0.22, y: h * 0.42))
                p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.42))
                p.addArc(center: CGPoint(x: w * 0.58, y: h * 0.60), radius: h * 0.18, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                p.addLine(to: CGPoint(x: w * 0.34, y: h * 0.78))
                p.move(to: CGPoint(x: w * 0.38, y: h * 0.25))
                p.addLine(to: CGPoint(x: w * 0.20, y: h * 0.42))
                p.addLine(to: CGPoint(x: w * 0.38, y: h * 0.59))
                ctx.stroke(p, with: .foreground, style: stroke)
            }
            .frame(width: 16.5, height: 16.5)
            .foregroundStyle(canUndo ? penBoxPrimaryInk : penBoxSecondaryInk.opacity(0.38))
            .frame(width: dockEdge.isVertical ? 30 : 25, height: 30)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill((canUndo && isHovered) ? penBoxHoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canUndo)
        .onHover { h in hoveredControlID = h ? "undo-penbox" : (hoveredControlID == "undo-penbox" ? nil : hoveredControlID) }
        .mn4ReaderPointingHand(enabled: canUndo)
        .help(canUndo ? "撤销：\(actionLabel ?? "上一步笔迹或摘录") (⌘Z)" : "暂无可撤销的手写或摘录操作")
    }

    private var collapseToMiniCapsuleButton: some View {
        let isHovered = hoveredControlID == "collapse-penbox"
        return Button {
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.snappySpring, reduceMotion: reduceMotion)) {
                isCollapsedToMiniCapsule = true
                showPalettePopover = false
                showOptionsPopover = false
                showDockPopover = false
                showMoreToolsPopover = false
                showStrokeWidthPopover = false
            }
        } label: {
            MarginMN4Icon(.collapseDiagonalArrows, size: 15.5, lineWidth: 1.50)
                .foregroundStyle(penBoxSecondaryInk)
                .frame(width: dockEdge.isVertical ? 30 : 24, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(isHovered ? penBoxHoverFill : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { h in hoveredControlID = h ? "collapse-penbox" : (hoveredControlID == "collapse-penbox" ? nil : hoveredControlID) }
        .mn4ReaderPointingHand()
        .help("收起为迷你笔盒胶囊（保留当前画笔工具）")
    }

    private var verticalPenOptionsButton: some View {
        let isActive = showOptionsPopover || auxiliaryTools.contains(store.readerToolMode)
            || session.isRunningBatchOCR || store.recallMaskEnabled
        return Button {
            verticalOptionsPage = .overview
            togglePenBoxPopover($showOptionsPopover)
        } label: {
            MarginMN4Icon(.ellipsis, size: 18, lineWidth: 1.50)
                .foregroundStyle(penBoxPrimaryInk)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(isActive ? penBoxHoverFill : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .help("笔盒设置：笔刷、标注工具、停靠与摘录规则")
        .accessibilityLabel("更多笔盒设置")
        .accessibilityValue(showOptionsPopover ? "已展开" : "已收起")
    }

    private func verticalPenOptionsPopover(in containerSize: CGSize) -> some View {
        let maximumHeight = max(160, containerSize.height - 48)
        return VStack(spacing: 0) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                if verticalOptionsPage != .overview {
                    Button {
                        verticalOptionsPage = .overview
                    } label: {
                        MarginMN4Icon(.chevronLeft, size: 14)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("返回笔盒设置")
                    .accessibilityLabel("返回笔盒设置")
                }
                Text(verticalOptionsPage.title)
                    .font(MarginTokens.Typography.toolbarItem(selected: true))
                Spacer(minLength: MarginTokens.Spacing.xs)
                Button {
                    showOptionsPopover = false
                } label: {
                    MarginMN4Icon(.closeCross, size: 13)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("关闭设置")
                .accessibilityLabel("关闭笔盒设置")
            }
            .foregroundStyle(palette.primaryText.color)
            .padding(.horizontal, MarginTokens.Spacing.xs)
            .frame(height: 36)

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)

            ScrollView(.vertical, showsIndicators: false) {
                Group {
                    switch verticalOptionsPage {
                    case .overview: verticalPenOptionsOverview
                    case .brush: mn4BrushAndSwatchPopover
                    case .tools: verticalPenToolOptions
                    case .rules: mn4ExcerptAndOCRPopover
                    case .dock: verticalPenDockOptions
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 278, height: min(maximumHeight, verticalOptionsPage.preferredHeight))
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .onExitCommand {
            if verticalOptionsPage == .overview {
                showOptionsPopover = false
            } else {
                verticalOptionsPage = .overview
            }
        }
    }

    private var verticalPenOptionsOverview: some View {
        let canUndo = undoManager.canUndo(in: store)
        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
            penBoxPopoverRow("颜色、粗细与填充样式", icon: .inkPen) {
                verticalOptionsPage = .brush
            }
            penBoxPopoverRow("标注与浏览工具", icon: .marqueeSelect) {
                verticalOptionsPage = .tools
            }
            if let document = store.activeDocument {
                ReaderInkLayerPicker(store: store, documentID: document.id)
                    .padding(.horizontal, MarginTokens.Spacing.xs)
            }
            penBoxPopoverRow("摘录联动与离线 OCR", icon: .excerptVisionOCR) {
                verticalOptionsPage = .rules
            }
            penBoxPopoverRow("停靠与磁吸边缘", icon: .mindMapFocusTarget) {
                verticalOptionsPage = .dock
            }
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
            penBoxPopoverRow("撤销上一步笔迹或摘录") {
                guard session.canUnifiedUndo(in: store) else { return }
                session.unifiedUndo(in: store)
                showOptionsPopover = false
            }
            .disabled(!canUndo)
            .opacity(canUndo ? 1 : 0.45)
            penBoxPopoverRow("收起为迷你笔盒", icon: .collapseDiagonalArrows) {
                withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.snappySpring, reduceMotion: reduceMotion)) {
                    isCollapsedToMiniCapsule = true
                    dismissPenBoxPopovers()
                }
            }
        }
        .padding(MarginTokens.Spacing.xs)
    }

    private var verticalPenToolOptions: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
            ForEach(auxiliaryTools, id: \.self) { tool in
                penBoxPopoverRow(tool.displayTitle, isSelected: store.readerToolMode == tool) {
                    activateAdditionalTool(tool)
                }
            }
            if store.activeDocument?.format == .pdf {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)
                let expansion = session.activeMarginExpansion
                penBoxPopoverRow("右侧批注留白 +160pt (⌃⇧E)", icon: .extendMargin, isSelected: expansion == .rightNoteMargin) {
                    session.activeMarginExpansion = expansion == .rightNoteMargin ? .none : .rightNoteMargin
                    showOptionsPopover = false
                }
                penBoxPopoverRow("双侧宽幅批注留白", icon: .extendMargin, isSelected: expansion == .wideBilateralMargin) {
                    session.activeMarginExpansion = expansion == .wideBilateralMargin ? .none : .wideBilateralMargin
                    showOptionsPopover = false
                }
            }
        }
        .padding(MarginTokens.Spacing.xs)
    }

    private var verticalPenDockOptions: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
            ForEach(MN4PenBoxDockEdge.allCases, id: \.rawValue) { edge in
                penBoxPopoverRow(edge.displayTitle, isSelected: dockEdge == edge) {
                    showOptionsPopover = false
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.panelSpring, reduceMotion: reduceMotion)) {
                        dockEdgeRaw = edge.rawValue
                        dragBaseOffset = .zero
                    }
                }
            }
            if dragBaseOffset != .zero {
                penBoxPopoverRow("居中复位笔盒坐标", icon: .mindMapFocusTarget) {
                    showOptionsPopover = false
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.panelSpring, reduceMotion: reduceMotion)) {
                        dragBaseOffset = .zero
                    }
                }
            }
        }
        .padding(MarginTokens.Spacing.xs)
    }

    private var penOptionsMenuTrigger: some View {
        let hasBadge = session.isRunningBatchOCR || store.recallMaskEnabled
        let _ = undoManager.undoStacks.count

        return Button {
            togglePenBoxPopover($showOptionsPopover)
        } label: {
            MarginMN4Icon(.ellipsis, size: 18, lineWidth: 1.50)
                .foregroundStyle(penBoxPrimaryInk)
                .frame(width: dockEdge.isVertical ? 30 : 25, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(showOptionsPopover || hasBadge ? penBoxHoverFill : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .help("摘录规则、回忆遮罩与离线 Vision OCR")
        .popover(isPresented: $showOptionsPopover, arrowEdge: dockEdge.popoverArrowEdge) {
            mn4ExcerptAndOCRPopover
        }
    }

    private var closePenBoxButton: some View {
        let isHovered = hoveredControlID == "close-penbox"
        return Button {
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                session.setPenBoxVisible(false, in: store)
                isCollapsedToMiniCapsule = false
                dismissPenBoxPopovers()
            }
        } label: {
            MarginMN4Icon(.closeCross, size: 14, lineWidth: 1.50)
                .foregroundStyle(penBoxSecondaryInk)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(isHovered ? penBoxHoverFill : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { h in hoveredControlID = h ? "close-penbox" : (hoveredControlID == "close-penbox" ? nil : hoveredControlID) }
        .mn4ReaderPointingHand()
        .help("关闭笔盒并返回文本划选模式 (Esc)")
    }

    // MARK: - 1:1 MN4 16-Color Swatch, 3 Fill Styles & Brush Popover (Zero System Form Chrome)

    private var mn4BrushAndSwatchPopover: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            HStack {
                Text("标注颜色")
                    .font(MarginTokens.Typography.toolbarItem(selected: true))
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                Text(MarginTokens.swatch(store.activeColorIndex).name)
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(palette.accent.color)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(25), spacing: MarginTokens.Spacing.xs), count: 8), spacing: MarginTokens.Spacing.sm) {
                ForEach(MarginTokens.highlightPalette) { swatch in
                    Button {
                        store.activeColorIndex = swatch.index
                    } label: {
                        MarginMN4SwatchDot(
                            colorIndex: swatch.index,
                            size: 20,
                            isSelected: store.activeColorIndex == swatch.index,
                            onDarkSurface: palette.isDark
                        )
                        .frame(width: 25, height: 25)
                    }
                    .buttonStyle(.plain)
                    .mn4ReaderPointingHand()
                    .help(swatch.name)
                }
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                Text("填充样式")
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(palette.secondaryText.color)

                HStack(spacing: MarginTokens.Spacing.xs) {
                    ForEach(MN4ExcerptFillStyle.allCases, id: \.rawValue) { style in
                        let selected = session.excerptFillStyle == style
                        Button {
                            session.excerptFillStyle = style
                        } label: {
                            HStack(spacing: MarginTokens.Spacing.xxs) {
                                MN4ReaderVectorIcon(MN4ReaderVectorGlyphKind.forFillStyle(style), size: 14, lineWidth: 1.38)
                                Text(style.displayTitle)
                                    .font(MarginTokens.Typography.toolbarItem(selected: selected))
                            }
                            .foregroundStyle(selected ? palette.accent.color : palette.primaryText.color)
                            .frame(maxWidth: .infinity)
                            .frame(height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .fill(selected ? palette.selectionFill.color : palette.subtleSurface.color)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .strokeBorder(selected ? palette.accent.color.opacity(0.6) : Color.clear, lineWidth: MarginTokens.Stroke.hairline)
                            )
                        }
                        .buttonStyle(.plain)
                        .mn4ReaderPointingHand()
                    }
                }
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)

            mn4SliderSection(
                title: "钢笔线宽",
                valueText: String(format: "%.1f pt", session.strokeLineWidth),
                value: $session.strokeLineWidth,
                range: 1.0...12.0,
                step: 0.5
            )

            mn4SliderSection(
                title: "荧光笔宽",
                valueText: String(format: "%.0f pt", session.highlighterLineWidth),
                value: $session.highlighterLineWidth,
                range: 8.0...28.0,
                step: 1.0
            )

            mn4SliderSection(
                title: "笔迹不透明度",
                valueText: String(format: "%.0f%%", session.strokeOpacity * 100),
                value: $session.strokeOpacity,
                range: 0.25...1.0,
                step: 0.05
            )
        }
        .padding(MarginTokens.Spacing.xl)
        .frame(width: 278)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .mn4ReaderArrowCursor()
    }

    private func mn4SliderSection(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
            HStack {
                Text(title)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
                Spacer()
                Text(valueText)
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.mutedText.color)
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
                .tint(palette.accent.color)
        }
    }

    // MARK: - 1:1 MN4 Excerpt Rules & Offline Vision OCR Popover (Custom Switches & Flat Buttons)

    private var mn4ExcerptAndOCRPopover: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
            Text(store.isDocumentReaderVisible ? "高亮与阅读辅助" : "摘录联动与阅读辅助")
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)

            VStack(spacing: MarginTokens.Spacing.xxs / 2) {
                if !store.isDocumentReaderVisible {
                    mn4SwitchRow(
                        title: "新摘录自动加入脑图",
                        icon: .mindMapTree,
                        isOn: store.activeStudySet?.autoAddToMindMap ?? false
                    ) {
                        store.updateActiveStudySet { $0.autoAddToMindMap.toggle() }
                    }
                    .disabled(store.activeStudySet == nil)

                    mn4SwitchRow(
                        title: "挂为焦点卡片的子节点",
                        icon: .mindMapAddChild,
                        isOn: store.activeStudySet?.autoInsertAsChild ?? false
                    ) {
                        store.updateActiveStudySet { $0.autoInsertAsChild.toggle() }
                    }
                    .disabled(store.activeStudySet == nil)

                    mn4SwitchRow(
                        title: "框选自动执行离线 OCR",
                        icon: .excerptVisionOCR,
                        isOn: store.activeStudySet?.autoOCR ?? false
                    ) {
                        store.updateActiveStudySet { $0.autoOCR.toggle() }
                    }
                    .disabled(store.activeStudySet == nil)
                }

                mn4SwitchRow(
                    title: store.isDocumentReaderVisible ? "连续框选保存摘录" : "连续框选自动加入脑图",
                    icon: .excerptCreateCard,
                    isOn: session.continuousExcerptMode
                ) {
                    session.continuousExcerptMode.toggle()
                }

                mn4SwitchRow(
                    title: "自动横向贴合版心行宽",
                    icon: .marqueeSelect,
                    isOn: session.autoHorizontalExpandRect
                ) {
                    session.autoHorizontalExpandRect.toggle()
                }

                if !store.isDocumentReaderVisible {
                    mn4SwitchRow(
                        title: "手写笔迹绑定焦点卡片",
                        icon: .mindMapCrossLinkArc,
                        isOn: session.bindInkToFocusedCard
                    ) {
                        session.bindInkToFocusedCard.toggle()
                    }
                }

                mn4SwitchRow(
                    title: MarginMN4Strings.ExcerptBar.recallMaskOnDoc,
                    icon: .excerptRecallMask,
                    isOn: store.recallMaskEnabled
                ) {
                    store.recallMaskEnabled.toggle()
                    if !store.recallMaskEnabled {
                        session.revealedRecallExcerptIDs.removeAll()
                    }
                }
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                penBoxPopoverRow("拖动页面", icon: .handPan, isSelected: store.readerToolMode == .hand) {
                    activateAdditionalTool(.hand)
                }
                penBoxPopoverRow("矩形批注框", icon: .shapeRect, isSelected: store.readerToolMode == .shapeRect) {
                    activateAdditionalTool(.shapeRect)
                }
                penBoxPopoverRow("指示箭头", icon: .shapeArrow, isSelected: store.readerToolMode == .shapeArrow) {
                    activateAdditionalTool(.shapeArrow)
                }
            }
            .disabled(store.activeDocument == nil)

            offlineOCRSection
        }
        .padding(MarginTokens.Spacing.lg)
        .frame(width: 268)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private var offlineOCRSection: some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
            HStack {
                MarginMN4Icon(.excerptVisionOCR, size: 14)
                    .foregroundStyle(palette.accent.color)
                Text("Apple Vision 离线全文 OCR")
                    .font(MarginTokens.Typography.toolbarItem(selected: true))
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                if let prog = session.batchOCRProgressText {
                    Text(prog)
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(palette.accent.color)
                }
            }

            HStack(spacing: MarginTokens.Spacing.sm) {
                mn4ActionPillButton(
                    title: "识别当前页 (P.\(store.activePageIndex + 1))",
                    primary: true,
                    disabled: session.isRunningBatchOCR || store.activeDocument == nil
                ) {
                    showOptionsPopover = false
                    showDockPopover = false
                    runDocumentOCR(currentPageOnly: true)
                }

                mn4ActionPillButton(
                    title: "识别整本书",
                    primary: false,
                    disabled: session.isRunningBatchOCR || store.activeDocument == nil
                ) {
                    showOptionsPopover = false
                    showDockPopover = false
                    runDocumentOCR(currentPageOnly: false)
                }
            }
        }
    }

    private func mn4SwitchRow(
        title: String,
        icon: MarginMN4IconKind,
        isOn: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(icon, size: 14)
                    .foregroundStyle(isOn ? palette.accent.color : palette.secondaryText.color)
                    .frame(width: 16)

                Text(title)
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(1)

                Spacer(minLength: 6)

                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule(style: .continuous)
                        .fill(isOn ? palette.accent.color : palette.divider.color)
                        .frame(width: 28, height: 16)
                    Circle()
                        .fill(palette.segmentedActiveThumb.color)
                        .frame(width: 12.5, height: 12.5)
                        .padding(.horizontal, 1.75)
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.xs)
            .frame(height: 27)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
    }

    private func mn4ActionPillButton(
        title: String,
        primary: Bool,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(MarginTokens.Typography.subbarTitle)
                .foregroundStyle(primary ? palette.onAccentForeground.color : palette.primaryText.color)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(primary ? palette.accent.color : palette.selectionFill.color.opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .strokeBorder(primary ? Color.clear : palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                )
                .opacity(disabled ? 0.45 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .mn4ReaderPointingHand(enabled: !disabled)
    }

    private func runDocumentOCR(currentPageOnly: Bool) {
        guard !session.isRunningBatchOCR, let doc = store.activeDocument else { return }
        session.isRunningBatchOCR = true
        let pageIdx = store.activePageIndex
        let range: ClosedRange<Int>? = currentPageOnly ? (pageIdx...pageIdx) : nil
        session.batchOCRProgressText = currentPageOnly ? "OCR P.\(pageIdx + 1)…" : "OCR 0/\(doc.pageCount)"

        let db = store.database
        let docID = doc.id
        let docTitle = doc.title
        let filePath = doc.filePath

        Task {
            do {
                let results = try await VisionOCREngine.recognizeDocument(
                    filePath: filePath,
                    documentID: docID,
                    documentTitle: docTitle,
                    pageRange: range,
                    database: db,
                    accurate: true
                ) { done, total in
                    Task { @MainActor in
                        session.batchOCRProgressText = "\(done)/\(total)"
                    }
                }
                await MainActor.run {
                    session.isRunningBatchOCR = false
                    session.batchOCRProgressText = nil
                    let totalChars = results.reduce(0) { $0 + $1.fullText.count }
                    if currentPageOnly, let first = results.first, !first.fullText.isEmpty {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(first.fullText, forType: .string)
                        store.showToast("当前页离线 OCR 完成（\(totalChars) 字，已写入索引并复制）")
                    } else {
                        store.showToast("离线 OCR 索引完成：共 \(results.count) 页 / \(totalChars) 字")
                    }
                }
            } catch {
                await MainActor.run {
                    session.isRunningBatchOCR = false
                    session.batchOCRProgressText = nil
                    store.showToast("离线 OCR 失败：\(error.localizedDescription)")
                }
            }
        }
    }
}
