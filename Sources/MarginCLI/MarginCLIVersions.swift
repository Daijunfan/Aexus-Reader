import Foundation
import MarginCore

enum MarginCLIVersions {
    static func run(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        let store = NotebookVersionStore(database: db)
        let action = cmd.positional(1)?.lowercased() ?? "list"
        try validate(cmd, action: action)
        let owner = try resolveOwner(cmd, db: db, store: store)
        switch action {
        case "list", "ls":
            guard cmd.positionals.count <= 2 else { throw MarginCLIError.usage("versions list [--studyset <id> | --doc <id>]") }
            let versions = try store.list(owner: owner)
            let iso = ISO8601DateFormatter()
            try fmt.emitList(versions, quietIds: versions.map(\.id), headers: ["VERSION", "NOTEBOOK", "SAVED", "REASON", "LABEL"],
                             rows: versions.map { [$0.id, $0.title, iso.string(from: $0.createdAt), $0.reason.rawValue, $0.label ?? ""] },
                             emptyMessage: "No saved notebook versions.")
        case "save", "create":
            guard cmd.positionals.count == 2, let owner else { throw MarginCLIError.usage("Choose a notebook with --studyset or --doc.") }
            try MarginCLISyncBridge.flushNotebookEditors(database: db, owner: owner, cmd: cmd)
            let version = try store.save(owner: owner, reason: .manual, label: cmd.flag("label"))
            try emit(version, title: "Saved Notebook Version", fmt: fmt)
        case "preview", "show", "restore":
            guard cmd.positionals.count == 3, let key = cmd.positional(2) else { throw MarginCLIError.usage("Supply the version ID.") }
            let version = try match(key, in: store.list(owner: owner))
            if action == "restore" {
                try MarginCLISyncBridge.flushNotebookEditors(database: db, owner: version.owner, cmd: cmd)
                let restored = try store.restore(id: version.id, expectedCurrent: cmd.flag("if-current"))
                MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
                try emit(restored, title: "Restored Notebook Version", fmt: fmt)
            } else {
                let preview = try store.preview(id: version.id)
                var fields = [("Version", version.id), ("Notebook", version.title), ("Current digest", preview.currentDigest),
                              ("Records to add / change / remove", counts(preview.records)),
                              ("Assets to add / change / remove", counts(preview.assets))]
                if !preview.missingCurrentAssets.isEmpty {
                    fields.append(("Missing current assets", String(preview.missingCurrentAssets.count)))
                    fields.append(("Missing assets with no recovery copy", String(preview.unrecoverableCurrentAssets.count)))
                }
                fields += preview.changes.map { ($0.direction.rawValue, $0.summary) }
                try fmt.emitObject(preview, quietId: version.id, title: "Version Preview", fields: fields)
            }
        case "delete", "remove", "clear":
            let keys = Array(cmd.positionals.dropFirst(2))
            let all = cmd.hasFlag("all")
            guard (all && keys.isEmpty) || (!all && !keys.isEmpty) else { throw MarginCLIError.usage("Select version IDs or explicitly pass --all.") }
            let available = try store.list(owner: owner)
            let ids = all ? Set(available.map(\.id)) : Set(try keys.map { try match($0, in: available).id })
            try store.remove(ids: ids, owner: owner)
            struct Result: Encodable { let deletedIDs: [String]; let count: Int }
            let deleted = Result(deletedIDs: ids.sorted(), count: ids.count)
            try fmt.emitObject(deleted, quietId: String(ids.count), title: "Deleted Notebook Versions",
                               fields: [("Deleted", String(ids.count))])
        case "storage", "usage":
            guard cmd.positionals.count == 2 else { throw MarginCLIError.usage("versions storage [--doc <id> | --studyset <id>]") }
            let usage = try store.usage(owner: owner)
            try fmt.emitObject(usage, quietId: String(usage.physicalBytes), title: "Version Storage",
                               fields: [("Versions", String(usage.versionCount)), ("Stored objects", String(usage.objectCount)),
                                        ("Logical version bytes", String(usage.logicalBytes)), ("Distinct object bytes", String(usage.physicalBytes)),
                                        ("Reclaimable object bytes", String(usage.reclaimableBytes)), ("Database bytes", String(usage.databaseBytes)),
                                        ("Referenced source bytes", String(usage.sourceDocumentBytes))])
        case "compact":
            guard cmd.positionals.count == 2, owner == nil else { throw MarginCLIError.usage("versions compact operates on the entire database.") }
            let result = try store.compactStorage()
            try fmt.emitObject(result, quietId: String(result.reclaimedBytes), title: "Compacted Library Storage",
                               fields: [("Before (bytes)", String(result.beforeBytes)), ("After (bytes)", String(result.afterBytes)),
                                        ("Reclaimed (bytes)", String(result.reclaimedBytes))])
        case "auto":
            guard (2...3).contains(cmd.positionals.count), owner == nil else { throw MarginCLIError.usage("versions auto [on|off]") }
            let key = "history.auto-versions"
            let record: MarginPreferenceRecord
            if let raw = cmd.positional(2) {
                record = try MarginPreferenceCatalog.set(key, value: raw, in: db)
                MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            } else { record = try MarginPreferenceCatalog.get(key, in: db) }
            try fmt.emitObject(record, quietId: record.value.storageValue, title: "Automatic Notebook Versions",
                               fields: [("Automatic", record.value.storageValue)])
        default: throw MarginCLIError.usage("Use versions list, save, preview, restore, delete, storage, compact or auto.")
        }
    }

