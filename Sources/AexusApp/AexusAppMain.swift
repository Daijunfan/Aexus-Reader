import SwiftUI
import AppKit
import AexusCore
import ReaderEngine
import MindMapEngine
import ReviewEngine
import AexusUI
import AexusCLI
import MindMapApp

@MainActor
final class AexusIPCRuntime {
    static let shared = AexusIPCRuntime()
    private var server: AexusIPCServer?
    private var didBootstrap = false

    func ensureStarted(store: AexusWorkspaceStore) {
        if !didBootstrap {
            didBootstrap = true
            AexusCLICommandsDocAndExcerpt.registerDocumentFormatProviders()
            AexusLibraryBootstrap.register()
            AexusWorkspaceBootstrap.register()
            ReaderAnnotationsBootstrap.installAll()
            ReaderEngineBridgeRegistry.shared.makeMainReaderView = { ws in
                AnyView(ReaderAnnotationWorkbenchView(store: ws, includeSideDrawer: false))
            }
            MindMapCanvasBootstrap.register()
            MindMapEditorOutlineBootstrap.registerIfNeeded()
            ReviewStudioView.registerIntoFacade()
            ExportCoordinator.installBridgeHandlers()
        }

        if server == nil {
            let ipc = AexusIPCServer { request in
                await MainActor.run {
                    store.handleIPCRequest(request)
                }
            }
            ipc.start()
            self.server = ipc
        }

        ShowcaseWorkspaceSeeder.seedIfEmpty(into: store)
    }

    func stop() {
        server?.stop()
        server = nil
    }
}

