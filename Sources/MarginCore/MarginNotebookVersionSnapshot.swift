import Foundation
import PDFKit
import XmindCore

public struct NotebookVersionOwner: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable { case study, document }
    public let kind: Kind
    public let id: String
    public init(kind: Kind, id: String) { self.kind = kind; self.id = id }
}

public struct NotebookVersionSnapshot: Sendable {
    public let owner: NotebookVersionOwner
    public let title: String
    public let records: [String: Data]
    /// Stable logical roles; the catalog supplies verified immutable media when restoring.
    public let assetFiles: [String: URL]

    public init(owner: NotebookVersionOwner, title: String, records: [String: Data], assetFiles: [String: URL]) {
        self.owner = owner; self.title = title; self.records = records; self.assetFiles = assetFiles
    }

    /// Original documents required by a portable version. Their contents belong to the
    /// document library and are never copied into each notebook version.
    public var referencedDocumentIDs: Set<String> {
        Set(records.compactMap { key, data -> String? in
            guard key.hasPrefix("document-ref/") else { return nil }
            return (try? JSONDecoder().decode(VersionDocumentRef.self, from: data))?.id
        })
    }

    public static func documentReference(_ data: Data, in database: MarginDatabase? = nil) throws -> MarginDocument {
        let ref = try JSONDecoder().decode(VersionDocumentRef.self, from: data)
        guard !ref.id.isEmpty, ref.pageCount >= 0, ref.occurrences == nil || ref.occurrences?.count == ref.pageCount else {
            throw NotebookVersionStateError.invalid("文档引用")
        }
        func url(_ locator: String?) throws -> URL? {
            guard let locator else { return nil }
            if let database { return try VersionDocumentRef.resolve(locator, in: database) }
            return locator.hasPrefix("file:/") ? URL(fileURLWithPath: String(locator.dropFirst(5))) : nil
        }
        let file = try url(ref.file), original = try url(ref.original)
        // A virtual PDF's physical base file is not its full reading document.
        let candidates = [file, ref.occurrences == nil ? original : nil].compactMap { $0 }
        let available = candidates.first { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        let filePath = (available ?? candidates.first)?.path ?? ""
        var doc = MarginDocument(id: ref.id, title: ref.title, filePath: filePath, format: ref.format, pageCount: ref.pageCount,
                                 originalFilePath: original?.path, mediaInfo: ref.mediaInfo)
        if let pages = ref.occurrences {
            doc.virtualPDF = .init(pages: pages.map {
                var entry = VirtualPDFPage(id: $0.id, documentID: $0.documentID, pageIndex: $0.pageIndex,
                                           sourceSelection: $0.selection, sourceOccurrenceID: $0.sourceOccurrence)
                entry.recoveredSourceNotes = $0.recovered
                entry.recoveredFoldIDs = $0.recoveredFolds.map(Set.init)
                return entry
            },
                                   basePDFPath: try url(ref.base)?.path)
        }
        return doc
    }
}

private struct VersionDocumentRef: Codable {
    struct Page: Codable {
        let id: UUID
        let documentID: String
        let pageIndex: Int
        let selection: VirtualPDFSelection?
        let sourceOccurrence: UUID?
        let recovered: Bool?
        let recoveredFolds: [UUID]?
    }
    let id: String
    let title: String
    let format: DocumentFormat
    let pageCount: Int
    let file: String
    let original: String?
    let base: String?
    let occurrences: [Page]?
    let mediaInfo: MediaDocumentInfo?
}

public enum NotebookVersionStateError: LocalizedError {
    case unavailable(String), invalid(String), conflict(String), missingAsset(String)
    public var errorDescription: String? {
        switch self {
        case .unavailable(let id): return "找不到该笔记本或所需源文档：\(id)"
        case .invalid(let item): return "版本内容不完整或与归属不符：\(item)"
        case .conflict(let hint): return "无法安全恢复：\(hint)"
        case .missingAsset(let role): return "版本缺少所需媒体：\(role)"
        }
    }
}

private struct DocumentNoteContents: Codable {
    var bookmarks: [Int]
    var bookmarkNotes: [String: String]
    var customTOC: [TOCItem]?
    var virtualTOC: TOCEnvelope?
    var layers: ReaderInkLayerState?
    var folds: [PDFReadingFold]?
    struct TOCEnvelope: Codable { var version: Int; var items: [TOCItem] }
}

/// Set iteration is process-randomized. Persist filter IDs as sorted arrays so unchanged
/// subscriptions have the same digest in the app, the CLI and a newly opened library.
private struct VersionLinks: Codable {
    struct Filter: Codable { var rects: [CodableRect]; var ids: [String] }
    struct Page: Codable {
        var source: String; var sourcePage: Int; var destination: String; var destinationPage: Int
        var occurrence: UUID; var scope: String; var filters: [Filter]
    }
    var pages: [Page]
    var members: [VirtualExcerptSyncArchive.Member]

    init(_ archive: VirtualExcerptSyncArchive) {
        pages = archive.pages.map { value in
            Page(source: value.sourceDocumentID, sourcePage: value.sourcePageIndex,
                 destination: value.destinationDocumentID, destinationPage: value.destinationPageIndex,
                 occurrence: value.occurrenceID, scope: value.studySetID,
                 filters: value.filters.map { .init(rects: $0.rects, ids: $0.excerptIDs.sorted()) })
        }.sorted { ($0.destination, $0.occurrence.uuidString) < ($1.destination, $1.occurrence.uuidString) }
        members = archive.members.sorted { $0.excerptID < $1.excerptID }
    }

