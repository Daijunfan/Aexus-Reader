import Foundation
import MarginCore
import ReaderEngine

enum MarginCLIVirtualPDF {
    private struct PageInfo: Encodable {
        let pageIndex: Int
        let occurrenceID: UUID?
        let sourceDocumentID: String
        let sourcePageIndex: Int
        let sourceSelection: VirtualPDFSelection?
        let sourceOccurrenceID: UUID?
        let canInheritSourceNotes: Bool
    }

    static func run(cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        let usage = "Usage: aexus-margin doc reorg create|append|list|source|reorder|remove|inherit|refresh [document] [options]"
        guard let action = cmd.positional(2)?.lowercased() else { throw MarginCLIError.usage(usage) }
        try validateOptions(cmd, action: action)
        let service = MarginVirtualPDFService(database: db)
        let scope = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
        if action == "create" {
            guard cmd.positionals.count == 3 else { throw MarginCLIError.usage(usage) }
            let items = try inputPages(cmd, service: service, scope: scope)
            let folder = try MarginCLICommandsDocAndExcerpt.resolveOptionalFolderID(raw: cmd.flag("folder"), in: db)
            let created = try service.create(title: cmd.flag("title") ?? "重组文档", pages: items, folderID: folder, studySetID: scope)
            try emit(created, cmd: cmd, db: db, fmt: fmt)
            return
        }
        guard ["append", "list", "source", "reorder", "remove", "inherit", "refresh"].contains(action),
              cmd.positionals.count == 4, let key = cmd.positional(3) else { throw MarginCLIError.usage(usage) }
        let document = try resolvePDF(key, in: db)
        let entries = document.virtualPDF?.pages
        var recoverable: Set<UUID> = []
        if ["list", "source"].contains(action),
           entries?.contains(where: { $0.documentID != document.id && ($0.sourceSelection == nil || $0.recoveredSourceNotes == true) }) == true,
           scope.map({ db.getStudySet(id: $0)?.documentIDs.contains(document.id) == true }) ?? true {
            recoverable = try service.recoverableSourceNoteIDs(in: document, studySetID: scope)
        }
        func info(_ index: Int) -> PageInfo {
            let item = entries?[index]
            return PageInfo(pageIndex: index, occurrenceID: item?.id, sourceDocumentID: item?.documentID ?? document.id,
                            sourcePageIndex: item?.pageIndex ?? index, sourceSelection: item?.sourceSelection,
                            sourceOccurrenceID: item?.sourceOccurrenceID, canInheritSourceNotes: item.map { recoverable.contains($0.id) } ?? false)
        }
        if action == "list" {
            let rows = (0..<(entries?.count ?? document.pageCount)).map(info)
            try fmt.emitList(rows, quietIds: rows.map { $0.occurrenceID?.uuidString ?? String($0.pageIndex + 1) },
                             headers: ["PAGE", "OCCURRENCE", "SOURCE", "SOURCE PAGE", "KIND", "CAN INHERIT"],
                             rows: rows.map { [String($0.pageIndex + 1), $0.occurrenceID?.uuidString ?? "—", $0.sourceDocumentID,
                                               String($0.sourcePageIndex + 1), $0.sourceSelection?.kind.rawValue ?? "—", $0.canInheritSourceNotes ? "yes" : "—"] },
                             emptyMessage: "No pages.")
            return
        }
        if action == "source" {
            let index: Int
            if let id = cmd.flag("occurrence"), !cmd.containsOption("page") {
                guard let uuid = UUID(uuidString: id), let found = entries?.firstIndex(where: { $0.id == uuid }) else {
                    throw MarginCLIError.notFound("Page occurrence '\(id)' not found.")
                }
                index = found
            } else if let page = cmd.intFlag("page"), !cmd.containsOption("occurrence"), (0..<(entries?.count ?? document.pageCount)).contains(page) {
                index = page
            } else { throw MarginCLIError.usage("Select one valid zero-based --page or an --occurrence UUID.") }
            let row = info(index)
            try fmt.emitObject(row, quietId: row.sourceDocumentID, title: "Original PDF Page",
                               fields: [("Source document", row.sourceDocumentID), ("Source page", String(row.sourcePageIndex + 1))])
            return
        }
        if cmd.containsOption("if-order") {
            let expected = try identifiers(tokens(cmd, "if-order"))
            guard expected == entries?.map(\.id) else { throw MarginVirtualPDFError.invalidOrder }
        }
        let result: MarginDocument
        switch action {
        case "append":
            result = try service.append(inputPages(cmd, service: service, scope: scope), to: document, studySetID: scope)
        case "refresh":
            result = try service.refreshIfNeeded(document)
        case "inherit":
            guard let entries else { throw MarginCLIError.invalidInput("The document has no virtual page layout.") }
            let ids = try selectedOccurrences(cmd, entries: entries)
            let rect = try cmd.codableRectFlag("rect")
            let keys = try tokens(cmd, "excerpt")
            let name = cmd.flag("kind") ?? (rect == nil && keys.isEmpty ? "contents" : "selection")
            guard let kind = VirtualPDFSelection.Kind(rawValue: name), kind != .pages,
                  !cmd.containsOption("kind") || cmd.flag("kind") != nil,
                  !cmd.containsOption("excerpt") || !keys.isEmpty,
                  kind == .selection || (rect == nil && keys.isEmpty) else {
                throw MarginCLIError.usage("Choose --kind contents or --kind selection [--rect ...] [--excerpt ...].")
            }
            let sources = entries.filter { ids.contains($0.id) }
            var scoped: [Excerpt] = []
            if !keys.isEmpty {
                for (docID, selected) in Dictionary(grouping: sources, by: \.documentID) {
                    let selectedPages = Set(selected.map(\.pageIndex))
                    scoped += db.listExcerpts(studySetID: scope ?? "", documentID: docID).filter { selectedPages.contains($0.pageIndex) }
                }
            }
            let excerptIDs = try keys.map { token -> String in
                guard let source = MarginCLICommandsDocAndExcerpt.uniqueRecord(matching: token, in: scoped, id: { $0.id }) else {
                    throw MarginCLIError.notFound("No matching source excerpt in the selected legacy pages and scope.")
                }
                return source.id
            }
            result = try service.recoverSourceNotes(in: document, occurrenceIDs: ids, kind: kind, rects: rect.map { [$0] } ?? [],
                                                    excerptIDs: excerptIDs, studySetID: scope)
        case "reorder", "remove":
            guard let entries else { throw MarginCLIError.invalidInput("The document has no virtual page layout.") }
            let updated: [VirtualPDFPage]
            if action == "reorder" {
                let order = try tokens(cmd, "order")
                guard order.count == entries.count else { throw MarginCLIError.usage("--order must contain each occurrence once.") }
                let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
                updated = try order.map { token in
                    if let uuid = UUID(uuidString: token), let occurrence = byID[uuid] { return occurrence }
                    if let page = Int(token), (1...entries.count).contains(page) { return entries[page - 1] }
                    throw MarginCLIError.notFound("Unknown page occurrence '\(token)'.")
                }
                guard Set(updated.map(\.id)).count == entries.count else { throw MarginVirtualPDFError.invalidOrder }
            } else {
                let removed = try selectedOccurrences(cmd, entries: entries)
                updated = entries.filter { !removed.contains($0.id) }
            }
            result = try service.replacePages(updated, in: document, studySetID: scope)
        default: throw MarginCLIError.usage(usage)
        }
        try emit(result, cmd: cmd, db: db, fmt: fmt)
    }

