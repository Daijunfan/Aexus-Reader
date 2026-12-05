import Foundation
import CoreGraphics
import PDFKit
import MarginCore
import ReaderEngine

public struct FoldedPDFExportSummary: Codable, Sendable {
    public let documentID: String
    public let studySetID: String?
    public let foldID: UUID?
    public let outputPath: String
    public let pageCount: Int
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let byteSize: Int64
}

public enum FoldedPDFExportError: LocalizedError {
    case unsupportedFormat, invalidScale, imageTooLarge, unavailableStudy, unavailableFold

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "请选择 .pdf 或 .png 导出文件。"
        case .invalidScale: return "导出倍率必须是大于零的有限数值。"
        case .imageTooLarge: return "图像尺寸超出支持范围，请降低导出倍率。"
        case .unavailableStudy: return "学习集已不可用，或未包含这份文档。"
        case .unavailableFold: return "所选折叠区域已不存在。"
        }
    }
}

public enum FoldedPDFExporter {
    private struct Content {
        let document: MarginDocument
        let folds: [PDFReadingFold]
        let notes: [Int: [PDFExtendedNote]]
        let placement: PDFExtendedNotePlacement
        let excerpts: [Int: [Excerpt]]
        let annotations: [Int: [PageAnnotation]]
        let nodeByID: [String: MindMapNode]
        let nodeByExcerptID: [String: MindMapNode]
    }

    private struct Page {
        let sourceIndex: Int
        let layout: ExtendedPDFExportPage
    }

