import Foundation
import MarginCore

public enum ImportedNotebookPackage: Sendable {
    case study(StudySet)
    case document(MarginDocument)

    public var title: String {
        switch self { case .study(let study): return study.title; case .document(let document): return document.title }
    }
    @MainActor public func open(in store: MarginWorkspaceStore) {
        switch self {
        case .study(let study): store.openStudySet(study)
        case .document(let document): store.openDocument(document)
        }
    }
}

/// A document notebook has no study owner. Its package carries exactly the
/// document-local snapshot plus the sources needed to read it on another Mac.
public enum MarginDocumentNotebookArchive {
    private static let schema = "com.aexus.marginreader.document-notebook.v1"
    private static let currentIndex = "Notebook/current.json"
    private struct Manifest: Codable {
        let schema: String
        let payloadSHA256: String
    }
    private struct Descriptor: Codable {
        let owner: NotebookVersionOwner
        let documents: [DocumentSource]
        let currentIndexHash: String
        let historyIndexHash: String?
    }
    private struct DocumentSource: Codable {
        var document: MarginDocument
        var readingFingerprint: NotebookSourceFingerprint?
        var reading: SourceFile?
        var original: SourceFile?
        var base: SourceFile?
    }
    private struct SourceFile: Codable {
        let name: String
        /// A regular file has one unnamed member. Directories retain relative member names.
        let directory: Bool
        var members: [String: String]
    }
    private struct JSONPackage: Codable {
        let schema: String
        let files: [String: Data]
    }

    public struct Report: Codable, Sendable {
        public let documentID: String
        public let title: String
        public let versionCount: Int
        public let recordCount: Int
        public let byteSize: Int64
    }