    var archive: VirtualExcerptSyncArchive {
        .init(pages: pages.map { p in
            .init(sourceDocumentID: p.source, sourcePageIndex: p.sourcePage,
                  destinationDocumentID: p.destination, destinationPageIndex: p.destinationPage, occurrenceID: p.occurrence,
                  studySetID: p.scope, filters: p.filters.map { .init(rects: $0.rects, excerptIDs: Set($0.ids)) })
        }, members: members)
    }
}

private enum NotebookCodec {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    static func key(_ type: String, _ id: String) -> String {
        let encoded = Data(id.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
        return "\(type)/\(encoded)"
    }

    static let media = "aexus-version-asset:"
    static let cover = "mn4.studySet.coverPaletteIndex."

    static func nodeMedia(_ node: inout MindMapNode, handle: (String, inout String?) throws -> Void) rethrows {
        let role = key("node", node.id)
        try handle(role + "/image", &node.imagePath)
        try commentMedia(&node.comments, under: role, handle: handle)
    }

    static func commentMedia(_ comments: inout [CommentBlock], under role: String,
                             handle: (String, inout String?) throws -> Void) rethrows {
        for i in comments.indices { try handle(role + "/" + key("block", comments[i].id), &comments[i].imagePath) }
    }

    static func topicMedia(_ topic: inout Topic, handle: (String, inout String?) throws -> Void,
                           image: (String, inout Data?) throws -> Void) rethrows {
        let role = key("topic", topic.id.uuidString)
        try image(key("xmind-image", topic.id.uuidString), &topic.image)
        if case .object(var info)? = topic.extras["aexus.margin.nodeDetails"] {
            if case .string(let input)? = info["imagePath"] {
                var path: String? = input
                try handle(role + "/image", &path)
                info["imagePath"] = path.map(JSONValue.string)
            }
            if case .array(var comments)? = info["comments"] {
                for i in comments.indices {
                    guard case .object(var comment) = comments[i], case .string(let input)? = comment["imagePath"] else { continue }
                    var path: String? = input
                    let id: String
                    if case .string(let value)? = comment["id"] { id = value } else { id = String(i) }
                    try handle(role + "/" + key("block", id), &path)
                    comment["imagePath"] = path.map(JSONValue.string)
                    comments[i] = .object(comment)
                }
                info["comments"] = .array(comments)
            }
            topic.extras["aexus.margin.nodeDetails"] = .object(info)
        }
        for i in topic.children.indices { try topicMedia(&topic.children[i], handle: handle, image: image) }
    }
}

private struct VersionCapture {
    let db: MarginDatabase
    let owner: NotebookVersionOwner
    let allowMissingMedia: Bool
    var records: [String: Data] = ["format": Data("1".utf8)]
    var assets: [String: URL] = [:]
    var documents: Set<String> = []
    let encoder = NotebookCodec.encoder()

    mutating func put<T: Encodable>(_ value: T, at key: String) throws { records[key] = try encoder.encode(value) }

    mutating func media(_ role: String, _ path: inout String?) throws {
        guard let value = path, !value.isEmpty else { return }
        let url = URL(fileURLWithPath: value)
        guard allowMissingMedia || (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw NotebookVersionStateError.missingAsset(value)
        }
        assets[role] = url
        path = NotebookCodec.media + role
    }

    mutating func workbook(_ data: Data) throws {
        var book = try StudyXmindMigration.decodeWorkbook(data)
        book.metadata.removeValue(forKey: "activeSheetId")
        let names = book.resources.keys.sorted()
        try put(names, at: "xmind-resource-names")
        for name in names { records[NotebookCodec.key("xmind-resource", name)] = book.resources[name] }
        book.resources.removeAll()
        var images: [String: Data] = [:]
        for i in book.sheets.indices {
            for topic in book.sheets[i].allTopics {
                if case .object(let details)? = topic.extras["aexus.margin.nodeDetails"],
                   case .string(let id)? = details["documentID"] { documents.insert(id) }
            }
            try NotebookCodec.topicMedia(&book.sheets[i].root, handle: { role, path in try media(role, &path) }, image: { key, data in
                if let bytes = data { images[key] = bytes; data = nil }
            })
            for j in book.sheets[i].floating.indices {
                try NotebookCodec.topicMedia(&book.sheets[i].floating[j], handle: { role, path in try media(role, &path) }, image: { key, data in
                    if let bytes = data { images[key] = bytes; data = nil }
                })
            }
        }
        records.merge(images) { _, new in new }
        try put(book, at: "xmind")
    }