/// Bridges SwiftUI ThemePreset & unified top bar directly to the underlying NSWindow
struct ReaderWindowChromeHost: NSViewRepresentable {
    let isDark: Bool
    let backgroundColor: NSColor
    var isLibraryMode: Bool = true

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        let dark = isDark
        let bg = backgroundColor
        let libMode = isLibraryMode
        DispatchQueue.main.async {
            if let window = view.window {
                Self.applyChrome(to: window, isDark: dark, backgroundColor: bg, isLibraryMode: libMode)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let dark = isDark
        let bg = backgroundColor
        let libMode = isLibraryMode
        if let window = nsView.window {
            Self.applyChrome(to: window, isDark: dark, backgroundColor: bg, isLibraryMode: libMode)
        } else {
            DispatchQueue.main.async {
                if let window = nsView.window {
                    Self.applyChrome(to: window, isDark: dark, backgroundColor: bg, isLibraryMode: libMode)
                }
            }
        }
    }

    @MainActor
    static func applyChrome(
        to window: NSWindow,
        isDark: Bool,
        backgroundColor: NSColor,
        isLibraryMode: Bool = true
    ) {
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
        let targetAppearanceName: NSAppearance.Name = isDark ? .darkAqua : .aqua
        if window.appearance?.name != targetAppearanceName {
            window.appearance = NSAppearance(named: targetAppearanceName)
        }
        if NSApp.appearance?.name != targetAppearanceName {
            NSApp.appearance = NSAppearance(named: targetAppearanceName)
        }
        if window.backgroundColor != backgroundColor {
            window.backgroundColor = backgroundColor
        }
        if !window.styleMask.contains(.fullScreen) {
            // Native controls occupy the 32pt titlebar rail above Row 1 content controls.
            let centerYFromTop: CGFloat = 16
            let specs: [(NSWindow.ButtonType, CGFloat)] = [
                (.closeButton, 20.0),
                (.miniaturizeButton, 40.0),
                (.zoomButton, 60.0)
            ]
            for (kind, centerX) in specs {
                if let btn = window.standardWindowButton(kind), let sv = btn.superview {
                    let targetX = round(centerX - btn.frame.width * 0.5)
                    let targetY: CGFloat = sv.isFlipped
                        ? round(centerYFromTop - btn.frame.height * 0.5)
                        : round(sv.bounds.height - centerYFromTop - btn.frame.height * 0.5)
                    if targetX >= 0, targetY >= 0,
                       (abs(btn.frame.origin.x - targetX) > 0.5 || abs(btn.frame.origin.y - targetY) > 0.5) {
                        btn.setFrameOrigin(NSPoint(x: targetX, y: targetY))
                    }
                }
            }
        }
    }
}

@MainActor
final class AexusAppDelegate: NSObject, NSApplicationDelegate {
    private static var isHeadlessMode: Bool {
        AexusHeadlessRuntime.isHeadless
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if Self.isHeadlessMode {
            AexusHeadlessRuntime.enforceHeadlessHardLock()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store = AexusWorkspaceStore.shared
        AexusIPCRuntime.shared.ensureStarted(store: store)
        if Self.isHeadlessMode {
            AexusHeadlessRuntime.enforceHeadlessHardLock()
            for win in NSApplication.shared.windows {
                win.orderOut(nil)
            }
            return
        }
        NSApplication.shared.setActivationPolicy(.regular)
        for win in NSApplication.shared.windows {
            let libMode = store.isLibraryVisible
            ReaderWindowChromeHost.applyChrome(
                to: win,
                isDark: store.palette.isDark,
                backgroundColor: (libMode ? store.palette.libraryShelfBackground : store.palette.windowBackground).nsColor,
                isLibraryMode: libMode
            )
        }
        // Finder/Dock owns normal activation. A background launch (e.g. `open -g`)
        // must not steal focus from the user's current application.
        if NSApplication.shared.isActive {
            AexusWorkspaceStore.hasBeenUserActivated = true
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !Self.isHeadlessMode {
            AexusWorkspaceStore.hasBeenUserActivated = true
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !Self.isHeadlessMode else { return false }
        AexusWorkspaceStore.hasBeenUserActivated = true
        let mainWindows = sender.windows.filter { window in
            !(window is NSPanel)
                && window.canBecomeMain
                && window.styleMask.contains(.titled)
        }
        if !flag || !mainWindows.contains(where: { $0.isVisible && !$0.isMiniaturized }) {
            if let existing = mainWindows.first(where: { $0.isMiniaturized }) ?? mainWindows.first {
                if existing.isMiniaturized {
                    existing.deminiaturize(nil)
                }
                existing.makeKeyAndOrderFront(nil)
                sender.activate(ignoringOtherApps: true)
            }
        }
        return true
    }

    private var terminationRequestInFlight = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationRequestInFlight else { return .terminateLater }
        terminationRequestInFlight = true
        guard MindMapFileScene.canTerminate() else {
            terminationRequestInFlight = false
            return .terminateCancel
        }
        Task { @MainActor in
            let store = AexusWorkspaceStore.shared
            do {
                try await store.flushPendingPreferences()
            } catch {
                NSLog("Aexus preference flush failed during termination: %@", error.localizedDescription)
            }
            do {
                try await store.flushPendingReaderProgress()
            } catch {
                NSLog("Aexus reading progress flush failed during termination: %@", error.localizedDescription)
            }
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
            AexusIPCRuntime.shared.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        MindMapFileScene.stop(notification)
        AexusIPCRuntime.shared.stop()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let store = AexusWorkspaceStore.shared
        let xmindFiles = urls.filter { $0.pathExtension.lowercased() == "xmind" }
        if !xmindFiles.isEmpty { MindMapFileScene.openFiles(xmindFiles) }
        var docURLs: [URL] = []
        for url in urls where url.pathExtension.lowercased() != "xmind" {
            let ext = url.pathExtension.lowercased()
            if ext == "aexusbackup" {
                store.inspectLibraryBackup(at: url)
                continue
            }
            if ext == "marginnotes" || ext == "marginpkg" || ext == "mn4" || ext == "opml" {
                if let imported = LibraryImportExportCoordinator.importNotebookPackage(from: url, intoFolderID: store.selectedFolderID, store: store) {
                    store.reloadAll()
                    imported.open(in: store)
                }
            } else {
                var isDir: ObjCBool = false
                if !DocumentFormat.isSupported(url),
                   FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    LibraryImportExportCoordinator.handleIncomingURLs([url], store: store, targetFolderID: store.selectedFolderID)
                } else {
                    docURLs.append(url)
                }
            }
        }
        if !docURLs.isEmpty {
            let incomingURLs = docURLs
            store.libraryUtilitySection = nil
            store.showingTrash = false
            let folderID = store.selectedFolderID
            let initialRoute = store.activeRoute
            let initialDocumentID = store.activeDocument?.id
            Task { @MainActor in
                let docs = await store.importDocumentsInBackground(
                    urls: incomingURLs, intoFolderID: folderID
                )
                store.libraryIndexPendingEPUBDocuments(docs)
                guard !docs.isEmpty,
                      store.activeRoute == initialRoute,
                      store.activeDocument?.id == initialDocumentID,
                      store.selectedFolderID == folderID else { return }
                store.libraryUtilitySection = nil
                store.showingTrash = false
                for document in docs {
                    store.openDocument(document)
                }
            }
        }
    }
}

struct AexusReaderApp: App {
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(AexusAppDelegate.self) private var appDelegate
    @StateObject private var store = AexusWorkspaceStore.shared

    init() {
        AexusIPCRuntime.shared.ensureStarted(store: AexusWorkspaceStore.shared)
    }

    var body: some Scene {
        WindowGroup("Reader") {
            AexusRootWindowView(store: store)
                .background(
                    ReaderWindowChromeHost(
                        isDark: store.palette.isDark,
                        backgroundColor: (store.isLibraryVisible ? store.palette.libraryShelfBackground : store.palette.windowBackground).nsColor,
                        isLibraryMode: store.isLibraryVisible
                    )
                )
                .ignoresSafeArea(.container, edges: .top)
                .preferredColorScheme(store.palette.isDark ? .dark : .light)
                .onReceive(NotificationCenter.default.publisher(for: MindMapFileScene.didRequestWindow)) { _ in
                    openWindow(id: MindMapFileScene.windowID)
                }
        }
        .defaultSize(width: 1320, height: 840)
        .windowStyle(.hiddenTitleBar)
        .commands {
            AexusMainMenuCommands(store: store)
        }
        MindMapFileScene()
    }
}
