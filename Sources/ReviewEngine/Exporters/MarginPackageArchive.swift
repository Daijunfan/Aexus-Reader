import Foundation
import MarginCore
import MindMapEngine

// MARK: - Open Portable `.marginpkg` Archive + Native MarginNote 4 `.marginnotes` Migration Engine
// 1. `.marginpkg` (ZIP single-file OR directory bundle OR standalone `.json`):
//    - `manifest.json` (human-readable metadata, counts & SHA-256 integrity)
//    - `studyset.json` (`MarginPackageBundle` pretty-printed JSON)
//    - `Media/<asset>` (deduplicated snapshots, covers, comment images)
//    - `Documents/<source_doc>` (optional portable PDF/EPUB/MD copies)
// 2. Real MarginNote 4 `.marginnotes` SQLite3 Importer (`ZTOPIC`, `ZBOOK`, `ZBOOKNOTE`, `ZMEDIA`, `ZBOOKTAG`):
//    - Zero-loss migration of real MarginNote 4 study sets into Aexus MarginReader!

public struct MarginPackageExportOptions: Sendable, Equatable {
    public var includeMediaFiles: Bool
    public var includeSourceDocuments: Bool
    public var exportAsDirectoryBundle: Bool
    public var includeVersionHistory: Bool?

    public init(
        includeMediaFiles: Bool = true,
        includeSourceDocuments: Bool = false,
        exportAsDirectoryBundle: Bool = false,
        includeVersionHistory: Bool? = nil
    ) {
        self.includeMediaFiles = includeMediaFiles
        self.includeSourceDocuments = includeSourceDocuments
        self.exportAsDirectoryBundle = exportAsDirectoryBundle
        self.includeVersionHistory = includeVersionHistory
    }
}

public struct MarginPackageManifest: Codable, Sendable, Equatable {
    public var schema: String
    public var formatVersion: Int
    public var exportedAt: Date
    public var studySetID: String
    public var studySetTitle: String
    public var documentCount: Int
    public var excerptCount: Int
    public var annotationCount: Int
    public var nodeCount: Int
    public var frameCount: Int
    public var crossLinkCount: Int
    public var flashcardCount: Int
    public var reviewLogCount: Int
    public var mediaFiles: [String: String]
    public var bundledDocuments: [String: String]
    public var payloadSHA256: String
    public var assetSHA256ByRelativePath: [String: String]? = nil
    /// Additive v1 fields: converted originals and directory-package members.
    public var bundledOriginalDocuments: [String: String]? = nil
    public var bundledDocumentPackages: [String: [String]]? = nil
    public var bundledVirtualPDFBases: [String: String]? = nil
    public var versionHistoryPath: String? = nil
    var readingFingerprints: [String: NotebookSourceFingerprint]? = nil
}

public struct MarginPackageImportReport: Codable, Sendable, Equatable {
    public let studySetID: String
    public let studySetTitle: String
    public let folderID: String?
    public let documentCount: Int
    public let nodeCount: Int
    public let excerptCount: Int
    public let flashcardCount: Int

    public init(
        studySetID: String,
        studySetTitle: String,
        folderID: String?,
        documentCount: Int,
        nodeCount: Int,
        excerptCount: Int,
        flashcardCount: Int
    ) {
        self.studySetID = studySetID
        self.studySetTitle = studySetTitle
        self.folderID = folderID
        self.documentCount = documentCount
        self.nodeCount = nodeCount
        self.excerptCount = excerptCount
        self.flashcardCount = flashcardCount
    }
}

public enum MarginPackageError: LocalizedError, Sendable {
    case studySetNotFound(String)
    case corruptPackage(String)
    case sqliteOpenFailed(String)

    public var errorDescription: String? {
        switch self {
        case .studySetNotFound(let id): return "StudySet not found: \(id)"
        case .corruptPackage(let msg): return "Invalid .marginpkg / .marginnotes package: \(msg)"
        case .sqliteOpenFailed(let msg): return "Cannot open .marginnotes SQLite archive: \(msg)"
        }
    }
}

public enum MarginPackageArchive {
    // MARK: - 1. Export `.marginpkg` (ZIP or Directory Bundle)

