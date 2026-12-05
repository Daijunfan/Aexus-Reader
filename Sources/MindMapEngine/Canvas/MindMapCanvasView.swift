import SwiftUI
import AppKit
import MarginCore

// MARK: - Facade Bridge Auto-Registrar (`MindMapCanvasBootstrap`)

@MainActor
public enum MindMapCanvasBootstrap {
    private static var didRegister = false

    public static func register() {
        guard !didRegister else { return }
        didRegister = true
        MindMapEngineBridgeRegistry.shared.makeCanvasView = { store in
            AnyView(MindMapCanvasView(store: store))
        }
    }
}

// MARK: - Unified AppKit Pointing Hand Cursor Modifier (`MindMapCanvasView` Local)

private struct MN4CanvasPointingHandModifier: ViewModifier {
    let isEnabled: Bool
    @Environment(\.isEnabled) private var envIsEnabled

    private var effectiveEnabled: Bool {
        isEnabled && envIsEnabled
    }

    func body(content: Content) -> some View {
        content.mn4AppKitCursorShield(.pointingHand, enabled: effectiveEnabled, priority: 10)
    }
}

private extension View {
    func mn4CanvasPointingHand(_ isEnabled: Bool = true) -> some View {
        modifier(MN4CanvasPointingHandModifier(isEnabled: isEnabled))
    }
}

// MARK: - Official MarginNote 4 1.50pt Monochrome Round-Cap Vector HUD Glyphs (`MN4CanvasHUDVectorGlyph`)

private enum MN4CanvasHUDVectorKind: Sendable {
    case addChildOfficial
    case addSiblingOfficial
    case collapseBoxMinus
    case expandBoxPlus
    case plusSquare
    case fitExpandCorners
    case minimapRadar
    case groupUnderParent
    case expandSubtree
    case collapseSubtree
    case inspectorSidebarRight
}

private struct MN4CanvasHUDVectorGlyph: View {
    let kind: MN4CanvasHUDVectorKind
    var size: CGFloat = 16.0
    var lineWidth: CGFloat = 1.50

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            switch kind {
            case .addChildOfficial:
                // 1:1 Official `addchild50@2x.png`: left parent node + horizontal stem + right `+` child node
                let parent = CGRect(x: w * 0.07, y: h * 0.34, width: w * 0.30, height: h * 0.32)
                let child = CGRect(x: w * 0.50, y: h * 0.22, width: w * 0.43, height: h * 0.56)
                ctx.stroke(Path(roundedRect: parent, cornerRadius: 2.0), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: child, cornerRadius: 2.3), with: .foreground, style: stroke)
                var stemAndPlus = Path()
                stemAndPlus.move(to: CGPoint(x: parent.maxX, y: h * 0.50))
                stemAndPlus.addLine(to: CGPoint(x: child.minX, y: h * 0.50))
                let cx = child.midX
                let cy = child.midY
                let arm = w * 0.095
                stemAndPlus.move(to: CGPoint(x: cx - arm, y: cy))
                stemAndPlus.addLine(to: CGPoint(x: cx + arm, y: cy))
                stemAndPlus.move(to: CGPoint(x: cx, y: cy - arm))
                stemAndPlus.addLine(to: CGPoint(x: cx, y: cy + arm))
                ctx.stroke(stemAndPlus, with: .foreground, style: stroke)

            case .addSiblingOfficial:
                // 1:1 Official `addsibling50@2x.png`: top sibling node + vertical stem + bottom `+` sibling node
                let topNode = CGRect(x: w * 0.18, y: h * 0.11, width: w * 0.64, height: h * 0.26)
                let botNode = CGRect(x: w * 0.18, y: h * 0.50, width: w * 0.64, height: h * 0.38)
                ctx.stroke(Path(roundedRect: topNode, cornerRadius: 2.0), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: botNode, cornerRadius: 2.3), with: .foreground, style: stroke)
                var stemAndPlus = Path()
                stemAndPlus.move(to: CGPoint(x: w * 0.50, y: topNode.maxY))
                stemAndPlus.addLine(to: CGPoint(x: w * 0.50, y: botNode.minY))
                let cx = botNode.midX
                let cy = botNode.midY
                let arm = w * 0.095
                stemAndPlus.move(to: CGPoint(x: cx - arm, y: cy))
                stemAndPlus.addLine(to: CGPoint(x: cx + arm, y: cy))
                stemAndPlus.move(to: CGPoint(x: cx, y: cy - arm))
                stemAndPlus.addLine(to: CGPoint(x: cx, y: cy + arm))
                ctx.stroke(stemAndPlus, with: .foreground, style: stroke)

            case .collapseBoxMinus:
                // 1:1 Official `collapse50@2x.png`: rounded square frame with centered `-`
                let box = CGRect(x: w * 0.13, y: h * 0.13, width: w * 0.74, height: h * 0.74)
                ctx.stroke(Path(roundedRect: box, cornerRadius: 2.8), with: .foreground, style: stroke)
                var minus = Path()
                minus.move(to: CGPoint(x: w * 0.31, y: h * 0.50))
                minus.addLine(to: CGPoint(x: w * 0.69, y: h * 0.50))
                ctx.stroke(minus, with: .foreground, style: stroke)

            case .expandBoxPlus:
                // 1:1 Official `expand50@2x.png`: rounded square frame with centered `+`
                let box = CGRect(x: w * 0.13, y: h * 0.13, width: w * 0.74, height: h * 0.74)
                ctx.stroke(Path(roundedRect: box, cornerRadius: 2.8), with: .foreground, style: stroke)
                var plus = Path()
                let arm = w * 0.19
                plus.move(to: CGPoint(x: w * 0.50 - arm, y: h * 0.50))
                plus.addLine(to: CGPoint(x: w * 0.50 + arm, y: h * 0.50))
                plus.move(to: CGPoint(x: w * 0.50, y: h * 0.50 - arm))
                plus.addLine(to: CGPoint(x: w * 0.50, y: h * 0.50 + arm))
                ctx.stroke(plus, with: .foreground, style: stroke)

            case .plusSquare:
                let rect = CGRect(x: w * 0.13, y: h * 0.13, width: w * 0.74, height: h * 0.74)
                ctx.stroke(Path(roundedRect: rect, cornerRadius: 2.3), with: .foreground, style: stroke)
                var p = Path()
                let arm = w * 0.18
                p.move(to: CGPoint(x: w * 0.50 - arm, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.50 + arm, y: h * 0.50))
                p.move(to: CGPoint(x: w * 0.50, y: h * 0.50 - arm))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.50 + arm))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .fitExpandCorners, .expandSubtree:
                var p = Path()
                let m = w * 0.16
                let arm = w * 0.24
                // Top-left outward arrow
                p.move(to: CGPoint(x: m + arm, y: m))
                p.addLine(to: CGPoint(x: m, y: m))
                p.addLine(to: CGPoint(x: m, y: m + arm))
                p.move(to: CGPoint(x: m, y: m))
                p.addLine(to: CGPoint(x: w * 0.42, y: h * 0.42))
                // Bottom-right outward arrow
                p.move(to: CGPoint(x: w - m - arm, y: h - m))
                p.addLine(to: CGPoint(x: w - m, y: h - m))
                p.addLine(to: CGPoint(x: w - m, y: h - m - arm))
                p.move(to: CGPoint(x: w - m, y: h - m))
                p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.58))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .collapseSubtree:
                var p = Path()
                let arm = w * 0.22
                // Top-left inward arrow toward center
                p.move(to: CGPoint(x: w * 0.15, y: h * 0.15))
                p.addLine(to: CGPoint(x: w * 0.43, y: h * 0.43))
                p.move(to: CGPoint(x: w * 0.43 - arm, y: h * 0.43))
                p.addLine(to: CGPoint(x: w * 0.43, y: h * 0.43))
                p.addLine(to: CGPoint(x: w * 0.43, y: h * 0.43 - arm))
                // Bottom-right inward arrow toward center
                p.move(to: CGPoint(x: w * 0.85, y: h * 0.85))
                p.addLine(to: CGPoint(x: w * 0.57, y: h * 0.57))
                p.move(to: CGPoint(x: w * 0.57 + arm, y: h * 0.57))
                p.addLine(to: CGPoint(x: w * 0.57, y: h * 0.57))
                p.addLine(to: CGPoint(x: w * 0.57, y: h * 0.57 + arm))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .minimapRadar:
                let outer = CGRect(x: w * 0.11, y: h * 0.16, width: w * 0.78, height: h * 0.68)
                ctx.stroke(Path(roundedRect: outer, cornerRadius: 2.2), with: .foreground, style: stroke)
                let vp = CGRect(x: w * 0.45, y: h * 0.42, width: w * 0.32, height: h * 0.28)
                ctx.stroke(
                    Path(roundedRect: vp, cornerRadius: 1.2),
                    with: .foreground,
                    style: StrokeStyle(lineWidth: lineWidth * 0.88, lineCap: .round, lineJoin: .round)
                )

            case .groupUnderParent:
                let parent = CGRect(x: w * 0.10, y: h * 0.36, width: w * 0.28, height: h * 0.28)
                let cTop = CGRect(x: w * 0.62, y: h * 0.16, width: w * 0.28, height: h * 0.24)
                let cBot = CGRect(x: w * 0.62, y: h * 0.60, width: w * 0.28, height: h * 0.24)
                ctx.stroke(Path(roundedRect: parent, cornerRadius: 1.6), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: cTop, cornerRadius: 1.6), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: cBot, cornerRadius: 1.6), with: .foreground, style: stroke)
                var stem = Path()
                stem.move(to: CGPoint(x: parent.maxX, y: parent.midY))
                stem.addLine(to: CGPoint(x: w * 0.50, y: parent.midY))
                stem.move(to: CGPoint(x: w * 0.50, y: cTop.midY))
                stem.addLine(to: CGPoint(x: w * 0.50, y: cBot.midY))
                stem.move(to: CGPoint(x: w * 0.50, y: cTop.midY))
                stem.addLine(to: CGPoint(x: cTop.minX, y: cTop.midY))
                stem.move(to: CGPoint(x: w * 0.50, y: cBot.midY))
                stem.addLine(to: CGPoint(x: cBot.minX, y: cBot.midY))
                ctx.stroke(stem, with: .foreground, style: StrokeStyle(lineWidth: lineWidth * 0.90, lineCap: .round))

            case .inspectorSidebarRight:
                let outer = CGRect(x: w * 0.10, y: h * 0.16, width: w * 0.80, height: h * 0.68)
                ctx.stroke(Path(roundedRect: outer, cornerRadius: 2.2), with: .foreground, style: stroke)
                let splitX = w * 0.60
                var div = Path()
                div.move(to: CGPoint(x: splitX, y: outer.minY))
                div.addLine(to: CGPoint(x: splitX, y: outer.maxY))
                ctx.stroke(div, with: .foreground, style: StrokeStyle(lineWidth: lineWidth * 0.92, lineCap: .butt))
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Public Studio Entry View (`MindMapCanvasView`)

