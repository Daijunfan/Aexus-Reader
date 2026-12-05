import CryptoKit
import Darwin
import Foundation

public enum NotebookVersionReason: String, Codable, CaseIterable, Sendable { case manual, idle, leave, beforeRestore }

public struct NotebookVersionInfo: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let owner: NotebookVersionOwner
    public let title: String
    public let createdAt: Date
    public let reason: NotebookVersionReason
    public let label: String?
    public let digest: String
    public let recordCount: Int
    public let assetCount: Int
    public let logicalBytes: Int64
    /// File-identity token for external documents. Their bytes are owned by the document library.
    public let sourceRevisionSHA256: String?
}

public struct NotebookVersionDiff: Codable, Equatable, Sendable {
    public var added = 0
    public var modified = 0
    public var removed = 0
}

public struct NotebookVersionChangedItem: Codable, Equatable, Sendable {
    public enum Direction: String, Codable, Sendable { case added, modified, removed }
    public let key: String
    public let direction: Direction
    public let summary: String
    public let isAsset: Bool
}

public struct NotebookVersionPreview: Codable, Equatable, Sendable {
    public let version: NotebookVersionInfo
    public let currentDigest: String
    public let ownerExists: Bool
    public let ownerTrashed: Bool
    public let missingCurrentAssets: [String]
    public let unrecoverableCurrentAssets: [String]
    public let records: NotebookVersionDiff
    public let assets: NotebookVersionDiff
    public let changes: [NotebookVersionChangedItem]
}

public struct NotebookVersionUsage: Codable, Equatable, Sendable {
    public let versionCount: Int
    public let objectCount: Int
    public let logicalBytes: Int64
    /// Distinct stored object payloads reachable from this scope, including objects shared by several owners.
    public let physicalBytes: Int64
    public let reclaimableBytes: Int64
    /// The entire live SQLite database, WAL and SHM on disk, including metadata and reusable pages.
    public let databaseBytes: Int64
    public let sourceDocumentBytes: Int64
}

public struct NotebookVersionCompaction: Codable, Equatable, Sendable {
    public let beforeBytes: Int64
    public let afterBytes: Int64
    public let reclaimedBytes: Int64
}

public enum NotebookVersionError: LocalizedError {
    case notFound, changed, wrongOwner, invalidArchive, missingAsset(String)

    public var errorDescription: String? {
        switch self {
        case .notFound: return "找不到该历史版本"
        case .changed: return "笔记本或其文件已修改，请重新预览"
        case .wrongOwner: return "所选历史版本属于另一个笔记本"
        case .invalidArchive: return "版本索引、记录或媒体的身份校验失败"
        case .missingAsset(let name): return "找不到版本中的媒体：\(name)"
        }
    }
}

private func notebookJSON<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .millisecondsSince1970
    return try encoder.encode(value)
}

private func decodeNotebookJSON<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .millisecondsSince1970
    return try decoder.decode(type, from: data)
}