    @discardableResult
    public static func exportPackage(
        studySetID: String,
        database: MarginDatabase,
        to destinationURL: URL,
        options: MarginPackageExportOptions = .init()
    ) throws -> MarginPackageManifest {
        let hasAssetContainer = options.exportAsDirectoryBundle || destinationURL.pathExtension.lowercased() != "json"
        if options.includeVersionHistory == true && !hasAssetContainer {
            throw MarginPackageError.corruptPackage("请选择 .marginpkg 文件或目录备份以携带历史版本。")
        }
        let (captured, versionHistory) = try database.withReadSnapshot { () throws -> (MarginPackageBundle, NotebookVersionArchive?) in
            guard let studySet = database.getStudySet(id: studySetID) else {
                throw MarginPackageError.studySetNotFound(studySetID)
            }

            var allDocs = Dictionary(database.listDocuments(includeTrashed: true).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let excerpts = database.listExcerpts(studySetID: studySetID)
            let annotations = database.listAnnotations(studySetID: studySetID)
            let extendedNotes = try database.listPDFExtendedNotes(studySetID: studySetID)
            let nodes = database.listNodes(studySetID: studySetID)
            let frames = database.listFrames(studySetID: studySetID)
            let crossLinks = database.listCrossLinks(studySetID: studySetID)
            let flashcards = database.listFlashcards(studySetID: studySetID)
            let reviewLogs = database.listReviewLogs(studySetID: studySetID)

            let withHistory = hasAssetContainer && (options.includeVersionHistory ?? options.includeSourceDocuments)
            let archive = withHistory ? try NotebookVersionStore(database: database).exportArchive(owner: .init(kind: .study, id: studySetID)) : nil
            let history = archive.flatMap { $0.index.versions.isEmpty ? nil : $0 }
            var referencedDocIDs = Set(studySet.documentIDs)
            if let history {
                let historical = try history.referencedDocuments(in: database)
                referencedDocIDs.formUnion(historical.keys)
                allDocs.merge(historical) { live, _ in live }
            }
            excerpts.forEach { referencedDocIDs.insert($0.documentID) }
            annotations.forEach { referencedDocIDs.insert($0.documentID) }
            extendedNotes.forEach { referencedDocIDs.insert($0.documentID) }
            nodes.compactMap(\.documentID).forEach { referencedDocIDs.insert($0) }
            flashcards.compactMap(\.documentID).forEach { referencedDocIDs.insert($0) }
            let sync = try database.virtualExcerptSyncArchive(studySetID: studySetID)
            for binding in sync.pages {
                referencedDocIDs.insert(binding.sourceDocumentID)
                referencedDocIDs.insert(binding.destinationDocumentID)
            }
            var pendingSources = Array(referencedDocIDs)
            while let id = pendingSources.popLast() {
                for page in allDocs[id]?.virtualPDF?.pages ?? [] {
                    for sourceID in [page.documentID, page.sourceSelection?.documentID].compactMap({ $0 })
                    where referencedDocIDs.insert(sourceID).inserted {
                        pendingSources.append(sourceID)
                    }
                }
            }
            let documents = referencedDocIDs.compactMap { allDocs[$0] }.sorted { $0.title < $1.title }
            return (MarginPackageBundle(appVersion: MarginAppVersion.current, studySet: studySet, documents: documents,
                                       excerpts: excerpts, annotations: annotations, nodes: nodes, frames: frames,
                                       crossLinks: crossLinks, flashcards: flashcards, reviewLogs: reviewLogs,
                                       xmindWorkbook: try database.studyMindMap(id: studySetID)?.payload,
                                       pdfExtendedNotes: extendedNotes.isEmpty ? nil : extendedNotes,
                                       virtualExcerptSync: sync.pages.isEmpty && sync.members.isEmpty ? nil : sync), history)
        }
        var bundle = captured
        let docPaths = bundle.documents.flatMap { [$0.filePath, $0.originalFilePath, $0.virtualPDF?.basePDFPath, $0.coverImagePath].compactMap { $0 } }
        let mediaPaths = bundle.excerpts.compactMap(\.imagePath) + bundle.flashcards.compactMap(\.imagePath)
            + bundle.nodes.flatMap { [$0.imagePath].compactMap { $0 } + $0.comments.compactMap(\.imagePath) }
            + (bundle.pdfExtendedNotes ?? []).flatMap { $0.blocks.compactMap(\.imagePath) }
        try AnnotatedPDFExporter.validateExportDestination(destinationURL, protecting: docPaths + mediaPaths + [database.databasePath])

        let fm = FileManager.default
        var mediaPayloadByRelPath: [String: Data] = [:]
        var mediaOriginalToRel: [String: String] = [:]
        var bundledDocOriginalToRel: [String: String] = [:]
        var bundledOriginals: [String: String] = [:]
        var bundledVirtualPDFBases: [String: String] = [:]
        var bundledPackageMembers: [String: [String]] = [:]
        var readingFingerprints: [String: NotebookSourceFingerprint] = [:]

        func stageMediaPath(_ rawPath: String?) -> String? {
            guard hasAssetContainer, options.includeMediaFiles, let rawPath, !rawPath.isEmpty else { return rawPath }
            let expanded = (rawPath as NSString).expandingTildeInPath
            if let mapped = mediaOriginalToRel[expanded] { return mapped }
            guard fm.fileExists(atPath: expanded),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: expanded)) else {
                return rawPath
            }
            let srcURL = URL(fileURLWithPath: expanded)
            let ext = srcURL.pathExtension.isEmpty ? "png" : srcURL.pathExtension
            let digestPrefix = NotebookPackageFiles.hash(data).prefix(12)
            let rel = "Media/\(digestPrefix)_\(sanitizeFilename(srcURL.deletingPathExtension().lastPathComponent)).\(ext)"
            mediaOriginalToRel[expanded] = rel
            mediaPayloadByRelPath[rel] = data
            return rel
        }