    public static func isDocumentPackage(_ url: URL) throws -> Bool {
        var directory: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path, isDirectory: &directory) else { return false }
        if directory.boolValue {
            return fm.fileExists(atPath: url.appendingPathComponent("document.json").path)
        }
        guard ["marginpkg", "zip", "json"].contains(url.pathExtension.lowercased()) else { return false }
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        if bytes.starts(with: [0x50,0x4b,0x03,0x04]) {
            return try MarginZipArchive.unarchive(data: bytes, selecting: ["document.json"])["document.json"] != nil
        }
        guard url.pathExtension.lowercased() == "json" else { return false }
        struct Header: Decodable { let schema: String? }
        return (try? JSONDecoder().decode(Header.self, from: bytes))?.schema == schema
    }

    public static func export(documentID: String, database: MarginDatabase, to url: URL,
                              options: MarginPackageExportOptions = .init()) throws -> Report {
        let owner = NotebookVersionOwner(kind: .document, id: documentID)
        let versions = NotebookVersionStore(database: database)
        let (current, history, docs) = try database.withReadSnapshot {
            let current = try versions.snapshotArchive(owner: owner)
            let history = (options.includeVersionHistory ?? options.includeSourceDocuments) ? try versions.exportArchive(owner: owner) : nil
            var required = try current.referencedDocuments(in: database)
            if let history { required.merge(try history.referencedDocuments(in: database)) { newer, _ in newer } }
            guard let root = database.getDocument(id: documentID), !root.isTrashed else { throw NotebookVersionStateError.unavailable(documentID) }
            var pending = Array(Set(required.keys).union([documentID]))
            var docs: [String: MarginDocument] = [:]
            while let id = pending.popLast() {
                guard docs[id] == nil else { continue }
                guard let doc = database.getDocument(id: id) ?? required[id] else { throw NotebookVersionStateError.unavailable(id) }
                docs[id] = doc
                for page in doc.virtualPDF?.pages ?? [] {
                    pending.append(page.documentID)
                    if let logical = page.sourceSelection?.documentID { pending.append(logical) }
                }
            }
            return (current, history, docs)
        }
        let sourcesToProtect = docs.values.flatMap { [$0.filePath, $0.originalFilePath, $0.virtualPDF?.basePDFPath].compactMap { $0 } }
        try AnnotatedPDFExporter.validateExportDestination(url, protecting: sourcesToProtect + [database.databasePath])

        var files: [String: Data] = [:]
        var seen: [URL: SourceFile] = [:]
        func pack(_ value: String?) throws -> SourceFile? {
            guard options.includeSourceDocuments, let value, !value.isEmpty else { return nil }
            let src = URL(fileURLWithPath: (value as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
            if let prior = seen[src] { return prior }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: src.path, isDirectory: &isDir) else {
                throw MarginPackageError.corruptPackage("找不到备份所需源文件「" + src.lastPathComponent + "」")
            }
            var members: [String: String] = [:]
            func add(_ name: String, _ file: URL) throws {
                try Task.checkCancellation()
                let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
                let hash = NotebookPackageFiles.hash(bytes)
                files["History/Objects/" + hash] = bytes
                members[name] = hash
            }
            if isDir.boolValue {
                var failure: Error?
                guard let contents = FileManager.default.enumerator(at: src, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                             errorHandler: { _, error in failure = error; return false }) else { throw CocoaError(.fileReadUnknown) }
                for case let file as URL in contents {
                    let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    if info.isSymbolicLink == true { throw MarginPackageError.corruptPackage("源文档包包含外部链接") }
                    if info.isRegularFile == true {
                        let name = file.pathComponents.dropFirst(src.pathComponents.count).joined(separator: "/")
                        try add(name, try NotebookPackageFiles.relativeURL(name, in: src))
                    }
                }
                if let failure { throw failure }
            } else { try add("", src) }
            let result = SourceFile(name: src.lastPathComponent, directory: isDir.boolValue, members: members)
            seen[src] = result
            return result
        }

        let sources = try docs.values.sorted { $0.id < $1.id }.map { input -> DocumentSource in
            var doc = input
            // Notebook data belongs to its snapshot. Including a physical source
            // dependency never includes its private bookmarks, ink or authored notes.
            doc.bookmarks = []
            doc.inkLayers = nil
            doc.pdfReadingFolds = nil
            doc.coverImagePath = nil
            doc.currentPage = 0
            doc.readingProgress = 0
            doc.mediaPositionMilliseconds = nil
            doc.lastOpenedAt = nil
            doc.folderID = nil
            let reading = try pack(doc.filePath)
            let original = options.includeSourceDocuments ? try pack(NotebookPackageFiles.originalForFullBackup(doc)) : nil
            let base = try pack(doc.virtualPDF?.basePDFPath)
            if let reading { doc.filePath = reading.name }
            if let original { doc.originalFilePath = original.name }
            if let base { doc.virtualPDF?.basePDFPath = base.name }
            let fingerprint = options.includeSourceDocuments ? nil : try NotebookSourceFingerprint.read(doc.filePath)
            return DocumentSource(document: doc, readingFingerprint: fingerprint, reading: reading, original: original, base: base)
        }
        try NotebookPackageFiles.store(current, indexAt: currentIndex, in: &files)
        if let history, !history.index.versions.isEmpty {
            try NotebookPackageFiles.store(history, indexAt: NotebookPackageFiles.history, in: &files)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let descriptor = Descriptor(owner: owner, documents: sources, currentIndexHash: NotebookPackageFiles.hash(try current.index.encoded()),
                                    historyIndexHash: files[NotebookPackageFiles.history].map(NotebookPackageFiles.hash))
        let payload = try encoder.encode(descriptor)
        files["document.json"] = payload
        files["manifest.json"] = try encoder.encode(Manifest(schema: schema, payloadSHA256: NotebookPackageFiles.hash(payload)))
        let size: Int64
        if !options.exportAsDirectoryBundle, url.pathExtension.lowercased() == "json" {
            let data = try encoder.encode(JSONPackage(schema: schema, files: files))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            size = Int64(data.count)
        } else {
            try NotebookPackageFiles.write(files, to: url, directory: options.exportAsDirectoryBundle)
            size = options.exportAsDirectoryBundle ? files.values.reduce(0) { $0 + Int64($1.count) }
                : Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        return Report(documentID: documentID, title: current.index.versions.first?.info.title ?? "", versionCount: history?.index.versions.count ?? 0,
                      recordCount: current.index.versions.first?.info.recordCount ?? 0, byteSize: size)
    }

    public static func importPackage(from url: URL, database: MarginDatabase, folderID: String? = nil,
                                     title: String? = nil) throws -> MarginDocument {
        let fm = FileManager.default
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &directory) else { throw CocoaError(.fileReadNoSuchFile) }
        let read: (String) throws -> Data
        if directory.boolValue {
            read = { try Data(contentsOf: NotebookPackageFiles.relativeURL($0, in: url), options: .mappedIfSafe) }
        } else {
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            let files: [String: Data]
            if bytes.starts(with: [0x50,0x4b,0x03,0x04]) { files = try MarginZipArchive.unarchive(data: bytes) }
            else {
                let package = try JSONDecoder().decode(JSONPackage.self, from: bytes)
                guard package.schema == schema else { throw MarginPackageError.corruptPackage("文档笔记备份格式无效") }
                files = package.files
            }
            read = { key in
                guard let data = files[key] else { throw MarginPackageError.corruptPackage("备份中缺少 " + key) }
                return data
            }
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: read("manifest.json"))
        let bytes = try read("document.json")
        guard manifest.schema == schema, NotebookPackageFiles.hash(bytes) == manifest.payloadSHA256 else {
            throw MarginPackageError.corruptPackage("文档笔记清单校验失败")
        }
        let descriptor = try JSONDecoder().decode(Descriptor.self, from: bytes)
        let owner = descriptor.owner
        guard owner.kind == .document, !owner.id.isEmpty,
              descriptor.documents.contains(where: { $0.document.id == owner.id }),
              Set(descriptor.documents.map { $0.document.id }).count == descriptor.documents.count else {
            throw MarginPackageError.corruptPackage("文档笔记归属无效")
        }
        func archive(_ key: String, hash: String) throws -> NotebookVersionArchive {
            let data = try read(key)
            guard NotebookPackageFiles.hash(data) == hash else { throw MarginPackageError.corruptPackage("版本清单校验失败") }
            return try NotebookPackageFiles.load(index: NotebookVersionArchive.Index.decode(data), owner: owner, read: read)
        }
        let current = try archive(currentIndex, hash: descriptor.currentIndexHash)
        let history = try descriptor.historyIndexHash.map { try archive(NotebookPackageFiles.history, hash: $0) }
        guard current.index.versions.count == 1 else { throw MarginPackageError.corruptPackage("文档备份缺少当前内容") }
        let storage = database.managedDocumentsDirectory.appendingPathComponent("NotebookBackups", isDirectory: true)
        var created: [URL] = []
        func resolve(_ input: SourceFile?, existing: String?, fallback: String?) throws -> String? {
            guard let input else { return existing.flatMap { fm.fileExists(atPath: $0) ? $0 : nil } ?? fallback }
            guard !input.name.isEmpty, input.name != ".", input.name != "..", !input.name.contains("/"), !input.name.contains("\\"),
                  input.directory || Set(input.members.keys) == [""] else { throw MarginPackageError.corruptPackage("备份源文件名无效") }
            var verified: [String: Data] = [:]
            for (relative, hash) in input.members {
                if input.directory { _ = try NotebookPackageFiles.relativeURL(relative, in: storage) }
                guard hash.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                    throw MarginPackageError.corruptPackage("无效的源文件摘要")
                }
                let data = try read("History/Objects/" + hash)
                guard NotebookPackageFiles.hash(data) == hash else { throw MarginPackageError.corruptPackage("源文件内容校验失败") }
                verified[relative] = data
            }
            if let existing, fm.fileExists(atPath: existing) {
                let mounted = URL(fileURLWithPath: existing).standardizedFileURL.resolvingSymlinksInPath()
                let managed = storage.standardizedFileURL.resolvingSymlinksInPath().pathComponents
                if !mounted.pathComponents.starts(with: managed) { return existing }
                if try NotebookPackageFiles.matches(verified, directory: input.directory, at: mounted) { return existing }
            }
            return try NotebookPackageFiles.materialize(verified, name: input.name, directory: input.directory,
                                                        in: storage, created: &created).path
        }
        let versions = NotebookVersionStore(database: database)
        return try database.inTransaction { () throws -> MarginDocument in
            defer { for folder in created { database.removeOnTransactionRollback(folder) } }
            let hadNotebook = database.getDocument(id: owner.id) != nil
            for item in descriptor.documents {
                let old = database.getDocument(id: item.document.id)
                guard old == nil || old?.format == item.document.format else { throw MarginPackageError.corruptPackage("目的资料库存在不同类型的同名 ID") }
                var doc = old ?? item.document
                let oldPath = doc.filePath
                let readingPath: String?
                if let fingerprint = item.readingFingerprint, item.reading == nil {
                    readingPath = try fingerprint.resolve(existing: old?.filePath, fallback: item.document.filePath,
                                                          format: doc.format, database: database, storage: storage, created: &created)
                } else { readingPath = try resolve(item.reading, existing: old?.filePath, fallback: item.document.filePath) }
                guard let file = readingPath,
                      fm.fileExists(atPath: file) else { throw MarginPackageError.corruptPackage("缺少源文件「" + doc.title + "」，请使用含源文件的备份。") }
                doc.filePath = file
                let original = try resolve(item.original, existing: old?.originalFilePath, fallback: item.document.originalFilePath)
                doc.originalFilePath = original.flatMap { fm.fileExists(atPath: $0) ? $0 : nil }
                if original != nil, doc.originalFilePath == nil, item.document.hasConvertedReadingCache {
                    let warning = "The original source was not bundled and is unavailable on this machine."
                    if doc.conversionWarnings?.contains(warning) != true { doc.conversionWarnings = (doc.conversionWarnings ?? []) + [warning] }
                }
                if doc.virtualPDF != nil {
                    doc.virtualPDF?.basePDFPath = try resolve(item.base, existing: old?.virtualPDF?.basePDFPath, fallback: item.document.virtualPDF?.basePDFPath)
                }
                if old == nil || oldPath != doc.filePath || old?.originalFilePath != doc.originalFilePath || old?.virtualPDF != doc.virtualPDF {
                    try database.upsertDocument(doc)
                }
            }
            if let history { try versions.importArchive(history, expectedOwner: owner) }
            try versions.restoreSnapshotArchive(current, expectedOwner: owner, preserveCurrent: hadNotebook)
            guard var doc = database.getDocument(id: owner.id) else { throw NotebookVersionStateError.unavailable(owner.id) }
            if let folderID { doc.folderID = folderID }
            if let title, !title.isEmpty { doc.title = title }
            if doc.isTrashed || title != nil || folderID != nil {
                doc.isTrashed = false
                try database.upsertDocument(doc)
            }
            return doc
        }
    }
}
