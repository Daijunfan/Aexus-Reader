import Foundation
import CoreGraphics
import PDFKit
import MarginCore
import ReaderEngine
import MindMapEngine

// MARK: - CLI Commands: `library`, `doc`, `folder`, `study` (`studyset`), `excerpt`

public enum MarginCLICommandsDocAndExcerpt {

    // MARK: - 0. `aexus-margin library` (`lib`)

    public static func runLibrary(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        try runLibrary(cmd: cmd, db: db, mediaDir: db.mediaDirectoryURL, fmt: fmt)
    }

    public static func runLibrary(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        mediaDir: URL,
        fmt: MarginCLIFormatter
    ) throws {
        let sub = cmd.positional(1)?.lowercased() ?? "list"
        switch sub {
        case "stats", "summary", "overview":
            let allDocs = db.listDocuments(includeTrashed: true)
            let activeDocs = allDocs.filter { !$0.isTrashed }
            let trashedDocs = allDocs.filter(\.isTrashed)
            let allSets = db.listStudySets(includeTrashed: true)
            let activeSets = allSets.filter { !$0.isTrashed }
            let trashedSets = allSets.filter(\.isTrashed)
            let folders = db.listFolders()
            let activeStudySetIDs = Set(activeSets.map(\.id))
            let flashcards = db.listFlashcards().filter { activeStudySetIDs.contains($0.studySetID) }
            let now = Date()
            let dueCards = flashcards.filter { $0.dueAt <= now }.count
            let reviewLogs = db.listReviewLogs().count

            var nodeCount = 0
            var excerptCount = 0
            var annotationCount = 0
            var frameCount = 0
            var crossLinkCount = 0
            var tagSet = Set<String>()

            for d in activeDocs {
                for t in d.tags where !t.isEmpty { tagSet.insert(t) }
                // Document mode owns notes independently of a study set. Include
                // them once, rather than losing them from the library overview.
                let standaloneExcerpts = db.listDocumentExcerpts(documentID: d.id)
                excerptCount += standaloneExcerpts.count
                annotationCount += db.listDocumentAnnotations(documentID: d.id).count
                for excerpt in standaloneExcerpts {
                    for tag in excerpt.tags where !tag.isEmpty { tagSet.insert(tag) }
                }
            }
            for s in activeSets {
                for t in s.tags where !t.isEmpty { tagSet.insert(t) }
                let ns = db.listNodes(studySetID: s.id)
                let exs = db.listExcerpts(studySetID: s.id)
                nodeCount += ns.count
                excerptCount += exs.count
                annotationCount += db.listAnnotations(studySetID: s.id).count
                frameCount += db.listFrames(studySetID: s.id).count
                crossLinkCount += db.listCrossLinks(studySetID: s.id).count
                for n in ns { for t in n.tags where !t.isEmpty { tagSet.insert(t) } }
                for e in exs { for t in e.tags where !t.isEmpty { tagSet.insert(t) } }
            }
            for c in flashcards {
                for t in c.tags where !t.isEmpty { tagSet.insert(t) }
            }

            var fmtCounts: [String: Int] = ["pdf": 0, "epub": 0, "markdown": 0, "image": 0]
            var totalBytes: Int64 = 0
            for d in activeDocs {
                fmtCounts[d.format.rawValue, default: 0] += 1
                totalBytes += d.fileSize
            }
            let sortedTags = tagSet.sorted()
            let activeTheme = db.getSetting(forKey: "theme_preset") ?? ThemePreset.lightWhite.rawValue
            let activeStudySetID = db.getSetting(forKey: "active_studyset_id")
                .flatMap { activeStudySetIDs.contains($0) ? $0 : nil }

            struct LibraryStatsPayload: Codable, Sendable {
                let documentCount: Int
                let trashedDocumentCount: Int
                let studySetCount: Int
                let trashedStudySetCount: Int
                let folderCount: Int
                let tagCount: Int
                let uniqueTags: [String]
                let nodeCount: Int
                let excerptCount: Int
                let annotationCount: Int
                let frameCount: Int
                let crossLinkCount: Int
                let flashcardCount: Int
                let dueFlashcardCount: Int
                let reviewLogCount: Int
                let totalDocumentBytes: Int64
                let formatBreakdown: [String: Int]
                let activeTheme: String
                let activeStudySetID: String?
            }

            let payload = LibraryStatsPayload(
                documentCount: activeDocs.count,
                trashedDocumentCount: trashedDocs.count,
                studySetCount: activeSets.count,
                trashedStudySetCount: trashedSets.count,
                folderCount: folders.count,
                tagCount: sortedTags.count,
                uniqueTags: sortedTags,
                nodeCount: nodeCount,
                excerptCount: excerptCount,
                annotationCount: annotationCount,
                frameCount: frameCount,
                crossLinkCount: crossLinkCount,
                flashcardCount: flashcards.count,
                dueFlashcardCount: dueCards,
                reviewLogCount: reviewLogs,
                totalDocumentBytes: totalBytes,
                formatBreakdown: fmtCounts,
                activeTheme: activeTheme,
                activeStudySetID: activeStudySetID
            )
            try fmt.emitObject(
                payload,
                quietId: "\(activeDocs.count)",
                title: "Library Overview Statistics",
                fields: [
                    ("Documents", "\(activeDocs.count) active · \(trashedDocs.count) in Trash (\(formatBytes(totalBytes)))"),
                    ("StudySets", "\(activeSets.count) active · \(trashedSets.count) in Trash"),
                    ("Folders / Tags", "\(folders.count) folder(s) · \(sortedTags.count) #tag(s)"),
                    ("Knowledge Graph", "\(nodeCount) nodes · \(excerptCount) excerpts · \(frameCount) frames · \(crossLinkCount) links"),
                    ("Review Queue", "\(flashcards.count) cards (\(dueCards) due now) · \(reviewLogs) logs"),
                    ("Active Theme", activeTheme)
                ]
            )

        case "folders", "folder-list", "folder-tree":
            if let actionArg = cmd.positional(2)?.lowercased(),
               ["create", "add", "mkdir", "move", "mv", "rename", "delete", "rm"].contains(actionArg) {
                let shifted = shiftPositionalsForSubrouter(cmd: cmd, newPrimary: "folder", newSub: actionArg, dropCount: 3)
                try runFolder(cmd: shifted, db: db, fmt: fmt)
                return
            }
            let folders = db.listFolders()
            let activeDocs = db.listDocuments(includeTrashed: false)
            let activeSets = db.listStudySets(includeTrashed: false)
            struct FolderSummaryItem: Codable, Sendable {
                let id: String
                let name: String
                let parentID: String?
                let sortOrder: Int
                let documentCount: Int
                let studySetCount: Int
            }
            let items = folders.map { f in
                FolderSummaryItem(
                    id: f.id,
                    name: f.name,
                    parentID: f.parentID,
                    sortOrder: f.sortOrder,
                    documentCount: activeDocs.filter { $0.folderID == f.id }.count,
                    studySetCount: activeSets.filter { $0.folderID == f.id }.count
                )
            }
            let rows = items.map { it in
                [it.id, it.name, it.parentID ?? "root", "\(it.documentCount)", "\(it.studySetCount)"]
            }
            try fmt.emitList(
                items,
                quietIds: items.map(\.id),
                headers: ["ID", "FOLDER NAME", "PARENT", "DOCS", "STUDYSETS"],
                rows: rows,
                emptyMessage: "No folders in library.",
                footer: "Total: \(items.count) folder(s)."
            )

        case "tags", "tag-list":
            let activeDocs = db.listDocuments(includeTrashed: false)
            let activeSets = db.listStudySets(includeTrashed: false)
            let activeStudySetIDs = Set(activeSets.map(\.id))
            let flashcards = db.listFlashcards().filter { activeStudySetIDs.contains($0.studySetID) }
            struct TagAcc {
                var docs = 0
                var sets = 0
                var nodes = 0
                var excerpts = 0
                var cards = 0
            }
            var map: [String: TagAcc] = [:]
            for d in activeDocs {
                for t in Set(d.tags) where !t.isEmpty { map[t, default: TagAcc()].docs += 1 }
                for excerpt in db.listDocumentExcerpts(documentID: d.id) {
                    for tag in Set(excerpt.tags) where !tag.isEmpty {
                        map[tag, default: TagAcc()].excerpts += 1
                    }
                }
            }
            for s in activeSets {
                for t in Set(s.tags) where !t.isEmpty { map[t, default: TagAcc()].sets += 1 }
                for n in db.listNodes(studySetID: s.id) {
                    for t in Set(n.tags) where !t.isEmpty { map[t, default: TagAcc()].nodes += 1 }
                }
                for ex in db.listExcerpts(studySetID: s.id) {
                    for t in Set(ex.tags) where !t.isEmpty { map[t, default: TagAcc()].excerpts += 1 }
                }
            }
            for c in flashcards {
                for t in Set(c.tags) where !t.isEmpty { map[t, default: TagAcc()].cards += 1 }
            }
            struct TagSummaryItem: Codable, Sendable {
                let tag: String
                let documentCount: Int
                let studySetCount: Int
                let nodeCount: Int
                let excerptCount: Int
                let flashcardCount: Int
                let totalCount: Int
            }
            let items = map.map { k, v in
                TagSummaryItem(
                    tag: k,
                    documentCount: v.docs,
                    studySetCount: v.sets,
                    nodeCount: v.nodes,
                    excerptCount: v.excerpts,
                    flashcardCount: v.cards,
                    totalCount: v.docs + v.sets + v.nodes + v.excerpts + v.cards
                )
            }.sorted {
                if $0.totalCount != $1.totalCount { return $0.totalCount > $1.totalCount }
                return $0.tag < $1.tag
            }
            let rows = items.map { it in
                ["#\(it.tag)", "\(it.documentCount)", "\(it.studySetCount)", "\(it.nodeCount)", "\(it.excerptCount)", "\(it.totalCount)"]
            }
            try fmt.emitList(
                items,
                quietIds: items.map(\.tag),
                headers: ["TAG", "DOCS", "SETS", "NODES", "EXCERPTS", "TOTAL"],
                rows: rows,
                emptyMessage: "No #tags found in library.",
                footer: "Total: \(items.count) unique #tag(s)."
            )

        case "trash", "trash-list":
            let trashedDocs = db.listDocuments(includeTrashed: true).filter(\.isTrashed)
            let trashedSets = db.listStudySets(includeTrashed: true).filter(\.isTrashed)
            struct TrashPayload: Codable, Sendable {
                let trashedDocuments: [MarginDocument]
                let trashedStudySets: [StudySet]
                let totalTrashedCount: Int
            }
            let payload = TrashPayload(
                trashedDocuments: trashedDocs,
                trashedStudySets: trashedSets,
                totalTrashedCount: trashedDocs.count + trashedSets.count
            )
            var detailLines: [String] = []
            for d in trashedDocs { detailLines.append("  [DOC] \(d.id)  \(d.title) (\(d.format.rawValue.uppercased()))") }
            for s in trashedSets { detailLines.append("  [SET] \(s.id)  \(s.title) (\(s.documentIDs.count) docs)") }
            try fmt.emitObject(
                payload,
                quietId: "\(payload.totalTrashedCount)",
                title: "Trash Bin (\(payload.totalTrashedCount) item(s))",
                fields: [
                    ("Trashed Documents", "\(trashedDocs.count)"),
                    ("Trashed StudySets", "\(trashedSets.count)"),
                    ("Total", "\(payload.totalTrashedCount)")
                ],
                sections: detailLines.isEmpty ? [] : [("Items in Trash", detailLines.joined(separator: "\n"))]
            )

        case "empty-trash", "purge-trash", "clean-trash":
            let trashedDocs = db.listDocuments(includeTrashed: true).filter(\.isTrashed)
            let trashedSets = db.listStudySets(includeTrashed: true).filter(\.isTrashed)
            for s in trashedSets {
                try db.deleteStudySetPermanently(id: s.id)
            }
            for d in trashedDocs {
                try db.deleteDocumentPermanently(id: d.id)
            }
            let ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            struct EmptyTrashResult: Codable, Sendable {
                let purgedDocumentCount: Int
                let purgedStudySetCount: Int
                let purgedDocumentIDs: [String]
                let purgedStudySetIDs: [String]
                let ipcSynced: Bool
            }
            let res = EmptyTrashResult(
                purgedDocumentCount: trashedDocs.count,
                purgedStudySetCount: trashedSets.count,
                purgedDocumentIDs: trashedDocs.map(\.id),
                purgedStudySetIDs: trashedSets.map(\.id),
                ipcSynced: ipcSynced
            )
            try fmt.emitObject(
                res,
                quietId: "\(trashedDocs.count + trashedSets.count)",
                title: "Emptied Trash Bin",
                fields: [
                    ("Purged Documents", "\(res.purgedDocumentCount)"),
                    ("Purged StudySets", "\(res.purgedStudySetCount)"),
                    ("IPC Synced", "\(res.ipcSynced)")
                ]
            )

        case "restore-trash", "restore-all":
            let trashedDocs = db.listDocuments(includeTrashed: true).filter(\.isTrashed)
            let trashedSets = db.listStudySets(includeTrashed: true).filter(\.isTrashed)
            try db.inTransaction {
                for var d in trashedDocs {
                    d.isTrashed = false
                    try db.upsertDocument(d)
                }
                for var s in trashedSets {
                    s.isTrashed = false
                    try db.upsertStudySet(s)
                }
            }
            let ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            struct RestoreTrashResult: Codable, Sendable {
                let restoredDocumentCount: Int
                let restoredStudySetCount: Int
                let ipcSynced: Bool
            }
            let res = RestoreTrashResult(
                restoredDocumentCount: trashedDocs.count,
                restoredStudySetCount: trashedSets.count,
                ipcSynced: ipcSynced
            )
            try fmt.emitObject(
                res,
                quietId: "\(trashedDocs.count + trashedSets.count)",
                title: "Restored All Items from Trash",
                fields: [
                    ("Restored Documents", "\(res.restoredDocumentCount)"),
                    ("Restored StudySets", "\(res.restoredStudySetCount)"),
                    ("IPC Synced", "\(res.ipcSynced)")
                ]
            )

        case "studysets", "sets":
            let shifted = shiftPositionalsForSubrouter(cmd: cmd, newPrimary: "study", newSub: "list", dropCount: 2)
            try runStudySet(cmd: shifted, db: db, fmt: fmt)

        case "search", "find":
            try executeDocumentOrLibrarySearch(cmd: cmd, db: db, fmt: fmt, libraryWide: true)

        default:
            // Delegate all document subcommands (`list`, `import`, `info`, `cover`, `move`, `rename`, `tag`, `delete`, `restore`, `toc`, `page-text`, `render-page`, `ocr`, `smart-crop`, `bookmark`)
            let docCmd = MarginCLIParsedCommand(
                globals: cmd.globals,
                positionals: ["doc"] + Array(cmd.positionals.dropFirst()),
                flags: cmd.flags,
                boolFlags: cmd.boolFlags,
                env: cmd.env
            )
            try runDoc(cmd: docCmd, db: db, mediaDir: mediaDir, fmt: fmt)
        }
    }