    mutating func capture() throws -> NotebookVersionSnapshot {
        let study = owner.kind == .study
        let scope = study ? owner.id : ""
        let excerpts: [Excerpt], marks: [PageAnnotation], papers: [PDFExtendedNote]
        let title: String
        if study {
            guard var set = db.getStudySet(id: owner.id) else { throw NotebookVersionStateError.unavailable(owner.id) }
            title = set.title
            documents.formUnion(set.documentIDs)
            for attached in set.attachedNotebooks ?? [] { documents.insert(attached.sourceDocumentID); documents.insert(attached.notebookDocumentID) }
            set.activeDocumentID = nil
            set.updatedAt = set.createdAt
            set.splitOrientation = .leftMapRightDoc
            set.splitRatio = 0.54
            set.viewMode = .splitDocAndMindMap
            set.isTrashed = false
            set.inkLayersByDocument = set.inkLayersByDocument?.mapValues { $0.preservingDisplay(from: .init()) }
            try put(set, at: "study")
            if let cover = db.getSetting(forKey: NotebookCodec.cover + scope) { try put(cover, at: "study-cover") }
            if let row = try db.studyMindMap(id: scope) { try workbook(row.payload) }
            excerpts = db.listExcerpts(studySetID: scope)
            marks = db.listAnnotations(studySetID: scope)
            papers = try db.listPDFExtendedNotes(studySetID: scope)
            for var node in db.listNodes(studySetID: scope) {
                node.updatedAt = node.createdAt
                if let doc = node.documentID { documents.insert(doc) }
                try NotebookCodec.nodeMedia(&node, handle: { role, path in try media(role, &path) })
                try put(node, at: NotebookCodec.key("node", node.id))
            }
            for frame in db.listFrames(studySetID: scope) { try put(frame, at: NotebookCodec.key("frame", frame.id)) }
            for link in db.listCrossLinks(studySetID: scope) { try put(link, at: NotebookCodec.key("link", link.id)) }
            for var card in db.listFlashcards(studySetID: scope) {
                if let doc = card.documentID { documents.insert(doc) }
                let key = NotebookCodec.key("card", card.id)
                try media(key + "/image", &card.imagePath)
                try put(card, at: key)
            }
            for log in db.listReviewLogs(studySetID: scope) { try put(log, at: NotebookCodec.key("log", log.id)) }
        } else {
            guard let doc = db.getDocument(id: owner.id) else { throw NotebookVersionStateError.unavailable(owner.id) }
            title = doc.title
            documents.insert(doc.id)
            let bookmarkNotes = Dictionary(uniqueKeysWithValues: Set(doc.bookmarks).compactMap { page in
                db.getSetting(forKey: MarginDocumentTOCResolver.bookmarkNoteKey(documentID: doc.id, pageIndex: page)).map { (String(page), $0) }
            })
            func toc<T: Decodable>(_ key: String, _ type: T.Type) throws -> T? {
                try db.getSetting(forKey: key).map { try JSONDecoder().decode(T.self, from: Data($0.utf8)) }
            }
            let data = try DocumentNoteContents(bookmarks: doc.bookmarks, bookmarkNotes: bookmarkNotes,
                                                customTOC: toc("custom_toc." + doc.id, [TOCItem].self),
                                                virtualTOC: toc(MarginDocumentTOCResolver.virtualTOCKey(for: doc.id), DocumentNoteContents.TOCEnvelope.self),
                                                layers: doc.inkLayers?.preservingDisplay(from: .init()), folds: doc.pdfReadingFolds)
            try put(data, at: "document")
            excerpts = db.listDocumentExcerpts(documentID: doc.id)
            marks = db.listDocumentAnnotations(documentID: doc.id)
            papers = try db.listPDFExtendedNotes(documentID: doc.id)
        }
        for var excerpt in excerpts {
            let key = NotebookCodec.key("excerpt", excerpt.id)
            documents.insert(excerpt.documentID)
            if let anchor = excerpt.attachedNotebookAnchor { documents.insert(anchor.sourceDocumentID) }
            excerpt.updatedAt = excerpt.createdAt
            try media(key + "/image", &excerpt.imagePath)
            try put(excerpt, at: key)
        }
        for mark in marks {
            documents.insert(mark.documentID)
            if let anchor = mark.attachedNotebookAnchor { documents.insert(anchor.sourceDocumentID) }
            try put(mark, at: NotebookCodec.key("annotation", mark.id))
        }
        for var note in papers {
            let key = NotebookCodec.key("paper", note.id)
            documents.insert(note.documentID)
            note.revision = 0
            try NotebookCodec.commentMedia(&note.blocks, under: key, handle: { role, path in try media(role, &path) })
            try put(note, at: key)
        }
        let links = try db.notebookVersionLinks(owner)
        for page in links.pages { documents.insert(page.sourceDocumentID); documents.insert(page.destinationDocumentID) }
        if !links.members.isEmpty || !links.pages.isEmpty { try put(VersionLinks(links), at: "virtual-links") }
        var pending = Array(documents)
        let ownedExcerpts = Set(excerpts.map(\.id))
        var visited: Set<String> = []
        while let id = pending.popLast() {
            guard visited.insert(id).inserted else { continue }
            guard let doc = db.getDocument(id: id) else { throw NotebookVersionStateError.unavailable(id) }
            let ref = VersionDocumentRef(doc, db: db, ownedExcerpts: ownedExcerpts)
            try put(ref, at: NotebookCodec.key("document-ref", id))
            for page in doc.virtualPDF?.pages ?? [] {
                if !visited.contains(page.documentID) { pending.append(page.documentID) }
                if let logical = page.sourceSelection?.documentID, !visited.contains(logical) { pending.append(logical) }
            }
        }
        return .init(owner: owner, title: title, records: records, assetFiles: assets)
    }
}

private extension VersionDocumentRef {
    init(_ doc: MarginDocument, db: MarginDatabase, ownedExcerpts: Set<String>) {
        id = doc.id; title = doc.title; format = doc.format; pageCount = doc.pageCount
        file = Self.locator(doc.filePath, in: db)
        original = doc.originalFilePath.map { Self.locator($0, in: db) }
        base = doc.virtualPDF?.basePDFPath.map { Self.locator($0, in: db) }
        occurrences = doc.virtualPDF?.pages.map { page in
            let selection = page.sourceSelection.map { value in
                VirtualPDFSelection(documentID: value.documentID, firstPage: value.firstPage, lastPage: value.lastPage,
                                    kind: value.kind, rects: value.rects, excerptIDs: value.excerptIDs.filter(ownedExcerpts.contains))
            }
            return .init(id: page.id, documentID: page.documentID, pageIndex: page.pageIndex,
                         selection: selection, sourceOccurrence: page.sourceOccurrenceID,
                         recovered: page.recoveredSourceNotes, recoveredFolds: page.recoveredFoldIDs?.sorted { $0.uuidString < $1.uuidString })
        }
        mediaInfo = doc.mediaInfo
    }

