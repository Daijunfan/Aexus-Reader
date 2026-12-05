import Foundation
import MarginCore
import ReviewEngine

enum MarginCLILibraryBackup {
    static func run(cmd: MarginCLIParsedCommand, databasePath: String, fmt: MarginCLIFormatter) throws {
        let action = cmd.positional(1)?.lowercased()
        func file(_ raw: String) -> URL { URL(fileURLWithPath: MarginCLIPaths.expand(raw)).standardizedFileURL }
        let globals: Set<String> = ["db", "database", "sock", "socket", "format", "cli", "json", "jsonl", "yaml", "table", "quiet",
                                    "pretty", "compact", "no-color", "ansi", "force-color", "help"]
        func options(_ names: Set<String>) throws {
            let provided = Set(cmd.flags.keys).union(cmd.boolFlags)
            if let unknown = provided.subtracting(globals.union(names)).sorted().first {
                throw MarginCLIError.usage("Unrecognized backup option --" + unknown)
            }
            for name in names where provided.contains(name) {
                guard cmd.flags[name]?.count == 1, !cmd.boolFlags.contains(name) else {
                    throw MarginCLIError.usage("Supply one value for --" + name)
                }
            }
        }
        func emit(_ report: LibraryBackupReport, title: String, quiet: String) throws {
            var fields = [("Package", report.packagePath), ("Package digest", report.packageDigest), ("Mode", report.mode.rawValue),
                          ("Created", ISO8601DateFormatter().string(from: report.createdAt)), ("Database bytes", String(report.databaseBytes)),
                          ("Total bytes", String(report.totalBytes)), ("Files", String(report.fileCount)),
                          ("Included source documents", String(report.sourceDocumentCount)), ("Omitted source documents", String(report.omittedSourceDocumentCount))]
            if let library = report.libraryPath { fields.append(("Restored library", library)) }
            for key in report.counts.keys.sorted() { fields.append((key, String(report.counts[key] ?? 0))) }
            try fmt.emitObject(report, quietId: quiet, title: title, fields: fields)
        }
        func mode(_ raw: String) throws -> LibraryBackupMode {
            switch raw {
            case "full": return .full
            case "study-documents", "studyDocuments": return .studyDocuments
            case "notes-only", "notesOnly": return .notesOnly
            case "notes-and-history", "notesAndHistory": return .notesAndHistory
            default: throw MarginCLIError.usage("Choose full, study-documents, notes-only or notes-and-history.")
            }
        }
        func database() throws -> MarginDatabase {
            guard FileManager.default.fileExists(atPath: databasePath) else { throw MarginCLIError.notFound("Source library does not exist.") }
            let db = try MarginDatabase(path: databasePath)
            if ["export", "merge", "replace", "now"].contains(action ?? "") {
                try MarginCLISyncBridge.flushNotebookEditors(database: db, cmd: cmd)
            }
            return db
        }
        switch action {
        case "export":
            try options(["out", "mode"])
            guard cmd.positionals.count == 2, let out = cmd.flag("out") else {
                throw MarginCLIError.usage("backup export --out <library.aexusbackup> [--mode full|study-documents|notes-only|notes-and-history]")
            }
            let exportMode = try mode(cmd.flag("mode") ?? "full")
            let url = file(out)
            let report = try MarginLibraryArchive.export(database: database(), mode: exportMode, to: url)
            try emit(report, title: "Library Backup", quiet: url.path)
        case "inspect":
            try options([])
            guard cmd.positionals.count == 3, let path = cmd.positional(2) else { throw MarginCLIError.usage("backup inspect <library.aexusbackup>") }
            let url = file(path)
            let report = try MarginLibraryArchive.inspect(at: url)
            try emit(report, title: "Library Backup", quiet: url.path)
        case "restore":
            try options(["to", "if-package"])
            guard cmd.positionals.count == 3, let path = cmd.positional(2), let target = cmd.flag("to") else {
                throw MarginCLIError.usage("backup restore <library.aexusbackup> --to <new-library-directory>")
            }
            let folder = file(target)
            let report = try MarginLibraryArchive.restoreNew(from: file(path), to: folder, expectedPackageDigest: cmd.flag("if-package"))
            let output = folder.appendingPathComponent("library.sqlite").path
            try emit(report, title: "Restored Library", quiet: output)
        case "merge":
            try options(["if-package"])
            guard cmd.positionals.count == 3, let path = cmd.positional(2) else { throw MarginCLIError.usage("backup merge <library.aexusbackup>") }
            let report = try MarginLibraryArchive.merge(from: file(path), into: database(), expectedPackageDigest: cmd.flag("if-package"))
            try fmt.emitObject(report, quietId: report.databasePath, title: "Merged Library", fields: [
                ("Database", report.databasePath), ("Package", report.archive.packagePath), ("Imported documents", String(report.documentIDs.count)),
                ("Imported studies", String(report.studyIDs.count)), ("Imported folders", String(report.folderIDs.count)),
                ("Imported versions", String(report.versionIDs.count))])
        case "replace":
            try options(["if-package"])
            guard cmd.positionals.count == 3, let path = cmd.positional(2) else { throw MarginCLIError.usage("backup replace <library.aexusbackup>") }
            let report = try MarginLibraryArchive.replaceCurrent(from: file(path), database: database(), expectedPackageDigest: cmd.flag("if-package"))
            try fmt.emitObject(report, quietId: report.databasePath, title: "Replaced Current Library",
                               fields: [("Database", report.databasePath), ("Previous database", report.previousDatabasePath),
                                        ("Package", report.archive.packagePath), ("Backup mode", report.archive.mode.rawValue)])
        case "history":
            try options(["folder"])
            guard cmd.positionals.count == 2 else { throw MarginCLIError.usage("backup history [--folder <backup-directory>]") }
            let folder = try cmd.flag("folder") ?? MarginLocalBackupSchedule.status(for: database()).folder
            let entries = try folder.map { try MarginLocalBackupSchedule.history(in: file($0)) } ?? []
            let iso = ISO8601DateFormatter()
            try fmt.emitList(entries, quietIds: entries.map(\.packagePath), headers: ["DATE", "MODE", "STATUS", "PACKAGE"],
                             rows: entries.map { [$0.report.map { iso.string(from: $0.createdAt) } ?? "",
                                                  $0.report?.mode.rawValue ?? "", $0.error ?? $0.status, $0.packagePath] },
                             emptyMessage: "No local backups in this folder.")
        case "session":
            try options([])
            guard cmd.positionals.count <= 3 else { throw MarginCLIError.usage("backup session [restored-library.sqlite]") }
            let url = file(cmd.positional(2) ?? databasePath)
            let session = try MarginLibraryInstanceLaunch(databaseURL: url)
            try fmt.emitObject(session.environment, quietId: session.databaseURL.path, title: "Library Session",
                               fields: [("Database", session.databaseURL.path), ("Margin socket", session.environment["AEXUS_MARGIN_SOCK"] ?? ""),
                                        ("Xmind socket", session.environment["AEXUS_XMIND_SOCKET"] ?? "")])
        case "schedule":
            try options(["folder", "frequency", "mode"])
            guard cmd.positionals.count == 2 else { throw MarginCLIError.usage("backup schedule [--folder <dir>] [--frequency <interval>] [--mode <mode>]") }
            let db = try database()
            let old = try MarginLocalBackupSchedule.status(for: db)
            let report: LibraryBackupScheduleStatus
            if cmd.flag("folder") != nil || cmd.flag("frequency") != nil || cmd.flag("mode") != nil {
                let frequency: LibraryBackupFrequency
                switch cmd.flag("frequency") {
                case nil: frequency = old.frequency
                case "manual": frequency = .manual
                case "hourly": frequency = .hourly
                case "6h", "sixHours": frequency = .sixHours
                case "12h", "twelveHours": frequency = .twelveHours
                case "daily": frequency = .daily
                case "weekly": frequency = .weekly
                default: throw MarginCLIError.usage("Choose manual, hourly, 6h, 12h, daily or weekly.")
                }
                let folder = (cmd.flag("folder") ?? old.folder).map(file)
                let backupMode = try cmd.flag("mode").map(mode) ?? old.mode
                report = try MarginLocalBackupSchedule.configure(database: db, folder: folder, frequency: frequency, mode: backupMode)
            } else { report = old }
            try fmt.emitObject(report, quietId: report.frequency.rawValue, title: "Local Backup Schedule",
                               fields: [("Folder", report.folder ?? ""), ("Frequency", report.frequency.rawValue),
                                        ("Mode", report.mode.rawValue), ("Last backup", report.lastPackage ?? ""), ("Last error", report.lastError ?? "")])
        case "run-due", "now":
            try options([])
            guard cmd.positionals.count == 2 else { throw MarginCLIError.usage("backup now | run-due") }
            let run = try MarginLocalBackupSchedule.run(database: database(), force: action == "now")
            try fmt.emitObject(run, quietId: run.report?.packagePath ?? run.outcome, title: "Local Backup",
                               fields: [("Result", run.outcome), ("Package", run.report?.packagePath ?? "")])
        default: throw MarginCLIError.usage("Use backup export, inspect, restore, merge, replace, history, session, schedule, now or run-due.")
        }
    }
}
