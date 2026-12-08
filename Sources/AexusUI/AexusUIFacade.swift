import SwiftUI
import AppKit
import AexusCore
import ReaderEngine
import MindMapEngine
import ReviewEngine

// MARK: - Window Full-Screen Environment Key (Seamless Traffic-Light Clearance)

private struct ReaderWindowFullScreenKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    var readerWindowIsFullScreen: Bool {
        get { self[ReaderWindowFullScreenKey.self] }
        set { self[ReaderWindowFullScreenKey.self] = newValue }
    }
}

// MARK: - Native macOS Full-Size Content Window Configurator (Zero Double Titlebar)

private struct ReaderUnifiedWindowChromeConfigurator: NSViewRepresentable {
    let isDark: Bool
    let backgroundColor: NSColor
    var isLibraryMode: Bool = true
    @Binding var isFullScreen: Bool

    private var activeTopBarHeight: CGFloat {
        isLibraryMode ? AexusTokens.libraryTopBarHeight : AexusTokens.topToolbarHeight
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isFullScreen: $isFullScreen, topBarHeight: activeTopBarHeight)
    }

    func makeNSView(context: Context) -> NSView {
        let barH = activeTopBarHeight
        context.coordinator.topBarHeight = barH
        let view = WindowObserverAnchorNSView()
        view.onWindowAttached = { [weak coordinator = context.coordinator] window in
            coordinator?.topBarHeight = barH
            coordinator?.attach(to: window)
            applyChrome(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isFullScreenBinding = $isFullScreen
        context.coordinator.topBarHeight = activeTopBarHeight
        if let window = nsView.window {
            context.coordinator.attach(to: window)
            applyChrome(to: window)
        }
    }

    private func applyChrome(to window: NSWindow) {
        guard !(window is NSPanel) else { return }
        if window.titleVisibility != .hidden {
            window.titleVisibility = .hidden
        }
        if !window.titlebarAppearsTransparent {
            window.titlebarAppearsTransparent = true
        }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        if window.toolbar != nil {
            window.toolbar = nil
        }
        window.isMovableByWindowBackground = false
        let targetAppearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        if window.appearance?.name != targetAppearance?.name {
            window.appearance = targetAppearance
        }
        if window.backgroundColor != backgroundColor {
            window.backgroundColor = backgroundColor
        }
        Self.alignTrafficLights(in: window, topBarHeight: activeTopBarHeight)
    }

    @MainActor
    static func alignTrafficLights(in window: NSWindow, topBarHeight: CGFloat = AexusTokens.topToolbarHeight) {
        guard !(window is NSPanel), !window.styleMask.contains(.fullScreen) else { return }
        let specs: [(NSWindow.ButtonType, CGFloat)] = [
            (.closeButton, 20.0),
            (.miniaturizeButton, 40.0),
            (.zoomButton, 60.0)
        ]
        for (kind, centerX) in specs {
            if let btn = window.standardWindowButton(kind), let sv = btn.superview {
                let targetX = round(centerX - btn.frame.width * 0.5)
                let nativeCenterY: CGFloat = 16
                let targetY: CGFloat = sv.isFlipped
                    ? round(nativeCenterY - btn.frame.height * 0.5)
                    : round(sv.bounds.height - nativeCenterY - btn.frame.height * 0.5)
                if targetX >= 0, targetY >= 0,
                   (abs(btn.frame.origin.x - targetX) > 0.5 || abs(btn.frame.origin.y - targetY) > 0.5) {
                    btn.setFrameOrigin(NSPoint(x: targetX, y: targetY))
                }
            }
        }
    }

    private final class WindowObserverAnchorNSView: NSView {
        var onWindowAttached: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindowAttached?(window)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var isFullScreenBinding: Binding<Bool>
        var topBarHeight: CGFloat
        private weak var observedWindow: NSWindow?
        private var enterToken: NSObjectProtocol?
        private var exitToken: NSObjectProtocol?
        private var resizeToken: NSObjectProtocol?

        init(isFullScreen: Binding<Bool>, topBarHeight: CGFloat) {
            self.isFullScreenBinding = isFullScreen
            self.topBarHeight = topBarHeight
        }

        deinit {
            if let enterToken { NotificationCenter.default.removeObserver(enterToken) }
            if let exitToken { NotificationCenter.default.removeObserver(exitToken) }
            if let resizeToken { NotificationCenter.default.removeObserver(resizeToken) }
        }

        func attach(to window: NSWindow) {
            let currentlyFull = window.styleMask.contains(.fullScreen)
            if isFullScreenBinding.wrappedValue != currentlyFull {
                DispatchQueue.main.async { [weak self] in
                    self?.isFullScreenBinding.wrappedValue = currentlyFull
                }
            }
            guard observedWindow !== window else { return }
            if let enterToken { NotificationCenter.default.removeObserver(enterToken) }
            if let exitToken { NotificationCenter.default.removeObserver(exitToken) }
            if let resizeToken { NotificationCenter.default.removeObserver(resizeToken) }
            observedWindow = window

            resizeToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                Task { @MainActor in
                    if let self, let window {
                        ReaderUnifiedWindowChromeConfigurator.alignTrafficLights(
                            in: window,
                            topBarHeight: self.topBarHeight
                        )
                    }
                }
            }

            enterToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.isFullScreenBinding.wrappedValue = true
                }
            }

            exitToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isFullScreenBinding.wrappedValue = false
                    if let window {
                        ReaderUnifiedWindowChromeConfigurator.alignTrafficLights(
                            in: window,
                            topBarHeight: self.topBarHeight
                        )
                    }
                }
            }
        }
    }
}

