import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import MindMapCore
import MindMapCodec
import MindMapCanvas

@MainActor private struct CanvasHost: NSViewRepresentable {
    @ObservedObject var store: MindStore
    let isVisible: Bool
    let hostSurface: CanvasHostSurface?
    let trailingInspectorInset: CGFloat
    func makeNSView(context:Context)->MapCanvas {
        let view=MapCanvas(frame:.zero)
        view.identifier = NSUserInterfaceItemIdentifier("mindmap.map.canvas")
        view.workspaceRole = .map
        // Leave a quiet band below the native minimap for the floating controls.
        // Zen and other independent canvas hosts keep the default zero inset.
        view.overlayBottomInset = 48
        view.trailingInspectorInset = trailingInspectorInset
        view.isHidden = !isVisible
        view.hostSurface = hostSurface
        view.store=store
        return view
    }
    func updateNSView(_ nsView:MapCanvas,context:Context) {
        let wasHidden = nsView.isHidden
        nsView.overlayBottomInset = 48
        if abs(nsView.trailingInspectorInset - trailingInspectorInset) > 0.5 {
            nsView.trailingInspectorInset = trailingInspectorInset
        }
        nsView.isHidden = !isVisible
        if nsView.hostSurface != hostSurface {
            nsView.hostSurface = hostSurface
        }
        nsView.store=store
        nsView.refresh()
        if wasHidden && !nsView.isHidden {
            WorkspaceTransientRouting.restoreCanvasFocus(in: nsView.window, store: store)
        }
    }
}

/// Optional host-supplied controls embedded directly inside `WorkspaceView`'s
/// unified compact toolbar row (e.g. AexusReader's Study Mode 34pt bar).
public struct WorkspaceEmbeddedHostControls {
    public let toolbarHeight: CGFloat
    public let localizedChinese: Bool
    public let onSidePanelRequiredWidthChanged: ((CGFloat) -> Void)?
    public let leading: AnyView
    public let trailing: AnyView

    public init(
        toolbarHeight: CGFloat = 34,
        localizedChinese: Bool = true,
        onSidePanelRequiredWidthChanged: ((CGFloat) -> Void)? = nil,
        @ViewBuilder leading: () -> some View,
        @ViewBuilder trailing: () -> some View
    ) {
        self.toolbarHeight = toolbarHeight
        self.localizedChinese = localizedChinese
        self.onSidePanelRequiredWidthChanged = onSidePanelRequiredWidthChanged
        self.leading = AnyView(leading())
        self.trailing = AnyView(trailing())
    }
}
public extension Notification.Name {
    static let mindMapAction = Notification.Name("AexusMindAction")
    static let xmindOpenURL = Notification.Name("AexusMindOpenURL")
    static let xmindWorkspaceError = Notification.Name("AexusMindWorkspaceError")
}

private struct WorkspaceInsertAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next=nextValue() {value=next}
    }
}
@MainActor public struct WorkspaceView: View {
    private struct ExportRequest {
        let book: Workbook
        let format: String
        let scale: Double
        let transparent: Bool
        let sheetID: UUID?
        let branchID: UUID?
        let filename: String
        let window: NSWindow
    }

    private struct GallerySelectionRequest {
        let book: Workbook?
        let append: Bool
        weak var window: NSWindow?
    }

