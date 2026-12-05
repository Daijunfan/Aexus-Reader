import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import MarginCore
import ReaderEngine
import MindMapEngine

struct MarginCLIDocumentFormatProvider: DocumentFormatProvider {
    private static let extensions = DocumentFormat.nativeFileExtensions
    private static let registration: Void = {
        MarginProviders.documentFormats.register(MarginCLIDocumentFormatProvider(), for: "builtin.cli-inspector")
    }()

    static func registeredProviders() -> [any DocumentFormatProvider] {
        _ = registration
        let registered = MarginProviders.documentFormats.allProviders
        var providers = registered.filter {
            !($0 is DefaultDocumentFormatProvider) && !($0 is MarginCLIDocumentFormatProvider)
        }
        // Lazy CLI initialization must not take precedence over existing custom providers.
        if let fallback = registered.first(where: { $0 is MarginCLIDocumentFormatProvider }) {
            providers.append(fallback)
        } else {
            providers.append(MarginCLIDocumentFormatProvider())
        }
        return providers
    }

    func supports(_ fileURL: URL) -> Bool {
        Self.extensions.contains(fileURL.pathExtension.lowercased())
    }

    func inspectDocument(
        at fileURL: URL,
        documentID: String,
        mediaDirectory: URL,
        extractPageTextsLimit: Int
    ) throws -> DocumentImportMetadata {
        if DocumentFormat.detect(from: fileURL) == .media {
            return try DefaultDocumentFormatProvider().inspectDocument(
                at: fileURL, documentID: documentID, mediaDirectory: mediaDirectory,
                extractPageTextsLimit: extractPageTextsLimit
            )
        }
        let metadata = try MarginCLIDocInspector.inspectDocument(
            at: fileURL,
            docID: documentID,
            mediaDir: mediaDirectory,
            extractPageTextsLimit: max(0, extractPageTextsLimit)
        )
        return DocumentImportMetadata(
            title: metadata.title,
            format: metadata.format,
            pageCount: metadata.pageCount,
            fileSize: metadata.fileSize,
            coverImagePath: metadata.coverImagePath,
            pageTexts: metadata.pageTexts
        )
    }
}

extension MarginCLICommandsDocAndExcerpt {

    /// Installs the existing CLI rich inspector for shared Core import services.
    public static func registerDocumentFormatProviders() {
        _ = MarginCLIDocumentFormatProvider.registeredProviders()
    }

    // MARK: - 1. `aexus-margin doc` (`docs`, `document`, `book`, `books`)

    public static func runDoc(
        cmd: MarginCLIParsedCommand,
        db: MarginDatabase,
        mediaDir: URL,
        fmt: MarginCLIFormatter
    ) throws {
        if let p0 = cmd.positional(0)?.lowercased(), p0 == "library" || p0 == "lib" {
            try runLibrary(cmd: cmd, db: db, mediaDir: mediaDir, fmt: fmt)
            return
        }
        let sub = cmd.positional(1)?.lowercased() ?? "list"
        switch sub {
        case "annotation":
            try MarginCLIPDFAnnotations.run(cmd: cmd, db: db, fmt: fmt)

        case "reorg", "reorganize", "virtual":
            try MarginCLIVirtualPDF.run(cmd: cmd, db: db, fmt: fmt)

        case "note", "extended-note":
            try MarginCLIExtendedNotes.run(cmd: cmd, db: db, fmt: fmt)

        case "fold":
            try runPDFFold(cmd: cmd, db: db, fmt: fmt)

        case "notebook", "create-notebook", "notebook-create":
            try MarginCLINotebookCommand.run(cmd: cmd, database: db, formatter: fmt)

        case "import", "add":
            var rawPaths = Array(cmd.positionals.dropFirst(2))
            rawPaths.append(contentsOf: cmd.allFlags("path", "file"))
            if rawPaths.isEmpty, let piped = MarginCLIStdin.readAvailableText() {
                rawPaths = piped.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
            guard !rawPaths.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin doc import <path...> [--folder <id|name>] [--studyset <id>] [--ocr] [--tags a,b]")
            }
            let folderID = try resolveOptionalFolderID(raw: cmd.flag("folder", "folder-id"), in: db)
            let studySetID = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)
            let tags = normalizeTags(cmd.csvFlags("tags", "tag"))
            let runOCR = cmd.hasFlag("ocr")
            let maximumOCRPages = cmd.intFlag("max-ocr-pages") ?? 20
            if runOCR, maximumOCRPages < 0 {
                throw MarginCLIError.invalidInput("--max-ocr-pages must be nonnegative.")
            }
            let ocrLangs = cmd.csvFlags("lang", "languages")
            let providers = MarginCLIDocumentFormatProvider.registeredProviders()

            let expandedFiles = try expandImportCandidateURLs(rawPaths, providers: providers)
            guard !expandedFiles.isEmpty else {
                throw MarginCLIError.notFound("No supported document files found in: \(rawPaths.joined(separator: ", "))")
            }

            var importedDocs: [MarginDocument] = []
            let fm = FileManager.default
            for fileURL in expandedFiles {
                let docID = UUID().uuidString
                guard let provider = providers.first(where: { $0.supports(fileURL) }) else {
                    throw MarginCLIError.invalidInput("No document provider supports '\(fileURL.lastPathComponent)'.")
                }
                let sourceURL = fileURL.standardizedFileURL
                let resolvedSourceURL = sourceURL.resolvingSymlinksInPath()
                let alreadyManaged = db.isPathInsideManagedStorage(sourceURL.path)
                let managedDocDir = db.managedDocumentsDirectory.appendingPathComponent(docID, isDirectory: true)
                let inspectionURL: URL
                let recordedOriginalPath: String?
                if alreadyManaged {
                    inspectionURL = sourceURL
                    recordedOriginalPath = nil
                } else {
                    let rawName = sourceURL.lastPathComponent
                    let sanitizedName = rawName
                        .replacingOccurrences(of: "/", with: "_")
                        .replacingOccurrences(of: ":", with: "_")
                    let fileName = sanitizedName.isEmpty ? "document.\(sourceURL.pathExtension)" : sanitizedName
                    try fm.createDirectory(at: managedDocDir, withIntermediateDirectories: true)
                    let copyURL = managedDocDir.appendingPathComponent(fileName)
                    try fm.copyItem(at: resolvedSourceURL, to: copyURL)
                    inspectionURL = copyURL
                    recordedOriginalPath = sourceURL.path
                }

                var didPersist = false
                var generatedReadingPath: String?
                var generatedCoverPath: String?
                defer {
                    if !didPersist {
                        if !alreadyManaged {
                            try? fm.removeItem(at: managedDocDir)
                        }
                        let generatedDirectory = mediaDir.appendingPathComponent("documents", isDirectory: true)
                            .appendingPathComponent(docID, isDirectory: true).standardizedFileURL
                        if let readingPath = generatedReadingPath,
                           URL(fileURLWithPath: readingPath).deletingLastPathComponent().standardizedFileURL == generatedDirectory {
                            try? fm.removeItem(at: generatedDirectory)
                        }
                        let generatedCover = mediaDir.appendingPathComponent("cover_\(docID).png").standardizedFileURL
                        if let cover = generatedCoverPath,
                           URL(fileURLWithPath: cover).standardizedFileURL == generatedCover {
                            try? fm.removeItem(at: generatedCover)
                        }
                    }
                }
                let meta = try provider.inspectDocument(
                    at: inspectionURL,
                    documentID: docID,
                    mediaDirectory: mediaDir,
                    extractPageTextsLimit: 500
                )
                generatedReadingPath = meta.renderedFilePath
                generatedCoverPath = meta.coverImagePath
                let doc = MarginDocument(
                    id: docID,
                    title: (expandedFiles.count == 1 ? cmd.flag("title") : nil) ?? meta.title,
                    filePath: meta.renderedFilePath ?? inspectionURL.path,
                    coverImagePath: meta.coverImagePath,
                    format: meta.format,
                    pageCount: meta.pageCount,
                    fileSize: meta.fileSize,
                    folderID: folderID,
                    tags: tags,
                    originalFilePath: recordedOriginalPath ?? meta.originalFilePath,
                    conversionWarnings: meta.conversionWarnings.isEmpty ? nil : meta.conversionWarnings,
                    mediaInfo: meta.mediaInfo
                )
                for (pageIndex, _) in meta.pageTexts {
                    guard pageIndex >= 0, pageIndex < doc.pageCount,
                          pageIndex <= Int(Int32.max) else {
                        throw MarginCLIError.invalidInput(
                            "Document format provider returned an invalid page index (\(pageIndex)) for '\(fileURL.lastPathComponent)'."
                        )
                    }
                }
                try db.inTransaction {
                    try db.upsertDocument(doc)
                    for (pIdx, text) in meta.pageTexts {
                        try db.upsertDocumentPageText(
                            documentID: doc.id,
                            documentTitle: doc.title,
                            pageIndex: pIdx,
                            rawText: text
                        )
                    }
                }
                didPersist = true
                if runOCR && doc.format != .media {
                    let maxOCRPages = max(0, min(doc.pageCount, maximumOCRPages))
                    for pIdx in 0..<maxOCRPages {
                        _ = try? recognizeDocumentPage(
                            doc, pageIndex: pIdx, languages: ocrLangs, in: db
                        )
                    }
                }
                if let ssID = studySetID, var ss = db.getStudySet(id: ssID) {
                    if !ss.documentIDs.contains(doc.id) {
                        ss.documentIDs.append(doc.id)
                    }
                    if ss.activeDocumentID == nil {
                        ss.activeDocumentID = doc.id
                    }
                    try db.upsertStudySet(ss)
                }
                importedDocs.append(doc)
            }

            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)

