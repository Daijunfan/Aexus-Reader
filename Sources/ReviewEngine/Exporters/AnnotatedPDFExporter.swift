import Foundation
import AppKit
import PDFKit
import CoreGraphics
import CoreText
import ImageIO
import MarginCore
import MindMapEngine
import ReaderEngine

// MARK: - Native PDFKit + CoreGraphics Annotated PDF Exporter (`AnnotatedPDFExporter`)
// V4 1:1 MarginNote 4 visual fidelity (`01_ANTI_KNOCKOFF_LEDGER.md` & `00_PHASE0_TOKENS_FROZEN.md`):
// 1. Standard Portable PDF Annotations (`PDFAnnotation` highlight, square, circle, line, ink, popup note)
//    natively viewable/editable in macOS Preview.app & Adobe Acrobat.
// 2. Signature MarginNote "Expanded Right Margin Column" vector layout (`includeMarginColumn = true`),
//    rendering 1:1 V4 dual-band composite cards & untitled pastel excerpt cards (`6.5pt` radius, `1.0pt` swatch border,
//    `0.75pt` `palette.dashedSeparator` intra-card note rules, plain `#标签`, LaTeX formula rendering,
//    zero fake `4.5pt` stripes, zero emojis, zero hardcoded colors, zero force-unwraps).

public struct AnnotatedPDFExportOptions: Sendable, Equatable {
    public enum OutputMode: String, CaseIterable, Sendable {
        case flattened
        case editableAnnotations = "editable"
        case source

        public var displayName: String {
            switch self {
            case .flattened: return "压平 PDF（含笔记）"
            case .editableAnnotations: return "可编辑批注 PDF"
            case .source: return "源 PDF（不含阅读笔记）"
            }
        }
    }

    public enum PageSelection: Sendable, Equatable {
        case allPages
        case annotatedPagesOnly
        case pageRangeExpression(String) // 1-based e.g. "1-3, 8, 12-15"
    }

    public var pageSelection: PageSelection
    public var includeMarginColumn: Bool
    public var marginColumnWidth: CGFloat
    public var includeExcerpts: Bool
    public var includePageAnnotations: Bool
    public var includePopupNotes: Bool
    public var normalizedOriginIsTopLeft: Bool
    public var themePreset: ThemePreset
    public var outputMode: OutputMode
    public var extendedNotePlacement: PDFExtendedNotePlacement = .init()

    public init(
        pageSelection: PageSelection = .allPages,
        includeMarginColumn: Bool = true,
        marginColumnWidth: CGFloat = 260,
        includeExcerpts: Bool = true,
        includePageAnnotations: Bool = true,
        includePopupNotes: Bool = true,
        normalizedOriginIsTopLeft: Bool = false,
        themePreset: ThemePreset = .lightWhite,
        outputMode: OutputMode = .flattened
    ) {
        self.pageSelection = pageSelection
        self.includeMarginColumn = includeMarginColumn
        self.marginColumnWidth = max(180, marginColumnWidth)
        self.includeExcerpts = includeExcerpts
        self.includePageAnnotations = includePageAnnotations
        self.includePopupNotes = includePopupNotes
        self.normalizedOriginIsTopLeft = normalizedOriginIsTopLeft
        self.themePreset = themePreset
        self.outputMode = outputMode
    }
}

public struct AnnotatedPDFExportSummary: Codable, Sendable, Equatable {
    public let outputPath: String
    public let sourceDocumentTitle: String
    public let exportedPageCount: Int
    public let bakedExcerptCount: Int
    public let bakedStrokeCount: Int
    public let includedMarginColumn: Bool
    public let byteSize: Int64

    public init(
        outputPath: String,
        sourceDocumentTitle: String,
        exportedPageCount: Int,
        bakedExcerptCount: Int,
        bakedStrokeCount: Int,
        includedMarginColumn: Bool,
        byteSize: Int64
    ) {
        self.outputPath = outputPath
        self.sourceDocumentTitle = sourceDocumentTitle
        self.exportedPageCount = exportedPageCount
        self.bakedExcerptCount = bakedExcerptCount
        self.bakedStrokeCount = bakedStrokeCount
        self.includedMarginColumn = includedMarginColumn
        self.byteSize = byteSize
    }
}

public enum AnnotatedPDFExportError: LocalizedError, Sendable {
    case sourceDocumentMissing(String)
    case invalidPDFSource(String)
    case contextCreationFailed(String)
    case writeFailed(String)
    case invalidPageRange(String)
    case noPagesSelected
    case unreadablePage(Int)
    case sourceDestinationCollision(String)

    public var errorDescription: String? {
        switch self {
        case .sourceDocumentMissing(let path): return "Source PDF file does not exist: \(path)"
        case .invalidPDFSource(let path): return "Cannot open source document as PDF: \(path)"
        case .contextCreationFailed(let path): return "Cannot create CoreGraphics PDF context at: \(path)"
        case .writeFailed(let path): return "Failed writing annotated PDF to: \(path)"
        case .invalidPageRange(let expression): return "页码范围无效：\(expression)。请输入有效页码或递增范围，如 1,3,5-6。"
        case .noPagesSelected: return "没有符合条件的文档页，请调整导出范围。"
        case .unreadablePage(let page): return "无法读取第 \(page) 页，导出已停止。"
        case .sourceDestinationCollision(let path):
            return "导出位置与源文档相同：\(path)。请选择其他文件名或文件夹。"
        }
    }
}

public enum AnnotatedPDFExporter {

    private enum MarginCardBlock {
        case text(NSAttributedString, isTitle: Bool)
        case image(path: String, size: CGSize)
        case raster(CGImage, size: CGSize)
        case drawing(strokes: [[CodablePoint]], sourceSize: CGSize, size: CGSize)
    }

    private enum MarginCardFragmentContent {
        case text(CTFrame, frameHeight: CGFloat)
        case image(path: String, size: CGSize, topOffset: CGFloat)
        case raster(CGImage, size: CGSize, topOffset: CGFloat)
        case drawing(strokes: [[CodablePoint]], sourceSize: CGSize, size: CGSize, topOffset: CGFloat)
    }

    private struct MarginCardFragmentElement {
        let content: MarginCardFragmentContent
        let top: CGFloat
        let height: CGFloat
        let isTitle: Bool
    }

    private struct MarginCardFragment {
        let elements: [MarginCardFragmentElement]
        let height: CGFloat
        let isContinuation: Bool
    }

    private struct PreparedMarginExcerpt {
        let excerpt: Excerpt
        let linkedNode: MindMapNode?
        let rects: [CGRect]
    }

    private struct PlacedMarginCard {
        let excerptIndex: Int
        let fragment: MarginCardFragment
        let rect: CGRect
    }

    private struct MarginImageDecodeCache {
        var path: String?
        var displayedSize: CGSize = .zero
        var image: CGImage?
    }