    @ObservedObject var store: MindStore
    @StateObject private var textHistory=WorkspaceTextHistory()
    @StateObject private var derivedContent=WorkspaceDerivedContent()
    @StateObject private var liveCode: LiveCodeController
    @State private var inspector=true
    @State private var latchedFloatingSidePanel: Bool? = nil
    @State private var outline=false
    @State private var codeVisible=false
    @State private var codePaneFraction: CGFloat = 0.42
    @State private var codeDragStartFraction: CGFloat? = nil
    @State private var workspaceViewportWidth: CGFloat = 0
    @State private var toastMessage: String? = nil
    @State private var toastTask: Task<Void, Never>? = nil
    @State private var mode:String?=nil
    @State private var search=false
    @State private var replacement=""
    @State private var searchOptions=WorkspaceDerivedContent.SearchOptions()
    @State private var activeQuickPopover:TopicQuickPopoverKind?=nil
    @State private var activeQuickPopoverTopicID:UUID?=nil
    @State private var quickPopoverInitialLinkMode:Int?=nil
    @State private var iconDrawerTab=0 // 0 = Marker, 1 = Sticker
    @State private var iconSearchQuery=""
    @AppStorage("aexus.recentMarkers") private var recentMarkersRaw=""
    @State private var renameID:UUID?=nil
    @State private var sheetName=""
    @State private var errorText:String?=nil
    @State private var showExport=false
    @State private var pendingExport:ExportRequest?
    @State private var exportScope="sheet" // "sheet", "all", "branch"
    @State private var galleryPresented=false
    @State private var pendingGallerySelection:GallerySelectionRequest?
    @State private var galleryForSheet=false
    @State private var gallerySearchRequest=0
    @State private var tasksVisible=false
    @State private var taskSearchRequest=0
    @State private var detailsPresented=false
    @State private var snapshotDetailsPresented=false
    @State private var markerPresented=false
    @State private var detailsTab="Notes"
    @State private var insertPresented=false
    @State private var sheetPresented=false
    @State private var zoomPresented=false
    @State private var welcomePresented=false
    private let snapshotScene: String
    private let documentActions: WorkspaceDocumentActions?
    private let embeddedOutline: Binding<Bool>?
    private let embeddedInspector: Binding<Bool>?
    private let embeddedHostControls: WorkspaceEmbeddedHostControls?
    // Only an actual document shell may replace the workspace's own Home control.
    private let homeNavigationProvidedByShell:Bool
    @State private var exportScale=2.0
    @State private var transparent=false
    @State private var exportFormat="png"
    @FocusState private var searchFocused:Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.mindMapLocalizedChinese) private var envLocalizedChinese

    public init(store:MindStore,snapshotScene:String="map",documentActions:WorkspaceDocumentActions?=nil,
                homeNavigationProvidedByShell:Bool=false, embeddedOutline: Binding<Bool>? = nil,
                embeddedInspector: Binding<Bool>? = nil,
                embeddedHostControls: WorkspaceEmbeddedHostControls? = nil) {
        self.store=store
        self.snapshotScene=snapshotScene
        self.documentActions=documentActions
        self.embeddedOutline=embeddedOutline
        self.embeddedInspector=embeddedInspector
        self.embeddedHostControls=embeddedHostControls
        self.homeNavigationProvidedByShell=homeNavigationProvidedByShell
        let presentationScene = snapshotScene == "pitch-notes" ? "pitch" : snapshotScene
        let isCodeScene = snapshotScene == "code" || snapshotScene == "code-mermaid"
        let initialCodeLang: MindCodeLanguage = snapshotScene == "code-mermaid" ? .mermaid : .markdown
        _liveCode = StateObject(wrappedValue: LiveCodeController(
            initialLanguage: initialCodeLang,
            initialSheet: isCodeScene ? store.sheet : nil
        ))
        let explicitInspectorScene = ["style", "inspector-map", "inspector-skeleton", "skeleton", "theme"].contains(presentationScene)
        let initialInspector = embeddedInspector?.wrappedValue
            ?? (explicitInspectorScene || (embeddedOutline == nil && !["outline","pitch","zen","code","code-mermaid"].contains(presentationScene)))
        _inspector=State(initialValue:initialInspector)
        _outline=State(initialValue:embeddedOutline?.wrappedValue ?? (snapshotScene=="outline"))
        _codeVisible=State(initialValue:isCodeScene)
        _tasksVisible=State(initialValue:snapshotScene=="tasks")
        _mode=State(initialValue:["pitch","zen"].contains(presentationScene) ? presentationScene:nil)
        _search=State(initialValue:snapshotScene=="search")
        _insertPresented=State(initialValue:snapshotScene=="insert")
        _markerPresented=State(initialValue:snapshotScene=="marker")
        let detailScene=["details":"Notes","image":"Media","media":"Media","equation":"Media","links":"Links","task":"Task","task-details":"Task","boundary-details":"Boundaries"][snapshotScene]
        _detailsTab=State(initialValue:detailScene ?? (snapshotScene=="marker" ? "Markers":"Notes"))
        _snapshotDetailsPresented=State(initialValue:detailScene != nil)
        _activeQuickPopover=State(initialValue:snapshotScene=="notes" ? .notes : nil)
        _welcomePresented=State(initialValue:snapshotScene=="welcome")
    }
    private var inspectorSection:String {
        if ["skeleton","inspector-skeleton"].contains(snapshotScene) { return "skeleton" }
        if snapshotScene=="inspector-map" {return "map"}
        if snapshotScene=="theme" {return "theme"}
        return "style"
    }
    private var mapCanvasVisible:Bool {
        !welcomePresented && !galleryPresented && mode == nil && !tasksVisible && !outline
    }
    private var sidePanelActiveInMapMode: Bool {
        (markerPresented || inspector) && mode == nil && !tasksVisible && !outline
    }
    private var codePaneActiveInMapMode: Bool {
        codeVisible && mode == nil && !tasksVisible && !outline
    }
    private func publishSidePanelRequiredWidth() {
        let required: CGFloat
        if sidePanelActiveInMapMode {
            required = MindMapTheme.Layout.minimumPaneWidthWithSidePanel
        } else if codePaneActiveInMapMode {
            required = MindMapTheme.Layout.minimumPaneWidthWithLiveCode
        } else {
            required = 0
        }
        embeddedHostControls?.onSidePanelRequiredWidthChanged?(required)
    }

    /// Computes the unobstructed map canvas width used to position the floating zoom HUD
    /// so it stays anchored to the bottom-right corner of the visible map canvas even in Live Code mode.
    static func unobstructedCanvasWidth(
        contentWidth: CGFloat,
        codePaneActive: Bool,
        codePaneWidth: CGFloat,
        dividerWidth: CGFloat,
        floatingTrailingReserve: CGFloat
    ) -> CGFloat {
        let mapCanvasWidth = max(0, contentWidth - (codePaneActive ? (codePaneWidth + dividerWidth) : 0))
        return max(0, mapCanvasWidth - floatingTrailingReserve)
    }
    public var body:some View {
        VStack(spacing:0) {
            toolbarStrip.snapshotGeometry("toolbar").zIndex(10)
            horizontalRule
            GeometryReader { workspaceGeo in
                let split = embeddedOutline != nil && workspaceGeo.size.width < 770
                let sidePanelVisible = (markerPresented || inspector) && mode == nil && !tasksVisible && !outline
                let hostBorrowsWidth = embeddedHostControls?.onSidePanelRequiredWidthChanged != nil
                let effectiveSidePanelPaneWidth = hostBorrowsWidth
                    ? max(workspaceGeo.size.width, MindMapTheme.Layout.minimumPaneWidthWithSidePanel)
                    : workspaceGeo.size.width
                let computedFloating = effectiveSidePanelPaneWidth < MindMapTheme.Layout.inlineInspectorMinPaneWidth
                let useFloatingSidePanel: Bool = {
                    guard sidePanelVisible else { return false }
                    if let latched = latchedFloatingSidePanel {
                        // Keep presentation mode stable throughout a borrow/restore glide
                        // so InspectorView never pops or remounts mid-slide.
                        if hostBorrowsWidth { return latched }
                        let hysteresis: CGFloat = 48
                        if latched && workspaceGeo.size.width < MindMapTheme.Layout.inlineInspectorMinPaneWidth + hysteresis {
                            return true
                        }
                        if !latched && workspaceGeo.size.width > MindMapTheme.Layout.inlineInspectorMinPaneWidth - hysteresis {
                            return false
                        }
                    }
                    return computedFloating
                }()
                let floatingInset = MindMapTheme.Layout.floatingInspectorInset
                let floatingPanelWidth = min(
                    MindMapTheme.Layout.floatingInspectorWidth,
                    max(200, workspaceGeo.size.width - floatingInset * 2)
                )
                let floatingTrailingReserve: CGFloat = useFloatingSidePanel
                    ? (floatingPanelWidth + floatingInset * 2) : 0
                let inlineInspectorWidth: CGFloat = (sidePanelVisible && !useFloatingSidePanel)
                    ? MindMapTheme.Layout.inlineInspectorWidth : 0
                let contentWidth = max(split ? 1 : 400, workspaceGeo.size.width - inlineInspectorWidth)
                let minimumCodeWidth: CGFloat = split ? min(280, contentWidth * 0.48) : 280
                let clampedCodeWidth = min(max(minimumCodeWidth, contentWidth * codePaneFraction),
                                           max(minimumCodeWidth, contentWidth * 0.65))
                let isCodeSplitActive = codeVisible && mode == nil && !tasksVisible && !outline
                let codeDividerWidth = MindMapTheme.hairline(for: displayScale)
                HStack(spacing:0) {
                    if isCodeSplitActive {
                        LiveCodeEditorPane(
                            store: store,
                            controller: liveCode,
                            paneWidth: clampedCodeWidth,
                            onCopyMarkdown: { copyAsMarkdown() },
                            onCopyMermaid: { copyAsMermaid() },
                            onCopyPNG: { transparent in copyAsPNG(transparent: transparent) },
                            onCopySVG: { copyAsSVG() },
                            onExportQuick: { fmt in quickExport(format: fmt) },
                            onMoreExportOptions: { perform("export") },
                            onToast: { showToast($0) },
                            onError: { reportError($0) },
                            onEscape: { restoreCanvasFocus(force: true) }
                        )
                        .frame(width: clampedCodeWidth)
                        .transition(canAnimateInterface ? .move(edge: .leading).combined(with: .opacity) : .identity)

                        LiveCodeSplitDivider(
                            onDragChanged: { deltaX in
                                if codeDragStartFraction == nil {
                                    codeDragStartFraction = codePaneFraction
                                }
                                let baseWidth = contentWidth * (codeDragStartFraction ?? codePaneFraction)
                                let proposed = baseWidth + deltaX
                                let minFrac = min(0.65, minimumCodeWidth / max(1, contentWidth))
                                codePaneFraction = min(0.65, max(minFrac, proposed / max(1, contentWidth)))
                            },
                            onDragEnded: {
                                codeDragStartFraction = nil
                            }
                        )
                    }

                    ZStack(alignment:.topTrailing) {
                    // Keep the native map and its private camera alive across modes.
                    // Native isHidden prevents input and inactive canvas replay.
                    CanvasHost(
                        store:store,
                        isVisible:mapCanvasVisible,
                        hostSurface:surface?.canvasHostSurface(localizedChinese: isLocalizedChinese),
                        trailingInspectorInset:floatingTrailingReserve
                    )
                        .clipped()
                        .allowsHitTesting(mapCanvasVisible)
                        .accessibilityHidden(!mapCanvasVisible)
                        .overlay {
                            if mapCanvasVisible {
                                Color.clear.snapshotGeometry("canvas")
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                    if mode == nil && tasksVisible {
                        TaskBoardView(store:store,onReveal:{
                            guard switchWorkspaceMode("map") else { return }
                            if let id=store.selectedID { revealSearchMatch(id) }
                        },searchRequest:taskSearchRequest,onClose:{
                            _ = switchWorkspaceMode("map")
                        })
                        .transition(canAnimateInterface ? .opacity : .identity)
                    } else if mode == nil && outline {
                        OutlineView(store:store,onClose:{ _ = switchWorkspaceMode("map") })
                            .transition(canAnimateInterface ? .opacity : .identity)
                    }
                    if search && mode == nil && !tasksVisible && !welcomePresented && !galleryPresented {
                        searchPanel.snapshotGeometry("search.panel")
                            .padding(.top, MindMapTheme.Spacing.md)
                            .padding(.leading, MindMapTheme.Spacing.md)
                            .padding(.bottom, MindMapTheme.Spacing.md)
                            .padding(.trailing, MindMapTheme.Spacing.md + floatingTrailingReserve)
                            .transition(floatingPanelTransition)
                            .zIndex(3)
                    }
                    if let quickKind = activeQuickPopover, mode == nil && !tasksVisible && !welcomePresented && !galleryPresented {
                        TopicQuickPopoverCard(
                            store: store,
                            kind: quickKind,
                            initialLinkMode: quickPopoverInitialLinkMode,
                            onClose: {
                                activeQuickPopover = nil
                                activeQuickPopoverTopicID = nil
                                quickPopoverInitialLinkMode = nil
                                restoreCanvasFocus(force: true)
                            },
                            onOpenAllDetails: {
                                let tab = quickKind == .hyperlink ? "Links" : quickKind == .equation ? "Media" : "Notes"
                                activeQuickPopover = nil
                                activeQuickPopoverTopicID = nil
                                quickPopoverInitialLinkMode = nil
                                showDetails(tab)
                            }
                        )
                        .padding(.top, MindMapTheme.Spacing.md)
                        .padding(.leading, MindMapTheme.Spacing.md)
                        .padding(.bottom, MindMapTheme.Spacing.md)
                        .padding(.trailing, MindMapTheme.Spacing.md + floatingTrailingReserve)
                        .transition(floatingPanelTransition)
                        .zIndex(4)
                    }
                    if useFloatingSidePanel {
                        Group {
                            if markerPresented {
                                markerDrawerContent(floating: true)
                                    .snapshotGeometry("marker")
                            } else {
                                InspectorView(store:store,snapshotSection:inspectorSection,floating:true)
                                    .snapshotGeometry("inspector")
                            }
                        }
                        .frame(width: floatingPanelWidth)
                        .frame(maxHeight: .infinity)
                        .background {
                            let panelShape = RoundedRectangle(
                                cornerRadius: MindMapTheme.Layout.floatingInspectorCornerRadius,
                                style: .continuous
                            )
                            if surface != nil {
                                panelShape
                                    .fill(.ultraThinMaterial)
                                    .overlay(panelShape.fill(surface.panel.opacity(0.88)))
                            } else {
                                panelShape
                                    .fill(.ultraThinMaterial)
                                    .overlay(panelShape.fill(MindMapTheme.panel.opacity(0.88)))
                            }
                        }
                        .clipShape(RoundedRectangle(
                            cornerRadius: MindMapTheme.Layout.floatingInspectorCornerRadius,
                            style: .continuous
                        ))
                        .overlay {
                            RoundedRectangle(
                                cornerRadius: MindMapTheme.Layout.floatingInspectorCornerRadius,
                                style: .continuous
                            )
                            .strokeBorder(surface.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                            .allowsHitTesting(false)
                        }
                        .shadow(
                            color: Color.black.opacity(surface?.isDark == true ? 0.34 : 0.14),
                            radius: MindMapTheme.Shadow.floatingRadius,
                            y: MindMapTheme.Shadow.floatingY
                        )
                        .padding(.top, floatingInset)
                        .padding(.trailing, floatingInset)
                        .padding(.bottom, floatingInset)
                        .transition(sidePanelTransition)
                        .zIndex(6)
                    }
                }
                .overlay(alignment:.bottomLeading) {
                    if mapCanvasVisible {
                        let unobstructedWidth = Self.unobstructedCanvasWidth(
                            contentWidth: contentWidth,
                            codePaneActive: isCodeSplitActive,
                            codePaneWidth: clampedCodeWidth,
                            dividerWidth: codeDividerWidth,
                            floatingTrailingReserve: floatingTrailingReserve
                        )
                        let hudInset = useFloatingSidePanel ? floatingInset : MindMapTheme.Spacing.md
                        let compactHUD = (unobstructedWidth - hudInset * 2) < MindMapTheme.Layout.compactCanvasControlsThreshold
                        HStack(alignment:.bottom, spacing: MindMapTheme.Spacing.xs) {
                            if store.focusID != nil {
                                focusExitControl(compact: compactHUD)
                                    .transition(canAnimateInterface
                                        ? .opacity.combined(with:.offset(y:6)) : .identity)
                                Spacer(minLength: compactHUD ? MindMapTheme.Spacing.xs : MindMapTheme.Spacing.sm)
                            } else {
                                Spacer(minLength:0)
                            }
                            canvasControls(compact: compactHUD)
                        }
                        .padding(.horizontal, hudInset)
                        .padding(.bottom, MindMapTheme.Spacing.md)
                        .frame(width: unobstructedWidth, alignment: .trailing)
                        .clipped()
                        .animation(interfaceAnimation(MindMapMotion.panel), value: floatingTrailingReserve)
                        .animation(interfaceAnimation(MindMapMotion.panel), value: compactHUD)
                        .transition(canAnimateInterface ? .opacity : .identity)
                    }
                }
                .animation(interfaceAnimation(MindMapMotion.panel),value:search)
                .animation(interfaceAnimation(MindMapMotion.panel),value:activeQuickPopover)
                .animation(interfaceAnimation(MindMapMotion.panel),value:useFloatingSidePanel)
                .animation(interfaceAnimation(MindMapMotion.fade),value:outline)
                .animation(interfaceAnimation(MindMapMotion.fade),value:tasksVisible)
                .animation(interfaceAnimation(MindMapMotion.panel),value:store.focusID != nil)

                if !useFloatingSidePanel {
                    if markerPresented && mode == nil && !tasksVisible && !outline {
                        verticalRule
                        markerDrawer
                            .frame(width:inlineInspectorWidth).snapshotGeometry("marker")
                            .transition(sidePanelTransition)
                    } else if inspector && mode == nil && !tasksVisible && !outline {
                        verticalRule
                        InspectorView(store:store,snapshotSection:inspectorSection)
                            .frame(width:inlineInspectorWidth).snapshotGeometry("inspector")
                            .transition(sidePanelTransition)
                    }
                }
            }
            .onChange(of: workspaceGeo.size.width) { _, newWidth in
                workspaceViewportWidth = newWidth
            }
            .onChange(of: sidePanelVisible) { _, visible in
                if visible {
                    latchedFloatingSidePanel = computedFloating
                } else {
                    latchedFloatingSidePanel = nil
                }
            }
            .onAppear {
                workspaceViewportWidth = workspaceGeo.size.width
                if sidePanelVisible {
                    latchedFloatingSidePanel = computedFloating
                }
            }
            .animation(interfaceAnimation(MindMapMotion.panel),value:markerPresented)
            .animation(interfaceAnimation(MindMapMotion.panel),value:inspector)
            .animation(interfaceAnimation(MindMapMotion.panel),value:tasksVisible)
            .animation(interfaceAnimation(MindMapMotion.panel),value:outline)
            .animation(interfaceAnimation(MindMapMotion.panel),value:codeVisible)
            }
            .overlay(alignment: .bottom) {
                if let toastMessage {
                    WorkspaceToastPill(message: toastMessage)
                        .padding(.bottom, 16)
                        .transition(canAnimateInterface ? .opacity.combined(with: .offset(y: 8)) : .identity)
                        .zIndex(20)
                }
            }
            .animation(interfaceAnimation(MindMapMotion.panel), value: toastMessage)
            horizontalRule
            footer.snapshotGeometry("footer")
        }
        .background(chromeBackground)
        .foregroundStyle(surface.primaryText)
        .tint(surface.selection)
        .accentColor(surface.selection)
        .environment(\.mindMapLocalizedChinese, isLocalizedChinese)
        .environment(\.xmindEmbeddedWorkspace, embeddedHostControls != nil || embeddedOutline != nil)
        .background {
            if documentActions == nil && embeddedOutline == nil {
                WorkspaceWindowChrome(
                    background:chromeBackground,
                    title:store.fileURL?.deletingPathExtension().lastPathComponent ?? (isLocalizedChinese ? "未命名 — Aexus Reader" : "Untitled — Aexus Reader"),
                    isDocumentEdited:store.isDirty,
                    representedURL:store.fileURL
                )
                    .frame(width:0,height:0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .background {
            WorkspaceTransientObserver(
                store:store,
                onDismiss:{ dismissDeepestTransient(allowFocusFallback:false) },
                onAction:{ perform($0) },
                onOpenURL:{ url in if documentActions == nil { openURL(url) } },
                onCommitInput:{
                    finishRename()
                    if codeVisible { liveCode.flushPendingSync(store: store) }
                }
            )
                .frame(width:0,height:0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(minWidth:embeddedOutline == nil ? 1010 : 0,
               minHeight:homeNavigationProvidedByShell ? 0 : 560)
        .overlayPreferenceValue(WorkspaceInsertAnchor.self) { anchor in
            if insertPresented {
                GeometryReader { geometry in
                    let r=anchor.map { geometry[$0] } ?? CGRect(x:476,y:0,width:54,height:56)
                    ZStack(alignment:.topLeading) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { insertPresented=false }
                        insertPanel.snapshotGeometry("insert.popover")
                            .padding(.leading,max(8,min(geometry.size.width-232,r.midX-112)))
                            .padding(.top,r.maxY+MindMapTheme.Spacing.xxs)
                            .transition(floatingPanelTransition)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(interfaceAnimation(MindMapMotion.panel),value:insertPresented)
        .overlay {
            if let mode {
                PresentationView(store:store,zen:mode=="zen",
                                 initialNotes:snapshotScene=="pitch-notes",
                                 close:{ _ = closePresentation() })
                    .environment(\.mindMapLocalizedChinese, isLocalizedChinese)
                    .transition(.opacity)
            }
        }
        .animation(interfaceAnimation(MindMapMotion.fade),value:mode)
        .overlay {
            if welcomePresented {
                galleryContent.frame(maxWidth:.infinity,maxHeight:.infinity)
                    .background(MindMapTheme.canvas).snapshotGeometry("welcome")
                    .transition(canAnimateInterface ? .opacity : .identity)
            }
        }
        .animation(interfaceAnimation(MindMapMotion.panel),value:welcomePresented)
        .overlay {
            if snapshotDetailsPresented {
                ZStack {
                    Color.black.opacity(0.14).contentShape(Rectangle())
                    TopicDetailsView(store:store,initialTab:detailsTab,onClose:{snapshotDetailsPresented=false})
                        .environment(\.mindMapLocalizedChinese, isLocalizedChinese)
                        .clipShape(RoundedRectangle(cornerRadius:MindMapTheme.Radius.popover))
                        .overlay(RoundedRectangle(cornerRadius:MindMapTheme.Radius.popover)
                            .strokeBorder(MindMapTheme.border,lineWidth:MindMapTheme.Stroke.hairline))
                        .shadow(color:MindMapTheme.shadow,radius:MindMapTheme.Shadow.radius,y:MindMapTheme.Shadow.y)
                }.snapshotGeometry("details.overlay")
            }
        }
        .alert("Aexus Reader",isPresented:Binding(get:{NSApp?.activationPolicy() != .prohibited && errorText != nil},set:{if !$0{errorText=nil}})) {Button(isLocalizedChinese ? "好" : "OK",role:.cancel){errorText=nil}} message:{Text(errorText ?? "")}
        .sheet(isPresented:$showExport,onDismiss:completeExport){exportDialog.environment(\.mindMapLocalizedChinese, isLocalizedChinese)}
        .sheet(isPresented:$galleryPresented,onDismiss:completeGallerySelection){galleryContent.environment(\.mindMapLocalizedChinese, isLocalizedChinese)}
        .sheet(isPresented:$detailsPresented){TopicDetailsView(store:store,initialTab:detailsTab).environment(\.mindMapLocalizedChinese, isLocalizedChinese)}
        .onAppear{
            textHistory.start(store:store)
            if codeVisible { liveCode.enterCodeMode(store: store) }
            syncWorkspaceMode()
            publishSidePanelRequiredWidth()
        }
        .onDisappear{
            textHistory.stop()
            liveCode.exitCodeMode()
            toastTask?.cancel();toastTask=nil;pendingExport=nil;pendingGallerySelection=nil
            embeddedHostControls?.onSidePanelRequiredWidthChanged?(0)
        }
        .onChange(of: sidePanelActiveInMapMode) { _, _ in
            publishSidePanelRequiredWidth()
        }
        .onChange(of: codePaneActiveInMapMode) { _, _ in
            publishSidePanelRequiredWidth()
        }
        .onChange(of: inspector) { _, isOpen in
            if embeddedInspector?.wrappedValue != isOpen {
                embeddedInspector?.wrappedValue = isOpen
            }
        }
        .onChange(of: embeddedInspector?.wrappedValue) { _, requested in
            if let requested, requested != inspector {
                if requested { markerPresented = false }
                inspector = requested
            }
        }
        .onChange(of:welcomePresented){_,_ in syncWorkspaceMode()}
        .onChange(of:mode){_,_ in syncWorkspaceMode()}
        .onChange(of:outline){_,_ in syncWorkspaceMode()}
        .onChange(of:codeVisible){_,isOpen in
            if isOpen {
                liveCode.enterCodeMode(store: store)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(80))
                    store.fitRequest += 1
                }
            } else {
                liveCode.exitCodeMode()
            }
            syncWorkspaceMode()
        }
        .onChange(of:tasksVisible){_,_ in syncWorkspaceMode()}
        .onChange(of:galleryPresented){_,_ in syncWorkspaceMode()}
        .onChange(of:store.revision){_,_ in
            if codeVisible { liveCode.syncFromStore(store) }
        }
        .onChange(of:store.sheetIndex){_,_ in
            if codeVisible { liveCode.syncFromStore(store, force: true) }
        }
        .onChange(of: embeddedOutline?.wrappedValue) { _, show in
            if let show, show != outline { _ = switchWorkspaceMode(show ? "outline" : "map") }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("AexusShowToast"))) { notification in
            if let target = notification.object as? MindStore, target !== store { return }
            if let message = notification.userInfo?["message"] as? String, !message.isEmpty {
                showToast(message)
            }
        }
    }
    private func syncWorkspaceMode() {
        let next = welcomePresented || galleryPresented ? "templates" : (mode ?? (tasksVisible ? "tasks" : outline ? "outline" : "map"))
        if store.workspaceMode != next {store.workspaceMode=next}
    }
    private func restoreCanvasFocus(force: Bool = false) {
        WorkspaceTransientRouting.restoreCanvasFocus(store: store, force: force)
    }
    @discardableResult private func switchWorkspaceMode(_ next:String)->Bool {
        guard commitActiveInput() else { return false }
        if codeVisible && next != "code" {
            liveCode.flushPendingSync(store: store)
        }
        welcomePresented=false;galleryPresented=false
        closePopovers()
        if ["pitch","zen"].contains(next) {
            // Presentation temporarily covers the current workspace. Keep its
            // Outline/Tasks/Code destination so Exit returns to the same document view.
            mode=next
        } else {
            if next == "code" {
                // Pre-sync Live Code before mounting the editor so frame 0 renders immediately.
                liveCode.enterCodeMode(store: store)
                // Always auto-collapse the right inspector/markers when entering Live Code
                // so the two-pane Code | Mind Map layout never gets squeezed into three columns.
                // Users can still manually re-open the inspector afterward if desired.
                inspector = false
                markerPresented = false
                if embeddedInspector?.wrappedValue == true {
                    embeddedInspector?.wrappedValue = false
                }
            }
            outline=next=="outline";tasksVisible=next=="tasks";codeVisible=next=="code"
            mode=nil
            if next == "map" || next == "outline", embeddedOutline?.wrappedValue != outline {
                embeddedOutline?.wrappedValue = outline
            }
        }
        syncWorkspaceMode()
        if store.workspaceMode == "map" || store.workspaceMode == "zen" {
            restoreCanvasFocus()
        }
        return true
    }
    @discardableResult private func closePresentation()->Bool {
        guard mode != nil else { return true }
        guard commitActiveInput() else { return false }
        mode=nil
        syncWorkspaceMode()
        if store.workspaceMode == "map" {
            restoreCanvasFocus()
        }
        return true
    }
    private var galleryContent:some View {
        TemplateGallery(onSelect:{applyGallerySelection($0)},onBlank:{applyGallerySelection(nil)},onClose:{
            galleryPresented=false;welcomePresented=false;syncWorkspaceMode()
        },searchRequest:gallerySearchRequest)
    }
    private func applyGallerySelection(_ book:Workbook?) {
        guard pendingGallerySelection == nil else { return }
        let request=GallerySelectionRequest(
            book:book,append:galleryForSheet,
            window:WorkspaceTransientObserver.NativeView.hostWindow(for:store))
        if galleryPresented {
            // The next run-loop turn can still run with AppKit's sheet attached.
            // Commit only when the actual sheet dismissal has completed.
            pendingGallerySelection=request
            galleryPresented=false
        } else {
            // Welcome is an in-window overlay and has no sheet dismissal event.
            completeGallerySelection(request)
        }
    }
    private func completeGallerySelection() {
        guard let request=pendingGallerySelection else { return }
        pendingGallerySelection=nil
        completeGallerySelection(request)
    }
    private func completeGallerySelection(_ request:GallerySelectionRequest) {
        // A tab may change during dismissal. Its window alone is not enough:
        // the originating workspace must still be mounted in that same window.
        guard let host=request.window,
              host.attachedSheet == nil,
              WorkspaceTransientObserver.NativeView.isAttached(in:host,store:store) else { return }
        WorkspaceInputCommit.withWindowContext(in:host,store:store) {
            finishGallerySelection(request.book,append:request.append)
        }
    }
    private func finishGallerySelection(_ book:Workbook?,append:Bool) {
        if !append, let documentActions {
            guard commitActiveInput() else { syncWorkspaceMode();return }
            syncWorkspaceMode()
            documentActions.onNew(book)
            return
        }
        guard append ? commitActiveInput() : confirmDiscard() else { syncWorkspaceMode();return }
        if append {
            if let book {store.appendTemplate(book)} else{store.addSheet()}
        } else {
            if let book {store.createTemplate(book)} else{store.load(.blankMindMap())}
        }
        switchWorkspaceMode("map")
    }
    private var chromeBackground:Color { surface.chrome }
    private var canAnimateInterface:Bool {
        !reduceMotion && snapshotRecorder == nil && NSApp?.activationPolicy() != .prohibited
    }
    private func interfaceAnimation(_ animation:Animation)->Animation? {
        canAnimateInterface ? animation : nil
    }
    private var floatingPanelTransition:AnyTransition {
        canAnimateInterface ? .opacity.combined(with:.offset(y:-6)) : .identity
    }
    private var sidePanelTransition:AnyTransition {
        canAnimateInterface ? .move(edge:.trailing).combined(with:.opacity) : .identity
    }
    private var isLocalizedChinese: Bool {
        if let embedded = embeddedHostControls {
            return embedded.localizedChinese
        }
        return envLocalizedChinese
    }

    private var horizontalRule:some View {
        Rectangle().fill(surface.separator).frame(height:MindMapTheme.hairline(for:displayScale))
            .accessibilityHidden(true)
    }
    private var verticalRule:some View {
        Rectangle().fill(surface.separator).frame(width:MindMapTheme.hairline(for:displayScale))
            .accessibilityHidden(true)
    }
    private var separator:some View {
        Rectangle().fill(surface.separator)
            .frame(width:MindMapTheme.hairline(for:displayScale),height:28)
            .padding(.horizontal,MindMapTheme.Spacing.xs)
            .accessibilityHidden(true)
    }
    private var compactSeparator: some View {
        Rectangle().fill(surface.separator)
            .frame(width: MindMapTheme.hairline(for: displayScale), height: 14)
            .padding(.horizontal, 2)
            .accessibilityHidden(true)
    }
    private func item(_ title:String,_ glyph:String,active:Bool=false,enabled:Bool=true,_ action:@escaping ()->Void)->some View {
        WorkspaceToolButton(title:title,glyph:glyph,active:active,enabled:enabled,action:action)
            .snapshotGeometry("toolbar."+(title=="Mind Map" ? "outline":title.lowercased().replacingOccurrences(of:" ",with:"-")))
    }
    @ViewBuilder
    private func adaptiveItem(_ title:String,_ glyph:String,compact:Bool,active:Bool=false,enabled:Bool=true,_ action:@escaping ()->Void)->some View {
        let geomID = "toolbar."+(title=="Mind Map" ? "outline":title.lowercased().replacingOccurrences(of:" ",with:"-"))
        if compact {
            WorkspaceCompactButton(glyph:glyph,title:title,active:active,enabled:enabled,action:action)
                .snapshotGeometry(geomID)
        } else {
            WorkspaceToolButton(title:title,glyph:glyph,active:active,enabled:enabled,action:action)
                .snapshotGeometry(geomID)
        }
    }
    private func openQuickPopover(_ kind: TopicQuickPopoverKind, initialLinkMode: Int? = nil, fromBadge: Bool = false) {
        guard commitActiveInput(), let targetID = store.selectedID, selectedTopic != nil, revealEditingWorkspace() else { return }
        let wasSamePopover = activeQuickPopover == kind
            && activeQuickPopoverTopicID == targetID
            && (initialLinkMode == nil || quickPopoverInitialLinkMode == initialLinkMode)
        if search { closeSearch(restoreFocus: false) }
        closePopovers()
        if wasSamePopover && !fromBadge {
            activeQuickPopover = nil
            activeQuickPopoverTopicID = nil
            quickPopoverInitialLinkMode = nil
            restoreCanvasFocus(force: true)
        } else {
            quickPopoverInitialLinkMode = initialLinkMode
            activeQuickPopoverTopicID = targetID
            activeQuickPopover = kind
        }
    }
    private func popoverHeading(_ title:String)->some View {
        Text(title).font(MindMapTheme.Typography.section).foregroundStyle(MindMapTheme.secondaryText)
            .padding(.horizontal,MindMapTheme.Spacing.sm).padding(.vertical,MindMapTheme.Spacing.xs)
    }
    private func panelRow(_ title:String,_ symbol:String,selected:Bool=false,enabled:Bool=true,shortcut:String?=nil,_ action:@escaping ()->Void)->some View {
        WorkspacePanelRow(title:title,symbol:symbol,selected:selected,enabled:enabled,shortcut:shortcut,action:action)
    }
    private var insertMenu:some View {
        item("Insert","insert",active:insertPresented){toggleInsertPanel()}
            .anchorPreference(key:WorkspaceInsertAnchor.self,value:.bounds){$0}
    }
    private var selectedTopic:Topic? { derivedContent.selectedTopic(in:store) }
    private var hasTopicSelection:Bool { selectedTopic != nil }
    private var selectedBoundaryTopicID:UUID? {
        let members=Set(store.sheet.boundaries.flatMap(\.topics))
        return store.selection.intersection(members).min { $0.uuidString < $1.uuidString }
    }
    private var canAddRelationship:Bool {
        hasTopicSelection && (store.selection.count > 1 || !store.selection.subtracting([store.sheet.root.id]).isEmpty)
    }
    private var editingWorkspaceVisible:Bool {
        !welcomePresented && !galleryPresented && mode == nil && !tasksVisible
    }
    @discardableResult private func revealEditingWorkspace()->Bool {
        if !editingWorkspaceVisible { return switchWorkspaceMode("map") }
        return true
    }
    private func editWorkspace(_ mutation:()->Void) {
        guard commitActiveInput(),revealEditingWorkspace() else { return }
        mutation()
    }
    private func showDetails(_ tab:String="Notes") {
        guard commitActiveInput(),selectedTopic != nil,revealEditingWorkspace() else { return }
        closePopovers()
        presentDetails(tab)
    }
    private func showBoundaryDetails() {
        guard commitActiveInput(),revealEditingWorkspace(),
              let id=selectedBoundaryTopicID else { return }
        store.select(id)
        closePopovers()
        presentDetails("Boundaries")
    }
    private func presentDetails(_ tab:String) {
        detailsTab=tab
        // Hidden recording hosts reuse the real details content in the existing
        // capture layer. Interactive windows retain their native sheet presenter.
        if snapshotRecorder != nil && NSApp?.activationPolicy() == .prohibited {
            snapshotDetailsPresented=true
        } else {
            detailsPresented=true
        }
    }
    private func toggleInsertPanel() {
        let opening = !insertPresented || !editingWorkspaceVisible
        if opening {
            guard commitActiveInput(),revealEditingWorkspace() else { return }
            closePopovers()
        }
        insertPresented=opening
    }
    private func toggleMarkerDrawer() {
        let opening = !markerPresented || !editingWorkspaceVisible
        guard commitActiveInput() else { return }
        if opening {
            guard revealEditingWorkspace() else { return }
            closePopovers()
        }
        markerPresented=opening
    }
    private func toggleInspector() {
        let wasVisible=inspector && !markerPresented && editingWorkspaceVisible
        guard commitActiveInput(),revealEditingWorkspace() else { return }
        closePopovers()
        markerPresented=false
        inspector = !wasVisible
    }
    private func showSearch() {
        if welcomePresented || galleryPresented {
            // Find belongs to the visible gallery, never to the covered map.
            gallerySearchRequest &+= 1
            return
        }
        if tasksVisible && mode == nil {
            guard commitActiveInput() else { return }
            closePopovers()
            taskSearchRequest &+= 1
            return
        }
        guard commitActiveInput(),revealEditingWorkspace() else { return }
        closePopovers()
        search=true;searchFocused=true
        publishSearchMatches()
    }
    private func closeSearch(restoreFocus: Bool = true) {
        search=false;searchFocused=false;store.query=""
        publishSearchMatches()
        if restoreFocus { restoreCanvasFocus(force: true) }
    }
    private func publishSearchMatches() {
        let query = store.query
        let ids: Set<UUID>
        if query.isEmpty {
            ids = []
        } else {
            let result = derivedContent.search(in: store, options: searchOptions)
            ids = Set(result.matches.filter { $0.sheetIndex == store.sheetIndex }.map(\.topic.id))
        }
        NotificationCenter.default.post(
            name: Notification.Name("AexusSearchMatchesUpdated"),
            object: store,
            userInfo: [
                "matchIDs": ids,
                "query": query,
                "caseSensitive": searchOptions.caseSensitive,
                "wholeWord": searchOptions.wholeWord
            ]
        )
    }
    private enum WorkspacePopover {
        case sheets, zoom
    }
    private func closePopovers() {
        insertPresented=false;sheetPresented=false;zoomPresented=false
        activeQuickPopover=nil;activeQuickPopoverTopicID=nil;quickPopoverInitialLinkMode=nil
    }
    private func togglePopover(_ popover:WorkspacePopover) {
        let opening:Bool
        switch popover {
        case .sheets: opening = !sheetPresented
        case .zoom: opening = !zoomPresented
        }
        closePopovers()
        switch popover {
        case .sheets: sheetPresented=opening
        case .zoom: zoomPresented=opening
        }
    }
    private var hasEditableResponder:Bool {
        WorkspaceInputCommit.activeTextEditor(store:store) != nil
    }
    @discardableResult private func dismissDeepestTransient(allowFocusFallback:Bool)->Bool {
        guard !hasEditableResponder else { return false }
        if snapshotDetailsPresented { snapshotDetailsPresented=false; restoreCanvasFocus() }
        else if detailsPresented { detailsPresented=false; restoreCanvasFocus() }
        else if activeQuickPopover != nil {
            activeQuickPopover=nil; activeQuickPopoverTopicID=nil; quickPopoverInitialLinkMode=nil
            restoreCanvasFocus(force: true)
        }
        else if insertPresented { insertPresented=false; restoreCanvasFocus() }
        else if zoomPresented { zoomPresented=false; restoreCanvasFocus() }
        else if sheetPresented { sheetPresented=false; restoreCanvasFocus() }
        else if mode != nil {
            guard let host=WorkspaceInputCommit.hostWindow(store:store) else { return false }
            return PresentationEscapeRouting.dismiss(in:host,store:store)
        }
        else if galleryPresented {galleryPresented=false;syncWorkspaceMode();restoreCanvasFocus()}
        else if welcomePresented {welcomePresented=false;syncWorkspaceMode();restoreCanvasFocus()}
        else if search { closeSearch() }
        else if markerPresented && !tasksVisible { markerPresented=false; restoreCanvasFocus() }
        else if renameID != nil { cancelRename(); restoreCanvasFocus() }
        else if inspector && !markerPresented && !tasksVisible,
                InspectorTransientRouting.dismiss(in:WorkspaceInputCommit.hostWindow(store:store),store:store) {
            return true
        }
        else if outline {
            if !store.query.isEmpty { store.query="" }
            else { return switchWorkspaceMode("map") }
        }
        else if tasksVisible { return switchWorkspaceMode("map") }
        else if codeVisible { return switchWorkspaceMode("map") }
        // Native Escape must reach the canvas's pointer/relation cancellation
        // before branch focus. Only an explicit workspace action uses this fallback.
        else if allowFocusFallback && store.focusID != nil && canvasControlsEnabled { CanvasZoom.perform(.fit,in:store) }
        else { return false }
        return true
    }
    private func insertRow(_ title:String,_ symbol:String,enabled:Bool=true,_ action:@escaping ()->Void)->some View {
        panelRow(title,symbol,enabled:enabled) {
            guard commitActiveInput() else { return }
            insertPresented=false
            action()
        }
    }
    private func viewportCenteredFloatingPoint() -> CGPoint {
        let offset = CGFloat(store.sheet.floating.count % 5) * 24
        return CGPoint(x: offset, y: 120 + offset)
    }
    private var insertPanel:some View {
        let zh = isLocalizedChinese
        return VStack(alignment:.leading,spacing:0) {
            HStack {
                Text(zh ? "插入" : "Insert").font(MindMapTheme.Typography.section)
                    .foregroundStyle(MindMapTheme.secondaryText)
                Spacer()
                WorkspaceCompactButton(glyph:"close",title:zh ? "关闭插入菜单" : "Close Insert") { insertPresented=false }
            }
            .padding(.leading,MindMapTheme.Spacing.sm)
            insertRow(zh ? "超链接" : "Hyperlink","hyperlink",enabled:hasTopicSelection) { openQuickPopover(.hyperlink, initialLinkMode: 0) }
            insertRow(zh ? "主题链接" : "Topic Link","link",enabled:hasTopicSelection) { openQuickPopover(.hyperlink, initialLinkMode: 1) }
            insertRow(zh ? "本地图片" : "Local Image","image",enabled:hasTopicSelection) { insertImage() }
            insertRow(zh ? "公式" : "Equation","equation",enabled:hasTopicSelection) { openQuickPopover(.equation) }
            insertRow(zh ? "任务" : "Task","tasks",enabled:hasTopicSelection) { showDetails("Task") }
            horizontalRule.padding(.vertical,MindMapTheme.Spacing.xxs)
            insertRow(zh ? "自由主题" : "Floating Topic","floatingTopic") { store.addFloating(at:viewportCenteredFloatingPoint()) }
            insertRow(zh ? "标注" : "Callout","callout",enabled:hasTopicSelection) { store.addCallout() }
            insertRow(zh ? "联系" : "Relationship","relationship",enabled:hasTopicSelection) {
                if store.selection.count >= 2 { store.addRelationship() }
                else { store.beginInteractiveRelationship() }
            }
            insertRow(zh ? "外框" : "Boundary","boundary",enabled:hasTopicSelection) { store.addBoundary() }
            insertRow(zh ? "概要" : "Summary","summary",enabled:hasTopicSelection) { store.addSummary() }
            horizontalRule.padding(.vertical,MindMapTheme.Spacing.xxs)
            insertRow(zh ? "备注" : "Note","notes",enabled:hasTopicSelection) { openQuickPopover(.notes) }
            insertRow(zh ? "标签" : "Label","label",enabled:hasTopicSelection) { openQuickPopover(.labels) }
            insertRow(zh ? "图标与贴纸" : "Icon & Sticker","sticker") { toggleMarkerDrawer() }
        }
        .padding(MindMapTheme.Spacing.xs)
        .frame(width:224)
        .background(surface.panel,in:RoundedRectangle(cornerRadius:MindMapTheme.Radius.popover))
        .overlay(RoundedRectangle(cornerRadius:MindMapTheme.Radius.popover)
            .strokeBorder(surface.border,lineWidth:MindMapTheme.hairline(for:displayScale)))
        .shadow(color:MindMapTheme.shadow,radius:MindMapTheme.Shadow.radius,y:MindMapTheme.Shadow.y)
    }
    private var activeToolbarHeight: CGFloat {
        embeddedHostControls?.toolbarHeight ?? 48
    }
    private var toolbarStrip:some View {
        let height = activeToolbarHeight
        return GeometryReader { geometry in
            Group {
                if let host = embeddedHostControls {
                    embeddedUnifiedToolbar(width: geometry.size.width, host: host)
                } else if embeddedOutline != nil && geometry.size.width < 930 {
                    embeddedToolbar(localizedChinese: false)
                } else {
                    toolbarContent(width:geometry.size.width)
                }
            }
            .frame(width:geometry.size.width,height:height)
        }
        .frame(height:height)
        .background(surface.toolbarBackground)
    }
    private func modeDisplayTitle(_ id: String, localizedChinese: Bool) -> String {
        guard localizedChinese else {
            switch id {
            case "outline": return "Outliner"
            case "tasks": return "Tasks"
            case "code": return "Code"
            case "pitch": return "Pitch"
            case "zen": return "Zen"
            default: return "Map"
            }
        }
        switch id {
        case "outline": return "大纲"
        case "tasks": return "任务"
        case "code": return "代码"
        case "pitch": return "演说"
        case "zen": return "禅模式"
        default: return "导图"
        }
    }
    private func embeddedViewMenu(localizedChinese: Bool) -> some View {
        let activeID = tasksVisible ? "tasks" : (outline ? "outline" : (codeVisible ? "code" : "map"))
        return Menu {
            Button(modeDisplayTitle("map", localizedChinese: localizedChinese)) { switchWorkspaceMode("map") }
            Button(modeDisplayTitle("outline", localizedChinese: localizedChinese)) { switchWorkspaceMode("outline") }
            Button(modeDisplayTitle("tasks", localizedChinese: localizedChinese)) { switchWorkspaceMode("tasks") }
            Button(modeDisplayTitle("code", localizedChinese: localizedChinese)) { switchWorkspaceMode("code") }
            Divider()
            Button(modeDisplayTitle("pitch", localizedChinese: localizedChinese)) { switchWorkspaceMode("pitch") }
            Button(modeDisplayTitle("zen", localizedChinese: localizedChinese)) { switchWorkspaceMode("zen") }
        } label: {
            WorkspaceMenuPillLabel(
                title: modeDisplayTitle(activeID, localizedChinese: localizedChinese),
                height: 24
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(localizedChinese ? "切换视图" : "View switcher")
        .accessibilityIdentifier("mindmap.toolbar.modeMenu")
    }
    private func embeddedMoreMenu(localizedChinese: Bool) -> some View {
        Menu {
            Button(localizedChinese ? "撤销" : "Undo") { perform("undo") }
                .disabled(!textHistory.canUndo(store: store))
            Button(localizedChinese ? "重做" : "Redo") { perform("redo") }
                .disabled(!textHistory.canRedo(store: store))
            Divider()
            Button(localizedChinese ? "联系" : "Relationship") { perform("relationship") }
            Button(localizedChinese ? "概要" : "Summary") { perform("summary") }
            Button(localizedChinese ? "外框" : "Boundary") { perform("boundary") }
            Button(localizedChinese ? "标注" : "Callout") { perform("callout") }
            Button(localizedChinese ? "主题详情" : "Topic Details") { perform("details") }
            Button(localizedChinese ? "插入…" : "Insert…") { perform("insert") }
            Button(localizedChinese ? "图标与贴纸" : "Markers") { perform("marker") }
            Divider()
            Button(localizedChinese ? "演说" : "Pitch") { switchWorkspaceMode("pitch") }
            Button(localizedChinese ? "禅模式" : "Zen") { switchWorkspaceMode("zen") }
            Divider()
            Button(localizedChinese ? "导出…" : "Export…") { perform("export") }
        } label: {
            WorkspaceCompactMenuLabel(systemImage: "ellipsis.circle", hitSize: 26, iconSize: 14)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(localizedChinese ? "脑图操作" : "Map actions")
    }
    private func embeddedUnifiedToolbar(width: CGFloat, host: WorkspaceEmbeddedHostControls) -> some View {
        let zh = host.localizedChinese
        let spacious = width >= 930
        let showNodeLabels = width >= 460
        let hit: CGFloat = 26
        let icon: CGFloat = 15
        return HStack(spacing: 4) {
            if spacious {
                viewSwitcherSegment(compact: true, ultraCompact: false, localizedChinese: zh)
            } else {
                embeddedViewMenu(localizedChinese: zh)
            }
            compactSeparator
            host.leading
            compactSeparator
            WorkspaceCompactButton(
                glyph: "topic",
                title: "Topic",
                label: showNodeLabels ? (zh ? "同级" : "Sibling") : nil,
                hitSize: hit,
                iconSize: icon
            ) {
                editWorkspace { _ = store.addSibling() }
            }
            .accessibilityIdentifier("mindmap.toolbar.topic")
            WorkspaceCompactButton(
                glyph: "subtopic",
                title: "Subtopic",
                label: showNodeLabels ? (zh ? "子主题" : "Subtopic") : nil,
                hitSize: hit,
                iconSize: icon
            ) {
                editWorkspace { _ = store.addChild() }
            }
            .accessibilityIdentifier("mindmap.toolbar.subtopic")
            if spacious {
                compactSeparator
                WorkspaceCompactButton(glyph: "undo", title: "Undo", enabled: textHistory.canUndo(store: store), hitSize: hit, iconSize: icon) {
                    textHistory.changeHistory(redo: false, store: store)
                }
                WorkspaceCompactButton(glyph: "redo", title: "Redo", enabled: textHistory.canRedo(store: store), hitSize: hit, iconSize: icon) {
                    textHistory.changeHistory(redo: true, store: store)
                }
                if !outline && !tasksVisible && !codeVisible {
                    compactSeparator
                    WorkspaceCompactButton(glyph: "relationship", title: "Relationship",
                                           active: store.pendingRelationshipSourceID != nil,
                                           enabled: hasTopicSelection, hitSize: hit, iconSize: icon) {
                        editWorkspace {
                            if store.pendingRelationshipSourceID != nil { store.cancelInteractiveRelationship() }
                            else if store.selection.count >= 2 { store.addRelationship() }
                            else { store.beginInteractiveRelationship() }
                        }
                    }
                    WorkspaceCompactButton(glyph: "summary", title: "Summary", enabled: hasTopicSelection, hitSize: hit, iconSize: icon) {
                        editWorkspace { store.addSummary() }
                    }
                    WorkspaceCompactButton(glyph: "boundary", title: "Boundary", enabled: hasTopicSelection, hitSize: hit, iconSize: icon) {
                        editWorkspace { store.addBoundary() }
                    }
                    WorkspaceCompactButton(glyph: "callout", title: "Callout", enabled: hasTopicSelection, hitSize: hit, iconSize: icon) {
                        editWorkspace { store.addCallout() }
                    }
                    WorkspaceCompactButton(glyph: "insert", title: "Insert", active: insertPresented, hitSize: hit, iconSize: icon) {
                        toggleInsertPanel()
                    }
                    .anchorPreference(key: WorkspaceInsertAnchor.self, value: .bounds) { $0 }
                }
            }
            Spacer(minLength: 4)
            host.trailing
            embeddedMoreMenu(localizedChinese: zh)
            WorkspaceCompactButton(glyph: "search", title: "Search", active: search, hitSize: hit, iconSize: icon) {
                if search { closeSearch() } else { showSearch() }
            }
            if spacious && !outline && !tasksVisible {
                WorkspaceCompactButton(glyph: "sticker", title: "Icon", active: markerPresented, hitSize: hit, iconSize: icon) {
                    toggleMarkerDrawer()
                }
            }
            WorkspaceCompactButton(glyph: "format", title: "Format", active: inspector && !markerPresented, hitSize: hit, iconSize: icon) {
                toggleInspector()
            }
        }
        .padding(.horizontal, 8)
    }
    private func embeddedToolbar(localizedChinese: Bool) -> some View {
        HStack(spacing: 4) {
            embeddedViewMenu(localizedChinese: localizedChinese)
            WorkspaceCompactButton(
                glyph: "topic",
                title: "Topic",
                label: localizedChinese ? "同级" : "Sibling"
            ) { editWorkspace { _ = store.addSibling() } }
            .accessibilityIdentifier("mindmap.toolbar.topic")
            WorkspaceCompactButton(
                glyph: "subtopic",
                title: "Subtopic",
                label: localizedChinese ? "子主题" : "Subtopic"
            ) { editWorkspace { _ = store.addChild() } }
            .accessibilityIdentifier("mindmap.toolbar.subtopic")
            Spacer(minLength: 1)
            embeddedMoreMenu(localizedChinese: localizedChinese)
            WorkspaceCompactButton(glyph: "search", title: "Search", active: search) {
                if search { closeSearch() } else { showSearch() }
            }
            WorkspaceCompactButton(glyph: "format", title: "Format", active: inspector) { toggleInspector() }
        }
        .padding(.horizontal, 8)
    }
    private func viewSwitcherSegment(compact: Bool, ultraCompact: Bool, localizedChinese: Bool = false) -> some View {
        let activeMode = tasksVisible ? "tasks" : (outline ? "outline" : (codeVisible ? "code" : "map"))
        return HStack(spacing: 2) {
            modeSegmentButton(modeDisplayTitle("map", localizedChinese: localizedChinese), id: "map", active: activeMode == "map", compact: compact, ultraCompact: ultraCompact)
            modeSegmentButton(modeDisplayTitle("outline", localizedChinese: localizedChinese), id: "outline", active: activeMode == "outline", compact: compact, ultraCompact: ultraCompact)
            modeSegmentButton(modeDisplayTitle("tasks", localizedChinese: localizedChinese), id: "tasks", active: activeMode == "tasks", compact: compact, ultraCompact: ultraCompact)
            modeSegmentButton(modeDisplayTitle("code", localizedChinese: localizedChinese), id: "code", active: activeMode == "code", compact: compact, ultraCompact: ultraCompact)
        }
        .padding(2)
        .background(surface.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.toolbarItem, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MindMapTheme.Radius.toolbarItem, style: .continuous)
                .strokeBorder(surface.separator, lineWidth: MindMapTheme.hairline(for: displayScale))
                .allowsHitTesting(false)
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localizedChinese ? "视图切换" : "View switcher")
    }
    private func modeSegmentButton(_ label: String, id: String, active: Bool, compact: Bool, ultraCompact: Bool) -> some View {
        Button {
            _ = switchWorkspaceMode(id)
        } label: {
            Text(label)
                .font(.system(size: ultraCompact ? 11 : 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? surface.primaryText : surface.secondaryText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, ultraCompact ? 6.5 : (compact ? 7.5 : 9))
                .frame(height: embeddedHostControls != nil ? 20 : 24)
                .background(active ? surface.activeTab : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .shadow(color: active ? MindMapTheme.shadow : .clear, radius: 1, y: 0.5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mindMapPointingHand()
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("mindmap.toolbar.mode." + id)
        .accessibilityAddTraits(active ? .isSelected : [])
        .snapshotGeometry("toolbar.mode." + id)
    }
    private func toolbarContent(width:CGFloat)->some View {
        let compact = width < 1220
        let ultraCompact = width < 1090
        return HStack(spacing:compact ? MindMapTheme.Spacing.xxs : MindMapTheme.Spacing.xs) {
            HStack(spacing: compact ? 3 : 4) {
                if !homeNavigationProvidedByShell {
                    adaptiveItem("Home","home",compact:compact) { showHome() }
                }
                viewSwitcherSegment(compact: compact, ultraCompact: ultraCompact, localizedChinese: isLocalizedChinese)
                separator
                WorkspaceCompactButton(glyph:"undo",title:"Undo",enabled:textHistory.canUndo(store:store)) {
                    textHistory.changeHistory(redo:false,store:store)
                }
                .snapshotGeometry("toolbar.undo")
                WorkspaceCompactButton(glyph:"redo",title:"Redo",enabled:textHistory.canRedo(store:store)) {
                    textHistory.changeHistory(redo:true,store:store)
                }
                .snapshotGeometry("toolbar.redo")
            }
            .accessibilityElement(children:.contain)
            .accessibilityLabel("View and history")

            Spacer(minLength:compact ? 2 : MindMapTheme.Spacing.sm)

            if outline {
                // Outliner mode: show only Outliner-relevant actions (no canvas-only buttons!)
                WorkspaceToolGroup {
                    item("Topic","topic") { editWorkspace { _ = store.addSibling() } }
                    item("Subtopic","subtopic") { editWorkspace { _ = store.addChild() } }
                    separator
                    item("Indent","listIndent",enabled:canIndentSelectedTopic) { editWorkspace { indentSelectedTopic() } }
                    item("Outdent","parent",enabled:canOutdentSelectedTopic) { editWorkspace { outdentSelectedTopic() } }
                    separator
                    item("Expand","expand") { editWorkspace { store.expandAll() } }
                    item("Collapse","collapse") { editWorkspace { store.collapseAll() } }
                }
            } else if tasksVisible {
                // Tasks mode: clean Task actions
                WorkspaceToolGroup {
                    item("Add Task","tasks") {
                        editWorkspace {
                            let id = store.addChild(title: isLocalizedChinese ? "新建任务" : "New Task", edit: false)
                            store.modifyTopic(id) { $0.task = TaskInfo() }
                        }
                    }
                    item("Expand","expand") { editWorkspace { store.expandAll() } }
                    item("Collapse","collapse") { editWorkspace { store.collapseAll() } }
                }
            } else if codeVisible {
                // Live Code mode: keep top toolbar focused on canvas structure actions
                // (Copy/Open/Export live directly in the Live Code editor header/footer bars).
                WorkspaceToolGroup {
                    item("Expand","expand") { editWorkspace { store.expandAll() } }
                    item("Collapse","collapse") { editWorkspace { store.collapseAll() } }
                    separator
                    item("Fit","fit") { store.fitRequest += 1 }
                }
            } else {
                // Map mode: full native mind-map authoring toolbar
                WorkspaceToolGroup {
                    item("Topic","topic") { editWorkspace { _ = store.addSibling() } }
                    item("Subtopic","subtopic") { editWorkspace { _ = store.addChild() } }
                    separator
                    adaptiveItem("Relationship","relationship",
                         compact: compact,
                         active: store.pendingRelationshipSourceID != nil,
                         enabled: hasTopicSelection) {
                        editWorkspace {
                            if store.pendingRelationshipSourceID != nil {
                                store.cancelInteractiveRelationship()
                            } else if store.selection.count >= 2 {
                                store.addRelationship()
                            } else {
                                store.beginInteractiveRelationship()
                            }
                        }
                    }
                    adaptiveItem("Summary","summary",compact:compact,enabled:hasTopicSelection) { editWorkspace { store.addSummary() } }
                    adaptiveItem("Boundary","boundary",compact:compact,enabled:hasTopicSelection) { editWorkspace { store.addBoundary() } }
                    adaptiveItem("Callout","callout",compact:compact,enabled:hasTopicSelection) { editWorkspace { store.addCallout() } }
                    separator
                    adaptiveItem("Notes","notes",compact:compact,active:activeQuickPopover == .notes,enabled:hasTopicSelection) {
                        openQuickPopover(.notes)
                    }
                    adaptiveItem("Label","label",compact:compact,active:activeQuickPopover == .labels,enabled:hasTopicSelection) {
                        openQuickPopover(.labels)
                    }
                    insertMenu
                }
            }

            Spacer(minLength:compact ? 2 : MindMapTheme.Spacing.sm)

            WorkspaceToolGroup {
                adaptiveItem("Search","search",compact:compact,active:search) {
                    if search && editingWorkspaceVisible { closeSearch() } else { showSearch() }
                }
                adaptiveItem("Zen","zen",compact:compact) { switchWorkspaceMode("zen") }
                adaptiveItem("Pitch","pitch",compact:compact) { switchWorkspaceMode("pitch") }
                if !outline && !tasksVisible {
                    separator
                    item("Icon","sticker",active:markerPresented) { toggleMarkerDrawer() }
                    item("Format","format",active:inspector && !markerPresented) { toggleInspector() }
                }
            }
        }
        .padding(.horizontal,compact ? MindMapTheme.Spacing.sm : MindMapTheme.Spacing.md)
    }
    private var canIndentSelectedTopic: Bool {
        guard let id = store.selectedID, id != store.sheet.root.id,
              let parentID = store.sheet.parent(of: id),
              let parent = store.sheet.find(parentID),
              let index = parent.children.firstIndex(where: { $0.id == id }),
              index > 0 else { return false }
        return true
    }
    private func indentSelectedTopic() {
        guard let id = store.selectedID,
              let parentID = store.sheet.parent(of: id),
              let parent = store.sheet.find(parentID),
              let index = parent.children.firstIndex(where: { $0.id == id }),
              index > 0 else { return }
        let newParent = parent.children[index - 1]
        store.move(id, to: newParent.id, index: newParent.children.count)
    }
    private var canOutdentSelectedTopic: Bool {
        guard let id = store.selectedID,
              let parentID = store.sheet.parent(of: id),
              parentID != store.sheet.root.id,
              store.sheet.parent(of: parentID) != nil else { return false }
        return true
    }
    private func outdentSelectedTopic() {
        guard let id = store.selectedID,
              let parentID = store.sheet.parent(of: id),
              let grandParentID = store.sheet.parent(of: parentID),
              let grandParent = store.sheet.find(grandParentID),
              let parentIndex = grandParent.children.firstIndex(where: { $0.id == parentID }) else { return }
        store.move(id, to: grandParentID, index: parentIndex + 1)
    }
    private var recentMarkerIDs: [String] {
        recentMarkersRaw.split(separator: ",").map(String.init).filter { !$0.isEmpty }
    }
    private func recordRecentMarker(_ id: String) {
        var list = recentMarkerIDs.filter { $0 != id }
        list.insert(id, at: 0)
        recentMarkersRaw = list.prefix(7).joined(separator: ",")
    }
    private func markerDrawerSegmentButton(tab: Int, title: String) -> some View {
        let active = iconDrawerTab == tab
        return Button {
            iconDrawerTab = tab
        } label: {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? surface.primaryText : surface.secondaryText)
                .frame(minWidth: 68)
                .frame(height: 24)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(surface.panel)
                            .overlay {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(surface.border.opacity(0.65), lineWidth: MindMapTheme.hairline(for: displayScale))
                            }
                            .shadow(color: Color.black.opacity(0.06), radius: 1.5, y: 0.5)
                    }
                }
        }
        .buttonStyle(.plain)
        .mindMapPointingHand()
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var markerDrawer: some View {
        markerDrawerContent(floating: false)
    }
    private func markerDrawerContent(floating: Bool) -> some View {
        let zh = isLocalizedChinese
        return VStack(alignment:.leading,spacing:0) {
            ZStack {
                HStack(spacing: 2) {
                    markerDrawerSegmentButton(tab: 0, title: zh ? "图标" : "Marker")
                    markerDrawerSegmentButton(tab: 1, title: zh ? "贴纸" : "Sticker")
                }
                .padding(2)
                .background(surface.controlFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(surface.separator.opacity(0.6), lineWidth: MindMapTheme.hairline(for: displayScale))
                        .allowsHitTesting(false)
                }

                HStack {
                    Spacer()
                    WorkspaceCompactButton(glyph:"close",title:zh ? "关闭图标面板" : "Close Icon Panel") {
                        markerPresented=false
                        restoreCanvasFocus()
                    }
                }
            }
            .padding(.horizontal,12)
            .padding(.vertical,8)
            horizontalRule
            HStack(spacing: 6) {
                MindMapIcon(.search, size: 14).foregroundStyle(surface.secondaryText)
                TextField(iconDrawerTab == 0 ? (zh ? "搜索图标…" : "Search markers…") : (zh ? "搜索贴纸…" : "Search stickers…"), text: $iconSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !iconSearchQuery.isEmpty {
                    Button { iconSearchQuery = "" } label: {
                        MindMapIcon(.close, size: 11).foregroundStyle(surface.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(surface.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            horizontalRule
            if let topic=selectedTopic {
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        if iconDrawerTab == 0 {
                            if iconSearchQuery.isEmpty && !recentMarkerIDs.isEmpty {
                                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
                                    Text(zh ? "最近使用" : "Recently Used")
                                        .font(MindMapTheme.Typography.section)
                                        .foregroundStyle(surface.secondaryText)
                                        .padding(.leading, 2)
                                    LazyVGrid(
                                        columns: Array(repeating: GridItem(.fixed(MindMapTheme.Metrics.minimumHitTarget), spacing: MindMapTheme.Spacing.xxs, alignment: .leading), count: min(7, max(1, recentMarkerIDs.count))),
                                        alignment: .leading,
                                        spacing: MindMapTheme.Spacing.xxs
                                    ) {
                                        ForEach(recentMarkerIDs, id: \.self) { markerID in
                                            let selected = MarkerCatalog.contains(markerID, in: topic.markers)
                                            MarkerTile(
                                                marker: MarkerDescriptor(id: markerID, name: MarkerCatalog.name(for: markerID)),
                                                selected: selected
                                            ) {
                                                guard commitActiveInput(), let id = store.selectedID else { return }
                                                store.modifyTopic(id) { $0.markers = MarkerCatalog.toggled(markerID, in: $0.markers) }
                                                recordRecentMarker(markerID)
                                            }
                                        }
                                    }
                                }
                                horizontalRule
                            }
                            MarkerPickerView(
                                selection: Binding(
                                    get: { selectedTopic?.markers ?? [] },
                                    set: { values in
                                        guard commitActiveInput(), let id = store.selectedID else { return }
                                        store.modifyTopic(id) { $0.markers = values }
                                    }
                                ),
                                searchQuery: iconSearchQuery,
                                onPickMarker: { recordRecentMarker($0) }
                            )
                            .frame(maxWidth:.infinity,alignment:.leading)
                            horizontalRule
                            panelRow(zh ? "清除图标" : "Clear Markers","trash",enabled:!topic.markers.isEmpty) {
                                editWorkspace {
                                    if let id=store.selectedID { store.modifyTopic(id) { $0.markers=[] } }
                                }
                            }
                        } else {
                            StickerPickerView(
                                selectedStickerID: topic.sticker,
                                searchQuery: iconSearchQuery,
                                onSelect: { stickerID in
                                    editWorkspace { store.setSticker(stickerID) }
                                }
                            )
                            horizontalRule
                            panelRow(zh ? "移除贴纸" : "Remove Sticker","trash",enabled:topic.sticker != nil) {
                                editWorkspace { store.setSticker(nil) }
                            }
                        }
                    }
                    .padding(12)
                    .padding(.bottom, 16)
                }
            } else {
                VStack(alignment:.leading,spacing:MindMapTheme.Spacing.sm) {
                    Text(zh ? "请选择主题" : "Select a topic").font(MindMapTheme.Typography.heading)
                    Text(zh ? "选择一个主题以添加图标或贴纸。" : "Choose a topic to add markers or stickers.")
                        .font(MindMapTheme.Typography.control)
                        .foregroundStyle(surface.secondaryText)
                        .fixedSize(horizontal:false,vertical:true)
                }
                .padding(MindMapTheme.Spacing.lg)
                Spacer()
            }
        }
        .frame(maxHeight:.infinity,alignment:.topLeading)
        .background(floating ? Color.clear : surface.panel)
    }
    private func presentGallery(forSheet:Bool) {
        guard commitActiveInput() else { return }
        galleryForSheet=forSheet
        closePopovers()
        if !forSheet, let documentActions {
            documentActions.onTemplates()
            return
        }
        if !welcomePresented {galleryPresented=true}
        syncWorkspaceMode()
    }
    private func showHome() {
        guard commitActiveInput() else { return }
        closePopovers()
        if let documentActions {
            documentActions.onHome()
        } else {
            galleryForSheet=false
            galleryPresented=false
            welcomePresented=true
            syncWorkspaceMode()
        }
    }
    private func createDocument(_ book:Workbook?) {
        if let documentActions {
            guard commitActiveInput() else { return }
            closePopovers()
            documentActions.onNew(book)
            return
        }
        guard confirmDiscard() else { return }
        if let book {store.createTemplate(book)} else {store.load(.blankMindMap())}
        switchWorkspaceMode("map")
    }
    private var searchPanel:some View {
        let zh = isLocalizedChinese
        let result=derivedContent.search(in:store,options:searchOptions)
        let matches=result.matches
        let titleCount=result.titleCount
        let current=store.selectedID.flatMap { result.indices[$0] }
        let currentMatchesTitle = store.selectedTopic.map {
            WorkspaceDerivedContent.matchesText($0.title, query: store.query, options: searchOptions)
        } ?? false
        return VStack(alignment:.leading,spacing:MindMapTheme.Spacing.sm) {
            HStack(spacing:MindMapTheme.Spacing.xs) {
                MindMapIcon(.search,size:15)
                    .foregroundStyle(MindMapTheme.selection)
                Text(zh ? "查找与替换" : "Find and Replace").font(MindMapTheme.Typography.section)
                Spacer()
                searchOptionChip("Aa", help: zh ? "区分大小写" : "Case Sensitive", active: searchOptions.caseSensitive) {
                    searchOptions.caseSensitive.toggle()
                }
                searchOptionChip("W", help: zh ? "全字匹配" : "Whole Word", active: searchOptions.wholeWord) {
                    searchOptions.wholeWord.toggle()
                }
                searchOptionChip(searchOptions.allSheets ? (zh ? "全部画布" : "All Sheets") : (zh ? "当前画布" : "Sheet"),
                                 help: searchOptions.allSheets ? (zh ? "搜索全部画布" : "Searching All Sheets") : (zh ? "搜索当前画布" : "Searching Current Sheet"),
                                 active: searchOptions.allSheets) {
                    searchOptions.allSheets.toggle()
                }
                WorkspaceCompactButton(glyph:"close",title:zh ? "关闭查找" : "Close Find") { closeSearch() }
            }
            TextField(zh ? "查找标题、备注、标签、标注、链接…" : "Find titles, notes, labels, callouts, links…",text:$store.query)
                .font(MindMapTheme.Typography.control)
                .textFieldStyle(.plain).focused($searchFocused)
                .padding(.horizontal,MindMapTheme.Spacing.sm)
                .frame(height:30)
                .background(MindMapTheme.controlFill,in:RoundedRectangle(cornerRadius:MindMapTheme.Radius.control))
                .overlay(RoundedRectangle(cornerRadius:MindMapTheme.Radius.control)
                    .strokeBorder(searchFocused ? MindMapTheme.selection : MindMapTheme.border,
                                  lineWidth:searchFocused ? MindMapTheme.Stroke.border : MindMapTheme.hairline(for:displayScale)))
                .onSubmit {
                    let shift = NSApp?.currentEvent?.modifierFlags.contains(.shift) == true
                    navigateSearch(forward: !shift)
                }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift),
                          WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else {
                        return .ignored
                    }
                    navigateSearch(forward: false)
                    return .handled
                }
                .accessibilityLabel(zh ? "查找标题、备注、标签、标注和链接" : "Find titles, notes, labels, callouts, and links")
            HStack(spacing:MindMapTheme.Spacing.xs) {
                TextField(zh ? "将标题替换为" : "Replace titles with",text:$replacement)
                    .font(MindMapTheme.Typography.control)
                    .textFieldStyle(.plain)
                    .padding(.horizontal,MindMapTheme.Spacing.sm)
                    .frame(height:30)
                    .background(MindMapTheme.controlFill,in:RoundedRectangle(cornerRadius:MindMapTheme.Radius.control))
                    .onSubmit { replaceSingleSearchMatch() }
                    .accessibilityLabel(zh ? "替换标题文本" : "Replacement title text")
                Button { replaceSingleSearchMatch() } label: {
                    Text(zh ? "替换" : "Replace").font(MindMapTheme.Typography.section)
                        .padding(.horizontal,MindMapTheme.Spacing.sm)
                        .frame(height:30)
                        .foregroundStyle(MindMapTheme.primaryText)
                        .background(MindMapTheme.controlFill,in:RoundedRectangle(cornerRadius:MindMapTheme.Radius.control))
                        .contentShape(RoundedRectangle(cornerRadius:MindMapTheme.Radius.control))
                }
                .buttonStyle(WorkspacePressStyle())
                .disabled(!currentMatchesTitle || store.query.isEmpty)
                .help(zh ? "替换当前主题标题中的匹配文本" : "Replace matching text in the current topic title")
                Button { replaceSearchMatches() } label: {
                    Text(zh ? "全部" : "All").font(MindMapTheme.Typography.section)
                        .padding(.horizontal,MindMapTheme.Spacing.sm)
                        .frame(height:30)
                        .foregroundStyle(MindMapTheme.primaryText)
                        .background(MindMapTheme.controlFill,in:RoundedRectangle(cornerRadius:MindMapTheme.Radius.control))
                        .contentShape(RoundedRectangle(cornerRadius:MindMapTheme.Radius.control))
                }
                .buttonStyle(WorkspacePressStyle())
                .disabled(titleCount == 0 || store.query.isEmpty)
                .help(zh ? "替换所有匹配主题标题中的文本" : "Replace all matching text in topic titles")
            }
            HStack(spacing:MindMapTheme.Spacing.xs) {
                VStack(alignment:.leading,spacing:2) {
                    Text(zh
                         ? (current.map{"第 \($0+1) / \(matches.count) 项匹配"} ?? "\(matches.count) 项匹配")
                         : (current.map{"\($0+1) of \(matches.count) matches"} ?? "\(matches.count) matches"))
                    Text(zh
                         ? "\(titleCount) 个匹配标题"
                         : (titleCount == 1 ? "1 matching title" : "\(titleCount) matching titles"))
                }
                .font(MindMapTheme.Typography.caption)
                .foregroundStyle(MindMapTheme.secondaryText)
                .monospacedDigit()
                Spacer(minLength:MindMapTheme.Spacing.xxs)
                WorkspaceCompactButton(glyph:"chevronLeft",title:zh ? "上一个匹配" : "Previous Match",enabled:!matches.isEmpty) {
                    navigateSearch(forward:false)
                }
                Button { navigateSearch(forward:true) } label: {
                    HStack(spacing:MindMapTheme.Spacing.xs) {
                        Text(zh ? "下一个" : "Next").font(MindMapTheme.Typography.section)
                            .foregroundStyle(MindMapTheme.selection)
                        MindMapIcon(.chevronRight,size:12)
                    }
                    .padding(.horizontal,MindMapTheme.Spacing.sm)
                    .frame(height:30)
                    .foregroundStyle(MindMapTheme.selection)
                    .background(MindMapTheme.selectionSurface,in:RoundedRectangle(cornerRadius:MindMapTheme.Radius.control))
                    .contentShape(RoundedRectangle(cornerRadius:MindMapTheme.Radius.control))
                }
                .buttonStyle(WorkspacePressStyle())
                .disabled(matches.isEmpty)
                .help(zh ? "下一个匹配 — Return" : "Next Match — Return")
                .accessibilityLabel(zh ? "下一个匹配" : "Next Match")
            }
        }
        .padding(MindMapTheme.Spacing.md)
        .frame(width:368)
        .background(surface.panel,in:RoundedRectangle(cornerRadius:MindMapTheme.Radius.popover))
        .overlay(RoundedRectangle(cornerRadius:MindMapTheme.Radius.popover)
            .strokeBorder(surface.border,lineWidth:MindMapTheme.hairline(for:displayScale)))
        .shadow(color:MindMapTheme.shadow,radius:MindMapTheme.Shadow.radius,y:MindMapTheme.Shadow.y)
        .onAppear { searchFocused=true; publishSearchMatches() }
        .onChange(of: store.query) { _, _ in publishSearchMatches() }
        .onChange(of: searchOptions) { _, _ in publishSearchMatches() }
        .onChange(of: store.revision) { _, _ in publishSearchMatches() }
        .onChange(of: store.sheetIndex) { _, _ in publishSearchMatches() }
        .onExitCommand {
            if WorkspaceInputCommit.activeTextEditor(store:store)?.hasMarkedText() != true { closeSearch() }
        }
    }
    private func searchOptionChip(_ title: String, help: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? MindMapTheme.selection : MindMapTheme.secondaryText)
                .padding(.horizontal, 6)
                .frame(height: 22)
                .background(active ? MindMapTheme.selectionSurface : MindMapTheme.controlFill,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(active ? MindMapTheme.selection : .clear, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .help(help)
    }
    private func replaceSingleSearchMatch() {
        guard !store.query.isEmpty, commitActiveInput(), let id = store.selectedID,
              let topic = store.sheet.find(id) else { return }
        let updated = WorkspaceDerivedContent.replaceText(topic.title, query: store.query, with: replacement, options: searchOptions)
        if updated != topic.title {
            store.rename(id, updated)
        }
        navigateSearch(forward: true)
    }
    private func replaceSearchMatches() {
        guard !store.query.isEmpty,commitActiveInput() else { return }
        let query = store.query
        let options = searchOptions
        let repl = replacement
        func visit(_ t: inout Topic) {
            t.title = WorkspaceDerivedContent.replaceText(t.title, query: query, with: repl, options: options)
            for i in t.children.indices { visit(&t.children[i]) }
        }
        if options.allSheets {
            store.transact { book in
                for sIdx in book.sheets.indices {
                    visit(&book.sheets[sIdx].root)
                    for i in book.sheets[sIdx].floating.indices { visit(&book.sheets[sIdx].floating[i]) }
                }
            }
        } else {
            store.modifySheet { s in
                visit(&s.root)
                for i in s.floating.indices { visit(&s.floating[i]) }
            }
        }
    }
    private func navigateSearch(forward:Bool) {
        if search,searchFocused,store.editingID == nil,
           let editor=WorkspaceInputCommit.activeTextEditor(store:store),
           editor.string == store.query {
            // Result navigation does not end the active query's native edit.
            guard !editor.hasMarkedText() else { return }
        } else {
            guard commitActiveInput() else { return }
        }
        let result=derivedContent.search(in:store,options:searchOptions)
        let matches=result.matches
        guard !matches.isEmpty else{return}
        let current=store.selectedID.flatMap { result.indices[$0] }
        let next:Int
        if let current {next=(current+(forward ? 1 : matches.count-1)) % matches.count}
        else {next=forward ? 0 : matches.count-1}
        let target = matches[next]
        if target.sheetIndex != store.sheetIndex {
            store.switchSheet(target.sheetIndex)
        }
        revealSearchMatch(target.topic.id)
    }
    private func toggleFocus() {
        guard commitActiveInput() else { return }
        if !editingWorkspaceVisible || outline {
            guard switchWorkspaceMode("map") else { return }
        }
        if store.focusID != nil {
            store.focusID = nil
            CanvasZoom.perform(.fit,in:store)
            restoreCanvasFocus()
        } else if let id=store.selectedID {
            revealTopic(id)
            restoreCanvasFocus()
        }
    }
    private func expandAncestors(of id: UUID) {
        let sheet=store.sheet
        guard sheet.find(id) != nil else { return }
        // One ancestry index includes collapsed and floating branches.
        var parents:[UUID:UUID]=[:]
        var collapsed=Set<UUID>()
        var pending=[sheet.root]+sheet.floating
        while let topic=pending.popLast() {
            if topic.collapsed {collapsed.insert(topic.id)}
            for child in topic.children {parents[child.id]=topic.id}
            pending.append(contentsOf:topic.children)
        }
        var ancestors=Set<UUID>(),cursor=id
        while let parent=parents[cursor],ancestors.insert(parent).inserted {cursor=parent}
        let toExpand=ancestors.intersection(collapsed)
        if !toExpand.isEmpty {
            store.modifySheet { current in
                for ancestor in toExpand {current.update(ancestor){$0.collapsed=false}}
            }
        }
    }
    private func revealSearchMatch(_ id: UUID) {
        guard store.sheet.find(id) != nil else { return }
        expandAncestors(of: id)
        store.select(id)
        NotificationCenter.default.post(
            name: Notification.Name("AexusRevealTopic"),
            object: store,
            userInfo: ["topicID": id, "center": true]
        )
    }
    private func revealTopic(_ id:UUID) {
        guard store.sheet.find(id) != nil else { return }
        expandAncestors(of: id)
        store.select(id);store.focusID=id;store.fitRequest += 1
    }
    private func zoomText(_ value:Double)->String {
        let scale=CanvasZoom.clamped(value)
        if scale < 0.01 { return String(format:"%.1f%%",scale*100) }
        return "\(Int((scale*100).rounded()))%"
    }
    private var zoomLabel:String {zoomText(store.zoom)}
    private var canvasControlsEnabled:Bool {
        editingWorkspaceVisible && !outline
    }
    private func sheetTab(_ i:Int,_ title:String,_ id:UUID)->some View {
        let flexibleMaxWidth: CGFloat = store.workbook.sheets.count <= 3 ? 280 : 200
        return WorkspaceSheetTab(
            id:id,title:title,selected:store.sheetIndex==i,isRenaming:renameID==id,
            renameDraft:$sheetName,
            canMoveLeft:i>0,canMoveRight:i<store.workbook.sheets.count-1,
            canDelete:store.workbook.sheets.count>1,
            maxTabWidth: flexibleMaxWidth,
            onSelect:{ _ = switchToSheet(id) },
            onRename:{ beginRename(id) },
            onCommitRename:{ finishRename() },
            onCancelRename:{ cancelRename() },
            onDuplicate:{ duplicateSheet(id) },
            onNewSheetFromBranch: hasTopicSelection ? { editWorkspace { store.newSheetFromSelectedBranch() } } : nil,
            onMoveLeft:{ moveSheet(id,by:-1) },
            onMoveRight:{ moveSheet(id,by:1) },
            onDelete:{ deleteSheet(id) },
            onDrop:{ values in
                guard commitActiveInput(),let raw=values.first,let uuid=UUID(uuidString:raw),
                      let from=store.workbook.sheets.firstIndex(where:{$0.id==uuid}),
                      let target=store.workbook.sheets.firstIndex(where:{$0.id==id}),from != target else { return false }
                store.reorderSheet(from,target)
                return true
            }
        )
    }
    private var sheetMenu:some View {
        WorkspaceCompactButton(glyph:"sheets",title:"Sheets",active:sheetPresented) { togglePopover(.sheets) }
            .popover(isPresented:$sheetPresented,arrowEdge:.top) {
                VStack(alignment:.leading,spacing:0) {
                    popoverHeading("Sheets")
                    ScrollView {
                        VStack(spacing:0) {
                            ForEach(Array(store.workbook.sheets.enumerated()),id:\.element.id) { i,s in
                                panelRow(s.title,"sheets",selected:store.sheetIndex==i) {
                                    if switchToSheet(s.id) { sheetPresented=false }
                                }
                            }
                        }
                    }
                    .frame(maxHeight:224)
                    horizontalRule.padding(.vertical,MindMapTheme.Spacing.xxs)
                    panelRow("New Blank Sheet","plus") {
                        editWorkspace { store.addSheet();sheetPresented=false }
                    }
                    panelRow("New Sheet from Selected Branch","tree",enabled:hasTopicSelection) {
                        editWorkspace { store.newSheetFromSelectedBranch();sheetPresented=false }
                    }
                    panelRow("New from Template…","templates") { presentGallery(forSheet:true) }
                    Menu("New Structure") {
                        ForEach(Skeleton.allCases,id:\.self) { kind in
                            Button(kind.title) {
                                editWorkspace {
                                    store.addSheet(skeleton:kind,title:kind.title)
                                    sheetPresented=false
                                }
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .font(MindMapTheme.Typography.control)
                    .padding(.horizontal,MindMapTheme.Spacing.sm)
                    .frame(minHeight:MindMapTheme.Metrics.minimumHitTarget)
                }
                .padding(MindMapTheme.Spacing.sm)
                .frame(width:248)
                .background(surface.panel)
            }
    }
    private var zoomMenu:some View {
        Button { togglePopover(.zoom) } label: {
            HStack(spacing:MindMapTheme.Spacing.xxs) {
                Text(zoomLabel)
                    .font(MindMapTheme.Typography.caption.weight(.medium))
                    .foregroundStyle(surface.primaryText)
                    .monospacedDigit()
                    .frame(minWidth:42,alignment:.trailing)
                MindMapIcon(.chevronDown,size:10)
            }
            .padding(.horizontal,MindMapTheme.Spacing.xs)
            .frame(minWidth:68,minHeight:MindMapTheme.Metrics.minimumHitTarget)
            .foregroundStyle(surface.primaryText)
            .background(zoomPresented ? surface.pressedFill : .clear,
                        in:RoundedRectangle(cornerRadius:MindMapTheme.Radius.control))
            .contentShape(RoundedRectangle(cornerRadius:MindMapTheme.Radius.control))
        }
        .buttonStyle(WorkspacePressStyle())
        .mindMapPointingHand()
        .help("Zoom · ⌘+ / ⌘− · Fit Map ⌘0 · Actual Size ⇧⌘0")
        .accessibilityLabel("Canvas zoom")
        .accessibilityValue(zoomLabel)
        .popover(isPresented:$zoomPresented,arrowEdge:.top) {
            VStack(alignment:.leading,spacing:MindMapTheme.Spacing.xxs) {
                HStack {
                    Text("Zoom").font(MindMapTheme.Typography.section)
                    Spacer()
                    Text(zoomLabel).font(MindMapTheme.Typography.caption)
                        .monospacedDigit().foregroundStyle(MindMapTheme.secondaryText)
                }
                .padding(.horizontal,MindMapTheme.Spacing.sm)
                .padding(.top,MindMapTheme.Spacing.sm)
                Slider(value:Binding(
                    get:{log(CanvasZoom.clamped(store.zoom))},
                    set:{CanvasZoom.perform(.scrub(exp($0)),in:store)}
                ),in:log(CanvasZoom.minimumScale)...log(CanvasZoom.maximumScale))
                    .padding(.horizontal,MindMapTheme.Spacing.sm)
                    .accessibilityLabel("Zoom level")
                    .accessibilityValue(zoomLabel)
                horizontalRule.padding(.vertical,MindMapTheme.Spacing.xxs)
                panelRow("Actual Size","focus",selected:abs(store.zoom-1)<0.005,shortcut:"⇧⌘0") {
                    CanvasZoom.perform(.actualSize,in:store);zoomPresented=false
                }
                panelRow("Fit Map","fit",shortcut:"⌘0") {
                    CanvasZoom.perform(.fit,in:store);zoomPresented=false
                }
                horizontalRule.padding(.vertical,MindMapTheme.Spacing.xxs)
                ForEach(CanvasZoom.stops.filter{$0 != 1},id:\.self) { scale in
                    panelRow(zoomText(scale),"search",
                             selected:abs(store.zoom-scale)<0.000_001) {
                        CanvasZoom.perform(.scale(scale),in:store);zoomPresented=false
                    }
                }
            }
            .padding(MindMapTheme.Spacing.sm)
            .frame(width:208)
            .background(surface.panel)
            .tint(surface.selection)
        }
    }
    /// Canvas navigation floats above the sheet strip. Its material is confined
    /// to the controls, so the remaining canvas continues receiving native input.
    private func canvasControls(compact: Bool) -> some View {
        HStack(spacing: compact ? 0 : MindMapTheme.Spacing.xxs) {
            if !compact {
                WorkspaceCompactButton(glyph:"focus",title:store.focusID == nil ? "Focus Branch":"Exit Focus",
                                       active:store.focusID != nil,
                                       enabled:store.focusID != nil || hasTopicSelection) { toggleFocus() }
                    .snapshotGeometry("canvas.focus")
                    .transition(canAnimateInterface ? .opacity.combined(with: .scale(scale: 0.94)) : .identity)
                WorkspaceCompactButton(glyph:"minimap",title:"Minimap",active:store.showMinimap,
                                       enabled:canvasControlsEnabled) { store.showMinimap.toggle() }
                    .snapshotGeometry("canvas.minimap-toggle")
                    .transition(canAnimateInterface ? .opacity.combined(with: .scale(scale: 0.94)) : .identity)
                Rectangle().fill(surface.separator)
                    .frame(width:MindMapTheme.hairline(for:displayScale),height:18)
                    .padding(.horizontal,2)
                    .accessibilityHidden(true)
                    .transition(canAnimateInterface ? .opacity : .identity)
            }
            HStack(spacing:0) {
                WorkspaceCompactButton(glyph:"minus",title:"Zoom Out",
                                       enabled:canvasControlsEnabled &&
                                        CanvasZoom.scale(after:store.zoom,direction:-1) < CanvasZoom.clamped(store.zoom)-0.000_001) {
                    CanvasZoom.perform(.zoomOut,in:store)
                }
                zoomMenu.disabled(!canvasControlsEnabled)
                WorkspaceCompactButton(glyph:"plus",title:"Zoom In",
                                       enabled:canvasControlsEnabled && store.zoom < CanvasZoom.maximumScale) {
                    CanvasZoom.perform(.zoomIn,in:store)
                }
            }
            // Retain this name for existing native action/geometry consumers.
            .snapshotGeometry("footer.zoom")
            if !compact {
                WorkspaceCompactButton(glyph:"fit",title:"Fit Map",enabled:canvasControlsEnabled) {
                    CanvasZoom.perform(.fit,in:store)
                }
                .snapshotGeometry("canvas.fit")
                .transition(canAnimateInterface ? .opacity.combined(with: .scale(scale: 0.94)) : .identity)
            }
        }
        .animation(interfaceAnimation(MindMapMotion.panel), value: compact)
        .padding(3)
        .background {
            if surface != nil {
                Capsule().fill(surface.panel.opacity(0.94))
            } else {
                Capsule().fill(MindMapTheme.panel.opacity(0.88))
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .overlay {
            Capsule().strokeBorder(surface.separator,lineWidth:MindMapTheme.hairline(for:displayScale))
                .allowsHitTesting(false)
        }
        .shadow(color:MindMapTheme.shadow,radius:MindMapTheme.Shadow.floatingRadius,y:MindMapTheme.Shadow.floatingY)
        .fixedSize()
        .accessibilityElement(children:.contain)
        .accessibilityLabel("Canvas controls")
        .snapshotGeometry("canvas.controls")
    }
    private func focusExitControl(compact: Bool) -> some View {
        let exitLabel = isLocalizedChinese ? "退出聚焦" : "Exit Focus"
        return Button { toggleFocus() } label: {
            HStack(spacing: compact ? 0 : MindMapTheme.Spacing.xs) {
                MindMapIcon(.chevronLeft,size:14)
                if !compact {
                    Text(exitLabel).font(MindMapTheme.Typography.control.weight(.medium))
                    Text("Esc").font(MindMapTheme.Typography.caption)
                        .foregroundStyle(surface.secondaryText)
                        .padding(.leading,MindMapTheme.Spacing.xxs)
                }
            }
            .padding(.horizontal, compact ? MindMapTheme.Spacing.sm : MindMapTheme.Spacing.md)
            .frame(minWidth: 32, minHeight: 32, maxHeight: 32)
            .foregroundStyle(surface.primaryText)
            .contentShape(Capsule())
        }
        .buttonStyle(NativeActionButtonStyle(identifier: "canvas.exit-focus", title: exitLabel, kind: .plain))
        .help(exitLabel)
        .accessibilityLabel(exitLabel)
        .background {
            if surface != nil {
                Capsule().fill(surface.panel.opacity(0.94))
            } else {
                Capsule().fill(MindMapTheme.panel.opacity(0.84))
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .overlay {
            Capsule().strokeBorder(surface.border,lineWidth:MindMapTheme.hairline(for:displayScale))
                .allowsHitTesting(false)
        }
        .shadow(color:MindMapTheme.shadow,radius:MindMapTheme.Shadow.floatingRadius,y:MindMapTheme.Shadow.floatingY)
        .help(workspaceToolHelp("Exit Focus"))
        .accessibilityIdentifier("canvas.exit-focus")
        .snapshotGeometry("canvas.exit-focus")
    }
    private var footer:some View {
        HStack(spacing:MindMapTheme.Spacing.xs) {
            sheetMenu
            Rectangle().fill(surface.separator)
                .frame(width:MindMapTheme.hairline(for:displayScale),height:18)
                .accessibilityHidden(true)
            ScrollViewReader { proxy in
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:MindMapTheme.Spacing.xxs) {
                        ForEach(Array(store.workbook.sheets.enumerated()),id:\.element.id) { i,s in
                            sheetTab(i, PitchScene.localizedSheetTitle(s.title, chinese: isLocalizedChinese), s.id)
                                .transition(canAnimateInterface
                                    ? .opacity.combined(with:.offset(y:5)) : .identity)
                        }
                    }
                    .frame(height:32,alignment:.center)
                    .animation(interfaceAnimation(MindMapMotion.reflow),value:store.workbook.sheets.map(\.id))
                }
                .onAppear {
                    // A workbook can restore a sheet outside the initial viewport.
                    // Reveal its tab before applying animations to later switches.
                    proxy.scrollTo(store.sheet.id,anchor:.center)
                }
                .onChange(of:store.sheet.id) { _,id in
                    withAnimation(interfaceAnimation(MindMapMotion.reflow)) { proxy.scrollTo(id,anchor:.center) }
                }
                .onChange(of:store.workbook.sheets.map(\.id)) { _,_ in
                    withAnimation(interfaceAnimation(MindMapMotion.reflow)) { proxy.scrollTo(store.sheet.id,anchor:.center) }
                }
            }
            .mask {
                if store.workbook.sheets.count > 3 {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 18)
                    }
                } else {
                    Color.black
                }
            }
            .snapshotGeometry("footer.sheets")
            // Pinned outside ScrollView so "+" never scrolls off-screen with 23+ sheets!
            WorkspaceCompactButton(glyph:"plus",title:"New Blank Sheet") {
                editWorkspace { store.addSheet() }
            }
            .contextMenu {
                Button(isLocalizedChinese ? "新建空白工作表" : "New Blank Sheet") { editWorkspace { store.addSheet() } }
                Button(isLocalizedChinese ? "从选中分支新建工作表" : "New Sheet from Selected Branch") { editWorkspace { store.newSheetFromSelectedBranch() } }
                    .disabled(!hasTopicSelection)
                Button(isLocalizedChinese ? "从模板新建…" : "New from Template…") { presentGallery(forSheet:true) }
            }
            .snapshotGeometry("footer.add-sheet")
            Spacer(minLength:MindMapTheme.Spacing.xxs)
            let topicCount=derivedContent.count(in:store)
            let wordCount=derivedContent.wordCount(in:store)
            let statsText = isLocalizedChinese
                ? "\(topicCount) 个主题 · \(wordCount) 字"
                : "\(topicCount) \(topicCount == 1 ? "topic":"topics") · \(wordCount) \(wordCount == 1 ? "word":"words")"
            Text(statsText)
                .font(MindMapTheme.Typography.caption)
                .foregroundStyle(surface.secondaryText)
                .monospacedDigit()
                .fixedSize()
                .padding(.horizontal,MindMapTheme.Spacing.xxs)
        }
        .padding(.horizontal,MindMapTheme.Spacing.sm)
        .frame(height:34)
        .background(chromeBackground)
    }
    private var exportDialog:some View {
        let zh = isLocalizedChinese
        let scopeSummary: String = {
            switch exportScope {
            case "all":
                let totalTopics = store.workbook.sheets.reduce(0) { $0 + $1.allTopics.count }
                return zh
                    ? "\(store.workbook.sheets.count) 张工作表 · \(totalTopics) 个主题"
                    : "\(store.workbook.sheets.count) sheets · \(totalTopics) topics"
            case "branch":
                let count = store.selectedTopic?.count ?? store.sheet.allTopics.count
                let name = store.selectedTopic?.title ?? store.sheet.root.title
                return zh ? "分支「\(name)」· \(count) 个主题" : "Branch “\(name)” · \(count) topics"
            default:
                return zh ? "工作表「\(store.sheet.title)」· \(store.sheet.allTopics.count) 个主题" : "Sheet “\(store.sheet.title)” · \(store.sheet.allTopics.count) topics"
            }
        }()
        return VStack(alignment:.leading,spacing:14) {
            HStack {
                MindMapIcon(.export, size: 18).foregroundStyle(surface.selection)
                Text(zh ? "导出思维导图" : "Export Mind Map").font(MindMapTheme.Typography.heading)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(zh ? "导出范围" : "Scope").font(MindMapTheme.Typography.section).foregroundStyle(surface.secondaryText)
                Picker(zh ? "导出范围" : "Scope", selection: $exportScope) {
                    Text(zh ? "当前工作表" : "Current Sheet").tag("sheet")
                    Text(zh ? "全部工作表" : "All Sheets").tag("all")
                    Text(zh ? "选中分支" : "Selected Branch").tag("branch")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(scopeSummary)
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(surface.secondaryText)
            }
            Picker(zh ? "导出格式" : "Format",selection:$exportFormat){
                Text(zh ? "PNG 图片 (.png)" : "PNG Image (.png)").tag("png")
                Text(zh ? "JPEG 图片 (.jpg)" : "JPEG Image (.jpg)").tag("jpeg")
                Text(zh ? "SVG 矢量图 (.svg)" : "SVG Vector (.svg)").tag("svg")
                Text(zh ? "PDF 文档 (.pdf)" : "PDF Document (.pdf)").tag("pdf")
                Text("Markdown (.md)").tag("markdown")
                Text(zh ? "OPML 大纲 (.opml)" : "OPML Outline (.opml)").tag("opml")
                Text(zh ? "纯文本 (.txt)" : "Plain Text (.txt)").tag("txt")
                Text(zh ? "HTML 网页 (.html)" : "HTML Document (.html)").tag("html")
                Text("FreeMind (.mm)").tag("mm")
                Text(zh ? "CSV 表格 (.csv)" : "CSV Spreadsheet (.csv)").tag("csv")
                Text(zh ? "Mermaid 图表 (.mmd)" : "Mermaid Diagram (.mmd)").tag("mermaid")
                Text(zh ? "JSON 工作簿 (.json)" : "JSON Workbook (.json)").tag("json")
            }
            if ["png","jpeg"].contains(exportFormat) {
                Picker(zh ? "清晰度" : "Resolution",selection:$exportScale){
                    Text("1×").tag(1.0);Text("2×").tag(2.0);Text("3×").tag(3.0)
                }.pickerStyle(.segmented)
            }
            if ["png","svg","pdf"].contains(exportFormat) {
                Toggle(zh ? "透明背景" : "Transparent background",isOn:$transparent)
                    .toggleStyle(.mindMapCheckbox)
            }
            HStack {
                Spacer()
                Button(zh ? "取消" : "Cancel"){pendingExport=nil;showExport=false}.keyboardShortcut(.cancelAction)
                Button(zh ? "导出…" : "Export…") { queueExport() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(MindMapTheme.Spacing.xxl)
        .frame(width:400)
        .background(surface.panel)
        .foregroundStyle(surface.primaryText)
        .tint(surface.selection)
    }
    @discardableResult private func switchToSheet(_ id:UUID)->Bool {
        if store.sheet.id == id { return true }
        guard commitActiveInput(),let index=store.workbook.sheets.firstIndex(where:{$0.id==id}) else { return false }
        store.switchSheet(index)
        if mapCanvasVisible { restoreCanvasFocus() }
        return true
    }
    private func beginRename(_ id:UUID) {
        guard commitActiveInput(),let sheet=store.workbook.sheets.first(where:{$0.id==id}) else { return }
        sheetName=sheet.title
        renameID=id
    }
    private func finishRename() {
        guard let id=renameID,
              WorkspaceInputCommit.activeTextEditor(store:store)?.hasMarkedText() != true else { return }
        let name=sheetName.trimmingCharacters(in:.whitespacesAndNewlines)
        // Clear ownership before blur or a document revision can re-enter.
        renameID=nil
        sheetName=""
        guard !name.isEmpty,
              let index=store.workbook.sheets.firstIndex(where:{$0.id==id}),
              store.workbook.sheets[index].title != name else { return }
        store.renameSheet(index,name)
    }
    private func cancelRename() {
        guard WorkspaceInputCommit.activeTextEditor(store:store)?.hasMarkedText() != true else { return }
        renameID=nil
        sheetName=""
    }
    private func duplicateSheet(_ id:UUID) {
        guard commitActiveInput(),let index=store.workbook.sheets.firstIndex(where:{$0.id==id}) else { return }
        store.duplicateSheet(index)
    }
    private func deleteSheet(_ id:UUID) {
        guard store.workbook.sheets.count>1,commitActiveInput(),
              let index=store.workbook.sheets.firstIndex(where:{$0.id==id}) else { return }
        store.deleteSheet(index)
    }
    private func moveSheet(_ id:UUID,by offset:Int) {
        guard commitActiveInput(),let index=store.workbook.sheets.firstIndex(where:{$0.id==id}),
              store.workbook.sheets.indices.contains(index+offset) else { return }
        store.reorderSheet(index,index+offset)
    }
    private func insertImage() {
        guard let id=store.selectedID,store.sheet.find(id) != nil else{return}
        let sourceSheetID=store.sheet.id
        guard allowsNativePanel("Insert Image") else { return }
        let p=NSOpenPanel();p.allowedContentTypes=[.image];p.allowsMultipleSelection=false;p.canChooseDirectories=false
        guard p.runModal() == .OK,let url=p.url else{return}
        do {
            let data=try Data(contentsOf:url)
            guard let image=NSImage(data:data),image.isValid else{
                reportError("This file could not be opened as an image.");return
            }
            guard let index=store.workbook.sheets.firstIndex(where:{$0.id==sourceSheetID}),
                  store.workbook.sheets[index].find(id) != nil else{
                reportError("The topic was removed while choosing the image. Select a topic and try again.");return
            }
            store.transact { workbook in
                workbook.sheets[index].update(id) { topic in
                    topic.image=data
                    topic.resetImageDisplaySize()
                    topic.setImageIntrinsicSize(image.size)
                }
            }
        }catch{reportError(error.localizedDescription)}
    }
    private func allowsNativePanel(_ action:String)->Bool {
        guard NSApp?.activationPolicy() != .prohibited else {
            reportError("\(action) requires an interactive window or an explicit destination.")
            return false
        }
        return true
    }
    private func reportError(_ message:String) {
        if NSApp?.activationPolicy() == .prohibited {
            NotificationCenter.default.post(name:.xmindWorkspaceError,object:store,userInfo:["message":message])
        } else {
            errorText=message
        }
    }
    private func commitActiveInput()->Bool {
        let host=WorkspaceTransientObserver.NativeView.hostWindow(for:store)
        if host == nil {
            // Preserve a truly headless standalone action, but never borrow a
            // different document or a native popover merely because it is key.
            guard documentActions == nil, WorkspaceInputCommit.explicitWindowContext == nil,
                  NSApp?.keyWindow == nil, NSApp?.mainWindow == nil else { return false }
        }
        do {
            try WorkspaceInputCommit.commit(in:host,store:store)
            // Native input commit can drain the run loop. A document may have
            // detached during that boundary without changing its own revision.
            if let host,
               !WorkspaceTransientObserver.NativeView.isAttached(in:host,store:store) { return false }
            return true
        } catch {
            if WorkspaceInputCommit.isCompositionInProgress(error) {
                // An alert would steal focus and end the composition we preserved.
                if NSApp?.activationPolicy() == .prohibited {
                    reportError(error.localizedDescription)
                } else {
                    NSSound.beep()
                }
            } else {reportError(error.localizedDescription)}
            return false
        }
    }
    private func openFile() {
        guard commitActiveInput() else{return}
        if let documentActions {
            closePopovers()
            documentActions.onOpenPanel()
            return
        }
        guard allowsNativePanel("Open") else { return }
        let p=NSOpenPanel()
        let xmind=UTType(filenameExtension:"xmind") ?? .data
        let md=UTType(filenameExtension:"md") ?? .plainText
        let mmd=UTType(filenameExtension:"mmd") ?? .plainText
        let mermaid=UTType(filenameExtension:"mermaid") ?? .plainText
        let opml=UTType(filenameExtension:"opml") ?? .xml
        let mm=UTType(filenameExtension:"mm") ?? .xml
        p.allowedContentTypes=[xmind,.json,md,mmd,mermaid,opml,.plainText,mm]
        p.allowsMultipleSelection=false
        guard p.runModal() == .OK,let url=p.url else{return}
        openURL(url)
    }
    private func openURL(_ url:URL) {
        if let documentActions {
            guard commitActiveInput() else { return }
            closePopovers()
            documentActions.onOpen(url)
            return
        }
        // Resolve the current document before reading the destination.
        // Choosing Save can rewrite this same URL.
        guard confirmDiscard() else{return}
        do {
            let ext=url.pathExtension.lowercased()
            let isNativeFormat=["xmind","json"].contains(ext) || !["md","markdown","mmd","mermaid","opml","txt","text","mm"].contains(ext)
            let book:Workbook
            if ["xmind","json","md","markdown","mmd","mermaid","opml","txt","text","mm"].contains(ext) {
                book=try MindMapArchive.importFile(url:url)
            } else {
                book=try MindMapArchive.load(url)
            }
            guard !book.sheets.isEmpty else {
                throw MindMapArchiveError.invalidContent("No sheets")
            }
            store.load(book,url:isNativeFormat ? url : nil)
            if isNativeFormat,let app=NSApp,app.activationPolicy() != .prohibited {
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
            }
            switchWorkspaceMode("map")
        } catch {reportError(error.localizedDescription)}
    }
    private func confirmDiscard()->Bool {
        guard commitActiveInput() else{return false}
        guard store.isDirty else{return true}
        guard allowsNativePanel("Save changes") else { return false }
        let alert=NSAlert();alert.messageText="Save changes to this mind map?";alert.informativeText="Unsaved changes will be lost if you continue without saving.";alert.addButton(withTitle:"Save");alert.addButton(withTitle:"Cancel");alert.addButton(withTitle:"Don’t Save")
        switch alert.runModal() {case .alertFirstButtonReturn:saveFile();return !store.isDirty;case .alertThirdButtonReturn:return true;default:return false}
    }
    private func saveFile(as force:Bool=false) {
        guard commitActiveInput() else{return}
        if let onSave=documentActions?.onSave {
            _ = onSave(force)
            return
        }
        var url=store.fileURL
        if url==nil || force {
            guard allowsNativePanel("Save As") else { return }
            let panel=NSSavePanel()
            panel.allowedContentTypes=[UTType(filenameExtension:"xmind") ?? .data]
            panel.nameFieldStringValue=(store.fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled")+".xmind"
            guard panel.runModal() == .OK else{return}
            url=panel.url
        }
        guard let url else{return}
        do {
            let book=store.workbookForSaving
            if url.pathExtension.lowercased()=="json" {
                let encoder=JSONEncoder()
                encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
                try encoder.encode(book).write(to:url,options:.atomic)
            } else {
                try MindMapArchive.save(book,to:url)
            }
            store.markSaved(url:url)
            if let app=NSApp,app.activationPolicy() != .prohibited {
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
            }
        } catch {reportError(error.localizedDescription)}
    }
    private func queueExport() {
        guard let window=WorkspaceTransientObserver.NativeView.hostWindow(for:store) else { return }
        // Input was committed before opening the options sheet. Capture this
        // document now; dismissal must never submit another window's field.
        let sheetID: UUID? = exportScope == "all" ? nil : store.sheet.id
        let branchID: UUID? = exportScope == "branch" ? store.selectedTopic?.id : nil
        pendingExport=ExportRequest(book:store.workbookForSaving,format:exportFormat,
                                    scale:exportScale,transparent:transparent,
                                    sheetID:sheetID,branchID:branchID,
                                    filename:store.fileURL?.deletingPathExtension().lastPathComponent ?? store.sheet.title,
                                    window:window)
        showExport=false
    }
    private func printActiveSheet() {
        guard allowsNativePanel("Print"),
              let window = WorkspaceTransientObserver.NativeView.hostWindow(for: store) else { return }
        do {
            var singleBook = store.workbookForSaving
            singleBook.sheets = [store.sheet]
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("aexus-print-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            try MindMapExport.write(singleBook, format: "png", to: tempURL, scale: 2.0, transparent: false)
            guard let image = NSImage(contentsOf: tempURL) else {
                reportError("Could not prepare sheet for printing.")
                return
            }
            let imageView = NSImageView(frame: NSRect(origin: .zero, size: image.size))
            imageView.image = image
            imageView.imageScaling = .scaleProportionallyDown
            let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
            printInfo.isHorizontallyCentered = true
            printInfo.isVerticallyCentered = true
            printInfo.horizontalPagination = .fit
            printInfo.verticalPagination = .fit
            let operation = NSPrintOperation(view: imageView, printInfo: printInfo)
            operation.showsPrintPanel = true
            operation.showsProgressPanel = true
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } catch {
            reportError(error.localizedDescription)
        }
    }
    private func completeExport() {
        guard let request=pendingExport else { return }
        pendingExport=nil
        guard WorkspaceTransientObserver.NativeView.isAttached(in:request.window,store:store) else { return }
        WorkspaceInputCommit.withWindowContext(in:request.window,store:store) {
            exportFile(request)
        }
    }
    private func exportFile(_ request:ExportRequest) {
        guard allowsNativePanel("Export") else{return}
        let panel=NSSavePanel()
        let ext=["markdown":"md","mermaid":"mmd","jpeg":"jpg"][request.format] ?? request.format
        panel.allowedContentTypes=[UTType(filenameExtension:ext) ?? .data]
        panel.nameFieldStringValue=request.filename+"."+ext
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {
            try MindMapExport.write(request.book,format:request.format,to:url,
                                  scale:request.scale,transparent:request.transparent,
                                  sheetID:request.sheetID,branchID:request.branchID)
            showToast("Saved \(url.lastPathComponent)")
        } catch {reportError(error.localizedDescription)}
    }
    private func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        guard NSApp?.activationPolicy() != .prohibited else { return }
        toastTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(2100))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }
    private func copyCurrentCode() {
        if codeVisible {
            liveCode.flushPendingSync(store: store)
            MindCodeClipboard.copyText(liveCode.code)
            liveCode.flashCopiedCode()
            showToast(isLocalizedChinese ? "已复制 \(liveCode.language.displayLabel)" : "Copied \(liveCode.language.displayLabel)")
        } else {
            copyAsMarkdown()
        }
    }
    private func copyAsMarkdown() {
        if codeVisible { liveCode.flushPendingSync(store: store) }
        let md = MindCodeDSL.serialize(store.sheet, language: .markdown)
        MindCodeClipboard.copyText(md)
        showToast(isLocalizedChinese ? "已复制 Markdown" : "Copied Markdown")
    }
    private func copyAsMermaid() {
        if codeVisible { liveCode.flushPendingSync(store: store) }
        let mmd = MindCodeDSL.serialize(store.sheet, language: .mermaid)
        MindCodeClipboard.copyText(mmd)
        showToast(isLocalizedChinese ? "已复制 Mermaid" : "Copied Mermaid")
    }
    private func copyAsPNG(transparent: Bool) {
        if codeVisible { liveCode.flushPendingSync(store: store) }
        do {
            try MindCodeClipboard.copyPNGImage(
                workbook: store.workbookForSaving,
                sheetID: store.sheet.id,
                scale: 2.0,
                transparent: transparent
            )
            showToast(isLocalizedChinese
                ? (transparent ? "已复制透明背景 2× PNG" : "已复制 2× 高清 PNG 图片")
                : (transparent ? "Copied Transparent 2× PNG" : "Copied 2× PNG Image"))
        } catch {
            reportError(error.localizedDescription)
        }
    }
    private func copyAsSVG() {
        if codeVisible { liveCode.flushPendingSync(store: store) }
        do {
            try MindCodeClipboard.copySVG(
                workbook: store.workbookForSaving,
                sheetID: store.sheet.id,
                transparent: false
            )
            showToast(isLocalizedChinese ? "已复制 SVG" : "Copied SVG")
        } catch {
            reportError(error.localizedDescription)
        }
    }
    private func pasteFromCode() {
        guard commitActiveInput() else { return }
        if let count = MindCodeClipboard.pasteFromMarkdownOrMermaid(into: store) {
            showToast("Pasted \(count) \(count == 1 ? "branch" : "branches") from code")
        } else {
            showToast("Clipboard has no Markdown or Mermaid")
        }
    }
    private func quickExport(format: String) {
        if codeVisible { liveCode.flushPendingSync(store: store) }
        guard commitActiveInput(), allowsNativePanel("Export"),
              let window = WorkspaceTransientObserver.NativeView.hostWindow(for: store) else { return }
        let request = ExportRequest(
            book: store.workbookForSaving,
            format: format,
            scale: 2.0,
            transparent: false,
            sheetID: store.sheet.id,
            branchID: nil,
            filename: store.fileURL?.deletingPathExtension().lastPathComponent ?? store.sheet.title,
            window: window
        )
        exportFile(request)
    }
    public func perform(_ action:String) {
        if ["zoom-in","zoom-out","zoom-reset","fit"].contains(action),
           !WorkspaceKeyboardRouting.canZoom(store:store) { return }
        // Keyboard-origin structural commands never consume typing in another field.
        if ["child","sibling","parent","relationship","boundary","summary","callout","copy","paste"].contains(action) {
            guard WorkspaceInputCommit.allowsStructuralCommands(store:store),
                  commitActiveInput() else { return }
        }
        // Always commit active inline edits (and respect IME composition) before
        // sheet/topic mutations so uncommitted text is never discarded.
        if ["new-sheet","new-sheet-branch","bold","copy-style","paste-style","duplicate",
            "collapse","expand-all","collapse-all","toggle-subtree"].contains(action) {
            guard commitActiveInput() else { return }
        }
        switch action {
        case "escape":dismissDeepestTransient(allowFocusFallback:true)
        case "dismiss-transient":dismissDeepestTransient(allowFocusFallback:false)
        case "new","templates":presentGallery(forSheet:false)
        case "template-sheet":presentGallery(forSheet:true)
        case "home","show-home":showHome()
        case "close-document":
            if let documentActions,commitActiveInput() {closePopovers();documentActions.onClose()}
        case "new-blank":createDocument(nil)
        case "showcase":createDocument(.structureShowcase())
        case "tasks":switchWorkspaceMode(mode == nil && tasksVisible ? "map":"tasks")
        case "code":switchWorkspaceMode(mode == nil && codeVisible ? "map":"code")
        case "show-map":switchWorkspaceMode("map")
        case "show-outline":switchWorkspaceMode("outline")
        case "show-tasks":switchWorkspaceMode("tasks")
        case "show-code":switchWorkspaceMode("code")
        case "show-pitch":switchWorkspaceMode("pitch")
        case "show-zen":switchWorkspaceMode("zen")
        case "copy-markdown":copyAsMarkdown()
        case "copy-mermaid":copyAsMermaid()
        case "copy-png":copyAsPNG(transparent: false)
        case "copy-png-transparent":copyAsPNG(transparent: true)
        case "copy-svg":copyAsSVG()
        case "paste-code":pasteFromCode()
        case "details":showDetails("Notes")
        case "note","notes","popover-notes":openQuickPopover(.notes)
        case "label","labels","popover-labels":openQuickPopover(.labels)
        case "boundary-style","boundary-details":showBoundaryDetails()
        case "link","hyperlink","popover-hyperlink":openQuickPopover(.hyperlink)
        case "badge-popover-notes":openQuickPopover(.notes, fromBadge: true)
        case "badge-popover-labels":openQuickPopover(.labels, fromBadge: true)
        case "badge-popover-hyperlink":openQuickPopover(.hyperlink, fromBadge: true)
        case "badge-popover-equation":openQuickPopover(.equation, fromBadge: true)
        case "task":showDetails("Task")
        case "equation","popover-equation":openQuickPopover(.equation)
        case "media":showDetails("Media")
        case "image":if commitActiveInput(),revealEditingWorkspace(){insertImage()}
        case "marker","markers":toggleMarkerDrawer()
        case "insert":toggleInsertPanel()
        case "close-insert":insertPresented=false;restoreCanvasFocus()
        case "zoom-in":CanvasZoom.perform(.zoomIn,in:store)
        case "zoom-out":CanvasZoom.perform(.zoomOut,in:store)
        case "zoom-reset":CanvasZoom.perform(.actualSize,in:store)
        case "minimap":store.showMinimap.toggle()
        case "focus":toggleFocus()
        case "close-templates":galleryPresented=false;welcomePresented=false;restoreCanvasFocus()
        case "open":openFile()
        case "save":saveFile()
        case "saveAs":saveFile(as:true)
        case "print":if commitActiveInput() { printActiveSheet() }
        case "export":
            if !showExport,commitActiveInput(),allowsNativePanel("Export") {
                pendingExport=nil;showExport=true
            }
        case "find":showSearch()
        case "find-next":navigateSearch(forward:true)
        case "find-previous":navigateSearch(forward:false)
        case "outline":switchWorkspaceMode(mode == nil && outline ? "map":"outline")
        case "pitch":switchWorkspaceMode("pitch")
        case "zen":switchWorkspaceMode("zen")
        case "close-mode":closePresentation()
        case "inspector":toggleInspector()
        case "fit":CanvasZoom.perform(.fit,in:store)
        case "undo":textHistory.changeHistory(redo:false,store:store)
        case "redo":textHistory.changeHistory(redo:true,store:store)
        case "child":_ = store.addChild()
        case "sibling":_ = store.addSibling()
        case "parent":store.addParent()
        case "relationship":
            if store.selection.count >= 2 { store.addRelationship() }
            else { store.beginInteractiveRelationship() }
        case "boundary":store.addBoundary()
        case "summary":store.addSummary()
        case "callout":store.addCallout()
        case "bold":
            if !store.selection.isEmpty {
                let ids = store.selection
                let allBold = ids.allSatisfy { store.sheet.find($0)?.style.bold == true }
                store.modifySheet { sheet in
                    for id in ids { sheet.update(id) { $0.style.bold = !allBold } }
                }
            }
        case "copy-style":store.copyStyle()
        case "paste-style":store.pasteStyle()
        case "duplicate":store.duplicateSelection()
        case "collapse":store.toggleCollapse()
        case "toggle-subtree":
            if let id = store.selectedID, let topic = store.sheet.find(id) {
                func hasCollapsed(_ node: Topic) -> Bool {
                    node.collapsed || node.children.contains(where: hasCollapsed)
                }
                if hasCollapsed(topic) { store.expandSubtree(of: id) }
                else { store.collapseSubtree(of: id) }
            } else {
                store.expandAll()
            }
        case "expand-all":store.expandAll()
        case "collapse-all":store.collapseAll()
        case "new-sheet":
            store.addSheet()
            if mapCanvasVisible { restoreCanvasFocus() }
        case "new-sheet-branch":
            store.newSheetFromSelectedBranch()
            if mapCanvasVisible { restoreCanvasFocus() }
        case "copy":TopicClipboard.copy(from:store)
        case "paste":TopicClipboard.paste(into:store)
        default:break
        }
        syncWorkspaceMode()
    }
}