    private static func validateOptions(_ cmd: MarginCLIParsedCommand, action: String) throws {
        let globalValues: Set<String> = ["db", "database", "sock", "socket", "format", "studyset", "studyset-id", "s"]
        let globalSwitches: Set<String> = ["cli", "json", "jsonl", "yaml", "table", "quiet", "pretty", "compact", "no-color", "ansi", "force-color", "help", "version"]
        var values = globalValues, switches = globalSwitches
        if action == "create" || action == "append" {
            values.formUnion(["from", "pages", "page", "chapter", "rect", "kind", "excerpt", "selections-file"])
            switches.formUnion(["stdin", "normalized", "no-normalized"])
        }
        if action == "create" { values.formUnion(["title", "folder"]) }
        if ["append", "reorder", "remove", "inherit", "refresh"].contains(action) { values.insert("if-order") }
        if action == "source" { values.formUnion(["page", "occurrence"]) }
        if action == "reorder" { values.insert("order") }
        if action == "remove" || action == "inherit" { values.formUnion(["page", "pages", "occurrences"]) }
        if action == "inherit" {
            values.formUnion(["kind", "rect", "excerpt"])
            switches.formUnion(["normalized", "no-normalized"])
        }
        for key in Set(cmd.flags.keys).union(cmd.boolFlags) {
            guard values.contains(key) || switches.contains(key)
                    || (key.hasPrefix("no-") && globalSwitches.contains(String(key.dropFirst(3)))) else {
                throw MarginCLIError.usage("Unsupported option --\(key) for doc reorg \(action).")
            }
            if values.contains(key) && cmd.boolFlags.contains(key) {
                throw MarginCLIError.usage("--\(key) requires a value.")
            }
        }
        if cmd.containsOption("page") && cmd.containsOption("pages") { throw MarginCLIError.usage("Choose --page or --pages.") }
        if cmd.allFlags("from").count > 1 {
            throw MarginCLIError.usage("Put multiple sources in one ordered --selections-file or --stdin array.")
        }
    }