private let hexDigits = Array("0123456789abcdef".utf8)
private func hex(_ digest: SHA256.Digest) -> String {
    var output = [UInt8]()
    output.reserveCapacity(64)
    for byte in digest { output.append(hexDigits[Int(byte >> 4)]); output.append(hexDigits[Int(byte & 15)]) }
    return String(decoding: output, as: UTF8.self)
}
func notebookObjectHash(_ data: Data) -> String { hex(SHA256.hash(data: data)) }
private func validHash(_ hash: String) -> Bool {
    hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

public struct NotebookVersionArchive: Sendable {
    public struct Asset: Codable, Equatable, Sendable {
        public let hash: String
        public let fileExtension: String
    }
    public struct Entry: Codable, Equatable, Sendable {
        public let info: NotebookVersionInfo
        public let records: [String:String]
        public let assets: [String:Asset]
    }
    public struct Index: Codable, Equatable, Sendable {
        public let formatVersion: Int
        public let owner: NotebookVersionOwner
        public let versions: [Entry]
        public var objectHashes: Set<String> {
            versions.reduce(into: []) { $0.formUnion($1.records.values); $0.formUnion($1.assets.values.map(\.hash)) }
        }
        public func encoded() throws -> Data { try notebookJSON(self) }
        public static func decode(_ data: Data) throws -> Self { try decodeNotebookJSON(Self.self, data) }
    }
    public let index: Index
    public let objects: [String:Data]
    public init(index: Index, objects: [String:Data]) { self.index = index; self.objects = objects }

    private func checkDocumentKey(_ key: String, id: String) throws {
        let encoded = Data(id.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        guard !id.isEmpty, key == "document-ref/" + encoded else { throw NotebookVersionError.invalidArchive }
    }

    public func referencedDocumentIDs() throws -> Set<String> {
        struct Ref: Decodable { let id: String }
        var result = Set<String>()
        for entry in index.versions {
            for (key, hash) in entry.records where key.hasPrefix("document-ref/") {
                guard let data = objects[hash], notebookObjectHash(data) == hash else { throw NotebookVersionError.invalidArchive }
                let id = try JSONDecoder().decode(Ref.self, from: data).id
                try checkDocumentKey(key, id: id)
                result.insert(id)
            }
        }
        return result
    }

    public func referencedDocuments(in database: MarginDatabase? = nil) throws -> [String:MarginDocument] {
        var result: [String:MarginDocument] = [:]
        var seen = Set<String>()
        for value in index.versions.sorted(by: { $0.info.createdAt > $1.info.createdAt }) {
            for (key, hash) in value.records where key.hasPrefix("document-ref/") && seen.insert(hash).inserted {
                guard let data = objects[hash], notebookObjectHash(data) == hash else { throw NotebookVersionError.invalidArchive }
                let document = try NotebookVersionSnapshot.documentReference(data, in: database)
                try checkDocumentKey(key, id: document.id)
                func readable(_ doc: MarginDocument) -> Bool {
                    [doc.filePath,doc.originalFilePath,doc.virtualPDF?.basePDFPath].compactMap { $0 }.contains {
                        !$0.isEmpty && FileManager.default.isReadableFile(atPath: $0)
                    }
                }
                if result[document.id].map({ !readable($0) && readable(document) }) ?? true { result[document.id] = document }
            }
        }
        return result
    }
}

typealias VersionEntry = NotebookVersionArchive.Entry
typealias VersionAsset = NotebookVersionArchive.Asset

struct VersionContent: Codable {
    let owner: NotebookVersionOwner
    let title: String
    let records: [String:String]
    let assets: [String:VersionAsset]
    let sourceRevisionSHA256: String?
    func digest() throws -> String { try notebookObjectHash(notebookJSON(self)) }
}

private struct FileStamp: Equatable {
    let url: URL
    let stamp: String
    let bytes: Int64

    init(_ url: URL) throws {
        self.url = url.standardizedFileURL.resolvingSymlinksInPath()
        var value = stat()
        guard lstat(self.url.path, &value) == 0, (value.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw NotebookVersionError.missingAsset(url.lastPathComponent)
        }
        bytes = Int64(value.st_size)
        stamp = "\(value.st_dev)/\(value.st_ino)/\(value.st_size)/\(value.st_mtimespec.tv_sec).\(value.st_mtimespec.tv_nsec)/\(value.st_ctimespec.tv_sec).\(value.st_ctimespec.tv_nsec)"
    }
}

private struct ObservedNotebook {
    let snapshot: NotebookVersionSnapshot
    let content: VersionContent
    let digest: String
    let bytes: Int64
    let files: [String:FileStamp]
    let trashed: Bool
    let missing: [String:URL]
    let unknownMissing: Set<String>
}

public struct NotebookVersionStore: Sendable {
    let db: MarginDatabase
    public init(database: MarginDatabase) { db = database }

    private static let fileHashes: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 1024
        return cache
    }()

    private func ownerStatus(_ owner: NotebookVersionOwner) -> Bool? {
        switch owner.kind {
        case .study: return db.getStudySet(id: owner.id)?.isTrashed
        case .document: return db.getDocument(id: owner.id)?.isTrashed
        }
    }

    private func fingerprint(_ file: FileStamp) throws -> String {
        let key = file.stamp as NSString
        if let hash = Self.fileHashes.object(forKey: key) { return hash as String }
        if let row = try db.queryTextRows("SELECT hash FROM notebook_version_file_cache WHERE path=? AND stamp=?", [file.url.path,file.stamp]).first {
            Self.fileHashes.setObject(row[0] as NSString, forKey: key)
            return row[0]
        }
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
        guard try FileStamp(file.url) == file else { throw NotebookVersionError.changed }
        let value = hex(hash.finalize())
        Self.fileHashes.setObject(value as NSString, forKey: key)
        return value
    }

    private static func suffix(_ url: URL) -> String {
        let text = url.pathExtension.lowercased()
        return text.count <= 12 && text.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) } ? text : ""
    }

    /// External source files affect optimistic concurrency but are not historical media blobs. A moved source
    /// can still be semantically identical, so restore compares its authored records separately.
    private func sourceRevision(_ snapshot: NotebookVersionSnapshot) throws -> String? {
        var parts: [String:String] = [:], cached: [URL:String] = [:]
        func identity(_ url: URL) -> String {
            let url = url.standardizedFileURL.resolvingSymlinksInPath()
            if let known = cached[url] { return known }
            func stamp(_ file: URL) -> String {
                var s = stat()
                guard lstat(file.path, &s) == 0 else { return "missing" }
                return "\(s.st_dev)/\(s.st_ino)/\(s.st_size)/\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)/\(s.st_ctimespec.tv_sec).\(s.st_ctimespec.tv_nsec)"
            }
            // Source packages get their directory's own identity and timestamps on the idle path.
            // Authored assets are individually content-hashed. Whole-library size accounting is explicit.
            let result = stamp(url)
            cached[url] = result
            return result
        }
        for (key,data) in snapshot.records where key.hasPrefix("document-ref/") {
            let doc = try NotebookVersionSnapshot.documentReference(data, in: db)
            let paths = [("file", doc.virtualPDF == nil ? doc.filePath : nil), ("original", doc.originalFilePath), ("base", doc.virtualPDF?.basePDFPath)]
            for (role,path) in paths {
                if let path, !path.isEmpty { parts[key + "/" + role] = identity(URL(fileURLWithPath: path)) }
            }
        }
        return parts.isEmpty ? nil : try notebookObjectHash(notebookJSON(parts))
    }

    private func observe(_ owner: NotebookVersionOwner, allowMissing: Bool = false) throws -> ObservedNotebook? {
        let state = try db.withReadSnapshot { () throws -> (NotebookVersionSnapshot,Bool)? in
            guard let trashed = ownerStatus(owner) else { return nil }
            return (try db.captureNotebookState(for: owner, allowMissingMedia: allowMissing), trashed)
        }
        guard let (snapshot, trashed) = state else { return nil }
        var files = [String:FileStamp]()
        var assets = [String:VersionAsset]()
        var missing = [String:URL](), unknown = Set<String>()
        var bytes = snapshot.records.values.reduce(Int64(0)) { $0 + Int64($1.count) }
        for (role, url) in snapshot.assetFiles {
            if allowMissing && !FileManager.default.fileExists(atPath: url.path) {
                missing[role] = url
                let stem = url.deletingPathExtension().lastPathComponent.lowercased()
                let tokens = stem.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
                if let hash = tokens.first(where: validHash),
                   let row = try db.queryTextRows("""
                        SELECT length(o.bytes) FROM notebook_version_refs r JOIN notebook_versions v ON v.id=r.version_id
                        JOIN notebook_version_objects o ON o.hash=r.hash
                        WHERE r.hash=? AND r.role='asset' AND r.name=? AND v.owner_kind=? AND v.owner_id=? LIMIT 1
                        """, [hash,role,owner.kind.rawValue,owner.id]).first,
                   let size = Int64(row[0]) {
                    assets[role] = VersionAsset(hash: hash, fileExtension: Self.suffix(url))
                    bytes += size
                } else { unknown.insert(role) }
                continue
            }
            let file = try FileStamp(url)
            files[role] = file
            assets[role] = VersionAsset(hash: try fingerprint(file), fileExtension: Self.suffix(url))
            bytes += file.bytes
        }
        try verifyFiles(files)
        let content = VersionContent(owner: owner, title: snapshot.title, records: snapshot.records.mapValues(notebookObjectHash), assets: assets,
                                     sourceRevisionSHA256: try sourceRevision(snapshot))
        return try ObservedNotebook(snapshot: snapshot, content: content, digest: content.digest(), bytes: bytes, files: files,
                                    trashed: trashed, missing: missing, unknownMissing: unknown)
    }

    private func verifyFiles(_ files: [String:FileStamp]) throws {
        for file in files.values where try FileStamp(file.url) != file { throw NotebookVersionError.changed }
    }

    private func checkCurrent(_ observation: ObservedNotebook?, owner: NotebookVersionOwner) throws {
        guard let observation else {
            guard ownerStatus(owner) == nil else { throw NotebookVersionError.changed }
            return
        }
        guard ownerStatus(owner) == observation.trashed else { throw NotebookVersionError.changed }
        let fresh = try db.captureNotebookState(for: owner, allowMissingMedia: true)
        guard try sourceRevision(fresh) == observation.content.sourceRevisionSHA256,
              fresh.title == observation.snapshot.title, fresh.records == observation.snapshot.records,
              fresh.assetFiles == observation.snapshot.assetFiles else { throw NotebookVersionError.changed }
        try verifyFiles(observation.files)
        guard observation.missing.values.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) else { throw NotebookVersionError.changed }
    }

    private func currentToken(_ live: ObservedNotebook?, owner: NotebookVersionOwner) throws -> String {
        guard let live else { return notebookObjectHash(Data("missing/\(owner.kind.rawValue)/\(owner.id)".utf8)) }
        let token = live.trashed ? notebookObjectHash(Data("trash/\(live.digest)".utf8)) : live.digest
        if live.missing.isEmpty { return token }
        var state = Data("missing-media/\(token)/".utf8)
        state.append(try notebookJSON(live.missing.mapValues(\.path)))
        return notebookObjectHash(state)
    }

    public func currentDigest(owner: NotebookVersionOwner) throws -> String {
        try currentToken(observe(owner, allowMissing: true), owner: owner)
    }

    private func entry(_ live: ObservedNotebook, reason: NotebookVersionReason, label: String?) -> VersionEntry {
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 * 1_000_000) / 1_000_000)
        let info = NotebookVersionInfo(id: UUID().uuidString, owner: live.content.owner, title: live.content.title, createdAt: now,
                        reason: reason, label: trimmed?.isEmpty == false ? trimmed : nil, digest: live.digest,
                        recordCount: live.content.records.count, assetCount: live.content.assets.count, logicalBytes: live.bytes,
                        sourceRevisionSHA256: live.content.sourceRevisionSHA256)
        return VersionEntry(info: info, records: live.content.records, assets: live.content.assets)
    }

    private func infos(_ condition: String, values: [String], limit: String = "") throws -> [NotebookVersionInfo] {
        let sql = "SELECT info_json FROM notebook_versions \(condition) ORDER BY created_at_us DESC, rowid DESC \(limit)"
        return try db.queryTextRows(sql, values).map { try decodeNotebookJSON(NotebookVersionInfo.self, Data($0[0].utf8)) }
    }

    public func list(owner: NotebookVersionOwner? = nil) throws -> [NotebookVersionInfo] {
        if let owner { return try infos("WHERE owner_kind=? AND owner_id=?", values: [owner.kind.rawValue,owner.id]) }
        return try infos("", values: [])
    }

    private func selected(_ id: String) throws -> VersionEntry {
        guard let info = try infos("WHERE id=?", values: [id]).first else { throw NotebookVersionError.notFound }
        guard info.id == id else { throw NotebookVersionError.invalidArchive }
        return try references(info)
    }

    func references(_ info: NotebookVersionInfo) throws -> VersionEntry {
        let rows = try db.queryTextRows("SELECT role,name,hash,extension FROM notebook_version_refs WHERE version_id=?", [info.id])
        var records = [String:String](), assets = [String:VersionAsset]()
        for row in rows {
            switch row[0] {
            case "record": records[row[1]] = row[2]
            case "asset": assets[row[1]] = .init(hash: row[2], fileExtension: row[3])
            default: throw NotebookVersionError.invalidArchive
            }
        }
        return .init(info: info, records: records, assets: assets)
    }

    func insertEntry(_ value: VersionEntry) throws {
        let info = value.info
        _ = try db.queryTextRows("INSERT INTO notebook_versions(id,owner_kind,owner_id,created_at_us,info_json) VALUES(?,?,?,?,?)",
                   [info.id,info.owner.kind.rawValue,info.owner.id,String(Int64((info.createdAt.timeIntervalSince1970 * 1_000_000).rounded())),
                    String(decoding: try notebookJSON(info), as: UTF8.self)])
        let sql = "INSERT INTO notebook_version_refs(version_id,role,name,hash,extension) VALUES(?,?,?,?,?)"
        for (key,hash) in value.records { _ = try db.queryTextRows(sql, [info.id,"record",key,hash,""]) }
        for (key,asset) in value.assets { _ = try db.queryTextRows(sql, [info.id,"asset",key,asset.hash,asset.fileExtension]) }
        db.markVersionCatalogChanged()
    }

    private func objectLength(_ hash: String) throws -> Int64? {
        try db.queryTextRows("SELECT length(bytes) FROM notebook_version_objects WHERE hash=?", [hash]).first.flatMap { Int64($0[0]) }
    }

    private func persist(_ live: ObservedNotebook, reason: NotebookVersionReason, label: String?) throws -> NotebookVersionInfo {
        let value = entry(live, reason: reason, label: label)
        let hashes = Array(Set(value.records.values).union(value.assets.values.map(\.hash)))
        var existing = Set<String>()
        for i in stride(from: 0, to: hashes.count, by: 400) {
            let chunk = Array(hashes[i..<min(i + 400, hashes.count)])
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            existing.formUnion(try db.queryTextRows("SELECT hash FROM notebook_version_objects WHERE hash IN (\(marks))", chunk).map { $0[0] })
        }
        for (key,hash) in value.records where existing.insert(hash).inserted {
            guard let data = live.snapshot.records[key] else { throw NotebookVersionError.invalidArchive }
            try db.insertNotebookVersionObject(data, hash: hash)
        }
        var recovered = Set<String>()
        for (key,asset) in value.assets {
            guard let file = live.files[key] else {
                guard live.missing[key] != nil else { throw NotebookVersionError.invalidArchive }
                if recovered.insert(asset.hash).inserted { _ = try storedObject(asset.hash) }
                continue
            }
            if existing.insert(asset.hash).inserted {
                let data = try Data(contentsOf: file.url, options: .mappedIfSafe)
                guard notebookObjectHash(data) == asset.hash else { throw NotebookVersionError.changed }
                try db.insertNotebookVersionObject(data, hash: asset.hash)
            }
            _ = try db.queryTextRows("INSERT OR REPLACE INTO notebook_version_file_cache(path,stamp,hash) VALUES(?,?,?)",
                                     [file.url.path,file.stamp,asset.hash])
        }
        try verifyFiles(live.files)
        guard try sourceRevision(live.snapshot) == live.content.sourceRevisionSHA256 else { throw NotebookVersionError.changed }
        try insertEntry(value)
        return value.info
    }

    public func save(owner: NotebookVersionOwner, reason: NotebookVersionReason = .manual, label: String? = nil) throws -> NotebookVersionInfo {
        guard let live = try observe(owner) else { throw NotebookVersionError.notFound }
        return try db.withVersionCatalogWrite {
            try checkCurrent(live, owner: owner)
            if reason == .idle || reason == .leave {
                if let latest = try infos("WHERE owner_kind=? AND owner_id=?", values: [owner.kind.rawValue,owner.id], limit: "LIMIT 1").first {
                    if latest.digest == live.digest { return latest }
                    if try sameContent(live, references(latest), object: storedObject) { return latest }
                }
            }
            return try persist(live, reason: reason, label: label)
        }
    }
}