public struct MindMapCanvasView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject private var undoManager = MarginUndoManager.shared
    @StateObject private var controller = MindMapCanvasController()
    @State private var isMinimapExpanded: Bool = false
    @State private var isColorPaletteExpanded: Bool = false
    @State private var isSideToolRailCollapsed: Bool = false
    @State private var isMinimapCloseHovered: Bool = false
    @State private var isEmptyNewCardHovered: Bool = false
    @State private var isEmptyClearFilterHovered: Bool = false

    public init(store: MarginWorkspaceStore) {
        self.store = store
        MindMapCanvasBootstrap.register()
    }

    private var palette: MarginThemePalette {
        store.palette
    }

    private var visibleSelectedIDs: [String] {
        let visibleSet = Set(store.visibleMindMapNodes.map(\.id))
        return store.selectedNodeIDs.filter { visibleSet.contains($0) }
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            // 1. 120Hz Pure AppKit + CoreGraphics + R-Tree Infinite Canvas
            MindMapInfiniteCanvasRepresentable(
                store: store,
                controller: controller
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 2. Empty State Guide when StudySet has zero visible cards
            if controller.totalVisibleTreeCount == 0 {
                emptyCanvasOverlay
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // 3. Signature MarginNote 4 Single Dark Floating Node Action Capsule (10pt Above/Below Selected Card, Zero Occlusion!)
            if !visibleSelectedIDs.isEmpty,
               (controller.hasExplicitCanvasSelection || store.activeStudySet?.viewMode == .mindMapOnly),
               !store.isCardInspectorOpen,
               controller.inlineEditingNodeID == nil,
               controller.inlineEditingCrossLinkID == nil,
               controller.inlineEditingFrameID == nil,
               !controller.isDraggingCanvasSelection,
               let selRect = controller.selectionViewportRect,
               controller.canvasViewportSize.width > 40,
               selRect.intersects(CGRect(origin: .zero, size: controller.canvasViewportSize).insetBy(dx: 12, dy: 16)) {
                MN4FloatingNodeActionCapsule(
                    store: store,
                    controller: controller,
                    selectedNodeIDs: visibleSelectedIDs,
                    selectionRect: selRect,
                    viewportSize: controller.canvasViewportSize,
                    isColorPaletteExpanded: $isColorPaletteExpanded
                )
            }

            // The main canvas tools follow the side-mounted capsule + bottom `选择` circle in MN4 ref 12.
            HStack(spacing: 0) {
                VStack(spacing: 12) {
                    ViewThatFits(in: .vertical) {
                        sideToolRail.fixedSize()
                        ScrollView(.vertical, showsIndicators: false) {
                            sideToolRail
                        }
                        .frame(width: 42)
                    }
                    .frame(width: 42)

                    if !isSideToolRailCollapsed {
                        Button {
                            store.mindMapToolMode = (store.mindMapToolMode == .lasso) ? .select : .lasso
                        } label: {
                            Text("选择")
                                .font(.system(size: 11.5, weight: store.mindMapToolMode == .lasso ? .semibold : .medium))
                                .foregroundStyle(store.mindMapToolMode == .lasso ? palette.onAccentForeground.color : palette.primaryText.color)
                                .frame(width: 40, height: 40)
                                .background(
                                    Circle()
                                        .fill(store.mindMapToolMode == .lasso ? palette.accent.color : palette.floatingBarBackground.color)
                                )
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            store.mindMapToolMode == .lasso ? Color.clear : palette.cardBorder.withOpacity(0.65).color,
                                            lineWidth: MarginTokens.Stroke.hairline
                                        )
                                )
                                .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
                        }
                        .buttonStyle(.plain)
                        .mn4CanvasPointingHand()
                        .help("切换多选模式（点选或套索）")
                        .accessibilityIdentifier("study.mindMapCanvas.selectModePill")
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 10)
            .padding(.top, 24)
            .padding(.bottom, 62)
            .frame(maxHeight: .infinity, alignment: .center)

            // Navigation and zoom remain at the lower corners, independent of the tool rail.
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: MarginTokens.Spacing.sm) {
                        if store.activeChildMindMapOwnerID != nil {
                            bottomChildMindMapCapsule
                                .fixedSize()
                        }
                        Spacer(minLength: 8)
                        bottomRightZoomAndMinimapStack
                            .fixedSize()
                    }
                    HStack(alignment: .bottom, spacing: 0) {
                        Spacer(minLength: 0)
                        bottomRightZoomAndMinimapStack
                            .fixedSize()
                    }
                }
                .padding(.horizontal, MarginTokens.Spacing.md)
                .padding(.bottom, MarginTokens.Spacing.md)
            }

            // 5. True In-Place Inline Quick Editors (Card / CrossLink / Frame)
            if let editNodeID = controller.inlineEditingNodeID {
                if store.visibleMindMapNodes.contains(where: { $0.id == editNodeID }) {
                    CanvasNodeQuickEditOverlay(
                        store: store,
                        nodeID: editNodeID,
                        anchorRect: controller.inlineEditingViewportRect,
                        viewportSize: controller.canvasViewportSize,
                        onDismiss: {
                            controller.inlineEditingNodeID = nil
                            controller.restoreCanvasFirstResponderIfAppropriate()
                        }
                    )
                    .onDisappear {
                        controller.restoreCanvasFirstResponderIfAppropriate()
                    }
                } else {
                    Color.clear
                        .frame(width: 0, height: 0)
                        .onAppear {
                            controller.inlineEditingNodeID = nil
                            controller.restoreCanvasFirstResponderIfAppropriate()
                        }
                }
            } else if let editLinkID = controller.inlineEditingCrossLinkID {
                CanvasCrossLinkEditOverlay(
                    store: store,
                    linkID: editLinkID,
                    anchorRect: controller.inlineEditingCrossLinkViewportRect,
                    viewportSize: controller.canvasViewportSize,
                    onDismiss: {
                        controller.inlineEditingCrossLinkID = nil
                        controller.restoreCanvasFirstResponderIfAppropriate()
                    }
                )
                .onDisappear {
                    controller.restoreCanvasFirstResponderIfAppropriate()
                }
            } else if let editFrameID = controller.inlineEditingFrameID {
                CanvasFrameEditOverlay(
                    store: store,
                    frameID: editFrameID,
                    onDismiss: {
                        controller.inlineEditingFrameID = nil
                        controller.restoreCanvasFirstResponderIfAppropriate()
                    }
                )
                .onDisappear {
                    controller.restoreCanvasFirstResponderIfAppropriate()
                }
            }
        }
        .background(palette.mindMapBackground.color)
        .onChange(of: store.selectedNodeIDs) { _, newSet in
            if newSet.isEmpty {
                isColorPaletteExpanded = false
            }
        }
        .onChange(of: controller.inlineEditingNodeID) { oldID, newID in
            if oldID != nil && newID == nil {
                controller.restoreCanvasFirstResponderIfAppropriate()
            } else if let nid = newID, !store.visibleMindMapNodes.contains(where: { $0.id == nid }) {
                controller.inlineEditingNodeID = nil
            }
        }
        .onChange(of: controller.inlineEditingCrossLinkID) { oldID, newID in
            if oldID != nil && newID == nil {
                controller.restoreCanvasFirstResponderIfAppropriate()
            }
        }
        .onChange(of: controller.inlineEditingFrameID) { oldID, newID in
            if oldID != nil && newID == nil {
                controller.restoreCanvasFirstResponderIfAppropriate()
            }
        }
        .onChange(of: store.activeChildMindMapOwnerID) { _, _ in
            if let nid = controller.inlineEditingNodeID, !store.visibleMindMapNodes.contains(where: { $0.id == nid }) {
                controller.inlineEditingNodeID = nil
            }
        }
        .onChange(of: store.focusedBranchNodeID) { _, _ in
            if let nid = controller.inlineEditingNodeID, !store.visibleMindMapNodes.contains(where: { $0.id == nid }) {
                controller.inlineEditingNodeID = nil
            }
        }
        .onChange(of: store.mindMapCenterTrigger) { _, _ in
            if let targetID = store.focusedNodeID {
                controller.attachedNSView?.syncWithStore(store, forceRebuildLayout: true)
                if store.visibleMindMapNodes.contains(where: { $0.id == targetID }) {
                    controller.hasExplicitCanvasSelection = true
                    controller.attachedNSView?.syncSelectionViewportOverlays()
                }
                controller.centerOnNode(targetID, triggerPulse: true)
            }
        }
        .onChange(of: store.mindMapFitAllTrigger) { _, _ in
            controller.attachedNSView?.syncWithStore(store, forceRebuildLayout: true)
            controller.fitAllInView()
        }
        .onChange(of: store.layoutRefreshTrigger) { _, _ in
            controller.attachedNSView?.needsDisplay = true
        }
    }

    // MARK: - Bottom-Left Clean MarginNote 4 `+ 新建子脑图` Capsule (Zero Duplicate Tab Listing!)

    private var bottomChildMindMapCapsule: some View {
        let isInsideChildMap = (store.activeChildMindMapOwnerID != nil)

        return HStack(spacing: 2) {
            if isInsideChildMap {
                MN4FloatingSurfaceButton(
                    isActive: false,
                    palette: palette,
                    horizontalPadding: 7,
                    height: 23,
                    tooltip: MarginMN4Strings.MindMap.returnParentMindMap
                ) {
                    store.navigateToChildMindMapScope(nil)
                } content: {
                    HStack(spacing: 3) {
                        MarginMN4Icon(.chevronLeft, size: 10.5, lineWidth: 1.4)
                        Text("主脑图")
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                    }
                }

                Rectangle()
                    .fill(palette.divider.color)
                    .frame(width: MarginTokens.Stroke.hairline, height: 13)
                    .padding(.horizontal, 1)
            }

            MN4FloatingSurfaceButton(
                isActive: false,
                palette: palette,
                horizontalPadding: 8,
                height: 23,
                tooltip: "将选中分支转为子脑图，或新建独立子脑图 (⌃⌘J)"
            ) {
                createOrConvertChildMindMapFromCanvas()
            } content: {
                HStack(spacing: 4.5) {
                    MN4CanvasHUDVectorGlyph(kind: .plusSquare, size: 12, lineWidth: 1.35)
                    Text("新建子脑图")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
            }
            .accessibilityIdentifier("study.mindMapCanvas.newChildMindMap")
        }
        .padding(.horizontal, 4)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.capsule, style: .continuous)
                .fill(palette.floatingBarBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.capsule, style: .continuous)
                .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
        )
        .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
    }

    private func createOrConvertChildMindMapFromCanvas() {
        let visibleIDs = Set(store.visibleMindMapNodes.map(\.id))
        if let selectedID = store.focusedNodeID ?? store.selectedNodeIDs.first,
           visibleIDs.contains(selectedID),
           selectedID != store.activeChildMindMapOwnerID {
            let alreadyChildMap = store.nodes.first(where: { $0.id == selectedID })?.hasChildMindMap == true
            if !alreadyChildMap {
                MarginUndoManager.shared.recordSnapshot(in: store, actionName: "创建子脑图")
            }
            store.enterChildMindMap(ownerNodeID: selectedID)
            return
        }
        if let created = store.createNodeInteractive(
            title: "新建子脑图",
            parentID: store.activeChildMindMapOwnerID,
            undoActionName: "新建子脑图"
        ) {
            store.enterChildMindMap(ownerNodeID: created.id)
            controller.attachedNSView?.syncWithStore(store, forceRebuildLayout: true)
        }
    }

    // MARK: - Side-mounted canvas tool capsule

    private var sideToolRail: some View {
        VStack(spacing: 8) {
            if !isSideToolRailCollapsed {
                // 1. Pointer / Hand Pan (`handup-line@2x.png`) — highlighted with MN4 active blue circle in select/pan mode
                MN4FloatingSurfaceIconButton(
                    isActive: store.mindMapToolMode == .select || store.mindMapToolMode == .pan,
                    palette: palette,
                    size: 30,
                    tooltip: store.mindMapToolMode == .pan ? "切换为点选模式" : "手型平移画布"
                ) {
                    store.mindMapToolMode = (store.mindMapToolMode == .pan) ? .select : .pan
                } icon: {
                    MarginMN4Icon(.handPan, size: 16.5, lineWidth: 1.55)
                }

                // 2. Lasso / Marquee Select (shared official `lasso50@2x.png` geometry)
                MN4FloatingSurfaceIconButton(
                    isActive: store.mindMapToolMode == .lasso,
                    palette: palette,
                    size: 28,
                    tooltip: "多选卡片（点选或套索）"
                ) {
                    store.mindMapToolMode = (store.mindMapToolMode == .lasso) ? .select : .lasso
                } icon: {
                    MarginMN4Icon(.lassoSelect, size: 16.5, lineWidth: 1.55)
                }

                Rectangle()
                    .fill(palette.divider.color)
                    .frame(width: 20, height: MarginTokens.Stroke.hairline)
                    .padding(.vertical, 2)

                // 3. Add Child Card (`addchild50@2x.png`)
                MN4FloatingSurfaceIconButton(
                    isActive: false,
                    palette: palette,
                    size: 28,
                    tooltip: "新建子卡片 (Tab)"
                ) {
                    let visibleIDs = Set(store.visibleMindMapNodes.map(\.id))
                    let parentID = (store.focusedNodeID ?? store.selectedNodeIDs.first).flatMap { visibleIDs.contains($0) ? $0 : nil }
                    if let created = store.createNodeInteractive(
                        title: parentID == nil ? "新主题卡片" : "新建子卡片",
                        parentID: parentID,
                        undoActionName: "新建子卡片"
                    ) {
                        controller.attachedNSView?.syncWithStore(store, forceRebuildLayout: true)
                        controller.beginInlineEditingNode(created.id)
                    }
                } icon: {
                    MN4CanvasHUDVectorGlyph(kind: .addChildOfficial, size: 16.5, lineWidth: 1.55)
                }

                // 4. Add Sibling Card (`addsibling50@2x.png`)
                MN4FloatingSurfaceIconButton(
                    isActive: false,
                    palette: palette,
                    size: 28,
                    tooltip: MarginMN4Strings.MindMap.addSiblingCard + " (Return)"
                ) {
                    let visibleIDs = Set(store.visibleMindMapNodes.map(\.id))
                    let anchorID = (store.focusedNodeID ?? store.selectedNodeIDs.first).flatMap { visibleIDs.contains($0) ? $0 : nil }
                    let anchorNode = anchorID.flatMap { id in store.nodes.first(where: { $0.id == id }) }
                    let isScopedRoot = anchorNode.map { $0.id == store.activeChildMindMapOwnerID || $0.id == store.focusedBranchNodeID } ?? false
                    let targetParent = isScopedRoot ? anchorNode?.id : anchorNode?.parentID
                    let siblingInsertIndex: Int? = {
                        guard !isScopedRoot, let anchorNode,
                              let canvas = controller.attachedNSView,
                              let index = canvas.currentSiblingIndex(of: anchorNode.id, parentID: anchorNode.parentID, in: store) else { return nil }
                        return index + 1
                    }()
                    if let created = store.createNodeInteractive(
                        title: anchorNode == nil ? "新主题卡片" : (isScopedRoot ? "新建子卡片" : "新建同级卡片"),
                        parentID: targetParent,
                        undoActionName: "新建同级卡片"
                    ) {
                        if let siblingInsertIndex {
                            store.reparentNode(nodeID: created.id, newParentID: targetParent, insertIndex: siblingInsertIndex)
                        }
                        controller.attachedNSView?.syncWithStore(store, forceRebuildLayout: true)
                        controller.beginInlineEditingNode(created.id)
                    }
                } icon: {
                    MN4CanvasHUDVectorGlyph(kind: .addSiblingOfficial, size: 16.5, lineWidth: 1.55)
                }

                // 5. New Summary Frame
                MN4FloatingSurfaceIconButton(
                    isActive: store.mindMapToolMode == .createFrame,
                    palette: palette,
                    size: 28,
                    tooltip: MarginMN4Strings.MindMap.summaryFrame + " (⌥⌘G)"
                ) {
                    let visibleIDs = Set(store.visibleMindMapNodes.map(\.id))
                    let validSel = Array(store.selectedNodeIDs.intersection(visibleIDs))
                    if !validSel.isEmpty {
                        MarginUndoManager.shared.recordSnapshot(in: store, actionName: "新建脑图框")
                        store.createFrame(title: MarginMN4Strings.MindMap.summaryFrame, nodeIDs: validSel, colorIndex: store.activeColorIndex)
                    } else {
                        store.mindMapToolMode = (store.mindMapToolMode == .createFrame) ? .select : .createFrame
                    }
                } icon: {
                    MarginMN4Icon(.mindMapSummaryFrame, size: 16.5, lineWidth: 1.55)
                }

                // 6. Cross-Link
                MN4FloatingSurfaceIconButton(
                    isActive: store.mindMapToolMode == .connectLink,
                    palette: palette,
                    size: 28,
                    tooltip: MarginMN4Strings.MindMap.crossLink
                ) {
                    store.mindMapToolMode = (store.mindMapToolMode == .connectLink) ? .select : .connectLink
                } icon: {
                    MarginMN4Icon(.mindMapCrossLinkArc, size: 16.5, lineWidth: 1.55)
                }

                Rectangle()
                    .fill(palette.divider.color)
                    .frame(width: 20, height: MarginTokens.Stroke.hairline)
                    .padding(.vertical, 1.5)
            }

            MN4FloatingSurfaceIconButton(
                isActive: false,
                palette: palette,
                size: 26,
                tooltip: isSideToolRailCollapsed ? "展开脑图工具栏" : "收起脑图工具栏"
            ) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isSideToolRailCollapsed.toggle()
                }
            } icon: {
                MarginMN4Icon(isSideToolRailCollapsed ? .mindMapTree : .chevronUp, size: isSideToolRailCollapsed ? 15.5 : 12, lineWidth: 1.48)
            }
        }
        .padding(.vertical, 8)
        .frame(width: 42)
        .background(
            Capsule(style: .continuous)
                .fill(palette.floatingBarBackground.color)
        )
        .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.mindMapCanvas.sideToolRail")
    }

    // MARK: - Bottom-Right Clean MarginNote 4 Zoom, Fit & Minimap Capsule (`15% - 400%`)

    private var bottomRightZoomAndMinimapStack: some View {
        VStack(alignment: .trailing, spacing: MarginTokens.Spacing.xs) {
            if isMinimapExpanded {
                minimapPanel
                    .transition(.scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity))
            }
            bottomRightZoomCapsule
        }
    }

    private var bottomRightZoomCapsule: some View {
        HStack(spacing: 2) {
            MN4FloatingSurfaceIconButton(
                isActive: false,
                palette: palette,
                size: 24,
                tooltip: "缩小画布 (⌘-)"
            ) {
                controller.zoomOut()
            } icon: {
                MarginMN4Icon(.minus, size: 12, lineWidth: 1.48)
            }

            MN4FloatingSurfaceButton(
                isActive: false,
                palette: palette,
                horizontalPadding: 5.5,
                height: 24,
                tooltip: "点击重置 100% 缩放（支持 15%–400% 无级捏合缩放）"
            ) {
                controller.resetZoom100()
            } content: {
                Text("\(Int(round(controller.zoomScale * 100)))%")
                    .font(MarginTokens.Typography.microNumeric)
                    .frame(minWidth: 36)
            }

            MN4FloatingSurfaceIconButton(
                isActive: false,
                palette: palette,
                size: 24,
                tooltip: "放大画布 (⌘+)"
            ) {
                controller.zoomIn()
            } icon: {
                MarginMN4Icon(.plus, size: 12, lineWidth: 1.48)
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(width: MarginTokens.Stroke.hairline, height: 14)
                .padding(.horizontal, 2)

            MN4FloatingSurfaceIconButton(
                isActive: false,
                palette: palette,
                size: 25,
                tooltip: MarginMN4Strings.MindMap.fitToScreen
            ) {
                controller.fitAllInView()
            } icon: {
                MN4CanvasHUDVectorGlyph(kind: .fitExpandCorners, size: 14, lineWidth: 1.48)
            }

            MN4FloatingSurfaceIconButton(
                isActive: isMinimapExpanded,
                palette: palette,
                size: 25,
                tooltip: isMinimapExpanded ? "收起小地图导航" : "展开小地图导航"
            ) {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isMinimapExpanded.toggle()
                }
            } icon: {
                MN4CanvasHUDVectorGlyph(kind: .minimapRadar, size: 14.5, lineWidth: 1.48)
            }
        }
        .padding(.horizontal, 5)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.capsule, style: .continuous)
                .fill(palette.floatingBarBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.capsule, style: .continuous)
                .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
        )
        .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.mindMapCanvas.zoomBar")
    }

    // MARK: - Collapsible Bottom-Right Minimap Panel

    private var minimapPanel: some View {
        ZStack(alignment: .topTrailing) {
            MindMapMinimapRadarView(store: store, controller: controller)
                .frame(width: 156, height: 102)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.capsule, style: .continuous)
                        .fill(palette.floatingBarBackground.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.capsule, style: .continuous)
                        .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                )
                .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isMinimapExpanded = false
                }
            } label: {
                MarginMN4Icon(.closeCross, size: 8.5, lineWidth: 1.42)
                    .foregroundStyle(isMinimapCloseHovered ? palette.primaryText.color : palette.mutedText.color)
                    .frame(width: 17, height: 17)
                    .background(
                        Circle()
                            .fill(isMinimapCloseHovered ? palette.hoverFill.color : palette.cardBackground.withOpacity(0.90).color)
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                    )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.11)) {
                    isMinimapCloseHovered = hovering
                }
            }
            .mn4CanvasPointingHand()
            .padding(5)
            .help("收起小地图")
        }
    }

    // MARK: - Clean MN4 Empty Canvas Prompt

    private var emptyCanvasOverlay: some View {
        VStack(spacing: 10) {
            MarginMN4Icon(.studySegmentMindMap, size: MarginTokens.emptyStateIconSize, lineWidth: 1.48)
                .foregroundStyle(palette.mutedText.withOpacity(0.62).color)

            Text(store.filterCriteria.isActive ? "没有符合当前筛选条件的卡片" : "从文档划选摘录，或双击画布新建卡片")
                .font(MarginTokens.Typography.emptyStateTitle)
                .foregroundStyle(palette.secondaryText.color)

            HStack(spacing: 8) {
                if store.filterCriteria.isActive {
                    Button {
                        store.filterCriteria = MindMapFilterCriteria()
                    } label: {
                        Text("清空筛选")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.primaryText.color)
                            .padding(.horizontal, 12)
                            .frame(height: 27)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .fill(isEmptyClearFilterHovered ? palette.hoverFill.color : palette.cardElevatedBackground.color)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.subtle)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(.easeOut(duration: 0.11)) {
                            isEmptyClearFilterHovered = hovering
                        }
                    }
                    .mn4CanvasPointingHand()
                } else {
                    Button {
                        if let created = store.createNodeInteractive(
                            title: "核心主题",
                            parentID: nil,
                            x: 120,
                            y: 120,
                            undoActionName: "新建核心卡片"
                        ) {
                            controller.attachedNSView?.syncWithStore(store, forceRebuildLayout: true)
                            controller.inlineEditingNodeID = created.id
                        }
                    } label: {
                        HStack(spacing: 5) {
                            MarginMN4Icon(.plus, size: 12, lineWidth: 1.50)
                                .foregroundStyle(palette.accent.color)
                            Text("新建卡片")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.primaryText.color)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 27)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(isEmptyNewCardHovered ? palette.hoverFill.color : palette.cardElevatedBackground.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.subtle)
                        )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(.easeOut(duration: 0.11)) {
                            isEmptyNewCardHovered = hovering
                        }
                    }
                    .mn4CanvasPointingHand()
                }
            }
        }
    }
}

