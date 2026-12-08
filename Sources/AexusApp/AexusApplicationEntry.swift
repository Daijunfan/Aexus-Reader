import Foundation
import AppKit
import SwiftUI
import Darwin
import AexusCLI
import AexusCore
import AexusUI

/// Dispatch before creating SwiftUI state or opening the live workspace.
@main
enum AexusApplicationEntry {
    @MainActor
    static func main() {
        let environment = ProcessInfo.processInfo.environment
        let arguments = Array(CommandLine.arguments.dropFirst())
        let invokedName = URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent
        if invokedName == "aexus-reader" || environment["AEXUS_READER_CLI"] == "1" || arguments.contains("--cli") {
            Darwin.exit(AexusCLIDispatcher.run())
        }
        let host = arguments.contains("--headless")
        let command = arguments.isEmpty ? nil : try? AexusCLIParser.parse(arguments: arguments, env: environment)
        if !host, let command {
            // A shell or launcher can resolve the public symlink before exec.
            // Explicit formatting, or a scoped command, still selects the CLI.
            let scopedCommand = (command.globals.dbPath != nil || command.globals.sockPath != nil)
                && command.positional(0).map { !$0.contains("/") } == true
            if command.globals.formatExplicit || command.globals.showHelp || command.globals.showVersion || scopedCommand {
                Darwin.exit(AexusCLIDispatcher.run())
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
                + "Usage: AexusReader [--headless [--db <path>] [--sock <path>]] | [--cli <subcommand> ...]\n"
                + "Run `aexus-reader --help` or `AexusReader --cli --help` for CLI commands.\n",
                stderr
            )
            Darwin.exit(2)
        }
        if host || environment["AEXUS_HEADLESS_TEST"] == "1" {
            // Configure the lazily initialized shared store and listener before mounting a reader.
            if let path = command?.globals.dbPath { setenv("AEXUS_READER_DB", AexusCLIPaths.expand(path), 1) }
            if let path = command?.globals.sockPath { setenv("AEXUS_READER_SOCK", AexusCLIPaths.expand(path), 1) }
            // Strict background / non-activating host: never order onto visible screen or activate.
            let application = NSApplication.shared
            application.setActivationPolicy(.prohibited)
            AexusHeadlessRuntime.enforceHeadlessHardLock()
            let store = AexusWorkspaceStore.shared
            AexusIPCRuntime.shared.ensureStarted(store: store)

            let offscreenRect = NSRect(x: -24000, y: -24000, width: 1440, height: 900)
            let headlessWindow = AexusHeadlessOffscreenWindow(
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
            headlessWindow.alphaValue = 0.0
            headlessWindow.ignoresMouseEvents = true
            headlessWindow.hasShadow = false
            headlessWindow.hidesOnDeactivate = false
            headlessWindow.collectionBehavior = [.ignoresCycle, .transient, .stationary]
            let hostView = NSHostingView(
                rootView: HeadlessRootHostView(store: store)
            )
            hostView.safeAreaRegions = []
            hostView.wantsLayer = true
            hostView.appearance = NSAppearance(named: store.palette.isDark ? .darkAqua : .aqua)
            hostView.frame = NSRect(origin: .zero, size: offscreenRect.size)
            headlessWindow.contentView = hostView
            headlessWindow.setFrame(offscreenRect, display: false)
            // Order strictly offscreen (-24000,-24000) with alpha=0, ignoresMouseEvents=true,
            // unclamped constrainFrameRect, and .prohibited activation policy so it NEVER
            // appears on screen, intercepts clicks, or steals focus.
            AexusHeadlessRuntime.suppressWindow(headlessWindow)
            headlessWindow.orderBack(nil)
            ReaderWindowChromeHost.applyChrome(
                to: headlessWindow,
                isDark: store.palette.isDark,
                backgroundColor: (store.isLibraryVisible ? store.palette.libraryShelfBackground : store.palette.windowBackground).nsColor,
                isLibraryMode: store.isLibraryVisible
            )
            hostView.layoutSubtreeIfNeeded()
            AexusLiveTelemetryBridge.shared.registerHeadlessHostWindow(headlessWindow)
            AexusHeadlessRuntime.suppressAllWindows(in: application)

            application.run()
            AexusLiveTelemetryBridge.shared.registerHeadlessHostWindow(nil)
            AexusIPCRuntime.shared.stop()
            _ = headlessWindow
            return
        }
        AexusReaderApp.main()
    }
}

@MainActor
private struct HeadlessRootHostView: View {
    @ObservedObject var store: AexusWorkspaceStore

    var body: some View {
        AexusRootWindowView(store: store)
            .background(
                ReaderWindowChromeHost(
                    isDark: store.palette.isDark,
                    backgroundColor: (store.isLibraryVisible ? store.palette.libraryShelfBackground : store.palette.windowBackground).nsColor,
                    isLibraryMode: store.isLibraryVisible
                )
            )
            .environment(\.readerWindowIsFullScreen, false)
            .ignoresSafeArea(.container, edges: .top)
            .preferredColorScheme(store.palette.isDark ? .dark : .light)
    }
}