        func stageDocumentPath(_ rawPath: String, documentID: String, role: String) throws -> String? {
            let expanded = (rawPath as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: expanded, isDirectory: &isDirectory) else { return nil }
            let source = URL(fileURLWithPath: expanded)
            let relative = "Documents/\(documentID)_\(role)_\(sanitizeFilename(source.lastPathComponent))"
            if isDirectory.boolValue {
                var members: [String] = []
                // macOS may enumerate /var through /private/var. Derive package
                // names from canonical path components, never character offsets.
                let directory = source.standardizedFileURL.resolvingSymlinksInPath()
                let rootComponents = directory.pathComponents
                if let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) {
                    for case let file as URL in enumerator {
                        guard (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
                        let components = file.standardizedFileURL.pathComponents
                        guard components.starts(with: rootComponents), components.count > rootComponents.count else {
                            throw MarginPackageError.corruptPackage("Cannot derive package member path for '\(file.lastPathComponent)'")
                        }
                        let suffix = components.dropFirst(rootComponents.count).joined(separator: "/")
                        let member = relative + "/" + suffix
                        mediaPayloadByRelPath[member] = try Data(contentsOf: file)
                        members.append(member)
                    }
                }
                bundledPackageMembers[relative] = members.sorted()
            } else {
                mediaPayloadByRelPath[relative] = try Data(contentsOf: source)
            }
            return relative
        }

        // The reading representation and original are distinct portable assets.
        // RTFD/iWork directory trees retain filenames and folder structure.
        var portableDocs = bundle.documents
        for i in portableDocs.indices {
            // Standalone document annotations are outside this study archive.
            portableDocs[i].inkLayers = nil
            portableDocs[i].bookmarks = []
            portableDocs[i].pdfReadingFolds = nil
            portableDocs[i].currentPage = 0
            portableDocs[i].readingProgress = 0
            portableDocs[i].lastOpenedAt = nil
            portableDocs[i].mediaPositionMilliseconds = nil
            if hasAssetContainer && !options.includeSourceDocuments {
                readingFingerprints[portableDocs[i].id] = try NotebookSourceFingerprint.read(portableDocs[i].filePath)
            }
            portableDocs[i].coverImagePath = stageMediaPath(portableDocs[i].coverImagePath)
            if options.includeSourceDocuments && hasAssetContainer {
                if let relative = try stageDocumentPath(
                    portableDocs[i].filePath, documentID: portableDocs[i].id, role: "reading"
                ) {
                    bundledDocOriginalToRel[portableDocs[i].id] = relative
                    portableDocs[i].filePath = relative
                } else {
                    throw MarginPackageError.corruptPackage("找不到学习集所需源文档「" + portableDocs[i].title + "」")
                }
                if let original = try NotebookPackageFiles.originalForFullBackup(bundle.documents[i]) {
                    let relative = original == bundle.documents[i].filePath ? bundledDocOriginalToRel[portableDocs[i].id]
                        : try stageDocumentPath(original, documentID: portableDocs[i].id, role: "original")
                    guard let relative else { throw MarginPackageError.corruptPackage("备份时无法读取转换前源文件") }
                    bundledOriginals[portableDocs[i].id] = relative
                    portableDocs[i].originalFilePath = relative
                }
                if let base = portableDocs[i].virtualPDF?.basePDFPath {
                    guard let relative = try stageDocumentPath(base, documentID: portableDocs[i].id, role: "pdf-base") else {
                        throw MarginPackageError.corruptPackage("无法读取重组文档「\(portableDocs[i].title)」的原始 PDF")
                    }
                    bundledVirtualPDFBases[portableDocs[i].id] = relative
                    portableDocs[i].virtualPDF?.basePDFPath = relative
                }
            }
        }

        var portableExcerpts = bundle.excerpts
        var extendedNotes = bundle.pdfExtendedNotes ?? []
        for n in extendedNotes.indices {
            for b in extendedNotes[n].blocks.indices where extendedNotes[n].blocks[b].kind == .image {
                let path = stageMediaPath(extendedNotes[n].blocks[b].imagePath)
                if hasAssetContainer, options.includeMediaFiles, path.flatMap({ mediaPayloadByRelPath[$0] }) == nil {
                    throw MarginPackageError.corruptPackage("An extended-note image is unavailable for export.")
                }
                extendedNotes[n].blocks[b].imagePath = path
            }
        }
        for i in portableExcerpts.indices {
            portableExcerpts[i].imagePath = stageMediaPath(portableExcerpts[i].imagePath)
        }

        var portableNodes = bundle.nodes
        for i in portableNodes.indices {
            portableNodes[i].imagePath = stageMediaPath(portableNodes[i].imagePath)
            for cIdx in portableNodes[i].comments.indices {
                portableNodes[i].comments[cIdx].imagePath = stageMediaPath(portableNodes[i].comments[cIdx].imagePath)
            }
        }

        var portableCards = bundle.flashcards
        for i in portableCards.indices {
            portableCards[i].imagePath = stageMediaPath(portableCards[i].imagePath)
        }