    private static func counts(_ diff: NotebookVersionDiff) -> String {
        "\(diff.added) / \(diff.modified) / \(diff.removed)"
    }

    private static func match(_ key: String, in versions: [NotebookVersionInfo]) throws -> NotebookVersionInfo {
        guard let row = MarginCLICommandsDocAndExcerpt.uniqueRecord(matching: key, in: versions, id: { $0.id }, name: { $0.label ?? "" }) else {
            throw MarginCLIError.notFound("Version '\(key)' was not found or is ambiguous in this scope.")
        }
        return row
    }

    private static func resolveOwner(_ cmd: MarginCLIParsedCommand, db: MarginDatabase, store: NotebookVersionStore) throws -> NotebookVersionOwner? {
        let studies = cmd.allFlags("studyset", "studyset-id", "s")
        let docs = cmd.allFlags("doc", "document", "d")
        guard studies.count + docs.count <= 1 else { throw MarginCLIError.usage("Choose one owner with --studyset or --doc.") }
        guard let key = (studies + docs).first else { return nil }
        let kind: NotebookVersionOwner.Kind = studies.isEmpty ? .document : .study
        let id: String?
        if kind == .study { id = MarginCLICommandsDocAndExcerpt.resolveStudySet(idOrPrefix: key, in: db)?.id }
        else { id = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: key, in: db)?.id }
        if let id { return .init(kind: kind, id: id) }
        // The catalog remains available after a notebook leaves the live library.
        let archived = Dictionary(grouping: try store.list(owner: nil).filter { $0.owner.kind == kind }, by: \.owner).compactMap { $0.value.first }
        guard let row = MarginCLICommandsDocAndExcerpt.uniqueRecord(matching: key, in: archived, id: { $0.owner.id }, name: { $0.title }) else {
            throw MarginCLIError.notFound("Notebook '\(key)' was not found or is ambiguous.")
        }
        return row.owner
    }

    private static func emit(_ version: NotebookVersionInfo, title: String, fmt: MarginCLIFormatter) throws {
        try fmt.emitObject(version, quietId: version.id, title: title,
                           fields: [("ID", version.id), ("Notebook", version.title), ("Owner", version.owner.id),
                                    ("Digest", version.digest), ("Records", String(version.recordCount)), ("Assets", String(version.assetCount))])
    }

    private static func validate(_ cmd: MarginCLIParsedCommand, action: String) throws {
        var values: Set<String> = ["db", "database", "sock", "socket", "format", "doc", "document", "d", "studyset", "studyset-id", "s"]
        var switches: Set<String> = ["cli", "json", "jsonl", "yaml", "table", "quiet", "pretty", "compact", "no-color", "ansi", "force-color", "help", "version"]
        if action == "save" || action == "create" { values.insert("label") }
        if action == "restore" { values.insert("if-current") }
        if ["delete", "remove", "clear"].contains(action) { switches.insert("all") }
        for key in Set(cmd.flags.keys).union(cmd.boolFlags) {
            guard values.contains(key) || switches.contains(key) || (key.hasPrefix("no-") && switches.contains(String(key.dropFirst(3)))) else {
                throw MarginCLIError.usage("Unsupported option --\(key) for versions \(action).")
            }
            if values.contains(key), cmd.boolFlags.contains(key) || (cmd.flags[key]?.count ?? 0) > 1 {
                throw MarginCLIError.usage("--\(key) requires one value.")
            }
        }
    }
}