    @discardableResult
    public static func exportAnnotatedPDF(
        document: MarginDocument,
        excerpts: [Excerpt],
        annotations: [PageAnnotation],
        nodes: [MindMapNode] = [],
        extendedNotes: [PDFExtendedNote] = [],
        to destinationURL: URL,
        options: AnnotatedPDFExportOptions = .init()
    ) throws -> AnnotatedPDFExportSummary {
        try Task.checkCancellation()
        let sourcePath = (document.filePath as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: sourcePath) else {
            throw AnnotatedPDFExportError.sourceDocumentMissing(sourcePath)
        }
        let sourceURL = URL(fileURLWithPath: sourcePath).standardizedFileURL.resolvingSymlinksInPath()
        let paperNotes = extendedNotes.filter { $0.documentID == document.id }
        let notesByPage = Dictionary(grouping: paperNotes, by: \.pageIndex)
        try validateExportDestination(destinationURL, protecting: [sourcePath] + paperNotes.flatMap { $0.blocks.compactMap(\.imagePath) })
        guard let srcPDF = PDFDocument(url: sourceURL), srcPDF.pageCount > 0, !srcPDF.isLocked else {
            throw AnnotatedPDFExportError.invalidPDFSource(sourcePath)
        }

        // Page scope is independent of which annotation layers are rendered.
        let allDocumentExcerpts = excerpts.filter { $0.documentID == document.id }
        let allDocumentAnnotations = annotations.filter { $0.documentID == document.id }
        let docExcerpts = options.includeExcerpts ? allDocumentExcerpts : []
        let docAnnotations = options.includePageAnnotations ? allDocumentAnnotations : []
        let nodeByID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var nodeByExcerptID: [String: MindMapNode] = [:]
        for n in nodes {
            if let eid = n.excerptID { nodeByExcerptID[eid] = n }
            for mid in n.mergedExcerptIDs { nodeByExcerptID[mid] = n }
        }

        let excerptsByPage = Dictionary(grouping: docExcerpts, by: \.pageIndex)
        let annotationsByPage = Dictionary(grouping: docAnnotations, by: \.pageIndex)

        let selectedPages = resolvePageIndices(
            totalPageCount: srcPDF.pageCount,
            selection: options.pageSelection,
            excerptsByPage: Dictionary(grouping: allDocumentExcerpts, by: \.pageIndex),
            annotationsByPage: Dictionary(grouping: allDocumentAnnotations, by: \.pageIndex),
            extendedNotePages: Set(notesByPage.keys)
        )
        guard !selectedPages.isEmpty else {
            if case .pageRangeExpression(let expression) = options.pageSelection {
                throw AnnotatedPDFExportError.invalidPageRange(expression)
            }
            throw AnnotatedPDFExportError.noPagesSelected
        }

        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let stagingURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".aexus-pdf-export-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: stagingURL) }
        try Task.checkCancellation()

        let summary: AnnotatedPDFExportSummary
        if options.outputMode == .source {
            summary = try exportSourcePDF(
                document: document, sourcePath: sourcePath, srcPDF: srcPDF,
                pageIndices: selectedPages, to: stagingURL
            )
        } else if options.includeMarginColumn {
            summary = try exportWithExpandedMarginColumn(
                document: document, srcPDF: srcPDF, pageIndices: selectedPages,
                excerptsByPage: excerptsByPage, annotationsByPage: annotationsByPage, extendedNotesByPage: notesByPage,
                nodeByID: nodeByID, nodeByExcerptID: nodeByExcerptID,
                to: stagingURL, options: options
            )
        } else {
            summary = try exportStandardEmbeddedPDFAnnotations(
                document: document, srcPDF: srcPDF, pageIndices: selectedPages,
                excerptsByPage: excerptsByPage, annotationsByPage: annotationsByPage, extendedNotesByPage: notesByPage,
                nodeByID: nodeByID, nodeByExcerptID: nodeByExcerptID,
                to: stagingURL, options: options
            )
        }

        // The destination is published once, only after every page and annotation
        // finished successfully. Cancellation or failure leaves the previous export intact.
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: stagingURL)
        } else {
            try FileManager.default.moveItem(at: stagingURL, to: destinationURL)
        }
        return AnnotatedPDFExportSummary(
            outputPath: destinationURL.path,
            sourceDocumentTitle: summary.sourceDocumentTitle,
            exportedPageCount: summary.exportedPageCount,
            bakedExcerptCount: summary.bakedExcerptCount,
            bakedStrokeCount: summary.bakedStrokeCount,
            includedMarginColumn: summary.includedMarginColumn,
            byteSize: summary.byteSize
        )
    }

    static func validateExportDestination(_ destination: URL, protecting paths: [String]) throws {
        let output = destination.standardizedFileURL.resolvingSymlinksInPath()
        let outputID = (try? output.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
        for path in Set(paths) {
            let source = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            if source == output { throw AnnotatedPDFExportError.sourceDestinationCollision(path) }
            if let outputID, let sourceID = (try? source.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier,
               outputID.isEqual(sourceID) { throw AnnotatedPDFExportError.sourceDestinationCollision(path) }
        }
    }

    // MARK: - Source PDF

    private static func exportSourcePDF(
        document: MarginDocument,
        sourcePath: String,
        srcPDF: PDFDocument,
        pageIndices: [Int],
        to destinationURL: URL
    ) throws -> AnnotatedPDFExportSummary {
        let data: Data
        if pageIndices == Array(0..<srcPDF.pageCount) {
            // Preserve original outlines, links, forms and document attributes.
            data = try Data(contentsOf: URL(fileURLWithPath: sourcePath), options: .mappedIfSafe)
        } else {
            let output = PDFDocument()
            output.documentAttributes = srcPDF.documentAttributes
            for pageIndex in pageIndices {
                try Task.checkCancellation()
                guard let original = srcPDF.page(at: pageIndex),
                      let copy = original.copy() as? PDFPage else {
                    throw AnnotatedPDFExportError.unreadablePage(pageIndex + 1)
                }
                output.insert(copy, at: output.pageCount)
            }
            guard let representation = output.dataRepresentation() else {
                throw AnnotatedPDFExportError.writeFailed(destinationURL.path)
            }
            data = representation
        }
        try Task.checkCancellation()
        try data.write(to: destinationURL, options: .atomic)
        return AnnotatedPDFExportSummary(
            outputPath: destinationURL.path,
            sourceDocumentTitle: document.title,
            exportedPageCount: pageIndices.count,
            bakedExcerptCount: 0,
            bakedStrokeCount: 0,
            includedMarginColumn: false,
            byteSize: Int64(data.count)
        )
    }

    // MARK: - Standard PDF, flattened or with editable annotations

    private static func exportStandardEmbeddedPDFAnnotations(
        document: MarginDocument,
        srcPDF: PDFDocument,
        pageIndices: [Int],
        excerptsByPage: [Int: [Excerpt]],
        annotationsByPage: [Int: [PageAnnotation]],
        extendedNotesByPage: [Int: [PDFExtendedNote]],
        nodeByID: [String: MindMapNode],
        nodeByExcerptID: [String: MindMapNode],
        to destinationURL: URL,
        options: AnnotatedPDFExportOptions
    ) throws -> AnnotatedPDFExportSummary {
        let outPDF = PDFDocument()
        outPDF.documentAttributes = srcPDF.documentAttributes
        var bakedExcerptCount = 0
        var bakedStrokeCount = 0

        for (outIndex, srcPageIdx) in pageIndices.enumerated() {
            try Task.checkCancellation()
            guard let originalPage = srcPDF.page(at: srcPageIdx),
                  let page = originalPage.copy() as? PDFPage else {
                throw AnnotatedPDFExportError.unreadablePage(srcPageIdx + 1)
            }
            let counts = try applyStandardAnnotations(to: page, pageExcerpts: excerptsByPage[srcPageIdx] ?? [],
                                                      pageAnns: annotationsByPage[srcPageIdx] ?? [],
                                                      nodeByID: nodeByID, nodeByExcerptID: nodeByExcerptID, options: options)
            bakedExcerptCount += counts.excerpts
            bakedStrokeCount += counts.strokes
            let notes = extendedNotesByPage[srcPageIdx] ?? []
            if options.extendedNotePlacement.opensMargin || !notes.isEmpty {
                let composed = extendedPage(page, index: srcPageIdx, notes: notes, placement: options.extendedNotePlacement)
                outPDF.insert(try composed.makePDFPage(from: page, editable: options.outputMode == .editableAnnotations), at: outIndex)
            } else {
                outPDF.insert(page, at: outIndex)
            }
        }

        try Task.checkCancellation()
        let writeOptions: [PDFDocumentWriteOption: Any] = options.outputMode == .flattened
            ? [.burnInAnnotationsOption: true]
            : [:]
        guard outPDF.write(to: destinationURL, withOptions: writeOptions) else {
            throw AnnotatedPDFExportError.writeFailed(destinationURL.path)
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        return AnnotatedPDFExportSummary(
            outputPath: destinationURL.path,
            sourceDocumentTitle: document.title,
            exportedPageCount: outPDF.pageCount,
            bakedExcerptCount: bakedExcerptCount,
            bakedStrokeCount: bakedStrokeCount,
            includedMarginColumn: false,
            byteSize: size
        )
    }

    private static func extendedPage(_ page: PDFPage, index: Int, notes: [PDFExtendedNote], placement: PDFExtendedNotePlacement) -> ExtendedPDFExportPage {
        // The regular annotation exporter keeps every source page. Fold-scoped
        // exports feed their saved folds into this same page plan separately.
        let layout = PDFExtendedPagePlan(page: page, pageIndex: index, folds: PDFReadingFoldLayout(folds: [], pageCount: index + 1),
                                         notes: notes, placement: placement)
        return ExtendedPDFExportPage(plan: layout, page: page, notes: notes)
    }

    static func applyStandardAnnotations(
        to page: PDFPage, pageExcerpts: [Excerpt], pageAnns: [PageAnnotation],
        nodeByID: [String: MindMapNode], nodeByExcerptID: [String: MindMapNode],
        options: AnnotatedPDFExportOptions
    ) throws -> (excerpts: Int, strokes: Int) {
        var bakedExcerptCount = 0
        var bakedStrokeCount = 0
        let pageBounds = page.bounds(for: .mediaBox)

        for ex in pageExcerpts {
            try Task.checkCancellation()
            let swatch = MarginTokens.swatch(ex.colorIndex)
            let linkedNode = ex.linkedNodeID.flatMap { nodeByID[$0] } ?? nodeByExcerptID[ex.id]
            let resolvedRects = resolveExcerptPDFRects(
                excerpt: ex,
                linkedNode: linkedNode,
                page: page,
                pageBounds: pageBounds,
                topLeftNormalized: options.normalizedOriginIsTopLeft
            )

            for (rIdx, rect) in resolvedRects.enumerated() {
                if ex.kind == .rectImage || ex.kind == .lassoImage {
                    let boxAnn = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
                    boxAnn.color = swatch.cardHeader.withOpacity(0.84).nsColor
                    boxAnn.interiorColor = swatch.base.withOpacity(0.12).nsColor
                    let border = PDFBorder()
                    border.lineWidth = MarginTokens.Stroke.card
                    border.style = .dashed
                    boxAnn.border = border
                    page.addAnnotation(boxAnn)
                } else {
                    let hlAnn = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
                    hlAnn.color = swatch.pdfHighlightColor
                    page.addAnnotation(hlAnn)
                }

                if options.includePopupNotes && rIdx == 0 {
                    let noteText = composeNotePopupString(excerpt: ex, linkedNode: linkedNode)
                    if !noteText.isEmpty {
                        let iconBounds = CGRect(
                            x: min(pageBounds.maxX - 22, rect.maxX + 3),
                            y: min(pageBounds.maxY - 22, max(pageBounds.minY + 4, rect.maxY - 18)),
                            width: 16,
                            height: 16
                        )
                        let textAnn = PDFAnnotation(bounds: iconBounds, forType: .text, withProperties: nil)
                        textAnn.color = swatch.cardHeader.nsColor
                        textAnn.contents = noteText
                        textAnn.userName = "Aexus MarginReader"
                        textAnn.modificationDate = ex.updatedAt
                        page.addAnnotation(textAnn)
                    }
                }
            }
            bakedExcerptCount += 1
        }

        for ann in pageAnns {
            try Task.checkCancellation()
            let swatch = MarginTokens.swatch(ann.colorIndex)
            let strokeAlpha = min(1.0, max(0.08, ann.kind == .highlighterStroke ? min(0.38, ann.opacity) : ann.opacity))
            let strokeColor = swatch.base.withOpacity(strokeAlpha).nsColor

            switch ann.kind {
            case .inkPen, .highlighterStroke:
                let pts = ann.points.map {
                    resolvePoint($0, isNormalized: ann.rect.isNormalized, topLeftNormalized: options.normalizedOriginIsTopLeft, in: pageBounds)
                }
                guard !pts.isEmpty else { continue }
                if pts.count == 1 {
                    page.addAnnotation(singlePointInkAnnotation(at: pts[0], lineWidth: ann.lineWidth, color: strokeColor))
                    bakedStrokeCount += 1
                    continue
                }
                let bbox = boundingBox(of: pts).insetBy(dx: -max(4, ann.lineWidth * 2), dy: -max(4, ann.lineWidth * 2))
                let inkAnn = PDFAnnotation(bounds: bbox, forType: .ink, withProperties: nil)
                inkAnn.color = strokeColor
                let border = PDFBorder()
                border.lineWidth = CGFloat(max(1.0, ann.lineWidth))
                inkAnn.border = border

                let bezier = NSBezierPath()
                bezier.lineWidth = CGFloat(max(1.0, ann.lineWidth))
                bezier.lineCapStyle = .round
                bezier.lineJoinStyle = .round
                bezier.move(to: CGPoint(x: pts[0].x - bbox.minX, y: pts[0].y - bbox.minY))
                for p in pts.dropFirst() {
                    bezier.line(to: CGPoint(x: p.x - bbox.minX, y: p.y - bbox.minY))
                }
                inkAnn.add(bezier)
                page.addAnnotation(inkAnn)
                bakedStrokeCount += 1

            case .rect:
                let r = resolveCodableRect(ann.rect, topLeftNormalized: options.normalizedOriginIsTopLeft, in: pageBounds)
                guard r.width > 1 && r.height > 1 else { continue }
                let sq = PDFAnnotation(bounds: r, forType: .square, withProperties: nil)
                sq.color = strokeColor
                let border = PDFBorder()
                border.lineWidth = CGFloat(max(1.0, ann.lineWidth))
                sq.border = border
                page.addAnnotation(sq)
                bakedStrokeCount += 1

            case .textbox:
                let r = resolveCodableRect(ann.rect, topLeftNormalized: options.normalizedOriginIsTopLeft, in: pageBounds)
                guard r.width > 1 && r.height > 1 else { continue }
                let ft = PDFAnnotation(bounds: r, forType: .freeText, withProperties: nil)
                ft.contents = ann.textContent ?? "批注文本"
                ft.font = NSFont.systemFont(ofSize: 12)
                ft.fontColor = NSColor.labelColor.withAlphaComponent(ann.opacity)
                ft.color = NSColor.white.withAlphaComponent(0.92 * ann.opacity)
                page.addAnnotation(ft)
                bakedStrokeCount += 1

            case .ellipse:
                let r = resolveCodableRect(ann.rect, topLeftNormalized: options.normalizedOriginIsTopLeft, in: pageBounds)
                guard r.width > 1 && r.height > 1 else { continue }
                let circle = PDFAnnotation(bounds: r, forType: .circle, withProperties: nil)
                circle.color = strokeColor
                let border = PDFBorder()
                border.lineWidth = CGFloat(max(1.0, ann.lineWidth))
                circle.border = border
                page.addAnnotation(circle)
                bakedStrokeCount += 1

            case .line, .arrow:
                let pts = ann.points.map {
                    resolvePoint($0, isNormalized: ann.rect.isNormalized, topLeftNormalized: options.normalizedOriginIsTopLeft, in: pageBounds)
                }
                let pStart: CGPoint
                let pEnd: CGPoint
                if let firstPt = pts.first, let lastPt = pts.last, pts.count >= 2 {
                    pStart = firstPt
                    pEnd = lastPt
                } else {
                    let r = resolveCodableRect(ann.rect, topLeftNormalized: options.normalizedOriginIsTopLeft, in: pageBounds)
                    pStart = CGPoint(x: r.minX, y: r.minY)
                    pEnd = CGPoint(x: r.maxX, y: r.maxY)
                }
                let bbox = boundingBox(of: [pStart, pEnd]).insetBy(dx: -12, dy: -12)
                let lineAnn = PDFAnnotation(bounds: bbox, forType: .line, withProperties: nil)
                lineAnn.color = strokeColor
                let border = PDFBorder()
                border.lineWidth = CGFloat(max(1.2, ann.lineWidth))
                lineAnn.border = border
                lineAnn.startPoint = CGPoint(x: pStart.x - bbox.minX, y: pStart.y - bbox.minY)
                lineAnn.endPoint = CGPoint(x: pEnd.x - bbox.minX, y: pEnd.y - bbox.minY)
                lineAnn.startLineStyle = .none
                lineAnn.endLineStyle = (ann.kind == .arrow) ? .openArrow : .none
                page.addAnnotation(lineAnn)
                bakedStrokeCount += 1
            }
        }
        return (bakedExcerptCount, bakedStrokeCount)
    }

    // MARK: - Mode 2: Signature MarginNote Expanded Right-Margin Vector Layout

    private static func exportWithExpandedMarginColumn(
        document: MarginDocument,
        srcPDF: PDFDocument,
        pageIndices: [Int],
        excerptsByPage: [Int: [Excerpt]],
        annotationsByPage: [Int: [PageAnnotation]],
        extendedNotesByPage: [Int: [PDFExtendedNote]],
        nodeByID: [String: MindMapNode],
        nodeByExcerptID: [String: MindMapNode],
        to destinationURL: URL,
        options: AnnotatedPDFExportOptions
    ) throws -> AnnotatedPDFExportSummary {
        var defaultBox = CGRect(x: 0, y: 0, width: 855, height: 842)
        let metadata: [CFString: Any] = [
            kCGPDFContextTitle: document.title,
            kCGPDFContextCreator: "Aexus MarginReader"
        ]
        guard let pdfCtx = CGContext(destinationURL as CFURL, mediaBox: &defaultBox, metadata as CFDictionary) else {
            throw AnnotatedPDFExportError.contextCreationFailed(destinationURL.path)
        }
        var didCloseContext = false
        var isPageOpen = false
        defer {
            if isPageOpen { pdfCtx.endPDFPage() }
            if !didCloseContext { pdfCtx.closePDF() }
        }

        let palette = MarginTokens.palette(for: options.themePreset)
        let paperBase = MarginTokens.readerPaperBackground(for: options.themePreset)
        var bakedExcerptCount = 0
        var bakedStrokeCount = 0

        struct PendingPDFAnnotation {
            let outPageIndex: Int
            let rects: [CGRect]
            let colorIndex: Int
            let isImageBox: Bool
            let noteText: String
            let modifiedAt: Date
        }
        struct PendingStrokeAnnotation {
            let outPageIndex: Int
            let ann: PageAnnotation
            let origBounds: CGRect
            let pageTransform: CGAffineTransform
        }
        var pendingExcerpts: [PendingPDFAnnotation] = []
        var pendingStrokes: [PendingStrokeAnnotation] = []
        var paperAnnotations: [(page: Int, annotation: PDFAnnotation)] = []
        var writtenOutPageIndex = 0
        var imageCache = MarginImageDecodeCache()

        for srcPageIdx in pageIndices {
            try Task.checkCancellation()
            guard let original = srcPDF.page(at: srcPageIdx) else { throw AnnotatedPDFExportError.unreadablePage(srcPageIdx + 1) }
            let composition: ExtendedPDFExportPage?
            let page: PDFPage
            let notes = extendedNotesByPage[srcPageIdx] ?? []
            if options.extendedNotePlacement.opensMargin || !notes.isEmpty {
                guard let copy = original.copy() as? PDFPage else { throw AnnotatedPDFExportError.unreadablePage(srcPageIdx + 1) }
                let counts = try applyStandardAnnotations(to: copy, pageExcerpts: excerptsByPage[srcPageIdx] ?? [],
                                                          pageAnns: annotationsByPage[srcPageIdx] ?? [],
                                                          nodeByID: nodeByID, nodeByExcerptID: nodeByExcerptID, options: options)
                let output = extendedPage(original, index: srcPageIdx, notes: notes, placement: options.extendedNotePlacement)
                page = try output.makePDFPage(from: copy, editable: options.outputMode == .editableAnnotations)
                bakedStrokeCount += counts.strokes
                composition = output
            } else {
                page = original
                composition = nil
            }
            guard let cgPage = page.pageRef else { throw AnnotatedPDFExportError.unreadablePage(srcPageIdx + 1) }
            let origBounds = cgPage.getBoxRect(.mediaBox)
            let swapsAxes = abs(cgPage.rotationAngle) % 180 == 90
            let sourceRect = CGRect(
                x: 0, y: 0,
                width: swapsAxes ? origBounds.height : origBounds.width,
                height: swapsAxes ? origBounds.width : origBounds.height
            )
            guard sourceRect.width.isFinite, sourceRect.height.isFinite,
                  sourceRect.width > 0, sourceRect.height > 0,
                  options.marginColumnWidth.isFinite else {
                throw marginLayoutError("原文页面或页边笔记宽度无效。")
            }
            let pageTransform = cgPage.getDrawingTransform(
                .mediaBox, rect: sourceRect, rotate: 0, preserveAspectRatio: true
            )
            let marginW = max(180, options.marginColumnWidth)
            let totalRect = CGRect(
                x: 0, y: 0,
                width: sourceRect.width + marginW,
                height: max(144, sourceRect.height)
            )
            let cardX = sourceRect.maxX + 14
            let cardW = marginW - 28
            let columnTop = totalRect.height - 32
            let columnBottom: CGFloat = 16
            let maximumCardHeight = columnTop - columnBottom

            // Resolve source geometry once per excerpt; sorting never repeats PDF text search.
            var prepared: [PreparedMarginExcerpt] = []
            for excerpt in excerptsByPage[srcPageIdx] ?? [] {
                try Task.checkCancellation()
                let linkedNode = excerpt.linkedNodeID.flatMap { nodeByID[$0] } ?? nodeByExcerptID[excerpt.id]
                let sourceRects = resolveExcerptPDFRects(
                    excerpt: excerpt, linkedNode: linkedNode, page: original,
                    pageBounds: original.bounds(for: .mediaBox), topLeftNormalized: options.normalizedOriginIsTopLeft
                )
                let rects = sourceRects.flatMap { composition?.outputRects(for: $0) ?? [$0] }.map { $0.applying(pageTransform) }
                prepared.append(PreparedMarginExcerpt(excerpt: excerpt, linkedNode: linkedNode, rects: rects))
            }
            prepared.sort {
                let left = $0.rects.first?.maxY ?? sourceRect.height
                let right = $1.rects.first?.maxY ?? sourceRect.height
                return left == right ? $0.excerpt.id < $1.excerpt.id : left > right
            }

            var marginSheets: [[PlacedMarginCard]] = [[]]
            var currentTop = columnTop
            for (excerptIndex, item) in prepared.enumerated() {
                try Task.checkCancellation()
                let fragments = try buildMarginCardFragments(
                    excerpt: item.excerpt, linkedNode: item.linkedNode,
                    cardWidth: cardW, maximumHeight: maximumCardHeight,
                    includeComments: options.includePopupNotes, palette: palette
                )
                for fragment in fragments {
                    try Task.checkCancellation()
                    if currentTop - fragment.height < columnBottom {
                        marginSheets.append([])
                        currentTop = columnTop
                    }
                    var top = currentTop
                    if !fragment.isContinuation, marginSheets.count == 1,
                       let anchor = item.rects.first {
                        let preferredTop = min(currentTop, anchor.maxY + 8)
                        if preferredTop - fragment.height >= columnBottom { top = preferredTop }
                    }
                    let rect = CGRect(x: cardX, y: top - fragment.height, width: cardW, height: fragment.height)
                    marginSheets[marginSheets.count - 1].append(PlacedMarginCard(
                        excerptIndex: excerptIndex, fragment: fragment, rect: rect
                    ))
                    currentTop = rect.minY - 10
                }
            }

            let darkFilteredSource = palette.isDark
                ? renderDarkFilteredPDFPage(cgPage: cgPage, origBounds: origBounds, theme: options.themePreset)
                : nil
            for (sheetIndex, placements) in marginSheets.enumerated() {
                try Task.checkCancellation()
                let outPageIdx = writtenOutPageIndex
                writtenOutPageIndex += 1
                var mediaBoxVar = totalRect
                let mediaBoxData = Data(bytes: &mediaBoxVar, count: MemoryLayout<CGRect>.size) as CFData
                let pageInfo: [CFString: Any] = [kCGPDFContextMediaBox: mediaBoxData]
                pdfCtx.beginPDFPage(pageInfo as CFDictionary)
                isPageOpen = true

                pdfCtx.saveGState()
                pdfCtx.setFillColor(paperBase.cgColor)
                pdfCtx.fill(sourceRect)

                let marginRect = CGRect(x: sourceRect.maxX, y: 0, width: marginW, height: totalRect.height)
                pdfCtx.setFillColor(palette.mindMapBackground.cgColor)
                pdfCtx.fill(marginRect)

                pdfCtx.setStrokeColor(palette.divider.cgColor)
                pdfCtx.setLineWidth(MarginTokens.Stroke.hairline)
                pdfCtx.move(to: CGPoint(x: sourceRect.maxX, y: 0))
                pdfCtx.addLine(to: CGPoint(x: sourceRect.maxX, y: sourceRect.height))
                pdfCtx.strokePath()
                pdfCtx.restoreGState()

                if let darkFilteredPage = darkFilteredSource {
                    pdfCtx.saveGState()
                    pdfCtx.concatenate(pageTransform)
                    pdfCtx.draw(darkFilteredPage, in: origBounds)
                    pdfCtx.restoreGState()
                } else {
                    pdfCtx.saveGState()
                    if options.themePreset != .lightWhite {
                        pdfCtx.setBlendMode(.multiply)
                    }
                    pdfCtx.concatenate(pageTransform)
                    pdfCtx.drawPDFPage(cgPage)
                    pdfCtx.restoreGState()
                }

                // CGPDFPage draws the content stream, not its existing annotations.
                do {
                    pdfCtx.saveGState()
                    defer { pdfCtx.restoreGState() }
                    pdfCtx.concatenate(pageTransform)
                    for annotation in page.annotations where annotation.shouldDisplay {
                        try Task.checkCancellation()
                        if composition != nil, options.outputMode == .editableAnnotations || annotation.type == "Link" {
                            if let copy = annotation.copy() as? PDFAnnotation { paperAnnotations.append((outPageIdx, copy)) }
                        } else {
                            annotation.draw(with: .mediaBox, in: pdfCtx)
                        }
                    }
                }

                let pageAnns = composition == nil ? annotationsByPage[srcPageIdx] ?? [] : []
                for ann in pageAnns {
                    try Task.checkCancellation()
                    let swatch = MarginTokens.swatch(ann.colorIndex)
                    let alpha = min(1.0, max(0.08, ann.kind == .highlighterStroke ? min(0.38, ann.opacity) : ann.opacity))
                    let shapeBounds = resolveCodableRect(
                        ann.rect, topLeftNormalized: options.normalizedOriginIsTopLeft, in: origBounds
                    ).applying(pageTransform)
                    var points = ann.points.map {
                        resolvePoint(
                            $0, isNormalized: ann.rect.isNormalized,
                            topLeftNormalized: options.normalizedOriginIsTopLeft, in: origBounds
                        ).applying(pageTransform)
                    }
                    switch ann.kind {
                    case .inkPen, .highlighterStroke:
                        guard !points.isEmpty else { continue }
                    case .line, .arrow:
                        if points.count < 2 {
                            let rawRect = resolveCodableRect(
                                ann.rect, topLeftNormalized: options.normalizedOriginIsTopLeft, in: origBounds
                            )
                            points = [
                                CGPoint(x: rawRect.minX, y: rawRect.minY).applying(pageTransform),
                                CGPoint(x: rawRect.maxX, y: rawRect.maxY).applying(pageTransform)
                            ]
                        }
                    case .rect, .ellipse, .textbox:
                        guard shapeBounds.width > 1, shapeBounds.height > 1 else { continue }
                    }
                    if sheetIndex == 0 { bakedStrokeCount += 1 }

                    if options.outputMode == .editableAnnotations {
                        pendingStrokes.append(PendingStrokeAnnotation(
                            outPageIndex: outPageIdx, ann: ann,
                            origBounds: origBounds, pageTransform: pageTransform
                        ))
                        continue
                    }

                    pdfCtx.saveGState()
                    if ann.kind == .highlighterStroke { pdfCtx.setBlendMode(.multiply) }
                    pdfCtx.setStrokeColor(swatch.base.withOpacity(alpha).cgColor)
                    let lineWidth = CGFloat(max(1.0, ann.lineWidth))
                    pdfCtx.setLineWidth(lineWidth)
                    pdfCtx.setLineCap(.round)
                    pdfCtx.setLineJoin(.round)
                    switch ann.kind {
                    case .inkPen, .highlighterStroke, .line, .arrow:
                        if points.count == 1 {
                            pdfCtx.setFillColor(swatch.base.withOpacity(alpha).cgColor)
                            pdfCtx.fillEllipse(in: CGRect(x: points[0].x - lineWidth / 2,
                                y: points[0].y - lineWidth / 2, width: lineWidth, height: lineWidth))
                            break
                        }
                        pdfCtx.move(to: points[0])
                        for point in points.dropFirst() { pdfCtx.addLine(to: point) }
                        pdfCtx.strokePath()
                        if ann.kind == .arrow, let end = points.last {
                            let start = points[points.count - 2]
                            let angle = atan2(end.y - start.y, end.x - start.x)
                            let headLength = max(7.0, lineWidth * 3.0)
                            for offset in [-CGFloat.pi / 6, CGFloat.pi / 6] {
                                pdfCtx.move(to: end)
                                pdfCtx.addLine(to: CGPoint(
                                    x: end.x - headLength * cos(angle + offset),
                                    y: end.y - headLength * sin(angle + offset)
                                ))
                            }
                            pdfCtx.strokePath()
                        }
                    case .rect:
                        pdfCtx.stroke(shapeBounds)
                    case .ellipse:
                        pdfCtx.strokeEllipse(in: shapeBounds)
                    case .textbox:
                        pdfCtx.setFillColor(NSColor.white.withAlphaComponent(0.92).cgColor)
                        pdfCtx.fill(shapeBounds)
                        pdfCtx.stroke(shapeBounds)
                        let boxText = (ann.textContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !boxText.isEmpty {
                            let textRect = shapeBounds.insetBy(dx: 4, dy: 4)
                            if textRect.width > 4, textRect.height > 4 {
                                let fontSize: CGFloat = 12.0
                                let paraStyle = NSMutableParagraphStyle()
                                paraStyle.lineBreakMode = .byWordWrapping
                                let attrs: [NSAttributedString.Key: Any] = [
                                    .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                                    .foregroundColor: swatch.base.nsColor,
                                    .paragraphStyle: paraStyle
                                ]
                                let attrStr = NSAttributedString(string: boxText, attributes: attrs)
                                let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
                                let path = CGPath(rect: textRect, transform: nil)
                                let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
                                pdfCtx.saveGState()
                                pdfCtx.textMatrix = .identity
                                CTFrameDraw(ctFrame, pdfCtx)
                                pdfCtx.restoreGState()
                            }
                        }
                    }
                    pdfCtx.restoreGState()
                }


                // Every continuation retains the same source page for meaningful anchors.
                for item in prepared {
                    try Task.checkCancellation()
                    let ex = item.excerpt
                    let swatch = MarginTokens.swatch(ex.colorIndex)
                    if composition == nil && options.outputMode == .flattened {
                        for rect in item.rects {
                            pdfCtx.saveGState()
                            if ex.kind == .rectImage || ex.kind == .lassoImage {
                                pdfCtx.setFillColor(swatch.base.withOpacity(0.12).cgColor)
                                pdfCtx.fill(rect)
                                pdfCtx.setStrokeColor(swatch.cardHeader.withOpacity(0.84).cgColor)
                                pdfCtx.setLineWidth(MarginTokens.Stroke.card)
                                pdfCtx.setLineDash(phase: 0, lengths: [3, 2])
                                pdfCtx.stroke(rect)
                            } else {
                                pdfCtx.setBlendMode(palette.isDark ? .screen : .multiply)
                                pdfCtx.setFillColor(swatch.base.withOpacity(palette.isDark ? 0.28 : 0.36).cgColor)
                                pdfCtx.fill(rect)
                            }
                            pdfCtx.restoreGState()
                        }
                    } else if composition == nil && options.outputMode == .editableAnnotations {
                        pendingExcerpts.append(PendingPDFAnnotation(
                            outPageIndex: outPageIdx, rects: item.rects,
                            colorIndex: ex.colorIndex,
                            isImageBox: ex.kind == .rectImage || ex.kind == .lassoImage,
                            noteText: options.includePopupNotes ? composeNotePopupString(excerpt: ex, linkedNode: item.linkedNode) : "",
                            modifiedAt: ex.updatedAt
                        ))
                    }
                    if sheetIndex == 0 { bakedExcerptCount += 1 }
                }

                for placement in placements {
                    try Task.checkCancellation()
                    let item = prepared[placement.excerptIndex]
                    let swatch = MarginTokens.swatch(item.excerpt.colorIndex)
                    let anchor = item.rects.first ?? CGRect(
                        x: sourceRect.maxX - 28, y: placement.rect.midY, width: 16, height: 16
                    )
                    let start = CGPoint(x: min(sourceRect.maxX - 2, anchor.maxX), y: anchor.midY)
                    let end = CGPoint(x: placement.rect.minX, y: placement.rect.midY)
                    let wire = harmonizedBranchWire(swatch: swatch, palette: palette)
                    pdfCtx.saveGState()
                    pdfCtx.setStrokeColor(wire.cgColor)
                    pdfCtx.setLineWidth(1.1)
                    pdfCtx.setLineCap(.round)
                    pdfCtx.setLineDash(phase: 0, lengths: [3.5, 2.5])
                    pdfCtx.move(to: start)
                    let middleX = (start.x + end.x) / 2
                    pdfCtx.addCurve(
                        to: end,
                        control1: CGPoint(x: middleX, y: start.y),
                        control2: CGPoint(x: middleX, y: end.y)
                    )
                    pdfCtx.strokePath()
                    pdfCtx.setLineDash(phase: 0, lengths: [])
                    let ring = CGRect(x: start.x - 2.1, y: start.y - 2.1, width: 4.2, height: 4.2)
                    pdfCtx.setFillColor(palette.cardBackground.cgColor)
                    pdfCtx.fillEllipse(in: ring)
                    pdfCtx.setLineWidth(1)
                    pdfCtx.strokeEllipse(in: ring)
                    pdfCtx.restoreGState()

                    try drawMarginCard(
                        in: pdfCtx, rect: placement.rect, swatch: swatch,
                        palette: palette, fragment: placement.fragment, imageCache: &imageCache
                    )
                }

                let label = sheetIndex == 0
                    ? "原文第 \(srcPageIdx + 1) 页 · 笔记"
                    : "原文第 \(srcPageIdx + 1) 页 · 笔记续页 \(sheetIndex)"
                drawMarginLabel(
                    marginAttributedText(
                        label, font: .systemFont(ofSize: 8.5, weight: .medium),
                        color: palette.secondaryText.nsColor, clozeFill: .clear
                    ),
                    in: CGRect(x: cardX, y: totalRect.height - 23, width: cardW, height: 14),
                    context: pdfCtx
                )
                pdfCtx.endPDFPage()
                isPageOpen = false
            }
        }

        pdfCtx.closePDF()
        didCloseContext = true

        // Attach native searchable/interactive PDFKit `/Annot` objects onto the widened pages
        if !paperAnnotations.isEmpty || !pendingExcerpts.isEmpty || !pendingStrokes.isEmpty {
            guard let outDoc = PDFDocument(url: destinationURL) else {
                throw AnnotatedPDFExportError.writeFailed(destinationURL.path)
            }
            for item in paperAnnotations {
                guard let page = outDoc.page(at: item.page) else { throw AnnotatedPDFExportError.unreadablePage(item.page + 1) }
                page.addAnnotation(item.annotation)
            }
            for item in pendingExcerpts {
                try Task.checkCancellation()
                guard let outPage = outDoc.page(at: item.outPageIndex) else {
                    throw AnnotatedPDFExportError.unreadablePage(item.outPageIndex + 1)
                }
                let swatch = MarginTokens.swatch(item.colorIndex)
                for (rIdx, rect) in item.rects.enumerated() {
                    let annotType: PDFAnnotationSubtype = item.isImageBox ? .square : .highlight
                    let hlAnn = PDFAnnotation(bounds: rect, forType: annotType, withProperties: nil)
                    if item.isImageBox {
                        hlAnn.color = swatch.cardHeader.withOpacity(0.84).nsColor
                        hlAnn.interiorColor = swatch.base.withOpacity(0.12).nsColor
                        let border = PDFBorder()
                        border.lineWidth = MarginTokens.Stroke.card
                        border.style = .dashed
                        hlAnn.border = border
                    } else {
                        hlAnn.color = swatch.pdfHighlightColor
                    }
                    if !item.noteText.isEmpty {
                        hlAnn.contents = item.noteText
                        hlAnn.userName = "Aexus MarginReader"
                        hlAnn.modificationDate = item.modifiedAt
                    }
                    outPage.addAnnotation(hlAnn)

                    if options.includePopupNotes && rIdx == 0 && !item.noteText.isEmpty {
                        let pageBounds = outPage.bounds(for: .mediaBox)
                        let iconBounds = CGRect(
                            x: min(pageBounds.maxX - 22, rect.maxX + 3),
                            y: min(pageBounds.maxY - 22, max(pageBounds.minY + 4, rect.maxY - 18)),
                            width: 16,
                            height: 16
                        )
                        let textAnn = PDFAnnotation(bounds: iconBounds, forType: .text, withProperties: nil)
                        textAnn.color = swatch.cardHeader.nsColor
                        textAnn.contents = item.noteText
                        textAnn.userName = "Aexus MarginReader"
                        textAnn.modificationDate = item.modifiedAt
                        outPage.addAnnotation(textAnn)
                    }
                }
            }
            for item in pendingStrokes {
                try Task.checkCancellation()
                guard let outPage = outDoc.page(at: item.outPageIndex) else {
                    throw AnnotatedPDFExportError.unreadablePage(item.outPageIndex + 1)
                }
                let swatch = MarginTokens.swatch(item.ann.colorIndex)
                let strokeAlpha = min(1.0, max(0.08, item.ann.kind == .highlighterStroke ? min(0.38, item.ann.opacity) : item.ann.opacity))
                let strokeColor = swatch.base.withOpacity(strokeAlpha).nsColor
                let shiftedPts = item.ann.points.map { pt -> CGPoint in
                    let resolved = resolvePoint(
                        pt,
                        isNormalized: item.ann.rect.isNormalized,
                        topLeftNormalized: options.normalizedOriginIsTopLeft,
                        in: item.origBounds
                    )
                    return resolved.applying(item.pageTransform)
                }

                switch item.ann.kind {
                case .inkPen, .highlighterStroke:
                    guard !shiftedPts.isEmpty else { continue }
                    if shiftedPts.count == 1 {
                        outPage.addAnnotation(singlePointInkAnnotation(at: shiftedPts[0], lineWidth: item.ann.lineWidth, color: strokeColor))
                        continue
                    }
                    let bbox = boundingBox(of: shiftedPts).insetBy(
                        dx: -max(4, item.ann.lineWidth * 2),
                        dy: -max(4, item.ann.lineWidth * 2)
                    )
                    let inkAnn = PDFAnnotation(bounds: bbox, forType: .ink, withProperties: nil)
                    inkAnn.color = strokeColor
                    let border = PDFBorder()
                    border.lineWidth = CGFloat(max(1.0, item.ann.lineWidth))
                    inkAnn.border = border
                    let bezier = NSBezierPath()
                    bezier.lineWidth = CGFloat(max(1.0, item.ann.lineWidth))
                    bezier.lineCapStyle = .round
                    bezier.lineJoinStyle = .round
                    bezier.move(to: CGPoint(x: shiftedPts[0].x - bbox.minX, y: shiftedPts[0].y - bbox.minY))
                    for pt in shiftedPts.dropFirst() {
                        bezier.line(to: CGPoint(x: pt.x - bbox.minX, y: pt.y - bbox.minY))
                    }
                    inkAnn.add(bezier)
                    outPage.addAnnotation(inkAnn)

                case .line, .arrow:
                    let pStart: CGPoint
                    let pEnd: CGPoint
                    if let firstPt = shiftedPts.first, let lastPt = shiftedPts.last, shiftedPts.count >= 2 {
                        pStart = firstPt
                        pEnd = lastPt
                    } else {
                        let r = resolveCodableRect(item.ann.rect, topLeftNormalized: options.normalizedOriginIsTopLeft, in: item.origBounds)
                        pStart = CGPoint(x: r.minX, y: r.minY).applying(item.pageTransform)
                        pEnd = CGPoint(x: r.maxX, y: r.maxY).applying(item.pageTransform)
                    }
                    let bbox = boundingBox(of: [pStart, pEnd]).insetBy(dx: -12, dy: -12)
                    let lineAnn = PDFAnnotation(bounds: bbox, forType: .line, withProperties: nil)
                    lineAnn.color = strokeColor
                    let border = PDFBorder()
                    border.lineWidth = CGFloat(max(1.2, item.ann.lineWidth))
                    lineAnn.border = border
                    lineAnn.startPoint = CGPoint(x: pStart.x - bbox.minX, y: pStart.y - bbox.minY)
                    lineAnn.endPoint = CGPoint(x: pEnd.x - bbox.minX, y: pEnd.y - bbox.minY)
                    lineAnn.startLineStyle = .none
                    lineAnn.endLineStyle = (item.ann.kind == .arrow) ? .openArrow : .none
                    outPage.addAnnotation(lineAnn)

                case .rect, .ellipse:
                    let r = resolveCodableRect(item.ann.rect, topLeftNormalized: options.normalizedOriginIsTopLeft, in: item.origBounds)
                        .applying(item.pageTransform)
                    if r.width > 1 && r.height > 1 {
                        let subtype: PDFAnnotationSubtype = (item.ann.kind == .ellipse) ? .circle : .square
                        let shapeAnn = PDFAnnotation(bounds: r, forType: subtype, withProperties: nil)
                        shapeAnn.color = strokeColor
                        let border = PDFBorder()
                        border.lineWidth = CGFloat(max(1.0, item.ann.lineWidth))
                        shapeAnn.border = border
                        outPage.addAnnotation(shapeAnn)
                    }

                case .textbox:
                    let r = resolveCodableRect(item.ann.rect, topLeftNormalized: options.normalizedOriginIsTopLeft, in: item.origBounds)
                        .applying(item.pageTransform)
                    if r.width > 1 && r.height > 1 {
                        let textAnn = PDFAnnotation(bounds: r, forType: .freeText, withProperties: nil)
                        textAnn.color = .clear
                        textAnn.fontColor = strokeColor
                        textAnn.font = NSFont.systemFont(ofSize: max(11, CGFloat(item.ann.lineWidth) * 3.5))
                        textAnn.contents = item.ann.textContent ?? ""
                        let border = PDFBorder()
                        border.lineWidth = 0.8
                        textAnn.border = border
                        outPage.addAnnotation(textAnn)
                    }
                }
            }
            try Task.checkCancellation()
            guard outDoc.write(to: destinationURL) else {
                throw AnnotatedPDFExportError.writeFailed(destinationURL.path)
            }
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        return AnnotatedPDFExportSummary(
            outputPath: destinationURL.path,
            sourceDocumentTitle: document.title,
            exportedPageCount: writtenOutPageIndex,
            bakedExcerptCount: bakedExcerptCount,
            bakedStrokeCount: bakedStrokeCount,
            includedMarginColumn: true,
            byteSize: size
        )
    }

    // MARK: - Complete Margin Cards with Measured Continuation Fragments

    private static func buildMarginCardFragments(
        excerpt: Excerpt,
        linkedNode: MindMapNode?,
        cardWidth: CGFloat,
        maximumHeight: CGFloat,
        includeComments: Bool,
        palette: MarginThemePalette
    ) throws -> [MarginCardFragment] {
        let padding: CGFloat = 10
        let innerWidth = cardWidth - padding * 2
        guard innerWidth > 0, maximumHeight >= 64 else {
            throw marginLayoutError("页边笔记区域过小，无法排版完整内容。")
        }
        let swatch = MarginTokens.swatch(excerpt.colorIndex)
        var blocks: [MarginCardBlock] = []

        func textBlock(_ raw: String, title: Bool = false, secondary: Bool = false) {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            blocks.append(.text(
                marginAttributedText(
                    clean,
                    font: .systemFont(ofSize: title ? 10.5 : 10, weight: title ? .semibold : .regular),
                    color: secondary ? palette.secondaryText.nsColor : palette.primaryText.nsColor,
                    clozeFill: swatch.clozeMaskFill(isDark: palette.isDark).nsColor
                ),
                isTitle: title
            ))
        }

        let title = (linkedNode?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        textBlock(title, title: true)
        let excerptBody = excerpt.effectiveClozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines)
        let nodeBody = (linkedNode?.bodyText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = !excerptBody.isEmpty ? excerptBody
            : (!nodeBody.isEmpty ? nodeBody : (excerpt.ocrText ?? ""))
        if stripClozeDelimiters(body) != stripClozeDelimiters(title) {
            textBlock(body)
        }
        if !nodeBody.isEmpty,
           stripClozeDelimiters(nodeBody) != stripClozeDelimiters(body),
           stripClozeDelimiters(nodeBody) != stripClozeDelimiters(title) {
            textBlock(nodeBody)
        }

        var seenImagePaths = Set<String>()
        func imageBlock(_ rawPath: String?) throws {
            guard let rawPath, !rawPath.isEmpty else { return }
            let path = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath)
                .standardizedFileURL.path
            guard seenImagePaths.insert(path).inserted else { return }
            let size = try marginImageSize(at: path, width: innerWidth)
            blocks.append(.image(path: path, size: size))
        }
        try imageBlock(excerpt.imagePath)
        try imageBlock(linkedNode?.imagePath)

        var comments = includeComments ? (linkedNode?.comments ?? []) : []
        if includeComments, let rawComment = excerpt.commentText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawComment.isEmpty,
           !comments.contains(where: {
               $0.content.trimmingCharacters(in: .whitespacesAndNewlines) == rawComment
           }) {
            comments.insert(CommentBlock(kind: .plainText, content: rawComment), at: 0)
        }
        for comment in comments {
            try Task.checkCancellation()
            let content = comment.content.trimmingCharacters(in: .whitespacesAndNewlines)
            switch comment.kind {
            case .plainText, .markdown:
                if !content.isEmpty { textBlock("批注\n" + content, secondary: true) }
            case .latex:
                guard !content.isEmpty else { continue }
                let clean = content.trimmingCharacters(in: CharacterSet(charactersIn: "$ \n\t"))
                let rendered = NativeMathRenderer.renderImage(
                    latex: clean.isEmpty ? content : clean,
                    fontSize: 10, rgba: palette.primaryText, displayMode: true, scale: 2
                )
                if let image = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   rendered.size.width > 0, rendered.size.height > 0 {
                    let scale = min(1, innerWidth / rendered.size.width)
                    blocks.append(.raster(image, size: CGSize(
                        width: rendered.size.width * scale, height: rendered.size.height * scale
                    )))
                }
                // Retain the complete formula source even when a wide formula image is scaled.
                textBlock("公式\n" + content, secondary: true)
            case .image:
                if !content.isEmpty { textBlock(content, secondary: true) }
                try imageBlock(comment.imagePath)
            case .drawing:
                if !content.isEmpty { textBlock(content, secondary: true) }
                let strokes = comment.drawingStrokes.filter { !$0.isEmpty }
                if !strokes.isEmpty {
                    var width: CGFloat = 260
                    var height: CGFloat = 124
                    for stroke in strokes {
                        try Task.checkCancellation()
                        for point in stroke {
                            guard point.x.isFinite, point.y.isFinite else {
                                throw marginLayoutError("手绘批注包含无法排版的坐标。")
                            }
                            width = max(width, CGFloat(point.x) + 12)
                            height = max(height, CGFloat(point.y) + 12)
                        }
                    }
                    let scale = min(1, innerWidth / width)
                    blocks.append(.drawing(
                        strokes: strokes, sourceSize: CGSize(width: width, height: height),
                        size: CGSize(width: width * scale, height: height * scale)
                    ))
                } else {
                    try imageBlock(comment.imagePath)
                }
            }
        }
        let tags = Array(Set((excerpt.tags + (linkedNode?.tags ?? [])).compactMap { raw -> String? in
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean != "#" else { return nil }
            return clean.hasPrefix("#") ? clean : "#" + clean
        })).sorted()
        if !tags.isEmpty { textBlock(tags.joined(separator: "  "), secondary: true) }
        if blocks.isEmpty { textBlock("重点批注", title: true) }

        var fragments: [MarginCardFragment] = []
        var elements: [MarginCardFragmentElement] = []
        var cursor: CGFloat = padding
        var continuing = false

        func flush() {
            guard !elements.isEmpty else { return }
            fragments.append(MarginCardFragment(
                elements: elements, height: max(32, (elements.last.map { $0.top + $0.height } ?? cursor) + padding),
                isContinuation: continuing
            ))
            elements = []
            continuing = true
            cursor = padding + 16
        }

        for block in blocks {
            try Task.checkCancellation()
            if !elements.isEmpty { cursor += 7 }
            switch block {
            case .text(let attributed, let isTitle):
                let framesetter = CTFramesetterCreateWithAttributedString(attributed)
                var offset = 0
                while offset < attributed.length {
                    try Task.checkCancellation()
                    var available = maximumHeight - padding - cursor
                    if available < 20 {
                        flush()
                        available = maximumHeight - padding - cursor
                    }
                    let path = CGPath(rect: CGRect(x: 0, y: 0, width: innerWidth, height: available), transform: nil)
                    let frame = CTFramesetterCreateFrame(
                        framesetter, CFRange(location: offset, length: 0), path, nil
                    )
                    let visible = CTFrameGetVisibleStringRange(frame)
                    guard visible.location == offset, visible.length > 0 else {
                        if !elements.isEmpty {
                            flush()
                            continue
                        }
                        throw marginLayoutError("页边笔记文字无法完整排版。")
                    }
                    guard let lines = CTFrameGetLines(frame) as? [CTLine],
                          let lastLine = lines.last else {
                        throw marginLayoutError("页边笔记文字排版未产生有效行。")
                    }
                    var origins = Array(repeating: CGPoint.zero, count: lines.count)
                    CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
                    var descent: CGFloat = 0
                    _ = CTLineGetTypographicBounds(lastLine, nil, &descent, nil)
                    let usedHeight = min(available, max(14, ceil(available - (origins.last?.y ?? 0) + descent + 1)))
                    elements.append(MarginCardFragmentElement(
                        content: .text(frame, frameHeight: available),
                        top: cursor, height: usedHeight, isTitle: isTitle
                    ))
                    cursor += usedHeight
                    offset += visible.length
                    if offset < attributed.length { flush() }
                }

            case .image(_, let size), .raster(_, let size), .drawing(_, _, let size):
                var offset: CGFloat = 0
                while offset < size.height {
                    try Task.checkCancellation()
                    var available = maximumHeight - padding - cursor
                    if available < 20 {
                        flush()
                        available = maximumHeight - padding - cursor
                    }
                    // Prefer a whole medium-sized image on the next card; long images
                    // continue at the same scale instead of becoming unreadably small.
                    if offset == 0, size.height > available,
                       size.height <= maximumHeight - padding * 2 - 16,
                       !elements.isEmpty {
                        flush()
                        available = maximumHeight - padding - cursor
                    }
                    let height = min(available, size.height - offset)
                    guard height > 0 else {
                        throw marginLayoutError("页边笔记图片区域无法排版。")
                    }
                    let content: MarginCardFragmentContent
                    switch block {
                    case .image(let path, let size):
                        content = .image(path: path, size: size, topOffset: offset)
                    case .raster(let image, let size):
                        content = .raster(image, size: size, topOffset: offset)
                    case .drawing(let strokes, let sourceSize, let size):
                        content = .drawing(strokes: strokes, sourceSize: sourceSize, size: size, topOffset: offset)
                    case .text:
                        throw marginLayoutError("页边笔记内容类型不一致。")
                    }
                    elements.append(MarginCardFragmentElement(
                        content: content, top: cursor, height: height, isTitle: false
                    ))
                    cursor += height
                    offset += height
                    if offset < size.height { flush() }
                }
            }
        }
        flush()
        return fragments
    }

    private static func marginAttributedText(
        _ markup: String, font: NSFont, color: NSColor, clozeFill: NSColor
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 2
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph
        ]
        let output = NSMutableAttributedString(string: "")
        let source = markup as NSString
        let pattern = #"\{\{[cC]\d+::((?:(?!::|\}\}).)+)(?:::[^{}]*)?\}\}"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return NSAttributedString(string: markup, attributes: attributes)
        }
        var cursor = 0
        for match in expression.matches(in: markup, range: NSRange(location: 0, length: source.length)) {
            if match.range.location > cursor {
                output.append(NSAttributedString(
                    string: source.substring(with: NSRange(location: cursor, length: match.range.location - cursor)),
                    attributes: attributes
                ))
            }
            var answerAttributes = attributes
            answerAttributes[.font] = NSFont.systemFont(ofSize: font.pointSize, weight: .medium)
            answerAttributes[.backgroundColor] = clozeFill
            output.append(NSAttributedString(string: source.substring(with: match.range(at: 1)), attributes: answerAttributes))
            cursor = NSMaxRange(match.range)
        }
        if cursor < source.length {
            output.append(NSAttributedString(string: source.substring(from: cursor), attributes: attributes))
        }
        return output
    }

    private static func marginImageGeometry(source: CGImageSource, path: String) throws -> CGSize {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let rawHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              rawWidth.isFinite, rawHeight.isFinite, rawWidth >= 1, rawHeight >= 1 else {
            throw marginLayoutError("无法读取笔记图片尺寸：\(URL(fileURLWithPath: path).lastPathComponent)")
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let rotated = (5...8).contains(orientation)
        return CGSize(
            width: rotated ? rawHeight : rawWidth,
            height: rotated ? rawWidth : rawHeight
        )
    }

    private static func marginImageSize(at path: String, width: CGFloat) throws -> CGSize {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard width.isFinite, width > 0,
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, sourceOptions as CFDictionary) else {
            throw marginLayoutError("无法读取笔记图片：\(URL(fileURLWithPath: path).lastPathComponent)")
        }
        let geometry = try marginImageGeometry(source: source, path: path)
        // Tiny source images are not enlarged into extremely tall columns.
        let displayedWidth = min(width, geometry.width)
        let height = displayedWidth * (geometry.height / geometry.width)
        guard height.isFinite, height > 0 else {
            throw marginLayoutError("笔记图片的宽高比例无法排版：\(URL(fileURLWithPath: path).lastPathComponent)")
        }
        // Reject impossible sampling before constructing continuation fragments.
        _ = try marginImageDecodePlan(geometry: geometry, displayedWidth: displayedWidth, path: path)
        return CGSize(width: displayedWidth, height: height)
    }

    private static func marginImageDecodePlan(
        geometry: CGSize,
        displayedWidth: CGFloat,
        path: String
    ) throws -> (pixels: Int, minimumReadableWidth: Double) {
        let sourceWidth = Double(geometry.width)
        let sourceHeight = Double(geometry.height)
        let pixelBudget = 16_000_000
        let maximumDimension = 65_536

        // Sample for the printed column's width, not an arbitrary longest-side cap.
        // Reserve room for ImageIO rounding each scaled dimension up by one pixel.
        let safePixelBudget = Double(pixelBudget - maximumDimension * 2 - 1)
        let widthScale = min(sourceWidth, max(1, ceil(Double(displayedWidth) * 2))) / sourceWidth
        let budgetScale = sqrt(safePixelBudget / sourceWidth / sourceHeight)
        let dimensionScale = Double(maximumDimension) / max(sourceWidth, sourceHeight)
        let scale = min(1, min(widthScale, min(budgetScale, dimensionScale)))
        let minimumReadableWidth = min(sourceWidth, max(1, Double(displayedWidth)))
        let sampledWidth = sourceWidth * scale
        let longestSide = floor(max(sourceWidth, sourceHeight) * scale)
        guard scale.isFinite, scale > 0, longestSide.isFinite,
              longestSide >= 1, longestSide <= Double(maximumDimension),
              sampledWidth + 0.001 >= minimumReadableWidth else {
            throw marginLayoutError(
                "图片过长，无法在导出内存预算内保留可读清晰度，请先拆分图片：\(URL(fileURLWithPath: path).lastPathComponent)"
            )
        }
        return (Int(longestSide), minimumReadableWidth)
    }

    private static func decodedMarginImage(
        at path: String,
        displayedSize: CGSize,
        cache: inout MarginImageDecodeCache
    ) throws -> CGImage {
        try Task.checkCancellation()
        if cache.path == path, cache.displayedSize == displayedSize, let image = cache.image {
            return image
        }
        // Release the previous decoded image before allocating its replacement.
        // The cache belongs to one export and retains at most one image.
        cache = MarginImageDecodeCache()
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard displayedSize.width.isFinite, displayedSize.width > 0,
              displayedSize.height.isFinite, displayedSize.height > 0,
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, sourceOptions as CFDictionary) else {
            throw marginLayoutError("无法读取笔记图片：\(URL(fileURLWithPath: path).lastPathComponent)")
        }
        let geometry = try marginImageGeometry(source: source, path: path)
        let plan = try marginImageDecodePlan(geometry: geometry, displayedWidth: displayedSize.width, path: path)
        let pixelBudget = 16_000_000
        let byteBudget = 64 * 1_024 * 1_024
        let maximumDimension = 65_536
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: plan.pixels,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldAllowFloat: false
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw marginLayoutError("无法解码笔记图片：\(URL(fileURLWithPath: path).lastPathComponent)")
        }
        try Task.checkCancellation()
        // Division-based checks avoid overflowing products for malformed dimensions.
        guard image.width > 0, image.height > 0, image.bytesPerRow > 0,
              image.width <= maximumDimension, image.height <= maximumDimension,
              image.width <= pixelBudget / image.height,
              image.bytesPerRow <= byteBudget / image.height,
              Double(image.width) + 0.001 >= plan.minimumReadableWidth else {
            throw marginLayoutError(
                "图片解码后超出内存预算或清晰度不足，请先拆分图片：\(URL(fileURLWithPath: path).lastPathComponent)"
            )
        }
        cache.path = path
        cache.displayedSize = displayedSize
        cache.image = image
        return image
    }

    private static func drawMarginCard(
        in context: CGContext,
        rect: CGRect,
        swatch: MarginHighlightSwatch,
        palette: MarginThemePalette,
        fragment: MarginCardFragment,
        imageCache: inout MarginImageDecodeCache
    ) throws {
        let path = CGPath(
            roundedRect: rect, cornerWidth: MarginTokens.Radius.card,
            cornerHeight: MarginTokens.Radius.card, transform: nil
        )
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(path)
        context.setFillColor(palette.cardBackground.cgColor)
        context.fillPath()
        context.addPath(path)
        context.clip()

        if let titleEnd = fragment.elements.filter(\.isTitle).map({ $0.top + $0.height }).max() {
            context.setFillColor(swatch.headerFill(isDark: palette.isDark).cgColor)
            context.fill(CGRect(x: rect.minX, y: rect.maxY - titleEnd - 4, width: rect.width, height: titleEnd + 4))
        }
        if fragment.isContinuation {
            let label = marginAttributedText(
                "笔记续页", font: .systemFont(ofSize: 8.5, weight: .medium),
                color: palette.secondaryText.nsColor, clozeFill: .clear
            )
            drawMarginLabel(label, in: CGRect(x: rect.minX + 10, y: rect.maxY - 23, width: rect.width - 20, height: 13), context: context)
        }
        for element in fragment.elements {
            try Task.checkCancellation()
            let bounds = CGRect(
                x: rect.minX + 10, y: rect.maxY - element.top - element.height,
                width: rect.width - 20, height: element.height
            )
            context.saveGState()
            defer { context.restoreGState() }
            context.clip(to: bounds)
            switch element.content {
            case .text(let frame, let frameHeight):
                context.translateBy(x: bounds.minX, y: bounds.maxY - frameHeight)
                drawMarginTextFrame(frame, context: context)
            case .image(let path, let size, let topOffset):
                try autoreleasepool {
                    let image = try decodedMarginImage(at: path, displayedSize: size, cache: &imageCache)
                    context.draw(image, in: CGRect(
                        x: bounds.minX, y: bounds.maxY - size.height + topOffset,
                        width: size.width, height: size.height
                    ))
                }
            case .raster(let image, let size, let topOffset):
                context.draw(image, in: CGRect(
                    x: bounds.minX, y: bounds.maxY - size.height + topOffset,
                    width: size.width, height: size.height
                ))
            case .drawing(let strokes, let sourceSize, let size, let topOffset):
                let scale = size.width / sourceSize.width
                context.translateBy(x: bounds.minX, y: bounds.maxY + topOffset)
                context.scaleBy(x: scale, y: -scale)
                context.setStrokeColor(palette.primaryText.cgColor)
                context.setFillColor(palette.primaryText.cgColor)
                context.setLineWidth(2.2)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                for stroke in strokes {
                    try Task.checkCancellation()
                    guard let first = stroke.first else { continue }
                    if stroke.count == 1 {
                        context.fillEllipse(in: CGRect(x: first.x - 1.1, y: first.y - 1.1, width: 2.2, height: 2.2))
                        continue
                    }
                    context.move(to: first.cgPoint)
                    if stroke.count > 2 {
                        for index in 1..<(stroke.count - 1) {
                            let point = stroke[index].cgPoint
                            let next = stroke[index + 1].cgPoint
                            context.addQuadCurve(
                                to: CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2),
                                control: point
                            )
                        }
                    }
                    if let last = stroke.last { context.addLine(to: last.cgPoint) }
                    context.strokePath()
                }
            }
        }
        context.addPath(path)
        context.setStrokeColor(swatch.borderStroke(isDark: palette.isDark).cgColor)
        context.setLineWidth(MarginTokens.Stroke.card)
        context.strokePath()
    }

    private static func drawMarginTextFrame(_ frame: CTFrame, context: CGContext) {
        context.textMatrix = .identity
        if let lines = CTFrameGetLines(frame) as? [CTLine] {
            var origins = Array(repeating: CGPoint.zero, count: lines.count)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            for (index, line) in lines.enumerated() {
                guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { continue }
                for run in runs {
                    let attributes = CTRunGetAttributes(run) as NSDictionary
                    guard let fill = attributes[NSAttributedString.Key.backgroundColor.rawValue] as? NSColor else { continue }
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    let width = CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil)
                    let range = CTRunGetStringRange(run)
                    let x = CTLineGetOffsetForStringIndex(line, range.location, nil)
                    context.setFillColor(fill.cgColor)
                    context.fill(CGRect(
                        x: origins[index].x + x, y: origins[index].y - descent,
                        width: CGFloat(width), height: ascent + descent
                    ))
                }
            }
        }
        CTFrameDraw(frame, context)
    }

    private static func drawMarginLabel(_ text: NSAttributedString, in bounds: CGRect, context: CGContext) {
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let path = CGPath(rect: CGRect(origin: .zero, size: bounds.size), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        context.saveGState()
        context.translateBy(x: bounds.minX, y: bounds.minY)
        drawMarginTextFrame(frame, context: context)
        context.restoreGState()
    }

    private static func marginLayoutError(_ message: String) -> NSError {
        NSError(domain: "AnnotatedPDFExporter", code: 422, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func harmonizedBranchWire(swatch: MarginHighlightSwatch, palette: MarginThemePalette) -> MarginRGBA {
        let wire = swatch.branchWire
        let base = palette.defaultBranchWire
        return MarginRGBA(
            r: wire.r * 0.68 + base.r * 0.32,
            g: wire.g * 0.68 + base.g * 0.32,
            b: wire.b * 0.68 + base.b * 0.32,
            a: palette.isDark ? 0.84 : 0.80
        )
    }

    // MARK: - Page Selection & Coordinate Helpers

    public static func resolvePageIndices(
        totalPageCount: Int,
        selection: AnnotatedPDFExportOptions.PageSelection,
        excerptsByPage: [Int: [Excerpt]],
        annotationsByPage: [Int: [PageAnnotation]],
        extendedNotePages: Set<Int> = []
    ) -> [Int] {
        guard totalPageCount > 0 else { return [] }
        switch selection {
        case .allPages:
            return Array(0..<totalPageCount)
        case .annotatedPagesOnly:
            let excerptPages = excerptsByPage.filter { !$0.value.isEmpty }.map(\.key)
            let annotationPages = annotationsByPage.filter { !$0.value.isEmpty }.map(\.key)
            return Set(excerptPages).union(annotationPages).union(extendedNotePages)
                .filter { $0 >= 0 && $0 < totalPageCount }
                .sorted()
        case .pageRangeExpression(let expr):
            return parseOneBasedPageRange(expr, maxPageCount: totalPageCount)
        }
    }

    /// Accepts 1-based pages/ranges and returns sorted, unique 0-based indices.
    /// An invalid component rejects the entire expression, never broadens its scope.
    public static func parseOneBasedPageRange(_ expr: String, maxPageCount: Int) -> [Int] {
        guard maxPageCount > 0 else { return [] }
        var normalized = expr.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? expr
        for separator in ["，", "、", "；", ";"] {
            normalized = normalized.replacingOccurrences(of: separator, with: ",")
        }
        for dash in ["–", "—", "−", "－"] {
            normalized = normalized.replacingOccurrences(of: dash, with: "-")
        }
        func pageNumber(_ text: Substring) -> Int? {
            let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty,
                  token.unicodeScalars.allSatisfy({ (48...57).contains($0.value) }),
                  let number = Int(token),
                  number >= 1, number <= maxPageCount else { return nil }
            return number
        }

        var indices = Set<Int>()
        for component in normalized.split(separator: ",", omittingEmptySubsequences: false) {
            let bounds = component.split(separator: "-", omittingEmptySubsequences: false)
            switch bounds.count {
            case 1:
                guard let page = pageNumber(bounds[0]) else { return [] }
                indices.insert(page - 1)
            case 2:
                guard let first = pageNumber(bounds[0]),
                      let last = pageNumber(bounds[1]),
                      first <= last else { return [] }
                indices.formUnion((first - 1)..<last)
            default:
                return []
            }
        }
        return indices.sorted()
    }

    private static func resolveExcerptPDFRects(
        excerpt: Excerpt,
        linkedNode: MindMapNode?,
        page: PDFPage,
        pageBounds: CGRect,
        topLeftNormalized: Bool
    ) -> [CGRect] {
        if !excerpt.rects.isEmpty {
            return excerpt.rects.map { resolveCodableRect($0, topLeftNormalized: topLeftNormalized, in: pageBounds) }
        }
        if let hr = linkedNode?.highlightRect {
            return [resolveCodableRect(hr, topLeftNormalized: topLeftNormalized, in: pageBounds)]
        }
        let needle = excerpt.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty, let pageText = page.string {
            let prefix = String(needle.prefix(48))
            if let range = pageText.range(of: prefix, options: .caseInsensitive) {
                let nsRange = NSRange(range, in: pageText)
                if let sel = page.selection(for: nsRange) {
                    let b = sel.bounds(for: page)
                    if b.width > 1 && b.height > 1 { return [b] }
                }
            }
        }
        return [CGRect(x: pageBounds.minX + 48, y: pageBounds.maxY - 96, width: min(260, pageBounds.width - 96), height: 18)]
    }

    private static func resolveCodableRect(_ cr: CodableRect, topLeftNormalized: Bool, in pageBounds: CGRect) -> CGRect {
        if cr.isNormalized {
            let w = CGFloat(cr.width) * pageBounds.width
            let h = CGFloat(cr.height) * pageBounds.height
            let x = pageBounds.minX + CGFloat(cr.x) * pageBounds.width
            let y: CGFloat
            if topLeftNormalized {
                y = pageBounds.maxY - (CGFloat(cr.y) * pageBounds.height) - h
            } else {
                y = pageBounds.minY + CGFloat(cr.y) * pageBounds.height
            }
            return CGRect(x: x, y: y, width: max(2, w), height: max(2, h))
        }
        return cr.cgRect
    }

    private static func resolvePoint(_ cp: CodablePoint, isNormalized: Bool, topLeftNormalized: Bool, in pageBounds: CGRect) -> CGPoint {
        if isNormalized {
            let x = pageBounds.minX + CGFloat(cp.x) * pageBounds.width
            let y = topLeftNormalized
                ? (pageBounds.maxY - CGFloat(cp.y) * pageBounds.height)
                : (pageBounds.minY + CGFloat(cp.y) * pageBounds.height)
            return CGPoint(x: x, y: y)
        }
        return cp.cgPoint
    }

    private static func singlePointInkAnnotation(at point: CGPoint, lineWidth: Double, color: NSColor) -> PDFAnnotation {
        let diameter = CGFloat(lineWidth.isFinite ? max(1, lineWidth) : 1)
        let bounds = CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2,
                            width: diameter, height: diameter)
        // A one-vertex PDF ink path has no segment to stroke. A filled circle
        // preserves the stored dot's diameter and remains an editable annotation.
        let dot = PDFAnnotation(bounds: bounds, forType: .circle, withProperties: nil)
        dot.color = color
        dot.interiorColor = color
        let border = PDFBorder()
        border.lineWidth = 0
        dot.border = border
        return dot
    }

    private static func boundingBox(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: max(2, maxX - minX), height: max(2, maxY - minY))
    }

    private static func composeNotePopupString(excerpt: Excerpt, linkedNode: MindMapNode?) -> String {
        func normalizedText(_ raw: String) -> String {
            raw.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var lines: [String] = []
        if let title = linkedNode?.title {
            let cleanTitle = normalizedText(stripClozeDelimiters(title))
            if !cleanTitle.isEmpty { lines.append(cleanTitle) }
        }
        let exText = normalizedText(stripClozeDelimiters(excerpt.effectiveClozeMarkup))
        if !exText.isEmpty {
            if !lines.contains(exText) { lines.append(exText) }
        } else if let rawOCR = excerpt.ocrText {
            let ocr = normalizedText(rawOCR)
            if !ocr.isEmpty, !lines.contains(ocr) { lines.append(ocr) }
        }

        if let rawBody = linkedNode?.bodyText {
            let body = normalizedText(stripClozeDelimiters(rawBody))
            if !body.isEmpty, !lines.contains(body) { lines.append(body) }
        }

        // Reader comments can exist without any mind-map node. A later explicit
        // attachment may also copy the note into that node, so include it once.
        let rawComments = [excerpt.commentText].compactMap { $0 }
            + (linkedNode?.comments ?? []).map(\.content)
        var seenComments = Set(lines)
        let comments = rawComments.compactMap { raw -> String? in
            let text = normalizedText(raw)
            guard !text.isEmpty, seenComments.insert(text).inserted else { return nil }
            return text
        }
        if !comments.isEmpty { lines.append(comments.joined(separator: "\n")) }

        let allTags = Array(Set((excerpt.tags + (linkedNode?.tags ?? [])).compactMap { raw -> String? in
            let tag = normalizedText(raw)
            guard !tag.isEmpty, tag != "#" else { return nil }
            return tag.hasPrefix("#") ? tag : "#\(tag)"
        })).sorted()
        if !allTags.isEmpty { lines.append(allTags.joined(separator: " ")) }
        return lines.joined(separator: "\n\n")
    }

    private static func renderDarkFilteredPDFPage(
        cgPage: CGPDFPage,
        origBounds: CGRect,
        theme: ThemePreset
    ) -> CGImage? {
        let scale: CGFloat = 2.0
        let pxW = Int(max(32, min(4096, ceil(origBounds.width * scale))))
        let pxH = Int(max(32, min(4096, ceil(origBounds.height * scale))))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        let lightPaper = MarginTokens.readerPaperBackground(for: .lightWhite)
        ctx.setFillColor(lightPaper.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(pxW), height: CGFloat(pxH)))
        ctx.scaleBy(x: CGFloat(pxW) / max(1.0, origBounds.width), y: CGFloat(pxH) / max(1.0, origBounds.height))
        ctx.translateBy(x: -origBounds.minX, y: -origBounds.minY)
        ctx.drawPDFPage(cgPage)
        guard let rawCG = ctx.makeImage() else { return nil }
        return PDFThemeFilterPipeline.filteredCGImage(rawCG, for: theme, preserveImageColors: true)
    }

    private static func stripClozeDelimiters(_ raw: String) -> String {
        guard raw.contains("{{c") || raw.contains("{{C") else { return raw }
        let pattern = #"\{\{[cC]\d+::((?:(?!::|\}\}).)+)(?:::[^{}]*)?\}\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return raw }
        let ns = raw as NSString
        return regex.stringByReplacingMatches(in: raw, range: NSRange(location: 0, length: ns.length), withTemplate: "$1")
    }
}