        bundle.documents = portableDocs
        bundle.excerpts = portableExcerpts
        bundle.pdfExtendedNotes = extendedNotes.isEmpty ? nil : extendedNotes
        bundle.nodes = portableNodes
        bundle.flashcards = portableCards

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let studySetJSON = try encoder.encode(bundle)

        if let versionHistory {
            try NotebookPackageFiles.store(versionHistory, indexAt: NotebookPackageFiles.history, in: &mediaPayloadByRelPath)
        }
        let assetHashes = mediaPayloadByRelPath.mapValues { NotebookPackageFiles.hash($0) }
        let manifest = MarginPackageManifest(
            schema: "com.aexus.marginreader.pkg.v1",
            formatVersion: 1,
            exportedAt: bundle.exportedAt,
            studySetID: bundle.studySet.id,
            studySetTitle: bundle.studySet.title,
            documentCount: portableDocs.count,
            excerptCount: portableExcerpts.count,
            annotationCount: bundle.annotations.count,
            nodeCount: portableNodes.count,
            frameCount: bundle.frames.count,
            crossLinkCount: bundle.crossLinks.count,
            flashcardCount: portableCards.count,
            reviewLogCount: bundle.reviewLogs.count,
            mediaFiles: Dictionary(mediaOriginalToRel.map { (URL(fileURLWithPath: $0.key).lastPathComponent, $0.value) }, uniquingKeysWith: { first, _ in first }),
            bundledDocuments: bundledDocOriginalToRel,
            payloadSHA256: NotebookPackageFiles.hash(studySetJSON),
            assetSHA256ByRelativePath: assetHashes,
            bundledOriginalDocuments: bundledOriginals.isEmpty ? nil : bundledOriginals,
            bundledDocumentPackages: bundledPackageMembers.isEmpty ? nil : bundledPackageMembers,
            bundledVirtualPDFBases: bundledVirtualPDFBases.isEmpty ? nil : bundledVirtualPDFBases,
            versionHistoryPath: versionHistory == nil ? nil : NotebookPackageFiles.history,
            readingFingerprints: readingFingerprints.isEmpty ? nil : readingFingerprints
        )
        let manifestJSON = try encoder.encode(manifest)

        if hasAssetContainer {
            mediaPayloadByRelPath["manifest.json"] = manifestJSON
            mediaPayloadByRelPath["studyset.json"] = studySetJSON
            try NotebookPackageFiles.write(mediaPayloadByRelPath, to: destinationURL, directory: options.exportAsDirectoryBundle)
        } else {
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try studySetJSON.write(to: destinationURL, options: .atomic)
        }