// MARK: - Light/Dark Floating HUD Button Primitives (Hover + Press + Pointing Hand)

private struct MN4FloatingSurfaceIconButton<Icon: View>: View {
    let isActive: Bool
    let palette: MarginThemePalette
    var size: CGFloat = 24
    let tooltip: String
    let action: () -> Void
    let icon: Icon

    @State private var isHovered: Bool = false

    init(
        isActive: Bool,
        palette: MarginThemePalette,
        size: CGFloat = 24,
        tooltip: String,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) {
        self.isActive = isActive
        self.palette = palette
        self.size = size
        self.tooltip = tooltip
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) {
            icon
                .foregroundStyle(
                    isActive
                        ? palette.accent.color
                        : (isHovered ? palette.primaryText.color : palette.secondaryText.color)
                )
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .fill(
                            isActive
                                ? palette.selectionFill.color
                                : (isHovered ? palette.hoverFill.color : Color.clear)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous))
        }
        .buttonStyle(MN4SubtlePressButtonStyle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.11)) {
                isHovered = hovering
            }
        }
        .mn4CanvasPointingHand()
        .help(tooltip)
    }
}

private struct MN4FloatingSurfaceButton<Content: View>: View {
    let isActive: Bool
    let palette: MarginThemePalette
    var horizontalPadding: CGFloat = 7
    var height: CGFloat = 23
    let tooltip: String
    let action: () -> Void
    let content: Content

    @State private var isHovered: Bool = false

    init(
        isActive: Bool,
        palette: MarginThemePalette,
        horizontalPadding: CGFloat = 7,
        height: CGFloat = 23,
        tooltip: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.isActive = isActive
        self.palette = palette
        self.horizontalPadding = horizontalPadding
        self.height = height
        self.tooltip = tooltip
        self.action = action
        self.content = content()
    }