            if importedDocs.count == 1, let single = importedDocs.first {
                try fmt.emitObject(
                    single,
                    quietId: single.id,
                    title: "Imported Document",
                    fields: [
                        ("ID", single.id),
                        ("Title", single.title),
                        ("Source Format", single.sourceFormatDisplayName),
                        ("Renderer", single.format.rawValue.uppercased()),
                        ("Pages", "\(single.pageCount)"),
                        ("Size", formatBytes(single.fileSize)),
                        ("Folder", single.folderID ?? "root"),
                        ("Cover", single.coverImagePath ?? "—"),
                        ("Path", single.filePath),
                        ("Original", single.originalFilePath ?? single.filePath),
                        ("Conversion Notes", (single.conversionWarnings ?? []).joined(separator: " · "))
                    ]
                )
            } else {
                let rows = importedDocs.map { d in
                    [d.id, d.title, d.sourceFormatDisplayName, "\(d.pageCount)", formatBytes(d.fileSize)]
                }
                try fmt.emitList(
                    importedDocs,
                    quietIds: importedDocs.map(\.id),
                    headers: ["ID", "TITLE", "FORMAT", "PAGES", "SIZE"],
                    rows: rows,
                    footer: "Imported \(importedDocs.count) documents."
                )
            }

        case "list", "ls":
            let includeTrash = cmd.hasFlag("trash", "all")
            let onlyTrash = cmd.hasFlag("trash")
            let rawFolder = cmd.flag("folder", "folder-id")
            let tagFilter = cmd.flag("tag").map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
            let formatFilter = cmd.flag("doc-format", "type", "ext")?.lowercased()
            let pinnedOnly = cmd.hasFlag("pinned")
            let searchFilter = cmd.flag("search", "q", "query")?.lowercased()
            let sortBy = (cmd.flag("sort", "order-by") ?? "updated").lowercased()
            let ascending = cmd.hasFlag("asc")
            let limit = cmd.intFlag("limit", "n")

            var docs = db.listDocuments(includeTrashed: includeTrash)
            if onlyTrash { docs = docs.filter(\.isTrashed) }
            if pinnedOnly { docs = docs.filter(\.isPinned) }
            if let rawFolder {
                let lower = rawFolder.lowercased()
                if lower == "root" || lower == "none" || lower == "uncategorized" {
                    docs = docs.filter { $0.folderID == nil }
                } else if let fid = try resolveOptionalFolderID(raw: rawFolder, in: db) {
                    docs = docs.filter { $0.folderID == fid }
                }
            }
            if let tagFilter, !tagFilter.isEmpty {
                docs = docs.filter { $0.tags.contains(tagFilter) }
            }
            if let formatFilter, !formatFilter.isEmpty {
                docs = docs.filter {
                    $0.format.rawValue.lowercased() == formatFilter || $0.sourceFileExtension == formatFilter
                }
            }
            if let q = searchFilter, !q.isEmpty {
                docs = docs.filter {
                    $0.title.lowercased().contains(q) ||
                    $0.filePath.lowercased().contains(q) ||
                    $0.tags.contains(where: { $0.lowercased().contains(q) })
                }
            }