    static func locator(_ path: String, in db: MarginDatabase) -> String {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        for (label, base) in [("managed:", db.managedDocumentsDirectory), ("media:", db.mediaDirectoryURL)] {
            let prefix = base.standardizedFileURL.path + "/"
            if url.path.hasPrefix(prefix) { return label + String(url.path.dropFirst(prefix.count)) }
        }
        return "file:" + url.path
    }

    static func resolve(_ locator: String, in db: MarginDatabase) throws -> URL? {
        if locator.isEmpty { return nil }
        // A whole-library move retains immutable, hash-addressed version records.
        // Their source hints can be resolved in the new library without rehashing history.
        if let relative = db.getSetting(forKey: LibraryBackupPaths.aliasKey(locator)) {
            guard LibraryBackupPaths.valid(relative) else { throw NotebookVersionStateError.invalid("历史文档位置") }
            let root = MarginWholeLibraryBackup.storageRoot(for: db)
            return root.appendingPathComponent(relative).standardizedFileURL
        }
        if locator.hasPrefix("file:/") { return URL(fileURLWithPath: String(locator.dropFirst(5))) }
        for (key, base) in [("managed:", db.managedDocumentsDirectory), ("media:", db.mediaDirectoryURL)] where locator.hasPrefix(key) {
            let suffix = String(locator.dropFirst(key.count))
            let url = base.appendingPathComponent(suffix).standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(base.standardizedFileURL.resolvingSymlinksInPath().path + "/") else {
                throw NotebookVersionStateError.invalid("文档路径")
            }
            return url
        }
        throw NotebookVersionStateError.invalid("文档位置")
    }
}

public extension MarginDatabase {
    func captureNotebookState(for owner: NotebookVersionOwner, allowMissingMedia: Bool = false) throws -> NotebookVersionSnapshot {
        guard !owner.id.isEmpty else { throw NotebookVersionStateError.invalid("空归属") }
        return try withReadSnapshot {
            var capture = VersionCapture(db: self, owner: owner, allowMissingMedia: allowMissingMedia)
            return try capture.capture()
        }
    }
}


private struct VersionRestore {
    let db: MarginDatabase
    let snapshot: NotebookVersionSnapshot
    let decoder = NotebookCodec.decoder()
    var owner: NotebookVersionOwner { snapshot.owner }
    var scope: String { owner.kind == .study ? owner.id : "" }
    var currentDocs: [String: MarginDocument] = [:]
    var refs: [String: VersionDocumentRef] = [:]
    /// Only virtual/reordered documents require a mapping.
    var positions: [String: [Int: Int]] = [:]

    func value<T: Decodable>(_ key: String, _ type: T.Type) throws -> T? {
        try snapshot.records[key].map { try decoder.decode(type, from: $0) }
    }

    func rows<T: Decodable & Identifiable>(_ type: T.Type, _ category: String) throws -> [T] where T.ID == String {
        try snapshot.records.keys.filter { $0.hasPrefix(category + "/") }.sorted().map { key in
            let record = try decoder.decode(type, from: snapshot.records[key]!)
            guard key == NotebookCodec.key(category, record.id), !record.id.isEmpty else { throw NotebookVersionStateError.invalid(key) }
            return record
        }
    }