    var body: some View {
        Button(action: action) {
            content
                .foregroundStyle(
                    isActive
                        ? palette.accent.color
                        : (isHovered ? palette.primaryText.color : palette.primaryText.withOpacity(0.86).color)
                )
                .padding(.horizontal, horizontalPadding)
                .frame(height: height)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .fill(
                            isActive
                                ? palette.selectionFill.color
                                : (isHovered ? palette.hoverFill.color : Color.clear)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous))
        }
        .buttonStyle(MN4SubtlePressButtonStyle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.11)) {
                isHovered = hovering
            }
        }
        .mn4CanvasPointingHand()
        .help(tooltip)
    }
}

private struct MN4SubtlePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.09), value: configuration.isPressed)
    }
}

// MARK: - Signature MarginNote 4 Single Dark Floating Node Action Capsule (`10pt` Above/Below Card, Zero Hardcoded RGB!)

@MainActor
enum MindMapCanvasClipboard {
    private static let nodePasteboardType = NSPasteboard.PasteboardType("app.aexus.marginreader.mindmap-nodes")

    @discardableResult
    static func copy(nodeIDs: [String], in store: MarginWorkspaceStore) -> Bool {
        var included = Set(nodeIDs)
        // Include descendants so cutting a parent never discards its child cards.
        var previousCount = -1
        while previousCount != included.count {
            previousCount = included.count
            for node in store.nodes where node.parentID.map({ included.contains($0) }) == true
                || node.childMindMapOwnerID.map({ included.contains($0) }) == true {
                included.insert(node.id)
            }
        }
        let cards = store.nodes.filter { included.contains($0.id) }
        guard !cards.isEmpty, let data = try? JSONEncoder().encode(cards) else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let success = pasteboard.setData(data, forType: Self.nodePasteboardType)
        _ = pasteboard.setString(
            cards.map { [$0.title, $0.bodyText].filter { !$0.isEmpty }.joined(separator: "\n") }
                .joined(separator: "\n\n"),
            forType: .string
        )
        return success
    }

    static func paste(in store: MarginWorkspaceStore, targetParent: String? = nil, at origin: CGPoint? = nil) {
        guard store.activeStudySet != nil else { return }
        let pasteboard = NSPasteboard.general
        guard let data = pasteboard.data(forType: Self.nodePasteboardType),
              let cards = try? JSONDecoder().decode([MindMapNode].self, from: data), !cards.isEmpty else {
            if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty,
               let created = store.createNodeInteractive(
                   title: "", bodyText: text, parentID: targetParent,
                   x: origin.map { Double($0.x) }, y: origin.map { Double($0.y) },
                   undoActionName: "粘贴文本卡片"
               ) {
                store.focusedNodeID = created.id
            } else {
                store.showToast("剪贴板中没有可粘贴的卡片或文本")
            }
            return
        }
        _ = store.pasteCopiedNodes(cards, targetParent: targetParent, origin: origin, actionName: "粘贴卡片")
    }

