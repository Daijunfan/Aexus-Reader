import SwiftUI
import AppKit
import QuartzCore
import MindMapCore
import MindMapCanvas

/// A permanent document bar above a single native content mount. Each editor
/// keeps its own hosting view while Home and other documents are visible.
@MainActor
public struct DocumentWorkspace: View {
    @ObservedObject private var documents: WorkspaceDocuments
    private let snapshotScene: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.pitchMotionCapture) private var pitchMotionCapture
    @Environment(\.mindMapLocalizedChinese) private var envLocalizedChinese

    private var effectiveChinese: Bool {
        envLocalizedChinese || MindMapTheme.systemPrefersChinese
    }

    public init(documents: WorkspaceDocuments, snapshotScene: String = "map") {
        self.documents = documents
        self.snapshotScene = snapshotScene
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !documents.isPresentationMode {
                DocumentTabsBar(
                    documents: documents,
                    onDuplicate: { id in
                        do { _ = try documents.duplicateDocument(id) }
                        catch { documents.presentError(error) }
                    },
                    onReorder: { id, targetIndex in
                        documents.reorderDocument(id, to: targetIndex)
                    }
                )
                .environment(\.mindMapLocalizedChinese, effectiveChinese)
            }
            DocumentContentHost(
                documents: documents, snapshotScene: snapshotScene,
                colorScheme: colorScheme, scenePhase: scenePhase, displayScale: displayScale,
                reduceMotion: reduceMotion, localizedChinese: effectiveChinese,
                pitchMotionCapture: pitchMotionCapture,
                recorder: snapshotRecorder
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .snapshotGeometry("documents.content")
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .frame(minWidth: 1010, minHeight: 580)
        .foregroundStyle(MindMapTheme.primaryText)
        .background(MindMapTheme.canvas)
        .tint(MindMapTheme.selection)
        .background {
            DocumentWindowLifecycle(documents: documents)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background {
            WorkspaceWindowChrome(
                background: MindMapTheme.chrome,
                title: documents.activeDocument.map { $0.title + " — Aexus Reader" } ?? (effectiveChinese ? "首页 — Aexus Reader" : "Home — Aexus Reader"),
                isDocumentEdited: documents.activeStore?.isDirty ?? false,
                representedURL: documents.activeStore?.fileURL
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .alert("Aexus Reader", isPresented: Binding(
            get: { NSApp?.activationPolicy() != .prohibited && documents.errorDescription != nil },
            set: { if !$0 { documents.errorDescription = nil } }
        )) {
            Button(effectiveChinese ? "好" : "OK", role: .cancel) { documents.errorDescription = nil }
        } message: {
            Text(documents.errorDescription ?? "")
        }
    }
}

/// Explicit diagnostics for the native document transition. The hidden driver
/// advances the same clock and outgoing image used by interactive navigation.
@MainActor
public enum DocumentNavigationMotion {
    @discardableResult
    public static func setSnapshotMotionSampling(_ enabled: Bool, in root: NSView) -> Bool {
        contentHost(in: root)?.setSnapshotMotionSampling(enabled) ?? false
    }

    @discardableResult
    public static func sampleSnapshotMotion(in root: NSView, at elapsed: TimeInterval) -> Bool {
        contentHost(in: root)?.sampleSnapshotMotion(at: elapsed) ?? false
    }

    public static func snapshotMotionState(in root: NSView) -> [String: Double] {
        contentHost(in: root)?.snapshotMotionState() ?? [:]
    }

    private static func contentHost(in view: NSView) -> DocumentContentHost.NativeView? {
        if let host = view as? DocumentContentHost.NativeView { return host }
        for child in view.subviews {
            if let host = contentHost(in: child) { return host }
        }
        return nil
    }
}

@MainActor
private struct DocumentContentHost: NSViewRepresentable {
    let documents: WorkspaceDocuments
    let snapshotScene: String
    let colorScheme: ColorScheme
    let scenePhase: ScenePhase
    let displayScale: CGFloat
    let reduceMotion: Bool
    let localizedChinese: Bool
    let pitchMotionCapture: PitchMotionCapture?
    let recorder: SnapshotGeometryRecorder?

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        configure(view)
        return view
    }

    func updateNSView(_ nsView: NativeView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: NativeView) {
        view.configure(documents: documents, snapshotScene: snapshotScene,
                       colorScheme: colorScheme, scenePhase: scenePhase, displayScale: displayScale,
                       reduceMotion: reduceMotion, localizedChinese: localizedChinese,
                       pitchMotionCapture: pitchMotionCapture,
                       recorder: recorder)
    }

    static func dismantleNSView(_ nsView: NativeView, coordinator: Void) {
        nsView.invalidate()
    }

    @MainActor
    final class NativeView: NSView {
        private struct HostEnvironment: Equatable {
            let scene: String
            let dark: Bool
            let scenePhase: ScenePhase
            let displayScale: CGFloat
            let reduceMotion: Bool
            let localizedChinese: Bool
            let recorder: ObjectIdentifier?
            let pitchMotionCapture: ObjectIdentifier?
        }

        private final class WeakResponder {
            weak var value: NSResponder?
            init(_ value: NSResponder) { self.value = value }
        }

        private struct NavigationSnapshot {
            let image: NSImage
            let pixelCount: Int
        }

        /// A closed document contributes only pixels. Its live host, input
        /// handlers, recorder and model are never retained by this overlay.
        @MainActor
        private final class OutgoingSnapshotView: NSView {
            let snapshot: NavigationSnapshot
            private(set) var opacity: CGFloat = 1

            init(snapshot: NavigationSnapshot, frame: CGRect) {
                self.snapshot = snapshot
                super.init(frame: frame)
                // Isolate cached-image redraws from the incoming SwiftUI tree.
                wantsLayer = true
                setAccessibilityElement(false)
            }

            required init?(coder: NSCoder) { return nil }

            override var isFlipped: Bool { true }
            override var isOpaque: Bool { false }
            override var acceptsFirstResponder: Bool { false }
            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            func setOpacity(_ value: CGFloat) {
                let next = value.isFinite ? min(1, max(0, value)) : 0
                guard opacity != next else { return }
                opacity = next
                needsDisplay = true
            }

            override func draw(_ dirtyRect: NSRect) {
                guard opacity > 0 else { return }
                snapshot.image.draw(in: bounds, from: .zero, operation: .sourceOver,
                                    fraction: opacity, respectFlipped: true, hints: nil)
            }
        }

        @MainActor
        private final class NavigationDisplayLinkTarget: NSObject {
            weak var owner: NativeView?

            init(owner: NativeView) {
                self.owner = owner
                super.init()
            }

            @objc func tick(_ link: CADisplayLink) {
                guard let owner else { link.invalidate(); return }
                owner.advanceNavigationMotion(at: link.targetTimestamp)
            }
        }

        private weak var documents: WorkspaceDocuments?
        private var snapshotScene = "map"
        private var colorScheme = ColorScheme.light
        private var scenePhase = ScenePhase.active
        private var displayScale: CGFloat = 1
        private var reduceMotion = false
        private var localizedChinese = false
        private var pitchMotionCapture: PitchMotionCapture?
        private var recorder: SnapshotGeometryRecorder?
        private var homeHost: NSHostingView<AnyView>?
        private var homeRecorder: SnapshotGeometryRecorder?
        private weak var homeRecorderParent: SnapshotGeometryRecorder?
        private var shownHost: NSHostingView<AnyView>?
        private var shownRecorder: SnapshotGeometryRecorder?
        private var shownDocumentID: UUID?
        private var hostEnvironments: [UUID: HostEnvironment] = [:]
        private var responders: [UUID: WeakResponder] = [:]
        private var rendering = false
        private var outgoingSnapshot: OutgoingSnapshotView?
        private var transitionBegan: CFTimeInterval?
        private var transitionProgress: Double = 1
        private var transitionSampleTime: CFTimeInterval = 0
        private var snapshotMotionTime: CFTimeInterval?
        private var transitionDisplayLink: CADisplayLink?
        // Wall-clock costs of the latest host change; sampling keeps them intact.
        private var outgoingCaptureMilliseconds: Double = 0
        private var incomingMountMilliseconds: Double = 0
        private lazy var transitionTarget = NavigationDisplayLinkTarget(owner: self)
        // Matches MindMapMotion.panel's duration for the native host boundary.
        private static let transitionDuration: TimeInterval = 0.20
        private static let maximumSnapshotPixels: Double = 16_777_216

        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
        }

        func configure(documents: WorkspaceDocuments, snapshotScene: String,
                       colorScheme: ColorScheme, scenePhase: ScenePhase, displayScale: CGFloat,
                       reduceMotion: Bool, localizedChinese: Bool, pitchMotionCapture: PitchMotionCapture?,
                       recorder: SnapshotGeometryRecorder?) {
            if self.documents !== documents {
                invalidate()
                self.documents = documents
            }
            let appearanceChanged = self.colorScheme != colorScheme || self.displayScale != displayScale
            // Welcome is an actual editor overlay and must reach WorkspaceView.
            // Only document-shell navigation scenes map to an ordinary editor.
            self.snapshotScene = ["home", "documents"].contains(snapshotScene) ? "map" : snapshotScene
            self.colorScheme = colorScheme
            self.scenePhase = scenePhase
            self.displayScale = displayScale
            self.reduceMotion = reduceMotion
            self.localizedChinese = localizedChinese
            self.pitchMotionCapture = pitchMotionCapture
            self.recorder = recorder
            if appearanceChanged || !allowsNavigationMotion { finishNavigationMotion() }
            documents.nativeContentOwner = ObjectIdentifier(self)
            documents.nativeContentUpdate = { [weak self] in self?.render() }
            let liveIDs = Set(documents.documents.map(\.id))
            hostEnvironments = hostEnvironments.filter { liveIDs.contains($0.key) }
            responders = responders.filter { liveIDs.contains($0.key) }
            render()
        }

        override func layout() {
            super.layout()
            // Stretching old document pixels during a window resize would blur
            // text and cover controls at the wrong positions. Settle immediately.
            if let outgoingSnapshot, outgoingSnapshot.frame != bounds { finishNavigationMotion() }
            if let shownHost, shownHost.frame != bounds { shownHost.frame = bounds }
            shownRecorder?.refreshTransform()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.didChangeOcclusionStateNotification, object: nil
            )
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(windowOcclusionChanged(_:)),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window
                )
                render()
            } else {
                finishNavigationMotion()
                snapshotMotionTime = nil
            }
        }

        @objc private func windowOcclusionChanged(_ notification: Notification) {
            guard snapshotMotionTime == nil,
                  let changedWindow = notification.object as? NSWindow,
                  changedWindow === window else { return }
            if !allowsNavigationMotion { finishNavigationMotion() }
        }

        func invalidate() {
            finishNavigationMotion()
            snapshotMotionTime = nil
            outgoingCaptureMilliseconds = 0
            incomingMountMilliseconds = 0
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.didChangeOcclusionStateNotification, object: nil
            )
            if let documents, documents.nativeContentOwner == ObjectIdentifier(self) {
                documents.nativeContentUpdate = nil
                documents.nativeContentOwner = nil
            }
            shownRecorder?.setEnabled(false)
            shownHost?.removeFromSuperview()
            shownHost = nil
            shownRecorder = nil
            shownDocumentID = nil
            homeHost = nil
            homeRecorder = nil
            homeRecorderParent = nil
            hostEnvironments.removeAll()
            responders.removeAll()
            pitchMotionCapture = nil
            documents = nil
        }

        private var motionTime: CFTimeInterval { snapshotMotionTime ?? CACurrentMediaTime() }

        private var allowsNavigationMotion: Bool {
            guard !reduceMotion, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                  let window, !isHiddenOrHasHiddenAncestor,
                  bounds.width.isFinite, bounds.height.isFinite,
                  bounds.width > 1, bounds.height > 1 else { return false }
            if snapshotMotionTime != nil { return !window.isVisible }
            return recorder == nil && scenePhase == .active && window.isVisible
                && window.occlusionState.contains(.visible)
        }

        private func captureOutgoingSnapshot() -> NavigationSnapshot? {
            outgoingCaptureMilliseconds = 0
            guard shownHost != nil, allowsNavigationMotion else { return nil }
            let captureBegan = CACurrentMediaTime()
            defer {
                outgoingCaptureMilliseconds = max(0, (CACurrentMediaTime() - captureBegan) * 1000)
            }
            advanceNavigationMotion(at: motionTime)
            layoutSubtreeIfNeeded()
            let area = Double(bounds.width) * Double(bounds.height)
            guard area.isFinite, area > 1 else { return nil }
            let backingScale = window?.backingScaleFactor ?? displayScale
            let preferredScale = snapshotMotionTime != nil ? 2.0
                : Double(backingScale.isFinite ? min(2, max(1, backingScale)) : 1)
            let scale = min(preferredScale, sqrt(Self.maximumSnapshotPixels / area))
            let width = floor(Double(bounds.width) * scale)
            let height = floor(Double(bounds.height) * scale)
            guard width.isFinite, height.isFinite, width >= 1, height >= 1,
                  width <= Self.maximumSnapshotPixels, height <= Self.maximumSnapshotPixels,
                  width * height <= Self.maximumSnapshotPixels else { return nil }
            let pixelWidth = Int(width), pixelHeight = Int(height)
            guard let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) else { return nil }
            bitmap.size = bounds.size
            // Capture the current composite, including any interrupted fade.
            // No document layout or bitmap capture is repeated on animation ticks.
            cacheDisplay(in: bounds, to: bitmap)
            let image = NSImage(size: bounds.size)
            image.addRepresentation(bitmap)
            return NavigationSnapshot(image: image, pixelCount: pixelWidth * pixelHeight)
        }

        private func beginNavigationMotion(_ snapshot: NavigationSnapshot) {
            guard allowsNavigationMotion, let shownHost else { return }
            let overlay = OutgoingSnapshotView(snapshot: snapshot, frame: bounds)
            outgoingSnapshot = overlay
            transitionBegan = motionTime
            transitionSampleTime = motionTime
            transitionProgress = 0
            addSubview(overlay, positioned: .above, relativeTo: shownHost)
            guard snapshotMotionTime == nil else { return }
            let link = displayLink(target: transitionTarget,
                                   selector: #selector(NavigationDisplayLinkTarget.tick(_:)))
            let maximum = Float(max(30, min(120, window?.screen?.maximumFramesPerSecond ?? 60)))
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: min(60, maximum), maximum: maximum, preferred: maximum
            )
            link.add(to: .main, forMode: .common)
            transitionDisplayLink = link
        }

        private func advanceNavigationMotion(at timestamp: CFTimeInterval) {
            guard let began = transitionBegan, let outgoingSnapshot else { return }
            guard timestamp.isFinite, allowsNavigationMotion else {
                finishNavigationMotion()
                return
            }
            let sampleTime = max(began, max(timestamp, transitionSampleTime))
            transitionSampleTime = sampleTime
            let fraction = min(1, max(0, (sampleTime - began) / Self.transitionDuration))
            transitionProgress = fraction
            guard fraction < 1 else { finishNavigationMotion(); return }
            outgoingSnapshot.setOpacity(1 - CanvasMotionCurve.camera(fraction))
        }

        private func finishNavigationMotion() {
            transitionDisplayLink?.invalidate()
            transitionDisplayLink = nil
            outgoingSnapshot?.removeFromSuperview()
            outgoingSnapshot = nil
            transitionBegan = nil
            transitionProgress = 1
        }

        @discardableResult
        func setSnapshotMotionSampling(_ enabled: Bool) -> Bool {
            if enabled {
                guard let window, !window.isVisible, !reduceMotion,
                      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      !isHiddenOrHasHiddenAncestor,
                      bounds.width.isFinite, bounds.height.isFinite,
                      bounds.width > 1, bounds.height > 1 else { return false }
                if snapshotMotionTime != nil { return true }
                render()
                guard shownHost != nil else { return false }
                finishNavigationMotion()
                snapshotMotionTime = 0
                transitionSampleTime = 0
            } else {
                finishNavigationMotion()
                snapshotMotionTime = nil
                transitionSampleTime = 0
            }
            return true
        }

        @discardableResult
        func sampleSnapshotMotion(at elapsed: TimeInterval) -> Bool {
            guard let current = snapshotMotionTime, elapsed.isFinite, elapsed >= current,
                  let window, !window.isVisible else { return false }
            // Consume any queued document change at the old clock before moving
            // time forward, so the first requested midpoint is never the start.
            render()
            snapshotMotionTime = elapsed
            advanceNavigationMotion(at: elapsed)
            return true
        }

        func snapshotMotionState() -> [String: Double] {
            [
                "manualSampling": snapshotMotionTime == nil ? 0 : 1,
                "sampleTime": snapshotMotionTime ?? motionTime,
                "transitionAnimating": transitionBegan == nil ? 0 : 1,
                "transitionDuration": Self.transitionDuration,
                "transitionProgress": transitionProgress,
                "transitionEasedProgress": Double(CanvasMotionCurve.camera(transitionProgress)),
                "outgoingOpacity": Double(outgoingSnapshot?.opacity ?? 0),
                "outgoingSnapshotPixels": Double(outgoingSnapshot?.snapshot.pixelCount ?? 0),
                "outgoingCaptureMilliseconds": outgoingCaptureMilliseconds,
                "incomingMountMilliseconds": incomingMountMilliseconds,
                "displayLinkRunning": transitionDisplayLink == nil ? 0 : 1,
                "mountedHostCount": Double(subviews.filter { $0 is NSHostingView<AnyView> }.count),
                "windowVisible": window?.isVisible == true ? 1 : 0,
                "reduceMotion": reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0
            ]
        }

        private var environment: HostEnvironment {
            HostEnvironment(scene: snapshotScene, dark: colorScheme == .dark, scenePhase: scenePhase,
                            displayScale: displayScale, reduceMotion: reduceMotion,
                            localizedChinese: localizedChinese,
                            recorder: recorder.map(ObjectIdentifier.init),
                            pitchMotionCapture: pitchMotionCapture.map(ObjectIdentifier.init))
        }

        private func hosted<Content: View>(_ content: Content, scope: SnapshotGeometryRecorder?) -> AnyView {
            AnyView(content
                .environment(\.colorScheme, colorScheme)
                .environment(\.scenePhase, scenePhase)
                .environment(\.displayScale, displayScale)
                .environment(\.mindMapLocalizedChinese, localizedChinese)
                .environment(\.snapshotGeometryRecorder, scope)
                .environment(\.pitchMotionCapture, pitchMotionCapture))
        }

        private func scopedRecorder(for host: NSHostingView<AnyView>,
                                    existing: SnapshotGeometryRecorder?,
                                    parent: SnapshotGeometryRecorder?) -> SnapshotGeometryRecorder? {
            guard let recorder else {
                existing?.setEnabled(false)
                return nil
            }
            if parent === recorder, let existing { return existing }
            existing?.setEnabled(false)
            let child = SnapshotGeometryRecorder(parent: recorder) { [weak host] frame in
                guard host?.window?.contentView != nil else { return .null }
                // SnapshotFrameModifier records SwiftUI .global, which already
                // includes this nested host's position in the outer window.
                // The child scopes ownership and visibility without adding the
                // native host offset a second time.
                return frame
            }
            child.setEnabled(false)
            return child
        }

        private func actions(for documentID: UUID, documents: WorkspaceDocuments) -> WorkspaceDocumentActions {
            // A retained workspace may still have a queued sheet completion.
            // Only its currently mounted document can issue UI shell commands.
            WorkspaceDocumentActions(
                onHome: { [weak documents] in
                    guard let documents, documents.activeID == documentID else { return }
                    _ = documents.perform("home")
                },
                onTemplates: { [weak documents] in
                    guard let documents, documents.activeID == documentID else { return }
                    _ = documents.perform("templates")
                },
                onNew: { [weak documents] book in
                    guard let documents, documents.activeID == documentID else { return }
                    do { _ = try documents.newDocument(book) }
                    catch { documents.presentError(error) }
                },
                onOpen: { [weak documents] url in
                    guard let documents, documents.activeID == documentID else { return }
                    do { _ = try documents.open(url) }
                    catch { documents.presentError(error) }
                },
                onOpenPanel: { [weak documents] in
                    guard let documents, documents.activeID == documentID else { return }
                    _ = documents.perform("open")
                },
                onClose: { [weak documents] in
                    guard let documents, documents.activeID == documentID else { return }
                    do { _ = try documents.close(documentID) }
                    catch { documents.presentError(error) }
                },
                onSave: { [weak documents] saveAs in
                    guard let documents, documents.activeID == documentID else { return false }
                    do {
                        if saveAs { return try documents.saveAs(documentID) }
                        return try documents.save(documentID)
                    } catch {
                        documents.presentError(error)
                        return false
                    }
                }
            )
        }

        private func homeView(documents: WorkspaceDocuments, scope: SnapshotGeometryRecorder?) -> AnyView {
            let home = GalleryHomeContext(
                recentDocuments: documents.recentDocuments,
                resumeTitle: documents.lastActiveDocument?.title,
                initialSection: documents.homeSection, navigationRequest: documents.homeNavigationRequest,
                onOpen: { [weak documents] in _ = documents?.perform("open") },
                onOpenRecent: { [weak documents] url in
                    guard let documents else { return }
                    do { _ = try documents.open(url) }
                    catch { documents.presentError(error) }
                },
                onRecentAction: { [weak documents] action in documents?.performRecentAction(action) }
            )
            return hosted(TemplateGallery(
                onSelect: { [weak documents] book in
                    guard let documents else { return }
                    do { _ = try documents.newDocument(book) }
                    catch { documents.presentError(error) }
                },
                onBlank: { [weak documents] in _ = documents?.perform("new-blank") },
                onClose: { [weak documents] in _ = documents?.perform("resume-document") },
                home: home, searchRequest: documents.homeSearchRequest
            )
            .snapshotGeometry("home"), scope: scope)
        }

        /// Synchronous mounting lets a live "resume; show-outline" command find
        /// the real observer before posting. It never orders or activates a window.
        func render() {
            guard !rendering, let documents else { return }
            let renderBegan = CACurrentMediaTime()
            rendering = true
            defer { rendering = false }

            let host: NSHostingView<AnyView>
            let scope: SnapshotGeometryRecorder?
            let nextID = documents.activeID
            if let document = documents.activeDocument {
                if let retained = document.retainedHost {
                    host = retained
                } else {
                    host = NSHostingView(rootView: AnyView(EmptyView()))
                    host.sizingOptions = []
                    document.retainedHost = host
                }
                scope = scopedRecorder(for: host, existing: document.retainedRecorder,
                                       parent: document.retainedRecorderParent)
                document.retainedRecorder = scope
                document.retainedRecorderParent = recorder
                if shownDocumentID != document.id || hostEnvironments[document.id] != environment {
                    host.rootView = hosted(WorkspaceView(
                        store: document.store, snapshotScene: snapshotScene,
                        documentActions: actions(for: document.id, documents: documents),
                        homeNavigationProvidedByShell: true
                    ).id(document.id), scope: scope)
                }
                hostEnvironments[document.id] = environment
            } else {
                if let existing = homeHost {
                    host = existing
                } else {
                    host = NSHostingView(rootView: AnyView(EmptyView()))
                    host.sizingOptions = []
                    homeHost = host
                }
                scope = scopedRecorder(for: host, existing: homeRecorder, parent: homeRecorderParent)
                homeRecorder = scope
                homeRecorderParent = recorder
                host.rootView = homeView(documents: documents, scope: scope)
            }

            let changingHost = shownHost !== host
            let outgoing = changingHost ? captureOutgoingSnapshot() : nil
            if changingHost {
                finishNavigationMotion()
                shownRecorder?.setEnabled(false)
                if let old = shownHost, let responder = window?.firstResponder as? NSView,
                   responder === old || responder.isDescendant(of: old) {
                    if let shownDocumentID { responders[shownDocumentID] = WeakResponder(responder) }
                    _ = window?.makeFirstResponder(nil)
                }
                shownHost?.removeFromSuperview()
                shownHost = host
                shownDocumentID = nextID
                host.autoresizingMask = [.width, .height]
                host.frame = bounds
                addSubview(host)
            } else if host.frame != bounds {
                host.frame = bounds
            }
            if shownRecorder !== scope { shownRecorder?.setEnabled(false) }
            shownRecorder = scope
            host.layoutSubtreeIfNeeded()
            scope?.setEnabled(host.window != nil)
            scope?.refreshTransform()

            if changingHost, let window, let nextID, let store = documents.activeStore {
                var restored = false
                if let responder = responders[nextID]?.value as? NSView,
                   responder.window === window, isVisible(responder, within: host) {
                    if let canvas = responder as? MapCanvas {
                        if canvas.store === store, canvas.workspaceRole.rawValue == store.workspaceMode {
                            restored = window.makeFirstResponder(canvas)
                        }
                    } else {
                        restored = window.makeFirstResponder(responder)
                    }
                }
                if !restored, ["map", "zen"].contains(store.workspaceMode) {
                    if let canvas = findCanvas(in: host, store: store) {
                        _ = window.makeFirstResponder(canvas)
                    }
                    WorkspaceTransientRouting.restoreCanvasFocus(in: window, store: store)
                }
            }
            if let outgoing { beginNavigationMotion(outgoing) }
            if changingHost {
                // Include cold host/root preparation above, while excluding the
                // separately measured capture so the two costs can be summed.
                let elapsedMilliseconds = (CACurrentMediaTime() - renderBegan) * 1000
                incomingMountMilliseconds = max(0, elapsedMilliseconds - outgoingCaptureMilliseconds)
            }
        }

        private func isVisible(_ view: NSView, within host: NSView) -> Bool {
            guard !view.isHiddenOrHasHiddenAncestor,
                  view === host || view.isDescendant(of: host) else { return false }
            var ancestor: NSView? = view
            while let current = ancestor {
                guard current.alphaValue > 0.01 else { return false }
                if current === host { return true }
                ancestor = current.superview
            }
            return false
        }

        private func findCanvas(in view: NSView, store: MindStore) -> MapCanvas? {
            guard !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0.01 else { return nil }
            if let canvas = view as? MapCanvas, canvas.store === store,
               canvas.workspaceRole.rawValue == store.workspaceMode { return canvas }
            for child in view.subviews {
                if let canvas = findCanvas(in: child, store: store) { return canvas }
            }
            return nil
        }
    }
}