    mutating func prepareSources() throws {
        for (key, bytes) in snapshot.records where key.hasPrefix("document-ref/") {
            let ref = try decoder.decode(VersionDocumentRef.self, from: bytes)
            guard !ref.id.isEmpty, key == NotebookCodec.key("document-ref", ref.id), ref.pageCount >= 0 else {
                throw NotebookVersionStateError.invalid(key)
            }
            refs[ref.id] = ref
            let isOwner = owner.kind == .document && ref.id == owner.id
            let current: MarginDocument
            if var stored = db.getDocument(id: ref.id) {
                guard stored.format == ref.format else { throw NotebookVersionStateError.conflict("文档格式已改变：\(ref.title)") }
                var needsUpsert = false
                if isOwner && stored.isTrashed {
                    stored.isTrashed = false
                    needsUpsert = true
                }
                if isOwner && stored.title != ref.title {
                    stored.title = ref.title
                    needsUpsert = true
                }
                if needsUpsert { try db.upsertDocument(stored) }
                current = stored
            } else {
                let candidates = try [ref.file, ref.occurrences == nil ? ref.original : nil].compactMap { $0 }.compactMap { try VersionDocumentRef.resolve($0, in: db) }
                guard let url = candidates.first(where: { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }) else {
                    throw NotebookVersionStateError.unavailable(ref.title)
                }
                if ref.format == .pdf, PDFDocument(url: url)?.pageCount != ref.pageCount {
                    throw NotebookVersionStateError.conflict("源 PDF 的页数已改变：\(ref.title)")
                }
                var reattached = try NotebookVersionSnapshot.documentReference(bytes, in: db)
                reattached.filePath = url.path
                reattached.fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                current = reattached
                try db.upsertDocument(current)
            }
            currentDocs[ref.id] = current
            if let captured = ref.occurrences {
                guard let live = current.virtualPDF?.pages, captured.count == ref.pageCount else {
                    throw NotebookVersionStateError.conflict("虚拟页清单已被替换：\(ref.title)")
                }
                var byID: [UUID: Int] = [:]
                for (index, page) in live.enumerated() {
                    guard byID.updateValue(index, forKey: page.id) == nil else { throw NotebookVersionStateError.invalid("虚拟页标识重复") }
                }
                var map: [Int: Int] = [:]
                for (old, page) in captured.enumerated() {
                    if let new = byID[page.id], live[new].documentID == page.documentID, live[new].pageIndex == page.pageIndex {
                        map[old] = new
                    }
                }
                positions[ref.id] = map
            } else if let live = current.virtualPDF?.pages {
                var map: [Int: Int] = [:]
                for (i, p) in live.enumerated() where p.documentID == ref.id && p.sourceSelection == nil && map[p.pageIndex] == nil {
                    map[p.pageIndex] = i
                }
                positions[ref.id] = map
            } else if current.pageCount != ref.pageCount {
                throw NotebookVersionStateError.conflict("源文档的分页不同：\(ref.title)")
            }
        }
    }

    func page(_ index: Int, in docID: String) throws -> Int {
        guard let doc = currentDocs[docID], let ref = refs[docID], (0..<ref.pageCount).contains(index) else {
            throw NotebookVersionStateError.invalid("缺少源页 \(docID) · \(index)")
        }
        let mapped = positions[docID].map { $0[index] } ?? index
        guard let mapped, (0..<doc.pageCount).contains(mapped) else {
            throw NotebookVersionStateError.conflict("版本引用的第 \(index + 1) 页已移除或替换：\(doc.title)")
        }
        return mapped
    }

    func attached(_ anchor: AttachedNotebookAnchor?) throws -> AttachedNotebookAnchor? {
        guard let anchor else { return nil }
        let index = try page(anchor.sourcePageIndex, in: anchor.sourceDocumentID)
        let source = currentDocs[anchor.sourceDocumentID]!
        if let id = anchor.virtualPageID, source.virtualPDF?.pages[index].id != id {
            throw NotebookVersionStateError.conflict("附属笔记本的原页已改变")
        }
        return .init(source: source, pageIndex: index)
    }

    func media(_ role: String, _ path: inout String?) throws {
        guard let token = path, !token.isEmpty else { return }
        guard token == NotebookCodec.media + role, let url = snapshot.assetFiles[role], url.isFileURL,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw NotebookVersionStateError.missingAsset(role)
        }
        path = url.path
    }

    func owned(_ scopeID: String, docID: String? = nil) throws {
        guard scopeID == scope, owner.kind == .study || docID == owner.id else { throw NotebookVersionStateError.invalid("记录属于其他笔记本") }
        if let docID, currentDocs[docID] == nil { throw NotebookVersionStateError.unavailable(docID) }
    }

    /// IDs are globally unique across owners in the live tables.
    func checkIDs(_ ids: [String], table: String, documentColumn: Bool = false) throws {
        let columns = documentColumn ? "study_set_id,document_id" : "study_set_id"
        for id in ids {
            if let row = try db.virtualExcerptSQL("SELECT \(columns) FROM \(table) WHERE id=?", [id]).first,
               row[0] != scope || (owner.kind == .document && (!documentColumn || row[1] != owner.id)) {
                throw NotebookVersionStateError.conflict("记录标识已被其他笔记本使用：\(id)")
            }
        }
    }

    func workbook() throws -> Data? {
        guard var book = try value("xmind", Workbook.self) else { return nil }
        guard !book.sheets.isEmpty else { throw NotebookVersionStateError.invalid("空脑图") }
        let names = try value("xmind-resource-names", [String].self) ?? []
        for name in names {
            guard let data = snapshot.records[NotebookCodec.key("xmind-resource", name)] else {
                throw NotebookVersionStateError.missingAsset(name)
            }
            book.resources[name] = data
        }
        func process(_ topic: inout Topic) throws {
            try NotebookCodec.topicMedia(&topic, handle: media, image: { key, data in data = snapshot.records[key] })
            func remap(_ t: inout Topic) throws {
                if case .object(var details)? = t.extras["aexus.margin.nodeDetails"],
                   case .string(let doc)? = details["documentID"], case .number(let n)? = details["pageIndex"],
                   let old = Int(exactly: n), refs[doc] != nil {
                    details["pageIndex"] = .number(Double(try page(old, in: doc)))
                    t.extras["aexus.margin.nodeDetails"] = .object(details)
                }
                for i in t.children.indices { try remap(&t.children[i]) }
            }
            try remap(&topic)
        }
        for i in book.sheets.indices {
            try process(&book.sheets[i].root)
            for j in book.sheets[i].floating.indices { try process(&book.sheets[i].floating[j]) }
        }
        if let current = try db.studyMindMap(id: scope),
           let active = try StudyXmindMigration.decodeWorkbook(current.payload).metadata["activeSheetId"],
           case .string(let id) = active, book.sheets.contains(where: { $0.id == UUID(uuidString: id) || $0.foreignID == id }) {
            book.metadata["activeSheetId"] = active
        }
        return try NotebookCodec.encoder().encode(book)
    }

