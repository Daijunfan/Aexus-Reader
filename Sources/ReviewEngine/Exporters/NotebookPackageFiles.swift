import Foundation
import CryptoKit
import Darwin
import MarginCore

/// A notes-only package can reattach to an independently imported, renamed copy.
struct NotebookSourceFingerprint: Codable, Equatable {
    let size: Int64
    let sha256: String

    static func read(_ path: String) throws -> Self? {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path),
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        return Self(size: Int64(bytes.count), sha256: NotebookPackageFiles.hash(bytes))
    }

    func resolve(existing: String?, fallback: String, format: DocumentFormat, database: MarginDatabase,
                 storage: URL, created: inout [URL]) throws -> String {
        func verified(_ path: String) -> Data? {
            let file = URL(fileURLWithPath: path)
            guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true, info.fileSize.map(Int64.init) == size,
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe),
                  NotebookPackageFiles.hash(data) == sha256 else { return nil }
            return data
        }
        if let existing, verified(existing) != nil { return existing }
        var checked = Set<String>()
        let candidates = [fallback] + database.listDocuments().filter { $0.format == format }.map(\.filePath)
        for path in candidates where checked.insert(path).inserted {
            if let bytes = verified(path) {
                let name = URL(fileURLWithPath: path).lastPathComponent
                return try NotebookPackageFiles.materialize(["": bytes], name: name, directory: false, in: storage, created: &created).path
            }
        }
        throw MarginPackageError.corruptPackage("资料库中找不到内容匹配的源文档，请导入原文或使用含源文件的备份。")
    }
}

/// Shared storage for study and standalone notebook packages. Current contents and
/// historical versions may reference the same object without copying its bytes twice.
enum NotebookPackageFiles {
    static let history = "History/index.json"

    static func originalForFullBackup(_ doc: MarginDocument) throws -> String? {
        guard let original = doc.originalFilePath else { return nil }
        let fm = FileManager.default
        if fm.fileExists(atPath: original) { return original }
        if doc.virtualPDF == nil, !doc.hasConvertedReadingCache, fm.fileExists(atPath: doc.filePath) { return doc.filePath }
        throw MarginPackageError.corruptPackage("找不到「" + doc.title + "」的转换前源文件，请重新关联原文或导出仅笔记备份。")
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func relativeURL(_ path: String, in root: URL) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains("\0") }) else {
            throw MarginPackageError.corruptPackage("无效的备份成员路径")
        }
        let dir = root.standardizedFileURL.resolvingSymlinksInPath()
        let result = dir.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        guard result.pathComponents.starts(with: dir.pathComponents), result.pathComponents.count > dir.pathComponents.count else {
            throw MarginPackageError.corruptPackage("备份成员超出了文件夹")
        }
        return result
    }

    static func store(_ archive: NotebookVersionArchive, indexAt path: String,
                      in files: inout [String: Data]) throws {
        files[path] = try archive.index.encoded()
        for (digest, data) in archive.objects {
            files["History/Objects/" + digest] = data
        }
    }

    static func load(index: NotebookVersionArchive.Index, owner: NotebookVersionOwner,
                     read: (String) throws -> Data) throws -> NotebookVersionArchive {
        guard index.owner == owner else { throw MarginPackageError.corruptPackage("备份版本归属不一致") }
        var objects: [String: Data] = [:]
        for digest in index.objectHashes {
            guard digest.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw MarginPackageError.corruptPackage("无效的版本内容标识")
            }
            let data = try read("History/Objects/" + digest)
            guard hash(data) == digest else { throw MarginPackageError.corruptPackage("备份中的历史版本内容校验失败") }
            objects[digest] = data
        }
        return NotebookVersionArchive(index: index, objects: objects)
    }

    /// Restores a verified file or document package once. A later import must never
    /// overwrite a mounted source that was edited after the earlier import.
    static func materialize(_ contents: [String: Data], name: String, directory: Bool,
                            in storage: URL, created: inout [URL]) throws -> URL {
        let fm = FileManager.default
        guard !name.contains("/"), directory || Set(contents.keys) == [""] else {
            throw MarginPackageError.corruptPackage("备份源文件名称无效")
        }
        struct Identity: Encodable { let name: String; let directory: Bool; let digests: [String: String] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let id = Identity(name: name, directory: directory, digests: contents.mapValues(hash))
        try fm.createDirectory(at: storage, withIntermediateDirectories: true)
        var folder = try relativeURL(hash(try encoder.encode(id)), in: storage)
        var target = try relativeURL(name, in: folder)
        if fm.fileExists(atPath: folder.path) {
            if try matches(contents, directory: directory, at: target) { return target }
            folder = storage.appendingPathComponent(UUID().uuidString, isDirectory: true)
            target = try relativeURL(name, in: folder)
        }
        let stage = storage.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        let file = try relativeURL(name, in: stage)
        if directory { try fm.createDirectory(at: file, withIntermediateDirectories: true) }
        for (key, data) in contents {
            let dest = directory ? try relativeURL(key, in: file) : file
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: dest)
        }
        try fm.moveItem(at: stage, to: folder)
        created.append(folder)
        return target
    }

    static func matches(_ contents: [String: Data], directory: Bool, at file: URL) throws -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: file.path, isDirectory: &isDir), isDir.boolValue == directory else { return false }
        if directory {
            guard let enumerator = fm.enumerator(at: file, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            var names = Set<String>()
            for case let member as URL in enumerator {
                let info = try member.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if info.isSymbolicLink == true { return false }
                if info.isRegularFile == true { names.insert(member.pathComponents.dropFirst(file.pathComponents.count).joined(separator: "/")) }
            }
            if names != Set(contents.keys) { return false }
        }
        for (name, bytes) in contents {
            let member = directory ? try relativeURL(name, in: file) : file
            guard (try? Data(contentsOf: member, options: .mappedIfSafe)) == bytes else { return false }
        }
        return true
    }

    static func write(_ files: [String: Data], to output: URL, directory: Bool) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !directory {
            try MarginZipArchive.writeArchive(entries: files.keys.sorted().compactMap { key in
                files[key].map { MarginZipEntry(path: key, data: $0) }
            }, to: output)
            return
        }
        let staged = output.deletingLastPathComponent().appendingPathComponent(".aexus-notebook-" + UUID().uuidString)
        try fm.createDirectory(at: staged, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staged) }
        for (key, data) in files {
            let url = try relativeURL(key, in: staged)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        if fm.fileExists(atPath: output.path) {
            let values = try output.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw MarginPackageError.corruptPackage("请选择备份文件夹作为输出位置")
            }
            let names = try fm.contentsOfDirectory(atPath: output.path)
            struct Header: Decodable { let schema: String }
            let manifest = try relativeURL("manifest.json", in: output)
            let schema = (try? Data(contentsOf: manifest)).flatMap { try? JSONDecoder().decode(Header.self, from: $0).schema }
            let existingPayload = ["com.aexus.marginreader.pkg.v1": "studyset.json",
                                   "com.aexus.marginreader.document-notebook.v1": "document.json"]
            let known = Set(["manifest.json", "studyset.json", "document.json", "Media", "Documents", "History", "Notebook", ".DS_Store"])
            guard names.isEmpty || (schema.flatMap({ existingPayload[$0] }).map(names.contains) == true && Set(names).isSubset(of: known)) else {
                throw MarginPackageError.corruptPackage("所选文件夹含有其他内容，请指定一个备份文件夹")
            }
            guard renamex_np(staged.path, output.path, UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } else { try fm.moveItem(at: staged, to: output) }
    }
}
