import Foundation
import Darwin
import MarginCore

// MARK: - `aexus-margin` Full-Surface Unix CLI Entrypoint

public enum MarginCLIDispatcher {
    public static func run() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        var wantsJSONError = CommandLine.arguments.contains("--json") || CommandLine.arguments.contains("-j") || CommandLine.arguments.contains("--jsonl") || CommandLine.arguments.contains("--json=true") || CommandLine.arguments.contains("--jsonl=true")
        do {
            let cmd = try MarginCLIParser.parse()
            wantsJSONError = (cmd.globals.format == .json || cmd.globals.format == .jsonl)

            if cmd.globals.showVersion || cmd.positional(0)?.lowercased() == "version" {
                if cmd.globals.format == .json || cmd.globals.format == .jsonl {
                    struct VersionPayload: Codable {
                        let name: String
                        let version: String
                        let defaultDatabasePath: String
                        let defaultSocketPath: String
                    }
                    let fmt = MarginCLIFormatter(globals: cmd.globals)
                    try fmt.emitJSON(
                        VersionPayload(
                            name: "aexus-margin",
                            version: MarginCLIHelp.version,
                            defaultDatabasePath: MarginCLIPaths.defaultDatabasePath(env: cmd.env),
                            defaultSocketPath: MarginCLIPaths.defaultSocketPath(env: cmd.env)
                        )
                    )
                } else {
                    Swift.print("aexus-margin \(MarginCLIHelp.version)")
                }
                return 0
            }

            let primary = cmd.positional(0)?.lowercased()
            if cmd.globals.showHelp || primary == nil || primary == "help" {
                let topic = (primary == "help") ? cmd.positional(1) : primary
                if cmd.globals.format == .json || cmd.globals.format == .jsonl {
                    struct HelpPayload: Codable {
                        let topic: String
                        let version: String
                        let help: String
                    }
                    let fmt = MarginCLIFormatter(globals: cmd.globals)
                    let text = MarginCLIHelp.render(topic: topic, useColor: false)
                    try fmt.emitJSON(
                        HelpPayload(
                            topic: topic ?? "overview",
                            version: MarginCLIHelp.version,
                            help: text
                        )
                    )
                } else {
                    Swift.print(MarginCLIHelp.render(topic: topic, useColor: cmd.globals.useColor))
                }
                return 0
            }

            if primary == "completion" || primary == "completions" {
                let shell = cmd.positional(1) ?? "zsh"
                let script = MarginCLIHelp.renderShellCompletion(shell: shell)
                if cmd.globals.format == .json || cmd.globals.format == .jsonl {
                    struct CompletionPayload: Codable {
                        let shell: String
                        let script: String
                    }
                    let fmt = MarginCLIFormatter(globals: cmd.globals)
                    try fmt.emitJSON(CompletionPayload(shell: shell, script: script))
                } else {
                    Swift.print(script)
                }
                return 0
            }

            MarginCLICommandsDocAndExcerpt.registerDocumentFormatProviders()
            let dbPath = cmd.globals.dbPath.map(MarginCLIPaths.expand) ?? MarginCLIPaths.defaultDatabasePath(env: cmd.env)
            let sockPath = cmd.globals.sockPath.map(MarginCLIPaths.expand) ?? MarginCLIPaths.defaultSocketPath(env: cmd.env)
            let fmt = MarginCLIFormatter(globals: cmd.globals)

            if primary == "backup" {
                try MarginCLILibraryBackup.run(cmd: cmd, databasePath: dbPath, fmt: fmt)
                return 0
            }

            // Diagnostics and standalone conversion own temporary files; never open the live database.
            if primary == "selftest" || primary == "diagnose" || primary == "diagnostics" {
                try MarginCLISelfTestCommand.run(cmd: cmd, fmt: fmt)
                return 0
            }
            if ["doc", "docs", "document", "book", "books"].contains(primary ?? ""),
               ["convert", "formats"].contains(cmd.positional(1)?.lowercased() ?? "") {
                try MarginCLIDocumentConversionCommand.run(cmd: cmd, fmt: fmt)
                return 0
            }

            // Dispatch `ui-snapshot` BEFORE opening `MarginDatabase(path: dbPath)` read-write so live `margin.sqlite`
            // never incurs WAL open/close checkpoint mtime or byte mutations during read-only snapshots.
            let isDirectSnapshot = (primary == "ui-snapshot" || primary == "snapshot")
            let isSubSnapshot = (primary == "ui" || primary == "ipc" || primary == "gui")
                && (cmd.positional(1)?.lowercased() == "snapshot" || cmd.positional(1)?.lowercased() == "ui-snapshot")
            if isDirectSnapshot || isSubSnapshot {
                let rawMediaDir = URL(fileURLWithPath: dbPath)
                    .deletingLastPathComponent()
                    .appendingPathComponent("Media", isDirectory: true)
                try MarginCLISnapshotCommand.run(
                    cmd: cmd,
                    sourceDatabasePath: dbPath,
                    mediaDir: rawMediaDir,
                    fmt: fmt
                )
                return 0
            }

            if (primary == "bench" || primary == "benchmark") && cmd.positional(1)?.lowercased() == "render" {
                try MarginCLICommandsReviewExportUI.runRenderBench(
                    cmd: cmd, sourceDatabasePath: dbPath,
                    mediaDir: URL(fileURLWithPath: dbPath).deletingLastPathComponent().appendingPathComponent("Media", isDirectory: true),
                    fmt: fmt
                )
                return 0
            }

            let db = try MarginDatabase(path: dbPath)
            let mediaDir = db.mediaDirectoryURL

            switch primary! {
            case "library", "lib":
                try MarginCLICommandsDocAndExcerpt.runLibrary(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            case "doc", "docs", "document", "book", "books":
                try MarginCLICommandsDocAndExcerpt.runDoc(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            case "folder", "folders":
                try MarginCLICommandsDocAndExcerpt.runFolder(cmd: cmd, db: db, fmt: fmt)
            case "category", "categories":
                try MarginCLICategoryCommand.run(cmd: cmd, db: db, fmt: fmt)
            case "study", "studyset", "studysets", "ss":
                try MarginCLICommandsDocAndExcerpt.runStudySet(cmd: cmd, db: db, fmt: fmt)
            case "excerpt", "excerpts", "ex":
                try MarginCLICommandsDocAndExcerpt.runExcerpt(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            case "mindmap", "map", "node", "nodes", "card":
                try MarginCLICommandsMindMapAndOutline.runNode(cmd: cmd, db: db, fmt: fmt)
            case "frame", "frames":
                try MarginCLICommandsMindMapAndOutline.runFrame(cmd: cmd, db: db, fmt: fmt)
            case "link", "links":
                try MarginCLICommandsMindMapAndOutline.runLink(cmd: cmd, db: db, fmt: fmt)
            case "outline", "outlines":
                try MarginCLICommandsMindMapAndOutline.runOutline(cmd: cmd, db: db, fmt: fmt)
            case "review", "srs", "flashcard":
                try MarginCLICommandsReviewExportUI.runReview(cmd: cmd, db: db, fmt: fmt)
            case "search", "find":
                try MarginCLICommandsReviewExportUI.runSearch(cmd: cmd, db: db, fmt: fmt)
            case "export", "import":
                try MarginCLICommandsReviewExportUI.runExport(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            case "ui-snapshot", "snapshot":
                try MarginCLISnapshotCommand.run(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            case "ui", "ipc", "gui":
                let uiSub = cmd.positional(1)?.lowercased()
                if uiSub == "snapshot" || uiSub == "ui-snapshot" {
                    try MarginCLISnapshotCommand.run(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
                } else {
                    try MarginCLICommandsReviewExportUI.runUI(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
                }
            case "app", "live":
                try MarginCLILiveAppCommand.runApp(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "undo":
                try MarginCLIUndoCommand.runUndo(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "redo":
                try MarginCLIUndoCommand.runRedo(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "versions", "version-library":
                try MarginCLIVersions.run(cmd: cmd, db: db, fmt: fmt)
            case "undo-status", "history":
                try MarginCLIUndoCommand.runUndoStatus(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "reader", "reading":
                try MarginCLIReaderCommand.run(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "settings", "prefs":
                try MarginCLISettingsCommand.run(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "bench", "benchmark":
                try MarginCLICommandsReviewExportUI.runBench(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            default:
                throw MarginCLIError.usage("Unknown command '\(primary!)'. Run 'aexus-margin --help' for usage.")
            }
            return 0
        } catch let cliErr as MarginCLIError {
            emitError(message: cliErr.description, code: cliErr.exitCode, asJSON: wantsJSONError)
            return cliErr.exitCode
        } catch {
            emitError(message: error.localizedDescription, code: 1, asJSON: wantsJSONError)
            return 1
        }
    }

    private static func emitError(message: String, code: Int32, asJSON: Bool) {
        if asJSON {
            struct Failure: Encodable {
                let ok: Bool
                let exitCode: Int32
                let error: String
            }
            if let data = try? JSONEncoder().encode(Failure(ok: false, exitCode: code, error: message)) {
                FileHandle.standardError.write(data)
                FileHandle.standardError.write(Data([10]))
            }
        } else {
            fputs("aexus-margin error: \(message)\n", stderr)
        }
    }
}