    func sameSharedContent(_ a: Excerpt, _ b: Excerpt) -> Bool {
        let equalImage: Bool
        switch (a.imagePath, b.imagePath) {
        case (nil, nil): equalImage = true
        case (let x?, let y?): equalImage = x == y || FileManager.default.contentsEqual(atPath: x, andPath: y)
        default: equalImage = false
        }
        return a.kind == b.kind && a.text == b.text && a.ocrText == b.ocrText && equalImage && a.rects == b.rects &&
            a.colorIndex == b.colorIndex && a.clozeSpans == b.clozeSpans && a.tags == b.tags && a.isEmphasis == b.isEmphasis &&
            a.commentText == b.commentText && a.mediaRange == b.mediaRange
    }

    func guardExternalGroups(_ desired: VirtualExcerptSyncArchive, excerpts: [Excerpt]) throws {
        guard owner.kind == .document else { return }
        let current = try db.notebookVersionLinks(owner)
        let oldGroups = Dictionary(grouping: current.members, by: \.groupID)
        let newGroups = Dictionary(grouping: desired.members, by: \.groupID)
        let byID = Dictionary(uniqueKeysWithValues: excerpts.map { ($0.id, $0) })
        for group in Set(oldGroups.keys).union(newGroups.keys) {
            let foreign = try db.virtualExcerptSQL("""
                SELECT excerpt_id,is_origin FROM virtual_excerpt_members WHERE study_set_id='' AND group_id=? AND document_id<>?
                """, [group, owner.id])
            let members = newGroups[group, default: []]
            if foreign.isEmpty {
                if !members.isEmpty && !members.contains(where: \.isOrigin) {
                    throw NotebookVersionStateError.conflict("关联摘录的来源笔记本缺失或被替换：\(group)")
                }
                continue
            }
            let haveOriginOutside = foreign.contains { $0[1] == "1" }
            if haveOriginOutside == members.contains(where: \.isOrigin) {
                throw NotebookVersionStateError.conflict("其他笔记本的摘录归属已改变：\(group)")
            }
            for member in members {
                guard let target = byID[member.excerptID] else { throw NotebookVersionStateError.invalid("关联摘录缺失") }
                for item in foreign {
                    guard let external = db.getExcerpt(id: item[0]), sameSharedContent(target, external) else {
                        throw NotebookVersionStateError.conflict("其他文档中的关联摘录已修改：\(group)")
                    }
                }
            }
        }
    }

    func restoredLinks() throws -> VirtualExcerptSyncArchive {
        var result = try value("virtual-links", VersionLinks.self)?.archive ?? .init(pages: [], members: [])
        for i in result.pages.indices {
            var p = result.pages[i]
            try owned(p.studySetID, docID: p.destinationDocumentID)
            p.destinationPageIndex = try page(p.destinationPageIndex, in: p.destinationDocumentID)
            p.sourcePageIndex = try page(p.sourcePageIndex, in: p.sourceDocumentID)
            guard currentDocs[p.destinationDocumentID]?.virtualPDF?.pages[p.destinationPageIndex].id == p.occurrenceID else {
                throw NotebookVersionStateError.conflict("关联摘录的目标虚拟页已替换")
            }
            result.pages[i] = p
        }
        for i in result.members.indices {
            try owned(result.members[i].studySetID, docID: result.members[i].documentID)
            result.members[i].pageIndex = try page(result.members[i].pageIndex, in: result.members[i].documentID)
        }
        return result
    }

    func clearRows() throws {
        if owner.kind == .study {
            for table in ["margin_fts", "virtual_excerpt_members", "virtual_excerpt_pages", "page_annotations", "excerpts",
                          "mindmap_nodes", "mindmap_frames", "cross_links", "flashcards", "review_logs"] {
                _ = try db.virtualExcerptSQL("DELETE FROM \(table) WHERE study_set_id=?", [owner.id])
            }
        } else {
            _ = try db.virtualExcerptSQL("""
                DELETE FROM margin_fts WHERE study_set_id='' AND document_id=? AND entity_kind IN ('excerpt','ocrText')
                AND entity_id IN (SELECT id FROM excerpts WHERE study_set_id='' AND document_id=?)
                """, [owner.id, owner.id])
            for (table, column) in [("virtual_excerpt_pages","destination_doc"), ("virtual_excerpt_members","document_id"),
                                    ("page_annotations","document_id"), ("excerpts","document_id")] {
                _ = try db.virtualExcerptSQL("DELETE FROM \(table) WHERE study_set_id='' AND \(column)=?", [owner.id])
            }
        }
    }

