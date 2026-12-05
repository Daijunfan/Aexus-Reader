import CryptoKit
import Foundation
import PDFKit
import SQLite3
import Darwin

public enum LibraryBackupMode: String, Codable, CaseIterable, Sendable {
    case full, studyDocuments, notesOnly, notesAndHistory
}

public struct LibraryBackupFile: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case document, media }
    public let relativePath: String
    public let isDirectory: Bool
    public let kind: Kind

    public init(relativePath: String, isDirectory: Bool, kind: Kind) {
        self.relativePath = relativePath
        self.isDirectory = isDirectory
        self.kind = kind
    }
}

public struct LibraryBackupInventory: Codable, Equatable, Sendable {
    public let snapshotID: UUID
    public let mode: LibraryBackupMode
    public let counts: [String: Int]
    public let sourceDocumentIDs: [String]
    public let omittedSourceDocumentIDs: [String]
    public let files: [LibraryBackupFile]

    public init(mode: LibraryBackupMode, counts: [String: Int], sourceDocumentIDs: [String],
                omittedSourceDocumentIDs: [String], files: [LibraryBackupFile], snapshotID: UUID = UUID()) {
        self.snapshotID = snapshotID
        self.mode = mode
        self.counts = counts
        self.sourceDocumentIDs = sourceDocumentIDs
        self.omittedSourceDocumentIDs = omittedSourceDocumentIDs
        self.files = files
    }
}

public struct LibraryBackupCapture: Sendable {
    public let databaseURL: URL
    public let inventory: LibraryBackupInventory
    /// Every key is a safe inventory path. URLs are used by the packager only.
    public let sources: [String: URL]
}

public enum WholeLibraryBackupError: LocalizedError {
    case database(String), invalid(String), missing(String), conflict(String)

    public var errorDescription: String? {
        switch self {
        case .database(let message): return "资料库快照失败：\(message)"
        case .invalid(let item): return "资料库备份数据无效：\(item)"
        case .missing(let item): return "无法读取资料库中引用的文件：\(item)"
        case .conflict(let item): return "备份位置与资料库或源文件冲突：\(item)"
        }
    }
}

public enum MarginWholeLibraryBackup {
    public static func isValidRelativePath(_ path: String) -> Bool { LibraryBackupPaths.valid(path) }

    public static func validatePreparedForMerge(databaseAt url: URL) throws {
        let copy = try LibraryClone(url, readOnly: true)
        guard let receipt = try copy.setting(LibraryBackupPaths.mergeReceiptKey),
              receipt == (try LibraryBackupPaths.fileReceipt(url)) else { throw WholeLibraryBackupError.invalid("需要已准备的合并数据库副本") }
    }

    public static func storageRoot(for database: MarginDatabase) -> URL {
        URL(fileURLWithPath: database.databasePath).standardizedFileURL.deletingLastPathComponent()
    }

    /// The SQLite image is taken through the online-backup API, including committed WAL
    /// pages. All filtering and path rewriting occurs only on this private copy.
    public static func capture(database: MarginDatabase, mode: LibraryBackupMode, in workspace: URL) throws -> LibraryBackupCapture {
        let root = storageRoot(for: database)
        let work = workspace.standardizedFileURL.resolvingSymlinksInPath()
        guard work.isFileURL, work != root, !LibraryBackupPaths.contains(work, in: root.appendingPathComponent("Media")),
              !LibraryBackupPaths.contains(work, in: root.appendingPathComponent("ManagedDocuments")) else {
            throw WholeLibraryBackupError.conflict(work.path)
        }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let copy = work.appendingPathComponent("library.sqlite")
        try database.copyCommittedLibrary(to: copy)
        var completed = false
        defer {
            if !completed {
                for suffix in ["", "-journal", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: copy.path + suffix) }
            }
        }
        let handle = try LibraryClone(copy)
        var planner = LibraryCapturePlan(sourceRoot: root, workspace: work, mode: mode, originalDatabase: database.databasePath)
        let capture = try planner.prepare(handle, copy: copy)
        completed = true
        return capture
    }

    /// The caller has verified and staged the package. The SQLite file is a clone;
    /// final libraryRoot can still be absent while the complete directory is being published.
    public static func validateCapture(databaseAt databaseURL: URL, inventory: LibraryBackupInventory) throws {
        try LibraryCapturePlan.validate(try LibraryClone(databaseURL, readOnly: true), inventory)
    }

    public static func relocate(databaseAt databaseURL: URL, inventory: LibraryBackupInventory, to libraryRoot: URL) throws {
        try LibraryCapturePlan.checkMarker(try LibraryClone(databaseURL, readOnly: true), inventory)
        try LibraryCapturePlan.restore(try LibraryClone(databaseURL), inventory: inventory, root: libraryRoot.standardizedFileURL)
    }

    /// Existing-library replacement keeps the already prepared asset tree under the
    /// active library's managed root. Rebase immutable history's locator aliases on the
    /// staged database, before its rows are published into the active connection.
    public static func rebaseForActiveRestore(databaseAt databaseURL: URL, from preparedRoot: URL, to activeRoot: URL) throws {
        let parent = try LibraryBackupPaths.physicalPath(activeRoot)
        let prepared = try LibraryBackupPaths.physicalPath(preparedRoot)
        let prefix = parent.hasSuffix("/") ? parent : parent + "/"
        guard prepared.hasPrefix(prefix), try LibraryBackupPaths.physicalPath(databaseURL.deletingLastPathComponent()) != parent else {
            throw WholeLibraryBackupError.conflict(prepared)
        }
        let relative = String(prepared.dropFirst(prefix.count))
        guard LibraryBackupPaths.valid(relative) else { throw WholeLibraryBackupError.invalid(relative) }
        func check(_ db: LibraryClone) throws {
            guard let root = try db.setting(LibraryCapturePlan.preparedMarker),
                  try LibraryBackupPaths.physicalPath(URL(fileURLWithPath: root)) == prepared else {
                throw WholeLibraryBackupError.invalid("需要已定位的临时资料库")
            }
        }
        try check(try LibraryClone(databaseURL, readOnly: true))
        let db = try LibraryClone(databaseURL)
        try db.transaction {
            try check(db)
            var changes: [(String,String)] = []
            try db.rows("SELECT key,value FROM app_kv WHERE key GLOB 'library.backup.locator/*' ORDER BY key") { stmt in
                let key = LibraryClone.text(stmt, 0), value = LibraryClone.text(stmt, 1)
                guard LibraryBackupPaths.valid(value) else { throw WholeLibraryBackupError.invalid("历史文档引用") }
                changes.append((key, relative + "/" + value))
            }
            for (key,value) in changes {
                try db.exec("UPDATE app_kv SET value=? WHERE key=?", [value,key])
            }
            try db.exec("DELETE FROM app_kv WHERE key=?", [LibraryCapturePlan.preparedMarker])
            try db.set(LibraryBackupPaths.mergeReceiptKey, LibraryBackupPaths.fileReceipt(databaseURL))
        }
    }
}