// MARK: - UI Bridge Registry & Root Window View

@MainActor
public final class AexusUIBridgeRegistry {
    public static let shared = AexusUIBridgeRegistry()
    public var makeMainLibraryView: ((AexusWorkspaceStore) -> AnyView)?
    public var makeStudyWorkspaceView: ((AexusWorkspaceStore) -> AnyView)?
    private init() {}
}

public struct AexusRootWindowView: View {
    @ObservedObject public var store: AexusWorkspaceStore
    @StateObject private var backupSession: LibraryBackupWorkspaceModel
    @State private var isWindowFullScreen: Bool = false

    public init(store: AexusWorkspaceStore) {
        self.store = store
        _backupSession = StateObject(wrappedValue: LibraryBackupWorkspaceModel(store: store))
    }

    public var body: some View {
        let palette = store.palette
        let isLibraryMode = store.isLibraryVisible

        ZStack {
            ReaderUnifiedWindowChromeConfigurator(
                isDark: palette.isDark,
                backgroundColor: (isLibraryMode ? palette.libraryShelfBackground : palette.windowBackground).nsColor,
                isLibraryMode: isLibraryMode,
                isFullScreen: $isWindowFullScreen
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)

            switch store.activeRoute {
            case .library:
                MainLibraryShellView(store: store, backupSession: backupSession)
            case .documentReader:
                DocumentReaderWorkspaceView(store: store)
            case .studySet:
                StudyWorkspaceRootView(store: store)
            case .reviewDeck(let deckID):
                ReviewDeckWorkspaceView(store: store, deckID: deckID)
            }

            if store.isOmniSearchPresented {
                GlobalOmniSearchOverlayView(store: store)
                    .transition(.opacity)
            }

            if store.isShortcutHUDPresented && !store.isOmniSearchPresented {
                ShortcutCheatSheetHUDView(store: store)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.readerWindowIsFullScreen, isWindowFullScreen)
        .environment(\.workspacePalette, palette)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .onChange(of: store.isOmniSearchPresented) { _, presented in
            if presented && store.isShortcutHUDPresented {
                store.isShortcutHUDPresented = false
            }
        }
        .onChange(of: store.isShortcutHUDPresented) { _, presented in
            if presented && store.isOmniSearchPresented {
                store.isOmniSearchPresented = false
            }
        }
        .marginPolishChrome(store: store)
        .frame(minWidth: 1040, minHeight: 680)
        .sheet(item: $store.virtualPDFEditorRequest) { request in
            VirtualPDFEditorView(store: store, request: request)
        }
        .sheet(item: $store.notebookHistory) { request in
            NotebookVersionBrowser(store: store, owner: request.owner) { store.notebookHistory = nil }
                .frame(minWidth: 810, idealWidth: 910, minHeight: 500, idealHeight: 600)
        }
        .background((isLibraryMode ? palette.libraryShelfBackground : palette.windowBackground).color)
        .onAppear {
            ExportCoordinator.installBridgeHandlers()
            ReaderAnnotationsBootstrap.installAll()
            MindMapCanvasBootstrap.register()
            MindMapEditorOutlineBootstrap.registerIfNeeded()
            ReviewStudioView.registerIntoFacade()
            AexusLibraryBootstrap.register()
            AexusWorkspaceBootstrap.register()
            AexusTelemetryService.shared.markFirstFrameRendered()
        }
    }
}
