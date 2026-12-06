import Foundation
import AppKit
import PDFKit

/// Preserves the document metadata used by the existing library importer.
/// Engine providers may register richer format handling ahead of this fallback.
public struct DefaultDocumentFormatProvider: DocumentFormatProvider {
    public init() {}

    public func supports(_ fileURL: URL) -> Bool {
        DocumentFormat.nativeFileExtensions.contains(fileURL.pathExtension.lowercased())
    }

    public func inspectDocument(
        at fileURL: URL,
        documentID: String,
        mediaDirectory: URL,
        extractPageTextsLimit: Int
    ) throws -> DocumentImportMetadata {
        try Task.checkCancellation()
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let format = DocumentFormat.detect(from: fileURL)
        let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        if format == .media {
            let poster = mediaDirectory.appendingPathComponent("cover_\(documentID).png")
            let info = try MarginMediaDocument.inspectForImport(fileURL, posterURL: poster)
            return DocumentImportMetadata(
                title: fileURL.deletingPathExtension().lastPathComponent,
                format: .media, pageCount: 1, fileSize: fileSize,
                coverImagePath: FileManager.default.fileExists(atPath: poster.path) ? poster.path : nil,
                mediaInfo: info
            )
        }
        var pageCount = 1
        var coverImagePath: String?
        var pageTexts: [(Int, String)] = []

        if format == .pdf {
            guard let pdf = PDFDocument(url: fileURL) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: fileURL.path])
            }
            if pdf.isLocked {
                _ = pdf.unlock(withPassword: "")
            }
            guard !pdf.isLocked, pdf.pageCount > 0 else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: fileURL.path])
            }
            pageCount = pdf.pageCount
            if let firstPage = pdf.page(at: 0) {
                coverImagePath = Self.writeCover(
                    for: firstPage,
                    documentID: documentID,
                    mediaDirectory: mediaDirectory
                )
            }
            let textPageCount = min(pdf.pageCount, max(0, extractPageTextsLimit))
            for pageIndex in 0..<textPageCount {
                try Task.checkCancellation()
                if let text = pdf.page(at: pageIndex)?.string, !text.isEmpty {
                    pageTexts.append((pageIndex, text))
                }
            }
        } else if format == .markdown {
            let text = try UniversalDocumentConverter.decodeText(at: fileURL)
            if extractPageTextsLimit > 0 { pageTexts = [(0, text)] }
        } else if format == .image {
            guard NSImage(contentsOf: fileURL) != nil else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: fileURL.path])
            }
        } else if format == .epub {
            // Validate the container and extract real spine section count + plain text for immediate FTS.
            let archive = try UniversalDocumentArchive(url: fileURL)
            guard let opfPath = archive.paths.first(where: { $0.lowercased().hasSuffix(".opf") }) else {
                throw UniversalDocumentConversionError.missingContent("EPUB OPF")
            }
            if let opfData = try? archive.contents(opfPath),
               let opfText = String(data: opfData, encoding: .utf8) ?? String(data: opfData, encoding: .isoLatin1) {
                let opfDir = (opfPath as NSString).deletingLastPathComponent
                var manifestHrefs: [String: String] = [:]
                if let itemRx = MarginRegexCache.compiled(#"<item\b([^>]+)/?>"#, options: [.caseInsensitive]) {
                    let ns = opfText as NSString
                    for match in itemRx.matches(in: opfText, range: NSRange(location: 0, length: ns.length)) {
                        let attrs = ns.substring(with: match.range(at: 1))
                        if let id = Self.extractXMLAttr("id", from: attrs),
                           let href = Self.extractXMLAttr("href", from: attrs) {
                            manifestHrefs[id] = href
                        }
                    }
                }
                var spinePaths: [String] = []
                if let spineRx = MarginRegexCache.compiled(#"<itemref\b[^>]*\bidref\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive]) {
                    let ns = opfText as NSString
                    for match in spineRx.matches(in: opfText, range: NSRange(location: 0, length: ns.length)) {
                        let idref = ns.substring(with: match.range(at: 1))
                        if let href = manifestHrefs[idref] {
                            let cleanHref = (href.components(separatedBy: "#").first ?? href).removingPercentEncoding ?? href
                            let resolved = opfDir.isEmpty ? cleanHref : "\(opfDir)/\(cleanHref)"
                            spinePaths.append(resolved)
                        }
                    }
                }
                if !spinePaths.isEmpty {
                    pageCount = spinePaths.count
                    let limit = extractPageTextsLimit > 0 ? min(spinePaths.count, extractPageTextsLimit) : spinePaths.count
                    let blockStripRx = MarginRegexCache.compiled(#"<(head|style|script)\b[^>]*>[\s\S]*?</\1>"#, options: [.caseInsensitive])
                    let tagStripRx = MarginRegexCache.compiled(#"<[^>]+>"#, options: [])
                    let wsCollapseRx = MarginRegexCache.compiled(#"\s+"#, options: [])
                    for idx in 0..<limit {
                        try Task.checkCancellation()
                        guard let htmlData = try? archive.contents(spinePaths[idx]),
                              let html = String(data: htmlData, encoding: .utf8) ?? String(data: htmlData, encoding: .isoLatin1) else { continue }
                        let withoutHiddenBlocks: String = blockStripRx?.stringByReplacingMatches(
                            in: html,
                            range: NSRange(location: 0, length: (html as NSString).length),
                            withTemplate: " "
                        ) ?? html
                        let stripped: String = tagStripRx?.stringByReplacingMatches(
                            in: withoutHiddenBlocks,
                            range: NSRange(location: 0, length: (withoutHiddenBlocks as NSString).length),
                            withTemplate: " "
                        ) ?? withoutHiddenBlocks
                        let compact = (wsCollapseRx?.stringByReplacingMatches(
                            in: stripped,
                            range: NSRange(location: 0, length: (stripped as NSString).length),
                            withTemplate: " "
                        ) ?? stripped).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !compact.isEmpty {
                            pageTexts.append((idx, compact))
                        }
                    }
                }
            }
        }

        return DocumentImportMetadata(
            title: fileURL.deletingPathExtension().lastPathComponent,
            format: format,
            pageCount: pageCount,
            fileSize: fileSize,
            coverImagePath: coverImagePath,
            pageTexts: pageTexts
        )
    }

    private static func extractXMLAttr(_ name: String, from attrs: String) -> String? {
        let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*["']([^"']+)["']"#
        guard let rx = MarginRegexCache.compiled(pattern, options: [.caseInsensitive]) else { return nil }
        let ns = attrs as NSString
        guard let m = rx.firstMatch(in: attrs, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func writeCover(
        for page: PDFPage,
        documentID: String,
        mediaDirectory: URL
    ) -> String? {
        let thumbnail = page.thumbnail(of: NSSize(width: 320, height: 440), for: .cropBox)
        guard let tiff = thumbnail.tiffRepresentation,
              let representation = NSBitmapImageRep(data: tiff),
              let png = representation.representation(using: .png, properties: [:]) else {
            return nil
        }
        let destination = mediaDirectory.appendingPathComponent("cover_\(documentID).png")
        do {
            try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
            try png.write(to: destination, options: .atomic)
            return destination.path
        } catch {
            // A missing optional thumbnail must not leave a broken cover path.
            return nil
        }
    }
}

/// Shared persistence boundary for document imports. Returning a document means
/// its metadata and immediate text were committed; PDF text indexing is deferred.
public struct MarginDocumentImportService: Sendable {
    private let database: MarginDatabase
    private let providers: MarginProviderRegistry<any DocumentFormatProvider>
    public let indexingScope: MarginDocumentIndexingScope

    public init(
        database: MarginDatabase,
        providers: MarginProviderRegistry<any DocumentFormatProvider> = MarginProviders.documentFormats,
        indexingScope: MarginDocumentIndexingScope = MarginDocumentIndexingScope()
    ) {
        self.database = database
        self.providers = providers
        self.indexingScope = indexingScope
    }

    public func importDocument(
        at fileURL: URL,
        folderID: String? = nil
    ) throws -> MarginDocument {
        try indexingScope.beginAdmission()
        defer { indexingScope.endAdmission() }
        try Task.checkCancellation()
        guard let provider = providers.first(where: { $0.supports(fileURL) }) else {
            throw DocumentImportServiceError.noProvider(fileURL.lastPathComponent)
        }
        let documentID = UUID().uuidString
        let mediaDirectory = database.mediaDirectoryURL
        let fm = FileManager.default

        // Copy external local files into per-database managed storage BEFORE inspecting/storing,
        // so deleting the document inside Aexus MarginReader NEVER affects the user's original file,
        // and deleting/moving the original file NEVER breaks the imported copy.
        let sourceURL = fileURL.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: sourceURL.path])
        }
        let ext = sourceURL.pathExtension.lowercased()
        let allowedPackageExtensions: Set<String> = ["rtfd", "pages", "key", "numbers"]
        if isDirectory.boolValue && !allowedPackageExtensions.contains(ext) {
            throw DocumentImportServiceError.directoryNotSupported(sourceURL.lastPathComponent)
        }
        let alreadyManaged = database.isPathInsideManagedStorage(sourceURL.path)
        let managedDocDir = database.managedDocumentsDirectory.appendingPathComponent(documentID, isDirectory: true)
        let inspectionURL: URL
        let recordedOriginalPath: String?
        if alreadyManaged {
            inspectionURL = sourceURL
            recordedOriginalPath = nil
        } else {
            let resolvedSourceURL = sourceURL.resolvingSymlinksInPath()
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
        var generatedCoverPath: String? = nil
        var generatedRenderedPath: String? = nil
        defer {
            if !didPersist {
                if !alreadyManaged {
                    try? fm.removeItem(at: managedDocDir)
                }
                if let coverPath = generatedCoverPath {
                    let generatedCover = mediaDirectory.appendingPathComponent("cover_\(documentID).png")
                    if URL(fileURLWithPath: coverPath).standardizedFileURL == generatedCover.standardizedFileURL {
                        try? fm.removeItem(at: generatedCover)
                    }
                }
                let generatedDirectory = mediaDirectory.appendingPathComponent("documents").appendingPathComponent(documentID)
                if let rendered = generatedRenderedPath,
                   URL(fileURLWithPath: rendered).deletingLastPathComponent().standardizedFileURL == generatedDirectory.standardizedFileURL {
                    try? fm.removeItem(at: generatedDirectory)
                }
            }
        }

        let metadata = try provider.inspectDocument(
            at: inspectionURL,
            documentID: documentID,
            mediaDirectory: mediaDirectory,
            extractPageTextsLimit: 0
        )
        generatedCoverPath = metadata.coverImagePath
        generatedRenderedPath = metadata.renderedFilePath

        let document = MarginDocument(
            id: documentID,
            title: metadata.title,
            filePath: metadata.renderedFilePath ?? inspectionURL.path,
            coverImagePath: metadata.coverImagePath,
            format: metadata.format,
            pageCount: metadata.pageCount,
            fileSize: metadata.fileSize,
            folderID: folderID,
            originalFilePath: recordedOriginalPath ?? metadata.originalFilePath,
            conversionWarnings: metadata.conversionWarnings.isEmpty ? nil : metadata.conversionWarnings,
            mediaInfo: metadata.mediaInfo
        )
        var immediatePageTexts = metadata.pageTexts
        if metadata.format == .markdown, immediatePageTexts.isEmpty {
            // File decoding happens before the database transaction is acquired.
            immediatePageTexts = [(0, try UniversalDocumentConverter.decodeText(at: inspectionURL))]
        }
        for (pageIndex, _) in immediatePageTexts {
            guard pageIndex >= 0, pageIndex < document.pageCount,
                  pageIndex <= Int(Int32.max) else {
                throw DocumentImportServiceError.invalidPageIndex(pageIndex)
            }
        }

        try Task.checkCancellation()
        try database.inTransaction {
            try Task.checkCancellation()
            try database.upsertDocument(document)
            for (pageIndex, text) in immediatePageTexts {
                try Task.checkCancellation()
                try database.upsertDocumentPageText(
                    documentID: document.id,
                    documentTitle: document.title,
                    pageIndex: pageIndex,
                    rawText: text
                )
            }
        }
        didPersist = true

        if document.format == .pdf {
            let database = self.database
            indexingScope.enqueuePDFIndexing {
                do {
                    try Self.indexPDFText(for: document, database: database)
                } catch is CancellationError {
                    return
                } catch {
                    // Import persistence already succeeded. Do not report the
                    // separate background index as complete when a batch fails.
                    NSLog("Aexus PDF text indexing failed for %@: %@", document.id, error.localizedDescription)
                }
            }
        }
        return document
    }

    private static func indexPDFText(
        for document: MarginDocument,
        database: MarginDatabase
    ) throws {
        try Task.checkCancellation()
        // This instance belongs solely to this worker; no PDFKit/AppKit object
        // from metadata inspection is captured by the detached task.
        let fileURL = URL(fileURLWithPath: document.filePath)
        guard let pdf = PDFDocument(url: fileURL) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: fileURL.path])
        }
        let pageCount = min(600, min(document.pageCount, pdf.pageCount))
        var batchStart = 0
        while batchStart < pageCount {
            try Task.checkCancellation()
            let batchEnd = min(pageCount, batchStart + 32)
            let pageTexts: [(Int, String)] = autoreleasepool {
                var texts: [(Int, String)] = []
                texts.reserveCapacity(batchEnd - batchStart)
                for pageIndex in batchStart..<batchEnd {
                    if Task.isCancelled { break }
                    if let text = pdf.page(at: pageIndex)?.string, !text.isEmpty {
                        texts.append((pageIndex, text))
                    }
                }
                return texts
            }
            try Task.checkCancellation()

            let shouldContinue = try database.inTransaction {
                try Task.checkCancellation()
                guard let current = database.getDocument(id: document.id),
                      !current.isTrashed,
                      current.filePath == document.filePath else {
                    return false
                }
                for (pageIndex, text) in pageTexts {
                    try Task.checkCancellation()
                    try database.upsertDocumentPageText(
                        documentID: current.id,
                        documentTitle: current.title,
                        pageIndex: pageIndex,
                        rawText: text
                    )
                }
                return true
            }
            guard shouldContinue else { return }
            batchStart = batchEnd
        }
    }
}

private enum DocumentImportServiceError: LocalizedError, Sendable {
    case noProvider(String)
    case invalidPageIndex(Int)
    case directoryNotSupported(String)

    var errorDescription: String? {
        switch self {
        case .noProvider(let name):
            return "没有可处理文档「\(name)」的格式服务"
        case .invalidPageIndex(let index):
            return "文档格式服务返回了无效页码：\(index)"
        case .directoryNotSupported(let name):
            return "「\(name)」是一个文件夹，无法作为单个文档导入"
        }
    }
}