    // MARK: - 2. `aexus-margin folder`

    public static func runFolder(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let sub = cmd.positional(1)?.lowercased() ?? "list"
        switch sub {
        case "create", "add", "mkdir":
            let name = cmd.flag("name", "title") ?? cmd.positional(2)
            guard let folderName = name, !folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin folder create --name <name> [--parent <folder-id|name>]")
            }
            let parentID = try resolveOptionalFolderID(raw: cmd.flag("parent", "parent-id"), in: db)
            let existing = db.listFolders()
            let folder = CategoryFolder(
                name: folderName.trimmingCharacters(in: .whitespacesAndNewlines),
                parentID: parentID,
                iconName: cmd.flag("icon") ?? "folder",
                sortOrder: cmd.intFlag("order") ?? existing.count
            )
            try db.upsertFolder(folder)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                folder,
                quietId: folder.id,
                title: "Created Folder",
                fields: [
                    ("ID", folder.id),
                    ("Name", folder.name),
                    ("Parent", folder.parentID ?? "root")
                ]
            )

        case "list", "ls":
            let folders = db.listFolders()
            let asTree = cmd.hasFlag("tree")
            if asTree {
                var childrenMap: [String?: [CategoryFolder]] = [:]
                let ids = Set(folders.map(\.id))
                for f in folders {
                    let pid = (f.parentID != nil && ids.contains(f.parentID!)) ? f.parentID : nil
                    childrenMap[pid, default: []].append(f)
                }
                var rows: [[String]] = []
                func walk(_ pid: String?, depth: Int) {
                    for f in childrenMap[pid] ?? [] {
                        let prefix = depth == 0 ? "📁 " : String(repeating: "  ", count: depth) + "└─ 📁 "
                        rows.append([f.id, "\(prefix)\(f.name)", "\(f.sortOrder)"])
                        walk(f.id, depth: depth + 1)
                    }
                }
                walk(nil, depth: 0)
                try fmt.emitList(folders, quietIds: folders.map(\.id), headers: ["ID", "FOLDER TREE", "ORDER"], rows: rows, emptyMessage: "No folders created.")
            } else {
                let rows = folders.map { [$0.id, $0.name, $0.parentID ?? "root", "\($0.sortOrder)"] }
                try fmt.emitList(folders, quietIds: folders.map(\.id), headers: ["ID", "NAME", "PARENT", "ORDER"], rows: rows, emptyMessage: "No folders created.")
            }

