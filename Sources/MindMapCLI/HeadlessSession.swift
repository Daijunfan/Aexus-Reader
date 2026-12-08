import Foundation
import MindMapCore
import MindMapCodec
import MindMapUI

/// An isolated session exercises exactly the same model command processor and
/// Unix socket protocol as the GUI, without starting AppKit or any window.
/// The caller must choose a separate socket; never replace a user's GUI socket.
@MainActor enum HeadlessSession {
    private static let usage = "Usage: AEXUS_MIND_SOCKET=/tmp/qa-unique.sock aexus-mind headless-session [FILE] [--json] [--quiet]"

    static func run(_ args: [String]) throws {
        let options = try CLIOptions(args)
        if options.has("help") {
            if options.has("json") {
                try writeJSON([
                    "ok": true,
                    "command": "headless-session",
                    "usage": usage,
                    "inputFormats": ["xmind", "json"],
                    "options": ["--file", "--input", "--json", "--quiet", "--help"]
                ])
            } else if !options.has("quiet") {
                FileHandle.standardOutput.write(Data((usage + "\nLoad a .xmind archive or native workbook JSON; --file and --input are aliases for FILE.\n").utf8))
            }
            return
        }
        try options.check(["file", "input"])
        guard options.positional.count <= 1 else { throw CLIError(usage) }
        guard options.value("file") == nil || options.value("input") == nil else {
            throw CLIError("Specify one input using FILE, --file or --input")
        }
        if let path = options.arg(0), path.isEmpty { throw CLIError("Input file path must not be empty") }
        guard let socket = ProcessInfo.processInfo.environment["AEXUS_MIND_SOCKET"],
              socket.hasPrefix("/"), socket.utf8.count < 100,
              !FileManager.default.fileExists(atPath: socket),
              !socket.hasPrefix("/tmp/aexus-mind-") else {
            throw CLIError("Set AEXUS_MIND_SOCKET to a fresh isolated absolute socket path")
        }

        let sourceURL = options.arg(0).map { fileURL($0) }
        let book = try sourceURL.map { try loadWorkbook($0) } ?? Workbook.blankMindMap()
        let store = MindStore(workbook: book)
        if let sourceURL { store.markSaved(url: sourceURL) }
        let modes = HeadlessModeRouter(store: store)
        let session = LiveWorkspaceSession(
            store: store,
            action: { modes.perform($0) },
            // There is no field editor to commit in a headless session. An
            // explicit barrier also keeps Open/Save out of the AppKit fallback.
            mutationPreflight: {}
        )
        try LiveIPC.serve { request in await handle(request, using: session) }
        if options.has("json") {
            var ready: [String: Any] = [
                "ok": true,
                "message": "Headless session ready",
                "socket": socket,
                "sheetIndex": store.sheetIndex,
                "revision": store.revision,
                "sessionID": store.sessionID.uuidString,
                "mode": store.workspaceMode,
                "isDirty": store.isDirty
            ]
            if let path = store.fileURL?.path { ready["filePath"] = path }
            try writeJSON(ready)
        } else if !options.has("quiet") {
            FileHandle.standardOutput.write(Data(("Headless session ready at " + socket + "\n").utf8))
        }
        RunLoop.main.run()
    }

    private static let nativeOnlyCommands: Set<String> = [
        "inspector", "find", "templates", "close-templates",
        "details", "marker", "insert", "close-insert",
        "home", "show-home", "resume-document", "close-document",
        "next-document", "previous-document"
    ]

    private static func handle(_ request: LiveRequest, using session: LiveWorkspaceSession) -> LiveResponse {
        if let command = request.args.first, nativeOnlyCommands.contains(command) {
            guard request.args.count == 1 else {
                return .init(ok: false, message: "Invalid arguments. Usage: live \(command) (no positional arguments)")
            }
            return .init(ok: false, message: "\(command) requires the native app; unavailable in headless-session")
        }
        // Internal close-templates actions from New/Open/Template still pass
        // through the shared model processor; only explicit UI requests fail.
        return session.handle(request)
    }

    private static func fileURL(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    private static func loadWorkbook(_ url: URL) throws -> Workbook {
        let book: Workbook
        if url.pathExtension.lowercased() == "json" {
            book = try JSONDecoder().decode(Workbook.self, from: Data(contentsOf: url))
        } else {
            try CLI.requireInputFile(url)
            book = try MindMapArchive.load(url)
        }
        // Codable can decode an empty sheets array without calling Workbook.init.
        guard !book.sheets.isEmpty else { throw CLIError("Workbook contains no sheets", code: .inputError) }
        return book
    }

    private static func writeJSON(_ object: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}


/// Match the editor's presentation overlay without constructing any native UI.
/// Pitch and Zen retain the underlying Map/Outline/Tasks mode for Close Mode.
@MainActor private final class HeadlessModeRouter {
    private let store: MindStore
    private var editorMode = "map"
    private var presentationMode: String?

    init(store: MindStore) {
        self.store = store
    }

    func perform(_ action: String) {
        switch action {
        case "outline", "tasks":
            editorMode = editorMode == action ? "map" : action
            presentationMode = nil
        case "pitch", "zen":
            presentationMode = action
        case "show-pitch", "show-zen":
            presentationMode = String(action.dropFirst(5))
        case "show-map", "show-outline", "show-tasks":
            editorMode = String(action.dropFirst(5))
            presentationMode = nil
        case "close-mode":
            guard presentationMode != nil else { return }
            presentationMode = nil
        case "minimap":
            store.showMinimap.toggle()
            return
        default:
            return
        }
        let mode = presentationMode ?? editorMode
        if store.workspaceMode != mode { store.workspaceMode = mode }
    }
}