    static var canPaste: Bool {
        NSPasteboard.general.data(forType: nodePasteboardType) != nil
            || !(NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

private struct MN4FloatingNodeActionCapsule: View {
    @ObservedObject var store: MarginWorkspaceStore
    @ObservedObject var controller: MindMapCanvasController
    let selectedNodeIDs: [String]
    let selectionRect: CGRect
    let viewportSize: CGSize
    @Binding var isColorPaletteExpanded: Bool

    @State private var isSwatchToggleHovered: Bool = false
    @State private var activeMenuTab: Int = 0
    @AppStorage("aexus.mn4.nodeMenu.favorites") private var favoriteActions: String = "edit,color,review,source"

    private enum MenuAction: String, CaseIterable, Hashable {
        case add, edit, color, tag, cut, copy, paste, link, delete
        case sibling, inlineEdit, cloze, focus, childMap, frame, collapse, review, source, merge, group
    }

    private var palette: MarginThemePalette { store.palette }
    /// Dark-polarity token palette for crisp contrast against the always-dark `darkFloatingHUD` surface across all 5 themes
    private var darkSurfaceTokens: MarginThemePalette { MarginTokens.palette(for: .darkBlack) }

    private var primaryNode: MindMapNode? {
        let fid = store.focusedNodeID ?? selectedNodeIDs.first
        guard let fid else { return nil }
        return store.nodes.first(where: { $0.id == fid })
    }

    private var primaryColorIndex: Int {
        primaryNode?.colorIndex ?? store.activeColorIndex
    }

    private var hasFoldableChildren: Bool {
        guard let p = primaryNode else { return false }
        return store.nodes.contains { $0.parentID == p.id && $0.childMindMapOwnerID == store.activeChildMindMapOwnerID }
    }

    private var hasSourceDocument: Bool {
        guard let p = primaryNode else { return false }
        if p.documentID != nil || p.excerptID != nil { return true }
        return !p.mergedExcerptIDs.isEmpty
    }

    private var allInReviewDeck: Bool {
        store.areNodesInReviewDeck(selectedNodeIDs)
    }

    /// Exact boundary check matching `store.groupNodesUnderNewParent`:
    /// Excludes any selected node whose ancestor is also in `selectedNodeIDs`, requiring `>= 2` independent top-level nodes.
    private var canGroupUnderNewParent: Bool {
        guard selectedNodeIDs.count >= 2 else { return false }
        let idSet = Set(selectedNodeIDs)
        let nodeByID = Dictionary(uniqueKeysWithValues: store.nodes.map { ($0.id, $0) })
        var independentCount = 0
        for id in selectedNodeIDs {
            guard let node = nodeByID[id] else { continue }
            var cur = node.parentID
            var visited = Set<String>([id])
            var hasSelectedAncestor = false
            while let pid = cur, visited.insert(pid).inserted {
                if idSet.contains(pid) {
                    hasSelectedAncestor = true
                    break
                }
                cur = nodeByID[pid]?.parentID
            }
            if !hasSelectedAncestor {
                independentCount += 1
                if independentCount >= 2 { return true }
            }
        }
        return false
    }

    private func computeCollisionFreePlacement(
        barWidth: CGFloat,
        barHeight: CGFloat,
        selectedSet: Set<String>
    ) -> CGPoint {
        let halfW = min(barWidth * 0.5, max(80, viewportSize.width * 0.5 - 8))
        let minAllowedX = halfW + 8
        let maxAllowedX = max(minAllowedX, viewportSize.width - halfW - 8)
        let clampedX = min(max(minAllowedX, selectionRect.midX), maxAllowedX)
        let minAllowedY = barHeight * 0.5 + 8
        let maxAllowedY = max(minAllowedY, viewportSize.height - barHeight * 0.5 - 56)
        let bottomGap: CGFloat = (selectedSet.count == 1) ? 26 : 10

        guard let nsView = controller.attachedNSView else {
            let hasFrame = store.frames.contains { frame in
                frame.nodeIDs.contains { selectedSet.contains($0) }
            }
            let topGap: CGFloat = hasFrame ? 54 : 10
            let aboveY = selectionRect.minY - topGap - barHeight * 0.5
            let chosenY = aboveY >= minAllowedY ? aboveY : min(maxAllowedY, selectionRect.maxY + bottomGap + barHeight * 0.5)
            return CGPoint(x: clampedX, y: max(minAllowedY, min(maxAllowedY, chosenY)))
        }

        let z = nsView.zoomScale
        let pan = nsView.panOffset
        let snap = nsView.snapshot

        var topAnchorY = selectionRect.minY
        let bottomAnchorY = selectionRect.maxY
        var obstacles: [CGRect] = []
        obstacles.reserveCapacity(min(128, snap.nodeRects.count) + min(64, snap.resolvedFrames.count) + 1)
        let viewportBounds = CGRect(origin: .zero, size: viewportSize).insetBy(dx: -4, dy: -4)
        let worldViewport = CGRect(
            x: (viewportBounds.minX - pan.x) / z,
            y: (viewportBounds.minY - pan.y) / z,
            width: viewportBounds.width / z,
            height: viewportBounds.height / z
        )

        // Candidate positions stay in the viewport; offscreen nodes cannot obscure the capsule.
        // Reuse the canvas index so camera changes do not rescan every card in the study set.
        snap.nodeSpatialIndex.forEach(intersecting: worldViewport) { entry in
            guard !selectedSet.contains(entry.id) else { return }
            let wr = entry.rect
            obstacles.append(CGRect(
                x: wr.minX * z + pan.x,
                y: wr.minY * z + pan.y,
                width: wr.width * z,
                height: wr.height * z
            ))
        }

        // Also avoid overlapping the selected card itself when testing side-shifted candidates
        let selectedSelfObstacle = selectionRect.insetBy(dx: -4, dy: -4)

        for rf in snap.resolvedFrames {
            let frameVR = CGRect(
                x: rf.worldRect.minX * z + pan.x,
                y: rf.worldRect.minY * z + pan.y,
                width: rf.worldRect.width * z,
                height: rf.worldRect.height * z
            )
            let hr = CGRect(
                x: rf.headerRect.minX * z + pan.x,
                y: rf.headerRect.minY * z + pan.y,
                width: rf.headerRect.width * z,
                height: rf.headerRect.height * z
            )
            let headerObstacle = hr.insetBy(dx: -6, dy: -6)
            if headerObstacle.intersects(viewportBounds) {
                obstacles.append(headerObstacle)
            }

            let belongsOrHorizOverlaps = rf.frame.nodeIDs.contains { selectedSet.contains($0) }
                || (frameVR.maxX > selectionRect.minX - 12 && frameVR.minX < selectionRect.maxX + 12)
            let nearFrameTop = (selectionRect.minY - frameVR.minY) < 44 * max(0.8, z)
                && selectionRect.minY >= frameVR.minY - 16
            if belongsOrHorizOverlaps && nearFrameTop {
                let frameTopEdge = min(frameVR.minY, hr.minY)
                topAnchorY = min(topAnchorY, frameTopEdge - 12)
            }
        }

        func penalty(forCenter pt: CGPoint, preferenceBias: CGFloat) -> CGFloat {
            let box = CGRect(x: pt.x - halfW, y: pt.y - barHeight * 0.5, width: halfW * 2, height: barHeight)
            var score: CGFloat = preferenceBias

            // Heavy penalty for overlapping any non-selected sibling/neighbor card or frame header
            for obs in obstacles {
                let inter = box.intersection(obs.insetBy(dx: -3, dy: -3))
                if !inter.isNull && inter.width > 0 && inter.height > 0 {
                    score += inter.width * inter.height * 12.0 + 4000.0
                }
            }

            // Heavy penalty for overlapping the selected card itself
            let selfInter = box.intersection(selectedSelfObstacle)
            if !selfInter.isNull && selfInter.width > 0 && selfInter.height > 0 {
                score += selfInter.width * selfInter.height * 20.0 + 8000.0
            }

            // Viewport boundary penalties
            if pt.y < minAllowedY { score += (minAllowedY - pt.y) * 5000.0 }
            if pt.y > maxAllowedY { score += (pt.y - maxAllowedY) * 5000.0 }
            if pt.x < minAllowedX { score += (minAllowedX - pt.x) * 5000.0 }
            if pt.x > maxAllowedX { score += (pt.x - maxAllowedX) * 5000.0 }

            return score
        }

        let candAboveY = topAnchorY - 10 - barHeight * 0.5
        let candBelowY = bottomAnchorY + bottomGap + barHeight * 0.5
        let rightClearX = min(maxAllowedX, selectionRect.maxX + 28 + halfW)
        let leftClearX = max(minAllowedX, selectionRect.minX - 18 - halfW)
        let rightAlignX = min(maxAllowedX, max(minAllowedX, selectionRect.minX + halfW))
        let leftAlignX = min(maxAllowedX, max(minAllowedX, selectionRect.maxX - halfW))

        // Ordered candidate positions:
        // 1. Directly above (classic MN4)
        // 2. Directly below (clearing bottom sibling `+` handle)
        // 3. Horizontally shifted above/below (left-aligned / right-aligned / clear of neighbor column)
        // 4. Right side / left side of selected card (0-overlap escape when sandwiched between tight vertical siblings)
        let candidates: [(pt: CGPoint, bias: CGFloat)] = [
            (CGPoint(x: clampedX, y: candAboveY), 0),
            (CGPoint(x: clampedX, y: candBelowY), 8),
            (CGPoint(x: rightAlignX, y: candAboveY), 16),
            (CGPoint(x: rightAlignX, y: candBelowY), 20),
            (CGPoint(x: leftAlignX, y: candAboveY), 24),
            (CGPoint(x: leftAlignX, y: candBelowY), 28),
            (CGPoint(x: rightClearX, y: min(maxAllowedY, max(minAllowedY, selectionRect.minY + barHeight * 0.5))), 40),
            (CGPoint(x: rightClearX, y: min(maxAllowedY, max(minAllowedY, selectionRect.midY))), 46),
            (CGPoint(x: rightClearX, y: candAboveY), 52),
            (CGPoint(x: rightClearX, y: candBelowY), 56),
            (CGPoint(x: leftClearX, y: min(maxAllowedY, max(minAllowedY, selectionRect.midY))), 64),
            (CGPoint(x: clampedX, y: max(minAllowedY, candAboveY - 36)), 90),
            (CGPoint(x: clampedX, y: min(maxAllowedY, candBelowY + 36)), 96)
        ]

        var bestPt = candidates[0].pt
        var bestScore = CGFloat.greatestFiniteMagnitude
        for cand in candidates {
            let clampedCand = CGPoint(
                x: min(max(minAllowedX, cand.pt.x), maxAllowedX),
                y: min(max(minAllowedY, cand.pt.y), maxAllowedY)
            )
            let s = penalty(forCenter: clampedCand, preferenceBias: cand.bias)
            if s < bestScore {
                bestScore = s
                bestPt = clampedCand
            }
        }
        return bestPt
    }

    private var menuActions: [MenuAction] {
        let actions: [MenuAction]
        switch activeMenuTab {
        case 1:
            actions = [.sibling, .inlineEdit, .cloze, .focus, .childMap, .frame, .collapse, .review, .source, .merge, .group]
        case 2:
            actions = favoriteActions.split(separator: ",").compactMap { MenuAction(rawValue: String($0)) }
        default:
            actions = [.add, .edit, .color, .tag, .cut, .copy, .paste, .link, .delete]
        }
        return actions.filter { action in
            switch action {
            case .merge: return selectedNodeIDs.count >= 2
            case .group: return canGroupUnderNewParent
            case .collapse: return selectedNodeIDs.count == 1 && hasFoldableChildren
            case .source: return selectedNodeIDs.count == 1 && hasSourceDocument
            case .add, .edit, .tag, .sibling, .inlineEdit, .cloze, .focus, .childMap, .link:
                return selectedNodeIDs.count == 1 && primaryNode != nil
            default: return true
            }
        }
    }

    private var estimatedCapsuleWidth: CGFloat {
        let rowWidth = CGFloat(max(1, menuActions.count)) * 32.0 + 16.0
        return max(isColorPaletteExpanded ? 344.0 : 248.0, rowWidth)
    }

    var body: some View {
        let barWidth = estimatedCapsuleWidth
        let barHeight: CGFloat = isColorPaletteExpanded ? 92 : 62
        let placement = computeCollisionFreePlacement(
            barWidth: barWidth, barHeight: barHeight, selectedSet: Set(selectedNodeIDs)
        )
        let pointsDown = placement.y < selectionRect.midY

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                menuTab("基础", index: 0)
                menuTab("高级", index: 1)
                menuTab("收藏", index: 2)
                Spacer(minLength: 0)
            }
            .frame(height: 25)

            HStack(spacing: 4) {
                if menuActions.isEmpty {
                    Text("在工具上按右键加入收藏")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.darkFloatingHUDSecondaryText.color)
                        .frame(maxWidth: .infinity)
                } else {
                    ForEach(menuActions, id: \.self) { action in
                        menuButton(action)
                    }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 33)

            if isColorPaletteExpanded {
                HStack(spacing: 5) {
                    ForEach(MarginTokens.highlightPalette) { swatch in
                        Button {
                            store.batchColorNodes(Set(selectedNodeIDs), colorIndex: swatch.index)
                            controller.attachedNSView?.syncWithStore(store)
                        } label: {
                            MarginMN4SwatchDot(
                                colorIndex: swatch.index, size: 15,
                                isSelected: primaryColorIndex == swatch.index,
                                onDarkSurface: true
                            )
                        }
                        .buttonStyle(MN4SubtlePressButtonStyle())
                        .mn4CanvasPointingHand()
                        .help(swatch.name)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .transition(.opacity)
            }
        }
        .frame(width: barWidth, height: barHeight, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.darkFloatingHUD.color)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(alignment: pointsDown ? .bottom : .top) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: 14, y: 0))
                path.addLine(to: CGPoint(x: 7, y: 7))
                path.closeSubpath()
            }
            .fill(palette.darkFloatingHUD.color)
            .frame(width: 14, height: 7)
            .rotationEffect(.degrees(pointsDown ? 0 : 180))
            .offset(y: pointsDown ? 6 : -6)
            .allowsHitTesting(false)
        }
        .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
        .position(x: placement.x, y: placement.y)
        .animation(.easeOut(duration: 0.12), value: isColorPaletteExpanded)
        .animation(.easeOut(duration: 0.12), value: activeMenuTab)
    }

    private func menuTab(_ title: String, index: Int) -> some View {
        Button {
            activeMenuTab = index
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: activeMenuTab == index ? .medium : .regular))
                .foregroundStyle(
                    activeMenuTab == index
                        ? palette.darkFloatingHUDText.color
                        : palette.darkFloatingHUDSecondaryText.color
                )
                .frame(width: 54, height: 25)
                .background(activeMenuTab == index ? palette.darkFloatingHUDHover.color : Color.clear)
                .overlay(alignment: .bottom) {
                    if activeMenuTab == index {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(palette.darkFloatingHUDText.color)
                            .frame(width: 36, height: 1.5)
                            .padding(.bottom, 2)
                    }
                }
        }
        .buttonStyle(.plain)
        .mn4CanvasPointingHand()
    }

    private func menuButton(_ action: MenuAction) -> some View {
        hudIconButton(isActive: isMenuActionActive(action), tooltip: menuActionTitle(action)) {
            performMenuAction(action)
        } icon: {
            menuActionGlyph(action)
        }
        .frame(width: 28, height: 28)
        .contextMenu {
            Button(isFavoriteAction(action) ? "从收藏工具移除" : "加入收藏工具") {
                var values = favoriteActions.split(separator: ",").map(String.init)
                if values.contains(action.rawValue) {
                    values.removeAll { $0 == action.rawValue }
                } else {
                    values.append(action.rawValue)
                }
                favoriteActions = values.joined(separator: ",")
            }
        }
    }

    private func isFavoriteAction(_ action: MenuAction) -> Bool {
        favoriteActions.split(separator: ",").contains(Substring(action.rawValue))
    }

    private func isMenuActionActive(_ action: MenuAction) -> Bool {
        switch action {
        case .color: return isColorPaletteExpanded
        case .review: return allInReviewDeck
        case .focus: return primaryNode?.id == store.focusedBranchNodeID
        case .childMap: return primaryNode?.hasChildMindMap == true
        case .collapse: return primaryNode?.isCollapsed == true
        case .link: return store.mindMapToolMode == .connectLink
        default: return false
        }
    }

    private func menuActionTitle(_ action: MenuAction) -> String {
        switch action {
        case .add: return "新建子卡片 (Tab)"
        case .edit: return "卡片编辑器"
        case .color: return "卡片颜色"
        case .tag: return "编辑卡片标签"
        case .cut: return "剪切卡片及分支"
        case .copy: return "复制卡片及分支"
        case .paste: return "粘贴卡片"
        case .link: return "连接卡片（拖动至目标）"
        case .delete: return "删除卡片 (Delete)"
        case .sibling: return "新建同级卡片 (Return)"
        case .inlineEdit: return "原地编辑标题与正文"
        case .cloze: return "编辑挖空填空 (⇧⌘C)"
        case .focus: return "聚焦 / 退出分支"
        case .childMap: return "进入子脑图"
        case .frame: return "新建脑图框 (⌥⌘G)"
        case .collapse: return "折叠 / 展开分支"
        case .review: return allInReviewDeck ? "从复习卡片组移除" : "添加到复习"
        case .source: return "回到原文 (⌘L)"
        case .merge: return "合并选中卡片 (⌘M)"
        case .group: return "归拢到新父卡片"
        }
    }

    @ViewBuilder
    private func menuActionGlyph(_ action: MenuAction) -> some View {
        switch action {
        case .cut:
            Image(systemName: "scissors").font(.system(size: 17, weight: .regular))
        case .copy:
            Image(systemName: "doc.on.doc.fill").font(.system(size: 16, weight: .regular))
        case .paste:
            Image(systemName: "doc.on.clipboard").font(.system(size: 17, weight: .regular))
        case .color:
            Image(systemName: "paintpalette.fill").font(.system(size: 17, weight: .regular))
        default:
            MarginMN4Icon(menuActionIcon(action), size: 17, lineWidth: 1.5)
        }
    }

    private func menuActionIcon(_ action: MenuAction) -> MarginMN4IconKind {
        switch action {
        case .add: return .plus
        case .edit: return .excerptCommentBubble
        case .tag: return .libraryTag
        case .link: return .mindMapCrossLinkArc
        case .delete: return .libraryTrash
        case .sibling: return .mindMapAddSibling
        case .inlineEdit: return .renamePencil
        case .cloze: return .excerptClozeBracket
        case .focus: return .mindMapFocusTarget
        case .childMap: return .mindMapChildMapPortal
        case .frame: return .mindMapSummaryFrame
        case .collapse: return primaryNode?.isCollapsed == true ? .plus : .minus
        case .review: return .studySegmentReview
        case .source: return .excerptJumpSource
        case .merge: return .excerptMergeIntoCard
        case .group: return .mindMapTree
        case .cut, .copy, .paste, .color: return .copyClip
        }
    }

    private func performMenuAction(_ action: MenuAction) {
        switch action {
        case .add, .sibling:
            guard let node = primaryNode else { return }
            let scopedRoot = node.id == store.activeChildMindMapOwnerID || node.id == store.focusedBranchNodeID
            let parent = action == .add || scopedRoot ? node.id : node.parentID
            let siblingInsertIndex: Int? = {
                guard action == .sibling, !scopedRoot,
                      let canvas = controller.attachedNSView,
                      let index = canvas.currentSiblingIndex(of: node.id, parentID: node.parentID, in: store) else { return nil }
                return index + 1
            }()
            if let created = store.createNodeInteractive(
                title: action == .add || scopedRoot ? "新建子卡片" : "新建同级卡片",
                parentID: parent,
                undoActionName: action == .add ? "新建子卡片" : "新建同级卡片"
            ) {
                if let siblingInsertIndex {
                    store.reparentNode(nodeID: created.id, newParentID: parent, insertIndex: siblingInsertIndex)
                }
                controller.attachedNSView?.syncWithStore(store, forceRebuildLayout: true)
                controller.beginInlineEditingNode(created.id)
            }
        case .edit, .tag, .cloze:
            guard let node = primaryNode else { return }
            store.editingNodeID = node.id
            store.focusedNodeID = node.id
            store.isCardInspectorOpen = true
        case .inlineEdit:
            if let node = primaryNode { controller.beginInlineEditingNode(node.id) }
        case .color:
            withAnimation(.easeInOut(duration: 0.12)) { isColorPaletteExpanded.toggle() }
        case .copy:
            _ = copySelectionToPasteboard()
        case .cut:
            if copySelectionToPasteboard() {
                MarginUndoManager.shared.recordSnapshot(in: store, actionName: "剪切卡片")
                store.deleteNodes(ids: Set(selectedNodeIDs))
            }
        case .paste:
            pasteCardsFromPasteboard()
        case .link:
            store.mindMapToolMode = store.mindMapToolMode == .connectLink ? .select : .connectLink
            if store.mindMapToolMode == .connectLink { store.showToast("拖拽此卡片到目标卡片建立关联") }
        case .delete:
            MarginUndoManager.shared.recordSnapshot(in: store, actionName: "删除卡片")
            store.deleteNodes(ids: Set(selectedNodeIDs))
        case .focus:
            guard let node = primaryNode else { return }
            store.focusedBranchNodeID = store.focusedBranchNodeID == node.id ? nil : node.id
            store.layoutRefreshTrigger = UUID()
        case .childMap:
            if let node = primaryNode { store.enterChildMindMap(ownerNodeID: node.id) }
        case .frame:
            MarginUndoManager.shared.recordSnapshot(in: store, actionName: "新建脑图框")
            store.createFrame(title: "脑图框", nodeIDs: selectedNodeIDs, colorIndex: primaryColorIndex)
        case .collapse:
            guard let node = primaryNode else { return }
            MarginUndoManager.shared.recordSnapshot(in: store, actionName: "折叠/展开分支")
            store.toggleNodeCollapse(node.id)
        case .review:
            store.toggleNodesInReviewDeck(selectedNodeIDs)
        case .source:
            if let node = primaryNode { store.jumpToPDFSource(ofNodeID: node.id) }
        case .merge:
            performSafeMultiMerge()
        case .group:
            let rects = controller.attachedNSView?.snapshot.nodeRects ?? [:]
            if let created = store.groupNodesUnderNewParent(selectedNodeIDs, currentNodeRects: rects) {
                controller.attachedNSView?.syncWithStore(store, forceRebuildLayout: true)
                controller.beginInlineEditingNode(created.id)
            }
        }
    }

    @discardableResult
    private func copySelectionToPasteboard() -> Bool {
        MindMapCanvasClipboard.copy(nodeIDs: selectedNodeIDs, in: store)
    }

    private func pasteCardsFromPasteboard() {
        MindMapCanvasClipboard.paste(in: store, targetParent: primaryNode?.id)
        controller.attachedNSView?.syncWithStore(store, forceRebuildLayout: true)
    }


    private var hudDivider: some View {
        Rectangle()
            .fill(palette.darkFloatingHUDDivider.color)
            .frame(width: MarginTokens.Stroke.hairline, height: 15)
            .padding(.horizontal, 2)
    }

    private func hudIconButton<Icon: View>(
        isActive: Bool = false,
        activeTint: Color? = nil,
        tooltip: String,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        MN4DarkHUDIconButton(
            isActive: isActive,
            activeTint: activeTint ?? darkSurfaceTokens.accent.color,
            palette: palette,
            tooltip: tooltip,
            action: action,
            icon: icon
        )
    }

    private func hudActionButton<Content: View>(
        isHighlighted: Bool = false,
        tooltip: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        MN4DarkHUDActionButton(
            isHighlighted: isHighlighted,
            highlightTint: darkSurfaceTokens.accent.color,
            palette: palette,
            tooltip: tooltip,
            action: action,
            content: content
        )
    }

    private func performSafeMultiMerge() {
        guard let plan = AdvancedMindMapLayoutEngine.resolveSafeMergePlan(
            selectedIDs: selectedNodeIDs,
            preferredTargetID: store.focusedNodeID,
            in: store.nodes
        ) else {
            store.showToast("无法将父卡片合并进其子卡片")
            return
        }
        MarginUndoManager.shared.recordSnapshot(in: store, actionName: "合并卡片")
        store.mergeNodes(sourceIDs: plan.sourceIDs, intoTargetID: plan.targetID)
    }
}