        case "rename", "set-title":
            let id = try cmd.requireID(at: 2, flags: ["folder", "id"], label: "folder-id")
            guard var folder = resolveFolder(idOrName: id, in: db) else {
                throw MarginCLIError.notFound("Folder '\(id)' not found.")
            }
            guard let newName = (cmd.flag("name", "title") ?? cmd.positional(3))?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !newName.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin folder rename <folder-id> --name <new-name>")
            }
            folder.name = newName
            try db.upsertFolder(folder)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(folder, quietId: folder.id, title: "Renamed Folder", fields: [("ID", folder.id), ("Name", folder.name)])

        case "move", "mv":
            let itemID = try cmd.requireID(at: 2, flags: ["item", "id"], label: "item-id")
            let rawDest = cmd.flag("to", "folder", "dest") ?? cmd.positional(3) ?? "root"
            let targetFolderID = try resolveOptionalFolderID(raw: rawDest, in: db)
            let typeHint: String
            switch (cmd.flag("type") ?? "auto").lowercased() {
            case "auto": typeHint = "auto"
            case "doc", "document": typeHint = "document"
            case "studyset", "study-set", "study": typeHint = "studyset"
            case "folder": typeHint = "folder"
            default: throw MarginCLIError.invalidInput("--type must be auto, doc, studyset, or folder.")
            }
            struct MoveTarget {
                let id: String
                let kind: String
                let title: String
            }
            var candidates = db.listDocuments(includeTrashed: true).map {
                MoveTarget(id: $0.id, kind: "document", title: $0.title)
            }
            candidates += db.listStudySets(includeTrashed: true).map {
                MoveTarget(id: $0.id, kind: "studyset", title: $0.title)
            }
            let folders = db.listFolders()
            candidates += folders.map { MoveTarget(id: $0.id, kind: "folder", title: $0.name) }
            if typeHint != "auto" { candidates.removeAll { $0.kind != typeHint } }
            guard let selected = uniqueRecord(matching: itemID, in: candidates, id: { $0.id }, name: { $0.title }) else {
                throw MarginCLIError.notFound("Item '\(itemID)' not found or ambiguous. Use its complete ID or an explicit --type.")
            }
            switch selected.kind {
            case "document":
                guard var doc = db.getDocument(id: selected.id) else { throw MarginCLIError.notFound("Document was removed.") }
                doc.folderID = targetFolderID
                try db.upsertDocument(doc)
            case "studyset":
                guard var studySet = db.getStudySet(id: selected.id) else { throw MarginCLIError.notFound("StudySet was removed.") }
                studySet.folderID = targetFolderID
                try db.upsertStudySet(studySet)
            default:
                guard var folder = folders.first(where: { $0.id == selected.id }) else { throw MarginCLIError.notFound("Folder was removed.") }
                let parents = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.parentID) })
                var ancestorID = targetFolderID
                var visited = Set<String>()
                while let ancestor = ancestorID {
                    guard ancestor != folder.id, visited.insert(ancestor).inserted else {
                        throw MarginCLIError.invalidInput("Cannot move a folder into itself, a descendant, or an existing folder cycle.")
                    }
                    ancestorID = parents[ancestor] ?? nil
                }
                folder.parentID = targetFolderID
                try db.upsertFolder(folder)
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            struct MoveResult: Codable {
                let itemID: String
                let itemKind: String
                let title: String
                let targetFolderID: String?
            }
            let result = MoveResult(itemID: selected.id, itemKind: selected.kind, title: selected.title, targetFolderID: targetFolderID)
            try fmt.emitObject(result, quietId: selected.id, title: "Moved Library Item",
                               fields: [("ID", selected.id), ("Kind", selected.kind), ("Title", selected.title), ("Folder", targetFolderID ?? "root")])

        case "delete", "rm":
            let id = try cmd.requireID(at: 2, flags: ["folder", "id"], label: "folder-id")
            guard let f = resolveFolder(idOrName: id, in: db) else {
                throw MarginCLIError.notFound("Folder '\(id)' not found.")
            }
            try db.inTransaction {
                for var d in db.listDocuments(includeTrashed: true) where d.folderID == f.id {
                    d.folderID = f.parentID
                    try db.upsertDocument(d)
                }
                for var s in db.listStudySets(includeTrashed: true) where s.folderID == f.id {
                    s.folderID = f.parentID
                    try db.upsertStudySet(s)
                }
                for var child in db.listFolders() where child.parentID == f.id {
                    child.parentID = f.parentID
                    try db.upsertFolder(child)
                }
                try db.deleteFolder(id: f.id)
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            struct DeleteFolderResult: Codable { let id: String; let name: String; let deleted: Bool }
            try fmt.emitObject(
                DeleteFolderResult(id: f.id, name: f.name, deleted: true),
                quietId: f.id,
                title: "Deleted Folder",
                fields: [("ID", f.id), ("Name", f.name)]
            )

        default:
            throw MarginCLIError.usage("Unknown 'folder' subcommand '\(sub)'. Expected: create | list | rename | move | delete")
        }
    }

    // MARK: - 3. `aexus-margin study` (`studyset`, `studysets`, `ss`)

    public static func runStudy(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        try runStudySet(cmd: cmd, db: db, fmt: fmt)
    }

    public static func runStudySet(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter
    ) throws {
        let sub = cmd.positional(1)?.lowercased() ?? "list"
        switch sub {
        case "merge", "clone", "duplicate":
            let cloning = sub != "merge"
            var sourceTokens = Array(cmd.positionals.dropFirst(2))
            sourceTokens.append(contentsOf: cmd.csvFlags("studyset", "studyset-id", "studysets", "sources"))
            let scopeFlags = ["studyset", "studyset-id", "studysets", "sources"]
            guard !scopeFlags.contains(where: { cmd.boolFlags.contains($0) }) else {
                throw MarginCLIError.usage("StudySet source flags require explicit IDs.")
            }
            guard cloning ? sourceTokens.count == 1 : sourceTokens.count >= 2 else {
                throw MarginCLIError.usage(cloning
                    ? "Usage: aexus-margin study clone <studyset-id> [--title <name>]"
                    : "Usage: aexus-margin study merge <studyset-id> <studyset-id>... [--title <name>]")
            }
            var sourceIDs: [String] = []
            for token in sourceTokens {
                guard let source = resolveStudySet(idOrPrefix: token, in: db), !source.isTrashed else {
                    throw MarginCLIError.notFound("StudySet '\(token)' not found or ambiguous. Use its complete ID.")
                }
                if !sourceIDs.contains(source.id) { sourceIDs.append(source.id) }
            }
            guard cloning || sourceIDs.count >= 2 else {
                throw MarginCLIError.invalidInput("Merging requires at least two different StudySets. Use study clone for one source.")
            }
            let result = try MarginStudySetMergeService.merge(
                sourceStudySetIDs: sourceIDs, title: cmd.flag("title", "name"), in: db)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                result, quietId: result.studySet.id, title: cloning ? "Cloned StudySet" : "Merged StudySets",
                fields: [("ID", result.studySet.id), ("Title", result.studySet.title),
                         ("Sources", "\(result.sourceStudySetIDs.count)"), ("Nodes", "\(result.nodeCount)"),
                         ("Excerpts", "\(result.excerptCount)"), ("Annotations", "\(result.annotationCount)"),
                         ("Review Cards", "\(result.flashcardCount)"), ("Review Logs", "\(result.reviewLogCount)"),
                         ("Omitted Invalid References", "\(result.omittedInvalidReferenceCount)")])

        case "create", "new":
            let title = cmd.flag("title", "name") ?? cmd.positional(2)
            guard let ssTitle = title, !ssTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin study create --title <title> [--doc <id1,id2>] [--layout treeRight|framework|treeDown|radial|freeform]")
            }
            let rawDocIDs = cmd.csvFlags("doc", "docs", "document")
            let resolvedDocIDs = try rawDocIDs.map { raw -> String in
                guard let d = resolveDocument(idOrPrefix: raw, in: db), !d.isTrashed else {
                    throw MarginCLIError.notFound("Document '\(raw)' not found.")
                }
                return d.id
            }
            let layoutRaw = cmd.flag("layout", "style", "mindmap-style") ?? MindMapLayoutStyle.treeRight.rawValue
            guard let layout = MarginCLISyncBridge.parseLayoutStyle(layoutRaw) else {
                throw MarginCLIError.invalidInput("Invalid layout '\(layoutRaw)'. Valid: \(MindMapLayoutStyle.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            let splitOri: SplitOrientation = try {
                guard let rawOri = cmd.flag("orientation", "split") else { return .leftMapRightDoc }
                guard let parsed = MarginCLISyncBridge.parseSplitOrientation(rawOri) else {
                    throw MarginCLIError.invalidInput("Invalid split orientation '\(rawOri)'.")
                }
                return parsed
            }()
            let viewMode: StudyViewMode = try {
                guard let rawVM = cmd.flag("view-mode", "mode") else { return .splitDocAndMindMap }
                guard let parsed = MarginCLISyncBridge.parseViewMode(rawVM) else {
                    throw MarginCLIError.invalidInput("Invalid view mode '\(rawVM)'.")
                }
                return parsed
            }()
            let splitRatio = cmd.doubleFlag("ratio") ?? 0.54
            let folderID = try resolveOptionalFolderID(raw: cmd.flag("folder", "folder-id"), in: db)

            let ss = StudySet(
                title: ssTitle,
                documentIDs: resolvedDocIDs,
                activeDocumentID: resolvedDocIDs.first,
                layoutStyle: layout,
                splitOrientation: splitOri,
                splitRatio: splitRatio,
                viewMode: viewMode,
                folderID: folderID,
                tags: normalizeTags(cmd.csvFlags("tags", "tag"))
            )
            let rootNode = MindMapNode(
                studySetID: ss.id,
                parentID: nil,
                title: ssTitle,
                bodyText: cmd.flag("root-body") ?? "核心知识框架根节点",
                documentID: resolvedDocIDs.first,
                pageIndex: 0,
                colorIndex: cmd.intFlag("color") ?? 7,
                x: 80,
                y: 220,
                width: 248,
                height: 86,
                sortOrder: 0
            )
            try db.inTransaction {
                if !ss.tags.isEmpty { try MarginLibraryCategoryCatalog.register(ss.tags, in: db) }
                try db.upsertStudySet(ss)
                if !cmd.hasFlag("empty-map") {
                    try db.upsertNode(rootNode)
                }
                if cmd.hasFlag("open") || db.getSetting(forKey: "active_studyset_id") == nil {
                    db.setSetting(ss.id, forKey: "active_studyset_id")
                }
            }
            if cmd.hasFlag("open") {
                _ = MarginCLISyncBridge.sendIfSocketOnline(IPCRequest(action: .openStudySet, studySetID: ss.id), cmd: cmd)
            } else {
                MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            }
            try fmt.emitObject(
                ss,
                quietId: ss.id,
                title: "Created StudySet",
                fields: [
                    ("ID", ss.id),
                    ("Title", ss.title),
                    ("Documents", "\(ss.documentIDs.count)"),
                    ("Layout", ss.layoutStyle.rawValue),
                    ("Split", "\(ss.splitOrientation.rawValue) @ \(Int(round(ss.splitRatio * 100)))%"),
                    ("Root Node", cmd.hasFlag("empty-map") ? "—" : rootNode.id)
                ]
            )

        case "list", "ls":
            let includeTrash = cmd.hasFlag("trash", "all")
            var sets = db.listStudySets(includeTrashed: includeTrash)
            if cmd.hasFlag("trash") { sets = sets.filter(\.isTrashed) }
            if let rawFolder = cmd.flag("folder", "folder-id") {
                if ["root", "none", "uncategorized"].contains(rawFolder.lowercased()) {
                    sets = sets.filter { $0.folderID == nil }
                } else if let fid = try resolveOptionalFolderID(raw: rawFolder, in: db) {
                    sets = sets.filter { $0.folderID == fid }
                }
            }
            if let rawTag = cmd.flag("tag") {
                let cleanTag = rawTag.hasPrefix("#") ? String(rawTag.dropFirst()) : rawTag
                sets = sets.filter { $0.tags.contains(cleanTag) }
            }
            if let q = cmd.flag("search", "q", "query")?.lowercased(), !q.isEmpty {
                sets = sets.filter { $0.title.lowercased().contains(q) || $0.tags.contains(where: { $0.lowercased().contains(q) }) }
            }

            let rows = sets.map { s -> [String] in
                let nodeCount = db.listNodes(studySetID: s.id).count
                let cardCount = db.listFlashcards(studySetID: s.id).count
                return [s.id, s.title + (s.isTrashed ? " [TRASH]" : ""), "\(s.documentIDs.count)", "\(nodeCount)", "\(cardCount)", s.layoutStyle.rawValue]
            }
            try fmt.emitList(
                sets,
                quietIds: sets.map(\.id),
                headers: ["ID", "TITLE", "DOCS", "NODES", "CARDS", "LAYOUT"],
                rows: rows,
                emptyMessage: "No StudySets found.",
                footer: "Total: \(sets.count) StudySet(s)."
            )

        case "open", "activate", "select":
            let id = try cmd.requireID(at: 2, flags: ["studyset", "id"], label: "studyset-id")
            guard var ss = resolveStudySet(idOrPrefix: id, in: db), !ss.isTrashed else {
                throw MarginCLIError.notFound("StudySet '\(id)' not found.")
            }
            if let rawDoc = cmd.flag("doc", "document", "d") {
                guard let doc = resolveDocument(idOrPrefix: rawDoc, in: db), !doc.isTrashed else {
                    throw MarginCLIError.notFound("Document '\(rawDoc)' not found.")
                }
                if !ss.documentIDs.contains(doc.id) {
                    ss.documentIDs.append(doc.id)
                }
                ss.activeDocumentID = doc.id
            }
            try db.inTransaction {
                try db.upsertStudySet(ss)
                db.setSetting(ss.id, forKey: "active_studyset_id")
                db.setSetting(WorkspaceMode.studySets.rawValue, forKey: "workspace_mode")
            }
            let (ipcSynced, liveResp) = MarginCLISyncBridge.sendIfSocketOnline(
                IPCRequest(action: .openStudySet, studySetID: ss.id),
                cmd: cmd
            )
            let themeRaw = liveResp?.activeTheme ?? db.getSetting(forKey: "theme_preset") ?? ThemePreset.lightWhite.rawValue

            struct StudyOpenResult: Codable, Sendable {
                let studySet: StudySet
                let activeDocumentID: String?
                let viewMode: String
                let splitOrientation: String
                let splitRatio: Double
                let theme: String
                let ipcSynced: Bool
            }
            let payload = StudyOpenResult(
                studySet: ss,
                activeDocumentID: ss.activeDocumentID ?? ss.documentIDs.first,
                viewMode: ss.viewMode.rawValue,
                splitOrientation: ss.splitOrientation.rawValue,
                splitRatio: ss.splitRatio,
                theme: themeRaw,
                ipcSynced: ipcSynced
            )
            try fmt.emitObject(
                payload,
                quietId: ss.id,
                title: ipcSynced ? "Opened StudySet — \(ss.title)" : "Selected Stored StudySet — \(ss.title)",
                fields: [
                    ("StudySet ID", ss.id),
                    ("Title", ss.title),
                    ("View Mode", ss.viewMode.rawValue),
                    ("Split", "\(ss.splitOrientation.rawValue) @ \(Int(round(ss.splitRatio * 100)))%"),
                    ("Active Doc", payload.activeDocumentID ?? "—"),
                    ("Theme", themeRaw),
                    ("IPC Synced", "\(ipcSynced)")
                ]
            )

        case "layout", "split", "view":
            // Positional 2 might be either a StudySet ID/prefix OR a layout/orientation/view-mode keyword
            let pos2 = cmd.positional(2)
            var explicitSSID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            var positionalToken: String? = nil

            if let pos2, !pos2.isEmpty {
                if explicitSSID == nil,
                   MarginCLISyncBridge.parseSplitOrientation(pos2) == nil,
                   MarginCLISyncBridge.parseViewMode(pos2) == nil,
                   MarginCLISyncBridge.parseLayoutStyle(pos2) == nil {
                    guard let matchedSS = resolveStudySet(idOrPrefix: pos2, in: db), !matchedSS.isTrashed else {
                        throw MarginCLIError.notFound("StudySet or layout preset '\(pos2)' not found.")
                    }
                    explicitSSID = matchedSS.id
                    positionalToken = cmd.positional(3)
                } else {
                    positionalToken = pos2
                }
            }

            let targetSSID = try resolveEffectiveActiveStudySetID(explicitID: explicitSSID, cmd: cmd, db: db)
            guard var ss = db.getStudySet(id: targetSSID), !ss.isTrashed else {
                throw MarginCLIError.notFound("Active StudySet '\(targetSSID)' not found.")
            }

            var newOrientation: SplitOrientation? = nil
            var newViewMode: StudyViewMode? = nil
            var newMindMapStyle: MindMapLayoutStyle? = nil

            if let tok = positionalToken {
                if let ori = MarginCLISyncBridge.parseSplitOrientation(tok) {
                    newOrientation = ori
                } else if let vm = MarginCLISyncBridge.parseViewMode(tok) {
                    newViewMode = vm
                } else if let ms = MarginCLISyncBridge.parseLayoutStyle(tok) {
                    newMindMapStyle = ms
                } else {
                    throw MarginCLIError.invalidInput("Unknown layout argument '\(tok)'.")
                }
            }

            if let rawOri = cmd.flag("orientation", "split", "ori", "dir") {
                guard let parsed = MarginCLISyncBridge.parseSplitOrientation(rawOri) else {
                    throw MarginCLIError.invalidInput("Invalid split orientation '\(rawOri)'. Valid: \(SplitOrientation.allCases.map(\.rawValue).joined(separator: " | "))")
                }
                newOrientation = parsed
            }
            if let rawVM = cmd.flag("view-mode", "mode") {
                guard let parsed = MarginCLISyncBridge.parseViewMode(rawVM) else {
                    throw MarginCLIError.invalidInput("Invalid view mode '\(rawVM)'. Valid: \(StudyViewMode.allCases.map(\.rawValue).joined(separator: " | "))")
                }
                newViewMode = parsed
            }
            if let rawMS = cmd.flag("mindmap-style", "style", "layout") {
                guard let parsed = MarginCLISyncBridge.parseLayoutStyle(rawMS) else {
                    throw MarginCLIError.invalidInput("Invalid MindMap style '\(rawMS)'. Valid: \(MindMapLayoutStyle.allCases.map(\.rawValue).joined(separator: " | "))")
                }
                newMindMapStyle = parsed
            }
            let newRatio: Double? = try {
                guard let r = cmd.doubleFlag("ratio") else { return nil }
                guard r.isFinite else { throw MarginCLIError.invalidInput("Invalid --ratio value.") }
                return min(0.85, max(0.15, r))
            }()

            guard newViewMode != .reviewMode else {
                throw MarginCLIError.usage("Review is an independent route; use ui open-review <deck-id> instead of persisting a study layout.")
            }
            let didMutate = (newOrientation != nil || newViewMode != nil || newMindMapStyle != nil || newRatio != nil)
            var repositionedNodeCount = 0
            var ipcSynced = false

            if didMutate {
                if let newOrientation { ss.splitOrientation = newOrientation }
                if let newViewMode { ss.viewMode = newViewMode }
                if let newRatio { ss.splitRatio = newRatio }
                if let newMindMapStyle {
                    ss.layoutStyle = newMindMapStyle
                    let existingNodes = db.listNodes(studySetID: ss.id)
                    let positioned = MindMapEngineServices.computeLayout(style: newMindMapStyle, nodes: existingNodes)
                    repositionedNodeCount = positioned.count
                    try db.inTransaction {
                        try db.upsertStudySet(ss)
                        for n in positioned { try db.upsertNode(n) }
                    }
                } else {
                    try db.upsertStudySet(ss)
                }

                if newOrientation != nil || newRatio != nil || newViewMode != nil {
                    let (synced, _) = MarginCLISyncBridge.sendIfSocketOnline(
                        IPCRequest(
                            action: .setSplitOrientation,
                            studySetID: ss.id,
                            viewMode: newViewMode,
                            splitOrientation: newOrientation,
                            splitRatio: newRatio
                        ),
                        cmd: cmd
                    )
                    ipcSynced = synced
                }
                if newMindMapStyle != nil {
                    ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd) || ipcSynced
                }
            }

            struct StudyLayoutPayload: Codable, Sendable {
                let studySetID: String
                let studySetTitle: String
                let viewMode: String
                let splitOrientation: String
                let splitRatio: Double
                let mindMapStyle: String
                let mutated: Bool
                let repositionedNodeCount: Int
                let ipcSynced: Bool
            }
            let payload = StudyLayoutPayload(
                studySetID: ss.id,
                studySetTitle: ss.title,
                viewMode: ss.viewMode.rawValue,
                splitOrientation: ss.splitOrientation.rawValue,
                splitRatio: ss.splitRatio,
                mindMapStyle: ss.layoutStyle.rawValue,
                mutated: didMutate,
                repositionedNodeCount: repositionedNodeCount,
                ipcSynced: ipcSynced
            )
            try fmt.emitObject(
                payload,
                quietId: ss.id,
                title: didMutate ? "Updated StudySet Layout — \(ss.title)" : "StudySet Layout — \(ss.title)",
                fields: [
                    ("StudySet ID", ss.id),
                    ("View Mode", "\(ss.viewMode.rawValue) (\(ss.viewMode.displayTitle))"),
                    ("Split Orientation", "\(ss.splitOrientation.rawValue) @ \(Int(round(ss.splitRatio * 100)))%"),
                    ("MindMap Style", "\(ss.layoutStyle.rawValue) (\(ss.layoutStyle.displayTitle))"),
                    ("IPC Synced", "\(ipcSynced)")
                ]
            )

        case "theme", "set-theme", "appearance":
            let rawTheme = cmd.flag("theme", "preset") ?? cmd.positional(2)
            let preset: ThemePreset
            var mutated = false
            var ipcSynced = false

            if let rawTheme, !rawTheme.isEmpty {
                guard let parsed = MarginCLISyncBridge.parseThemePreset(rawTheme) else {
                    throw MarginCLIError.invalidInput("Invalid theme '\(rawTheme)'. Valid: \(ThemePreset.allCases.map(\.rawValue).joined(separator: " | "))")
                }
                preset = parsed
                mutated = true
                db.setSetting(preset.rawValue, forKey: "theme_preset")
                db.postDarwinChangedNotification()
                let (synced, _) = MarginCLISyncBridge.sendIfSocketOnline(IPCRequest(action: .setTheme, theme: preset), cmd: cmd)
                ipcSynced = synced
            } else {
                let saved = db.getSetting(forKey: "theme_preset") ?? ThemePreset.lightWhite.rawValue
                preset = MarginCLISyncBridge.parseThemePreset(saved) ?? .lightWhite
            }

            let palette = MarginTokens.palette(for: preset)
            let paper = PDFThemeFilterPipeline.paperBackgroundRGBA(for: preset)
            struct StudyThemePayload: Codable, Sendable {
                let preset: String
                let displayTitle: String
                let mn4ShortTitle: String
                let isDark: Bool
                let paperBackgroundHex: String
                let mindMapBackgroundHex: String
                let sidebarBackgroundHex: String
                let toolbarBackgroundHex: String
                let mutated: Bool
                let ipcSynced: Bool
            }
            let payload = StudyThemePayload(
                preset: preset.rawValue,
                displayTitle: preset.displayTitle,
                mn4ShortTitle: preset.mn4ShortTitle,
                isDark: palette.isDark,
                paperBackgroundHex: paper.hexString,
                mindMapBackgroundHex: palette.mindMapBackground.hexString,
                sidebarBackgroundHex: palette.sidebarBackground.hexString,
                toolbarBackgroundHex: palette.toolbarBackground.hexString,
                mutated: mutated,
                ipcSynced: ipcSynced
            )
            try fmt.emitObject(
                payload,
                quietId: preset.rawValue,
                title: mutated ? "Switched Theme — \(preset.displayTitle)" : "Current Theme — \(preset.displayTitle)",
                fields: [
                    ("Preset", "\(preset.rawValue) (\(preset.displayTitle) / \(preset.mn4ShortTitle))"),
                    ("Dark Mode", "\(palette.isDark)"),
                    ("Paper / Canvas", "\(payload.paperBackgroundHex) / \(payload.mindMapBackgroundHex)"),
                    ("Sidebar / Toolbar", "\(payload.sidebarBackgroundHex) / \(payload.toolbarBackgroundHex)"),
                    ("IPC Synced", "\(ipcSynced)")
                ]
            )

        case "state", "status", "workspace":
            guard !cmd.hasFlag("mode", "view-mode", "orientation", "ratio") else {
                throw MarginCLIError.usage("study state is read-only. Use study layout <id> --mode/--orientation/--ratio to change a layout.")
            }
            let explicitSS: String? = try {
                if let flagID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db) { return flagID }
                guard let rawID = cmd.positional(2) else { return nil }
                guard let studySet = resolveStudySet(idOrPrefix: rawID, in: db), !studySet.isTrashed else {
                    throw MarginCLIError.notFound("StudySet '\(rawID)' not found.")
                }
                return studySet.id
            }()
            let (guiOnline, liveResp) = MarginCLISyncBridge.sendIfSocketOnline(IPCRequest(action: .status), cmd: cmd, timeoutMs: 400)
            let liveStudySetID: String? = {
                guard let response = liveResp, response.ok,
                      case .studySet(let id)? = response.activeRoute else { return nil }
                return id
            }()
            let candidateID = explicitSS ?? liveStudySetID
            let activeSS = candidateID.flatMap { db.getStudySet(id: $0) }.flatMap { $0.isTrashed ? nil : $0 }
            let scopeMatchesLive = explicitSS == nil || explicitSS == liveStudySetID
            let mountedIDs = activeSS?.documentIDs ?? (scopeMatchesLive ? liveResp?.openReaderDocumentIDs : nil) ?? []
            let mountedDocs = mountedIDs.compactMap { db.getDocument(id: $0) }.filter { !$0.isTrashed }
            let liveDocumentID = scopeMatchesLive ? liveResp?.activeDocumentID : nil
            let activeDocID = liveDocumentID ?? activeSS?.activeDocumentID ?? mountedDocs.first?.id
            let activeDoc = activeDocID.flatMap { db.getDocument(id: $0) }
            let activePageIdx = (liveDocumentID == activeDocID ? liveResp?.activePageIndex : nil) ?? activeDoc?.currentPage ?? 0
            let themeRaw = liveResp?.activeTheme ?? db.getSetting(forKey: "theme_preset") ?? ThemePreset.lightWhite.rawValue
            let themePreset = MarginCLISyncBridge.parseThemePreset(themeRaw) ?? .lightWhite
            let wsMode = liveResp?.activeWorkspaceMode ?? "unknown"

            let ssID = activeSS?.id
            let readerDocumentID: String? = {
                guard explicitSS == nil, case .documentReader(let id)? = liveResp?.activeRoute else { return nil }
                return id
            }()
            let reviewDeckID: String? = {
                guard explicitSS == nil, case .reviewDeck(let id)? = liveResp?.activeRoute else { return nil }
                return id
            }()
            let nodes = ssID.map { db.listNodes(studySetID: $0) } ?? []
            let excerpts = ssID.map { db.listExcerpts(studySetID: $0) }
                ?? readerDocumentID.map { db.listDocumentExcerpts(documentID: $0) } ?? []
            let annotations = ssID.map { db.listAnnotations(studySetID: $0) }
                ?? readerDocumentID.map { db.listDocumentAnnotations(documentID: $0) } ?? []
            let frames = ssID.map { db.listFrames(studySetID: $0) } ?? []
            let links = ssID.map { db.listCrossLinks(studySetID: $0) } ?? []
            let cards = (ssID ?? reviewDeckID).map { db.listFlashcards(studySetID: $0) } ?? []
            let now = Date()
            let dueCards = cards.filter { $0.dueAt <= now }.count

            let focusedNodeID = (scopeMatchesLive && ssID != nil ? liveResp?.focusedNodeID : nil)
                ?? ssID.flatMap { db.getSetting(forKey: "focused_node_\($0)") }
            let focusedBranchID = ssID.flatMap { db.getSetting(forKey: "focused_branch_\($0)") }
            let childMapOwnerID = ssID.flatMap { db.getSetting(forKey: "active_child_map_\($0)") }

            struct StudyStateCounts: Codable, Sendable {
                let mountedDocumentCount: Int
                let nodeCount: Int
                let excerptCount: Int
                let annotationCount: Int
                let frameCount: Int
                let crossLinkCount: Int
                let flashcardCount: Int
                let dueFlashcardCount: Int
            }
            struct StudyWorkspaceStatePayload: Codable, Sendable {
                let activeRoute: ActiveWorkspaceRoute?
                let activeReviewDeckID: String?
                let isMindMapVisible: Bool?
                let openReaderDocumentIDs: [String]?
                let activeStudySet: StudySet?
                let workspaceMode: String
                let theme: String
                let themeDisplayTitle: String
                let viewMode: String?
                let splitOrientation: String?
                let splitRatio: Double?
                let mindMapLayoutStyle: String?
                let mountedDocuments: [MarginDocument]
                let activeDocumentID: String?
                let activePageIndex: Int
                let focusedNodeID: String?
                let focusedBranchNodeID: String?
                let activeChildMindMapOwnerID: String?
                let counts: StudyStateCounts
                let guiOnline: Bool
                let guiPID: Int32
            }

            let statePayload = StudyWorkspaceStatePayload(
                activeRoute: liveResp?.activeRoute,
                activeReviewDeckID: liveResp?.activeReviewDeckID,
                isMindMapVisible: liveResp?.isMindMapVisible,
                openReaderDocumentIDs: liveResp?.openReaderDocumentIDs,
                activeStudySet: activeSS,
                workspaceMode: wsMode,
                theme: themePreset.rawValue,
                themeDisplayTitle: themePreset.displayTitle,
                viewMode: activeSS?.viewMode.rawValue,
                splitOrientation: activeSS?.splitOrientation.rawValue,
                splitRatio: activeSS?.splitRatio,
                mindMapLayoutStyle: activeSS?.layoutStyle.rawValue,
                mountedDocuments: mountedDocs,
                activeDocumentID: activeDocID,
                activePageIndex: activePageIdx,
                focusedNodeID: focusedNodeID,
                focusedBranchNodeID: focusedBranchID,
                activeChildMindMapOwnerID: childMapOwnerID,
                counts: StudyStateCounts(
                    mountedDocumentCount: mountedDocs.count,
                    nodeCount: nodes.count,
                    excerptCount: excerpts.count,
                    annotationCount: annotations.count,
                    frameCount: frames.count,
                    crossLinkCount: links.count,
                    flashcardCount: cards.count,
                    dueFlashcardCount: dueCards
                ),
                guiOnline: guiOnline,
                guiPID: liveResp?.pid ?? 0
            )
            try fmt.emitObject(
                statePayload,
                quietId: activeSS?.id ?? "",
                title: explicitSS != nil ? "StudySet Stored State" : "Workspace State",
                fields: [
                    ("Active Route", (liveResp?.activeRoute).map { String(describing: $0) } ?? "unknown"),
                    ("MindMap Visible", (liveResp?.isMindMapVisible).map { "\($0)" } ?? "unknown"),
                    ("Review Deck", liveResp?.activeReviewDeckID ?? "—"),
                    (explicitSS != nil ? "Requested StudySet" : "Active StudySet", activeSS.map { "\($0.title) (\($0.id))" } ?? "—"),
                    ("Theme", "\(themePreset.rawValue) (\(themePreset.displayTitle))"),
                    ("View / Split", activeSS.map { "\($0.viewMode.rawValue) · \($0.splitOrientation.rawValue) @ \(Int(round($0.splitRatio * 100)))%" } ?? "—"),
                    ("MindMap Layout", activeSS?.layoutStyle.rawValue ?? "—"),
                    ("Active Document", activeDoc.map { "\($0.title) · P.\(activePageIdx + 1)" } ?? "—"),
                    ("Focused Node", focusedNodeID ?? "—"),
                    ("Entities", "\(nodes.count) nodes · \(excerpts.count) excerpts · \(frames.count) frames · \(links.count) links · \(cards.count) cards (\(dueCards) due)"),
                    ("GUI Runtime", guiOnline ? "ONLINE (PID \(liveResp?.pid ?? 0))" : "OFFLINE (SQLite state)")
                ]
            )

        case "info", "get", "show":
            let id = try cmd.requireID(at: 2, flags: ["studyset", "id"], label: "studyset-id")
            guard let ss = resolveStudySet(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("StudySet '\(id)' not found.")
            }
            let nodes = db.listNodes(studySetID: ss.id)
            let excerpts = db.listExcerpts(studySetID: ss.id)
            let frames = db.listFrames(studySetID: ss.id)
            let links = db.listCrossLinks(studySetID: ss.id)
            let cards = db.listFlashcards(studySetID: ss.id)

            struct StudySetDetail: Codable {
                let studySet: StudySet
                let nodeCount: Int
                let excerptCount: Int
                let frameCount: Int
                let crossLinkCount: Int
                let flashcardCount: Int
            }
            let detail = StudySetDetail(
                studySet: ss,
                nodeCount: nodes.count,
                excerptCount: excerpts.count,
                frameCount: frames.count,
                crossLinkCount: links.count,
                flashcardCount: cards.count
            )
            try fmt.emitObject(
                detail,
                quietId: ss.id,
                title: "StudySet — \(ss.title)",
                fields: [
                    ("ID", ss.id),
                    ("Title", ss.title),
                    ("Mounted Docs", ss.documentIDs.isEmpty ? "0" : "\(ss.documentIDs.count) (\(ss.documentIDs.joined(separator: ", ")))"),
                    ("Active Doc", ss.activeDocumentID ?? "—"),
                    ("Layout", "\(ss.layoutStyle.rawValue) (\(ss.layoutStyle.displayTitle))"),
                    ("View Mode", "\(ss.viewMode.rawValue) (\(ss.viewMode.displayTitle))"),
                    ("Split", "\(ss.splitOrientation.rawValue) @ \(Int(round(ss.splitRatio * 100)))%"),
                    ("Nodes / Excerpts", "\(nodes.count) nodes · \(excerpts.count) excerpts"),
                    ("Frames / Links", "\(frames.count) frames · \(links.count) cross-links"),
                    ("Flashcards", "\(cards.count)")
                ]
            )

        case "rename", "set-title":
            let id = try cmd.requireID(at: 2, flags: ["studyset", "id"], label: "studyset-id")
            guard var ss = resolveStudySet(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("StudySet '\(id)' not found.")
            }
            let joinedRest = cmd.positionals.dropFirst(3).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let newTitle = (cmd.flag("title", "name", "to") ?? (!joinedRest.isEmpty ? joinedRest : nil))?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !newTitle.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin study rename <studyset-id> <new-title>")
            }
            let oldTitle = ss.title
            ss.title = newTitle
            try db.inTransaction {
                try db.upsertStudySet(ss)
                let nodes = db.listNodes(studySetID: ss.id)
                if var root = nodes.first(where: { $0.parentID == nil && $0.title == oldTitle }) {
                    root.title = newTitle
                    root.updatedAt = Date()
                    try db.upsertNode(root)
                }
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(ss, quietId: ss.id, title: "Renamed StudySet", fields: [("ID", ss.id), ("Old Title", oldTitle), ("New Title", ss.title)])

        case "tag", "tags", "tag-add", "tag-remove", "tag-set", "tag-clear":
            let id = try cmd.requireID(at: 2, flags: ["studyset", "id"], label: "studyset-id")
            guard var ss = resolveStudySet(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("StudySet '\(id)' not found.")
            }
            let oldTags = ss.tags
            ss.tags = try applyTagMutation(existing: oldTags, subcommand: sub, cmd: cmd)
            try db.inTransaction {
                try MarginLibraryCategoryCatalog.register(oldTags + ss.tags, in: db)
                try db.upsertStudySet(ss)
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(ss, quietId: ss.tags.joined(separator: ","), title: "StudySet Tags — \(ss.title)", fields: [("ID", ss.id), ("Tags", ss.tags.map { "#\($0)" }.joined(separator: " "))])

        case "move", "mv":
            let id = try cmd.requireID(at: 2, flags: ["studyset", "id"], label: "studyset-id")
            guard var ss = resolveStudySet(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("StudySet '\(id)' not found.")
            }
            guard let rawDest = cmd.flag("to", "folder", "folder-id", "dest") ?? cmd.positional(3) else {
                throw MarginCLIError.usage("Usage: aexus-margin study move <studyset-id> --to <folder-id|name|root>")
            }
            ss.folderID = try resolveOptionalFolderID(raw: rawDest, in: db)
            try db.upsertStudySet(ss)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(ss, quietId: ss.id, title: "Moved StudySet", fields: [("ID", ss.id), ("Title", ss.title), ("Folder", ss.folderID ?? "root")])

        case "attach-doc", "attach", "add-doc", "mount":
            let id = try cmd.requireID(at: 2, flags: ["studyset", "id"], label: "studyset-id")
            guard var ss = resolveStudySet(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("StudySet '\(id)' not found.")
            }
            var docTokens = cmd.csvFlags("doc", "docs", "document")
            if docTokens.isEmpty, let pos3 = cmd.positional(3) { docTokens.append(pos3) }
            guard !docTokens.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin study attach-doc <studyset-id> --doc <doc-id1,doc-id2>")
            }
            for tok in docTokens {
                guard let d = resolveDocument(idOrPrefix: tok, in: db), !d.isTrashed else {
                    throw MarginCLIError.notFound("Document '\(tok)' not found.")
                }
                if !ss.documentIDs.contains(d.id) {
                    ss.documentIDs.append(d.id)
                }
                if ss.activeDocumentID == nil || cmd.flag("active") == d.id {
                    ss.activeDocumentID = d.id
                }
            }
            try db.upsertStudySet(ss)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                ss,
                quietId: ss.id,
                title: "Attached Document(s) to StudySet",
                fields: [("StudySet ID", ss.id), ("Title", ss.title), ("Documents", ss.documentIDs.joined(separator: ", "))]
            )

        case "detach-doc", "detach", "remove-doc", "unmount":
            let id = try cmd.requireID(at: 2, flags: ["studyset", "id"], label: "studyset-id")
            guard var ss = resolveStudySet(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("StudySet '\(id)' not found.")
            }
            var docTokens = cmd.csvFlags("doc", "docs", "document")
            if docTokens.isEmpty, let pos3 = cmd.positional(3) { docTokens.append(pos3) }
            guard !docTokens.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin study detach-doc <studyset-id> --doc <doc-id>")
            }
            for tok in docTokens {
                let resolvedID = resolveDocument(idOrPrefix: tok, in: db)?.id
                    ?? uniqueRecord(matching: tok, in: ss.documentIDs, id: { $0 })
                guard let documentID = resolvedID, ss.documentIDs.contains(documentID) else {
                    throw MarginCLIError.notFound("Mounted document '\(tok)' not found or ambiguous. Use its complete ID.")
                }
                ss.documentIDs.removeAll { $0 == documentID }
                if ss.activeDocumentID == documentID { ss.activeDocumentID = ss.documentIDs.first }
            }
            try db.upsertStudySet(ss)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                ss,
                quietId: ss.id,
                title: "Detached Document(s) from StudySet",
                fields: [("StudySet ID", ss.id), ("Title", ss.title), ("Documents", ss.documentIDs.isEmpty ? "—" : ss.documentIDs.joined(separator: ", "))]
            )

        case "auto-add", "auto-add-to-mindmap":
            let sock = cmd.globals.sockPath.map(MarginCLIPaths.expand) ?? MarginCLIPaths.defaultSocketPath(env: cmd.env)
            let explicitSSFlag = cmd.flag("studyset", "studyset-id", "s", "id")
            let valueTokens: Set<String> = ["on", "off", "true", "false", "1", "0", "yes", "no", "toggle"]
            let targetSS: StudySet?
            let consumedPos2AsTarget: Bool
            if let explicitSSFlag {
                guard let found = resolveStudySet(idOrPrefix: explicitSSFlag, in: db), !found.isTrashed else {
                    throw MarginCLIError.notFound("StudySet '\(explicitSSFlag)' not found.")
                }
                targetSS = found
                consumedPos2AsTarget = false
            } else if let pos2 = cmd.positional(2), !valueTokens.contains(pos2.lowercased()) {
                guard let found = resolveStudySet(idOrPrefix: pos2, in: db), !found.isTrashed else {
                    throw MarginCLIError.notFound("StudySet '\(pos2)' not found.")
                }
                targetSS = found
                consumedPos2AsTarget = true
            } else {
                targetSS = nil
                consumedPos2AsTarget = false
            }
            let rawVal = (cmd.flag("value", "enable")
                ?? (consumedPos2AsTarget ? cmd.positional(3) : cmd.positional(2))
                ?? "toggle").lowercased()
            if targetSS == nil, let live = MarginCLILiveAppCommand.sendLiveCommand("study-auto-add", args: ["value": rawVal], socketPath: sock) {
                try MarginCLICommandsReviewExportUI.emitIPCResponse(live, socketPath: sock, fmt: fmt)
                return
            }
            guard var ss = targetSS else {
                throw MarginCLIError.usage("Usage: aexus-margin study auto-add [studyset-id] <on|off|toggle> [--studyset <id>]")
            }
            let nextVal: Bool
            switch rawVal {
            case "on", "true", "1", "yes": nextVal = true
            case "off", "false", "0", "no": nextVal = false
            case "toggle": nextVal = !ss.autoAddToMindMap
            default:
                throw MarginCLIError.invalidInput("Invalid auto-add value '\(rawVal)'. Expected: on | off | toggle.")
            }
            ss.autoAddToMindMap = nextVal
            try db.upsertStudySet(ss)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                ss,
                quietId: ss.id,
                title: "Updated StudySet Auto-Add to MindMap",
                fields: [("StudySet ID", ss.id), ("Title", ss.title), ("AutoAddToMindMap", nextVal ? "ON" : "OFF")]
            )

        case "verify-linkage", "linkage":
            let sock = cmd.globals.sockPath.map(MarginCLIPaths.expand) ?? MarginCLIPaths.defaultSocketPath(env: cmd.env)
            try MarginCLILiveAppCommand.runVerifyLinkage(cmd: cmd, db: db, socketPath: sock, fmt: fmt)

        case "restore", "untrash":
            let id = try cmd.requireID(at: 2, flags: ["studyset", "id"], label: "studyset-id")
            guard var ss = resolveStudySet(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("StudySet '\(id)' not found.")
            }
            ss.isTrashed = false
            try db.upsertStudySet(ss)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                ss,
                quietId: ss.id,
                title: "StudySet Restored",
                fields: [("ID", ss.id), ("Title", ss.title), ("Trashed", "false")]
            )

        case "delete", "rm", "trash":
            let id = try cmd.requireID(at: 2, flags: ["studyset", "id"], label: "studyset-id")
            guard var ss = resolveStudySet(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("StudySet '\(id)' not found.")
            }
            let permanent = cmd.boolValue("permanent", "direct", "hard", "force")
                ?? cmd.hasFlag("permanent", "direct", "hard", "force")
            if permanent {
                try db.deleteStudySetPermanently(id: ss.id)
            } else {
                ss.isTrashed = true
                ss.updatedAt = Date()
                try db.upsertStudySet(ss)
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            struct DeleteSSResult: Codable {
                let deleted: Bool
                let id: String
                let title: String
                let permanent: Bool
                let trashed: Bool
                let removedManagedCopy: Bool
                let originalFilePath: String?
                let originalFilePreserved: Bool
            }
            let res = DeleteSSResult(
                deleted: true,
                id: ss.id,
                title: ss.title,
                permanent: permanent,
                trashed: !permanent,
                removedManagedCopy: false,
                originalFilePath: nil,
                originalFilePreserved: true
            )
            try fmt.emitObject(
                res,
                quietId: ss.id,
                title: permanent ? "StudySet Permanently Deleted" : "StudySet Moved to Trash",
                fields: [
                    ("ID", ss.id),
                    ("Title", ss.title),
                    ("Permanent", "\(permanent)"),
                    ("Trashed", "\(!permanent)")
                ]
            )

        default:
            throw MarginCLIError.usage(
                "Unknown 'study' subcommand '\(sub)'. Expected: list | create | merge | clone | open | attach-doc | detach-doc | layout | theme | state | info | rename | tag | move | delete | restore"
            )
        }
    }

    // MARK: - Shared Public & Internal Helpers

    /// Titles and shortened IDs are convenient selectors only when they identify
    /// one record. Choosing the first match made rename/delete/move affect an
    /// arbitrary item whenever a library contained duplicate titles or prefixes.
    static func uniqueRecord<Record>(
        matching rawValue: String, in records: [Record],
        id: (Record) -> String, name: ((Record) -> String)? = nil
    ) -> Record? {
        let token = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        let exactIDs = records.filter { id($0).caseInsensitiveCompare(token) == .orderedSame }
        if !exactIDs.isEmpty { return exactIDs.count == 1 ? exactIDs[0] : nil }
        if let name {
            let exactNames = records.filter { name($0) == token }
            if !exactNames.isEmpty { return exactNames.count == 1 ? exactNames[0] : nil }
        }
        let folded = token.lowercased()
        let prefixes = records.filter { id($0).lowercased().hasPrefix(folded) }
        return prefixes.count == 1 ? prefixes[0] : nil
    }

    public static func resolveDocument(idOrPrefix: String, in db: MarginDatabase) -> MarginDocument? {
        if let exact = db.getDocument(id: idOrPrefix) { return exact }
        return uniqueRecord(matching: idOrPrefix, in: db.listDocuments(includeTrashed: true),
                            id: { $0.id }, name: { $0.title })
    }

    public static func resolveStudySet(idOrPrefix: String, in db: MarginDatabase) -> StudySet? {
        if let exact = db.getStudySet(id: idOrPrefix) { return exact }
        return uniqueRecord(matching: idOrPrefix, in: db.listStudySets(includeTrashed: true),
                            id: { $0.id }, name: { $0.title })
    }

    public static func resolveFolder(idOrName: String, in db: MarginDatabase) -> CategoryFolder? {
        uniqueRecord(matching: idOrName, in: db.listFolders(), id: { $0.id }, name: { $0.name })
    }

    public static func resolveOptionalFolderID(raw: String?, in db: MarginDatabase) throws -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        if lower == "root" || lower == "none" || lower == "nil" || lower == "uncategorized" {
            return nil
        }
        guard let folder = resolveFolder(idOrName: raw, in: db) else {
            throw MarginCLIError.notFound("Folder '\(raw)' not found.")
        }
        return folder.id
    }

    public static func optionalDocumentID(cmd: MarginCLIParsedCommand, db: MarginDatabase) throws -> String? {
        guard let raw = cmd.flag("doc", "document", "d") else {
            if cmd.hasFlag("doc", "document", "d") {
                throw MarginCLIError.usage("--doc requires a document ID or a unique title/prefix.")
            }
            return nil
        }
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarginCLIError.invalidInput("--doc cannot be empty.")
        }
        guard let doc = resolveDocument(idOrPrefix: raw, in: db), !doc.isTrashed else {
            throw MarginCLIError.notFound("Document '\(raw)' not found or ambiguous. Use its complete ID.")
        }
        return doc.id
    }

    public static func resolveExcerpt(idOrPrefix: String, studySetID: String? = nil, in db: MarginDatabase) -> Excerpt? {
        if let studySetID {
            if let exact = db.getExcerpt(id: idOrPrefix), exact.studySetID == studySetID {
                return exact
            }
            return uniqueRecord(matching: idOrPrefix, in: db.listExcerpts(studySetID: studySetID), id: { $0.id })
        }
        if let exact = db.getExcerpt(id: idOrPrefix) { return exact }
        let records = db.listExcerpts(studySetID: "") + db.listStudySets(includeTrashed: true)
            .flatMap { db.listExcerpts(studySetID: $0.id) }
        return uniqueRecord(matching: idOrPrefix, in: records, id: { $0.id })
    }

    /// Only --studyset selects a learning scope. Without it the caller persists
    /// a document-local record with the empty study owner used by MarginCore.
    public static func resolveExplicitStudySetForDoc(
        cmd: MarginCLIParsedCommand, doc: MarginDocument, db: MarginDatabase
    ) throws -> StudySet? {
        guard !doc.isTrashed else {
            throw MarginCLIError.notFound("Document '\(doc.id)' is in the trash.")
        }
        guard let rawSS = cmd.flag("studyset", "studyset-id", "s") else {
            if cmd.hasFlag("studyset", "studyset-id", "s") {
                throw MarginCLIError.usage("--studyset requires an existing study set ID.")
            }
            return nil
        }
        guard !rawSS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              var studySet = resolveStudySet(idOrPrefix: rawSS, in: db), !studySet.isTrashed else {
            throw MarginCLIError.notFound("StudySet '\(rawSS)' not found.")
        }
        if !studySet.documentIDs.contains(doc.id) {
            studySet.documentIDs.append(doc.id)
            try db.upsertStudySet(studySet)
        }
        return studySet
    }

    private static func resolveEffectiveActiveStudySetID(
        explicitID: String?,
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase
    ) throws -> String {
        if let explicitID { return explicitID }
        let (online, resp) = MarginCLISyncBridge.sendIfSocketOnline(IPCRequest(action: .status), cmd: cmd, timeoutMs: 350)
        if online, let response = resp, response.ok,
           case .studySet(let liveID)? = response.activeRoute,
           let studySet = db.getStudySet(id: liveID), !studySet.isTrashed {
            return studySet.id
        }
        throw MarginCLIError.usage("Pass --studyset <id> or open a study workspace before changing its layout.")
    }

    static func executeDocumentOrLibrarySearch(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        fmt: MarginCLIFormatter,
        libraryWide: Bool
    ) throws {
        let joinedPos = cmd.positionals.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawQuery = (!joinedPos.isEmpty ? joinedPos : nil) ?? cmd.flag("query", "q", "text")
        let query = rawQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard cmd.hasFlag("names") || !query.isEmpty else {
            throw MarginCLIError.usage("Usage: aexus-margin \(libraryWide ? "library" : "doc") search <query> [--doc <id>] [--studyset <id>] [--names | --ocr-only] [--limit <n>]")
        }
        let explicitDocID = try optionalDocumentID(cmd: cmd, db: db)
        let explicitSSID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        let limit = try MarginCLISearchSupport.limit(cmd)
        if cmd.hasFlag("names") {
            try MarginCLISearchSupport.emitDocumentNames(
                query: query, cmd: cmd, database: db, studySetID: explicitSSID,
                documentID: explicitDocID, limit: limit, formatter: fmt
            )
            return
        }
        let ocrOnly = cmd.hasFlag("ocr-only")

        let kinds: [SearchHitKind]? = try {
            guard !cmd.boolFlags.contains("kind"), !cmd.boolFlags.contains("kinds") else {
                throw MarginCLIError.invalidInput("--kind and --kinds require an explicit search-kind value.")
            }
            let rawKinds = cmd.csvFlags("kind", "kinds")
            let parsed = try rawKinds.map { raw -> SearchHitKind in
                guard let kind = SearchHitKind(rawValue: raw) else {
                    throw MarginCLIError.invalidInput("Unknown search kind '\(raw)'.")
                }
                return kind
            }
            if ocrOnly {
                guard parsed.isEmpty || parsed.allSatisfy({ $0 == .ocrText }) else {
                    throw MarginCLIError.invalidInput("--ocr-only conflicts with non-OCR search kinds.")
                }
                return [.ocrText]
            }
            if !parsed.isEmpty { return parsed }
            if libraryWide { return nil }
            return [.documentPage, .ocrText, .excerpt]
        }()

        let hits = try MarginCLISearchSupport.validatedSearch(
            query: query, database: db,
            studySetID: explicitSSID,
            documentID: explicitDocID,
            kinds: kinds,
            limit: limit
        )

        // The shared validated plan owns literal fallback semantics; adding CLI
        // title/tag matches here would bypass structured operators and file filters.

        let rows = hits.map { h in
            [
                h.kind.rawValue,
                h.entityID,
                h.pageIndex.map { "P.\($0 + 1)" } ?? "—",
                h.title,
                h.snippet
            ]
        }
        try fmt.emitList(
            hits,
            quietIds: hits.map(\.entityID),
            headers: ["KIND", "ENTITY ID", "PAGE", "TITLE", "SNIPPET"],
            rows: rows,
            emptyMessage: "No matching results for '\(query)'.",
            footer: "Found \(hits.count) hit(s) for '\(query)'."
        )
    }

    static func normalizeTags(_ rawTags: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in rawTags {
            let clean = (raw.hasPrefix("#") ? String(raw.dropFirst()) : raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && seen.insert(clean).inserted {
                out.append(clean)
            }
        }
        return out
    }

    static func applyTagMutation(
        existing: [String],
        subcommand: String,
        cmd: MarginCLIParsedCommand
    ) throws -> [String] {
        var result = existing
        let clear = subcommand == "tag-clear" || cmd.hasFlag("clear")
        if clear {
            result.removeAll()
        }

        let setTokens = normalizeTags(cmd.csvFlags("set"))
        if !setTokens.isEmpty || subcommand == "tag-set" {
            let posTags = normalizeTags(cmd.positionals.dropFirst(3).flatMap { $0.split(separator: ",").map(String.init) })
            result = !setTokens.isEmpty ? setTokens : posTags
            return result
        }

        var addTokens = normalizeTags(cmd.csvFlags("add", "tag", "tags"))
        var removeTokens = Set(normalizeTags(cmd.csvFlags("remove", "rm", "delete")))

        let pos3 = cmd.positional(3)?.lowercased()
        if pos3 == "clear" {
            return []
        } else if pos3 == "list" || pos3 == "ls" {
            return result
        } else if pos3 == "set" {
            return normalizeTags(cmd.positionals.dropFirst(4).flatMap { $0.split(separator: ",").map(String.init) })
        } else if pos3 == "remove" || pos3 == "rm" || pos3 == "del" || subcommand == "tag-remove" {
            let startIdx = (pos3 == "remove" || pos3 == "rm" || pos3 == "del") ? 4 : 3
            let extraRm = normalizeTags(cmd.positionals.dropFirst(startIdx).flatMap { $0.split(separator: ",").map(String.init) })
            removeTokens.formUnion(extraRm)
        } else if pos3 == "add" || subcommand == "tag-add" {
            let startIdx = (pos3 == "add") ? 4 : 3
            let extraAdd = normalizeTags(cmd.positionals.dropFirst(startIdx).flatMap { $0.split(separator: ",").map(String.init) })
            addTokens.append(contentsOf: extraAdd)
        } else if !cmd.positionals.dropFirst(3).isEmpty {
            let extraAdd = normalizeTags(cmd.positionals.dropFirst(3).flatMap { $0.split(separator: ",").map(String.init) })
            addTokens.append(contentsOf: extraAdd)
        }

        if !removeTokens.isEmpty {
            result.removeAll { removeTokens.contains($0) }
        }
        for t in addTokens where !result.contains(t) {
            result.append(t)
        }
        return result
    }

    private static func shiftPositionalsForSubrouter(
        cmd: MarginCLIParsedCommand,
        newPrimary: String,
        newSub: String,
        dropCount: Int
    ) -> MarginCLIParsedCommand {
        let rest = Array(cmd.positionals.dropFirst(dropCount))
        return MarginCLIParsedCommand(
            globals: cmd.globals,
            positionals: [newPrimary, newSub] + rest,
            flags: cmd.flags,
            boolFlags: cmd.boolFlags,
            env: cmd.env
        )
    }

    static func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.2f MB", Double(bytes) / (1024.0 * 1024.0))
    }
}
