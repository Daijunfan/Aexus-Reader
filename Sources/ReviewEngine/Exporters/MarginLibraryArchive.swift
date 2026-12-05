import CryptoKit
import Darwin
import Foundation
import MarginCore

public struct LibraryBackupCopyStats: Codable, Equatable, Sendable {
    public fileprivate(set) var clonedFiles = 0
    public fileprivate(set) var usedPreviousDatabase = false
    public fileprivate(set) var sqliteComparedBytes: Int64 = 0
    public fileprivate(set) var sqlitePatchedBytes: Int64 = 0
}

public struct LibraryBackupReport: Codable, Equatable, Sendable {
    public let formatVersion: Int
    public let mode: LibraryBackupMode
    public let createdAt: Date
    public let createdAtMicroseconds: Int64
    public let packagePath: String
    public let packageDigest: String
    /// Restored SQLite file; the checksums below always describe the original portable payload.
    public internal(set) var libraryPath: String?
    public let databaseSHA256: String
    public let databaseBytes: Int64
    public let totalBytes: Int64
    public let fileCount: Int
    public let directoryCount: Int
    public let sourceDocumentCount: Int
    public let omittedSourceDocumentCount: Int
    public let counts: [String:Int]
    public let retainedPreviousPath: String?
    public let copyStats: LibraryBackupCopyStats?
}

/// A Finder directory package. Only the small file index is decoded as a whole.
/// SQLite, documents, and authored media are hashed and transferred in bounded blocks.
public enum MarginLibraryArchive {
    private static let schema = "com.aexus.marginreader.library-backup"
    private static let databaseName = "library.sqlite"
    private static let fm = FileManager.default

