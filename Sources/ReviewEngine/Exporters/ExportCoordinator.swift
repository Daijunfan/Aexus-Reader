import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MarginCore
import MindMapEngine
import ReaderEngine
import XmindCodec
import XmindCore

// MARK: - Unified Export & Import Coordinator (`ExportCoordinator`) + Native Export Sheet UI
// Canonical public entry point for `ReviewEngineFacade`, `MarginCLI` (`M9`), and `MarginUI` (`M7`/`M8`).

public struct ExportRequestOptions: Sendable, Equatable {
    public var documentID: String?
    public var rootNodeID: String?
    public var selectedNodeIDs: Set<String>?
    public var themePreset: ThemePreset
    public var markdownOptions: MarkdownExportOptions
    public var ankiOptions: AnkiExportOptions
    public var opmlOptions: OPMLExportOptions
    public var pdfOptions: AnnotatedPDFExportOptions
    public var imageOptions: MindMapImageExportOptions
    public var packageOptions: MarginPackageExportOptions

    public init(
        documentID: String? = nil,
        rootNodeID: String? = nil,
        selectedNodeIDs: Set<String>? = nil,
        themePreset: ThemePreset = .lightWhite,
        markdownOptions: MarkdownExportOptions = .init(),
        ankiOptions: AnkiExportOptions = .init(),
        opmlOptions: OPMLExportOptions = .init(),
        pdfOptions: AnnotatedPDFExportOptions = .init(),
        imageOptions: MindMapImageExportOptions = .init(),
        packageOptions: MarginPackageExportOptions = .init()
    ) {
        self.documentID = documentID
        self.rootNodeID = rootNodeID
        self.selectedNodeIDs = selectedNodeIDs
        self.themePreset = themePreset
        self.markdownOptions = markdownOptions
        self.ankiOptions = ankiOptions
        self.opmlOptions = opmlOptions
        self.pdfOptions = pdfOptions
        self.imageOptions = imageOptions
        self.packageOptions = packageOptions
    }
}

public struct ExportExecutionReport: Codable, Sendable, Equatable {
    public let format: ExportFormatKind
    public let studySetID: String
    public let studySetTitle: String
    public let outputPath: String
    public let byteSize: Int64
    public let itemCount: Int
    public let detailMessage: String

    public init(
        format: ExportFormatKind,
        studySetID: String,
        studySetTitle: String,
        outputPath: String,
        byteSize: Int64,
        itemCount: Int,
        detailMessage: String
    ) {
        self.format = format
        self.studySetID = studySetID
        self.studySetTitle = studySetTitle
        self.outputPath = outputPath
        self.byteSize = byteSize
        self.itemCount = itemCount
        self.detailMessage = detailMessage
    }
}

public struct OPKGManifest: Codable, Sendable, Equatable {
    public let formatVersion: Int
    public let packageFormat: String
    public let exportedAt: Date
    public let studySetID: String
    public let studySetTitle: String
    public let deckName: String
    public let nodeCount: Int
    public let excerptCount: Int
    public let flashcardCount: Int
    public let ankiCardCount: Int
    public let revlogCount: Int
    public let mediaFileCount: Int
    public let includesSourceDocuments: Bool

    public init(
        formatVersion: Int = 1,
        packageFormat: String = "aexus-opkg",
        exportedAt: Date = Date(),
        studySetID: String,
        studySetTitle: String,
        deckName: String,
        nodeCount: Int,
        excerptCount: Int,
        flashcardCount: Int,
        ankiCardCount: Int,
        revlogCount: Int,
        mediaFileCount: Int,
        includesSourceDocuments: Bool
    ) {
        self.formatVersion = formatVersion
        self.packageFormat = packageFormat
        self.exportedAt = exportedAt
        self.studySetID = studySetID
        self.studySetTitle = studySetTitle
        self.deckName = deckName
        self.nodeCount = nodeCount
        self.excerptCount = excerptCount
        self.flashcardCount = flashcardCount
        self.ankiCardCount = ankiCardCount
        self.revlogCount = revlogCount
        self.mediaFileCount = mediaFileCount
        self.includesSourceDocuments = includesSourceDocuments
    }
}

public enum ExportCoordinatorError: LocalizedError, Sendable {
    case studySetNotFound(String)
    case noPDFDocumentForAnnotatedExport(String)
    case invalidPDFDocumentSelection(String)
    case invalidOPKGPackage(String)

    public var errorDescription: String? {
        switch self {
        case .studySetNotFound(let id):
            return "未找到学习集：\(id)"
        case .noPDFDocumentForAnnotatedExport(let title):
            return "学习集「\(title)」没有可导出带批注 PDF 的关联 PDF 文档"
        case .invalidPDFDocumentSelection(let id):
            return "所选 PDF 不属于本次导出范围，或文档已不可用：\(id)。请重新选择文档。"
        case .invalidOPKGPackage(let detail):
            return "无效的 .opkg 开放卡组学习包：\(detail)"
        }
    }
}

public enum ExportCoordinator {
    public typealias Provider = AnyExporterProvider<ExportRequestOptions, ExportExecutionReport>

    /// Exposes the real page picker content to offscreen UI snapshot integration.
    @MainActor
    public static func pageSelectionSnapshot(
        document: MarginDocument,
        initialPageRange: String = "",
        palette: MarginThemePalette,
        database: MarginDatabase? = nil,
        studySetID: String? = nil,
        initiallySelectAnnotatedPages: Bool = false
    ) -> AnyView {
        AnyView(ExportPageSelectionView(
            document: document,
            initialPageRange: initialPageRange,
            palette: palette,
            database: database,
            studySetID: studySetID,
            initiallySelectAnnotatedPages: initiallySelectAnnotatedPages
        ) { _ in })
    }

    private static let builtinProvider = Provider(BuiltinExporterProvider())

    /// Register a format.rawValue override, or "default" to handle every format.
    /// The builtin registration always delegates to the non-dispatching implementation.
    public static let providers: MarginProviderRegistry<Provider> = {
        let registry = MarginProviderRegistry<Provider>()
        registry.register(builtinProvider, for: "builtin")
        return registry
    }()

    // MARK: - Canonical 4-Parameter Contract Required by `01_CORE_READY.md` & `ReviewEngineBridgeRegistry`

    @discardableResult
    public static func export(
        format: ExportFormatKind,
        studySetID: String,
        destinationURL: URL,
        database: MarginDatabase
    ) throws -> URL {
        let report = try exportWithReport(
            format: format,
            studySetID: studySetID,
            destinationURL: destinationURL,
            database: database,
            options: .init()
        )
        return URL(fileURLWithPath: report.outputPath)
    }

    // MARK: - Rich Options Export Returning Telemetry Report

    @discardableResult
    public static func exportWithReport(
        format: ExportFormatKind,
        studySetID: String,
        destinationURL: URL,
        database: MarginDatabase = .shared,
        options: ExportRequestOptions = .init()
    ) throws -> ExportExecutionReport {
        let provider = providers.provider(for: format.rawValue)
            ?? providers.provider(for: "default")
            ?? providers.provider(for: "builtin")
            ?? builtinProvider
        return try provider.export(
            format: format,
            studySetID: studySetID,
            destinationURL: destinationURL,
            database: database,
            options: options
        )
    }

