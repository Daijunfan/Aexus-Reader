import Foundation
import Darwin
import AexusCore

// MARK: - `aexus-reader` Full-Surface Unix CLI Entrypoint

public enum AexusCLIDispatcher {
    public static func run() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        var wantsJSONError = CommandLine.arguments.contains("--json") || CommandLine.arguments.contains("-j") || CommandLine.arguments.contains("--jsonl") || CommandLine.arguments.contains("--json=true") || CommandLine.arguments.contains("--jsonl=true")
        do {
            let cmd = try AexusCLIParser.parse()
            wantsJSONError = (cmd.globals.format == .json || cmd.globals.format == .jsonl)

            if cmd.globals.showVersion || cmd.positional(0)?.lowercased() == "version" {
                if cmd.globals.format == .json || cmd.globals.format == .jsonl {
                    struct VersionPayload: Codable {
                        let name: String
                        let version: String
                        let defaultDatabasePath: String
                        let defaultSocketPath: String
                    }
                    let fmt = AexusCLIFormatter(globals: cmd.globals)
                    try fmt.emitJSON(
                        VersionPayload(
                            name: "aexus-reader",
                            version: AexusCLIHelp.version,
                            defaultDatabasePath: AexusCLIPaths.defaultDatabasePath(env: cmd.env),
                            defaultSocketPath: AexusCLIPaths.defaultSocketPath(env: cmd.env)
                        )
                    )
                } else {
                    Swift.print("aexus-reader \(AexusCLIHelp.version)")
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
                    let fmt = AexusCLIFormatter(globals: cmd.globals)
                    let text = AexusCLIHelp.render(topic: topic, useColor: false)
                    try fmt.emitJSON(
                        HelpPayload(
                            topic: topic ?? "overview",
                            version: AexusCLIHelp.version,
                            help: text
                        )
                    )
                } else {
                    Swift.print(AexusCLIHelp.render(topic: topic, useColor: cmd.globals.useColor))
                }
                return 0
            }

            if primary == "completion" || primary == "completions" {
                let shell = cmd.positional(1) ?? "zsh"
                let script = AexusCLIHelp.renderShellCompletion(shell: shell)
                if cmd.globals.format == .json || cmd.globals.format == .jsonl {
                    struct CompletionPayload: Codable {
                        let shell: String
                        let script: String
                    }
                    let fmt = AexusCLIFormatter(globals: cmd.globals)
                    try fmt.emitJSON(CompletionPayload(shell: shell, script: script))
                } else {
                    Swift.print(script)
                }
                return 0
            }

            AexusCLICommandsDocAndExcerpt.registerDocumentFormatProviders()
            let dbPath = cmd.globals.dbPath.map(AexusCLIPaths.expand) ?? AexusCLIPaths.defaultDatabasePath(env: cmd.env)
            let sockPath = cmd.globals.sockPath.map(AexusCLIPaths.expand) ?? AexusCLIPaths.defaultSocketPath(env: cmd.env)
            let fmt = AexusCLIFormatter(globals: cmd.globals)

            if primary == "backup" {
                try AexusCLILibraryBackup.run(cmd: cmd, databasePath: dbPath, fmt: fmt)
                return 0
            }

            // Diagnostics and standalone conversion own temporary files; never open the live database.
            if primary == "selftest" || primary == "diagnose" || primary == "diagnostics" {
                try AexusCLISelfTestCommand.run(cmd: cmd, fmt: fmt)
                return 0
            }
            if ["doc", "docs", "document", "book", "books"].contains(primary ?? ""),
               ["convert", "formats"].contains(cmd.positional(1)?.lowercased() ?? "") {
                try AexusCLIDocumentConversionCommand.run(cmd: cmd, fmt: fmt)
                return 0
            }

            // Dispatch `ui-snapshot` BEFORE opening `AexusDatabase(path: dbPath)` read-write so live `reader.sqlite`
            // never incurs WAL open/close checkpoint mtime or byte mutations during read-only snapshots.
            let isDirectSnapshot = (primary == "ui-snapshot" || primary == "snapshot")
            let isSubSnapshot = (primary == "ui" || primary == "ipc" || primary == "gui")
                && (cmd.positional(1)?.lowercased() == "snapshot" || cmd.positional(1)?.lowercased() == "ui-snapshot")
            if isDirectSnapshot || isSubSnapshot {
                let rawMediaDir = URL(fileURLWithPath: dbPath)
                    .deletingLastPathComponent()
                    .appendingPathComponent("Media", isDirectory: true)
                try AexusCLISnapshotCommand.run(
                    cmd: cmd,
                    sourceDatabasePath: dbPath,
                    mediaDir: rawMediaDir,
                    fmt: fmt
                )
                return 0
            }

            if (primary == "bench" || primary == "benchmark") && cmd.positional(1)?.lowercased() == "render" {
                try AexusCLICommandsReviewExportUI.runRenderBench(
                    cmd: cmd, sourceDatabasePath: dbPath,
                    mediaDir: URL(fileURLWithPath: dbPath).deletingLastPathComponent().appendingPathComponent("Media", isDirectory: true),
                    fmt: fmt
                )
                return 0
            }

            let db = try AexusDatabase(path: dbPath)
            let mediaDir = db.mediaDirectoryURL

            switch primary! {
            case "library", "lib":
                try AexusCLICommandsDocAndExcerpt.runLibrary(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            case "doc", "docs", "document", "book", "books":
                try AexusCLICommandsDocAndExcerpt.runDoc(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            case "folder", "folders":
                try AexusCLICommandsDocAndExcerpt.runFolder(cmd: cmd, db: db, fmt: fmt)
            case "category", "categories":
                try AexusCLICategoryCommand.run(cmd: cmd, db: db, fmt: fmt)
            case "study", "studyset", "studysets", "ss":
                try AexusCLICommandsDocAndExcerpt.runStudySet(cmd: cmd, db: db, fmt: fmt)
            case "excerpt", "excerpts", "ex":
                try AexusCLICommandsDocAndExcerpt.runExcerpt(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            case "mindmap", "map", "node", "nodes", "card":
                try AexusCLICommandsMindMapAndOutline.runNode(cmd: cmd, db: db, fmt: fmt)
            case "frame", "frames":
                try AexusCLICommandsMindMapAndOutline.runFrame(cmd: cmd, db: db, fmt: fmt)
            case "link", "links":
                try AexusCLICommandsMindMapAndOutline.runLink(cmd: cmd, db: db, fmt: fmt)
            case "outline", "outlines":
                try AexusCLICommandsMindMapAndOutline.runOutline(cmd: cmd, db: db, fmt: fmt)
            case "review", "srs", "flashcard":
                try AexusCLICommandsReviewExportUI.runReview(cmd: cmd, db: db, fmt: fmt)
            case "search", "find":
                try AexusCLICommandsReviewExportUI.runSearch(cmd: cmd, db: db, fmt: fmt)
            case "export", "import":
                try AexusCLICommandsReviewExportUI.runExport(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            case "ui-snapshot", "snapshot":
                try AexusCLISnapshotCommand.run(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            case "ui", "ipc", "gui":
                let uiSub = cmd.positional(1)?.lowercased()
                if uiSub == "snapshot" || uiSub == "ui-snapshot" {
                    try AexusCLISnapshotCommand.run(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
                } else {
                    try AexusCLICommandsReviewExportUI.runUI(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
                }
            case "app", "live":
                try AexusCLILiveAppCommand.runApp(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "undo":
                try AexusCLIUndoCommand.runUndo(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "redo":
                try AexusCLIUndoCommand.runRedo(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "versions", "version-library":
                try AexusCLIVersions.run(cmd: cmd, db: db, fmt: fmt)
            case "undo-status", "history":
                try AexusCLIUndoCommand.runUndoStatus(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "reader", "reading":
                try AexusCLIReaderCommand.run(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "settings", "prefs":
                try AexusCLISettingsCommand.run(cmd: cmd, db: db, socketPath: sockPath, fmt: fmt)
            case "bench", "benchmark":
                try AexusCLICommandsReviewExportUI.runBench(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            default:
                throw AexusCLIError.usage("Unknown command '\(primary!)'. Run 'aexus-reader --help' for usage.")
            }
            return 0
        } catch let cliErr as AexusCLIError {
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
            fputs("aexus-reader error: \(message)\n", stderr)
        }
    }
}