enum LibraryBackupPaths {
    static let prefix = "aexus-library:/"
    static func physicalPath(_ url: URL) throws -> String {
        guard let buffer = Darwin.realpath(url.path, nil) else { throw WholeLibraryBackupError.missing(url.path) }
        defer { Darwin.free(buffer) }
        return String(cString: buffer)
    }

    static let mergeReceiptKey = "library.backup.rebased-file-v1"
    static func fileReceipt(_ url: URL) throws -> String {
        let path = try physicalPath(url)
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard let device = attributes[.systemNumber] as? NSNumber, let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw WholeLibraryBackupError.invalid("数据库文件身份")
        }
        return SHA256.hash(data: Data("\(path)|\(device)|\(inode)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func contains(_ child: URL, in base: URL) -> Bool {
        let b = base.standardizedFileURL.resolvingSymlinksInPath().path
        let c = child.standardizedFileURL.resolvingSymlinksInPath().path
        return c == b || c.hasPrefix(b + "/")
    }

    static func valid(_ path: String) -> Bool {
        let components = path.components(separatedBy: "/")
        guard components.count >= 2, components.first == "Media" || components.first == "ManagedDocuments" else { return false }
        return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." &&
            !$0.contains("\\") && !$0.contains(":") && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }
    }

    static func aliasKey(_ locator: String) -> String {
        "library.backup.locator/" + SHA256.hash(data: Data(locator.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

private final class LibraryClone {
    private var db: OpaquePointer?
    let url: URL

    init(_ url: URL, readOnly: Bool = false) throws {
        self.url = url
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw WholeLibraryBackupError.invalid(url.lastPathComponent) }
        var value: OpaquePointer?
        let path = readOnly ? url.absoluteString + "?immutable=1" : url.path
        let flags = readOnly ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI : SQLITE_OPEN_READWRITE
        let rc = sqlite3_open_v2(path, &value, flags | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let value else {
            if let value { sqlite3_close(value) }
            throw WholeLibraryBackupError.database("无法打开资料库快照")
        }
        db = value
        sqlite3_busy_timeout(value, 5000)
    }

    deinit { if let db { sqlite3_close(db) } }

    private func failure() -> WholeLibraryBackupError { .database(String(cString: sqlite3_errmsg(db))) }

    func rows(_ sql: String, _ parameters: [String] = [], _ read: (OpaquePointer) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        defer { sqlite3_finalize(statement) }
        for (i, value) in parameters.enumerated() {
            guard sqlite3_bind_text(statement, Int32(i + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else {
                throw failure()
            }
        }
        while true {
            if Task.isCancelled { throw CancellationError() }
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try read(statement)
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }

    static func text(_ stmt: OpaquePointer, _ index: Int32) -> String {
        sqlite3_column_text(stmt, index).map { String(cString: $0) } ?? ""
    }

    static func bytes(_ stmt: OpaquePointer, _ index: Int32) -> Data {
        guard let p = sqlite3_column_blob(stmt, index) else { return Data() }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, index)))
    }

    func exec(_ sql: String, _ values: [String] = []) throws { try rows(sql, values) { _ in } }

    func scalar(_ sql: String, _ values: [String] = []) throws -> String? {
        var result: String?
        try rows(sql, values) { result = Self.text($0, 0) }
        return result
    }

    func setting(_ key: String) throws -> String? { try scalar("SELECT value FROM app_kv WHERE key=?", [key]) }
    func set(_ key: String, _ value: String) throws {
        try exec("INSERT OR REPLACE INTO app_kv(key,value) VALUES(?,?)", [key, value])
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    func quickCheck() throws {
        guard try scalar("PRAGMA quick_check(1)") == "ok" else { throw WholeLibraryBackupError.invalid("SQLite 完整性校验失败") }
    }
}

private struct LibraryCapturePlan {
    private struct SourceDoc {
        let id: String
        var reading: String?
        var original: String?
        var base: String?
        var pages: [(document: String, page: Int)]?
        var logicalDocuments: Set<String> = []

        init?(_ raw: [String: Any]) {
            guard let id = raw["id"] as? String, !id.isEmpty else { return nil }
            self.id = id
            reading = raw["filePath"] as? String
            original = raw["originalFilePath"] as? String
            if let virtual = raw["virtualPDF"] as? [String: Any], let list = virtual["pages"] as? [[String: Any]] {
                base = virtual["basePDFPath"] as? String
                pages = list.compactMap { row in
                    guard let source = row["documentID"] as? String, let page = row["pageIndex"] as? Int else { return nil }
                    return (source, page)
                }
                logicalDocuments = Set(list.compactMap { ($0["sourceSelection"] as? [String:Any])?["documentID"] as? String })
            }
        }
    }

    private struct Unit { let file: LibraryBackupFile; let source: URL }
    static let marker = "library.backup.portable-v1"
    static let preparedMarker = "library.backup.prepared-root-v1"
    let sourceRoot: URL
    let workspace: URL
    let mode: LibraryBackupMode
    let originalDatabase: String
    private var units: [String: Unit] = [:]
    private var aliasPaths: [String: String] = [:]
    private var docs: [String: SourceDoc] = [:]
    private var selected: Set<String> = []
    private var historicalSources: Set<String> = []
    private var generated: [String: URL] = [:]

    init(sourceRoot: URL, workspace: URL, mode: LibraryBackupMode, originalDatabase: String) {
        self.sourceRoot = sourceRoot; self.workspace = workspace; self.mode = mode; self.originalDatabase = originalDatabase
    }

    private static let tables = ["folders":"folders", "documents":"documents", "studySets":"study_sets", "excerpts":"excerpts",
                                 "annotations":"page_annotations", "extendedNotes":"pdf_extended_notes", "mindMaps":"study_mind_maps",
                                 "nodes":"mindmap_nodes", "frames":"mindmap_frames", "links":"cross_links", "flashcards":"flashcards",
                                 "reviewLogs":"review_logs", "versions":"notebook_versions", "virtualPageBindings":"virtual_excerpt_pages",
                                 "virtualExcerptMembers":"virtual_excerpt_members"]
    static func seal(_ inventory: LibraryBackupInventory) throws -> String {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return SHA256.hash(data: try e.encode(inventory)).map { String(format: "%02x", $0) }.joined()
    }

    private static func encoded(_ json: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]), as: UTF8.self)
    }
    private static func parsed(_ bytes: Data) throws -> Any {
        try JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed])
    }
    private static func safeComponent(_ text: String) -> String {
        let value = text.precomposedStringWithCanonicalMapping
        if !value.isEmpty && value != "." && value != ".." && value.utf8.count <= 180 &&
            !value.contains("/") && !value.contains("\\") && !value.contains(":") && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            return value
        }
        let hash = SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let ext = (text as NSString).pathExtension.lowercased()
        return ext.count <= 12 && !ext.isEmpty && ext.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) } ? "\(hash).\(ext)" : hash
    }

    func localURL(_ value: String) throws -> URL {
        if value.hasPrefix(LibraryBackupPaths.prefix) {
            let relative = String(value.dropFirst(LibraryBackupPaths.prefix.count))
            guard LibraryBackupPaths.valid(relative) else { throw WholeLibraryBackupError.invalid(relative) }
            return sourceRoot.appendingPathComponent(relative).standardizedFileURL
        }
        if value.hasPrefix("file://"), let u = URL(string: value), u.isFileURL { return u.standardizedFileURL }
        if value.hasPrefix("/") || value.hasPrefix("~/") { return URL(fileURLWithPath: (value as NSString).expandingTildeInPath).standardizedFileURL }
        guard LibraryBackupPaths.valid(value) else { throw WholeLibraryBackupError.invalid("非本地文件引用：\(value)") }
        return sourceRoot.appendingPathComponent(value).standardizedFileURL
    }

    func relative(_ url: URL, kind: LibraryBackupFile.Kind) -> String {
        let normalized = url.standardizedFileURL.resolvingSymlinksInPath()
        let root = sourceRoot.standardizedFileURL.resolvingSymlinksInPath().path
        if normalized.path.hasPrefix(root + "/") {
            let pieces = String(normalized.path.dropFirst(root.count + 1)).components(separatedBy: "/")
            if pieces.count > 1 && ["Media","ManagedDocuments"].contains(pieces[0]) {
                return pieces.map(Self.safeComponent).joined(separator: "/")
            }
        }
        let hash = SHA256.hash(data: Data(normalized.path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return "\(kind == .document ? "ManagedDocuments" : "Media")/External/\(hash)/\(Self.safeComponent(normalized.lastPathComponent))"
    }

    private mutating func register(_ input: URL, as logical: URL? = nil, kind: LibraryBackupFile.Kind,
                                   copy: Bool, generatedByUs: Bool = false) throws -> String {
        let url = input.standardizedFileURL.resolvingSymlinksInPath()
        let key = relative(logical ?? input, kind: kind)
        guard LibraryBackupPaths.valid(key) else { throw WholeLibraryBackupError.invalid(key) }
        if copy {
            let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileResourceIdentifierKey])
            guard info?.isRegularFile == true || info?.isDirectory == true else { throw WholeLibraryBackupError.missing(input.path) }
            let isDir = info?.isDirectory == true
            let protected = ["", "-wal", "-shm", "-journal"].map { URL(fileURLWithPath: originalDatabase + $0).standardizedFileURL.resolvingSymlinksInPath() }
            let isDatabase = protected.contains { candidate in
                if candidate == url { return true }
                guard let sourceID = info?.fileResourceIdentifier as? NSObject,
                      let id = (try? candidate.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier else { return false }
                return sourceID.isEqual(id)
            }
            guard !isDatabase, (generatedByUs || !LibraryBackupPaths.contains(url, in: workspace)),
                  !isDir || (!LibraryBackupPaths.contains(workspace, in: url) && kind == .document &&
                    DocumentFormat.documentPackageExtensions.contains(input.pathExtension.lowercased())) else {
                throw WholeLibraryBackupError.conflict(input.path)
            }
            if let existing = units[key] {
                guard existing.source == url, existing.file.isDirectory == isDir else { throw WholeLibraryBackupError.conflict(key) }
                if kind == .document && existing.file.kind != .document {
                    units[key] = Unit(file: .init(relativePath: key, isDirectory: isDir, kind: kind), source: url)
                }
            } else {
                units[key] = Unit(file: .init(relativePath: key, isDirectory: isDir, kind: kind), source: url)
            }
        }
        return LibraryBackupPaths.prefix + key
    }

    private static func present(_ url: URL?) -> Bool { url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    private mutating func readCatalog(_ db: LibraryClone) throws {
        try db.rows("SELECT payload_json FROM documents") { stmt in
            guard let object = try Self.parsed(LibraryClone.bytes(stmt, 0)) as? [String:Any], let doc = SourceDoc(object) else {
                throw WholeLibraryBackupError.invalid("文档记录")
            }
            docs[doc.id] = doc
        }
        switch mode {
        case .full: selected = Set(docs.keys)
        case .notesOnly, .notesAndHistory: selected = []
        case .studyDocuments:
            try db.rows("SELECT payload_json FROM study_sets") { stmt in
                guard let set = try Self.parsed(LibraryClone.bytes(stmt, 0)) as? [String:Any] else { throw WholeLibraryBackupError.invalid("学习集") }
                selected.formUnion(set["documentIDs"] as? [String] ?? [])
                for pair in set["attachedNotebooks"] as? [[String:Any]] ?? [] {
                    if let id=pair["sourceDocumentID"] as? String { selected.insert(id) }
                    if let id=pair["notebookDocumentID"] as? String { selected.insert(id) }
                }
            }
            var queue = Array(selected)
            while let id = queue.popLast() {
                guard let doc = docs[id] else { throw WholeLibraryBackupError.missing(id) }
                let dependencies = Set((doc.pages ?? []).map(\.document)).union(doc.logicalDocuments)
                for dep in dependencies where selected.insert(dep).inserted { queue.append(dep) }
            }
        }
    }

    private func sourcePath(_ doc: SourceDoc, role: String) throws -> URL? {
        let raw: String?
        switch role { case "originalFilePath": raw = doc.original; case "basePDFPath": raw = doc.base; default: raw = doc.reading }
        guard let raw, !raw.isEmpty else { return nil }
        return try localURL(raw)
    }

    private func managedOriginal(for id: String, name: String) -> URL? {
        // Only use the importer’s own managed destination; a foreign ID is never a path component.
        guard !id.contains("/"), id != ".", id != ".." else { return nil }
        let base = sourceRoot.appendingPathComponent("ManagedDocuments", isDirectory: true)
        let candidate = base.appendingPathComponent(id).appendingPathComponent(name).standardizedFileURL
        return LibraryBackupPaths.contains(candidate, in: base) && Self.present(candidate) ? candidate : nil
    }

    private func counts(_ db: LibraryClone) throws -> [String:Int] {
        var counts: [String:Int] = [:]
        for (key, table) in Self.tables {
            let sql = "SELECT COUNT(*) FROM \(table)" + (table == "pdf_extended_notes" ? " WHERE payload_json IS NOT NULL" : "")
            counts[key] = try Int(db.scalar(sql) ?? "") ?? 0
        }
        counts["trashedDocuments"] = try Int(db.scalar("SELECT COUNT(*) FROM documents WHERE is_trashed!=0") ?? "") ?? 0
        counts["trashedStudySets"] = try Int(db.scalar("SELECT COUNT(*) FROM study_sets WHERE is_trashed!=0") ?? "") ?? 0
        return counts
    }
}


private extension LibraryCapturePlan {
    /// Paths in immutable notebook-version objects are hash-addressed. Keep their
    /// bytes intact and map remembered locators to files within the restored library.
    mutating func collectHistory(_ db: LibraryClone) throws {
        guard mode == .full || mode == .notesAndHistory else { return }
        var references: [(doc: SourceDoc, locators: [String:String])] = []
        try db.rows("""
            SELECT o.bytes FROM notebook_version_objects o JOIN
              (SELECT DISTINCT hash FROM notebook_version_refs WHERE role='record' AND name LIKE 'document-ref/%') r
              ON r.hash=o.hash ORDER BY o.hash
            """) { stmt in
            guard let raw = try Self.parsed(LibraryClone.bytes(stmt, 0)) as? [String: Any], let id = raw["id"] as? String else {
                throw WholeLibraryBackupError.invalid("历史版本文档引用")
            }
            var mapped: [String: String] = [:]
            var normalized: [String: Any] = ["id":id]
            for (key, role) in [("file","filePath"),("original","originalFilePath"),("base","basePDFPath")] {
                guard let token = raw[key] as? String, !token.isEmpty else { continue }
                let url = try historicalURL(token, in: db)
                normalized[role] = url.path
                mapped[role] = token
            }
            if let occurrences = raw["occurrences"] as? [[String:Any]] {
                var virtual: [String:Any] = ["pages":occurrences]
                virtual["basePDFPath"] = normalized["basePDFPath"]
                normalized["virtualPDF"] = virtual
            }
            guard let ref = SourceDoc(normalized) else { throw WholeLibraryBackupError.invalid(id) }
            references.append((ref, mapped))
        }
        var lookup = docs
        for record in references where lookup[record.doc.id] == nil { lookup[record.doc.id] = record.doc }
        for record in references {
            historicalSources.insert(record.doc.id)
            for field in ["filePath", "originalFilePath", "basePDFPath"] {
                guard let token = record.locators[field], let path = try sourcePath(record.doc, role: field) else { continue }
                let rewrite = try readingPath(path, doc: record.doc, role: field, include: mode == .full, lookup: lookup)
                let key = LibraryBackupPaths.aliasKey(token)
                let rel = String(rewrite.dropFirst(LibraryBackupPaths.prefix.count))
                if let old = aliasPaths[key], old != rel {
                    guard let previous = units[old]?.source, let current = units[rel]?.source, sameFileContents(previous, current) else {
                        throw WholeLibraryBackupError.conflict("历史文档引用：\(record.doc.id)")
                    }
                    let preferred = relative(path, kind: .document)
                    aliasPaths[key] = [old, rel].contains(preferred) ? preferred : min(old, rel)
                } else { aliasPaths[key] = rel }
            }
        }
    }

    func historicalURL(_ locator: String, in db: LibraryClone) throws -> URL {
        if let value = try db.setting(LibraryBackupPaths.aliasKey(locator)) {
            guard LibraryBackupPaths.valid(value) else { throw WholeLibraryBackupError.invalid("历史文档路径") }
            return sourceRoot.appendingPathComponent(value).standardizedFileURL
        }
        if locator.hasPrefix("file:/") { return URL(fileURLWithPath: String(locator.dropFirst(5))).standardizedFileURL }
        for (prefix, directory) in [("managed:","ManagedDocuments"),("media:","Media")] where locator.hasPrefix(prefix) {
            let relative = directory + "/" + String(locator.dropFirst(prefix.count))
            guard LibraryBackupPaths.valid(relative) else { throw WholeLibraryBackupError.invalid("历史文档位置") }
            return sourceRoot.appendingPathComponent(relative).standardizedFileURL
        }
        throw WholeLibraryBackupError.invalid("未知历史文档位置")
    }

    private mutating func readingPath(_ path: URL, doc: SourceDoc, role: String, include: Bool,
                              lookup: [String:SourceDoc]) throws -> String {
        if !include { return try register(path, kind: .document, copy: false) }
        // A replaced/merged library may have several independent retained trees
        // containing the same filename. An actual managed locator wins over a
        // basename lookup in an older tree, even when their bytes currently match.
        if Self.present(path), LibraryBackupPaths.contains(path, in: sourceRoot.appendingPathComponent("ManagedDocuments")) ||
            LibraryBackupPaths.contains(path, in: sourceRoot.appendingPathComponent("Media")) {
            return try register(path, kind: .document, copy: true)
        }
        if role == "originalFilePath", let retained = managedOriginal(for: doc.id, name: path.lastPathComponent),
           !Self.present(path) || sameFileContents(path, retained) {
            return try register(retained, kind: .document, copy: true)
        }
        if Self.present(path) { return try register(path, kind: .document, copy: true) }
        if role == "filePath", let pages = doc.pages {
            if let staged = generated[path.path] { return try register(staged, as: path, kind: .document, copy: true, generatedByUs: true) }
            guard !pages.isEmpty else { throw WholeLibraryBackupError.missing(path.path) }
            let output = PDFDocument()
            var inputs: [String:PDFDocument] = [:]
            for (index, ref) in pages.enumerated() {
                try Task.checkCancellation()
                guard let dep = ref.document == doc.id ? doc : lookup[ref.document] else { throw WholeLibraryBackupError.missing(ref.document) }
                let source = try sourcePath(dep, role: dep.pages == nil ? "filePath" : "basePDFPath")
                let fallback = try sourcePath(dep, role: "originalFilePath")
                guard let chosen = [source, fallback].compactMap({ $0 }).first(where: { Self.present($0) }) else {
                    throw WholeLibraryBackupError.missing(dep.id)
                }
                if inputs[chosen.path] == nil { inputs[chosen.path] = PDFDocument(url: chosen) }
                guard let pdf = inputs[chosen.path], !pdf.isLocked, (0..<pdf.pageCount).contains(ref.page),
                      let page = pdf.page(at: ref.page)?.copy() as? PDFPage else { throw WholeLibraryBackupError.missing(dep.id) }
                output.insert(page, at: index)
            }
            let staged = workspace.appendingPathComponent(".whole-virtual-\(UUID().uuidString).pdf")
            guard output.write(to: staged) else { throw WholeLibraryBackupError.missing(path.lastPathComponent) }
            generated[path.path] = staged
            return try register(staged, as: path, kind: .document, copy: true, generatedByUs: true)
        }
        // The original is often unavailable after a file is imported. The managed
        // source copy is authoritative when it exists; a converted PDF never stands in for a missing Pages/RTFD package.
        let fallbackRoles = role == "filePath" ? ["originalFilePath"] : ["filePath", "basePDFPath"]
        for other in fallbackRoles where other != role {
            guard let candidate = try sourcePath(doc, role: other), candidate.pathExtension.lowercased() == path.pathExtension.lowercased(),
                  (role != "basePDFPath" && other != "filePath" || doc.pages == nil),
                  Self.present(candidate) else { continue }
            return try register(candidate, kind: .document, copy: true)
        }
        throw WholeLibraryBackupError.missing(path.path)
    }

    func sameFileContents(_ first: URL, _ second: URL) -> Bool {
        if first.standardizedFileURL.resolvingSymlinksInPath() == second.standardizedFileURL.resolvingSymlinksInPath() { return true }
        guard let left = try? first.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey]),
              let right = try? second.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey]),
              left.isRegularFile == true, right.isRegularFile == true, left.fileSize == right.fileSize else { return false }
        return FileManager.default.contentsEqual(atPath: first.path, andPath: second.path)
    }

    /// Only typed library path fields are changed; note text, custom links, vendor
    /// metadata and unknown database tables remain opaque.
    static func rewrite(_ db: LibraryClone, documentPath: (String,String,String) throws -> String?,
                        media: (String,Bool) throws -> String?) throws {
        func update(table: String, key: String, payload: String, predicate: String = "",
                    transform: (String, inout Any) throws -> Bool) throws {
            let filter = predicate.isEmpty ? "" : " WHERE \(predicate)"
            var ids: [String] = []
            try db.rows("SELECT \(key) FROM \(table)\(filter) ORDER BY \(key)") { ids.append(LibraryClone.text($0, 0)) }
            // Never modify rows through an open cursor scanning the same table.
            // Enumerate identifiers once and keep only one decoded payload in memory.
            for id in ids {
                var bytes: Data?
                try db.rows("SELECT \(payload) FROM \(table) WHERE \(key)=?", [id]) { bytes = LibraryClone.bytes($0, 0) }
                guard let bytes else { throw WholeLibraryBackupError.invalid("\(table)/\(id)") }
                var json = try parsed(bytes)
                if try transform(id, &json) { try db.exec("UPDATE \(table) SET \(payload)=? WHERE \(key)=?", [try encoded(json),id]) }
            }
        }
        func assign(_ key: String, in value: inout [String:Any], using map: (String) throws -> String?) throws -> Bool {
            guard let old = value[key] as? String, !old.isEmpty else { return false }
            let new = try map(old)
            if new == old { return false }
            value[key] = new
            return true
        }
        func walkImages(_ json: inout Any, strict: Bool) throws -> Bool {
            if var array = json as? [Any] {
                var changed = false
                for i in array.indices where try walkImages(&array[i], strict: strict) { changed = true }
                if changed { json = array }
                return changed
            }
            guard var value = json as? [String:Any] else { return false }
            var changed = try assign("imagePath", in: &value, using: { try media($0,strict) })
            for key in value.keys where key != "imagePath" {
                // These are known containers of application-authored image and comment paths.
                guard ["comments","blocks","nodes","excerpts","flashcards","previous","virtualRows","extendedNote",
                       "excerptDeletion","virtualExcerptDeletion","pdfExcerptDeletion","before","expected","rows","workbook",
                       "annotations","extendedNotes","labels","values","capture","captures","node","excerpt","prior","expectedRows",
                       "change","after","initial","inverse","records","previousRows","expectedExcerpts","expectedNodes","papers","beforeRows"].contains(key)
                    || (!strict && (value[key] is [String:Any] || value[key] is [Any])) else { continue }
                if var child = value[key], try walkImages(&child, strict: strict) { value[key] = child; changed = true }
            }
            if changed { json = value }
            return changed
        }
        func walkNative(_ json: inout Any, strict: Bool) throws -> Bool {
            guard var topic = json as? [String:Any] else { return false }
            var changed = false
            if var extras = topic["extras"] as? [String:Any], var details = extras["aexus.margin.nodeDetails"],
               try walkImages(&details, strict: strict) {
                extras["aexus.margin.nodeDetails"] = details; topic["extras"] = extras; changed = true
            }
            if var children = topic["children"] as? [Any] {
                var edited = false
                for i in children.indices where try walkNative(&children[i], strict: strict) { edited = true }
                if edited { topic["children"] = children; changed = true }
            }
            if changed { json = topic }
            return changed
        }
        func workbook(_ json: inout Any, strict: Bool) throws -> Bool {
            guard var book = json as? [String:Any], var sheets = book["sheets"] as? [[String:Any]] else { return false }
            var changed = false
            for i in sheets.indices {
                if var root = sheets[i]["root"], try walkNative(&root, strict: strict) { sheets[i]["root"] = root; changed = true }
                if var float = sheets[i]["floating"] as? [Any] {
                    var edited = false
                    for j in float.indices where try walkNative(&float[j], strict: strict) { edited = true }
                    if edited { sheets[i]["floating"] = float; changed = true }
                }
            }
            if changed { book["sheets"] = sheets; json = book }
            return changed
        }
        try update(table: "documents", key: "id", payload: "payload_json") { id, json in
            guard var doc = json as? [String:Any], doc["id"] as? String == id else { throw WholeLibraryBackupError.invalid("文档 ID") }
            var changed = false
            for name in ["filePath","originalFilePath"] where try assign(name, in: &doc, using: { try documentPath(id,name,$0) }) { changed = true }
            if try assign("coverImagePath", in: &doc, using: { try media($0,false) }) { changed = true }
            if var layout = doc["virtualPDF"] as? [String:Any], try assign("basePDFPath", in: &layout, using: { try documentPath(id,"basePDFPath",$0) }) {
                doc["virtualPDF"] = layout; changed = true
            }
            if changed { json = doc }
            return changed
        }
        // documents.file_path is an indexed projection of the JSON document.
        try db.exec("UPDATE documents SET file_path=json_extract(payload_json,'$.filePath') WHERE file_path IS NOT json_extract(payload_json,'$.filePath')")
        for table in ["excerpts","mindmap_nodes","flashcards","pdf_extended_notes"] {
            try update(table: table,key: "id",payload: "payload_json",predicate: "instr(payload_json,'\"imagePath\"')>0") { _, json in
                try walkImages(&json, strict: true)
            }
        }
        try update(table: "study_mind_maps",key: "study_set_id",payload: "payload_json",predicate: "instr(payload_json,'\"imagePath\"')>0") { _, json in
            try workbook(&json, strict: true)
        }
        try update(table: "app_kv",key: "key",payload: "value", predicate: """
            (key IN ('cli.undo_stack_v1','cli.redo_stack_v1') OR key GLOB 'cli.undo_extended_note.*' OR key GLOB 'cli.undo_workbook.*')
            AND instr(value,'"imagePath"')>0
            """) { key, json in
            if key.hasPrefix("cli.undo_workbook.") { return try workbook(&json, strict: false) }
            return try walkImages(&json, strict: false)
        }
    }

    mutating func prepare(_ db: LibraryClone, copy: URL) throws -> LibraryBackupCapture {
        try db.exec("PRAGMA journal_mode=DELETE")
        try db.exec("PRAGMA secure_delete=ON")
        try db.quickCheck()
        try readCatalog(db)
        try collectHistory(db)
        let originalDocs = docs, included = selected
        try db.transaction {
            try db.exec("DELETE FROM app_kv WHERE key=?", [Self.preparedMarker])
            try db.exec("DELETE FROM app_kv WHERE key=?", [LibraryBackupPaths.mergeReceiptKey])
            try Self.rewrite(db, documentPath: { id, field, raw in
                guard let doc = originalDocs[id] else { throw WholeLibraryBackupError.invalid(id) }
                return try readingPath(localURL(raw), doc: doc, role: field, include: included.contains(id), lookup: originalDocs)
            }, media: { raw, required in
                guard let url = try? localURL(raw) else {
                    if required { throw WholeLibraryBackupError.invalid(raw) }
                    return raw
                }
                if !Self.present(url) && !required {
                    // Old undo entries and regenerable covers can refer to already-removed files.
                    return try register(url, kind: .media, copy: false)
                }
                return try register(url, kind: .media, copy: true)
            })
            try db.exec("DELETE FROM notebook_version_file_cache")
            if mode == .studyDocuments || mode == .notesOnly {
                try db.exec("DELETE FROM notebook_version_refs")
                try db.exec("DELETE FROM notebook_versions")
                try db.exec("DELETE FROM notebook_version_objects")
                try db.exec("DELETE FROM app_kv WHERE key GLOB 'library.backup.locator/*'")
            } else {
                for (key,value) in aliasPaths { try db.set(key, value) }
            }
        }
        var kept: [String: Unit] = [:]
        for path in units.keys.sorted() {
            let item = units[path]!
            let components = path.split(separator: "/")
            var parent: String?
            if components.count > 2 {
                for i in 2..<components.count {
                    let ancestor = components.prefix(i).joined(separator:"/")
                    if kept[ancestor]?.file.isDirectory == true { parent = ancestor; break }
                }
            }
            if let parent {
                let expected = kept[parent]!.source.appendingPathComponent(String(path.dropFirst(parent.count+1))).standardizedFileURL
                guard expected == item.source.standardizedFileURL else { throw WholeLibraryBackupError.conflict(path) }
            } else { kept[path] = item }
        }
        let includedIDs = mode == .full ? selected.union(historicalSources) : selected
        let allReferenced = Set(docs.keys).union(historicalSources)
        let inventory = LibraryBackupInventory(mode: mode, counts: try counts(db), sourceDocumentIDs: includedIDs.sorted(),
                                              omittedSourceDocumentIDs: allReferenced.subtracting(includedIDs).sorted(),
                                              files: kept.values.map(\.file).sorted { $0.relativePath < $1.relativePath })
        try db.set(Self.marker, Self.seal(inventory))
        // History blobs and old absolute SQLite TEXT pages must not linger in the freelist.
        try db.exec("VACUUM")
        try db.quickCheck()
        return .init(databaseURL: copy, inventory: inventory, sources: kept.mapValues(\.source))
    }

    static func checkMarker(_ db: LibraryClone, _ inventory: LibraryBackupInventory) throws {
        guard try db.setting(marker) == seal(inventory), Set(inventory.files.map(\.relativePath)).count == inventory.files.count,
              inventory.files.allSatisfy({ LibraryBackupPaths.valid($0.relativePath) }),
              Set(inventory.sourceDocumentIDs).isDisjoint(with: inventory.omittedSourceDocumentIDs) else {
            throw WholeLibraryBackupError.invalid("数据库与备份清单不匹配")
        }
    }

    static func validate(_ db: LibraryClone, _ inventory: LibraryBackupInventory) throws {
        try checkMarker(db, inventory)
        try db.quickCheck()
    }

    static func restore(_ db: LibraryClone, inventory: LibraryBackupInventory, root: URL) throws {
        let files = Set(inventory.files.map(\.relativePath))
        let directories = Set(inventory.files.filter(\.isDirectory).map(\.relativePath))
        let omitted = Set(inventory.omittedSourceDocumentIDs)
        func absolute(_ token: String, allowMissing: Bool) throws -> String {
            guard token.hasPrefix(LibraryBackupPaths.prefix) else { throw WholeLibraryBackupError.invalid("资料库含未重定位的文件路径") }
            let key = String(token.dropFirst(LibraryBackupPaths.prefix.count))
            guard LibraryBackupPaths.valid(key) else { throw WholeLibraryBackupError.invalid(key) }
            let components = key.split(separator: "/")
            let covered = files.contains(key) || (2..<max(2,components.count)).contains { directories.contains(components.prefix($0).joined(separator:"/")) }
            guard covered || allowMissing else { throw WholeLibraryBackupError.missing(key) }
            return root.appendingPathComponent(key).standardizedFileURL.path
        }
        try db.transaction {
            try validate(db, inventory)
            try rewrite(db, documentPath: { id, _, token in try absolute(token, allowMissing: omitted.contains(id)) },
                        media: { token, required in try absolute(token, allowMissing: !required) })
            try db.exec("DELETE FROM app_kv WHERE key=?", [marker])
            try db.set(preparedMarker, root.path)
            try db.exec("DELETE FROM notebook_version_file_cache")
        }
        try db.quickCheck()
    }
}

