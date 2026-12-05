import Foundation
import PDFKit
import MarginCore
import ReaderEngine

/// Reads and edits the same workspace-only PDF outline as the native navigator.
/// Source PDF bytes are never changed by these commands.
enum MarginCLIDocumentTOCCommand {
    static func effectiveTOC(for document: MarginDocument, database: MarginDatabase) throws -> [TOCItem] {
        let source = try sourceTOC(for: document)
        return DocumentTOCEngine.resolveTOC(sourceItems: source, for: document, database: database)
    }

    private static func sourceTOC(for document: MarginDocument, nativeOnly: Bool = false) throws -> [TOCItem] {
        let path = (document.filePath as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else {
            throw MarginCLIError.notFound("Document file missing at \(path)")
        }
        if document.format == .pdf {
            guard PDFDocument(url: URL(fileURLWithPath: path)) != nil else {
                throw MarginCLIError.invalidInput("Cannot open PDF at \(path)")
            }
            // Stable source-toc:<document>:<path> identities must survive separate
            // CLI processes before the first virtual outline mutation is saved.
            return DocumentTOCEngine.loadSourceTOC(
                for: document, includeHeuristicFallback: !nativeOnly
            )
        }
        return try MarginCLIDocInspector.extractTOC(for: document)
    }

    static func run(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        let operation = String((cmd.positional(1) ?? "").lowercased().dropFirst("toc-".count))
        let needsItem = ["rename", "delete", "indent", "outdent"].contains(operation)
        try validateOptions(cmd, operation: operation)
        let explicitDocument = cmd.flag("doc", "document")
        let itemPosition = explicitDocument == nil ? 3 : 2
        let maximumPositionals = needsItem ? itemPosition + 1 : itemPosition
        guard cmd.positionals.count <= maximumPositionals else {
            throw MarginCLIError.usage("Too many arguments or duplicate document selectors for doc toc-\(operation). Use 'aexus-margin help doc'.")
        }
        guard let rawDocument = explicitDocument ?? cmd.positional(2), !rawDocument.isEmpty else {
            throw MarginCLIError.usage("doc toc-\(operation) requires a document ID, positional or --doc.")
        }
        guard let document = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: rawDocument, in: db),
              !document.isTrashed else {
            throw MarginCLIError.notFound("Document '\(rawDocument)' not found.")
        }
        guard document.format == .pdf else {
            throw MarginCLIError.invalidInput("TOC editing supports PDF documents only; other formats remain readable with doc toc.")
        }
        let source = try sourceTOC(for: document)
        let before = DocumentTOCEngine.resolveTOC(sourceItems: source, for: document, database: db)
        let beforeIDs = Set(flatten(before).map(\.id))
        let targetID: String?
        if needsItem {
            let positional = cmd.positional(itemPosition)
            let flag = cmd.flag("item", "toc-item")
            guard positional == nil || flag == nil else {
                throw MarginCLIError.usage("Provide one TOC item ID, positional or --item.")
            }
            guard let raw = positional ?? flag, !raw.isEmpty else {
                throw MarginCLIError.usage("doc toc-\(operation) requires a TOC item ID from doc toc.")
            }
            targetID = try itemID(raw, in: before)
        } else {
            targetID = nil
        }

        let items: [TOCItem]
        do {
            switch operation {
            case "add", "insert":
                guard let title = cmd.flag("title"), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw MarginCLIError.usage("doc toc-add requires --title <nonempty-title>.")
                }
                guard let rawPage = cmd.flag("page"), let page = Int(rawPage),
                      page >= 0, page < max(1, document.pageCount) else {
                    throw MarginCLIError.invalidInput("doc toc-add requires a zero-based --page in 0...\(max(0, document.pageCount - 1)).")
                }
                let parentID = try cmd.flag("parent").map { try itemID($0, in: before) }
                items = try DocumentTOCEngine.applyTOCEdit(
                    .insert(title: title, pageIndex: page, parentID: parentID),
                    to: document, sourceItems: source, database: db
                )
            case "rename":
                guard let title = cmd.flag("title"), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw MarginCLIError.usage("doc toc-rename requires --title <nonempty-title>.")
                }
                items = try DocumentTOCEngine.applyTOCEdit(
                    .rename(itemID: targetID!, title: title),
                    to: document, sourceItems: source, database: db
                )
            case "delete":
                items = try DocumentTOCEngine.applyTOCEdit(
                    .delete(itemID: targetID!), to: document, sourceItems: source, database: db
                )
            case "indent":
                items = try DocumentTOCEngine.applyTOCEdit(
                    .indent(itemID: targetID!), to: document, sourceItems: source, database: db
                )
            case "outdent":
                items = try DocumentTOCEngine.applyTOCEdit(
                    .outdent(itemID: targetID!), to: document, sourceItems: source, database: db
                )
            case "reset":
                items = try DocumentTOCEngine.resetTOC(
                    for: document, nativeItems: try sourceTOC(for: document, nativeOnly: true),
                    database: db
                )
            default:
                throw MarginCLIError.usage("Unknown TOC edit '\(operation)'.")
            }
        } catch let error as DocumentTOCEditError {
            switch error {
            case .itemNotFound:
                throw MarginCLIError.notFound(error.localizedDescription)
            case .persistenceFailed:
                throw MarginCLIError.executionFailed(error.localizedDescription)
            default:
                throw MarginCLIError.invalidInput(error.localizedDescription)
            }
        }
        let afterIDs = Set(flatten(items).map(\.id))
        let added = afterIDs.subtracting(beforeIDs).sorted()
        let removed = beforeIDs.subtracting(afterIDs).sorted()
        let notified = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        struct Result: Codable {
            let operation: String
            let documentID: String
            let itemID: String?
            let addedItemIDs: [String]
            let removedItemIDs: [String]
            let itemCount: Int
            let sourceFileModified: Bool
            let liveWorkspaceNotified: Bool
            let items: [TOCItem]
        }
        let result = Result(
            operation: operation, documentID: document.id, itemID: targetID ?? added.first,
            addedItemIDs: added, removedItemIDs: removed, itemCount: afterIDs.count,
            sourceFileModified: false, liveWorkspaceNotified: notified, items: items
        )
        try fmt.emitObject(
            result, quietId: result.itemID ?? document.id,
            title: "Saved Virtual PDF Table of Contents",
            fields: [("Document", document.title), ("Operation", operation),
                     ("Item", result.itemID ?? "—"), ("Outline Items", String(result.itemCount)),
                     ("Added IDs", added.joined(separator: ", ")),
                     ("Removed IDs", removed.joined(separator: ", ")),
                     ("Source PDF", "Unchanged")]
        )
    }

    private static func flatten(_ items: [TOCItem]) -> [TOCItem] {
        items.flatMap { [$0] + flatten($0.children) }
    }

    private static func itemID(_ raw: String, in items: [TOCItem]) throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw MarginCLIError.invalidInput("TOC item ID must not be empty.") }
        let all = flatten(items)
        if let exact = all.first(where: { $0.id == text }) { return exact.id }
        let matches = all.filter { $0.id.hasPrefix(text) }
        guard matches.count == 1, let match = matches.first else {
            throw MarginCLIError.notFound("TOC item '\(raw)' not found or ambiguous. Read the effective tree with doc toc.")
        }
        return match.id
    }

    private static func validateOptions(_ cmd: MarginCLIParsedCommand, operation: String) throws {
        let globalValues: Set<String> = ["db", "database", "sock", "socket", "format"]
        let globalBooleans: Set<String> = ["json", "jsonl", "yaml", "table", "quiet", "pretty", "compact", "no-color", "ansi", "force-color", "help", "version"]
        var values: Set<String> = ["doc", "document"]
        switch operation {
        case "add", "insert": values.formUnion(["title", "page", "parent"])
        case "rename": values.formUnion(["item", "toc-item", "title"])
        case "delete", "indent", "outdent": values.formUnion(["item", "toc-item"])
        case "reset": break
        default: throw MarginCLIError.usage("Unknown TOC editing command.")
        }
        let unknown = Set(cmd.flags.keys).union(cmd.boolFlags).filter { key in
            if values.contains(key) || globalValues.contains(key) || globalBooleans.contains(key) { return false }
            return !(key.hasPrefix("no-") && globalBooleans.contains(String(key.dropFirst(3))))
        }.sorted()
        guard unknown.isEmpty else {
            throw MarginCLIError.usage("Unsupported TOC option(s): \(unknown.map { "--" + $0 }.joined(separator: ", ")).")
        }
        for key in values {
            guard !cmd.boolFlags.contains(key), (cmd.flags[key]?.count ?? 0) <= 1 else {
                throw MarginCLIError.usage("--\(key) requires one value.")
            }
        }
        guard cmd.allFlags("item", "toc-item").count <= 1, cmd.allFlags("doc", "document").count <= 1 else {
            throw MarginCLIError.usage("Provide each document/item selector once.")
        }
    }
}