        return manifest
    }

    // MARK: - 2. Universal Import (`.marginpkg` ZIP / Directory / `.json` / Real MN4 `.marginnotes`)

    @discardableResult
    public static func importPackage(
        from sourceURL: URL,
        database: MarginDatabase,
        mediaDestinationDirectory: URL? = nil,
        targetFolderID: String? = nil
    ) throws -> StudySet {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw MarginPackageError.corruptPackage("File not found: \(sourceURL.path)")
        }

        let mediaRoot = mediaDestinationDirectory ?? database.mediaDirectoryURL

        if isDir.boolValue {
            let studySetURL = sourceURL.appendingPathComponent("studyset.json")
            let manifestURL = sourceURL.appendingPathComponent("manifest.json")
            if fm.fileExists(atPath: studySetURL.path) {
                let jsonData = try Data(contentsOf: studySetURL)
                let manifestData: Data? = fm.fileExists(atPath: manifestURL.path) ? try Data(contentsOf: manifestURL) : nil
                var restored = try restoreBundleJSON(
                    jsonData,
                    manifestData: manifestData,
                    assetLoader: { relPath in
                        try? Data(contentsOf: NotebookPackageFiles.relativeURL(relPath, in: sourceURL))
                    },
                    database: database,
                    mediaRoot: mediaRoot
                )
                if let targetFolderID, !targetFolderID.isEmpty, restored.folderID != targetFolderID {
                    restored.folderID = targetFolderID
                    try database.upsertStudySet(restored)
                }
                return restored
            } else if fm.fileExists(atPath: manifestURL.path) {
                // Also support single-JSON `manifest.json` bundles produced by MarginCLI
                let jsonData = try Data(contentsOf: manifestURL)
                var restored = try restoreBundleJSON(
                    jsonData,
                    manifestData: nil,
                    assetLoader: { relPath in
                        try? Data(contentsOf: NotebookPackageFiles.relativeURL(relPath, in: sourceURL))
                    },
                    database: database,
                    mediaRoot: mediaRoot
                )
                if let targetFolderID, !targetFolderID.isEmpty, restored.folderID != targetFolderID {
                    restored.folderID = targetFolderID
                    try database.upsertStudySet(restored)
                }
                return restored
            } else if MarginNote4Importer.resolveSQLiteFileURL(from: sourceURL) != nil || sourceURL.pathExtension.lowercased() == "marginnotes" {
                return try importMarginNotesSQLiteArchive(
                    from: sourceURL,
                    database: database,
                    mediaRoot: mediaRoot,
                    targetFolderID: targetFolderID
                )
            }
            throw MarginPackageError.corruptPackage("Directory bundle missing studyset.json / manifest.json")
        }

        let headerBytes = try readLeadingBytes(of: sourceURL, count: 16)
        // Detect real MarginNote 4 SQLite3 `.marginnotes` archive (`SQLite format 3\0`)
        if headerBytes.starts(with: Array("SQLite format 3".utf8)) || sourceURL.pathExtension.lowercased() == "marginnotes" {
            return try importMarginNotesSQLiteArchive(
                from: sourceURL,
                database: database,
                mediaRoot: mediaRoot,
                targetFolderID: targetFolderID
            )
        }

        let fileData = try Data(contentsOf: sourceURL)
        // Detect PKZIP signature `PK\x03\x04`
        if fileData.count >= 4 && fileData[0] == 0x50 && fileData[1] == 0x4B {
            let entries = try MarginZipArchive.unarchive(data: fileData)
            if let studySetJSON = entries["studyset.json"] ?? entries.first(where: { $0.key.hasSuffix("/studyset.json") })?.value {
                let manifestData = entries["manifest.json"] ?? entries.first(where: { $0.key.hasSuffix("/manifest.json") })?.value
                var restored = try restoreBundleJSON(
                    studySetJSON,
                    manifestData: manifestData,
                    assetLoader: { relPath in entries[relPath] },
                    database: database,
                    mediaRoot: mediaRoot
                )
                if let targetFolderID, !targetFolderID.isEmpty, restored.folderID != targetFolderID {
                    restored.folderID = targetFolderID
                    try database.upsertStudySet(restored)
                }
                return restored
            }
            if let cliManifestBundleJSON = entries["manifest.json"] ?? entries.first(where: { $0.key.hasSuffix("/manifest.json") })?.value {
                var restored = try restoreBundleJSON(
                    cliManifestBundleJSON,
                    manifestData: nil,
                    assetLoader: { relPath in entries[relPath] },
                    database: database,
                    mediaRoot: mediaRoot
                )
                if let targetFolderID, !targetFolderID.isEmpty, restored.folderID != targetFolderID {
                    restored.folderID = targetFolderID
                    try database.upsertStudySet(restored)
                }
                return restored
            }
            // Also handle zipped `.marginnotes` (`.marginpkg` from iOS/macOS MarginNote)
            if let sqliteEntry = entries.first(where: { $0.key.hasSuffix(".marginnotes") || $0.value.starts(with: Array("SQLite format 3".utf8)) }) {
                let tmpDir = fm.temporaryDirectory.appendingPathComponent("mn4_zip_\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: tmpDir) }
                let entryFilename = URL(fileURLWithPath: sqliteEntry.key).lastPathComponent
                let safeName = entryFilename.isEmpty ? "\(sourceURL.deletingPathExtension().lastPathComponent).marginnotes" : entryFilename
                let tmpSQL = tmpDir.appendingPathComponent(safeName)
                try sqliteEntry.value.write(to: tmpSQL)
                return try importMarginNotesSQLiteArchive(
                    from: tmpSQL,
                    database: database,
                    mediaRoot: mediaRoot,
                    targetFolderID: targetFolderID
                )
            }
            throw MarginPackageError.corruptPackage("ZIP package does not contain studyset.json or manifest.json")
        }

        // Plain `.json` MarginPackageBundle
        var restored = try restoreBundleJSON(
            fileData,
            manifestData: nil,
            assetLoader: { _ in nil },
            database: database,
            mediaRoot: mediaRoot
        )
        if let targetFolderID, !targetFolderID.isEmpty, restored.folderID != targetFolderID {
            restored.folderID = targetFolderID
            try database.upsertStudySet(restored)
        }
        return restored
    }

    // MARK: - Restore Native `MarginPackageBundle` into `MarginDatabase`

    private static func restoreBundleJSON(
        _ jsonData: Data,
        manifestData: Data?,
        assetLoader: (String) -> Data?,
        database: MarginDatabase,
        mediaRoot: URL
    ) throws -> StudySet {
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        let msDecoder = JSONDecoder()
        msDecoder.dateDecodingStrategy = .millisecondsSince1970

        let bundle: MarginPackageBundle
        if let decoded = try? isoDecoder.decode(MarginPackageBundle.self, from: jsonData) {
            bundle = decoded
        } else if let decoded = try? msDecoder.decode(MarginPackageBundle.self, from: jsonData) {
            bundle = decoded
        } else {
            throw MarginPackageError.corruptPackage("Unable to decode studyset.json as MarginPackageBundle")
        }
        if let data = bundle.xmindWorkbook {
            _ = try StudyXmindMigration.decodeWorkbook(data)
        }
        let notes = bundle.pdfExtendedNotes ?? []
        let bundledDocumentIDs = Set(bundle.documents.map(\.id))
        let owner = bundle.studySet.id
        guard !owner.isEmpty, Set(notes.map(\.id)).count == notes.count,
              bundle.excerpts.allSatisfy({ $0.studySetID == owner }), bundle.annotations.allSatisfy({ $0.studySetID == owner }),
              bundle.nodes.allSatisfy({ $0.studySetID == owner }), bundle.frames.allSatisfy({ $0.studySetID == owner }),
              bundle.crossLinks.allSatisfy({ $0.studySetID == owner }), bundle.flashcards.allSatisfy({ $0.studySetID == owner }),
              bundle.reviewLogs.allSatisfy({ $0.studySetID == owner }),
              notes.allSatisfy({ $0.studySetID == bundle.studySet.id && bundledDocumentIDs.contains($0.documentID) }) else {
            throw MarginPackageError.corruptPackage("Extended-note identities or document ownership are inconsistent.")
        }

        let manifest: MarginPackageManifest?
        var verifiedAssetCache: [String: Data] = [:]
        if let manifestData {
            guard let decodedManifest = (try? isoDecoder.decode(MarginPackageManifest.self, from: manifestData)) ??
                    (try? msDecoder.decode(MarginPackageManifest.self, from: manifestData)) else {
                throw MarginPackageError.corruptPackage("Corrupt or unreadable manifest.json in .marginpkg")
            }
            guard decodedManifest.schema == "com.aexus.marginreader.pkg.v1", decodedManifest.studySetID == bundle.studySet.id else {
                throw MarginPackageError.corruptPackage("学习集与备份清单不匹配")
            }
            let expectedSHA = decodedManifest.payloadSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let actualSHA = NotebookPackageFiles.hash(jsonData).lowercased()
            guard !expectedSHA.isEmpty, expectedSHA == actualSHA else {
                throw MarginPackageError.corruptPackage(
                    "Package payload SHA-256 mismatch (expected \(expectedSHA.prefix(12)), got \(actualSHA.prefix(12)))"
                )
            }
            if let assetSHAs = decodedManifest.assetSHA256ByRelativePath {
                for (relPath, expectedHexRaw) in assetSHAs {
                    let expectedHex = expectedHexRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard let bytes = assetLoader(relPath) else {
                        throw MarginPackageError.corruptPackage("Missing packaged asset '\(relPath)' in .marginpkg")
                    }
                    let actualHex = NotebookPackageFiles.hash(bytes).lowercased()
                    guard !expectedHex.isEmpty, actualHex == expectedHex else {
                        throw MarginPackageError.corruptPackage(
                            "Packaged asset SHA-256 mismatch for '\(relPath)' (expected \(expectedHex.prefix(12)), got \(actualHex.prefix(12)))"
                        )
                    }
                    verifiedAssetCache[relPath] = bytes
                }
            }
            let packageMembers = decodedManifest.bundledDocumentPackages ?? [:]
            let documentPaths = Set(decodedManifest.bundledDocuments.values)
                .union(Set((decodedManifest.bundledOriginalDocuments ?? [:]).values))
                .union(Set((decodedManifest.bundledVirtualPDFBases ?? [:]).values))
            let declaredPaths = Set(decodedManifest.mediaFiles.values)
                .union(documentPaths.filter { packageMembers[$0] == nil })
                .union(packageMembers.values.flatMap { $0 })
            for relPath in declaredPaths where verifiedAssetCache[relPath] == nil {
                guard let bytes = assetLoader(relPath) else {
                    throw MarginPackageError.corruptPackage("Missing declared asset '\(relPath)' in .marginpkg")
                }
                if relPath.hasPrefix("Media/") {
                    let fname = URL(fileURLWithPath: relPath).lastPathComponent
                    if let underscore = fname.firstIndex(of: "_") {
                        let prefix = String(fname[..<underscore]).lowercased()
                        if prefix.count == 12, prefix.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) {
                            let actualHex = NotebookPackageFiles.hash(bytes).lowercased()
                            guard actualHex.hasPrefix(prefix) else {
                                throw MarginPackageError.corruptPackage("Legacy media asset digest prefix mismatch for '\(relPath)'")
                            }
                        }
                    }
                }
                verifiedAssetCache[relPath] = bytes
            }
            manifest = decodedManifest
        } else {
            manifest = nil
        }

        var versions: NotebookVersionArchive?
        if let path = manifest?.versionHistoryPath {
            guard path == NotebookPackageFiles.history, let bytes = verifiedAssetCache[path] ?? assetLoader(path) else {
                throw MarginPackageError.corruptPackage("备份缺少版本清单")
            }
            let index = try NotebookVersionArchive.Index.decode(bytes)
            versions = try NotebookPackageFiles.load(index: index, owner: .init(kind: .study, id: bundle.studySet.id)) { key in
                guard let data = verifiedAssetCache[key] ?? assetLoader(key) else { throw MarginPackageError.corruptPackage("备份缺少版本内容 " + key) }
                return data
            }
        }

        return try database.inTransaction {
            let existingOwners =
                bundle.excerpts.compactMap { database.getExcerpt(id: $0.id)?.studySetID }
                + bundle.annotations.compactMap { database.getAnnotation(id: $0.id)?.studySetID }
                + bundle.nodes.compactMap { database.getNode(id: $0.id)?.studySetID }
                + bundle.frames.compactMap { database.getFrame(id: $0.id)?.studySetID }
                + bundle.crossLinks.compactMap { database.getCrossLink(id: $0.id)?.studySetID }
                + bundle.flashcards.compactMap { database.getFlashcard(id: $0.id)?.studySetID }
            guard existingOwners.allSatisfy({ $0 == owner }) else {
                throw MarginPackageError.corruptPackage("目的资料库中有其他笔记本正在使用这些记录")
            }
            let fm = FileManager.default
            let importedDocsDir = mediaRoot.appendingPathComponent("ImportedDocs", isDirectory: true)
            var created: [URL] = []
            defer { for path in created { database.removeOnTransactionRollback(path) } }
            var resolved: [String: String] = [:]
            func file(_ key: String, under root: URL, existing: String? = nil) throws -> String {
                if let cached = resolved[key] { return cached }
                let members = manifest?.bundledDocumentPackages?[key]
                var contents: [String: Data] = [:]
                for path in members ?? [key] {
                    guard let bytes = verifiedAssetCache[path] ?? assetLoader(path) else {
                        throw MarginPackageError.corruptPackage("备份缺少文件 " + path)
                    }
                    if members != nil && !path.hasPrefix(key + "/") { throw MarginPackageError.corruptPackage("源文档包的目录无效") }
                    let relative = members == nil ? "" : String(path.dropFirst(key.count + 1))
                    contents[relative] = bytes
                }
                if let existing, try NotebookPackageFiles.matches(contents, directory: members != nil, at: URL(fileURLWithPath: existing)) {
                    resolved[key] = existing
                    return existing
                }
                let path = try NotebookPackageFiles.materialize(contents, name: URL(fileURLWithPath: key).lastPathComponent,
                                                               directory: members != nil, in: root, created: &created).path
                resolved[key] = path
                return path
            }
            func materializeMedia(_ path: String?) throws -> String? {
                guard let path, path.hasPrefix("Media/") else { return path }
                if manifest == nil, assetLoader(path) == nil { return path }
                return try file(path, under: mediaRoot)
            }
            func available(_ path: String?) -> Bool { path.map { fm.fileExists(atPath: $0) } ?? false }
            func mountedOutsideBackupCache(_ path: String?) -> Bool {
                guard let path, available(path) else { return false }
                let current = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
                return !current.pathComponents.starts(with: importedDocsDir.standardizedFileURL.resolvingSymlinksInPath().pathComponents)
            }
            for entry in bundle.documents {
                let mounted = database.getDocument(id: entry.id)
                guard mounted.map({ $0.format == entry.format && $0.virtualPDF?.pages.map(\.id) == entry.virtualPDF?.pages.map(\.id) }) ?? true else {
                    throw MarginPackageError.corruptPackage("当前资料库里的文档页序或格式已改变：" + entry.title)
                }
                var doc = mounted ?? entry
                if mounted == nil { doc.coverImagePath = try materializeMedia(entry.coverImagePath) }
                if let key = manifest?.bundledDocuments[doc.id] {
                    if !mountedOutsideBackupCache(mounted?.filePath) { doc.filePath = try file(key, under: importedDocsDir, existing: mounted?.filePath) }
                } else if let fingerprint = manifest?.readingFingerprints?[doc.id] {
                    doc.filePath = try fingerprint.resolve(existing: mounted?.filePath, fallback: entry.filePath,
                                                           format: doc.format, database: database, storage: importedDocsDir, created: &created)
                }
                if let key = manifest?.bundledOriginalDocuments?[doc.id] {
                    if !mountedOutsideBackupCache(mounted?.originalFilePath) { doc.originalFilePath = try file(key, under: importedDocsDir, existing: mounted?.originalFilePath) }
                } else if doc.originalFilePath != nil && !available(doc.originalFilePath) {
                    doc.originalFilePath = nil
                    doc.conversionWarnings = (doc.conversionWarnings ?? []) + ["The original source was not bundled and is unavailable on this machine."]
                }
                if let key = manifest?.bundledVirtualPDFBases?[doc.id], doc.virtualPDF != nil,
                   !mountedOutsideBackupCache(mounted?.virtualPDF?.basePDFPath) {
                    doc.virtualPDF?.basePDFPath = try file(key, under: importedDocsDir, existing: mounted?.virtualPDF?.basePDFPath)
                }
                if doc != mounted { try database.upsertDocument(doc) }
            }

            var restoredExcerpts = bundle.excerpts
            var restoredNotes = notes
            for n in restoredNotes.indices {
                for b in restoredNotes[n].blocks.indices where restoredNotes[n].blocks[b].kind == .image {
                    let path = restoredNotes[n].blocks[b].imagePath
                    restoredNotes[n].blocks[b].imagePath = try materializeMedia(path)
                }
            }
            for i in restoredExcerpts.indices {
                restoredExcerpts[i].imagePath = try materializeMedia(restoredExcerpts[i].imagePath)
            }

            var restoredNodes = bundle.nodes
            for i in restoredNodes.indices {
                restoredNodes[i].imagePath = try materializeMedia(restoredNodes[i].imagePath)
                for cIdx in restoredNodes[i].comments.indices {
                    restoredNodes[i].comments[cIdx].imagePath = try materializeMedia(restoredNodes[i].comments[cIdx].imagePath)
                }
            }

            var restoredCards = bundle.flashcards
            for i in restoredCards.indices {
                restoredCards[i].imagePath = try materializeMedia(restoredCards[i].imagePath)
            }

            let restoredStudySet = bundle.studySet
            if let versions {
                try NotebookVersionStore(database: database).importArchive(versions, expectedOwner: .init(kind: .study, id: restoredStudySet.id))
            }
            try database.upsertStudySet(restoredStudySet)
            if let data = bundle.xmindWorkbook {
                let revision = try database.studyMindMap(id: restoredStudySet.id)?.revision
                guard try database.saveStudyMindMap(id: restoredStudySet.id, payload: data,
                                                    expectedRevision: revision) != nil else {
                    throw MarginPackageError.corruptPackage("Could not restore the study mind map")
                }
            }
            if let sync = bundle.virtualExcerptSync {
                guard sync.pages.allSatisfy({ $0.studySetID == restoredStudySet.id }),
                      sync.members.allSatisfy({ $0.studySetID == restoredStudySet.id }) else {
                    throw MarginPackageError.corruptPackage("Virtual excerpt links have a different study owner.")
                }
                for ex in restoredExcerpts {
                    try database.upsertArchivedExcerpt(ex)
                }
                try database.restoreVirtualExcerptSyncArchive(sync, studySetID: restoredStudySet.id)
            } else {
                for ex in restoredExcerpts { try database.upsertExcerpt(ex) }
            }
            for note in restoredNotes { try database.importArchivedPDFExtendedNote(note) }
            for ann in bundle.annotations {
                try database.upsertAnnotation(ann)
            }
            for node in restoredNodes {
                try database.upsertNode(node)
            }
            for frame in bundle.frames {
                try database.upsertFrame(frame)
            }
            for link in bundle.crossLinks {
                try database.upsertCrossLink(link)
            }
            for card in restoredCards {
                try database.upsertFlashcard(card)
            }
            for log in bundle.reviewLogs {
                try database.insertReviewLog(log)
            }
            return restoredStudySet
        }
    }

    // MARK: - 3. Single-Source MarginNote 4 `.marginnotes` SQLite3 Importer Delegation

    @discardableResult
    public static func importMarginNotesSQLiteArchive(
        from archiveURL: URL,
        database: MarginDatabase,
        mediaRoot: URL? = nil,
        targetFolderID: String? = nil
    ) throws -> StudySet {
        let (_, studySet) = try importMarginNotesWithReport(
            from: archiveURL,
            database: database,
            mediaRoot: mediaRoot,
            targetFolderID: targetFolderID
        )
        return studySet
    }

    public static func importMarginNotesWithReport(
        from archiveURL: URL,
        database: MarginDatabase,
        mediaRoot: URL? = nil,
        targetFolderID: String? = nil
    ) throws -> (MarginPackageImportReport, StudySet) {
        let studySet: StudySet
        do {
            studySet = try MarginNote4Importer.importMarginNotesFile(from: archiveURL, into: database)
        } catch let pkgErr as MarginPackageError {
            throw pkgErr
        } catch {
            throw MarginPackageError.sqliteOpenFailed(error.localizedDescription)
        }

        if let customMediaRoot = mediaRoot,
           customMediaRoot.standardizedFileURL.path != database.mediaDirectoryURL.standardizedFileURL.path {
            try? FileManager.default.createDirectory(at: customMediaRoot, withIntermediateDirectories: true)
        }

        var finalStudySet = studySet
        if let targetFolderID, !targetFolderID.isEmpty, finalStudySet.folderID != targetFolderID {
            finalStudySet.folderID = targetFolderID
            try database.upsertStudySet(finalStudySet)
        }

        let report = makeImportReport(for: finalStudySet, in: database)
        return (report, finalStudySet)
    }

    public static func makeImportReport(
        for studySet: StudySet,
        in database: MarginDatabase
    ) -> MarginPackageImportReport {
        MarginPackageImportReport(
            studySetID: studySet.id,
            studySetTitle: studySet.title,
            folderID: studySet.folderID,
            documentCount: studySet.documentIDs.count,
            nodeCount: database.listNodes(studySetID: studySet.id).count,
            excerptCount: database.listExcerpts(studySetID: studySet.id).count,
            flashcardCount: database.listFlashcards(studySetID: studySet.id).count
        )
    }

    // MARK: - Helpers

    private static func sanitizeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<> ")
        let cleaned = raw.components(separatedBy: invalid).filter { !$0.isEmpty }.joined(separator: "_")
        return cleaned.isEmpty ? "file" : String(cleaned.prefix(48))
    }

    private static func readLeadingBytes(of url: URL, count: Int) throws -> [UInt8] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: count) ?? Data()
        return Array(data)
    }
}