    func writeStudy() throws {
        guard var study = try value("study", StudySet.self), study.id == owner.id,
              study.documentIDs.allSatisfy({ currentDocs[$0] != nil }) else { throw NotebookVersionStateError.invalid("学习集") }
        let live = db.getStudySet(id: study.id)
        study.activeDocumentID = live?.activeDocumentID.flatMap { study.documentIDs.contains($0) ? $0 : nil } ?? study.documentIDs.first
        if let live {
            study.updatedAt = live.updatedAt
            study.splitRatio = live.splitRatio; study.splitOrientation = live.splitOrientation; study.viewMode = live.viewMode
            for (id, state) in study.inkLayersByDocument ?? [:] {
                if let display = live.inkLayersByDocument?[id] { study.inkLayersByDocument?[id] = state.preservingDisplay(from: display) }
            }
        }
        for pair in study.attachedNotebooks ?? [] where positions[pair.sourceDocumentID] != nil || positions[pair.notebookDocumentID] != nil {
            guard let sourceRef = refs[pair.sourceDocumentID], let notebookRef = refs[pair.notebookDocumentID] else {
                throw NotebookVersionStateError.invalid("附属笔记本来源")
            }
            for old in 0..<notebookRef.pageCount {
                guard let sourcePage = pair.sourcePage(for: old), sourcePage < sourceRef.pageCount else { continue }
                if try page(sourcePage, in: sourceRef.id) - page(old, in: notebookRef.id) != pair.pageOffset {
                    throw NotebookVersionStateError.conflict("附属笔记本的对应页已重新排列")
                }
            }
        }
        study.isTrashed = false
        try db.upsertStudySet(study)
        let key = NotebookCodec.cover + study.id
        if let color = try value("study-cover", String.self) { try db.setSettingChecked(color, forKey: key) } else { try db.removeSetting(forKey: key) }
    }

    func writeDocument() throws {
        guard var doc = currentDocs[owner.id], var contents = try value("document", DocumentNoteContents.self) else {
            throw NotebookVersionStateError.invalid("文档笔记本")
        }
        let oldBookmarks = doc.bookmarks
        doc.inkLayers = contents.layers.map { current in doc.inkLayers.map { current.preservingDisplay(from: $0) } ?? current }
        doc.pdfReadingFolds = try contents.folds?.map { fold in
            var f = fold
            f.bands = try f.bands.map { .init(pageIndex: try page($0.pageIndex, in: doc.id), from: $0.from, to: $0.to) }
            return f
        }
        doc.bookmarks = try contents.bookmarks.map { try page($0, in: doc.id) }
        doc.isTrashed = false
        try db.upsertDocument(doc)
        for old in oldBookmarks { try db.removeSetting(forKey: MarginDocumentTOCResolver.bookmarkNoteKey(documentID: doc.id, pageIndex: old)) }
        for (index, text) in contents.bookmarkNotes {
            guard let old = Int(index), contents.bookmarks.contains(old) else { throw NotebookVersionStateError.invalid("书签备注") }
            try db.setSettingChecked(text, forKey: MarginDocumentTOCResolver.bookmarkNoteKey(documentID: doc.id, pageIndex: try page(old, in: doc.id)))
        }
        func toc(_ items: [TOCItem]) throws -> [TOCItem] {
            try items.map { item in var v = item; v.pageIndex = try page(item.pageIndex, in: doc.id); v.children = try toc(item.children); return v }
        }
        let virtual = MarginDocumentTOCResolver.virtualTOCKey(for: doc.id)
        if var envelope = contents.virtualTOC {
            envelope.items = try toc(envelope.items)
            try db.setSettingChecked(String(decoding: try NotebookCodec.encoder().encode(envelope), as: UTF8.self), forKey: virtual)
        } else { try db.removeSetting(forKey: virtual) }
        let custom = "custom_toc." + doc.id
        if let items = contents.customTOC {
            contents.customTOC = try toc(items)
            try db.setSettingChecked(String(decoding: try NotebookCodec.encoder().encode(contents.customTOC), as: UTF8.self), forKey: custom)
        } else { try db.removeSetting(forKey: custom) }
    }

