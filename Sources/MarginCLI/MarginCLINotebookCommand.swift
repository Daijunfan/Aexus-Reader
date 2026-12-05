import Foundation
import MarginCore
import MarginUI

/// Uses the same background importer and metadata finalization as the native
/// library sheet. This command creates a document without changing any route.
public enum MarginCLINotebookCommand {
    @MainActor
    private final class Completion {
        var result: Result<LibraryBlankNotebookCreationResult, Error>?
    }

    public static func run(
        cmd: MarginCLIParsedCommand, database: MarginDatabase, formatter: MarginCLIFormatter
    ) throws {
        try validateOptions(cmd)
        let positionalTitle = cmd.positional(2)
        let namedTitle = cmd.flag("title")
        guard cmd.positionals.count <= 3, positionalTitle == nil || namedTitle == nil else {
            throw MarginCLIError.usage("Supply one notebook title, either positionally or with --title.")
        }
        guard let rawTitle = namedTitle ?? positionalTitle,
              !rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarginCLIError.usage("Usage: aexus-margin doc notebook --title <name> [--folder <id>] [--tags a,b] [--paper blank|dotted|grid|ruled] [--pages 1...500] [--json]")
        }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPaper = (cmd.flag("paper") ?? "blank").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let paper = LibraryBlankNotebookPaper(rawValue: rawPaper) else {
            throw MarginCLIError.invalidInput("--paper must be blank, dotted, grid, or ruled.")
        }
        let rawPageCount = cmd.flag("pages", "page-count") ?? "1"
        let range = LibraryBlankNotebookCreator.pageCountRange
        guard let pageCount = Int(rawPageCount.trimmingCharacters(in: .whitespacesAndNewlines)),
              range.contains(pageCount) else {
            throw MarginCLIError.invalidInput("--pages must be an integer between \(range.lowerBound) and \(range.upperBound).")
        }
        let folderID = try MarginCLICommandsDocAndExcerpt.resolveOptionalFolderID(
            raw: cmd.flag("folder"), in: database
        )
        let tags = cmd.csvFlags("tags", "tag")
        guard Thread.isMainThread else {
            throw MarginCLIError.executionFailed("Native notebook creation must be dispatched on the main thread.")
        }

        let result: LibraryBlankNotebookCreationResult
        do {
            result = try MainActor.assumeIsolated {
                HeadlessUISnapshotEngine.ensureHeadlessProhibited()
                let scope = MarginDocumentIndexingScope(executionPolicy: .synchronous)
                let store = MarginWorkspaceStore(
                    database: database, indexingScope: scope,
                    preferencePersistencePolicy: .synchronous
                )
                let completion = Completion()
                Task { @MainActor in
                    do {
                        let created = try await LibraryBlankNotebookCreator.create(
                            title: title, store: store, folderID: folderID, tags: tags,
                            paper: paper, pageCount: pageCount
                        )
                        await scope.closeAndJoin(cancelPending: false)
                        completion.result = .success(created)
                    } catch {
                        await scope.closeAndJoin(cancelPending: true)
                        completion.result = .failure(error)
                    }
                }
                // Let the main actor resume the async importer; a semaphore here
                // would deadlock the creator's continuation on the main thread.
                while completion.result == nil {
                    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
                }
                return try completion.result!.get()
            }
        } catch {
            throw MarginCLIError.executionFailed("Notebook creation failed: \(error.localizedDescription)")
        }
        _ = MarginCLISyncBridge.notifyReload(db: database, cmd: cmd)
        try formatter.emitObject(
            result, quietId: result.document.id, title: "Created Notebook",
            fields: [
                ("Document", result.document.id), ("Title", result.document.title),
                ("Pages", "\(result.document.pageCount)"), ("Paper", paper.rawValue),
                ("Warnings", result.warnings.isEmpty ? "None" : result.warnings.joined(separator: "\n"))
            ]
        )
    }

    private static func validateOptions(_ cmd: MarginCLIParsedCommand) throws {
        let values: Set<String> = ["db", "database", "sock", "socket", "format", "title", "folder", "tags", "tag", "paper", "pages", "page-count"]
        let booleans: Set<String> = ["json", "jsonl", "yaml", "table", "quiet", "pretty", "compact", "no-color", "ansi", "force-color", "help", "version"]
        for key in Set(cmd.flags.keys).union(cmd.boolFlags) {
            guard values.contains(key) || booleans.contains(key)
                    || (key.hasPrefix("no-") && booleans.contains(String(key.dropFirst(3)))) else {
                throw MarginCLIError.usage("Unknown notebook option --\(key).")
            }
        }
        let pageSelectors = ["pages", "page-count"].reduce(0) { $0 + (cmd.flags[$1]?.count ?? 0) }
        guard pageSelectors <= 1 else {
            throw MarginCLIError.usage("Supply --pages or --page-count only once.")
        }
        for key in values {
            guard !cmd.boolFlags.contains(key) else {
                throw MarginCLIError.usage("--\(key) requires a value.")
            }
            if key != "tags" && key != "tag", let supplied = cmd.flags[key], supplied.count > 1 {
                throw MarginCLIError.usage("Supply --\(key) only once.")
            }
        }
    }
}
