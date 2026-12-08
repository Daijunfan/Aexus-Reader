import Foundation
import AexusCore
import MindMapCore

/// Owned by one synchronous CLI invocation. Workbook values share their
/// unmodified Swift storage; a read-only command never serializes the book.
final class BoundCLIWorkbook: @unchecked Sendable {
    let url: URL
    let original: Workbook
    var updated: Workbook?

    init(url: URL, original: Workbook) {
        self.url = url
        self.original = original
    }
}

extension CLI {
    @TaskLocal private static var studyDatabasePath: String?
    @TaskLocal static var boundWorkbook: BoundCLIWorkbook?

    static func checkStudyOutput(_ url: URL) throws {
        guard let path = studyDatabasePath else { return }
        let output = url.standardizedFileURL.resolvingSymlinksInPath()
        let identity = (try? output.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let dbURL = localURL(path + suffix).standardizedFileURL.resolvingSymlinksInPath()
            let dbID = (try? dbURL.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
            if dbURL == output || (identity != nil && dbID != nil && identity?.isEqual(dbID) == true) {
                throw CLIError("Output would overwrite the active study database.", code: .ioError)
            }
        }
    }

    static func runOnWorkbook(_ arguments: [String], workbook: Workbook, sheetIndex: Int?, alias: String,
                              commit: (Workbook) throws -> Void) throws {
        let prefix = alias == "@live" ? "aexus-live" : "aexus-study"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        let file = directory.appendingPathComponent(alias == "@live" ? "Live.json" : "Study.json")
        let normalized = try liveArguments(arguments, file: file, sheetIndex: sheetIndex, alias: alias)
        if alias == "@study", normalized.first == "open" {
            throw CLIError("Use aexus-reader app open-studyset to open a study in the application.")
        }
        var lines: [String] = []
        let options = try CLIOptions(Array(normalized.dropFirst()))
        // Import and source-language rendering consume encoded bytes. Keep
        // their file contracts, including exports explicitly targeting the mirror.
        let needsFile = ["open", "import", "apply", "render"].contains(normalized.first ?? "")
            || (normalized.first == "export" && (options.value("output") ?? options.arg(1)) == file.path)
        if needsFile {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            try JSONEncoder().encode(workbook).write(to: file)
            try run(normalized) { lines.append($0) }
            let after = try JSONDecoder().decode(Workbook.self, from: Data(contentsOf: file))
            if after != workbook { try commit(after) }
        } else {
            let binding = BoundCLIWorkbook(url: file.standardizedFileURL, original: workbook)
            try $boundWorkbook.withValue(binding) { try run(normalized) { lines.append($0) } }
            if let updated = binding.updated, updated != workbook { try commit(updated) }
        }

        // Output is published only after the bound workbook accepts a mutation.
        for line in lines {
            if alias == "@study", line == file.path {
                print(alias)
            } else if alias == "@study", normalized.first == "batch", line.hasSuffix(" " + file.path) {
                print(String(line.dropLast(file.path.count)) + alias)
            } else if alias == "@study", normalized.first != "dump", line.first == "{",
                      var object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      ["file", "input", "output", "path"].contains(where: { object[$0] as? String == file.path }) {
                for key in ["file", "input", "output", "path"] where object[key] as? String == file.path { object[key] = alias }
                let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                print(String(decoding: data, as: UTF8.self))
            } else {
                print(line)
            }
        }
    }

    static func runStudy(_ input: [String]) throws {
        let usage = """
        Usage: aexus-mind study <study-id> [--db PATH] status [--json]
               aexus-mind study <study-id> [--db PATH] [--if-revision N] exec COMMAND [ARGS...]
        Workbook commands use the study's saved mind-map workbook. Use @study for an explicit
        workbook input or output. --db also accepts the AEXUS_READER_DB environment default.
        """
        let separator = input.firstIndex(of: "exec")
        let prefix = separator.map { Array(input[..<$0]) } ?? input
        let options = try CLIOptions(prefix)
        try options.check(["db", "if-revision"])
        if options.has("help") || options.arg(0) == "help" || input.isEmpty {
            try writeHelp(usage, command: "study", json: options.has("json"), quiet: options.has("quiet"))
            return
        }
        guard let id = options.arg(0),
              separator == nil ? (options.positional.count == 2 && options.arg(1) == "status") : options.positional.count == 1 else {
            throw CLIError(usage)
        }
        var nested = separator.map { Array(input.dropFirst($0 + 1)) } ?? []
        if separator != nil {
            guard !nested.isEmpty else { throw CLIError(usage) }
            let insertAt = nested.firstIndex(of: "--") ?? nested.endIndex
            if options.has("quiet") { nested.insert("--quiet", at: insertAt) }
            if options.has("json") { nested.insert("--json", at: insertAt) }
            if offlineHelpOrVersionRequested(nested) { try run(nested); return }
        }
        let path = options.value("db").map { localURL($0).path } ?? AexusDatabase.defaultDatabaseURL.path
        guard FileManager.default.fileExists(atPath: path) else { throw CLIError("Study database not found: \(path)", code: .inputNotFound) }
        let db = try AexusDatabase(path: path)
        let expected = try options.value("if-revision").map { raw in
            guard let revision = Int(raw), revision >= 1 else { throw CLIError("--if-revision requires a positive integer.") }
            return revision
        }
        let snapshot = try StudyMindMapMigration.openWorkbook(studyID: id, database: db, expectedRevision: expected)
        let book = snapshot.workbook
        if separator == nil {
            if options.has("json") {
                let data = try JSONSerialization.data(withJSONObject: [
                    "studyID": id, "revision": snapshot.revision, "sheets": book.sheets.count,
                    "activeSheetID": book.sheets[book.storedActiveSheetIndex].id.uuidString,
                    "topics": book.sheets.reduce(0) { $0 + $1.allTopics.count }
                ], options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
            } else if !options.has("quiet") {
                print("Study \(id) · revision \(snapshot.revision) · \(book.sheets.count) sheet(s)")
            }
            return
        }
        try $studyDatabasePath.withValue(db.databasePath) {
            try runOnWorkbook(nested, workbook: book, sheetIndex: book.storedActiveSheetIndex, alias: "@study") { changed in
                var updated = changed
                // Keep deletions intentional if an import replaces workbook metadata.
                let seen = StudyMindMapMigration.captureIDs(in: book).union(StudyMindMapMigration.captureIDs(in: updated))
                StudyMindMapMigration.recordCaptures(seen, in: &updated)
                try StudyMindMapMigration.saveCommandWorkbook(updated, studyID: id, expectedRevision: snapshot.revision, database: db)
            }
        }
    }
}