            docs.sort { a, b in
                func ordered<Value: Comparable>(_ lhs: Value, _ rhs: Value) -> Bool {
                    if lhs == rhs { return a.id < b.id }
                    return ascending ? lhs < rhs : rhs < lhs
                }
                switch sortBy {
                case "title", "name":
                    let result = a.title.localizedStandardCompare(b.title)
                    if result == .orderedSame { return a.id < b.id }
                    return ascending ? result == .orderedAscending : result == .orderedDescending
                case "created":
                    return ordered(a.createdAt, b.createdAt)
                case "recent":
                    return ordered(a.lastOpenedAt ?? a.updatedAt, b.lastOpenedAt ?? b.updatedAt)
                case "progress":
                    return ordered(a.readingProgress, b.readingProgress)
                case "size":
                    return ordered(a.fileSize, b.fileSize)
                case "pages":
                    return ordered(a.pageCount, b.pageCount)
                default:
                    return ordered(a.updatedAt, b.updatedAt)
                }
            }

            if let limit, limit > 0, docs.count > limit {
                docs = Array(docs.prefix(limit))
            }

            let folderNameByID = Dictionary(uniqueKeysWithValues: db.listFolders().map { ($0.id, $0.name) })
            let rows = docs.map { d in
                [
                    d.id,
                    d.title + (d.isTrashed ? " [TRASH]" : ""),
                    d.sourceFormatDisplayName,
                    d.folderID.flatMap { folderNameByID[$0] } ?? "—",
                    "\(d.currentPage + 1)/\(d.pageCount)",
                    fmt.progressBar(ratio: d.readingProgress, width: 10),
                    d.tags.map { "#\($0)" }.joined(separator: " ")
                ]
            }
            try fmt.emitList(
                docs,
                quietIds: docs.map(\.id),
                headers: ["ID", "TITLE", "FMT", "FOLDER", "PAGE", "PROGRESS", "TAGS"],
                rows: rows,
                emptyMessage: "No documents found.",
                footer: "Total: \(docs.count) document(s)."
            )

        case "info", "get", "show":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard let doc = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            let linkedSets = db.listStudySets(includeTrashed: false).filter { $0.documentIDs.contains(doc.id) }
            let standaloneExcerptCount = db.listDocumentExcerpts(documentID: doc.id).count
            let linkedStudyExcerptCount = linkedSets.reduce(0) { count, studySet in
                count + db.listExcerpts(studySetID: studySet.id, documentID: doc.id).count
            }
            let excerptCount = standaloneExcerptCount + linkedStudyExcerptCount
            try fmt.emitObject(
                doc,
                quietId: doc.id,
                title: "Document Info — \(doc.title)",
                fields: [
                    ("ID", doc.id),
                    ("Title", doc.title),
                    ("Source Format", doc.sourceFormatDisplayName),
                    ("Renderer", doc.format.rawValue.uppercased()),
                    ("Pages", "\(doc.pageCount) (current P.\(doc.currentPage + 1))"),
                    ("Progress", String(format: "%.1f%%", doc.readingProgress * 100.0)),
                    ("Size", formatBytes(doc.fileSize)),
                    ("Folder", doc.folderID ?? "—"),
                    ("Tags", doc.tags.isEmpty ? "—" : doc.tags.map { "#\($0)" }.joined(separator: " ")),
                    ("Bookmarks", doc.bookmarks.isEmpty ? "—" : doc.bookmarks.map { "P.\($0 + 1)" }.joined(separator: ", ")),
                    ("Linked StudySets", linkedSets.isEmpty ? "0" : "\(linkedSets.count) (\(linkedSets.map(\.title).joined(separator: ", ")))"),
                    ("Excerpts", "\(excerptCount)"),
                    ("Standalone Excerpts", "\(standaloneExcerptCount)"),
                    ("Linked Study Excerpts", "\(linkedStudyExcerptCount)"),
                    ("SmartCrop", doc.smartCropEnabled ? "ON" : "OFF"),
                    ("Trashed", doc.isTrashed ? "YES" : "NO"),
                    ("File Path", doc.filePath),
                    ("Original", doc.originalFilePath ?? doc.filePath),
                    ("Conversion Notes", (doc.conversionWarnings ?? []).joined(separator: " · ")),
                    ("Cover", doc.coverImagePath ?? "—")
                ]
            )

        case "cover":
            let rescuedID = MarginCLISyncBridge.rescuePositionalFromBooleanFlags(
                cmd: cmd,
                at: 2,
                booleanFlagNames: ["regenerate"]
            )
            let id = try (rescuedID ?? cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id"))
            guard var doc = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            let replaceFrom = cmd.flag("set", "from", "replace", "input", "image")
            let exportOut = cmd.flag("out", "output") ?? (replaceFrom == nil ? cmd.positional(3) : nil)
            let regenerate = cmd.hasFlag("regenerate", "refresh")
            let pageIdx = cmd.intFlag("page", "p") ?? 0
            let maxDim = CGFloat(cmd.doubleFlag("max-dim", "size") ?? 640.0)

            let result = try MarginCLIDocInspector.manageDocumentCover(
                doc: &doc,
                replaceFromPath: replaceFrom,
                exportToPath: exportOut,
                regenerate: regenerate,
                pageIndex: pageIdx,
                maxDimension: maxDim,
                mediaDir: mediaDir,
                db: db
            )
            if result.action == "replaced" || result.action == "regenerated" || result.action == "generated" {
                MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            }
            try fmt.emitObject(
                result,
                quietId: result.outputPath,
                title: "Document Cover (\(result.action.uppercased()))",
                fields: [
                    ("Document ID", result.documentID),
                    ("Title", result.documentTitle),
                    ("Action", result.action),
                    ("Dimensions", "\(result.widthPixels) × \(result.heightPixels) px"),
                    ("Size", formatBytes(result.sizeBytes)),
                    ("Output PNG", result.outputPath)
                ]
            )

        case "move", "mv":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard var doc = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            guard let rawDest = cmd.flag("to", "folder", "folder-id", "dest") ?? cmd.positional(3) else {
                throw MarginCLIError.usage("Usage: aexus-margin doc move <doc-id> --to <folder-id|folder-name|root>")
            }
            let resolvedFolderID = try resolveOptionalFolderID(raw: rawDest, in: db)
            doc.folderID = resolvedFolderID
            try db.upsertDocument(doc)
            let ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)