private struct MN4DarkHUDIconButton<Icon: View>: View {
    let isActive: Bool
    let activeTint: Color
    let palette: MarginThemePalette
    let tooltip: String
    let action: () -> Void
    let icon: Icon

    @State private var isHovered: Bool = false

    init(
        isActive: Bool,
        activeTint: Color,
        palette: MarginThemePalette,
        tooltip: String,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) {
        self.isActive = isActive
        self.activeTint = activeTint
        self.palette = palette
        self.tooltip = tooltip
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) {
            icon
                .foregroundStyle(isActive ? activeTint : palette.darkFloatingHUDText.color)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .fill(
                            isActive
                                ? palette.darkFloatingHUDText.withOpacity(0.15).color
                                : (isHovered ? palette.darkFloatingHUDHover.color : Color.clear)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous))
        }
        .buttonStyle(MN4SubtlePressButtonStyle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.11)) {
                isHovered = hovering
            }
        }
        .mn4CanvasPointingHand()
        .help(tooltip)
    }
}

private struct MN4DarkHUDActionButton<Content: View>: View {
    let isHighlighted: Bool
    let highlightTint: Color
    let palette: MarginThemePalette
    let tooltip: String
    let action: () -> Void
    let content: Content

    @State private var isHovered: Bool = false

    init(
        isHighlighted: Bool,
        highlightTint: Color,
        palette: MarginThemePalette,
        tooltip: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.isHighlighted = isHighlighted
        self.highlightTint = highlightTint
        self.palette = palette
        self.tooltip = tooltip
        self.action = action
        self.content = content()
    }

    var body: some View {
        Button(action: action) {
            content
                .foregroundStyle(isHighlighted ? highlightTint : palette.darkFloatingHUDText.color)
                .padding(.horizontal, 6.5)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .fill(
                            isHighlighted
                                ? palette.darkFloatingHUDText.withOpacity(0.14).color
                                : (isHovered ? palette.darkFloatingHUDHover.color : Color.clear)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous))
        }
        .buttonStyle(MN4SubtlePressButtonStyle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.11)) {
                isHovered = hovering
            }
        }
        .mn4CanvasPointingHand()
        .help(tooltip)
    }
}

// MARK: - NSViewRepresentable Bridge (`MindMapInfiniteCanvasRepresentable`)

private struct MindMapInfiniteCanvasRepresentable: NSViewRepresentable {
    @ObservedObject var store: MarginWorkspaceStore
    @ObservedObject var controller: MindMapCanvasController

    func makeNSView(context: Context) -> MindMapInfiniteCanvasNSView {
        let view = MindMapInfiniteCanvasNSView(frame: .zero)
        view.controller = controller
        controller.canvasNSView = view
        view.syncWithStore(store, forceRebuildLayout: true)
        return view
    }

    func updateNSView(_ nsView: MindMapInfiniteCanvasNSView, context: Context) {
        nsView.controller = controller
        controller.canvasNSView = nsView
        nsView.syncWithStore(store)
    }
}

// MARK: - Interactive World Minimap Radar (`MindMapMinimapRadarView`)

private struct MindMapMinimapRadarView: View {
    @ObservedObject var store: MarginWorkspaceStore
    @ObservedObject var controller: MindMapCanvasController
    @ObservedObject var tracker: MindMapMinimapViewportTracker

    init(store: MarginWorkspaceStore, controller: MindMapCanvasController) {
        self.store = store
        self.controller = controller
        self.tracker = controller.minimapTracker
    }

    var body: some View {
        let _ = tracker.revision
        GeometryReader { geo in
            let size = geo.size
            Canvas { ctx, canvasSize in
                guard let nsView = controller.attachedNSView else { return }
                let snap = nsView.snapshot
                let wb = snap.worldBounds
                guard wb.width > 1, wb.height > 1 else { return }

                let pad: CGFloat = 8
                let availW = max(10, canvasSize.width - pad * 2)
                let availH = max(10, canvasSize.height - pad * 2)
                let scale = min(availW / wb.width, availH / wb.height)
                let ox = pad + (availW - wb.width * scale) * 0.5
                let oy = pad + (availH - wb.height * scale) * 0.5

                if let bgCG = nsView.minimapBackdropCGImage(canvasSize: canvasSize, themeKey: store.theme.rawValue) {
                    ctx.draw(
                        Image(decorative: bgCG, scale: 2.0),
                        in: CGRect(origin: .zero, size: canvasSize)
                    )
                }

                let visW = nsView.visibleWorldRect(marginScreenPts: 0)
                let vpRect = CGRect(
                    x: ox + (visW.minX - wb.minX) * scale,
                    y: oy + (visW.minY - wb.minY) * scale,
                    width: max(8, visW.width * scale),
                    height: max(6, visW.height * scale)
                ).intersection(CGRect(origin: .zero, size: canvasSize).insetBy(dx: 2, dy: 2))

                if !vpRect.isNull {
                    ctx.stroke(
                        Path(roundedRect: vpRect, cornerRadius: 2),
                        with: .color(store.palette.accent.color),
                        lineWidth: 1.4
                    )
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        panMinimap(at: value.location, in: size)
                    }
                    .onEnded { value in
                        panMinimap(at: value.location, in: size)
                    }
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.capsule, style: .continuous))
    }

    private func panMinimap(at location: CGPoint, in size: CGSize) {
        guard let nsView = controller.attachedNSView else { return }
        let wb = nsView.snapshot.worldBounds
        guard wb.width > 1, wb.height > 1 else { return }
        let pad: CGFloat = 8
        let availW = max(10, size.width - pad * 2)
        let availH = max(10, size.height - pad * 2)
        let scale = min(availW / wb.width, availH / wb.height)
        let ox = pad + (availW - wb.width * scale) * 0.5
        let oy = pad + (availH - wb.height * scale) * 0.5
        let wx = wb.minX + (location.x - ox) / max(0.0001, scale)
        let wy = wb.minY + (location.y - oy) / max(0.0001, scale)
        controller.panToWorldCenter(CGPoint(x: wx, y: wy))
    }
}

// MARK: - True In-Place Dual-Band MN4 Card Inline Editor (`CanvasNodeQuickEditOverlay`)

private struct CanvasNodeQuickEditOverlay: View {
    @ObservedObject var store: MarginWorkspaceStore
    let nodeID: String
    let anchorRect: CGRect?
    let viewportSize: CGSize
    let onDismiss: () -> Void

    @State private var title: String = ""
    @State private var bodyText: String = ""
    @State private var tagsText: String = ""
    @State private var colorIndex: Int = 0
    @State private var isOpenInspectorHovered: Bool = false
    @State private var isClozeHovered: Bool = false
    @State private var isDoneHovered: Bool = false
    @State private var measuredBodyHeight: CGFloat = 212
    @FocusState private var isTitleFocused: Bool
    @Environment(\.mindMapCanvasSnapshotRendering) private var isSnapshotRendering

    private var palette: MarginThemePalette { store.palette }