    private static func emit(_ doc: MarginDocument, cmd: MarginCLIParsedCommand, db: MarginDatabase, fmt: MarginCLIFormatter) throws {
        MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
        try fmt.emitObject(doc, quietId: doc.id, title: doc.title, fields: [("ID", doc.id), ("Pages", String(doc.pageCount))])
    }

    private static func resolvePDF(_ key: String, in db: MarginDatabase) throws -> MarginDocument {
        guard let doc = MarginCLICommandsDocAndExcerpt.resolveDocument(idOrPrefix: key, in: db), doc.format == .pdf, !doc.isTrashed else {
            throw MarginCLIError.notFound("Available PDF '\(key)' not found.")
        }
        return doc
    }

    private static func inputPages(_ cmd: MarginCLIParsedCommand, service: MarginVirtualPDFService, scope: String?) throws -> [VirtualPDFPage] {
        if cmd.containsOption("selections-file") || cmd.globals.readStdin {
            guard !["from", "page", "pages", "chapter", "rect", "excerpt", "kind"].contains(where: { cmd.containsOption($0) }) else {
                throw MarginCLIError.usage("Supply a single ordered batch with --selections-file or --stdin.")
            }
            let data: Data
            if let path = cmd.flag("selections-file"), path != "-" {
                guard !cmd.globals.readStdin else { throw MarginCLIError.usage("Choose one source for the selection array.") }
                data = try Data(contentsOf: URL(fileURLWithPath: MarginCLIPaths.expand(path)))
            } else {
                guard let input = MarginCLIStdin.readAllText() else { throw MarginCLIError.usage("Expected a JSON selection array on stdin.") }
                data = Data(input.utf8)
            }
            let items = try JSONDecoder().decode([VirtualPDFSelection].self, from: data)
            guard !items.isEmpty else { throw MarginVirtualPDFError.empty }
            return try items.flatMap(service.pages(from:))
        }
        guard let key = cmd.flag("from") else { throw MarginCLIError.usage("Specify --from <source> or --selections-file <json>.") }
        let doc = try resolvePDF(key, in: service.database)
        let chapters = cmd.allFlags("chapter")
        if cmd.containsOption("chapter") {
            guard !chapters.isEmpty, !cmd.containsOption("page", "pages", "rect", "excerpt"),
                  !cmd.containsOption("kind") || cmd.flag("kind") == "contents" else {
                throw MarginCLIError.usage("--chapter selects a whole TOC section. Repeat it for an ordered batch.")
            }
            let tree = try MarginCLIDocumentTOCCommand.effectiveTOC(for: doc, database: service.database)
            func flatten(_ items: [TOCItem]) -> [TOCItem] { items.flatMap { [$0] + flatten($0.children) } }
            let all = flatten(tree)
            let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let byTitle = Dictionary(grouping: all, by: \.title)
            let chaptersByID = DocumentTOCEngine.chapterPageRanges(in: tree, pageCount: doc.pageCount)
            return try chapters.flatMap { raw -> [VirtualPDFPage] in
                let titleMatches = byTitle[raw] ?? []
                let item = byID[raw] ?? (titleMatches.count == 1 ? titleMatches.first : nil)
                    ?? MarginCLICommandsDocAndExcerpt.uniqueRecord(matching: raw, in: all, id: { $0.id }, name: { $0.title })
                guard let item, let range = chaptersByID[item.id] else {
                    throw MarginCLIError.notFound("TOC section '\(raw)' not found or ambiguous.")
                }
                return try service.pages(from: .init(documentID: doc.id, firstPage: range.lowerBound, lastPage: range.upperBound, kind: .contents))
            }
        }

        let ids = try tokens(cmd, "excerpt")
        let rect = try cmd.codableRectFlag("rect")
        let kindName = cmd.flag("kind") ?? (ids.isEmpty && rect == nil ? "pages" : "selection")
        guard !cmd.containsOption("kind") || cmd.flag("kind") != nil, let kind = VirtualPDFSelection.Kind(rawValue: kindName),
              kind == .selection || (rect == nil && ids.isEmpty),
              !cmd.containsOption("excerpt") || !ids.isEmpty else { throw MarginCLIError.usage("Use --kind pages, contents or selection. Excerpt and rectangle anchors belong to a selection.") }
        var byPage: [Int: [String]] = [:]
        var excerptPages: [ClosedRange<Int>] = []
        if !ids.isEmpty {
            let inScope = service.database.listExcerpts(studySetID: scope ?? "", documentID: doc.id)
            for value in ids {
                guard let record = MarginCLICommandsDocAndExcerpt.uniqueRecord(matching: value, in: inScope, id: { $0.id }) else {
                    throw MarginCLIError.notFound("Excerpt '\(value)' not found in the selected document and scope.")
                }
                if byPage[record.pageIndex] == nil { excerptPages.append(record.pageIndex...record.pageIndex) }
                byPage[record.pageIndex, default: []].append(record.id)
            }
        }
        let ranges: [ClosedRange<Int>]
        if cmd.containsOption("page", "pages") { ranges = try requestedRanges(cmd, count: doc.pageCount) }
        else if !excerptPages.isEmpty { ranges = excerptPages }
        else if doc.pageCount > 0 { ranges = [0...(doc.pageCount - 1)] }
        else { throw MarginVirtualPDFError.empty }
        guard byPage.keys.allSatisfy({ page in ranges.contains { $0.contains(page) } }) else {
            throw MarginCLIError.invalidInput("Selected excerpts must lie within --pages.")
        }
        let selectionIDs = byPage.values.flatMap { $0 }.sorted()
        return try ranges.flatMap { range -> [VirtualPDFPage] in
            if byPage.isEmpty {
                return try service.pages(from: .init(documentID: doc.id, firstPage: range.lowerBound, lastPage: range.upperBound,
                                                     kind: kind, rects: rect.map { [$0] } ?? []))
            }
            return try range.flatMap { page in
                try service.pages(from: .init(documentID: doc.id, firstPage: page, kind: kind,
                                              rects: rect.map { [$0] } ?? [], excerptIDs: byPage[page] ?? selectionIDs))
            }
        }
    }