            struct DocMoveResult: Codable, Sendable {
                let documentID: String
                let title: String
                let folderID: String?
                let ipcSynced: Bool
            }
            let res = DocMoveResult(documentID: doc.id, title: doc.title, folderID: resolvedFolderID, ipcSynced: ipcSynced)
            try fmt.emitObject(
                res,
                quietId: doc.id,
                title: "Moved Document",
                fields: [
                    ("Document ID", doc.id),
                    ("Title", doc.title),
                    ("Target Folder", resolvedFolderID ?? "root"),
                    ("IPC Synced", "\(ipcSynced)")
                ]
            )

        case "rename", "set-title":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard let resolved = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            let joinedRest = cmd.positionals.dropFirst(3).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let newTitleRaw = cmd.flag("title", "name", "to") ?? (!joinedRest.isEmpty ? joinedRest : nil)
            guard let newTitle = newTitleRaw?.trimmingCharacters(in: .whitespacesAndNewlines), !newTitle.isEmpty else {
                throw MarginCLIError.usage("Usage: aexus-margin doc rename <doc-id> <new-title> (or --title <new-title>)")
            }
            let rename = try db.inTransaction { () throws -> (previousTitle: String, document: MarginDocument) in
                guard var current = db.getDocument(id: resolved.id) else {
                    throw MarginCLIError.notFound("Document '\(id)' is no longer available.")
                }
                let previousTitle = current.title
                if previousTitle != newTitle {
                    current.title = newTitle
                    // Core retitles every generated page/OCR index in the same transaction.
                    try db.upsertDocument(current)
                }
                return (previousTitle, db.getDocument(id: current.id) ?? current)
            }
            let oldTitle = rename.previousTitle
            let doc = rename.document
            let ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)

            struct DocRenameResult: Codable, Sendable {
                let documentID: String
                let previousTitle: String
                let title: String
                let ipcSynced: Bool
            }
            let res = DocRenameResult(documentID: doc.id, previousTitle: oldTitle, title: doc.title, ipcSynced: ipcSynced)
            try fmt.emitObject(
                res,
                quietId: doc.id,
                title: "Renamed Document",
                fields: [
                    ("Document ID", doc.id),
                    ("Old Title", oldTitle),
                    ("New Title", doc.title),
                    ("IPC Synced", "\(ipcSynced)")
                ]
            )

        case "tag", "tags", "tag-add", "tag-remove", "tag-set", "tag-clear":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard var doc = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            doc.tags = try applyTagMutation(existing: doc.tags, subcommand: sub, cmd: cmd)
            try db.upsertDocument(doc)
            let ipcSynced = MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)

            struct DocTagResult: Codable, Sendable {
                let documentID: String
                let title: String
                let tags: [String]
                let ipcSynced: Bool
            }
            let res = DocTagResult(documentID: doc.id, title: doc.title, tags: doc.tags, ipcSynced: ipcSynced)
            try fmt.emitObject(
                res,
                quietId: doc.tags.joined(separator: ","),
                title: "Document Tags — \(doc.title)",
                fields: [
                    ("Document ID", doc.id),
                    ("Tags", doc.tags.isEmpty ? "—" : doc.tags.map { "#\($0)" }.joined(separator: " ")),
                    ("IPC Synced", "\(ipcSynced)")
                ]
            )

        case "search", "find":
            try executeDocumentOrLibrarySearch(cmd: cmd, db: db, fmt: fmt, libraryWide: false)

        case "page-text", "text", "pages":
            let explicitDocumentID = try documentOptionValue(cmd, names: ["doc", "id"])
            let id: String
            let pagePosition: Int
            if let explicitDocumentID {
                let trimmed = explicitDocumentID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw MarginCLIError.usage("The document ID must not be empty.") }
                id = trimmed
                pagePosition = 2
            } else {
                let rescuedID = MarginCLISyncBridge.rescuePositionalFromBooleanFlags(
                    cmd: cmd, at: 2, booleanFlagNames: ["run-ocr", "ocr"]
                )
                id = try (rescuedID ?? cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id"))
                pagePosition = 3
            }
            guard cmd.positionals.count <= pagePosition + 1 else {
                throw MarginCLIError.usage("Usage: doc page-text <doc-id> [page-range], or doc page-text --doc <id> [page-range].")
            }
            guard let resolved = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            let prepared = try prepareDocumentPages(resolved, in: db)
            let doc = prepared.document
            let pageSpec = try documentPageSpecification(cmd, positional: cmd.positional(pagePosition))
            let pageIndices = try parsePageRange(spec: pageSpec, totalPages: doc.pageCount)
            let runLiveOCR = cmd.hasFlag("run-ocr", "ocr")
            let ocrLangs = cmd.csvFlags("lang", "languages")

            struct PageTextEntry: Codable, Sendable {
                let documentID: String
                let documentTitle: String
                let pageIndex: Int
                let pageNumber: Int
                let rawText: String
                let ocrText: String
                let combinedText: String
                let characterCount: Int
                let hasOCR: Bool
            }

            var entries: [PageTextEntry] = []
            for pIdx in pageIndices {
                let cached = db.getDocumentPageText(documentID: doc.id, pageIndex: pIdx)
                var raw = prepared.markdownText ?? cached?.rawText ?? ""
                var ocr = cached?.ocrText ?? ""
                if raw.isEmpty && prepared.markdownText == nil {
                    raw = MarginCLIDocInspector.extractSinglePageRawText(for: doc, pageIndex: pIdx)
                    if !raw.isEmpty {
                        try? db.upsertDocumentPageText(
                            documentID: doc.id,
                            documentTitle: doc.title,
                            pageIndex: pIdx,
                            rawText: raw,
                            ocrText: ocr
                        )
                    }
                }
                if runLiveOCR && ocr.isEmpty {
                    ocr = try recognizeDocumentPage(doc, pageIndex: pIdx, languages: ocrLangs, in: db)
                }
                let combined: String = {
                    if !raw.isEmpty && !ocr.isEmpty && raw != ocr {
                        return raw + "\n" + ocr
                    }
                    return !raw.isEmpty ? raw : ocr
                }()
                entries.append(
                    PageTextEntry(
                        documentID: doc.id,
                        documentTitle: doc.title,
                        pageIndex: pIdx,
                        pageNumber: pIdx + 1,
                        rawText: raw,
                        ocrText: ocr,
                        combinedText: combined,
                        characterCount: combined.count,
                        hasOCR: !ocr.isEmpty
                    )
                )
            }

            if entries.count == 1, let single = entries.first {
                try fmt.emitObject(
                    single,
                    quietId: single.combinedText,
                    title: "\(doc.title) — Page \(single.pageNumber) Text",
                    fields: [
                        ("Document ID", single.documentID),
                        ("Page", "P.\(single.pageNumber) (index \(single.pageIndex))"),
                        ("Characters", "\(single.characterCount)"),
                        ("Has OCR", "\(single.hasOCR)")
                    ],
                    sections: single.combinedText.isEmpty ? [] : [("Content", single.combinedText)]
                )
            } else {
                let rows = entries.map { e in
                    [
                        "P.\(e.pageNumber)",
                        "\(e.characterCount)",
                        e.hasOCR ? "YES" : "NO",
                        String(e.combinedText.replacingOccurrences(of: "\n", with: " ").prefix(60))
                    ]
                }
                try fmt.emitList(
                    entries,
                    quietIds: entries.map { "\($0.documentID)#p\($0.pageIndex)" },
                    headers: ["PAGE", "CHARS", "OCR", "PREVIEW"],
                    rows: rows,
                    emptyMessage: "No page text found.",
                    footer: "Extracted \(entries.count) page(s) from '\(doc.title)'."
                )
            }

        case "render-page", "render", "rasterize":
            let rescuedID = MarginCLISyncBridge.rescuePositionalFromBooleanFlags(
                cmd: cmd,
                at: 2,
                booleanFlagNames: ["with-annotations"]
            )
            let id = try (rescuedID ?? cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id"))
            guard let resolved = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            let doc = try prepareDocumentPages(resolved, in: db).document
            let pageIdx = try documentPageIndex(cmd, document: doc, defaultPage: 0)
            let requestedScale: Double
            if let raw = try documentOptionValue(cmd, names: ["scale"]) {
                guard let value = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                      value.isFinite, value > 0 else {
                    throw MarginCLIError.invalidInput("Invalid render scale '\(raw)'; expected a finite positive number.")
                }
                requestedScale = value
            } else {
                requestedScale = 2.0
            }
            // Match the renderer's effective range before formatting or converting values.
            let scale = CGFloat(max(0.5, min(4.0, requestedScale)))
            let scaleLabel = String(format: "%g", Double(scale))
            let theme: ThemePreset = try {
                guard let rawTheme = cmd.flag("theme", "preset") else { return .lightWhite }
                guard let parsed = MarginCLISyncBridge.parseThemePreset(rawTheme) else {
                    throw MarginCLIError.invalidInput("Invalid theme '\(rawTheme)'. Valid: \(ThemePreset.allCases.map(\.rawValue).joined(separator: " | "))")
                }
                return parsed
            }()
            let withAnnotations = cmd.hasFlag("with-annotations", "annotations")
            let cropRect = try cmd.codableRectFlag("rect", "crop", "bounds")
            let explicitSS = try MarginCLICommandsMindMapAndOutline.optionalStudySetID(cmd: cmd, db: db)

            let defaultOutPath = mediaDir.appendingPathComponent(
                "render_\(doc.id.prefix(8))_p\(pageIdx)_\(theme.rawValue)_\(scaleLabel)x.png"
            ).path
            let outPath = cmd.flag("out", "output").map(MarginCLIPaths.expand) ?? defaultOutPath
            let outURL = URL(fileURLWithPath: outPath)

            let rendered = try MarginCLIDocInspector.renderDocumentPagePNG(
                doc: doc,
                pageIndex: pageIdx,
                scale: scale,
                theme: theme,
                withAnnotations: withAnnotations,
                cropRect: cropRect,
                studySetID: explicitSS,
                db: db,
                destinationURL: outURL
            )
            try fmt.emitObject(
                rendered,
                quietId: rendered.outputPath,
                title: "Rendered Document Page PNG",
                fields: [
                    ("Document", "\(rendered.documentTitle) (\(rendered.documentID))"),
                    ("Page", "P.\(rendered.pageNumber) (index \(rendered.pageIndex))"),
                    ("Theme", rendered.theme),
                    ("Scale", String(format: "%.1fx (%d × %d px)", rendered.scale, rendered.widthPixels, rendered.heightPixels)),
                    ("Overlays", rendered.withAnnotations ? "\(rendered.excerptOverlayCount) excerpts · \(rendered.annotationOverlayCount) annotations" : "disabled"),
                    ("Size", formatBytes(rendered.sizeBytes)),
                    ("Output", rendered.outputPath)
                ]
            )

        case "ocr":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard let resolved = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            let doc = try prepareDocumentPages(resolved, in: db).document
            let langs = cmd.csvFlags("lang", "languages")
            let pageSpec = try documentPageSpecification(cmd)
            let pageIndices = try parsePageRange(spec: pageSpec, totalPages: doc.pageCount)

            struct OCRPageOutput: Codable, Sendable {
                let documentID: String
                let pageIndex: Int
                let characterCount: Int
                let text: String
            }
            var outputs: [OCRPageOutput] = []
            for pIdx in pageIndices {
                let text = try recognizeDocumentPage(doc, pageIndex: pIdx, languages: langs, in: db)
                outputs.append(OCRPageOutput(documentID: doc.id, pageIndex: pIdx, characterCount: text.count, text: text))
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            let rows = outputs.map { o in
                ["P.\(o.pageIndex + 1)", "\(o.characterCount)", o.text.replacingOccurrences(of: "\n", with: " ")]
            }
            try fmt.emitList(
                outputs,
                quietIds: outputs.map { "\($0.documentID)#p\($0.pageIndex)" },
                headers: ["PAGE", "CHARS", "RECOGNIZED TEXT"],
                rows: rows,
                emptyMessage: "No pages processed.",
                footer: "Vision OCR indexed \(outputs.count) page(s) into SQLite FTS5."
            )

        case "toc-add", "toc-insert", "toc-rename", "toc-delete", "toc-indent", "toc-outdent", "toc-reset":
            try MarginCLIDocumentTOCCommand.run(cmd: cmd, db: db, fmt: fmt)

        case "toc":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard let doc = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            let toc = try MarginCLIDocumentTOCCommand.effectiveTOC(for: doc, database: db)
            if cmd.hasFlag("import-to-mindmap", "import-map") {
                guard let ss = try resolveExplicitStudySetForDoc(cmd: cmd, doc: doc, db: db) else {
                    throw MarginCLIError.usage("TOC import into a mind map requires --studyset <id>. Create a study set explicitly before importing.")
                }
                let existingNodes = db.listNodes(studySetID: ss.id)
                let rootParentID = existingNodes.first(where: { $0.parentID == nil })?.id
                var generated: [MindMapNode] = []
                func spawn(_ items: [TOCItem], parentID: String?, depth: Int) {
                    for (idx, item) in items.enumerated() {
                        let n = MindMapNode(
                            studySetID: ss.id,
                            parentID: parentID,
                            title: item.title,
                            bodyText: "目录章节 · P.\(item.pageIndex + 1)",
                            documentID: doc.id,
                            pageIndex: item.pageIndex,
                            colorIndex: (depth * 2 + idx) % 16,
                            x: Double(120 + depth * 290),
                            y: Double(100 + generated.count * 104),
                            width: 242,
                            height: 78,
                            sortOrder: idx
                        )
                        generated.append(n)
                        spawn(item.children, parentID: n.id, depth: depth + 1)
                    }
                }
                spawn(toc, parentID: rootParentID, depth: 1)
                try db.inTransaction {
                    for n in generated { try db.upsertNode(n) }
                }
                MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            }
            var flatRows: [[String]] = []
            var flatIDs: [String] = []
            func walk(_ items: [TOCItem]) {
                for item in items {
                    let indent = String(repeating: "  ", count: item.level)
                    flatIDs.append(item.id)
                    flatRows.append([item.id, "P.\(item.pageIndex + 1)", "\(indent)\(item.title)"])
                    walk(item.children)
                }
            }
            walk(toc)
            try fmt.emitList(
                toc,
                quietIds: flatIDs,
                headers: ["ITEM ID", "PAGE", "OUTLINE / TOC TITLE"],
                rows: flatRows,
                emptyMessage: "The effective document table of contents is empty."
            )

        case "delete", "rm", "trash":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard var doc = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            let permanent = cmd.boolValue("permanent", "direct", "hard", "force")
                ?? cmd.hasFlag("permanent", "direct", "hard", "force")
            let fm = FileManager.default
            let wasManagedCopy = db.isPathInsideManagedStorage(doc.filePath)
            let managedCopyExistedBefore = wasManagedCopy && fm.fileExists(atPath: doc.filePath)
            let effectiveOriginalPath = doc.originalFilePath ?? (wasManagedCopy ? nil : doc.filePath)
            let originalExistedBefore = effectiveOriginalPath.map { fm.fileExists(atPath: $0) } ?? false
            if permanent {
                try db.deleteDocumentPermanently(id: doc.id)
            } else {
                doc.isTrashed = true
                doc.updatedAt = Date()
                try db.upsertDocument(doc)
            }
            let removedManagedCopy = permanent && managedCopyExistedBefore && !fm.fileExists(atPath: doc.filePath)
            let originalFilePreserved = effectiveOriginalPath.map { !originalExistedBefore || fm.fileExists(atPath: $0) } ?? true
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            struct DeleteResult: Codable {
                let deleted: Bool
                let id: String
                let title: String
                let permanent: Bool
                let trashed: Bool
                let removedManagedCopy: Bool
                let originalFilePath: String?
                let originalFilePreserved: Bool
            }
            let res = DeleteResult(
                deleted: true,
                id: doc.id,
                title: doc.title,
                permanent: permanent,
                trashed: !permanent,
                removedManagedCopy: removedManagedCopy,
                originalFilePath: effectiveOriginalPath,
                originalFilePreserved: originalFilePreserved
            )
            try fmt.emitObject(
                res,
                quietId: doc.id,
                title: permanent ? "Document Permanently Deleted" : "Document Moved to Trash",
                fields: [
                    ("ID", doc.id),
                    ("Title", doc.title),
                    ("Permanent", "\(permanent)"),
                    ("Removed Managed Copy", "\(removedManagedCopy)"),
                    ("Original File", effectiveOriginalPath ?? "—"),
                    ("Original Preserved", "\(originalFilePreserved)")
                ]
            )

        case "smart-crop", "crop":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard let resolved = resolveDocument(idOrPrefix: id, in: db), !resolved.isTrashed else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            let explicit = try documentBooleanOption(cmd, names: ["enable", "enabled", "on"])
            let doc = try db.inTransaction { () throws -> MarginDocument in
                guard let current = db.getDocument(id: resolved.id), !current.isTrashed else {
                    throw MarginCLIError.notFound("Document '\(id)' is no longer available.")
                }
                guard let saved = try db.updateDocumentSmartCrop(
                    documentID: current.id, enabled: explicit ?? !current.smartCropEnabled
                ) else {
                    throw MarginCLIError.notFound("Document '\(id)' is no longer available.")
                }
                return saved
            }
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                doc,
                quietId: doc.id,
                title: "Updated Document SmartCrop",
                fields: [("Document ID", doc.id), ("Title", doc.title), ("SmartCrop", doc.smartCropEnabled ? "ON" : "OFF")]
            )

        case "bookmarks", "bookmark-list":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard let doc = resolveDocument(idOrPrefix: id, in: db), !doc.isTrashed else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            struct BookmarkItem: Codable {
                let documentID: String
                let pageIndex: Int
                let pageNumber: Int
            }
            let items = doc.bookmarks.sorted().map { BookmarkItem(documentID: doc.id, pageIndex: $0, pageNumber: $0 + 1) }
            try fmt.emitList(
                items,
                quietIds: items.map { "\($0.pageIndex)" },
                headers: ["DOCUMENT", "PAGE INDEX", "PAGE"],
                rows: items.map { [$0.documentID, "\($0.pageIndex)", "P.\($0.pageNumber)"] },
                emptyMessage: "No bookmarks in '\(doc.title)'.",
                footer: "Bookmarks: \(items.count)."
            )

        case "bookmark", "bm":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard let resolved = resolveDocument(idOrPrefix: id, in: db), !resolved.isTrashed else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            let removing = try documentBooleanOption(cmd, names: ["remove", "delete"]) ?? false
            let update = try db.inTransaction { () throws -> (document: MarginDocument, changed: Bool) in
                guard var current = db.getDocument(id: resolved.id), !current.isTrashed else {
                    throw MarginCLIError.notFound("Document '\(id)' is no longer available.")
                }
                let pageIdx = try documentPageIndex(cmd, document: current, defaultPage: current.currentPage)
                let before = current.bookmarks
                if removing {
                    current.bookmarks.removeAll { $0 == pageIdx }
                } else if !current.bookmarks.contains(pageIdx) {
                    current.bookmarks.append(pageIdx)
                    current.bookmarks.sort()
                }
                guard current.bookmarks != before else { return (current, false) }
                try db.upsertDocument(current)
                return (db.getDocument(id: current.id) ?? current, true)
            }
            let doc = update.document
            if update.changed { MarginCLISyncBridge.notifyReload(db: db, cmd: cmd) }
            try fmt.emitObject(
                doc,
                quietId: doc.id,
                title: "Updated Document Bookmarks",
                fields: [("Document ID", doc.id), ("Bookmarks", doc.bookmarks.isEmpty ? "—" : doc.bookmarks.map { "P.\($0 + 1)" }.joined(separator: ", "))]
            )

        case "pin", "unpin":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard var doc = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            doc.isPinned = (sub == "unpin") ? false : (cmd.boolValue("pin", "pinned") ?? !doc.isPinned)
            try db.upsertDocument(doc)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                doc,
                quietId: doc.id,
                title: doc.isPinned ? "Pinned Document" : "Unpinned Document",
                fields: [("ID", doc.id), ("Title", doc.title), ("Pinned", "\(doc.isPinned)")]
            )

        case "restore", "untrash":
            let id = try cmd.requireID(at: 2, flags: ["doc", "id"], label: "doc-id")
            guard var doc = resolveDocument(idOrPrefix: id, in: db) else {
                throw MarginCLIError.notFound("Document '\(id)' not found.")
            }
            doc.isTrashed = false
            try db.upsertDocument(doc)
            MarginCLISyncBridge.notifyReload(db: db, cmd: cmd)
            try fmt.emitObject(
                doc,
                quietId: doc.id,
                title: "Document Restored",
                fields: [("ID", doc.id), ("Title", doc.title), ("Trashed", "false")]
            )

        default:
            throw MarginCLIError.usage(
                "Unknown 'doc' subcommand '\(sub)'. Use aexus-margin help doc to list document commands."
            )
        }
    }

    static func expandImportCandidateURLs(
        _ rawPaths: [String],
        providers: [any DocumentFormatProvider]
    ) throws -> [URL] {
        var out: [URL] = []
        var seen = Set<String>()
        func appendIfNew(_ url: URL) {
            if seen.insert(url.standardizedFileURL.path).inserted { out.append(url) }
        }
        for raw in rawPaths {
            let expanded = MarginCLIPaths.expand(raw)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) else {
                throw MarginCLIError.notFound("Document file does not exist at path: \(expanded)")
            }
            let url = URL(fileURLWithPath: expanded)
            // RTFD/iWork bundles are one document, never folders of unrelated assets.
            let isDocumentPackage = DocumentFormat.documentPackageExtensions.contains(url.pathExtension.lowercased())
            if isDir.boolValue && !isDocumentPackage {
                if let enumerator = FileManager.default.enumerator(
                    at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
                ) {
                    var subURLs: [URL] = []
                    for case let file as URL in enumerator {
                        let directory = (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                        let package = DocumentFormat.documentPackageExtensions.contains(file.pathExtension.lowercased())
                        if directory && package { enumerator.skipDescendants() }
                        guard !directory || package else { continue }
                        if providers.contains(where: { $0.supports(file) }) { subURLs.append(file) }
                    }
                    for file in subURLs.sorted(by: { $0.path < $1.path }) { appendIfNew(file) }
                }
            } else {
                guard providers.contains(where: { $0.supports(url) }) else {
                    throw MarginCLIError.invalidInput("Unsupported document type: \(url.lastPathComponent)")
                }
                appendIfNew(url)
            }
        }
        return out
    }

    private struct DocumentPageSourceVersion: Equatable {
        let nativeVersion: NativeReaderSourceVersion

        init(url: URL) throws {
            guard let version = NativeReaderSourceVersion(url: url) else {
                throw MarginCLIError.executionFailed("The document source is missing or is not a readable regular file.")
            }
            nativeVersion = version
        }

        var cacheIdentity: String { nativeVersion.cacheIdentity }
    }

    private static func imageSourceSignature(
        _ document: MarginDocument, version: DocumentPageSourceVersion
    ) -> String {
        "\(document.filePath)|\(version.cacheIdentity)|\(document.pageCount)"
    }

    /// Publishes a complete OCR result and the native reader's per-page revision together.
    private static func recognizeDocumentPage(
        _ document: MarginDocument, pageIndex: Int, languages: [String], in database: MarginDatabase
    ) throws -> String {
        let url = URL(fileURLWithPath: document.filePath)
        let version = try DocumentPageSourceVersion(url: url)
        let (text, _) = try MarginCLIDocInspector.runVisionOCR(
            doc: document, pageIndex: pageIndex, cropRect: nil, languages: languages
        )
        try database.inTransaction {
            guard let current = database.getDocument(id: document.id), !current.isTrashed,
                  current.filePath == document.filePath, current.format == document.format,
                  current.pageCount == document.pageCount,
                  try DocumentPageSourceVersion(url: url) == version else {
                throw MarginCLIError.executionFailed("The document changed during OCR; its previous page cache was retained.")
            }
            let signature = imageSourceSignature(current, version: version)
            let sourceKey = "reader.image.source.\(current.id)"
            if current.format == .image,
               let knownSignature = database.getSetting(forKey: sourceKey), knownSignature != signature {
                throw MarginCLIError.executionFailed("The image source revision changed during OCR; retry.")
            }
            let rawText = database.getDocumentPageText(documentID: current.id, pageIndex: pageIndex)?.rawText ?? ""
            try database.replaceDocumentPageText(
                documentID: current.id, pageIndex: pageIndex, rawText: rawText, ocrText: text
            )
            if current.format == .image {
                let pageKey = "reader.image.ocr.\(current.id).\(pageIndex)"
                database.setSetting(signature, forKey: sourceKey)
                database.setSetting(signature, forKey: pageKey)
                guard database.getSetting(forKey: sourceKey) == signature,
                      database.getSetting(forKey: pageKey) == signature else {
                    throw MarginCLIError.executionFailed("The OCR source revision could not be saved.")
                }
            }
            guard try DocumentPageSourceVersion(url: url) == version else {
                throw MarginCLIError.executionFailed("The document changed while saving OCR; retry.")
            }
        }
        return text
    }

    /// Match native reflow/frame pagination before using legacy imported metadata or cached chunks.
    private static func prepareDocumentPages(
        _ document: MarginDocument, in database: MarginDatabase
    ) throws -> (document: MarginDocument, markdownText: String?) {
        guard document.format == .markdown || document.format == .image else { return (document, nil) }
        let url = URL(fileURLWithPath: document.filePath)
        let version = try DocumentPageSourceVersion(url: url)
        let pageCount: Int
        let markdownText: String?
        if document.format == .markdown {
            pageCount = 1
            // A throwing decode distinguishes an empty document from a failed source read.
            markdownText = try UniversalDocumentConverter.decodeText(at: url)
        } else {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetCount(source) > 0 else {
                throw MarginCLIError.invalidInput("The image source has no readable frames.")
            }
            pageCount = CGImageSourceGetCount(source)
            markdownText = nil
        }
        guard try DocumentPageSourceVersion(url: url) == version else {
            throw MarginCLIError.executionFailed("The document changed while reading its pages; retry.")
        }
        let prepared = try database.inTransaction { () throws -> MarginDocument in
            guard var current = database.getDocument(id: document.id), !current.isTrashed,
                  current.filePath == document.filePath, current.format == document.format else {
                throw MarginCLIError.executionFailed("The document was removed or replaced; retry.")
            }
            guard try DocumentPageSourceVersion(url: url) == version else {
                throw MarginCLIError.executionFailed("The document changed before indexing; retry.")
            }
            let page = max(0, min(current.currentPage, pageCount - 1))
            let paginationChanged = current.pageCount != pageCount || current.currentPage != page
            if paginationChanged {
                current.pageCount = pageCount
                current.currentPage = page
                current.readingProgress = Double(page + 1) / Double(pageCount)
                try database.upsertDocument(current)
            }
            if let markdownText {
                let cached = database.getDocumentPageText(documentID: current.id, pageIndex: 0)
                if paginationChanged || cached?.rawText != markdownText {
                    try database.replaceDocumentPageTexts(
                        documentID: current.id,
                        pageTexts: [(pageIndex: 0, rawText: markdownText, ocrText: "")]
                    )
                }
            } else {
                // Share the native image reader's source identity to invalidate stale frame OCR.
                let signature = imageSourceSignature(current, version: version)
                let key = "reader.image.source.\(current.id)"
                let knownSignature = database.getSetting(forKey: key)
                if knownSignature != signature {
                    // An untracked legacy/import cache is not evidence that its source changed.
                    if knownSignature != nil {
                        try database.replaceDocumentPageTexts(documentID: current.id, pageTexts: [])
                    }
                    database.setSetting(signature, forKey: key)
                    guard database.getSetting(forKey: key) == signature else {
                        throw MarginCLIError.executionFailed("The image source revision could not be saved.")
                    }
                }
            }
            guard try DocumentPageSourceVersion(url: url) == version else {
                throw MarginCLIError.executionFailed("The document changed during indexing; retry.")
            }
            return database.getDocument(id: current.id) ?? current
        }
        return (prepared, markdownText)
    }

    /// Page selectors must never silently fall back to a different page.
    private static func documentOptionValue(_ cmd: MarginCLIParsedCommand, names: [String]) throws -> String? {
        for name in names where cmd.boolFlags.contains(name) {
            throw MarginCLIError.usage("--\(name) requires a value.")
        }
        let values = names.flatMap { cmd.flags[$0] ?? [] }
        guard values.count <= 1 else {
            throw MarginCLIError.usage("Provide one value for \(names.map { "--" + $0 }.joined(separator: " / ")).")
        }
        return values.first
    }

    /// These flags are boolean only in this command; tag removal also uses --remove.
    private static func documentBooleanOption(_ cmd: MarginCLIParsedCommand, names: [String]) throws -> Bool? {
        let keys = names.flatMap { [$0, "no-" + $0] }
        let supplied = keys.filter { cmd.flags[$0] != nil || cmd.boolFlags.contains($0) }
        guard !supplied.isEmpty else { return nil }
        guard supplied.count == 1, let key = supplied.first,
              (cmd.flags[key]?.count ?? 0) + (cmd.boolFlags.contains(key) ? 1 : 0) == 1 else {
            throw MarginCLIError.usage("Provide one boolean option for \(names.map { "--" + $0 }.joined(separator: " / ")).")
        }
        let name = key.hasPrefix("no-") ? String(key.dropFirst(3)) : key
        guard let value = cmd.boolValue(name) else {
            throw MarginCLIError.invalidInput("--\(key) expects true/false, yes/no, on/off, or 1/0.")
        }
        return value
    }

    private static func documentPageSpecification(
        _ cmd: MarginCLIParsedCommand, positional: String? = nil
    ) throws -> String {
        let explicit = try documentOptionValue(cmd, names: ["pages", "page", "p"])
        let all = try documentBooleanOption(cmd, names: ["all"]) ?? false
        guard !(explicit != nil && positional != nil),
              !(all && (explicit != nil || positional != nil)) else {
            throw MarginCLIError.usage("Choose one page selector: --all, --pages, --page, or a positional range.")
        }
        return all ? "all" : (explicit ?? positional ?? "0")
    }

    private static func documentPageIndex(
        _ cmd: MarginCLIParsedCommand, document: MarginDocument, defaultPage: Int
    ) throws -> Int {
        guard document.pageCount > 0 else {
            throw MarginCLIError.invalidInput("Document '\(document.id)' has no readable pages.")
        }
        let pageIndex: Int
        if let raw = try documentOptionValue(cmd, names: ["page", "p"]) {
            guard let value = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw MarginCLIError.invalidInput("Invalid page index '\(raw)'; expected a zero-based integer.")
            }
            pageIndex = value
        } else {
            pageIndex = defaultPage
        }
        guard (0..<document.pageCount).contains(pageIndex) else {
            throw MarginCLIError.invalidInput("Page index \(pageIndex) out of range 0..<\(document.pageCount).")
        }
        return pageIndex
    }

    private static func parsePageRange(spec: String, totalPages: Int) throws -> [Int] {
        guard totalPages > 0 else {
            throw MarginCLIError.invalidInput("The document has no readable pages.")
        }
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed == "all" { return Array(0..<totalPages) }
        guard !trimmed.isEmpty else {
            throw MarginCLIError.invalidInput("The page specification must not be empty.")
        }
        var pages = Set<Int>()
        for part in trimmed.split(separator: ",", omittingEmptySubsequences: false) {
            let range = part.trimmingCharacters(in: .whitespacesAndNewlines)
            let tokens = range.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard (1...2).contains(tokens.count),
                  tokens.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) }),
                  let first = Int(tokens[0]), let last = Int(tokens[tokens.count - 1]),
                  first <= last else {
                throw MarginCLIError.invalidInput("Invalid page range '\(range)'; expected an index or start-end.")
            }
            guard first < totalPages, last < totalPages else {
                throw MarginCLIError.invalidInput("Page range '\(range)' is outside 0..<\(totalPages).")
            }
            // Validate before enumeration: malformed/extreme ranges cannot walk beyond the document.
            pages.formUnion(first...last)
        }
        return pages.sorted()
    }

}