    var body: some View {
        let swatch = MarginTokens.swatch(colorIndex)
        let editorWidth: CGFloat = 304
        let bodyHeight = max(180, measuredBodyHeight)
        let arrowH = MarginTokens.Popover.arrowHeight
        let containerSize = CGSize(
            width: max(editorWidth + 48, viewportSize.width),
            height: max(bodyHeight + 48, viewportSize.height)
        )
        let containerBounds = CGRect(origin: .zero, size: containerSize)
        let effectiveAnchor: CGRect = anchorRect ?? CGRect(
            x: max(24, containerSize.width * 0.34),
            y: max(24, containerSize.height * 0.40),
            width: 180,
            height: 52
        )
        let preferredLinkEdge: MarginPopoverEdge = effectiveAnchor.midX < containerBounds.midX ? .leading : .trailing
        let resolved = MarginAnchoredPopoverLayout.resolve(
            anchor: effectiveAnchor,
            contentSize: CGSize(width: editorWidth + arrowH, height: bodyHeight + arrowH),
            containerBounds: containerBounds,
            preferredEdge: preferredLinkEdge,
            fallbackOrder: [preferredLinkEdge.opposite, .bottom, .top]
        )
        let bubbleW = resolved.resolvedEdge.isVertical ? editorWidth : editorWidth + arrowH
        let bubbleH = resolved.resolvedEdge.isVertical ? bodyHeight + arrowH : bodyHeight
        let bubbleOrigin: CGPoint = {
            switch resolved.resolvedEdge {
            case .trailing:
                return CGPoint(x: resolved.origin.x, y: resolved.center.y - bubbleH * 0.5)
            case .leading:
                return CGPoint(x: resolved.frame.maxX - bubbleW, y: resolved.center.y - bubbleH * 0.5)
            case .bottom:
                return CGPoint(x: resolved.center.x - bubbleW * 0.5, y: resolved.origin.y)
            case .top:
                return CGPoint(x: resolved.center.x - bubbleW * 0.5, y: resolved.frame.maxY - bubbleH)
            }
        }()
        let arrowSpan = resolved.resolvedEdge.isVertical ? bubbleW : bubbleH
        let rawArrowOffset = resolved.resolvedEdge.isVertical
            ? (effectiveAnchor.midX - bubbleOrigin.x)
            : (effectiveAnchor.midY - bubbleOrigin.y)
        let arrowMargin = min(MarginTokens.Popover.arrowEdgeMargin, arrowSpan * 0.45)
        let arrowOffset = max(arrowMargin, min(max(arrowMargin, arrowSpan - arrowMargin), rawArrowOffset))

        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Invisible click-outside catcher (ZERO full-screen black dimmer!)
            if !isSnapshotRendering {
                palette.primaryText.withOpacity(0.001).color
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { saveAndClose() }
            }

            MarginAnchoredPopoverBubble(
                palette: palette,
                placementEdge: resolved.resolvedEdge,
                arrowOffset: arrowOffset,
                cornerRadius: MarginTokens.Radius.panel,
                showsArrow: true,
                backgroundFill: palette.cardBackground.color
            ) {
                VStack(alignment: .leading, spacing: 0) {
                    // 1. Authentic MN4 Pastel Header Band with Live Title Input
                    HStack(spacing: 6) {
                        TextField("输入卡片标题…", text: $title)
                            .textFieldStyle(.plain)
                            .font(MarginTokens.Typography.cardTitle)
                            .foregroundStyle(palette.primaryText.color)
                            .focused($isTitleFocused)
                            .onSubmit { saveAndClose() }

                        Button {
                            guard saveChanges() else { return }
                            store.focusedNodeID = nodeID
                            store.isCardInspectorOpen = true
                            onDismiss()
                        } label: {
                            MN4CanvasHUDVectorGlyph(kind: .inspectorSidebarRight, size: 12.5, lineWidth: 1.35)
                                .foregroundStyle(isOpenInspectorHovered ? palette.primaryText.color : palette.secondaryText.color)
                                .frame(width: 22, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                        .fill(isOpenInspectorHovered ? palette.hoverFill.color : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            withAnimation(.easeOut(duration: 0.11)) {
                                isOpenInspectorHovered = hovering
                            }
                        }
                        .mn4CanvasPointingHand()
                        .help("在右侧卡片编辑器中打开完整批注/公式编辑")
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(MN4NodeCardRenderer.resolvedHeaderFill(for: swatch, palette: palette).color)

                    Rectangle()
                        .fill(MN4NodeCardRenderer.resolvedHeaderDivider(for: swatch, palette: palette).color)
                        .frame(height: MarginTokens.Stroke.hairline)

                    // 2. Card Body Editor + Cloze + Tags + Compact Swatches
                    VStack(alignment: .leading, spacing: 8) {
                        ZStack(alignment: .topLeading) {
                            if bodyText.isEmpty {
                                Text("补充摘录或笔记正文（支持 {{c1::挖空}}）…")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.mutedText.color)
                                    .padding(.top, 5)
                                    .padding(.leading, 4)
                                    .allowsHitTesting(false)
                            }
                            TextEditor(text: $bodyText)
                                .font(MarginTokens.Typography.cardBody)
                                .scrollContentBackground(.hidden)
                                .foregroundStyle(palette.primaryText.color)
                                .frame(height: 70)
                        }
                        .padding(4)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .fill(palette.subtleSurface.withOpacity(0.65).color)
                        )

                        HStack(spacing: 6) {
                            MarginMN4Icon(.libraryTag, size: 11, lineWidth: 1.35)
                                .foregroundStyle(palette.mutedText.color)
                            TextField("标签（空格分隔）", text: $tagsText)
                                .textFieldStyle(.plain)
                                .font(MarginTokens.Typography.cardMeta)
                                .foregroundStyle(palette.secondaryText.color)
                                .onSubmit { saveAndClose() }

                            Button {
                                let existingSpans = store.nodes.first(where: { $0.id == nodeID })?.excerptID
                                    .flatMap { store.database.getExcerpt(id: $0)?.clozeSpans } ?? []
                                let nextIdx = MarginWorkspaceStore.nextClozeIndex(
                                    in: title + "\n" + bodyText,
                                    existingSpans: existingSpans
                                )
                                bodyText += (bodyText.isEmpty ? "" : " ") + "{{c\(nextIdx)::重点}}"
                            } label: {
                                Text("+挖空")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(palette.accent.color)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(isClozeHovered ? palette.selectionFill.color : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                withAnimation(.easeOut(duration: 0.11)) {
                                    isClozeHovered = hovering
                                }
                            }
                            .mn4CanvasPointingHand()
                        }

                        // Compact 16-Color Strip + Done Button
                        HStack(spacing: 4) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 4) {
                                    ForEach(MarginTokens.highlightPalette) { item in
                                        Button {
                                            colorIndex = item.index
                                        } label: {
                                            MarginMN4SwatchDot(
                                                colorIndex: item.index,
                                                size: 14,
                                                isSelected: colorIndex == item.index,
                                                onDarkSurface: palette.isDark
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .mn4CanvasPointingHand()
                                    }
                                }
                            }

                            Button {
                                saveAndClose()
                            } label: {
                                Text("完成")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.onAccentForeground.color)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                            .fill(isDoneHovered ? palette.accent.withOpacity(0.88).color : palette.accent.color)
                                    )
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                withAnimation(.easeOut(duration: 0.11)) {
                                    isDoneHovered = hovering
                                }
                            }
                            .mn4CanvasPointingHand()
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(10)
                    .background(palette.cardBackground.color)
                }
                .frame(width: editorWidth)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear {
                                if abs(measuredBodyHeight - geo.size.height) > 1 {
                                    measuredBodyHeight = geo.size.height
                                }
                            }
                            .onChange(of: geo.size.height) { _, newHeight in
                                if abs(measuredBodyHeight - newHeight) > 1 {
                                    measuredBodyHeight = newHeight
                                }
                            }
                    }
                )
            }
            .preferredColorScheme(palette.isDark ? .dark : .light)
            .offset(x: bubbleOrigin.x, y: bubbleOrigin.y)
        }
        .onAppear {
            if let node = store.nodes.first(where: { $0.id == nodeID }) {
                title = node.title
                bodyText = node.bodyText
                tagsText = node.tags.joined(separator: " ")
                colorIndex = node.colorIndex
            }
            if !isSnapshotRendering {
                isTitleFocused = true
            }
        }
        .onExitCommand {
            isTitleFocused = false
            onDismiss()
        }
    }

    private func saveChanges() -> Bool {
        guard let oldNode = store.nodes.first(where: { $0.id == nodeID }) else {
            store.showToast("卡片已删除，无法保存")
            return false
        }
        var node = oldNode
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedTags = tagsText
            .components(separatedBy: CharacterSet(charactersIn: " ,，;；"))
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")) }
            .filter { !$0.isEmpty }
        let colorChanged = (node.colorIndex != colorIndex)
        guard node.title != trimmedTitle || node.bodyText != bodyText || colorChanged || node.tags != parsedTags else {
            return true
        }
        node.title = trimmedTitle
        node.bodyText = bodyText
        node.colorIndex = colorIndex
        node.tags = parsedTags
        guard store.syncNodeAndLinkedExcerpt(
            node, previousNode: oldNode, recordUndoActionName: "编辑脑图卡片"
        ) else { return false }
        store.layoutRefreshTrigger = UUID()
        return true
    }

    private func saveAndClose() {
        guard saveChanges() else { return }
        isTitleFocused = false
        onDismiss()
    }
}

// MARK: - Lightweight Mask-Free CrossLink Popover Overlay (`CanvasCrossLinkEditOverlay`)

private struct CanvasCrossLinkEditOverlay: View {
    @ObservedObject var store: MarginWorkspaceStore
    let linkID: String
    let anchorRect: CGRect?
    let viewportSize: CGSize
    let onDismiss: () -> Void

    @State private var label: String = ""
    @State private var style: CrossLinkStyle = .curvedArrow
    @State private var colorIndex: Int = 8
    @State private var isDeleteHovered: Bool = false
    @State private var isCancelHovered: Bool = false
    @State private var isDoneHovered: Bool = false
    @State private var measuredBodyHeight: CGFloat = 258
    @Environment(\.mindMapCanvasSnapshotRendering) private var isSnapshotRendering

    private var palette: MarginThemePalette { store.palette }

    var body: some View {
        let editorWidth: CGFloat = 332
        let bodyHeight = max(220, measuredBodyHeight)
        let arrowH = MarginTokens.Popover.arrowHeight
        let containerSize = CGSize(
            width: max(editorWidth + 48, viewportSize.width),
            height: max(bodyHeight + 48, viewportSize.height)
        )
        let containerBounds = CGRect(origin: .zero, size: containerSize)
        let effectiveAnchor: CGRect = anchorRect ?? CGRect(
            x: max(24, containerSize.width * 0.34),
            y: max(24, containerSize.height * 0.44),
            width: 72,
            height: 28
        )
        let preferredLinkEdge: MarginPopoverEdge = effectiveAnchor.midX < containerBounds.midX ? .leading : .trailing
        let resolved = MarginAnchoredPopoverLayout.resolve(
            anchor: effectiveAnchor,
            contentSize: CGSize(width: editorWidth + arrowH, height: bodyHeight + arrowH),
            containerBounds: containerBounds,
            preferredEdge: preferredLinkEdge,
            fallbackOrder: [preferredLinkEdge.opposite, .bottom, .top]
        )
        let bubbleW = resolved.resolvedEdge.isVertical ? editorWidth : editorWidth + arrowH
        let bubbleH = resolved.resolvedEdge.isVertical ? bodyHeight + arrowH : bodyHeight
        let bubbleOrigin: CGPoint = {
            switch resolved.resolvedEdge {
            case .trailing:
                return CGPoint(x: resolved.origin.x, y: resolved.center.y - bubbleH * 0.5)
            case .leading:
                return CGPoint(x: resolved.frame.maxX - bubbleW, y: resolved.center.y - bubbleH * 0.5)
            case .bottom:
                return CGPoint(x: resolved.center.x - bubbleW * 0.5, y: resolved.origin.y)
            case .top:
                return CGPoint(x: resolved.center.x - bubbleW * 0.5, y: resolved.frame.maxY - bubbleH)
            }
        }()
        let arrowSpan = resolved.resolvedEdge.isVertical ? bubbleW : bubbleH
        let rawArrowOffset = resolved.resolvedEdge.isVertical
            ? (effectiveAnchor.midX - bubbleOrigin.x)
            : (effectiveAnchor.midY - bubbleOrigin.y)
        let arrowMargin = min(MarginTokens.Popover.arrowEdgeMargin, arrowSpan * 0.45)
        let arrowOffset = max(arrowMargin, min(max(arrowMargin, arrowSpan - arrowMargin), rawArrowOffset))

        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !isSnapshotRendering {
                // Lightweight transparent click-outside layer (ZERO full-screen dark backdrop!)
                palette.primaryText.withOpacity(0.001).color
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { saveAndClose() }
            }

            MarginAnchoredPopoverBubble(
                palette: palette,
                placementEdge: resolved.resolvedEdge,
                arrowOffset: arrowOffset,
                cornerRadius: MarginTokens.Radius.panel,
                showsArrow: true,
                backgroundFill: palette.floatingBarBackground.color
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("编辑关联连线")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.primaryText.color)

                    TextField("连线说明标签（可选）", text: $label)
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.primaryText.color)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.subtleSurface.color)
                                .overlay(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                        .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                                )
                        )
                        .onSubmit { saveAndClose() }

                    // Calm, spacious arrow-style segmented control with crisp vector arrow glyphs
                    HStack(spacing: 3) {
                        ForEach([
                            (CrossLinkStyle.dashed, "虚线箭头"),
                            (CrossLinkStyle.curvedArrow, "单向箭头"),
                            (CrossLinkStyle.bidirectional, "双向箭头")
                        ], id: \.0) { opt in
                            let active = (style == opt.0)
                            Button {
                                style = opt.0
                            } label: {
                                HStack(spacing: 5) {
                                    MN4CrossLinkStyleGlyph(style: opt.0)
                                        .frame(width: 18, height: 11)
                                    Text(opt.1)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(active ? palette.accent.color : palette.secondaryText.color)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6.5)
                                .padding(.horizontal, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(active ? (palette.isDark ? palette.cardElevatedBackground.color : palette.cardBackground.color) : Color.clear)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(
                                                    active ? palette.accent.withOpacity(palette.isDark ? 0.55 : 0.45).color : Color.clear,
                                                    lineWidth: MarginTokens.Stroke.hairline
                                                )
                                        )
                                        .shadow(
                                            color: active ? Color.black.opacity(palette.isDark ? 0.28 : 0.08) : .clear,
                                            radius: active ? 2 : 0,
                                            x: 0,
                                            y: active ? 1 : 0
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .mn4CanvasPointingHand()
                        }
                    }
                    .padding(3)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.subtleSurface.color)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.cardBorder.withOpacity(0.75).color, lineWidth: MarginTokens.Stroke.hairline)
                            )
                    )

                    // Crisp 8x2 Inspector-style rounded swatch grid with high-contrast Light/Dark selection ring + checkmark
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 8) {
                        ForEach(MarginTokens.highlightPalette) { swatch in
                            let isSelected = (colorIndex == swatch.index)
                            let luma = 0.2126 * swatch.base.r + 0.7152 * swatch.base.g + 0.0722 * swatch.base.b
                            let checkInk: Color = luma > 0.62
                                ? Color(red: 0.12, green: 0.12, blue: 0.14)
                                : Color.white
                            Button {
                                colorIndex = swatch.index
                            } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(swatch.base.color)
                                        .frame(width: 24, height: 24)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(
                                                    palette.primaryText.withOpacity(palette.isDark ? 0.20 : 0.14).color,
                                                    lineWidth: 0.75
                                                )
                                        )
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10.5, weight: .bold))
                                            .foregroundStyle(checkInk)
                                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                            .strokeBorder(palette.accent.color, lineWidth: 2.0)
                                            .frame(width: 30, height: 30)
                                    }
                                }
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .mn4CanvasPointingHand()
                        }
                    }

                    HStack {
                        Button {
                            store.deleteCrossLink(id: linkID)
                            onDismiss()
                        } label: {
                            Text("删除")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.statusDanger.color)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4.5)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                        .fill(isDeleteHovered ? palette.statusDanger.withOpacity(0.12).color : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            withAnimation(.easeOut(duration: 0.11)) {
                                isDeleteHovered = hovering
                            }
                        }
                        .mn4CanvasPointingHand()

                        Spacer()

                        Button {
                            onDismiss()
                        } label: {
                            Text("取消")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(isCancelHovered ? palette.primaryText.color : palette.secondaryText.color)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                        .fill(isCancelHovered ? palette.hoverFill.color : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            withAnimation(.easeOut(duration: 0.11)) {
                                isCancelHovered = hovering
                            }
                        }
                        .mn4CanvasPointingHand()
                        .keyboardShortcut(.cancelAction)

                        Button {
                            saveAndClose()
                        } label: {
                            Text("完成")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.onAccentForeground.color)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                        .fill(isDoneHovered ? palette.accent.withOpacity(0.88).color : palette.accent.color)
                                )
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            withAnimation(.easeOut(duration: 0.11)) {
                                isDoneHovered = hovering
                            }
                        }
                        .mn4CanvasPointingHand()
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(14)
                .frame(width: editorWidth)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear {
                                if abs(measuredBodyHeight - geo.size.height) > 1 {
                                    measuredBodyHeight = geo.size.height
                                }
                            }
                            .onChange(of: geo.size.height) { _, newHeight in
                                if abs(measuredBodyHeight - newHeight) > 1 {
                                    measuredBodyHeight = newHeight
                                }
                            }
                    }
                )
            }
            .preferredColorScheme(palette.isDark ? .dark : .light)
            .offset(x: bubbleOrigin.x, y: bubbleOrigin.y)
        }
        .onAppear {
            if let link = store.crossLinks.first(where: { $0.id == linkID }) {
                label = link.label
                style = link.style
                colorIndex = link.colorIndex
            } else {
                colorIndex = store.activeColorIndex
            }
        }
    }

    private func saveAndClose() {
        if var link = store.crossLinks.first(where: { $0.id == linkID }) {
            link.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
            link.style = style
            link.colorIndex = colorIndex
            store.updateCrossLink(link)
        }
        onDismiss()
    }
}