extension NotebookVersionStore {
    private func storedObject(_ hash: String) throws -> Data {
        guard let data = try db.notebookVersionObject(hash), notebookObjectHash(data) == hash else { throw NotebookVersionError.invalidArchive }
        return data
    }

    func verifyEntry(_ entry: VersionEntry, owner: NotebookVersionOwner, sizes: [String:Int64]) throws {
        let info = entry.info
        let micros = info.createdAt.timeIntervalSince1970 * 1_000_000
        guard info.owner == owner else { throw NotebookVersionError.wrongOwner }
        guard !owner.id.isEmpty, UUID(uuidString: info.id) != nil, micros.isFinite, abs(micros) < Double(Int64.max),
              entry.records.count == info.recordCount, entry.assets.count == info.assetCount,
              entry.records.keys.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }),
              entry.assets.keys.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }) else { throw NotebookVersionError.invalidArchive }
        for file in entry.assets.values {
            let ext = file.fileExtension
            guard ext.utf8.count <= 12, ext.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) else {
                throw NotebookVersionError.invalidArchive
            }
        }
        var bytes: Int64 = 0
        for hash in Array(entry.records.values) + entry.assets.values.map(\.hash) {
            guard validHash(hash), let size = sizes[hash], size >= 0, bytes <= Int64.max - size else { throw NotebookVersionError.invalidArchive }
            bytes += size
        }
        guard info.sourceRevisionSHA256.map(validHash) ?? true else { throw NotebookVersionError.invalidArchive }
        let content = VersionContent(owner: owner, title: info.title, records: entry.records, assets: entry.assets,
                                     sourceRevisionSHA256: info.sourceRevisionSHA256)
        guard bytes == info.logicalBytes, try content.digest() == info.digest else { throw NotebookVersionError.invalidArchive }
    }

    private func materialize(_ asset: VersionAsset, bytes: Data) throws -> URL {
        let folder = db.mediaDirectoryURL.resolvingSymlinksInPath().appendingPathComponent("RestoredNotebookMedia", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard folder.resolvingSymlinksInPath().path == folder.path else { throw NotebookVersionError.invalidArchive }
        let suffix = asset.fileExtension.isEmpty ? "" : "." + asset.fileExtension
        var url = folder.appendingPathComponent(asset.hash + suffix)
        if FileManager.default.fileExists(atPath: url.path) {
            if url.resolvingSymlinksInPath().path == url.path, try fingerprint(FileStamp(url)) == asset.hash { return url }
            // Other notebooks may use the existing file. Preserve any independent edit to it.
            url = folder.appendingPathComponent(asset.hash + "-" + UUID().uuidString + suffix)
        }
        let temp = folder.appendingPathComponent(".writing-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        try bytes.write(to: temp, options: .withoutOverwriting)
        try FileManager.default.moveItem(at: temp, to: url)
        db.removeOnTransactionRollback(url)
        return url
    }

    private func restoreState(_ value: VersionEntry, object: (String) throws -> Data) throws {
        var sizes: [String:Int64] = [:]
        var records: [String:Data] = [:], assets: [String:URL] = [:], filesByHash: [String:URL] = [:]
        for (key,hash) in value.records {
            let data = try object(hash)
            guard notebookObjectHash(data) == hash else { throw NotebookVersionError.invalidArchive }
            sizes[hash] = Int64(data.count)
            records[key] = data
        }
        for (key,asset) in value.assets {
            let ext = asset.fileExtension
            guard validHash(asset.hash), ext.utf8.count <= 12, ext.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) else {
                throw NotebookVersionError.invalidArchive
            }
            let physicalKey = asset.hash + "." + ext
            if let existing = filesByHash[physicalKey] { assets[key] = existing; continue }
            let bytes = try object(asset.hash)
            guard notebookObjectHash(bytes) == asset.hash else { throw NotebookVersionError.invalidArchive }
            sizes[asset.hash] = Int64(bytes.count)
            let url = try materialize(asset, bytes: bytes)
            filesByHash[physicalKey] = url
            assets[key] = url
        }
        try verifyEntry(value, owner: value.info.owner, sizes: sizes)
        try db.restoreNotebookState(.init(owner: value.info.owner, title: value.info.title, records: records, assetFiles: assets))
    }

    private func equivalentDocumentRef(_ key: String, current: Data?, hash: String,
                                       object: (String) throws -> Data) throws -> Bool {
        guard key.hasPrefix("document-ref/"), let current,
              var now = (try? JSONSerialization.jsonObject(with: current)) as? [String:Any],
              let id = now["id"] as? String, db.getDocument(id: id) != nil else { return false }
        let bytes = try object(hash)
        guard notebookObjectHash(bytes) == hash else { throw NotebookVersionError.invalidArchive }
        guard var saved = (try? JSONSerialization.jsonObject(with: bytes)) as? [String:Any], saved["id"] as? String == id else { return false }
        // Import and source reattachment can change storage URLs without changing a notebook's authored state.
        for field in ["file","original","base"] { now.removeValue(forKey: field); saved.removeValue(forKey: field) }
        return NSDictionary(dictionary: now).isEqual(to: saved)
    }

    private func sameContent(_ live: ObservedNotebook, _ saved: VersionEntry, object: (String) throws -> Data) throws -> Bool {
        guard live.missing.isEmpty else { return false }
        if live.digest == saved.info.digest { return true }
        guard live.content.owner == saved.info.owner, live.content.title == saved.info.title, live.content.assets == saved.assets,
              live.content.records.keys == saved.records.keys else { return false }
        for (key,hash) in saved.records where live.content.records[key] != hash {
            if try !equivalentDocumentRef(key, current: live.snapshot.records[key], hash: hash, object: object) { return false }
        }
        return true
    }

    private func restore(_ value: VersionEntry, live: ObservedNotebook?, expectedCurrent: String?, preserveCurrent: Bool,
                         object: (String) throws -> Data) throws -> NotebookVersionInfo {
        let owner = value.info.owner
        let token = try currentToken(live, owner: owner)
        if let expectedCurrent, expectedCurrent != token { throw NotebookVersionError.changed }
        try checkCurrent(live, owner: owner)
        if let live, !live.trashed, try sameContent(live, value, object: object) { return value.info }
        if preserveCurrent, let live {
            if let unknown = live.unknownMissing.sorted().first { throw NotebookVersionError.missingAsset(unknown) }
            _ = try persist(live, reason: .beforeRestore, label: live.missing.isEmpty ? nil : "恢复前（含已找回的历史媒体）")
        }
        try restoreState(value, object: object)
        if let live, try sourceRevision(live.snapshot) != live.content.sourceRevisionSHA256 { throw NotebookVersionError.changed }
        return value.info
    }

    @discardableResult
    public func restore(id: String, expectedCurrent: String? = nil) throws -> NotebookVersionInfo {
        let value = try db.withReadSnapshot { try selected(id) }
        let live = try observe(value.info.owner, allowMissing: true)
        return try db.inTransaction {
            guard try selected(id) == value else { throw NotebookVersionError.changed }
            return try restore(value, live: live, expectedCurrent: expectedCurrent, preserveCurrent: true) { hash in
                guard let data = try db.notebookVersionObject(hash) else { throw NotebookVersionError.invalidArchive }
                return data
            }
        }
    }

    public func preview(id: String) throws -> NotebookVersionPreview {
        let value = try db.withReadSnapshot { try selected(id) }
        let live = try observe(value.info.owner, allowMissing: true)
        var changed: [NotebookVersionChangedItem] = []
        func compare(_ present: [String:String], _ target: [String:String], asset: Bool) throws -> NotebookVersionDiff {
            var result = NotebookVersionDiff()
            for key in Set(present.keys).union(target.keys).sorted() where present[key] != target[key] {
                if !asset, let hash = target[key],
                   try equivalentDocumentRef(key, current: live?.snapshot.records[key], hash: hash, object: storedObject) { continue }
                let direction: NotebookVersionChangedItem.Direction
                if present[key] == nil { result.added += 1; direction = .added }
                else if target[key] == nil { result.removed += 1; direction = .removed }
                else { result.modified += 1; direction = .modified }
                guard changed.count < 100 else { continue }
                let role = key.split(separator: "/").first.map(String.init) ?? key
                var summary = role
                if !asset {
                    let bytes: Data?
                    if let hash = target[key], let length = try objectLength(hash), length <= 49_152 {
                        bytes = try storedObject(hash)
                    } else if target[key] == nil, let current = live?.snapshot.records[key], current.count <= 49_152 {
                        bytes = current
                    } else { bytes = nil }
                    if let bytes, let fields = (try? JSONSerialization.jsonObject(with: bytes)) as? [String:Any] {
                        for field in ["title","text","frontTitle","content","label","name"] {
                            if let content = fields[field] as? String, !content.isEmpty {
                                summary = String(content.prefix(120)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                                break
                            }
                        }
                    }
                }
                changed.append(.init(key: key, direction: direction, summary: summary, isAsset: asset))
            }
            return result
        }
        let recordDiff = try compare(live?.content.records ?? [:], value.records, asset: false)
        let displayAsset: (VersionAsset) -> String = { $0.hash + "." + $0.fileExtension }
        let presentAssets = live.map { current in current.content.assets.filter { current.missing[$0.key] == nil }.mapValues(displayAsset) } ?? [:]
        let assetDiff = try compare(presentAssets, value.assets.mapValues(displayAsset), asset: true)
        return try NotebookVersionPreview(version: value.info, currentDigest: currentToken(live, owner: value.info.owner),
                                     ownerExists: live != nil, ownerTrashed: live?.trashed ?? false, missingCurrentAssets: live?.missing.keys.sorted() ?? [],
                                     unrecoverableCurrentAssets: live?.unknownMissing.sorted() ?? [],
                                     records: recordDiff, assets: assetDiff, changes: changed)
    }

    public func remove(ids: Set<String>, owner: NotebookVersionOwner? = nil) throws {
        try db.withVersionCatalogWrite {
            var candidates = Set<String>(), removed = false
            for id in ids {
                guard let info = try infos("WHERE id=?", values: [id]).first else { continue }
                if let owner, info.owner != owner { throw NotebookVersionError.wrongOwner }
                candidates.formUnion(try db.queryTextRows("SELECT DISTINCT hash FROM notebook_version_refs WHERE version_id=?", [id]).map { $0[0] })
                _ = try db.queryTextRows("DELETE FROM notebook_versions WHERE id=?", [id])
                removed = true
            }
            let hashes = Array(candidates)
            for i in stride(from: 0, to: hashes.count, by: 400) {
                let chunk = Array(hashes[i..<min(i+400, hashes.count)])
                let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                _ = try db.queryTextRows("DELETE FROM notebook_version_objects WHERE hash IN (\(marks)) AND NOT EXISTS(SELECT 1 FROM notebook_version_refs r WHERE r.hash=notebook_version_objects.hash)", chunk)
            }
            if removed { db.markVersionCatalogChanged() }
        }
    }

    public func usage(owner: NotebookVersionOwner? = nil) throws -> NotebookVersionUsage {
        let condition = owner == nil ? "" : " WHERE v.owner_kind=? AND v.owner_id=?"
        let values = owner.map { [$0.kind.rawValue,$0.id] } ?? []
        return try db.withReadSnapshot {
            let versions = try db.queryTextRows("SELECT count(*),coalesce(sum(json_extract(v.info_json,'$.logicalBytes')),0) FROM notebook_versions v" + condition, values)[0]
            let shared = owner == nil ? "0" : "EXISTS(SELECT 1 FROM notebook_version_refs other JOIN notebook_versions x ON x.id=other.version_id WHERE other.hash=o.hash AND (x.owner_kind!=? OR x.owner_id!=?))"
            let sql = """
                WITH reachable AS (SELECT DISTINCT r.hash FROM notebook_versions v JOIN notebook_version_refs r ON r.version_id=v.id \(condition))
                SELECT count(*),coalesce(sum(length(o.bytes)),0),coalesce(sum(CASE WHEN \(shared) THEN 0 ELSE length(o.bytes) END),0)
                FROM reachable JOIN notebook_version_objects o ON o.hash=reachable.hash
                """
            let totals = try db.queryTextRows(sql, values + values)[0]
            var docs: [MarginDocument]
            if let owner {
                switch owner.kind {
                case .study: docs = (db.getStudySet(id: owner.id)?.documentIDs ?? []).compactMap(db.getDocument)
                case .document: docs = db.getDocument(id: owner.id).map { [$0] } ?? []
                }
            } else { docs = db.listDocuments(includeTrashed: true) }
            let refCondition = condition.isEmpty ? " WHERE " : condition + " AND "
            let historical = try db.queryTextRows("""
                SELECT DISTINCT r.hash FROM notebook_versions v JOIN notebook_version_refs r ON r.version_id=v.id
                \(refCondition) r.role='record' AND r.name LIKE 'document-ref/%'
                """, values)
            for row in historical {
                let ref = try NotebookVersionSnapshot.documentReference(storedObject(row[0]), in: db)
                docs.append(ref)
            }
            var paths = Set<String>()
            for doc in docs {
                paths.insert(doc.filePath)
                if let original = doc.originalFilePath { paths.insert(original) }
                if let base = doc.virtualPDF?.basePDFPath { paths.insert(base) }
            }
            return NotebookVersionUsage(versionCount: Int(versions[0]) ?? 0, objectCount: Int(totals[0]) ?? 0,
                           logicalBytes: Int64(versions[1]) ?? 0, physicalBytes: Int64(totals[1]) ?? 0, reclaimableBytes: Int64(totals[2]) ?? 0,
                           databaseBytes: Self.diskBytes([db.databasePath, db.databasePath+"-wal", db.databasePath+"-shm"]),
                           sourceDocumentBytes: Self.diskBytes(Array(paths)))
        }
    }

    public func compactStorage() throws -> NotebookVersionCompaction { try db.compactNotebookVersionStorage() }

    private static func diskBytes(_ paths: [String]) -> Int64 {
        var seen = Set<String>()
        var total: Int64 = 0
        func add(_ url: URL) {
            var value = stat()
            guard lstat(url.path, &value) == 0 else { return }
            let identity = "\(value.st_dev)/\(value.st_ino)"
            guard seen.insert(identity).inserted else { return }
            if (value.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) {
                total += Int64(value.st_blocks) * 512
            } else if (value.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
                      let children = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                for child in children { add(child) }
            }
        }
        for path in paths where !path.isEmpty { add(URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()) }
        return total
    }

    public func exportArchive(owner: NotebookVersionOwner) throws -> NotebookVersionArchive {
        try db.withReadSnapshot {
            let entries = try list(owner: owner).map(references)
            let index = NotebookVersionArchive.Index(formatVersion: 1, owner: owner, versions: entries)
            var objects: [String:Data] = [:]
            for hash in index.objectHashes {
                guard let data = try db.notebookVersionObject(hash) else { throw NotebookVersionError.invalidArchive }
                objects[hash] = data
            }
            let archive = NotebookVersionArchive(index: index, objects: objects)
            try validate(archive, owner: owner)
            return archive
        }
    }

    private func validate(_ archive: NotebookVersionArchive, owner: NotebookVersionOwner) throws {
        let index = archive.index
        guard index.owner == owner else { throw NotebookVersionError.wrongOwner }
        guard index.formatVersion == 1, !owner.id.isEmpty, !owner.id.utf8.contains(0),
              Set(index.versions.map(\.info.id)).count == index.versions.count,
              index.objectHashes == Set(archive.objects.keys) else { throw NotebookVersionError.invalidArchive }
        var sizes: [String:Int64] = [:]
        for (hash,data) in archive.objects {
            guard validHash(hash), notebookObjectHash(data) == hash else { throw NotebookVersionError.invalidArchive }
            sizes[hash] = Int64(data.count)
        }
        for entry in index.versions { try verifyEntry(entry, owner: owner, sizes: sizes) }
    }

    public func importArchive(_ archive: NotebookVersionArchive, expectedOwner: NotebookVersionOwner) throws {
        try validate(archive, owner: expectedOwner)
        try db.withVersionCatalogWrite {
            var additions: [VersionEntry] = []
            for value in archive.index.versions {
                if let info = try infos("WHERE id=?", values: [value.info.id]).first {
                    guard try references(info) == value else { throw NotebookVersionError.invalidArchive }
                } else { additions.append(value) }
            }
            for (hash,data) in archive.objects {
                if let found = try db.notebookVersionObject(hash) {
                    guard found == data else { throw NotebookVersionError.invalidArchive }
                } else { try db.insertNotebookVersionObject(data, hash: hash) }
            }
            for value in additions { try insertEntry(value) }
        }
    }

    public func snapshotArchive(owner: NotebookVersionOwner) throws -> NotebookVersionArchive {
        guard let live = try observe(owner) else { throw NotebookVersionError.notFound }
        let value = entry(live, reason: .manual, label: nil)
        var objects: [String:Data] = [:]
        for (key,hash) in value.records { objects[hash] = live.snapshot.records[key] }
        for (key,asset) in value.assets where objects[asset.hash] == nil {
            guard let url = live.files[key]?.url else { throw NotebookVersionError.invalidArchive }
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            guard notebookObjectHash(bytes) == asset.hash else { throw NotebookVersionError.changed }
            objects[asset.hash] = bytes
        }
        try db.withReadSnapshot { try checkCurrent(live, owner: owner) }
        return .init(index: .init(formatVersion: 1, owner: owner, versions: [value]), objects: objects)
    }

    public func restoreSnapshotArchive(_ archive: NotebookVersionArchive, expectedOwner: NotebookVersionOwner, preserveCurrent: Bool = true) throws {
        try validate(archive, owner: expectedOwner)
        guard archive.index.versions.count == 1 else { throw NotebookVersionError.invalidArchive }
        let live = try observe(expectedOwner, allowMissing: true)
        try db.inTransaction {
            _ = try restore(archive.index.versions[0], live: live, expectedCurrent: nil, preserveCurrent: preserveCurrent) { hash in
                guard let bytes = archive.objects[hash] else { throw NotebookVersionError.invalidArchive }
                return bytes
            }
        }
    }
}