    /// Runs the original exporters without redispatching to a registered provider.
    /// Provider implementations can call this fallback without recursive invocation.
    @discardableResult
    public static func exportBuiltinWithReport(
        format: ExportFormatKind,
        studySetID: String,
        destinationURL: URL,
        database: MarginDatabase = .shared,
        options: ExportRequestOptions = .init()
    ) throws -> ExportExecutionReport {
        // Also allow passing a `documentID` directly when exporting a standalone document
        let resolvedStudySet: StudySet
        var standaloneDocID: String? = nil
        if let ss = database.getStudySet(id: studySetID) {
            resolvedStudySet = ss
        } else if let doc = database.getDocument(id: studySetID) {
            standaloneDocID = doc.id
            resolvedStudySet = StudySet(
                id: "temp-\(doc.id)",
                title: doc.title,
                documentIDs: [doc.id],
                activeDocumentID: doc.id
            )
        } else {
            throw ExportCoordinatorError.studySetNotFound(studySetID)
        }

        let normalizedURL = ensureFileExtension(for: format, destinationURL: destinationURL)
        if format == .marginPkg, let documentID = standaloneDocID {
            let report = try MarginDocumentNotebookArchive.export(documentID: documentID, database: database, to: normalizedURL,
                                                                  options: options.packageOptions)
            return ExportExecutionReport(format: format, studySetID: documentID, studySetTitle: report.title,
                                         outputPath: normalizedURL.path, byteSize: report.byteSize, itemCount: report.recordCount,
                                         detailMessage: "已导出文档笔记「\(report.title)」，含 \(report.versionCount) 个历史版本")
        }
        let usesTextMap = format == .markdown || format == .opml
        let usesImageMap = format == .png || format == .svg
        func savedMap(for study: StudySet) throws -> Workbook? {
            guard try database.studyMindMapRevision(id: study.id) != nil else { return nil }
            return try StudyXmindMigration.openWorkbook(studyID: study.id, database: database).workbook
        }
        let savedWorkbook = standaloneDocID == nil && (usesTextMap || usesImageMap) ? try savedMap(for: resolvedStudySet) : nil
        if usesImageMap, let savedWorkbook {
            let workbook = try StudyXmindMigration.workbookForImage(
                savedWorkbook,
                rootID: options.imageOptions.rootNodeID ?? options.rootNodeID,
                selectedIDs: options.imageOptions.selectedNodeIDs ?? options.selectedNodeIDs
            )
            try FileManager.default.createDirectory(at: normalizedURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try XmindExport.write(workbook, format: format.rawValue, to: normalizedURL,
                                  scale: Double(options.imageOptions.scaleFactor))
            return ExportExecutionReport(format: format, studySetID: resolvedStudySet.id,
                                         studySetTitle: resolvedStudySet.title,
                                         outputPath: normalizedURL.path, byteSize: fileByteSize(at: normalizedURL),
                                         itemCount: workbook.sheets.reduce(0) { $0 + $1.allTopics.count },
                                         detailMessage: "已导出 Xmind 脑图（\(workbook.sheets.count) 张工作表）")
        }
        let mountedDocs = resolvedStudySet.documentIDs.compactMap { database.getDocument(id: $0) }
        let nodes: [MindMapNode]
        let excerpts: [Excerpt]
        let annotations: [PageAnnotation]
        var projection: StudyXmindNodeProjection?
        var topicImages: [String: Data] = [:]
        func collectImages(in workbook: Workbook, graph: StudyXmindNodeProjection, including ids: Set<String>? = nil) {
            guard format == .markdown, options.markdownOptions.includeSnapshots else { return }
            for sheet in workbook.sheets {
                for topic in sheet.allTopics {
                    if let image = topic.image, let id = graph.nodeID(forTopicID: topic.id), ids?.contains(id) != false {
                        topicImages[id] = image
                    }
                }
            }
        }
        if let docID = standaloneDocID {
            let activeSets = database.listStudySets(includeTrashed: false)
            // Pure-reader highlights and ink are document-owned (empty study ID).
            // Include them without manufacturing a hidden study set during export.
            excerpts = database.listDocumentExcerpts(documentID: docID)
                + activeSets.flatMap { database.listExcerpts(studySetID: $0.id, documentID: docID) }
            let local = database.getDocument(id: docID)?.inkLayers ?? .init()
            annotations = local.annotationsForExport(database.listDocumentAnnotations(documentID: docID))
                + activeSets.flatMap { study in
                    let layers = study.inkLayersByDocument?[docID] ?? .init()
                    return layers.annotationsForExport(database.listAnnotations(studySetID: study.id, documentID: docID))
                }
            let sourceIDs = usesTextMap ? try database.virtualExcerptGroupIDs(for: Set(excerpts.map(\.id))) : []
            func referencesSource(_ node: MindMapNode) -> Bool {
                node.documentID == docID || node.excerptID.map(sourceIDs.contains) == true
                    || node.mergedExcerptIDs.contains(where: sourceIDs.contains)
            }
            nodes = try activeSets.flatMap { study -> [MindMapNode] in
                let raw = database.listNodes(studySetID: study.id)
                guard usesTextMap, let book = try savedMap(for: study) else { return raw.filter(referencesSource) }
                let graph = StudyXmindNodeProjection(workbook: book, study: study, legacyNodes: raw,
                                                     excerpts: database.listExcerpts(studySetID: study.id))
                let linked = graph.nodes.filter(referencesSource)
                collectImages(in: book, graph: graph, including: Set(linked.map(\.id)))
                return linked
            }
        } else {
            let raw = database.listNodes(studySetID: resolvedStudySet.id)
            excerpts = database.listExcerpts(studySetID: resolvedStudySet.id)
            projection = savedWorkbook.map { StudyXmindNodeProjection(workbook: $0, study: resolvedStudySet,
                                                                       legacyNodes: raw, excerpts: excerpts) }
            nodes = projection?.nodes ?? raw
            if let projection, let savedWorkbook { collectImages(in: savedWorkbook, graph: projection) }
            let records = database.listAnnotations(studySetID: resolvedStudySet.id)
            if let configurations = resolvedStudySet.inkLayersByDocument, !configurations.isEmpty {
                let byDocument = Dictionary(grouping: records, by: \.documentID)
                annotations = byDocument.values.flatMap { documentAnnotations in
                    let layers = documentAnnotations.first.flatMap { configurations[$0.documentID] } ?? .init()
                    return layers.annotationsForExport(documentAnnotations)
                }
            } else {
                annotations = records
            }
        }
        // Load format-specific payloads only when the chosen exporter consumes them.
        let usesCanvas = format == .markdown || format == .png || format == .svg
        var frames = usesCanvas ? database.listFrames(studySetID: resolvedStudySet.id) : []
        var crossLinks = usesCanvas ? database.listCrossLinks(studySetID: resolvedStudySet.id) : []
        if usesCanvas, let projection, let savedWorkbook {
            frames = projection.frames(in: savedWorkbook, studySetID: resolvedStudySet.id, legacy: frames)
            crossLinks = projection.crossLinks(in: savedWorkbook, studySetID: resolvedStudySet.id, legacy: crossLinks)
        }
        let flashcards = format == .anki ? database.listFlashcards(studySetID: resolvedStudySet.id) : []
        let reviewLogs = format == .anki ? database.listReviewLogs(studySetID: resolvedStudySet.id) : []

        func projectedScope(root: String?, selection: Set<String>?) throws -> (String?, Set<String>?) {
            guard let projection, let savedWorkbook else { return (root, selection) }
            let requested = (selection ?? []).union(root.map { [$0] } ?? [])
            let topics = try StudyXmindMigration.resolveTopics(requested, in: savedWorkbook)
            func rowID(_ selector: String) -> String? { topics[selector].flatMap(projection.nodeID(forTopicID:)) }
            return (root.flatMap(rowID), selection.map { Set($0.compactMap(rowID)) })
        }

        switch format {
        case .markdown:
            var mdOpts = options.markdownOptions
            (mdOpts.rootNodeID, mdOpts.selectedNodeIDs) = try projectedScope(
                root: mdOpts.rootNodeID ?? options.rootNodeID, selection: mdOpts.selectedNodeIDs ?? options.selectedNodeIDs
            )
            let res = try MarkdownExporter.exportToFile(
                studySet: resolvedStudySet,
                documents: mountedDocs,
                nodes: nodes,
                excerpts: excerpts,
                frames: frames,
                crossLinks: crossLinks,
                to: normalizedURL,
                options: mdOpts,
                topicImages: topicImages
            )
            let size = fileByteSize(at: normalizedURL)
            return ExportExecutionReport(
                format: .markdown,
                studySetID: resolvedStudySet.id,
                studySetTitle: resolvedStudySet.title,
                outputPath: normalizedURL.path,
                byteSize: size,
                itemCount: res.nodeCount + res.excerptCount,
                detailMessage: "已导出 Markdown（\(res.nodeCount) 个节点，\(res.copiedAssetURLs.count) 张配图）"
            )

        case .anki:
            var ankiOpts = options.ankiOptions
            if ankiOpts.rootNodeID == nil { ankiOpts.rootNodeID = options.rootNodeID }
            if ankiOpts.selectedNodeIDs == nil { ankiOpts.selectedNodeIDs = options.selectedNodeIDs }
            let summary = try AnkiApkgExporter.exportPackage(
                studySet: resolvedStudySet,
                documents: mountedDocs,
                nodes: nodes,
                excerpts: excerpts,
                flashcards: flashcards,
                reviewLogs: reviewLogs,
                excerptRepresentatives: try reviewRepresentatives(excerpts, in: database),
                to: normalizedURL,
                options: ankiOpts
            )
            return ExportExecutionReport(
                format: .anki,
                studySetID: resolvedStudySet.id,
                studySetTitle: resolvedStudySet.title,
                outputPath: normalizedURL.path,
                byteSize: summary.byteSize,
                itemCount: summary.cardCount,
                detailMessage: "已导出 Anki 卡包（\(summary.cardCount) 张卡片，其中挖空 \(summary.clozeCardCount) 张，媒体 \(summary.mediaFileCount) 份）"
            )

        case .opml:
            var opmlOpts = options.opmlOptions
            (opmlOpts.rootNodeID, opmlOpts.selectedNodeIDs) = try projectedScope(
                root: opmlOpts.rootNodeID ?? options.rootNodeID, selection: opmlOpts.selectedNodeIDs ?? options.selectedNodeIDs
            )
            let exportedOPMLCount = try OPMLExporter.exportToFile(
                studySet: resolvedStudySet,
                nodes: nodes,
                excerpts: excerpts,
                documents: mountedDocs,
                to: normalizedURL,
                options: opmlOpts
            )
            let size = fileByteSize(at: normalizedURL)
            return ExportExecutionReport(
                format: .opml,
                studySetID: resolvedStudySet.id,
                studySetTitle: resolvedStudySet.title,
                outputPath: normalizedURL.path,
                byteSize: size,
                itemCount: exportedOPMLCount,
                detailMessage: "已导出 OPML 2.0 大纲（\(exportedOPMLCount) 个大纲节点）"
            )

        case .annotatedPDF:
            let pdfDoc: MarginDocument
            if let explicitDocID = options.documentID {
                // An explicit selection must never silently export a different PDF.
                guard let requested = mountedDocs.first(where: { $0.id == explicitDocID && $0.format == .pdf && !$0.isTrashed }) else {
                    throw ExportCoordinatorError.invalidPDFDocumentSelection(explicitDocID)
                }
                pdfDoc = requested
            } else if let activeID = resolvedStudySet.activeDocumentID,
                      let active = mountedDocs.first(where: { $0.id == activeID && $0.format == .pdf && !$0.isTrashed }) {
                pdfDoc = active
            } else if let first = mountedDocs.first(where: { $0.format == .pdf && !$0.isTrashed }) {
                pdfDoc = first
            } else {
                throw ExportCoordinatorError.noPDFDocumentForAnnotatedExport(resolvedStudySet.title)
            }
            var pdfOpts = options.pdfOptions
            pdfOpts.themePreset = options.themePreset
            pdfOpts.extendedNotePlacement = try PDFExtendedNotePlacement(database: database)
            let readingPDF = try MarginVirtualPDFService(database: database).refreshIfNeeded(pdfDoc)
            let summary = try AnnotatedPDFExporter.exportAnnotatedPDF(
                document: readingPDF,
                excerpts: excerpts,
                annotations: annotations,
                nodes: nodes,
                extendedNotes: try database.listPDFExtendedNotes(documentID: readingPDF.id,
                                                                 studySetID: standaloneDocID == nil ? resolvedStudySet.id : ""),
                to: normalizedURL,
                options: pdfOpts
            )
            let detailMessage: String
            switch pdfOpts.outputMode {
            case .source:
                detailMessage = "已导出源 PDF（\(summary.exportedPageCount) 页）"
            case .flattened:
                detailMessage = "已导出压平 PDF（\(summary.exportedPageCount) 页，\(summary.bakedExcerptCount) 处摘录，\(summary.bakedStrokeCount) 笔手写）"
            case .editableAnnotations:
                detailMessage = "已导出可编辑批注 PDF（\(summary.exportedPageCount) 页，\(summary.bakedExcerptCount) 处摘录，\(summary.bakedStrokeCount) 笔手写）"
            }
            return ExportExecutionReport(
                format: .annotatedPDF,
                studySetID: standaloneDocID ?? resolvedStudySet.id,
                studySetTitle: resolvedStudySet.title,
                outputPath: normalizedURL.path,
                byteSize: summary.byteSize,
                itemCount: summary.exportedPageCount,
                detailMessage: detailMessage
            )

        case .png:
            var imgOpts = options.imageOptions
            imgOpts.themePreset = options.themePreset
            if imgOpts.rootNodeID == nil { imgOpts.rootNodeID = options.rootNodeID }
            if imgOpts.selectedNodeIDs == nil { imgOpts.selectedNodeIDs = options.selectedNodeIDs }
            let summary = try MindMapImageExporter.exportPNG(
                studySet: resolvedStudySet,
                nodes: nodes,
                frames: frames,
                crossLinks: crossLinks,
                excerpts: excerpts,
                documents: mountedDocs,
                to: normalizedURL,
                options: imgOpts
            )
            return ExportExecutionReport(
                format: .png,
                studySetID: resolvedStudySet.id,
                studySetTitle: resolvedStudySet.title,
                outputPath: normalizedURL.path,
                byteSize: summary.byteSize,
                itemCount: summary.renderedNodeCount,
                detailMessage: "已导出高清 PNG 脑图（\(summary.pixelWidth)×\(summary.pixelHeight) px，\(summary.renderedNodeCount) 张卡片）"
            )

        case .svg:
            var imgOpts = options.imageOptions
            imgOpts.themePreset = options.themePreset
            if imgOpts.rootNodeID == nil { imgOpts.rootNodeID = options.rootNodeID }
            if imgOpts.selectedNodeIDs == nil { imgOpts.selectedNodeIDs = options.selectedNodeIDs }
            let summary = try MindMapImageExporter.exportSVG(
                studySet: resolvedStudySet,
                nodes: nodes,
                frames: frames,
                crossLinks: crossLinks,
                excerpts: excerpts,
                documents: mountedDocs,
                to: normalizedURL,
                options: imgOpts
            )
            return ExportExecutionReport(
                format: .svg,
                studySetID: resolvedStudySet.id,
                studySetTitle: resolvedStudySet.title,
                outputPath: normalizedURL.path,
                byteSize: summary.byteSize,
                itemCount: summary.renderedNodeCount,
                detailMessage: "已导出纯矢量 SVG 脑图（\(summary.renderedNodeCount) 张卡片，\(summary.renderedEdgeCount) 条连线）"
            )

        case .marginPkg:
            let manifest = try MarginPackageArchive.exportPackage(
                studySetID: resolvedStudySet.id,
                database: database,
                to: normalizedURL,
                options: options.packageOptions
            )
            let size = fileByteSize(at: normalizedURL)
            return ExportExecutionReport(
                format: .marginPkg,
                studySetID: resolvedStudySet.id,
                studySetTitle: resolvedStudySet.title,
                outputPath: normalizedURL.path,
                byteSize: size,
                itemCount: manifest.nodeCount + manifest.excerptCount + manifest.flashcardCount,
                detailMessage: "已导出便携项目包 .marginpkg（\(manifest.nodeCount) 节点 · \(manifest.excerptCount) 摘录 · \(manifest.flashcardCount) 闪卡）"
            )
        }
    }

    // MARK: - Open Study & Flashcard Hybrid Package (`.opkg`) Exporter & Verifier

    /// Keep one review item per live excerpt in the export scope. A document-only
    /// export can legitimately contain a displayed occurrence without its source.
    private static func reviewRepresentatives(_ excerpts: [Excerpt], in db: MarginDatabase) throws -> [String: String] {
        var result: [String: String] = [:]
        for (studyID, rows) in Dictionary(grouping: excerpts, by: \.studySetID) {
            let groups = try db.virtualExcerptGroups(studySetID: studyID)
            guard !groups.isEmpty else { continue }
            let mirrors = try db.virtualExcerptMirrorIDs(studySetID: studyID)
            var chosen: [String: String] = [:]
            for row in rows {
                if let group = groups[row.id], chosen[group] == nil || !mirrors.contains(row.id) {
                    chosen[group] = row.id
                }
            }
            for row in rows {
                if let group = groups[row.id] { result[row.id] = chosen[group] }
            }
        }
        return result
    }

    @discardableResult
    public static func exportOPKG(
        studySetID: String,
        destinationURL: URL,
        database: MarginDatabase = .shared,
        options: ExportRequestOptions = .init()
    ) throws -> ExportExecutionReport {
        guard let resolvedStudySet = database.getStudySet(id: studySetID) else {
            throw ExportCoordinatorError.studySetNotFound(studySetID)
        }
        let normalizedURL = destinationURL.pathExtension.isEmpty
            ? destinationURL.appendingPathExtension("opkg")
            : destinationURL

        let mountedDocs = resolvedStudySet.documentIDs.compactMap { database.getDocument(id: $0) }
        let nodes = database.listNodes(studySetID: resolvedStudySet.id)
        let excerpts = database.listExcerpts(studySetID: resolvedStudySet.id)
        let flashcards = database.listFlashcards(studySetID: resolvedStudySet.id)
        let reviewLogs = database.listReviewLogs(studySetID: resolvedStudySet.id)

        var ankiOpts = options.ankiOptions
        if ankiOpts.rootNodeID == nil { ankiOpts.rootNodeID = options.rootNodeID }
        if ankiOpts.selectedNodeIDs == nil { ankiOpts.selectedNodeIDs = options.selectedNodeIDs }

        let (ankiEntries, ankiSummary) = try AnkiApkgExporter.buildPackageEntries(
            studySet: resolvedStudySet,
            documents: mountedDocs,
            nodes: nodes,
            excerpts: excerpts,
            flashcards: flashcards,
            reviewLogs: reviewLogs,
            excerptRepresentatives: try reviewRepresentatives(excerpts, in: database),
            options: ankiOpts
        )

        let fm = FileManager.default
        let tmpPkgURL = fm.temporaryDirectory.appendingPathComponent("opkg_margin_\(UUID().uuidString).marginpkg")
        defer { try? fm.removeItem(at: tmpPkgURL) }

        let pkgManifest = try MarginPackageArchive.exportPackage(
            studySetID: resolvedStudySet.id,
            database: database,
            to: tmpPkgURL,
            options: options.packageOptions
        )
        let pkgRaw = try Data(contentsOf: tmpPkgURL)
        let pkgMap = try MarginZipArchive.unarchive(data: pkgRaw)

        let opkgManifest = OPKGManifest(
            studySetID: resolvedStudySet.id,
            studySetTitle: resolvedStudySet.title,
            deckName: ankiSummary.deckName,
            nodeCount: pkgManifest.nodeCount,
            excerptCount: pkgManifest.excerptCount,
            flashcardCount: pkgManifest.flashcardCount,
            ankiCardCount: ankiSummary.cardCount,
            revlogCount: max(ankiSummary.revlogCount, pkgManifest.reviewLogCount),
            mediaFileCount: max(ankiSummary.mediaFileCount, pkgManifest.mediaFiles.count),
            includesSourceDocuments: options.packageOptions.includeSourceDocuments
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let opkgManifestData = try encoder.encode(opkgManifest)

        var mergedEntries: [MarginZipEntry] = [
            MarginZipEntry(path: "opkg-manifest.json", data: opkgManifestData)
        ]
        var seenPaths: Set<String> = ["opkg-manifest.json"]
        for entry in ankiEntries where seenPaths.insert(entry.path).inserted {
            mergedEntries.append(entry)
        }
        for key in pkgMap.keys.sorted() where seenPaths.insert(key).inserted {
            if let data = pkgMap[key] {
                mergedEntries.append(MarginZipEntry(path: key, data: data))
            }
        }

        try fm.createDirectory(at: normalizedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try MarginZipArchive.writeArchive(entries: mergedEntries, to: normalizedURL, compress: true)
        _ = try verifyOPKG(at: normalizedURL)

        let size = fileByteSize(at: normalizedURL)
        // OPKG always includes the native study-set record, independently of the
        // scoped Anki payload. A valid native archive must never be reported as
        // empty and subsequently deleted by a command-line caller.
        let nativeItems = max(1, pkgManifest.nodeCount + pkgManifest.excerptCount + pkgManifest.flashcardCount)
        let effectiveItems = max(ankiSummary.cardCount, nativeItems)
        return ExportExecutionReport(
            format: .marginPkg,
            studySetID: resolvedStudySet.id,
            studySetTitle: resolvedStudySet.title,
            outputPath: normalizedURL.path,
            byteSize: size,
            itemCount: effectiveItems,
            detailMessage: "已导出开放学习卡组包 .opkg（完整学习集：\(pkgManifest.nodeCount) 节点 · \(pkgManifest.excerptCount) 摘录 · \(pkgManifest.flashcardCount) 张闪卡；Anki 展开：\(ankiSummary.cardCount) 张卡片）"
        )
    }

    public static func verifyOPKG(at url: URL) throws -> OPKGManifest {
        let raw = try Data(contentsOf: url)
        let map = try MarginZipArchive.unarchive(data: raw)
        guard let manifestData = map["opkg-manifest.json"] else {
            throw ExportCoordinatorError.invalidOPKGPackage("缺少 opkg-manifest.json")
        }
        guard map["studyset.json"] != nil else {
            throw ExportCoordinatorError.invalidOPKGPackage("缺少 studyset.json 学习集快照")
        }
        _ = try AnkiApkgExporter.verifyPackage(at: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(OPKGManifest.self, from: manifestData)
    }

    // MARK: - Universal Package & Outline Importer

    /// Resolve the archive's actual owner before presenting it in the library.
    public static func importNotebookPackage(from url: URL, database: MarginDatabase = .shared) throws -> ImportedNotebookPackage {
        if try MarginDocumentNotebookArchive.isDocumentPackage(url) {
            return .document(try MarginDocumentNotebookArchive.importPackage(from: url, database: database))
        }
        return .study(try importPackage(from: url, database: database))
    }

    @discardableResult
    public static func importPackage(
        from url: URL,
        database: MarginDatabase
    ) throws -> StudySet {
        let ext = url.pathExtension.lowercased()
        if ext == "marginnotes" {
            let (_, importedSet) = try MarginPackageArchive.importMarginNotesWithReport(
                from: url,
                database: database,
                mediaRoot: database.mediaDirectoryURL,
                targetFolderID: nil
            )
            return importedSet
        } else if ext == "opml" || ext == "xml" {
            let newSetID = UUID().uuidString
            let parsed = try OPMLExporter.importFromFile(at: url, studySetID: newSetID)
            let positioned = MindMapEngineServices.computeLayout(style: .treeRight, nodes: parsed.nodes)
            let studySet = StudySet(id: newSetID, title: parsed.title)
            try database.inTransaction {
                try database.upsertStudySet(studySet)
                for node in positioned {
                    try database.upsertNode(node)
                }
            }
            return studySet
        } else if ext == "md" || ext == "markdown" {
            let md = try String(contentsOf: url, encoding: .utf8)
            let newSetID = UUID().uuidString
            let title = url.deletingPathExtension().lastPathComponent
            let nodes = MindMapEngineServices.computeLayout(
                style: .treeRight,
                nodes: MarkdownExporter.importOutline(markdown: md, studySetID: newSetID)
            )
            let studySet = StudySet(id: newSetID, title: title)
            try database.inTransaction {
                try database.upsertStudySet(studySet)
                for node in nodes {
                    try database.upsertNode(node)
                }
            }
            return studySet
        } else if ext == "apkg" {
            return try AnkiApkgExporter.importPackage(from: url, into: database).studySet
        } else if ext == "opkg" {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
               let raw = try? Data(contentsOf: url),
               let map = try? MarginZipArchive.unarchive(data: raw) {
                if map["studyset.json"] != nil {
                    return try MarginPackageArchive.importPackage(
                        from: url,
                        database: database,
                        mediaDestinationDirectory: database.mediaDirectoryURL
                    )
                } else if map["collection.anki2"] != nil || map["collection.anki21"] != nil {
                    return try AnkiApkgExporter.importPackage(from: url, into: database).studySet
                }
            }
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
           let raw = try? Data(contentsOf: url),
           let map = try? MarginZipArchive.unarchive(data: raw),
           map["studyset.json"] == nil,
           (map["collection.anki2"] != nil || map["collection.anki21"] != nil) {
            return try AnkiApkgExporter.importPackage(from: url, into: database).studySet
        }
        return try MarginPackageArchive.importPackage(
            from: url,
            database: database,
            mediaDestinationDirectory: database.mediaDirectoryURL
        )
    }

    // MARK: - Bridge Registration Helper (`ReviewEngineBridgeRegistry`)

    @MainActor
    public static func installBridgeHandlers() {
        ReaderEngineBridgeRegistry.shared.exportPDFFold = { documentID, studyID, foldID, url, database in
            _ = try FoldedPDFExporter.export(documentID: documentID, studySetID: studyID, foldID: foldID,
                                             to: url, database: database)
        }
        let registry = ReviewEngineBridgeRegistry.shared
        registry.customExportHandler = { format, studySetID, destinationURL, database in
            try ExportCoordinator.export(
                format: format,
                studySetID: studySetID,
                destinationURL: destinationURL,
                database: database
            )
        }
        registry.customImportPkgHandler = { sourceURL, database in
            try ExportCoordinator.importPackage(from: sourceURL, database: database)
        }
    }

    // MARK: - Path & File Helpers

    public static func defaultExtension(for format: ExportFormatKind) -> String {
        switch format {
        case .markdown: return "md"
        case .anki: return "apkg"
        case .opml: return "opml"
        case .annotatedPDF: return "pdf"
        case .png: return "png"
        case .svg: return "svg"
        case .marginPkg: return "marginpkg"
        }
    }

    public static func displayTitle(for format: ExportFormatKind) -> String {
        switch format {
        case .markdown: return "Markdown 结构笔记 (.md)"
        case .anki: return "Anki 复习卡包 (.apkg)"
        case .opml: return "OPML 2.0 大纲 (.opml)"
        case .annotatedPDF: return "PDF 文档 (.pdf)"
        case .png: return "高清脑图长图 (.png)"
        case .svg: return "纯矢量脑图 (.svg)"
        case .marginPkg: return "学习集与卡组备份 (.marginpkg)"
        }
    }

    public static func iconName(for format: ExportFormatKind) -> String {
        switch format {
        case .markdown: return "doc.richtext"
        case .anki: return "rectangle.stack.badge.play"
        case .opml: return "list.bullet.indent"
        case .annotatedPDF: return "doc.text.magnifyingglass"
        case .png: return "photo.artframe"
        case .svg: return "point.3.connected.trianglepath.dotted"
        case .marginPkg: return "shippingbox.fill"
        }
    }

    public static func mn4IconKind(for format: ExportFormatKind) -> MarginMN4IconKind {
        switch format {
        case .markdown: return .singleDocument
        case .anki: return .libraryReview
        case .opml: return .outlineHierarchy
        case .annotatedPDF: return .extendMargin
        case .png: return .imagePhoto
        case .svg: return .mindMapTree
        case .marginPkg: return .libraryFolder
        }
    }

    private static func ensureFileExtension(for format: ExportFormatKind, destinationURL: URL) -> URL {
        let expected = defaultExtension(for: format)
        if destinationURL.pathExtension.isEmpty {
            return destinationURL.appendingPathExtension(expected)
        }
        return destinationURL
    }

    private static func fileByteSize(at url: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let fileURL as URL in enumerator {
                if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    total += Int64(size)
                }
            }
        }
        return total
    }
}

// MARK: - Ready-to-Mount 1:1 MarginNote 4 Export & Backup Sheet View (`MarginExportSheetView`)

private enum ExportSheetScope: String {
    case all
    case focusedBranch
    case selectedCards
}

@MainActor
public struct MarginExportSheetView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    public var targetStudySetID: String?
    public var onDismiss: (() -> Void)?
    private let isDeckPickerSnapshot: Bool

    @State private var selectedFormat: ExportFormatKind = .markdown
    @State private var exportScope: ExportSheetScope = .all
    @State private var pdfOutputMode: AnnotatedPDFExportOptions.OutputMode = .flattened
    @State private var pdfSelectedDocumentID: String? = nil
    @State private var pdfIncludeMarginColumn: Bool = true
    @State private var pdfIncludeExcerpts: Bool = true
    @State private var pdfIncludeHandwriting: Bool = true
    @State private var pdfIncludeComments: Bool = true
    @State private var pdfAnnotatedPagesOnly: Bool = false
    @State private var pdfCustomPageRange: String = ""
    @State private var isPageSelectionPresented = false
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var isCancellingExport = false
    @State private var exportCanCancel = false
    @State private var exportOperationID: UUID?
    @State private var exportContextID: String?
    @State private var exportWorker: Task<ExportExecutionReport, Error>?
    @State private var isSheetVisible = false
    @State private var markdownOptions = MarkdownExportOptions()
    @State private var opmlOptions = OPMLExportOptions()
    @State private var imageIncludeGrid = false
    @State private var imageAutoLayout = true
    @State private var ankiIncludeSourceCitation = true
    @State private var ankiSelectedDeckName: String = ""
    @State private var isDeckPickerPresented: Bool = false
    @State private var ankiIncludeProgress: Bool = true
    @State private var ankiIncludeMedia: Bool = true
    @State private var ankiExportAsOPKG: Bool = false
    @State private var pngScaleFactor: Double = 2.0
    @State private var pkgIncludeSourcePDFs: Bool = false
    @State private var lastReport: ExportExecutionReport? = nil
    @State private var errorMessage: String? = nil

    public init(
        store: MarginWorkspaceStore,
        targetStudySetID: String? = nil,
        initialFormat: ExportFormatKind = .markdown,
        initialAnkiDeckName: String? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.init(
            store: store, targetStudySetID: targetStudySetID,
            onDismiss: onDismiss, isDeckPickerSnapshot: false,
            initialFormat: initialFormat, initialAnkiDeckName: initialAnkiDeckName
        )
    }

    private init(
        store: MarginWorkspaceStore,
        targetStudySetID: String?,
        onDismiss: (() -> Void)?,
        isDeckPickerSnapshot: Bool,
        initialFormat: ExportFormatKind = .markdown,
        initialAnkiDeckName: String? = nil
    ) {
        self.store = store
        self.targetStudySetID = targetStudySetID
        self.onDismiss = onDismiss
        self.isDeckPickerSnapshot = isDeckPickerSnapshot
        _selectedFormat = State(initialValue: isDeckPickerSnapshot ? .anki : initialFormat)
        _ankiSelectedDeckName = State(
            initialValue: initialAnkiDeckName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )
        let initialContextID: String?
        if let targetStudySetID {
            initialContextID = targetStudySetID
        } else {
            switch store.activeRoute {
            case .studySet(let id), .documentReader(let id):
                initialContextID = id
            default:
                initialContextID = nil
            }
        }
        _exportContextID = State(initialValue: initialContextID)
    }

    /// Mount the same state-owning export view, directly exposing its real deck-picker content.
    /// The live Anki picker exists only when the effective study set has multiple deck names.
    @MainActor
    public static func deckPickerSnapshot(
        store: MarginWorkspaceStore,
        targetStudySetID: String? = nil
    ) -> MarginExportSheetView? {
        let view = MarginExportSheetView(
            store: store, targetStudySetID: targetStudySetID,
            onDismiss: nil, isDeckPickerSnapshot: true
        )
        guard view.ankiStudySetDecks.count > 1 else { return nil }
        return view
    }

    private var effectiveStudySet: StudySet? {
        if let id = targetStudySetID {
            return store.database.getStudySet(id: id).flatMap { $0.isTrashed ? nil : $0 }
        }
        guard case .studySet(let routeID) = store.activeRoute,
              let studySet = store.activeStudySet,
              studySet.id == routeID, !studySet.isTrashed else { return nil }
        return studySet
    }

    private var standaloneDocument: MarginDocument? {
        if let id = targetStudySetID {
            guard store.database.getStudySet(id: id) == nil else { return nil }
            return store.database.getDocument(id: id).flatMap { $0.isTrashed ? nil : $0 }
        }
        guard case .documentReader(let routeID) = store.activeRoute,
              let document = store.activeDocument, document.id == routeID, !document.isTrashed else { return nil }
        return document
    }

    private var isBusy: Bool { isExporting || isImporting }

    private var exportSheetHeight: CGFloat {
        min(760, max(420, (NSScreen.main?.visibleFrame.height ?? 900) - 110))
    }

    private var exportTargetID: String? {
        effectiveStudySet?.id ?? standaloneDocument?.id
    }

    private var exportTargetTitle: String {
        effectiveStudySet?.title ?? standaloneDocument?.title ?? "当前内容"
    }

    private enum ExportSheetFormatTileOption: Hashable {
        case standard(ExportFormatKind)
        case openPackageOPKG
    }

    private var availableFormats: [ExportFormatKind] {
        if effectiveStudySet != nil { return ExportFormatKind.allCases }
        guard let document = standaloneDocument else { return [] }
        return document.format == .pdf ? [.markdown, .annotatedPDF] : [.markdown]
    }

    private var availableFormatTileOptions: [ExportSheetFormatTileOption] {
        var list = availableFormats.map { ExportSheetFormatTileOption.standard($0) }
        if effectiveStudySet != nil {
            list.append(.openPackageOPKG)
        }
        return list
    }

    private var pdfDocuments: [MarginDocument] {
        if let document = standaloneDocument {
            return document.format == .pdf ? [document] : []
        }
        guard let studySet = effectiveStudySet else { return [] }
        return studySet.documentIDs.compactMap { store.database.getDocument(id: $0) }
            .filter { $0.format == .pdf && !$0.isTrashed }
    }

    private var effectivePDFDocument: MarginDocument? {
        let documents = pdfDocuments
        if let id = pdfSelectedDocumentID {
            // Keep a removed selection unavailable until the user selects a replacement.
            return documents.first(where: { $0.id == id })
        }
        if case .studySet(let routeID) = store.activeRoute,
           effectiveStudySet?.id == routeID,
           let activeID = store.activeDocument?.id,
           let match = documents.first(where: { $0.id == activeID }) {
            return match
        }
        if let activeID = effectiveStudySet?.activeDocumentID,
           let match = documents.first(where: { $0.id == activeID }) {
            return match
        }
        return documents.first
    }

    private var currentTargetNodeIDs: Set<String> {
        guard case .studySet(let routeID) = store.activeRoute,
              effectiveStudySet?.id == routeID else { return [] }
        return Set(store.nodes.filter { $0.studySetID == routeID }.map(\.id))
    }

    private var availableFocusRootID: String? {
        if let native = currentXmindSelection { return native.focusedID }
        guard let id = store.focusedBranchNodeID, currentTargetNodeIDs.contains(id) else { return nil }
        return id
    }

    private var availableSelectedNodeIDs: Set<String> {
        currentXmindSelection?.selectedIDs ?? store.selectedNodeIDs.intersection(currentTargetNodeIDs)
    }

    private var currentXmindSelection: StudyXmindExportSelection? {
        guard [.png, .svg, .opml, .markdown].contains(selectedFormat),
              let selection = store.studyXmindExportSelection, selection.studyID == effectiveStudySet?.id,
              store.activeRoute == .studySet(studySetID: selection.studyID) else { return nil }
        return selection
    }

    private var supportsNodeScope: Bool {
        effectiveStudySet != nil && selectedFormat != .marginPkg && selectedFormat != .annotatedPDF
    }

    private var exportBlockReason: String? {
        guard exportTargetID != nil else { return "请先打开文档或学习集，再选择导出。" }
        guard availableFormats.contains(selectedFormat) else {
            return "此文档格式暂不支持在此面板直接导出。"
        }
        if selectedFormat == .annotatedPDF && effectivePDFDocument == nil {
            return pdfSelectedDocumentID == nil
                ? "当前没有可导出的 PDF 文档。"
                : "所选 PDF 已不可用，请重新选择导出文档。"
        }
        if selectedFormat == .anki, !ankiSelectedDeckName.isEmpty,
           !ankiStudySetDecks.contains(ankiSelectedDeckName) {
            return "所选复习卡片组已不可用，请重新选择导出卡组。"
        }
        if supportsNodeScope {
            if exportScope == .focusedBranch && availableFocusRootID == nil {
                return "当前焦点分支已变化，请重新选择导出范围。"
            }
            if exportScope == .selectedCards && availableSelectedNodeIDs.isEmpty {
                return "当前没有选中的卡片，请重新选择导出范围。"
            }
        }
        return nil
    }

    private var ankiStudySetDecks: [String] {
        effectiveStudySet.map { ss in
            Array(Set(store.database.listFlashcards(studySetID: ss.id).map(\.deckName))).sorted()
        } ?? []
    }

    @ViewBuilder
    public var body: some View {
        if isDeckPickerSnapshot {
            ankiDeckPickerPopover(studySetDecks: ankiStudySetDecks, palette: store.palette)
        } else {
            exportSheetContent
        }
    }

    @ViewBuilder
    private var exportSheetContent: some View {
        let p = store.palette
        let accent = p.accent.color

        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            // MarginNote 4 Clean Modal Header (Zero SaaS Decorative Badge)
            HStack(spacing: MarginTokens.Spacing.md) {
                MarginMN4Icon(.exportShare, size: 15)
                    .foregroundStyle(accent)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .fill(p.selectionFill.color)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(standaloneDocument == nil ? MarginMN4Strings.StudyBar.exportNotebook : "导出文档")
                        .font(MarginTokens.Typography.cardTitle)
                        .foregroundStyle(p.primaryText.color)
                    Text(effectiveStudySet.map { "当前学习集：\($0.title)" } ?? standaloneDocument.map { "当前文档：\($0.title)" } ?? "选择导出内容与格式")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(p.secondaryText.color)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if let onDismiss {
                    Button {
                        onDismiss()
                    } label: {
                        MarginMN4Icon(.closeCross, size: 11)
                            .foregroundStyle(p.mutedText.color)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: p), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.94))
                    .disabled(isBusy)
                }
            }

            Rectangle()
                .fill(p.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
                    // Format selectors: balanced 2-column grid + full-width trailing format when count is odd (zero orphan row).
                    let tileOptions = availableFormatTileOptions
                    let hasTrailingFullWidth = tileOptions.count > 1 && tileOptions.count % 2 == 1
                    let pairedOptions = hasTrailingFullWidth ? Array(tileOptions.dropLast()) : tileOptions
                    let trailingOption = hasTrailingFullWidth ? tileOptions.last : nil

                    VStack(spacing: MarginTokens.Spacing.sm) {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: MarginTokens.Spacing.sm),
                                GridItem(.flexible(), spacing: MarginTokens.Spacing.sm)
                            ],
                            spacing: MarginTokens.Spacing.sm
                        ) {
                            ForEach(pairedOptions, id: \.self) { opt in
                                exportFormatTileOptionView(opt, palette: p, accent: accent)
                            }
                        }
                        if let trailingOption {
                            exportFormatTileOptionView(trailingOption, palette: p, accent: accent)
                        }
                    }
                    .disabled(isBusy)

                    // Format-Specific Options Panel
                    VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                        Text("导出设置")
                            .font(MarginTokens.Typography.sectionHeader)
                            .foregroundStyle(p.mutedText.color)

                        if supportsNodeScope {
                            HStack(spacing: MarginTokens.Spacing.sm) {
                                Text("导出范围")
                                    .font(MarginTokens.Typography.subbarTitle)
                                    .foregroundStyle(p.secondaryText.color)
                                let scopeOptions: [MN4PopoverPickerOption<ExportSheetScope>] = {
                                    var list = [MN4PopoverPickerOption(value: ExportSheetScope.all, title: "全部卡片")]
                                    if availableFocusRootID != nil {
                                        list.append(MN4PopoverPickerOption(value: .focusedBranch, title: "当前焦点分支"))
                                    }
                                    if !availableSelectedNodeIDs.isEmpty {
                                        list.append(MN4PopoverPickerOption(value: .selectedCards, title: "选中卡片（\(availableSelectedNodeIDs.count)）"))
                                    }
                                    return list
                                }()
                                MN4CustomPopoverPicker(
                                    selection: $exportScope,
                                    options: scopeOptions,
                                    palette: p
                                )
                            }
                        }

                        switch selectedFormat {
                        case .annotatedPDF:
                            pdfOptionsPanel(palette: p)

                        case .anki:
                            let studySetDecks = ankiStudySetDecks
                            if studySetDecks.count > 1 || !ankiSelectedDeckName.isEmpty {
                                HStack(spacing: MarginTokens.Spacing.sm) {
                                    Text("复习卡片组")
                                        .font(MarginTokens.Typography.subbarTitle)
                                        .foregroundStyle(p.secondaryText.color)

                                    Button {
                                        isDeckPickerPresented.toggle()
                                    } label: {
                                        HStack(spacing: MarginTokens.Spacing.xs) {
                                            Text(ankiSelectedDeckName.isEmpty ? "全部复习卡片组" : ankiSelectedDeckName)
                                                .font(MarginTokens.Typography.subbarTitle)
                                                .foregroundStyle(p.primaryText.color)
                                            MarginMN4Icon(.chevronDown, size: 10)
                                                .foregroundStyle(p.mutedText.color)
                                        }
                                        .padding(.horizontal, MarginTokens.Spacing.sm)
                                        .padding(.vertical, MarginTokens.Spacing.xxs + 1)
                                        .background(
                                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                                .fill(p.cardBackground.color)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                                .stroke(p.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .popover(isPresented: $isDeckPickerPresented, arrowEdge: .bottom) {
                                        ankiDeckPickerPopover(studySetDecks: studySetDecks, palette: p)
                                    }

                                    Spacer(minLength: 0)
                                }
                            }
                            mnOptionCheckRow(
                                title: "保留复习调度间隔与记忆记录",
                                isOn: $ankiIncludeProgress,
                                palette: p
                            )
                            mnOptionCheckRow(
                                title: "打包摘录截图与卡片图片到 .apkg 媒体库",
                                isOn: $ankiIncludeMedia,
                                palette: p
                            )
                            mnOptionCheckRow(
                                title: "包含来源文档与页码",
                                isOn: $ankiIncludeSourceCitation,
                                palette: p
                            )
                            mnOptionCheckRow(
                                title: "同时封装为开放学习包 (.opkg，完整学习集 + 按范围导出 Anki)",
                                isOn: $ankiExportAsOPKG,
                                palette: p
                            )
                            if ankiExportAsOPKG {
                                mnOptionCheckRow(
                                    title: "学习包包含关联的原始文档",
                                    isOn: $pkgIncludeSourcePDFs,
                                    palette: p
                                )
                            }

                        case .png:
                            HStack(spacing: MarginTokens.Spacing.xs) {
                                Text("清晰度倍率")
                                    .font(MarginTokens.Typography.subbarTitle)
                                    .foregroundStyle(p.secondaryText.color)
                                Spacer(minLength: 0)
                                ForEach([(1.0, "1×"), (2.0, "2×"), (3.0, "3×")], id: \.0) { scale, title in
                                    let active = abs(pngScaleFactor - scale) < 0.05
                                    Button {
                                        pngScaleFactor = scale
                                    } label: {
                                        Text(title)
                                            .font(MarginTokens.Typography.toolbarItem(selected: active))
                                            .foregroundStyle(active ? p.onAccentForeground.color : p.primaryText.color)
                                            .padding(.horizontal, MarginTokens.Spacing.sm)
                                            .padding(.vertical, MarginTokens.Spacing.xxs)
                                            .background(
                                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                                    .fill(active ? accent : p.cardBackground.color)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                                    .stroke(
                                                        active ? accent : p.cardBorder.color,
                                                        lineWidth: MarginTokens.Stroke.hairline
                                                    )
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            imageOptionsPanel(palette: p)

                        case .marginPkg:
                            mnOptionCheckRow(
                                title: "包含源文档和学习集历史版本",
                                isOn: $pkgIncludeSourcePDFs,
                                palette: p
                            )

                        case .markdown:
                            markdownOptionsPanel(palette: p)

                        case .opml:
                            opmlOptionsPanel(palette: p)

                        case .svg:
                            imageOptionsPanel(palette: p)
                        }
                    }
                    .padding(MarginTokens.Spacing.lg)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.panel, style: .continuous)
                            .fill(p.subtleSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.panel, style: .continuous)
                            .stroke(p.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                    )
                    .disabled(isBusy)

                    if isBusy {
                        HStack(spacing: MarginTokens.Spacing.sm) {
                            ProgressView().controlSize(.small)
                            Text(isImporting ? "正在导入…" : isCancellingExport ? "正在停止导出…" : "正在导出…")
                                .font(MarginTokens.Typography.subbarTitle)
                                .foregroundStyle(p.secondaryText.color)
                            Spacer(minLength: 0)
                            if isExporting && exportCanCancel {
                                Button("取消导出") { cancelExport() }
                                    .font(MarginTokens.Typography.caption)
                                    .disabled(isCancellingExport)
                            }
                        }
                    }

                    if let reason = exportBlockReason {
                        Text(reason)
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(p.secondaryText.color)
                    }

                    if let report = lastReport {
                        HStack(spacing: MarginTokens.Spacing.sm) {
                            MarginMN4Icon(.checkmark, size: 12)
                                .foregroundStyle(p.statusSuccess.color)
                            Text(report.detailMessage)
                                .font(MarginTokens.Typography.subbarTitle)
                                .foregroundStyle(p.primaryText.color)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                            Button {
                                guard ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] != "1" else { return }
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: report.outputPath)])
                            } label: {
                                Text("在访达中显示")
                                    .font(MarginTokens.Typography.caption)
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, MarginTokens.Spacing.sm)
                                    .padding(.vertical, MarginTokens.Spacing.xxs)
                                    .background(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                            .fill(p.selectionFill.color)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(MarginTokens.Spacing.md)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(p.statusSuccess.opacity(0.10))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .stroke(p.statusSuccess.opacity(0.28), lineWidth: MarginTokens.Stroke.hairline)
                        )
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(p.statusDanger.color)
                    }

                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)

            // Bottom Action Bar
            HStack(spacing: MarginTokens.Spacing.md) {
                Button {
                    runImportDialog()
                } label: {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        MarginMN4Icon(.importDocument, size: 13)
                        Text("导入备份或大纲…")
                            .font(MarginTokens.Typography.subbarTitle)
                    }
                    .foregroundStyle(p.primaryText.color)
                    .padding(.horizontal, MarginTokens.Spacing.md)
                    .padding(.vertical, MarginTokens.Spacing.xs + 1)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .secondary(palette: p), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
                .help("导入 .marginnotes、.marginpkg、.opkg、.apkg、OPML 或 Markdown")

                Spacer(minLength: 0)

                Button {
                    runExportDialog()
                } label: {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        MarginMN4Icon(.exportShare, size: 13)
                        Text("导出…")
                            .font(MarginTokens.Typography.toolbarItem(selected: true))
                    }
                    .foregroundStyle(p.onAccentForeground.color)
                    .padding(.horizontal, MarginTokens.Spacing.xl)
                    .padding(.vertical, MarginTokens.Spacing.xs + 1)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .accent(palette: p), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.97))
                .keyboardShortcut(.defaultAction)
                .disabled(exportBlockReason != nil || isBusy)
            }
            .disabled(isBusy)
        }
        .padding(MarginTokens.Spacing.xl)
        .frame(width: 560)
        .frame(maxHeight: exportSheetHeight)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.modal, style: .continuous)
                .fill(p.cardBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.modal, style: .continuous)
                .stroke(p.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
        )
        .preferredColorScheme(p.isDark ? .dark : .light)
        .interactiveDismissDisabled(isBusy)
        .onExitCommand {
            if isExporting {
                cancelExport()
                return
            }
            guard !isImporting else { return }
            if isDeckPickerPresented { isDeckPickerPresented = false }
            else { onDismiss?() }
        }
        .sheet(isPresented: $isPageSelectionPresented) {
            if let document = effectivePDFDocument {
                ExportPageSelectionView(
                    document: document,
                    initialPageRange: pdfCustomPageRange,
                    palette: store.palette,
                    database: store.database,
                    studySetID: effectiveStudySet?.id,
                    initiallySelectAnnotatedPages: pdfAnnotatedPagesOnly
                ) { expression in
                    pdfCustomPageRange = expression
                    pdfAnnotatedPagesOnly = false
                    isPageSelectionPresented = false
                }
            }
        }
        .onAppear {
            isSheetVisible = true
            ExportCoordinator.installBridgeHandlers()
            if !availableFormats.contains(selectedFormat), let first = availableFormats.first {
                selectedFormat = first
            }
            if availableFocusRootID != nil && selectedFormat != .anki { exportScope = .focusedBranch }
            if pdfSelectedDocumentID == nil { pdfSelectedDocumentID = effectivePDFDocument?.id }
        }
        .onDisappear { isSheetVisible = false }
        .onChange(of: effectivePDFDocument?.id) { _, _ in
            pdfCustomPageRange = ""
            pdfAnnotatedPagesOnly = false
            lastReport = nil
        }
        .onChange(of: exportTargetID) { _, targetID in
            // A first refresh of an explicit target must retain its seeded deck selection.
            guard targetID != exportContextID else { return }
            exportContextID = targetID
            pdfSelectedDocumentID = nil
            pdfCustomPageRange = ""
            pdfAnnotatedPagesOnly = false
            exportScope = .all
            ankiSelectedDeckName = ""
            isDeckPickerPresented = false
            isPageSelectionPresented = false
            lastReport = nil
            errorMessage = nil
            if !availableFormats.contains(selectedFormat), let first = availableFormats.first {
                selectedFormat = first
            }
        }
    }

    private func markdownOptionsPanel(palette p: MarginThemePalette) -> some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                Text("层级样式")
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(p.secondaryText.color)
                MN4CustomPopoverPicker(
                    selection: $markdownOptions.hierarchyStyle,
                    options: [
                        MN4PopoverPickerOption(value: .headingsAndBullets, title: "标题与列表"),
                        MN4PopoverPickerOption(value: .pureIndentedOutline, title: "缩进大纲")
                    ],
                    palette: p
                )
            }
            mnOptionCheckRow(title: "包含摘录正文", isOn: $markdownOptions.includeExcerpts, palette: p)
            mnOptionCheckRow(title: "包含评论与评论图片", isOn: $markdownOptions.includeComments, palette: p)
            mnOptionCheckRow(title: "包含摘录截图", isOn: $markdownOptions.includeSnapshots, palette: p)
            mnOptionCheckRow(title: "包含来源页码与链接", isOn: $markdownOptions.includePageCitations, palette: p)
            mnOptionCheckRow(title: "包含标签", isOn: $markdownOptions.includeTags, palette: p)
            mnOptionCheckRow(title: "包含摘录颜色", isOn: $markdownOptions.includeColorSwatches, palette: p)
            mnOptionCheckRow(title: "使用 Obsidian 双链", isOn: $markdownOptions.useObsidianWikilinks, palette: p)
        }
    }

    private func opmlOptionsPanel(palette p: MarginThemePalette) -> some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
            mnOptionCheckRow(title: "包含摘录正文", isOn: $opmlOptions.includeExcerptBodyInNote, palette: p)
            mnOptionCheckRow(title: "包含评论", isOn: $opmlOptions.includeCommentsInNote, palette: p)
            mnOptionCheckRow(title: "包含来源页码", isOn: $opmlOptions.includePageCitations, palette: p)
            mnOptionCheckRow(title: "包含摘录颜色与卡片属性", isOn: $opmlOptions.includeColorAndMetadataAttrs, palette: p)
        }
    }

    private func imageOptionsPanel(palette p: MarginThemePalette) -> some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
            mnOptionCheckRow(title: "包含点阵背景", isOn: $imageIncludeGrid, palette: p)
            mnOptionCheckRow(title: "自动排开重叠卡片", isOn: $imageAutoLayout, palette: p)
        }
    }

    @ViewBuilder
    private func pdfOptionsPanel(palette p: MarginThemePalette) -> some View {
        let documents = pdfDocuments
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
            if documents.count > 1 || (effectivePDFDocument == nil && !documents.isEmpty) {
                HStack(spacing: MarginTokens.Spacing.sm) {
                    Text("文档")
                        .font(MarginTokens.Typography.subbarTitle)
                        .foregroundStyle(p.secondaryText.color)
                    let docOptions: [MN4PopoverPickerOption<String>] = {
                        var list: [MN4PopoverPickerOption<String>] = []
                        if effectivePDFDocument == nil {
                            list.append(MN4PopoverPickerOption(value: "", title: "请选择 PDF 文档", isDisabled: true))
                        }
                        list.append(contentsOf: documents.map { MN4PopoverPickerOption(value: $0.id, title: $0.title) })
                        return list
                    }()
                    MN4CustomPopoverPicker(
                        selection: Binding(
                            get: { effectivePDFDocument?.id ?? "" },
                            set: { id in
                                guard !id.isEmpty else { return }
                                pdfSelectedDocumentID = id
                                pdfCustomPageRange = ""
                                pdfAnnotatedPagesOnly = false
                                lastReport = nil
                                errorMessage = nil
                            }
                        ),
                        options: docOptions,
                        palette: p
                    )
                }
            }

            HStack(spacing: MarginTokens.Spacing.sm) {
                Text("PDF 内容")
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(p.secondaryText.color)
                MN4CustomPopoverPicker(
                    selection: $pdfOutputMode,
                    options: AnnotatedPDFExportOptions.OutputMode.allCases.map {
                        MN4PopoverPickerOption(value: $0, title: $0.displayName)
                    },
                    palette: p
                )
            }
            .onChange(of: pdfOutputMode) { _, _ in
                lastReport = nil
                errorMessage = nil
            }

            Text(pdfOutputDescription)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(p.secondaryText.color)

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                mnOptionCheckRow(title: "导出右侧页边", isOn: $pdfIncludeMarginColumn, palette: p)
                mnOptionCheckRow(title: "包含摘录与卡片", isOn: $pdfIncludeExcerpts, palette: p)
                mnOptionCheckRow(title: "包含页面批注", isOn: $pdfIncludeHandwriting, palette: p)
                mnOptionCheckRow(title: "包含评论", isOn: $pdfIncludeComments, palette: p)
                Text("评论随所选的摘录与批注导出。")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(p.secondaryText.color)
            }
            .disabled(pdfOutputMode == .source)
            .opacity(pdfOutputMode == .source ? 0.5 : 1)

            mnOptionCheckRow(
                title: "仅导出有摘录或批注的页面",
                isOn: $pdfAnnotatedPagesOnly,
                palette: p
            )
            .onChange(of: pdfAnnotatedPagesOnly) { _, enabled in
                if enabled { pdfCustomPageRange = "" }
            }

            HStack(spacing: MarginTokens.Spacing.sm) {
                Text("页码范围")
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(p.secondaryText.color)
                TextField("全部页面，或 1-5, 8, 12-15", text: $pdfCustomPageRange)
                    .textFieldStyle(.roundedBorder)
                    .font(MarginTokens.Typography.cardBody)
                    .onChange(of: pdfCustomPageRange) { _, range in
                        if !range.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            pdfAnnotatedPagesOnly = false
                        }
                        errorMessage = nil
                    }
            }

            HStack(spacing: MarginTokens.Spacing.sm) {
                Button("选择导出页面…") {
                    isPageSelectionPresented = true
                }
                .disabled(effectivePDFDocument == nil)
                Spacer(minLength: 0)
                if !pdfCustomPageRange.isEmpty || pdfAnnotatedPagesOnly {
                    Button("全部页面") {
                        pdfCustomPageRange = ""
                        pdfAnnotatedPagesOnly = false
                    }
                }
            }
            .font(MarginTokens.Typography.caption)
        }
    }

    private var pdfOutputDescription: String {
        switch pdfOutputMode {
        case .flattened:
            return "将摘录与手写批注压平到页面，适合阅读与打印。"
        case .editableAnnotations:
            return "保留可编辑的 PDF 高亮、墨迹与批注对象。"
        case .source:
            return "导出原始 PDF 页面内容。"
        }
    }

    private func ankiDeckPickerPopover(
        studySetDecks: [String],
        palette p: MarginThemePalette
    ) -> some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
            deckPopoverRow(title: "全部复习卡片组", selected: ankiSelectedDeckName.isEmpty, palette: p) {
                ankiSelectedDeckName = ""
                isDeckPickerPresented = false
            }
            Rectangle()
                .fill(p.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
                .padding(.vertical, 2)
            ForEach(studySetDecks, id: \.self) { deck in
                deckPopoverRow(title: deck, selected: ankiSelectedDeckName == deck, palette: p) {
                    ankiSelectedDeckName = deck
                    isDeckPickerPresented = false
                }
            }
        }
        .padding(MarginTokens.Spacing.sm)
        .frame(minWidth: 180)
        .background(p.floatingBarBackground.color)
        .preferredColorScheme(p.isDark ? .dark : .light)
    }

    private func deckPopoverRow(
        title: String,
        selected: Bool,
        palette: MarginThemePalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                Text(title)
                    .font(MarginTokens.Typography.toolbarItem(selected: selected))
                    .foregroundStyle(selected ? palette.accent.color : palette.primaryText.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if selected {
                    MarginMN4Icon(.checkmark, size: 11)
                        .foregroundStyle(palette.accent.color)
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .padding(.vertical, MarginTokens.Spacing.xxs + 1)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                    .fill(selected ? palette.selectionFill.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func exportFormatTileOptionView(
        _ option: ExportSheetFormatTileOption,
        palette p: MarginThemePalette,
        accent: Color
    ) -> some View {
        switch option {
        case .standard(let fmt):
            return AnyView(exportFormatTile(fmt, palette: p, accent: accent))
        case .openPackageOPKG:
            let isSelected = (selectedFormat == .anki && ankiExportAsOPKG)
            return AnyView(
                Button {
                    selectedFormat = .anki
                    ankiExportAsOPKG = true
                    errorMessage = nil
                    lastReport = nil
                } label: {
                    HStack(spacing: MarginTokens.Spacing.sm) {
                        MarginMN4Icon(.exportShare, size: 14)
                            .foregroundStyle(isSelected ? accent : p.secondaryText.color)
                            .frame(width: 18, height: 18)

                        Text("开放学习包 (.opkg)")
                            .font(MarginTokens.Typography.toolbarItem(selected: isSelected))
                            .foregroundStyle(p.primaryText.color)
                            .lineLimit(1)

                        Spacer(minLength: 0)

                        if isSelected {
                            MarginMN4Icon(.checkmark, size: 11.5)
                                .foregroundStyle(accent)
                        }
                    }
                    .padding(.horizontal, MarginTokens.Spacing.md)
                    .padding(.vertical, MarginTokens.Spacing.sm)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .fill(isSelected ? p.selectionFill.color : p.subtleSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .stroke(
                                isSelected ? accent : p.cardBorder.color,
                                lineWidth: isSelected ? MarginTokens.Stroke.card : MarginTokens.Stroke.hairline
                            )
                    )
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.985))
                .accessibilityIdentifier("export.format.opkg")
            )
        }
    }

    private func exportFormatTile(
        _ fmt: ExportFormatKind,
        palette p: MarginThemePalette,
        accent: Color
    ) -> some View {
        let isSelected = (selectedFormat == fmt) && !(fmt == .anki && ankiExportAsOPKG)
        return Button {
            selectedFormat = fmt
            if fmt == .anki {
                ankiExportAsOPKG = false
            }
            errorMessage = nil
            lastReport = nil
        } label: {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(ExportCoordinator.mn4IconKind(for: fmt), size: 14)
                    .foregroundStyle(isSelected ? accent : p.secondaryText.color)
                    .frame(width: 18, height: 18)

                Text(ExportCoordinator.displayTitle(for: fmt))
                    .font(MarginTokens.Typography.toolbarItem(selected: isSelected))
                    .foregroundStyle(p.primaryText.color)
                    .lineLimit(1)

                Spacer(minLength: 0)

                if isSelected {
                    MarginMN4Icon(.checkmark, size: 11.5)
                        .foregroundStyle(accent)
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .padding(.vertical, MarginTokens.Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(isSelected ? p.selectionFill.color : p.subtleSurface.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .stroke(
                        isSelected ? accent : p.cardBorder.color,
                        lineWidth: isSelected ? MarginTokens.Stroke.card : MarginTokens.Stroke.hairline
                    )
            )
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.985))
    }

    private func mnOptionCheckRow(title: String, isOn: Binding<Bool>, palette: MarginThemePalette) -> some View {
        let uncheckedStroke = palette.mutedText.withOpacity(palette.isDark ? 0.62 : 0.45).color
        return Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: MarginTokens.Spacing.sm) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isOn.wrappedValue ? palette.accent.color : palette.windowBackground.color)
                        .frame(width: 15, height: 15)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .stroke(
                            isOn.wrappedValue ? palette.accent.color : uncheckedStroke,
                            lineWidth: isOn.wrappedValue ? MarginTokens.Stroke.subtle : 1.0
                        )
                        .frame(width: 15, height: 15)
                    if isOn.wrappedValue {
                        MarginMN4Icon(.checkmark, size: 9.5, lineWidth: 1.5)
                            .foregroundStyle(palette.onAccentForeground.color)
                    }
                }
                Text(title)
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.primaryText.color)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.99))
        .accessibilityLabel(title)
        .accessibilityValue(isOn.wrappedValue ? "已选择" : "未选择")
    }

    private func runExportDialog() {
        guard ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] != "1", !isBusy else { return }
        if let reason = exportBlockReason {
            errorMessage = reason
            return
        }
        guard let targetID = exportTargetID else { return }

        // Capture workspace values before the save panel or background work can change focus.
        let format = selectedFormat
        let database = store.database
        let exportAsOPKG = format == .anki && ankiExportAsOPKG
        var req = ExportRequestOptions(
            documentID: format == .annotatedPDF ? effectivePDFDocument?.id : nil,
            themePreset: store.theme,
            markdownOptions: markdownOptions,
            opmlOptions: opmlOptions
        )
        if supportsNodeScope {
            switch exportScope {
            case .all:
                break
            case .focusedBranch:
                req.rootNodeID = availableFocusRootID
            case .selectedCards:
                req.selectedNodeIDs = availableSelectedNodeIDs
            }
        }
        req.pdfOptions.outputMode = pdfOutputMode
        req.pdfOptions.includeMarginColumn = pdfIncludeMarginColumn && pdfOutputMode != .source
        req.pdfOptions.includeExcerpts = pdfIncludeExcerpts && pdfOutputMode != .source
        req.pdfOptions.includePageAnnotations = pdfIncludeHandwriting && pdfOutputMode != .source
        req.pdfOptions.includePopupNotes = pdfIncludeComments && pdfOutputMode != .source
        let trimmedRange = pdfCustomPageRange.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRange.isEmpty {
            req.pdfOptions.pageSelection = .pageRangeExpression(trimmedRange)
        } else if pdfAnnotatedPagesOnly {
            req.pdfOptions.pageSelection = .annotatedPagesOnly
        }
        let trimmedAnkiDeck = ankiSelectedDeckName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAnkiDeck.isEmpty {
            req.ankiOptions.deckName = trimmedAnkiDeck
            req.ankiOptions.filterDeckName = trimmedAnkiDeck
        }
        req.ankiOptions.includeSchedulingProgress = ankiIncludeProgress
        req.ankiOptions.includeReviewHistory = ankiIncludeProgress
        req.ankiOptions.includeMediaImages = ankiIncludeMedia
        req.ankiOptions.includeSourceCitationFooter = ankiIncludeSourceCitation
        req.imageOptions.scaleFactor = CGFloat(pngScaleFactor)
        req.imageOptions.showDotGrid = imageIncludeGrid
        req.imageOptions.autoRelayoutIfOverlapping = imageAutoLayout
        req.packageOptions.includeSourceDocuments = pkgIncludeSourcePDFs
        let options = req

        let savePanel = NSSavePanel()
        let ext = exportAsOPKG ? "opkg" : ExportCoordinator.defaultExtension(for: format)
        let outputTitle = format == .annotatedPDF ? (effectivePDFDocument?.title ?? exportTargetTitle) : exportTargetTitle
        let safeTitle = outputTitle.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        savePanel.nameFieldStringValue = "\(safeTitle).\(ext)"
        savePanel.canCreateDirectories = true
        savePanel.isExtensionHidden = false
        if let contentType = UTType(filenameExtension: ext) {
            savePanel.allowedContentTypes = [contentType]
        }
        guard savePanel.runModal() == .OK, let destinationURL = savePanel.url else { return }

        let operationID = UUID()
        exportOperationID = operationID
        isExporting = true
        isCancellingExport = false
        // PDF export stages its output and checks cancellation between pages and cards.
        // Other exporters keep their existing finish-before-publish contract.
        exportCanCancel = format == .annotatedPDF
        errorMessage = nil
        lastReport = nil
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            if exportAsOPKG {
                return try ExportCoordinator.exportOPKG(
                    studySetID: targetID,
                    destinationURL: destinationURL,
                    database: database,
                    options: options
                )
            }
            return try ExportCoordinator.exportWithReport(
                format: format,
                studySetID: targetID,
                destinationURL: destinationURL,
                database: database,
                options: options
            )
        }
        exportWorker = worker
        Task { @MainActor in
            defer {
                if exportOperationID == operationID {
                    exportWorker = nil
                    exportOperationID = nil
                    isExporting = false
                    isCancellingExport = false
                    exportCanCancel = false
                }
            }
            do {
                let report = try await worker.value
                guard exportOperationID == operationID else { return }
                if exportTargetID == targetID { lastReport = report }
                store.showToast(report.detailMessage)
            } catch is CancellationError {
                guard exportOperationID == operationID else { return }
                store.showToast("已取消导出")
            } catch {
                guard exportOperationID == operationID else { return }
                if exportTargetID == targetID {
                    errorMessage = error.localizedDescription
                } else {
                    store.showToast("导出失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func cancelExport() {
        guard isExporting, exportCanCancel, !isCancellingExport else { return }
        isCancellingExport = true
        exportWorker?.cancel()
    }

    private func runImportDialog() {
        guard ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] != "1", !isBusy else { return }
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = true
        openPanel.allowsMultipleSelection = false
        guard openPanel.runModal() == .OK, let srcURL = openPanel.url else { return }

        let database = store.database
        let startingRoute = store.activeRoute
        isImporting = true
        errorMessage = nil
        lastReport = nil
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let imported = try ExportCoordinator.importNotebookPackage(from: srcURL, database: database)
                    let paths: [String]
                    switch imported {
                    case .study(let study):
                        paths = study.documentIDs.compactMap { database.getDocument(id: $0)?.filePath }
                            + database.listExcerpts(studySetID: study.id).compactMap(\.imagePath)
                    case .document(let document):
                        paths = [document.filePath] + database.listDocumentExcerpts(documentID: document.id).compactMap(\.imagePath)
                    }
                    return (notebook: imported, previewPaths: Set(paths.filter { !$0.isEmpty }))
                }.value
                let imported = result.notebook
                // A restored package can replace a source while retaining its path.
                // Bulk restores clear the bounded cache once instead of rescanning it per asset.
                if result.previewPaths.count > 64 {
                    ReaderPageThumbnailCache.shared.purge()
                } else {
                    for path in result.previewPaths {
                        ReaderPageThumbnailCache.shared.invalidate(filePath: path)
                    }
                }
                let shouldOpen = isSheetVisible && store.activeRoute == startingRoute
                store.reloadAll()
                if shouldOpen { imported.open(in: store) }
                store.showToast("已导入：\(imported.title)")
                if shouldOpen { onDismiss?() }
            } catch {
                if isSheetVisible {
                    errorMessage = error.localizedDescription
                } else {
                    store.showToast("导入失败：\(error.localizedDescription)")
                }
            }
        }
    }
}