    /// With no fold ID, export what remains after applying all saved folds. A
    /// fold ID exports just that fold's contents. Temporary previews do not
    /// change either export. Standalone and study notes have distinct owners.
    public static func export(documentID: String, studySetID: String? = nil, foldID: UUID? = nil,
                              to destination: URL, database: MarginDatabase, scale: CGFloat = 2) throws -> FoldedPDFExportSummary {
        try Task.checkCancellation()
        let ext = destination.pathExtension.lowercased()
        guard ext == "pdf" || ext == "png" else { throw FoldedPDFExportError.unsupportedFormat }
        guard scale.isFinite && scale > 0 else { throw FoldedPDFExportError.invalidScale }
        guard let original = database.getDocument(id: documentID), original.format == .pdf, !original.isTrashed else {
            throw PDFReadingFoldError.unavailableDocument
        }
        let reading = try MarginVirtualPDFService(database: database).refreshIfNeeded(original)
        let content = try database.withReadSnapshot {
            guard let doc = database.getDocument(id: documentID), doc.format == .pdf, !doc.isTrashed,
                  doc.filePath == reading.filePath else { throw PDFReadingFoldError.unavailableDocument }
            var paths = [original.filePath, doc.filePath]
            paths += [doc.originalFilePath, doc.virtualPDF?.basePDFPath].compactMap { $0 }
            for id in Set(doc.virtualPDF?.pages.map(\.documentID) ?? []) where id != doc.id {
                if let source = database.getDocument(id: id) {
                    paths += [source.filePath, source.originalFilePath, source.virtualPDF?.basePDFPath].compactMap { $0 }
                }
            }
            let notes = try database.listPDFExtendedNotes(documentID: doc.id, studySetID: studySetID ?? "")
            paths += notes.flatMap { $0.blocks.compactMap(\.imagePath) }
            try AnnotatedPDFExporter.validateExportDestination(destination, protecting: paths)

            let folds: [PDFReadingFold]
            if let foldID {
                guard let fold = doc.pdfReadingFolds?.first(where: { $0.id == foldID }) else {
                    throw FoldedPDFExportError.unavailableFold
                }
                folds = [fold]
            } else {
                folds = doc.pdfReadingFolds ?? []
            }
            let excerpts: [Excerpt]
            let annotations: [PageAnnotation]
            var nodes: [MindMapNode] = []
            if let studySetID {
                guard let study = database.getStudySet(id: studySetID), !study.isTrashed, study.documentIDs.contains(doc.id) else {
                    throw FoldedPDFExportError.unavailableStudy
                }
                excerpts = database.listExcerpts(studySetID: study.id, documentID: doc.id)
                let layers = study.inkLayersByDocument?[doc.id] ?? .init()
                annotations = layers.annotationsForExport(database.listAnnotations(studySetID: study.id, documentID: doc.id))
                if excerpts.contains(where: { $0.rects.isEmpty }) { nodes = database.listNodes(studySetID: study.id) }
            } else {
                excerpts = database.listDocumentExcerpts(documentID: doc.id)
                annotations = (doc.inkLayers ?? .init()).annotationsForExport(database.listDocumentAnnotations(documentID: doc.id))
            }
            var byExcerpt: [String: MindMapNode] = [:]
            for node in nodes {
                if let id = node.excerptID { byExcerpt[id] = node }
                for id in node.mergedExcerptIDs { byExcerpt[id] = node }
            }
            return Content(document: doc, folds: folds, notes: Dictionary(grouping: notes, by: \.pageIndex),
                           placement: try PDFExtendedNotePlacement(database: database), excerpts: Dictionary(grouping: excerpts, by: \.pageIndex),
                           annotations: Dictionary(grouping: annotations, by: \.pageIndex),
                           nodeByID: Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) }), nodeByExcerptID: byExcerpt)
        }
        let path = content.document.filePath
        guard let source = PDFDocument(url: URL(fileURLWithPath: path)), !source.isLocked, source.pageCount > 0 else {
            throw AnnotatedPDFExportError.invalidPDFSource(path)
        }
        let pages = try plan(source: source, content: content, foldID: foldID)
        guard !pages.isEmpty else { throw AnnotatedPDFExportError.noPagesSelected }

        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".aexus-fold-\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: staging) }
        let pixels: (width: Int, height: Int)?
        if ext == "pdf" {
            try writePDF(pages, source: source, content: content, scale: scale, to: staging)
            pixels = nil
        } else {
            pixels = try writePNG(pages, source: source, content: content, scale: scale, to: staging)
        }
        try Task.checkCancellation()
        let bytes = try staging.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes > 0 else { throw AnnotatedPDFExportError.writeFailed(destination.path) }
        // Rename in the target directory publishes one complete file, including
        // when two exporters finish for the same destination concurrently.
        guard rename(staging.path, destination.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return FoldedPDFExportSummary(documentID: documentID, studySetID: studySetID, foldID: foldID,
                                      outputPath: destination.path, pageCount: pages.count,
                                      pixelWidth: pixels?.width, pixelHeight: pixels?.height, byteSize: Int64(bytes))
    }

    private static func plan(source: PDFDocument, content: Content, foldID: UUID?) throws -> [Page] {
        let layout = PDFReadingFoldLayout(folds: content.folds, pageCount: source.pageCount)
        var pages: [Page] = []
        for index in 0..<source.pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let page = source.page(at: index) else { throw AnnotatedPDFExportError.unreadablePage(index + 1) }
                let notes = content.notes[index] ?? []
                let plan = PDFExtendedPagePlan(page: page, pageIndex: index, folds: layout, notes: notes, onlyFoldID: foldID, placement: content.placement)
                guard !plan.slices.isEmpty || !plan.placements.isEmpty else { return }
                guard plan.size.width.isFinite, plan.size.height.isFinite, plan.size.width > 0, plan.size.height > 0 else {
                    throw AnnotatedPDFExportError.unreadablePage(index + 1)
                }
                pages.append(Page(sourceIndex: index, layout: ExtendedPDFExportPage(plan: plan, page: page, notes: notes)))
            }
        }
        return pages
    }

    private static func annotatedPage(_ index: Int, source: PDFDocument, content: Content) throws -> PDFPage {
        guard let original = source.page(at: index) else { throw AnnotatedPDFExportError.unreadablePage(index + 1) }
        let excerpts = content.excerpts[index] ?? []
        let ink = content.annotations[index] ?? []
        if excerpts.isEmpty && ink.isEmpty { return original }
        guard let page = original.copy() as? PDFPage else { throw AnnotatedPDFExportError.unreadablePage(index + 1) }
        _ = try AnnotatedPDFExporter.applyStandardAnnotations(
            to: page, pageExcerpts: excerpts, pageAnns: ink, nodeByID: content.nodeByID, nodeByExcerptID: content.nodeByExcerptID,
            options: .init(includeMarginColumn: false, includePopupNotes: false)
        )
        return page
    }

    private static func writePDF(_ pages: [Page], source: PDFDocument, content: Content,
                                 scale: CGFloat, to url: URL) throws {
        var box = CGRect(origin: .zero, size: pages[0].layout.size)
        let metadata: [CFString: Any] = [kCGPDFContextTitle: content.document.title, kCGPDFContextCreator: "Aexus MarginReader"]
        guard let output = CGContext(url as CFURL, mediaBox: &box, metadata as CFDictionary) else {
            throw AnnotatedPDFExportError.contextCreationFailed(url.path)
        }
        defer { output.closePDF() }
        for plan in pages {
            try Task.checkCancellation()
            try autoreleasepool {
                let page = try annotatedPage(plan.sourceIndex, source: source, content: content)
                var bounds = CGRect(origin: .zero, size: plan.layout.size)
                let boxData = withUnsafeBytes(of: &bounds) { Data($0) }
                output.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
                defer { output.endPDFPage() }
                try plan.layout.drawPDF(page, context: output, scale: scale)
            }
        }
    }

    private static func writePNG(_ pages: [Page], source: PDFDocument, content: Content,
                                 scale: CGFloat, to url: URL) throws -> (width: Int, height: Int) {
        let width = try pixelLength(pages.map { $0.layout.size.width }.max() ?? 0, scale: scale)
        var height = 0
        for page in pages {
            let rows = try pixelLength(page.layout.size.height, scale: scale)
            guard height <= Int(Int32.max) - rows else { throw FoldedPDFExportError.imageTooLarge }
            height += rows
        }
        try FoldedPNGWriter.write(to: url, width: width, height: height) { append in
            for plan in pages {
                try Task.checkCancellation()
                try autoreleasepool {
                    let page = try annotatedPage(plan.sourceIndex, source: source, content: content)
                    try renderCanvas(size: plan.layout.size, canvasWidth: width, scale: scale,
                                     paint: { plan.layout.drawBitmap(page, context: $0) }) { strip, _, _ in try append(strip) }
                }
            }
        }
        return (width, height)
    }

    static func pixelLength(_ points: CGFloat, scale: CGFloat) throws -> Int {
        let size = ceil(points * scale)
        guard size.isFinite, size >= 1, size <= CGFloat(Int32.max) else { throw FoldedPDFExportError.imageTooLarge }
        return Int(size)
    }

    static func renderStrips(page: PDFPage, slice: CGRect, canvasWidth: Int, scale: CGFloat,
                                     consume: (CGContext, Int, Int) throws -> Void) throws {
        guard canvasWidth <= 32_768 else { throw FoldedPDFExportError.imageTooLarge }
        try renderCanvas(size: slice.size, canvasWidth: canvasWidth, scale: scale, paint: { bitmap in
            bitmap.translateBy(x: -slice.minX, y: -slice.minY)
            bitmap.clip(to: slice)
            page.draw(with: .mediaBox, to: bitmap)
        }, consume: consume)
    }

    private static func renderCanvas(size: CGSize, canvasWidth: Int, scale: CGFloat,
                                     paint: (CGContext) -> Void,
                                     consume: (CGContext, Int, Int) throws -> Void) throws {
        let width = try pixelLength(size.width, scale: scale)
        let height = try pixelLength(size.height, scale: scale)
        let stride = canvasWidth * 4
        let rowsPerStrip = max(1, (8 * 1_024 * 1_024) / stride)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw FoldedPDFExportError.imageTooLarge }
        let flags = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        var row = 0
        while row < height {
            try Task.checkCancellation()
            let rows = min(rowsPerStrip, height - row)
            try autoreleasepool {
                guard let bitmap = CGContext(data: nil, width: canvasWidth, height: rows, bitsPerComponent: 8,
                                             bytesPerRow: stride, space: space, bitmapInfo: flags) else {
                    throw FoldedPDFExportError.imageTooLarge
                }
                bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
                bitmap.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: rows))
                bitmap.interpolationQuality = .high
                bitmap.translateBy(x: CGFloat((canvasWidth - width) / 2), y: -CGFloat(height - row - rows))
                bitmap.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
                paint(bitmap)
                try consume(bitmap, row, height)
            }
            row += rows
        }
    }
}