    mutating func restore() throws {
        guard snapshot.records["format"] == Data("1".utf8), !owner.id.isEmpty else { throw NotebookVersionStateError.invalid("版本格式") }
        try prepareSources()
        var excerpts = try rows(Excerpt.self, "excerpt")
        var marks = try rows(PageAnnotation.self, "annotation")
        var notes = try rows(PDFExtendedNote.self, "paper")
        var nodes = try rows(MindMapNode.self, "node")
        let frames = try rows(MindMapFrame.self, "frame"), links = try rows(CrossLink.self, "link")
        var cards = try rows(Flashcard.self, "card")
        let logs = try rows(ReviewLog.self, "log")
        if owner.kind == .document && (!nodes.isEmpty || !frames.isEmpty || !links.isEmpty || !cards.isEmpty || !logs.isEmpty || snapshot.records["xmind"] != nil) {
            throw NotebookVersionStateError.invalid("文档笔记本不拥有学习集记录")
        }
        for i in excerpts.indices {
            try owned(excerpts[i].studySetID, docID: excerpts[i].documentID)
            let targetPage = try page(excerpts[i].pageIndex, in: excerpts[i].documentID)
            excerpts[i].pageIndex = targetPage
            excerpts[i].textGeometryAnchor?.sectionIndex = targetPage
            excerpts[i].attachedNotebookAnchor = try attached(excerpts[i].attachedNotebookAnchor)
            try media(NotebookCodec.key("excerpt", excerpts[i].id) + "/image", &excerpts[i].imagePath)
        }
        for i in marks.indices {
            try owned(marks[i].studySetID, docID: marks[i].documentID)
            let targetPage = try page(marks[i].pageIndex, in: marks[i].documentID)
            marks[i].pageIndex = targetPage
            marks[i].textGeometryAnchor?.sectionIndex = targetPage
            marks[i].attachedNotebookAnchor = try attached(marks[i].attachedNotebookAnchor)
        }
        for i in notes.indices {
            try owned(notes[i].studySetID, docID: notes[i].documentID)
            notes[i].pageIndex = try page(notes[i].pageIndex, in: notes[i].documentID)
            try NotebookCodec.commentMedia(&notes[i].blocks, under: NotebookCodec.key("paper", notes[i].id), handle: media)
        }
        for i in nodes.indices {
            try owned(nodes[i].studySetID, docID: nodes[i].documentID)
            if let index = nodes[i].pageIndex, let source = nodes[i].documentID { nodes[i].pageIndex = try page(index, in: source) }
            try NotebookCodec.nodeMedia(&nodes[i], handle: media)
        }
        for frame in frames { try owned(frame.studySetID) }
        for link in links { try owned(link.studySetID) }
        for i in cards.indices {
            try owned(cards[i].studySetID, docID: cards[i].documentID)
            if let index = cards[i].pageIndex, let source = cards[i].documentID { cards[i].pageIndex = try page(index, in: source) }
            try media(NotebookCodec.key("card", cards[i].id) + "/image", &cards[i].imagePath)
        }
        for log in logs { try owned(log.studySetID) }
        try checkIDs(excerpts.map(\.id), table: "excerpts", documentColumn: true)
        try checkIDs(marks.map(\.id), table: "page_annotations", documentColumn: true)
        for (table, ids) in [("mindmap_nodes",nodes.map(\.id)), ("mindmap_frames",frames.map(\.id)),
                             ("cross_links",links.map(\.id)), ("flashcards",cards.map(\.id)), ("review_logs",logs.map(\.id))] {
            try checkIDs(ids, table: table)
        }
        let sync = try restoredLinks()
        try guardExternalGroups(sync, excerpts: excerpts)
        let native = owner.kind == .study ? try workbook() : nil
        try clearRows()
        if owner.kind == .study { try writeStudy() } else { try writeDocument() }
        for row in excerpts { try db.writeExcerptRow(row) }
        for row in marks { try db.upsertAnnotation(row) }
        for row in nodes { try db.upsertNode(row) }
        for row in frames { try db.upsertFrame(row) }
        for row in links { try db.upsertCrossLink(row) }
        for row in cards { try db.upsertFlashcard(row) }
        for row in logs { try db.insertReviewLog(row) }
        if !sync.members.isEmpty || !sync.pages.isEmpty { try db.restoreNotebookVersionLinks(sync, owner: owner) }
        try db.replaceNotebookVersionPapers(notes, owner: owner)
        if owner.kind == .study { try db.restoreNotebookWorkbook(native, id: owner.id) }
        try db.advanceNotebookRestoreGeneration(owner)
    }
}

public extension MarginDatabase {
    func notebookRestoreKey(_ owner: NotebookVersionOwner) -> String { "notebook.restore/\(owner.kind.rawValue)/" + owner.id }
    func notebookRestoreGeneration(for owner: NotebookVersionOwner) -> String? { getSetting(forKey: notebookRestoreKey(owner)) }

    func restoreNotebookState(_ snapshot: NotebookVersionSnapshot) throws {
        try inTransaction {
            let active = snapshot.owner.kind == .study ? getStudySet(id: snapshot.owner.id)?.isTrashed == false :
                getDocument(id: snapshot.owner.id)?.isTrashed == false
            if active, let current = try? captureNotebookState(for: snapshot.owner), current.records == snapshot.records,
               Set(current.assetFiles.keys) == Set(snapshot.assetFiles.keys),
               current.assetFiles.allSatisfy({ role, url in
                   guard let other = snapshot.assetFiles[role] else { return false }
                   return url == other || FileManager.default.contentsEqual(atPath: url.path, andPath: other.path)
               }) { return }
            var state = VersionRestore(db: self, snapshot: snapshot)
            try state.restore()
        }
    }
}

private extension MarginDatabase {
    func advanceNotebookRestoreGeneration(_ owner: NotebookVersionOwner) throws {
        try setSettingChecked(UUID().uuidString, forKey: notebookRestoreKey(owner))
        // The offline stacks live in SQLite even when the CLI is not running.
        // Drop only this owner's old entries and any large payloads they retained.
        for key in ["cli.undo_stack_v1", "cli.redo_stack_v1"] {
            guard let raw = getSetting(forKey: key),
                  let entries = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [[String: Any]] else { continue }
            var kept: [[String: Any]] = []
            for entry in entries {
                let scope = entry["studySetID"] as? String
                let affected = owner.kind == .study ? scope == owner.id : scope == "" && entry["documentID"] as? String == owner.id
                if affected, let id = entry["id"] as? String {
                    try removeSetting(forKey: "cli.undo_workbook." + id)
                    try removeSetting(forKey: "cli.undo_extended_note." + id)
                } else { kept.append(entry) }
            }
            if kept.count < entries.count {
                if kept.isEmpty { try removeSetting(forKey: key) }
                else { try setSettingChecked(String(decoding: try JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys]), as: UTF8.self), forKey: key) }
            }
        }
    }
}

