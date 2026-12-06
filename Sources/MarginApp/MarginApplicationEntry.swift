import Foundation
import AppKit
import SwiftUI
import Darwin
import MarginCLI
import MarginCore
import MarginUI

/// Dispatch before creating SwiftUI state or opening the live workspace.
@main
enum MarginApplicationEntry {
    @MainActor
    static func main() {
        let environment = ProcessInfo.processInfo.environment
        let arguments = Array(CommandLine.arguments.dropFirst())
        let invokedName = URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent
        if invokedName == "aexus-margin" || environment["AEXUS_MARGIN_CLI"] == "1" || arguments.contains("--cli") {
            Darwin.exit(MarginCLIDispatcher.run())
        }
        let host = arguments.contains("--headless")
        let command = arguments.isEmpty ? nil : try? MarginCLIParser.parse(arguments: arguments, env: environment)
        if !host, let command {
            // A shell or launcher can resolve the public symlink before exec.
            // Explicit formatting, or a scoped command, still selects the CLI.
            let scopedCommand = (command.globals.dbPath != nil || command.globals.sockPath != nil)
                && command.positional(0).map { !$0.contains("/") } == true
            if command.globals.formatExplicit || command.globals.showHelp || command.globals.showVersion || scopedCommand {
                Darwin.exit(MarginCLIDispatcher.run())
            }
        }
        // Reject any unknown `--*` flag immediately instead of falling through into the GUI
        // or hanging in headless mode. Preserve standard macOS single-dash launch arguments
        // such as `-NSDocumentRevisionsDebugMode`, `-AppleLanguages`, and `-psn_*`.
        let allowedHostDoubleDashFlags: Set<String> = ["--headless", "--db", "--sock", "--socket"]
        var unknownDoubleDashFlags: [String] = []
        for argument in arguments {
            if argument == "--" { break }
            guard argument.hasPrefix("--") else { continue }
            let flagName = argument.split(separator: "=", maxSplits: 1).first.map(String.init) ?? argument
            if !allowedHostDoubleDashFlags.contains(flagName) {
                unknownDoubleDashFlags.append(argument)
            }
        }
        if !unknownDoubleDashFlags.isEmpty {
            let joined = unknownDoubleDashFlags.joined(separator: ", ")
            fputs(
                "Error: unknown option(s): \(joined)\n"
                + "Usage: AexusMarginReader [--headless [--db <path>] [--sock <path>]] | [--cli <subcommand> ...]\n"
                + "Run `aexus-margin --help` or `AexusMarginReader --cli --help` for CLI commands.\n",
                stderr
            )
            Darwin.exit(2)
        }
        if host {
            // Configure the lazily initialized shared store and listener before mounting a reader.
            if let path = command?.globals.dbPath { setenv("AEXUS_MARGIN_DB", MarginCLIPaths.expand(path), 1) }
            if let path = command?.globals.sockPath { setenv("AEXUS_MARGIN_SOCK", MarginCLIPaths.expand(path), 1) }
            // Strict background / non-activating host: never order onto visible screen or activate.
            let application = NSApplication.shared
            application.setActivationPolicy(.prohibited)
            let store = MarginWorkspaceStore.shared
            MarginIPCRuntime.shared.ensureStarted(store: store)

            let offscreenRect = NSRect(x: -12000, y: -12000, width: 1440, height: 900)
            let headlessWindow = NSWindow(
                contentRect: offscreenRect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            headlessWindow.title = "Reader"
            headlessWindow.titleVisibility = .hidden
            headlessWindow.titlebarAppearsTransparent = true
            headlessWindow.isMovableByWindowBackground = false
            headlessWindow.isReleasedWhenClosed = false
            headlessWindow.collectionBehavior = [.ignoresCycle, .transient]
            let hostView = NSHostingView(
                rootView: HeadlessRootHostView(store: store)
            )
            hostView.safeAreaRegions = []
            hostView.wantsLayer = true
            hostView.appearance = NSAppearance(named: store.palette.isDark ? .darkAqua : .aqua)
            hostView.frame = NSRect(origin: .zero, size: offscreenRect.size)
            headlessWindow.contentView = hostView
            headlessWindow.setFrame(offscreenRect, display: false)
            // Order offscreen (-12000,-12000) under .prohibited activation policy so
            // AppKit/SwiftUI NSHostingView actually dispatches real window.sendEvent mouse clicks
            // and opens real NSPopovers without ever appearing on screen or stealing focus.
            headlessWindow.orderBack(nil)
            MN4WindowChromeHost.applyChrome(
                to: headlessWindow,
                isDark: store.palette.isDark,
                backgroundColor: (store.isLibraryVisible ? store.palette.libraryShelfBackground : store.palette.windowBackground).nsColor,
                isLibraryMode: store.isLibraryVisible
            )
            hostView.layoutSubtreeIfNeeded()
            MarginLiveTelemetryBridge.shared.registerHeadlessHostWindow(headlessWindow)

            application.run()
            MarginLiveTelemetryBridge.shared.registerHeadlessHostWindow(nil)
            MarginIPCRuntime.shared.stop()
            _ = headlessWindow
            return
        }
        AexusMarginReaderApp.main()
    }
}

@MainActor
private struct HeadlessRootHostView: View {
    @ObservedObject var store: MarginWorkspaceStore

    var body: some View {
        MarginRootWindowView(store: store)
            .background(
                MN4WindowChromeHost(
                    isDark: store.palette.isDark,
                    backgroundColor: (store.isLibraryVisible ? store.palette.libraryShelfBackground : store.palette.windowBackground).nsColor,
                    isLibraryMode: store.isLibraryVisible
                )
            )
            .environment(\.mn4WindowIsFullScreen, false)
            .ignoresSafeArea(.container, edges: .top)
            .preferredColorScheme(store.palette.isDark ? .dark : .light)
    }
}