    private static func selectedOccurrences(_ cmd: MarginCLIParsedCommand, entries: [VirtualPDFPage]) throws -> Set<UUID> {
        if cmd.containsOption("occurrences") && !cmd.containsOption("page", "pages") {
            let ids = Set(try identifiers(tokens(cmd, "occurrences")))
            guard ids.isSubset(of: Set(entries.map(\.id))) else { throw MarginVirtualPDFError.invalidOrder }
            return ids
        }
        guard cmd.containsOption("page", "pages") && !cmd.containsOption("occurrences") else {
            throw MarginCLIError.usage("Select --occurrences <UUID,...> or --pages <one-based range,...>.")
        }
        return Set(try requestedRanges(cmd, count: entries.count).flatMap { range in range.map { entries[$0].id } })
    }

    private static func tokens(_ cmd: MarginCLIParsedCommand, _ name: String) throws -> [String] {
        let values = cmd.allFlags(name).flatMap { raw in
            raw.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        }
        guard !values.contains("") else { throw MarginCLIError.usage("--\(name) contains an empty item.") }
        return values
    }

    private static func identifiers(_ values: [String]) throws -> [UUID] {
        guard !values.isEmpty else { throw MarginCLIError.usage("Expected at least one occurrence UUID.") }
        return try values.map { value in
            guard let id = UUID(uuidString: value) else { throw MarginCLIError.invalidInput("Invalid occurrence UUID '\(value)'.") }
            return id
        }
    }

    private static func requestedRanges(_ cmd: MarginCLIParsedCommand, count: Int) throws -> [ClosedRange<Int>] {
        if cmd.containsOption("page") {
            guard let index = cmd.intFlag("page"), (0..<count).contains(index) else { throw MarginCLIError.usage("--page needs a valid zero-based index.") }
            return [index...index]
        }
        return try pageRanges(tokens(cmd, "pages"), count: count)
    }

    /// Preserve the caller's order, including deliberate repeated occurrences.
    private static func pageRanges(_ tokens: [String], count: Int) throws -> [ClosedRange<Int>] {
        guard !tokens.isEmpty else { throw MarginCLIError.usage("--pages needs one-based pages or inclusive ranges, e.g. 3,1-2.") }
        return try tokens.map { token in
            let parts = token.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), let first = Int(parts[0]), let last = Int(parts.last!),
                  first > 0, first <= last, last <= count else { throw MarginCLIError.invalidInput("Invalid one-based page range '\(token)'.") }
            return (first - 1)...(last - 1)
        }
    }
}