    private enum Kind: String, Codable { case file, directory }
    private struct Entry: Codable {
        let path: String
        let kind: Kind
        let size: Int64
        let hash: String?
    }
    private struct Index: Codable {
        let schema: String
        let formatVersion: Int
        let createdAt: Date
        let createdAtMicroseconds: Int64?
        let inventory: LibraryBackupInventory
        let entries: [Entry]
    }
    private struct Stamp: Equatable {
        let device: dev_t, inode: ino_t
        let size: Int64
        let type: mode_t
        let modified: timespec, changed: timespec
        init(_ value: stat) {
            device = value.st_dev; inode = value.st_ino; size = Int64(value.st_size)
            type = value.st_mode & mode_t(S_IFMT)
            modified = value.st_mtimespec; changed = value.st_ctimespec
        }
        var kind: Kind { type == mode_t(S_IFDIR) ? .directory : .file }
        func matches(_ other: Self, renamed: Bool = false) -> Bool {
            device == other.device && inode == other.inode && type == other.type && size == other.size
                && modified.tv_sec == other.modified.tv_sec && modified.tv_nsec == other.modified.tv_nsec
                && (renamed || (changed.tv_sec == other.changed.tv_sec && changed.tv_nsec == other.changed.tv_nsec))
        }
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.matches(rhs) }
    }
    private struct Item {
        let url: URL
        let stamp: Stamp
    }
    private struct OpenPackage {
        let index: Index
        let digest: String
        let payload: [String:Item]
        let all: [String:Stamp]
    }

    @discardableResult
    public static func export(database: MarginDatabase, mode: LibraryBackupMode, to url: URL,
                              sharingBlocksWith predecessor: URL? = nil) throws -> LibraryBackupReport {
        let output = try destination(url, package: true)
        let liveRoot = MarginWholeLibraryBackup.storageRoot(for: database)
        let dbPath = URL(fileURLWithPath: database.databasePath).standardizedFileURL.resolvingSymlinksInPath()
        if database.databasePath != ":memory:", try contains(dbPath, in: output) { throw WholeLibraryBackupError.conflict(output.path) }
        for name in ["Media","ManagedDocuments"] where try overlaps(output, liveRoot.appendingPathComponent(name)) {
            throw WholeLibraryBackupError.conflict(output.path)
        }
        let sources = try database.withReadSnapshot { database.listDocuments(includeTrashed: true) }
        for doc in sources {
            for path in [doc.filePath, doc.originalFilePath, doc.virtualPDF?.basePDFPath].compactMap({ $0 }) where !path.isEmpty {
                if try overlaps(output, URL(fileURLWithPath: path)) { throw WholeLibraryBackupError.conflict(output.path) }
            }
        }
        let previous = try authorizedDestination(output, replacingPackage: true)
        let priorPayload = predecessor.flatMap { location in
            try? open(destination(location, package: true)).payload
        } ?? [:]
        let captureDir = try privateDirectory(in: physicalDirectory(fm.temporaryDirectory), name: "aexus-library-capture")
        defer { try? fm.removeItem(at: captureDir) }
        let capture = try MarginWholeLibraryBackup.capture(database: database, mode: mode, in: captureDir)
        let inventory = capture.inventory
        try checkInventory(inventory)
        guard Set(capture.sources.keys) == Set(inventory.files.map(\.relativePath)) else { throw invalid("文件清单与来源不符") }
        var input = [databaseName: try observed(destination(capture.databaseURL, package: false))]
        for file in inventory.files {
            guard let location = capture.sources[file.relativePath] else { throw invalid(file.relativePath) }
            let source = try destination(location, package: false)
            if try overlaps(output, source) || overlaps(captureDir, source) { throw WholeLibraryBackupError.conflict(source.path) }
            let root = try observed(source)
            guard (root.stamp.kind == .directory) == file.isDirectory else { throw invalid(file.relativePath) }
            input[file.relativePath] = root
            if file.isDirectory {
                for (key,item) in try children(of: source) { input[file.relativePath + "/" + key] = item }
            }
        }
        return try staging(for: output) { stage, keep in
            let library = stage.appendingPathComponent("Library", isDirectory: true)
            try makeDirectory(library)
            var directories = Set(input.compactMap { $1.stamp.kind == .directory ? $0 : nil })
            for path in input.keys { directories.formUnion(parents(of: path)) }
            var entries = [Entry](), stats = LibraryBackupCopyStats()
            for path in directories.sorted() {
                try makeDirectory(member(path, in: library))
                entries.append(Entry(path: path, kind: .directory, size: 0, hash: nil))
            }
            for path in input.keys.sorted() {
                guard let item = input[path], item.stamp.kind == .file else { continue }
                let hash = try copyForExport(item, previous: priorPayload[path], to: member(path, in: library),
                                             database: path == databaseName, stats: &stats)
                entries.append(Entry(path: path, kind: .file, size: item.stamp.size, hash: hash))
            }
            let micros = Int64((Date().timeIntervalSince1970 * 1_000_000).rounded(.down))
            let index = Index(schema: schema, formatVersion: 1, createdAt: Date(timeIntervalSince1970: Double(micros / 1_000_000)),
                              createdAtMicroseconds: micros, inventory: inventory, entries: entries.sorted { $0.path < $1.path })
            try checkIndex(index)
            let seal = try writeIndex(index, at: stage)
            try MarginWholeLibraryBackup.validateCapture(databaseAt: library.appendingPathComponent(databaseName), inventory: inventory)
            for item in input.values { try unchanged(item) }
            let retained = try publish(stage, to: output, previous: previous, keep: &keep)
            return try report(index, digest: seal, package: output, restored: nil, retained: retained, stats: stats)
        }
    }

    /// Metadata-only listing. The sealed index supplies the payload sizes and hashes.
    public static func summary(at url: URL) throws -> LibraryBackupReport {
        let root = try destination(url, package: true)
        let header = try readHeader(root)
        return try report(header.index, digest: header.digest, package: root, restored: nil, retained: nil)
    }

    public static func inspect(at url: URL) throws -> LibraryBackupReport {
        let root = try destination(url, package: true)
        let package = try open(root)
        try verify(package, at: root, copyingTo: nil)
        return try report(package.index, digest: package.digest, package: root, restored: nil, retained: nil)
    }

    @discardableResult
    public static func restoreNew(from url: URL, to library: URL, expectedPackageDigest: String? = nil) throws -> LibraryBackupReport {
        let root = try destination(url, package: true), output = try destination(library, package: false)
        guard try !overlaps(root, output) else { throw WholeLibraryBackupError.conflict(output.path) }
        let previous = try authorizedDestination(output, replacingPackage: false)
        let package = try open(root)
        if let expectedPackageDigest, package.digest != expectedPackageDigest.lowercased() {
            throw WholeLibraryBackupError.conflict("备份包已在预览后更改")
        }
        return try staging(for: output) { stage, keep in
            try verify(package, at: root, copyingTo: stage)
            try MarginWholeLibraryBackup.relocate(databaseAt: stage.appendingPathComponent(databaseName),
                                                  inventory: package.index.inventory, to: output)
            try verifyIdentity(package.all, root: root)
            try Task.checkCancellation()
            let retained = try publish(stage, to: output, previous: previous, keep: &keep)
            return try report(package.index, digest: package.digest, package: root, restored: output.appendingPathComponent(databaseName), retained: retained)
        }
    }

    private static func invalid(_ detail: String) -> WholeLibraryBackupError { .invalid(detail) }

    private static func destination(_ url: URL, package: Bool) throws -> URL {
        let path = url.standardizedFileURL
        guard url.isFileURL, !path.lastPathComponent.isEmpty, path.path != "/",
              !package || path.pathExtension.lowercased() == "aexusbackup" else { throw invalid("请选择本地 .aexusbackup 备份包或新的资料库目录") }
        return try physicalDirectory(path.deletingLastPathComponent()).appendingPathComponent(path.lastPathComponent)
    }

    // Foundation canonicalizes /private/var back to /var on macOS. Kernel O_NOFOLLOW_ANY
    // needs the physical spelling of the selected root; descendant components stay unresolved.
    private static func physicalDirectory(_ directory: URL) throws -> URL {
        var cursor = directory, absent: [String] = []
        while true {
            if let resolved = realpath(cursor.path, nil) {
                defer { free(resolved) }
                let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
                return absent.reversed().reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
            }
            guard errno == ENOENT, cursor.path != "/" else { throw posix(cursor.path) }
            absent.append(cursor.lastPathComponent)
            cursor.deleteLastPathComponent()
        }
    }

    private static func member(_ path: String, in root: URL) throws -> URL {
        guard path == databaseName || path == "Media" || path == "ManagedDocuments" || MarginWholeLibraryBackup.isValidRelativePath(path) else {
            throw invalid(path)
        }
        return path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
    }

    private static func contains(_ child: URL, in parent: URL) throws -> Bool {
        try physicalDirectory(child).pathComponents.starts(with: physicalDirectory(parent).pathComponents)
    }
    private static func overlaps(_ a: URL, _ b: URL) throws -> Bool { try contains(a, in: b) || contains(b, in: a) }

    private static func posix(_ path: String) -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey:path]) }

    private static func stamp(_ url: URL) throws -> Stamp? {
        var value = stat()
        if lstat(url.path, &value) != 0 {
            if errno == ENOENT { return nil }
            throw posix(url.path)
        }
        let result = Stamp(value)
        guard result.type == mode_t(S_IFDIR) || result.type == mode_t(S_IFREG) else { throw invalid("备份只接受普通文件和目录：\(url.path)") }
        return result
    }
    private static func observed(_ url: URL) throws -> Item {
        guard let value = try stamp(url) else { throw WholeLibraryBackupError.missing(url.path) }
        return Item(url: url, stamp: value)
    }
    private static func unchanged(_ item: Item) throws {
        guard try stamp(item.url) == item.stamp else { throw WholeLibraryBackupError.conflict(item.url.path) }
    }

    private static func children(of root: URL) throws -> [String:Item] {
        var found = [String:Item](), pending = [(root,"")]
        while let (folder,prefix) = pending.popLast() {
            try Task.checkCancellation()
            guard try physicalDirectory(folder).path == folder.path else { throw invalid(folder.path) }
            let contents = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            for url in contents {
                let path = prefix.isEmpty ? url.lastPathComponent : prefix + "/" + url.lastPathComponent
                let item = try observed(url)
                found[path] = item
                if item.stamp.kind == .directory { pending.append((url,path)) }
            }
        }
        return found
    }

    private static func parents(of path: String) -> [String] {
        var parts = path.split(separator: "/")
        var result = [String]()
        while parts.count > 1 { parts.removeLast(); result.append(parts.joined(separator: "/")) }
        return result
    }

    private static func checkInventory(_ plan: LibraryBackupInventory) throws {
        let included = Set(plan.sourceDocumentIDs), omitted = Set(plan.omittedSourceDocumentIDs)
        guard included.count == plan.sourceDocumentIDs.count, omitted.count == plan.omittedSourceDocumentIDs.count,
              included.isDisjoint(with: omitted), !included.contains(""), !omitted.contains(""),
              plan.counts.values.allSatisfy({ $0 >= 0 }) else { throw invalid("文档范围或记录数量错误") }
        let roots = Set(plan.files.map(\.relativePath))
        guard roots.count == plan.files.count else { throw invalid("重复的备份来源") }
        for file in plan.files {
            guard MarginWholeLibraryBackup.isValidRelativePath(file.relativePath), roots.isDisjoint(with: parents(of: file.relativePath)),
                  !([.notesOnly,.notesAndHistory].contains(plan.mode) && file.kind == .document)
            else { throw invalid("无效的文件归属：\(file.relativePath)") }
        }
    }

    private static func checkIndex(_ index: Index) throws {
        guard index.schema == schema, index.formatVersion == 1 else { throw invalid("未知的整库备份格式") }
        if let precise = index.createdAtMicroseconds {
            guard precise >= 0, Double(precise / 1_000_000) == floor(index.createdAt.timeIntervalSince1970) else { throw invalid("备份时间不一致") }
        }
        try checkInventory(index.inventory)
        let roots = Dictionary(uniqueKeysWithValues: index.inventory.files.map { ($0.relativePath, $0.isDirectory ? Kind.directory : .file) })
        let folders = Set(roots.keys.flatMap(parents))
        var kinds = [String:Kind](), unique = Set<String>(), bytes: Int64 = 0
        for entry in index.entries {
            let key = entry.path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            guard unique.insert(key).inserted else { throw invalid("重复或大小写冲突的路径：\(entry.path)") }
            if entry.path != databaseName {
                let structural = folders.contains(entry.path) && entry.kind == .directory
                let underDirectory = parents(of: entry.path).contains { roots[$0] == .directory }
                let validPath = MarginWholeLibraryBackup.isValidRelativePath(entry.path) || ["Media","ManagedDocuments"].contains(entry.path)
                guard validPath, roots[entry.path] == entry.kind || structural || underDirectory else { throw invalid(entry.path) }
            } else if entry.kind != .file { throw invalid(databaseName) }
            switch entry.kind {
            case .directory: guard entry.hash == nil, entry.size == 0 else { throw invalid(entry.path) }
            case .file:
                guard entry.size >= 0, bytes <= Int64.max - entry.size, let value = entry.hash, isHash(value) else { throw invalid(entry.path) }
                bytes += entry.size
            }
            kinds[entry.path] = entry.kind
        }
        guard kinds[databaseName] == .file, roots.allSatisfy({ kinds[$0.key] == $0.value }),
              index.entries.allSatisfy({ parents(of: $0.path).allSatisfy { kinds[$0] == .directory } }) else {
            throw invalid("缺少资料库文件或父目录")
        }
    }

    private static func isHash(_ hash: String) -> Bool {
        hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func digest(_ hash: SHA256.Digest) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var text = [UInt8]()
        text.reserveCapacity(64)
        for byte in hash { text.append(digits[Int(byte >> 4)]); text.append(digits[Int(byte & 15)]) }
        return String(decoding: text, as: UTF8.self)
    }

    private static func reader(_ item: Item) throws -> FileHandle {
        guard item.stamp.kind == .file else { throw invalid(item.url.path) }
        let fd = Darwin.open(item.url.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw posix(item.url.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var opened = stat()
        guard fstat(fd, &opened) == 0, Stamp(opened) == item.stamp else { throw WholeLibraryBackupError.conflict(item.url.path) }
        return handle
    }

    private static func stream(_ source: Item, to target: URL?) throws -> String {
        let input = try reader(source)
        defer { try? input.close() }
        var output: FileHandle?
        if let target {
            let fd = Darwin.open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, mode_t(0o600))
            guard fd >= 0 else { throw posix(target.path) }
            output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
        defer { try? output?.close() }
        var hashing = SHA256(), count: Int64 = 0
        while true {
            try Task.checkCancellation()
            let size = try autoreleasepool { () throws -> Int in
                guard let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty else { return 0 }
                hashing.update(data: data)
                try output?.write(contentsOf: data)
                return data.count
            }
            if size == 0 { break }
            count += Int64(size)
        }
        guard count == source.stamp.size else { throw WholeLibraryBackupError.conflict(source.url.path) }
        try unchanged(source)
        try output?.synchronize()
        return digest(hashing.finalize())
    }

    private static func writeIndex(_ value: Index, at root: URL) throws -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(value)
        try data.write(to: root.appendingPathComponent("manifest.json"), options: .atomic)
        let seal = digest(SHA256.hash(data: data))
        try Data((seal + "\n").utf8).write(to: root.appendingPathComponent("manifest.sha256"), options: .atomic)
        return seal
    }

    private static func metadata(_ item: Item) throws -> Data {
        let handle = try reader(item)
        defer { try? handle.close() }
        let data = try handle.readToEnd() ?? Data()
        try unchanged(item)
        return data
    }

    private static func readHeader(_ root: URL, replacing: Bool = false) throws -> (index: Index, digest: String, library: Item, controls: [String:Stamp]) {
        let directory = try observed(root)
        guard directory.stamp.kind == .directory else { throw invalid(root.path) }
        var names = Set(try fm.contentsOfDirectory(atPath: root.path))
        var finder: Item?
        if !replacing && names.contains(".DS_Store") {
            finder = try observed(root.appendingPathComponent(".DS_Store"))
            guard finder?.stamp.kind == .file else { throw invalid(".DS_Store") }
            names.remove(".DS_Store")
        }
        guard names == ["manifest.json","manifest.sha256","Library"] else { throw invalid("备份包根目录包含缺失或未声明的成员") }
        let manifest = try observed(root.appendingPathComponent("manifest.json")), checksum = try observed(root.appendingPathComponent("manifest.sha256"))
        guard checksum.stamp.size == 65 else { throw invalid("索引校验文件长度错误") }
        let sealed = try metadata(checksum), seal = try stream(manifest, to: nil)
        guard Data((seal + "\n").utf8) == sealed else { throw invalid("备份索引校验失败") }
        let data = try metadata(manifest)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let index = try decoder.decode(Index.self, from: data)
        try checkIndex(index)
        let library = try observed(root.appendingPathComponent("Library", isDirectory: true))
        guard library.stamp.kind == .directory else { throw invalid("资料库成员必须是目录") }
        var controls = ["": directory.stamp, "Library": library.stamp, "manifest.json": manifest.stamp, "manifest.sha256": checksum.stamp]
        controls[".DS_Store"] = finder?.stamp
        return (index, seal, library, controls)
    }

    private static func open(_ root: URL, replacing: Bool = false) throws -> OpenPackage {
        let header = try readHeader(root, replacing: replacing)
        let index = header.index
        let complete = try children(of: header.library.url)
        let declared = Set(index.entries.map(\.path))
        let disk = replacing ? complete : complete.filter { path, item in
            declared.contains(path) || item.url.lastPathComponent != ".DS_Store" || item.stamp.kind != .file
        }
        guard disk.count == index.entries.count else { throw invalid("文件数量与索引不一致") }
        for member in index.entries {
            guard let item = disk[member.path], item.stamp.kind == member.kind,
                  member.kind == .directory || member.size == item.stamp.size else { throw invalid(member.path) }
        }
        var all = header.controls
        for (key,item) in complete { all["Library/" + key] = item.stamp }
        return OpenPackage(index: index, digest: header.digest, payload: disk, all: all)
    }

    private static func verify(_ package: OpenPackage, at root: URL, copyingTo output: URL?) throws {
        for entry in package.index.entries {
            guard let item = package.payload[entry.path] else { throw invalid(entry.path) }
            let target = try output.map { try member(entry.path, in: $0) }
            if entry.kind == .directory {
                if let target { try makeDirectory(target) }
            } else {
                if let target { try makeDirectory(target.deletingLastPathComponent()) }
                guard try stream(item, to: target) == entry.hash else { throw invalid("成员 SHA-256 不匹配：\(entry.path)") }
            }
        }
        let db = (output ?? root.appendingPathComponent("Library")).appendingPathComponent(databaseName)
        try MarginWholeLibraryBackup.validateCapture(databaseAt: db, inventory: package.index.inventory)
        try verifyIdentity(package.all, root: root)
    }

    private static func report(_ value: Index, digest: String, package: URL, restored: URL?, retained: String?, stats: LibraryBackupCopyStats? = nil) throws -> LibraryBackupReport {
        guard let database = value.entries.first(where: { $0.path == databaseName }), let checksum = database.hash else { throw invalid(databaseName) }
        let files = value.entries.filter { $0.kind == .file }
        let micros = value.createdAtMicroseconds ?? Int64(value.createdAt.timeIntervalSince1970 * 1_000_000)
        return .init(formatVersion: value.formatVersion, mode: value.inventory.mode,
                     createdAt: Date(timeIntervalSince1970: Double(micros) / 1_000_000), createdAtMicroseconds: micros, packagePath: package.path,
                     packageDigest: digest, libraryPath: restored?.path, databaseSHA256: checksum, databaseBytes: database.size,
                     totalBytes: files.reduce(0) { $0 + $1.size }, fileCount: files.count, directoryCount: value.entries.count - files.count,
                     sourceDocumentCount: value.inventory.sourceDocumentIDs.count, omittedSourceDocumentCount: value.inventory.omittedSourceDocumentIDs.count,
                     counts: value.inventory.counts, retainedPreviousPath: retained, copyStats: stats)
    }

    private static func makeDirectory(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private static func privateDirectory(in parent: URL, name: String) throws -> URL {
        let folder = parent.appendingPathComponent("." + name + "-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return folder
    }

    private static func verifyIdentity(_ recorded: [String:Stamp], root: URL, renamed: Bool = false) throws {
        for (name,before) in recorded {
            let url = name.isEmpty ? root : root.appendingPathComponent(name)
            guard let now = try stamp(url), before.matches(now, renamed: renamed && name.isEmpty) else {
                throw WholeLibraryBackupError.conflict(url.path)
            }
        }
        if renamed {
            let expected = Set(recorded.keys.filter { !$0.isEmpty && !$0.contains("/") })
            guard Set(try fm.contentsOfDirectory(atPath: root.path)) == expected else { throw WholeLibraryBackupError.conflict(root.path) }
        }
    }

    private static func authorizedDestination(_ url: URL, replacingPackage: Bool) throws -> [String:Stamp]? {
        guard let root = try stamp(url) else { return nil }
        guard root.kind == .directory else { throw WholeLibraryBackupError.conflict(url.path) }
        if try fm.contentsOfDirectory(atPath: url.path).isEmpty { return ["":root] }
        guard replacingPackage else { throw WholeLibraryBackupError.conflict("目标资料库目录必须是新目录或空目录：\(url.path)") }
        let previous = try open(url, replacing: true)
        try verify(previous, at: url, copyingTo: nil)
        return previous.all
    }

    private static func staging<T>(for target: URL, _ work: (URL, inout Bool) throws -> T) throws -> T {
        let parent = target.deletingLastPathComponent()
        var cursor = parent, missing: [URL] = []
        while try stamp(cursor) == nil {
            missing.append(cursor)
            cursor = cursor.deletingLastPathComponent()
        }
        var made: [URL] = []
        var completed = false
        defer {
            if !completed {
                for item in made.reversed() { _ = rmdir(item.path) }
            }
        }
        for item in missing.reversed() {
            try fm.createDirectory(at: item, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            made.append(item)
        }
        let stage = try privateDirectory(in: parent, name: "aexus-library-publish")
        var keep = false
        defer { if !keep, fm.fileExists(atPath: stage.path) { try? fm.removeItem(at: stage) } }
        let result = try work(stage, &keep)
        completed = true
        return result
    }

    private static func publish(_ stage: URL, to output: URL, previous: [String:Stamp]?, keep: inout Bool) throws -> String? {
        try Task.checkCancellation()
        guard let previous else {
            guard renamex_np(stage.path, output.path, UInt32(RENAME_EXCL)) == 0 else { throw posix(output.path) }
            return nil
        }
        try verifyIdentity(previous, root: output)
        let incoming = try observed(stage)
        guard renamex_np(stage.path, output.path, UInt32(RENAME_SWAP)) == 0 else { throw posix(output.path) }
        do {
            try verifyIdentity(previous, root: stage, renamed: true)
        } catch {
            guard let current = try? stamp(output), current.device == incoming.stamp.device, current.inode == incoming.stamp.inode,
                  renamex_np(stage.path, output.path, UInt32(RENAME_SWAP)) == 0 else {
                keep = true
                throw WholeLibraryBackupError.conflict("目标在发布时发生变化，先前目录已保留于 \(stage.path)")
            }
            throw error
        }
        do { try fm.removeItem(at: stage); return nil }
        catch { keep = true; return stage.path }
    }
}

extension MarginLibraryArchive {
    /// A clone always receives its own inode. Editing it cannot write through to a previous backup.
    private static func cloneRegular(_ item: Item, to target: URL) throws -> Bool {
        guard item.stamp.kind == .file else { return false }
        let input = try reader(item)
        defer { try? input.close() }
        var source = stat()
        guard fstat(input.fileDescriptor, &source) == 0 else { throw posix(item.url.path) }
        guard source.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) == 0 else { return false }
        guard fclonefileat(input.fileDescriptor, AT_FDCWD, target.path, UInt32(CLONE_NOOWNERCOPY | CLONE_NOFOLLOW_ANY)) == 0 else {
            if errno == EEXIST { throw posix(target.path) }
            return false
        }
        let copy = try observed(target)
        guard copy.stamp.device != item.stamp.device || copy.stamp.inode != item.stamp.inode else { throw invalid(target.path) }
        guard chmod(target.path, mode_t(0o600)) == 0 else { throw posix(target.path) }
        return true
    }

    private static func copyForExport(_ source: Item, previous: Item?, to target: URL, database: Bool,
                              stats: inout LibraryBackupCopyStats) throws -> String {
        func fromPrevious(_ previous: Item) throws -> (String, Int64)? {
            let copy = target.deletingLastPathComponent().appendingPathComponent(".aexus-delta-" + UUID().uuidString)
            defer { if fm.fileExists(atPath: copy.path) { try? fm.removeItem(at: copy) } }
            do {
                guard try cloneRegular(previous, to: copy) else { return nil }
                let (expected, written) = try patchClone(source, copy: copy)
                guard try stream(observed(copy), to: nil) == expected else { return nil }
                guard renamex_np(copy.path, target.path, UInt32(RENAME_EXCL)) == 0 else { throw posix(target.path) }
                return (expected, written)
            } catch {
                try Task.checkCancellation()
                try unchanged(source)
                return nil   // An optional, disappeared or damaged predecessor cannot prevent a fresh export.
            }
        }
        if database, let previous, let (hash, written) = try fromPrevious(previous) {
            stats.clonedFiles += 1
            stats.usedPreviousDatabase = true
            stats.sqliteComparedBytes = source.stamp.size
            stats.sqlitePatchedBytes = written
            return hash
        }
        if try cloneRegular(source, to: target) {
            let hash = try stream(observed(target), to: nil)
            try unchanged(source)
            stats.clonedFiles += 1
            return hash
        }
        if !database, let previous, let (hash, _) = try fromPrevious(previous) {
            stats.clonedFiles += 1
            return hash
        }
        return try stream(source, to: target)
    }

    /// Compare a MiB per read, writing only adjacent runs of changed 4 KiB blocks.
    private static func patchClone(_ source: Item, copy: URL) throws -> (String, Int64) {
        let input = try reader(source), output = try FileHandle(forUpdating: copy)
        defer { try? input.close(); try? output.close() }
        let priorSize = try observed(copy).stamp.size
        var offset: Int64 = 0, written: Int64 = 0, hash = SHA256()
        while true {
            try Task.checkCancellation()
            let count = try autoreleasepool { () throws -> Int in
                guard let current = try input.read(upToCount: 1 << 20), !current.isEmpty else { return 0 }
                try output.seek(toOffset: UInt64(offset))
                let prior = try output.read(upToCount: current.count) ?? Data()
                hash.update(data: current)
                try current.withUnsafeBytes { (new: UnsafeRawBufferPointer) in
                    try prior.withUnsafeBytes { (old: UnsafeRawBufferPointer) in
                        func put(_ range: Range<Int>) throws {
                            var position = range.lowerBound
                            while position < range.upperBound {
                                let n = pwrite(output.fileDescriptor, new.baseAddress!.advanced(by: position), range.upperBound - position, offset + Int64(position))
                                if n < 0 && errno == EINTR { continue }
                                guard n > 0 else { throw posix(copy.path) }
                                position += n
                                written += Int64(n)
                            }
                        }
                        var start: Int?
                        for i in stride(from: 0, to: new.count, by: 4096) {
                            let end = min(i + 4096, new.count)
                            let equal = end <= old.count && memcmp(new.baseAddress!.advanced(by: i), old.baseAddress!.advanced(by: i), end-i) == 0
                            if equal {
                                if let first = start { try put(first..<i); start = nil }
                            } else if start == nil { start = i }
                        }
                        if let first = start { try put(first..<new.count) }
                    }
                }
                return current.count
            }
            if count == 0 { break }
            offset += Int64(count)
        }
        guard offset == source.stamp.size else { throw WholeLibraryBackupError.conflict(source.url.path) }
        if priorSize != offset { try output.truncate(atOffset: UInt64(offset)) }
        try output.synchronize()
        try unchanged(source)
        return (digest(hash.finalize()), written)
    }
}