private struct MN4CrossLinkStyleGlyph: View {
    let style: CrossLinkStyle

    var body: some View {
        Canvas { ctx, size in
            let midY = size.height * 0.5
            let leftX: CGFloat = 1.5
            let rightX: CGFloat = size.width - 1.5
            let head: CGFloat = 3.4

            var line = Path()
            line.move(to: CGPoint(x: style == .bidirectional ? leftX + 1.2 : leftX, y: midY))
            line.addLine(to: CGPoint(x: rightX - 1.2, y: midY))

            let strokeStyle: StrokeStyle = style == .dashed
                ? StrokeStyle(lineWidth: 1.35, lineCap: .round, dash: [2.4, 2.2])
                : StrokeStyle(lineWidth: 1.35, lineCap: .round)
            ctx.stroke(line, with: .foreground, style: strokeStyle)

            var rightHead = Path()
            rightHead.move(to: CGPoint(x: rightX - head, y: midY - head + 0.4))
            rightHead.addLine(to: CGPoint(x: rightX, y: midY))
            rightHead.addLine(to: CGPoint(x: rightX - head, y: midY + head - 0.4))
            ctx.stroke(rightHead, with: .foreground, style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))

            if style == .bidirectional {
                var leftHead = Path()
                leftHead.move(to: CGPoint(x: leftX + head, y: midY - head + 0.4))
                leftHead.addLine(to: CGPoint(x: leftX, y: midY))
                leftHead.addLine(to: CGPoint(x: leftX + head, y: midY + head - 0.4))
                ctx.stroke(leftHead, with: .foreground, style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

// MARK: - Lightweight Mask-Free MindMapFrame Editor Overlay (`CanvasFrameEditOverlay`)

private struct CanvasFrameEditOverlay: View {
    @ObservedObject var store: MarginWorkspaceStore
    let frameID: String
    let onDismiss: () -> Void

    @State private var title: String = ""
    @State private var colorIndex: Int = 7
    @State private var isDeleteHovered: Bool = false
    @State private var isCancelHovered: Bool = false
    @State private var isDoneHovered: Bool = false

    private var palette: MarginThemePalette { store.palette }

    var body: some View {
        ZStack {
            // Lightweight transparent click-outside layer (ZERO full-screen dark backdrop!)
            palette.primaryText.withOpacity(0.001).color
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { saveAndClose() }

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
                Text("编辑脑图框")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText.color)

                TextField("脑图框标题", text: $title)
                    .textFieldStyle(.plain)
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .fill(palette.subtleSurface.color)
                            .overlay(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.subtle)
                            )
                    )
                    .onSubmit { saveAndClose() }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 6) {
                    ForEach(MarginTokens.highlightPalette) { swatch in
                        Button {
                            colorIndex = swatch.index
                        } label: {
                            MarginMN4SwatchDot(
                                colorIndex: swatch.index,
                                size: 16,
                                isSelected: colorIndex == swatch.index,
                                onDarkSurface: palette.isDark
                            )
                            .frame(maxWidth: .infinity, minHeight: 22)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .mn4CanvasPointingHand()
                    }
                }

                HStack {
                    Button {
                        store.deleteFrame(id: frameID)
                        onDismiss()
                    } label: {
                        Text("删除外框")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.statusDanger.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                    .fill(isDeleteHovered ? palette.statusDanger.withOpacity(0.12).color : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(.easeOut(duration: 0.11)) {
                            isDeleteHovered = hovering
                        }
                    }
                    .mn4CanvasPointingHand()

                    Spacer()

                    Button {
                        onDismiss()
                    } label: {
                        Text("取消")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(isCancelHovered ? palette.primaryText.color : palette.secondaryText.color)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .fill(isCancelHovered ? palette.hoverFill.color : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(.easeOut(duration: 0.11)) {
                            isCancelHovered = hovering
                        }
                    }
                    .mn4CanvasPointingHand()
                    .keyboardShortcut(.cancelAction)

                    Button {
                        saveAndClose()
                    } label: {
                        Text("完成")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.onAccentForeground.color)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4.5)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .fill(isDoneHovered ? palette.accent.withOpacity(0.88).color : palette.accent.color)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(.easeOut(duration: 0.11)) {
                            isDoneHovered = hovering
                        }
                    }
                    .mn4CanvasPointingHand()
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
            .frame(width: 286)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.panel, style: .continuous)
                    .fill(palette.floatingBarBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.panel, style: .continuous)
                    .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
            )
            .mn4Shadow(MarginTokens.Elevation.popover(isDark: palette.isDark))
            .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .onAppear {
            if let f = store.frames.first(where: { $0.id == frameID }) {
                title = f.title
                colorIndex = f.colorIndex
            } else {
                colorIndex = store.activeColorIndex
            }
        }
    }

    private func saveAndClose() {
        if var f = store.frames.first(where: { $0.id == frameID }) {
            f.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            f.colorIndex = colorIndex
            store.updateFrame(f)
        }
        onDismiss()
    }
}


// MARK: - Production Editor Surfaces for Offscreen Snapshots

/// Creates the production canvas editors from existing workspace models.
/// Missing IDs return nil; no selection, model, or persistent preference is changed.
@MainActor
public enum MindMapCanvasSnapshotSurfaces {
    /// The caller sizes the host to viewportSize, matching the production canvas.
    /// State is seeded before the first render, without requesting title focus.
    public static func nodeEditor(
        store: MarginWorkspaceStore,
        nodeID: String,
        viewportSize: CGSize,
        anchorRect: CGRect? = nil
    ) -> AnyView? {
        guard let editor = CanvasNodeQuickEditOverlay(
            snapshotStore: store,
            nodeID: nodeID,
            anchorRect: anchorRect,
            viewportSize: viewportSize
        ) else { return nil }
        return AnyView(editor.environment(\.mindMapCanvasSnapshotRendering, true))
    }

    public static func crossLinkEditor(
        store: MarginWorkspaceStore,
        linkID: String,
        viewportSize: CGSize = .zero,
        anchorRect: CGRect? = nil
    ) -> AnyView? {
        guard let editor = CanvasCrossLinkEditOverlay(
            snapshotStore: store,
            linkID: linkID,
            anchorRect: anchorRect,
            viewportSize: viewportSize
        ) else { return nil }
        return AnyView(editor.environment(\.mindMapCanvasSnapshotRendering, true))
    }

    public static func frameEditor(
        store: MarginWorkspaceStore,
        frameID: String
    ) -> AnyView? {
        guard let editor = CanvasFrameEditOverlay(
            snapshotStore: store,
            frameID: frameID
        ) else { return nil }
        return AnyView(editor)
    }
}

private struct MindMapCanvasSnapshotRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var mindMapCanvasSnapshotRendering: Bool {
        get { self[MindMapCanvasSnapshotRenderingKey.self] }
        set { self[MindMapCanvasSnapshotRenderingKey.self] = newValue }
    }
}

// Extension initializers preserve the production memberwise initializers.
extension CanvasNodeQuickEditOverlay {
    @MainActor
    fileprivate init?(
        snapshotStore store: MarginWorkspaceStore,
        nodeID: String,
        anchorRect: CGRect?,
        viewportSize: CGSize
    ) {
        guard let node = store.nodes.first(where: { $0.id == nodeID }) else { return nil }
        self._store = ObservedObject(wrappedValue: store)
        self.nodeID = nodeID
        self.anchorRect = anchorRect
        self.viewportSize = viewportSize
        self.onDismiss = {}
        self._title = State(initialValue: node.title)
        self._bodyText = State(initialValue: node.bodyText)
        self._tagsText = State(initialValue: node.tags.joined(separator: " "))
        self._colorIndex = State(initialValue: node.colorIndex)
    }
}

extension CanvasCrossLinkEditOverlay {
    @MainActor
    fileprivate init?(
        snapshotStore store: MarginWorkspaceStore,
        linkID: String,
        anchorRect: CGRect?,
        viewportSize: CGSize
    ) {
        guard let link = store.crossLinks.first(where: { $0.id == linkID }) else { return nil }
        self._store = ObservedObject(wrappedValue: store)
        self.linkID = linkID
        self.anchorRect = anchorRect
        self.viewportSize = viewportSize
        self.onDismiss = {}
        self._label = State(initialValue: link.label)
        self._style = State(initialValue: link.style)
        self._colorIndex = State(initialValue: link.colorIndex)
    }
}

extension CanvasFrameEditOverlay {
    @MainActor
    fileprivate init?(snapshotStore store: MarginWorkspaceStore, frameID: String) {
        guard let frame = store.frames.first(where: { $0.id == frameID }) else { return nil }
        self._store = ObservedObject(wrappedValue: store)
        self.frameID = frameID
        self.onDismiss = {}
        self._title = State(initialValue: frame.title)
        self._colorIndex = State(initialValue: frame.colorIndex)
    }
}
