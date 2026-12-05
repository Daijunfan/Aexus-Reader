import Foundation
import CoreGraphics
import CoreText
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import PDFKit
import Vision
import AppKit
import MarginCore
import ReaderEngine
import MindMapEngine

// MARK: - 0. Dual-Mode CLI <-> Live GUI Unix Socket Sync & Enum Parsers (`MarginCLISyncBridge`)

public enum MarginCLISyncBridge {
    public static func resolvedSocketPath(for cmd: MarginCLIParsedCommand) -> String {
        cmd.globals.sockPath.map(MarginCLIPaths.expand) ?? MarginCLIPaths.defaultSocketPath(env: cmd.env)
    }

    static func flushNotebookEditors(database: MarginDatabase, owner: NotebookVersionOwner? = nil, cmd: MarginCLIParsedCommand) throws {
        let request = IPCRequest(action: .flushNotebookEditors,
                                 studySetID: owner?.kind == .study ? owner?.id : nil,
                                 documentID: owner?.kind == .document ? owner?.id : nil,
                                 liveArgs: ["databasePath": database.databasePath])
        if let response = sendIfSocketOnline(request, cmd: cmd, timeoutMs: 4_000).response, !response.ok {
            throw MarginCLIError.executionFailed(response.message)
        }
    }

    @discardableResult
    public static func sendIfSocketOnline(
        _ request: IPCRequest,
        cmd: MarginCLIParsedCommand,
        timeoutMs: Int = 800
    ) -> (synced: Bool, response: IPCResponse?) {
        let sockPath = resolvedSocketPath(for: cmd)
        guard FileManager.default.fileExists(atPath: sockPath) else {
            return (false, nil)
        }
        if let resp = MarginIPCClient.send(request, socketPath: sockPath, timeoutMs: timeoutMs) {
            return (resp.ok, resp)
        }
        return (false, nil)
    }

    @discardableResult
    public static func notifyReload(db: MarginDatabase, cmd: MarginCLIParsedCommand) -> Bool {
        db.postDarwinChangedNotification()
        let (synced, _) = sendIfSocketOnline(IPCRequest(action: .reloadDatabase), cmd: cmd, timeoutMs: 600)
        return synced
    }

    public static func parseThemePreset(_ raw: String) -> ThemePreset? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = ThemePreset(rawValue: trimmed) { return exact }
        switch trimmed.lowercased() {
        case "light", "lightwhite", "white", "paper", "default", "浅色", "浅色白":
            return .lightWhite
        case "dark", "darkblack", "black", "night", "暗黑", "深色", "深色黑":
            return .darkBlack
        case "gray", "softgray", "grey", "灰色", "柔和灰":
            return .softGray
        case "sepia", "warmparchment", "parchment", "warm", "棕褐色", "羊皮纸", "暖黄羊皮纸":
            return .warmParchment
        case "green", "eyecaregreen", "eyecare", "绿色", "护眼绿":
            return .eyeCareGreen
        default:
            return nil
        }
    }

    public static func parseViewMode(_ raw: String) -> StudyViewMode? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = StudyViewMode(rawValue: trimmed) { return exact }
        switch trimmed.lowercased() {
        case "split", "splitdocandmindmap", "both", "mapdoc", "docmap", "脑图分屏":
            return .splitDocAndMindMap
        case "doc", "doconly", "reader", "readeronly", "阅读", "文档":
            return .docOnly
        case "map", "mindmap", "mindmaponly", "纯脑图":
            return .mindMapOnly
        case "docoutline", "splitdocandoutline", "文档大纲":
            return .splitDocAndOutline
        case "outline", "outlineonly", "大纲":
            return .outlineOnly
        case "review", "reviewmode", "flashcards", "flashcardreview", "srs", "复习":
            return .reviewMode
        default:
            return nil
        }
    }

    public static func parseSplitOrientation(_ raw: String) -> SplitOrientation? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = SplitOrientation(rawValue: trimmed) { return exact }
        switch trimmed.lowercased() {
        case "leftmaprightdoc", "mapleft", "rightleft", "rl", "classic", "mn4", "左脑图右文档":
            return .leftMapRightDoc
        case "leftdocrightmap", "docleft", "leftright", "lr", "horizontal", "左文档右脑图":
            return .leftDocRightMap
        case "topdocbottommap", "doctop", "topbottom", "tb", "vertical", "上文档下脑图":
            return .topDocBottomMap
        case "topmapbottomdoc", "maptop", "bottomtop", "bt", "上脑图下文档":
            return .topMapBottomDoc
        default:
            return nil
        }
    }

    public static func parseLayoutStyle(_ raw: String) -> MindMapLayoutStyle? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = MindMapLayoutStyle(rawValue: trimmed) { return exact }
        switch trimmed.lowercased() {
        case "treeright", "tree-right", "tree", "right", "classic", "经典脑图", "树状脑图":
            return .treeRight
        case "framework", "brace", "frame", "框架", "框架模式", "框架大纲":
            return .framework
        case "treedown", "tree-down", "down", "org", "vertical", "纵向架构", "组织架构树":
            return .treeDown
        case "radial", "star", "center", "放射发散", "发散导图":
            return .radial
        case "freeform", "free", "canvas", "manual", "自由画布", "自由排布":
            return .freeform
        default:
            return nil
        }
    }

    public static func parseColorIndex(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let n = Int(trimmed) {
            guard (0...15).contains(n) else { return nil }
            return n
        }
        if trimmed.count == 1, let hexIdx = Int(trimmed, radix: 16), (0...15).contains(hexIdx) {
            return hexIdx
        }
        switch trimmed {
        case "yellow", "lightyellow", "浅黄", "浅柠檬黄": return 0
        case "mint", "lightgreen", "green", "浅绿", "浅薄荷绿": return 1
        case "lightblue", "skyblue", "blue", "浅蓝", "浅天空蓝": return 2
        case "pink", "lightpink", "sakura", "浅粉", "浅樱花粉": return 3
        case "brightyellow", "gold", "亮黄": return 4
        case "brightgreen", "lime", "亮绿": return 5
        case "cyan", "brightcyan", "亮青": return 6
        case "red", "coral", "红", "红色": return 7
        case "orange", "amber", "橙", "橙色": return 8
        case "darkgreen", "forest", "深绿": return 9
        case "darkblue", "royal", "cobalt", "深蓝": return 10
        case "darkred", "crimson", "深红": return 11
        case "white", "ivory", "白", "白色": return 12
        case "lightgray", "silver", "浅灰": return 13
        case "darkgray", "gray", "grey", "slate", "深灰", "灰": return 14
        case "purple", "lilac", "violet", "紫", "浅紫", "丁香浅紫": return 15
        default: return nil
        }
    }

    /// Rescues a positional argument if a boolean-intended flag (not yet in `booleanOnlyFlags`) accidentally consumed it.
    public static func rescuePositionalFromBooleanFlags(
        cmd: MarginCLIParsedCommand,
        at index: Int,
        booleanFlagNames: [String]
    ) -> String? {
        if let pos = cmd.positional(index), !pos.isEmpty {
            return pos
        }
        let boolLiterals: Set<String> = ["true", "false", "1", "0", "yes", "no", "on", "off"]
        for name in booleanFlagNames {
            if let captured = cmd.flag(name), !captured.isEmpty, !boolLiterals.contains(captured.lowercased()) {
                return captured
            }
        }
        return nil
    }
}

// MARK: - 1. Document Metadata, Cover, Page Renderer, TOC & Apple Vision Offline OCR Engine

public enum MarginCLIDocInspector {
    public struct ImportedDocMeta: Sendable {
        public let title: String
        public let format: DocumentFormat
        public let pageCount: Int
        public let fileSize: Int64
        public let coverImagePath: String?
        public let pageTexts: [(Int, String)]
    }

    public struct RenderedPageResult: Codable, Sendable {
        public let documentID: String
        public let documentTitle: String
        public let pageIndex: Int
        public let pageNumber: Int
        public let theme: String
        public let scale: Double
        public let withAnnotations: Bool
        public let excerptOverlayCount: Int
        public let annotationOverlayCount: Int
        public let widthPixels: Int
        public let heightPixels: Int
        public let sizeBytes: Int64
        public let outputPath: String
    }

    public struct CoverOperationResult: Codable, Sendable {
        public let documentID: String
        public let documentTitle: String
        public let action: String
        public let coverImagePath: String
        public let outputPath: String
        public let widthPixels: Int
        public let heightPixels: Int
        public let sizeBytes: Int64
    }

    public static func inspectDocument(
        at fileURL: URL,
        docID: String,
        mediaDir: URL,
        extractPageTextsLimit: Int = 500
    ) throws -> ImportedDocMeta {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw MarginCLIError.notFound("Document file does not exist at path: \(fileURL.path)")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let format = DocumentFormat.detect(from: fileURL)
        let fallbackTitle = fileURL.deletingPathExtension().lastPathComponent

        switch format {
        case .media:
            _ = try MarginMediaDocument.inspectForImport(fileURL)
            return ImportedDocMeta(title: fallbackTitle, format: .media, pageCount: 1, fileSize: fileSize,
                                   coverImagePath: nil, pageTexts: [])
        case .pdf:
            guard let pdf = PDFDocument(url: fileURL) else {
                throw MarginCLIError.invalidInput("Unable to open PDF document: \(fileURL.path)")
            }
            let pageCount = max(1, pdf.pageCount)
            var title = fallbackTitle
            if let attrsDict = pdf.documentAttributes,
               let pdfTitle = attrsDict[PDFDocumentAttribute.titleAttribute] as? String,
               !pdfTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                title = pdfTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var coverPath: String? = nil
            if let firstPage = pdf.page(at: 0) {
                let coverURL = mediaDir.appendingPathComponent("cover_\(docID).png")
                if renderPDFPageToPNG(page: firstPage, maxDimension: 480, cropRect: nil, destinationURL: coverURL) {
                    coverPath = coverURL.path
                }
            }
            var pageTexts: [(Int, String)] = []
            let maxPages = min(pageCount, extractPageTextsLimit)
            for idx in 0..<maxPages {
                if let text = pdf.page(at: idx)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty {
                    pageTexts.append((idx, text))
                }
            }
            return ImportedDocMeta(
                title: title,
                format: .pdf,
                pageCount: pageCount,
                fileSize: fileSize,
                coverImagePath: coverPath,
                pageTexts: pageTexts
            )

        case .markdown:
            // A Markdown document is one reflowable page, matching the native reader.
            // Only the cover rasterizer samples text; indexing retains the complete body.
            let content = try UniversalDocumentConverter.decodeText(at: fileURL)
            var headingTitle = fallbackTitle
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("# ") {
                    let candidate = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    if !candidate.isEmpty {
                        headingTitle = candidate
                        break
                    }
                }
            }
            var coverPath: String? = nil
            let coverURL = mediaDir.appendingPathComponent("cover_\(docID).png")
            if let cg = renderSyntheticTextPageCGImage(title: headingTitle, body: content, pageIndex: 0, totalPages: 1, scale: 1.0, theme: .lightWhite),
               writeCGImageAsPNG(cg, to: coverURL) {
                coverPath = coverURL.path
            }
            let pageTexts: [(Int, String)] = content.isEmpty ? [] : [(0, content)]
            return ImportedDocMeta(
                title: headingTitle,
                format: .markdown,
                pageCount: 1,
                fileSize: fileSize,
                coverImagePath: coverPath,
                pageTexts: pageTexts
            )

        case .image:
            guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
                  CGImageSourceGetCount(source) > 0 else {
                throw MarginCLIError.invalidInput("Unable to open image document: \(fileURL.path)")
            }
            let pageCount = CGImageSourceGetCount(source)
            let coverURL = mediaDir.appendingPathComponent("cover_\(docID).png")
            var coverPath: String? = nil
            if let cover = orientedImageFrame(from: source, pageIndex: 0, maxDimension: 480),
               writeCGImageAsPNG(cover, to: coverURL) {
                coverPath = coverURL.path
            }
            return ImportedDocMeta(
                title: fallbackTitle,
                format: .image,
                pageCount: pageCount,
                fileSize: fileSize,
                coverImagePath: coverPath,
                pageTexts: []
            )

        case .epub:
            if let book = NativeEPUBParser.parseBook(at: fileURL) {
                var coverPath: String? = nil
                let coverURL = mediaDir.appendingPathComponent("cover_\(docID).png")
                if let covRel = book.coverImagePath,
                   let nsImg = book.archive.extractImage(at: covRel),
                   let tiff = nsImg.tiffRepresentation,
                   let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: coverURL, options: .atomic)
                    coverPath = coverURL.path
                } else if let cg = renderSyntheticTextPageCGImage(
                    title: unescapeXMLEntities(book.title),
                    body: book.sections.first?.plainText ?? "",
                    pageIndex: 0,
                    totalPages: max(1, book.sections.count),
                    scale: 1.0,
                    theme: .lightWhite
                ), writeCGImageAsPNG(cg, to: coverURL) {
                    coverPath = coverURL.path
                }
                return ImportedDocMeta(
                    title: unescapeXMLEntities(book.title),
                    format: .epub,
                    pageCount: max(1, book.sections.count),
                    fileSize: fileSize,
                    coverImagePath: coverPath,
                    pageTexts: book.sections.map { ($0.index, $0.plainText) }
                )
            }
            let epubInfo = inspectEPUBQuick(at: fileURL, fallbackTitle: fallbackTitle)
            let coverURL = mediaDir.appendingPathComponent("cover_\(docID).png")
            var coverPath: String? = nil
            if let cg = renderSyntheticTextPageCGImage(
                title: unescapeXMLEntities(epubInfo.title),
                body: epubInfo.chapters.first ?? "",
                pageIndex: 0,
                totalPages: max(1, epubInfo.chapters.count),
                scale: 1.0,
                theme: .lightWhite
            ), writeCGImageAsPNG(cg, to: coverURL) {
                coverPath = coverURL.path
            }
            return ImportedDocMeta(
                title: unescapeXMLEntities(epubInfo.title),
                format: .epub,
                pageCount: max(1, epubInfo.chapters.count),
                fileSize: fileSize,
                coverImagePath: coverPath,
                pageTexts: epubInfo.chapters.enumerated().map { ($0.offset, $0.element) }
            )
        }
    }

    public static func extractSinglePageRawText(for doc: MarginDocument, pageIndex: Int) -> String {
        let url = URL(fileURLWithPath: doc.filePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        switch doc.format {
        case .pdf:
            guard let pdf = PDFDocument(url: url),
                  pageIndex >= 0, pageIndex < pdf.pageCount,
                  let page = pdf.page(at: pageIndex) else { return "" }
            return (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        case .markdown:
            guard pageIndex == 0 else { return "" }
            return (try? UniversalDocumentConverter.decodeText(at: url)) ?? ""
        case .epub:
            if let book = NativeEPUBParser.parseBook(at: url),
               pageIndex >= 0, pageIndex < book.sections.count {
                return book.sections[pageIndex].plainText
            }
            let info = inspectEPUBQuick(at: url, fallbackTitle: doc.title)
            guard pageIndex >= 0, pageIndex < info.chapters.count else { return "" }
            return info.chapters[pageIndex]
        case .image, .media:
            return ""
        }
    }

    /// Resolves actual page media/canvas point dimensions `(width, height)` for coordinate normalization.
    public static func resolvePageBounds(for doc: MarginDocument, pageIndex: Int) -> CGRect {
        let url = URL(fileURLWithPath: doc.filePath)
        if doc.format == .pdf,
           let pdf = PDFDocument(url: url),
           pageIndex >= 0, pageIndex < pdf.pageCount,
           let page = pdf.page(at: pageIndex) {
            return page.bounds(for: .mediaBox)
        }
        if doc.format == .image,
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let bounds = orientedImageFrameBounds(in: source, pageIndex: pageIndex) {
            return bounds
        }
        return CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
    }

    /// Normalizes a `CodableRect` into `[0, 1]` page space if it isn't already normalized.
    public static func toNormalizedRect(_ rect: CodableRect, pageBounds: CGRect) -> CodableRect {
        if rect.isNormalized { return rect }
        let bw = max(1.0, Double(pageBounds.width))
        let bh = max(1.0, Double(pageBounds.height))
        let nx = max(0.0, min(1.0, (rect.x - Double(pageBounds.minX)) / bw))
        let ny = max(0.0, min(1.0, (rect.y - Double(pageBounds.minY)) / bh))
        let nw = max(0.001, min(1.0 - nx, rect.width / bw))
        let nh = max(0.001, min(1.0 - ny, rect.height / bh))
        return CodableRect(x: nx, y: ny, width: nw, height: nh, isNormalized: true)
    }

    /// High-DPI headless page renderer supporting all 4 formats, all 5 MarginNote 4 eye-care themes, and live excerpt/ink overlays.
    public static func renderDocumentPagePNG(
        doc: MarginDocument,
        pageIndex: Int,
        scale: CGFloat = 2.0,
        theme: ThemePreset = .lightWhite,
        withAnnotations: Bool = false,
        cropRect: CodableRect? = nil,
        studySetID: String? = nil,
        db: MarginDatabase,
        destinationURL: URL
    ) throws -> RenderedPageResult {
        let declaredPageCount = doc.format == .markdown ? 1 : max(1, doc.pageCount)
        // Image frame counts are checked against ImageIO below, including older
        // imports whose persisted metadata still reports only the first frame.
        guard pageIndex >= 0, doc.format == .image || pageIndex < declaredPageCount else {
            throw MarginCLIError.invalidInput("Page index \(pageIndex) out of range (0..<\(declaredPageCount)) for '\(doc.title)'.")
        }
        let clampedScale = max(0.5, min(4.0, scale))
        let url = URL(fileURLWithPath: doc.filePath)

        var baseCGImage: CGImage?
        var pageBounds = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        var effectivePageRect = pageBounds

        switch doc.format {
        case .media:
            throw MarginCLIError.invalidInput("Use the media timeline for audio or video frames.")
        case .pdf:
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw MarginCLIError.notFound("PDF file missing at \(url.path)")
            }
            guard let pdf = PDFDocument(url: url),
                  pageIndex < pdf.pageCount,
                  let page = pdf.page(at: pageIndex) else {
                throw MarginCLIError.invalidInput("Cannot open PDF page \(pageIndex) at \(url.path)")
            }
            pageBounds = page.bounds(for: .mediaBox)
            effectivePageRect = resolveTargetRect(bounds: pageBounds, cropRect: cropRect)
            baseCGImage = renderPDFPageToCGImage(page: page, scale: clampedScale, cropRect: cropRect)

        case .image:
            guard FileManager.default.fileExists(atPath: url.path),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw MarginCLIError.notFound("Image file missing or unreadable at \(url.path)")
            }
            let frameCount = CGImageSourceGetCount(source)
            guard pageIndex < frameCount else {
                throw MarginCLIError.invalidInput("Image frame index \(pageIndex) out of range (0..<\(frameCount)).")
            }
            guard let full = orientedImageFrame(from: source, pageIndex: pageIndex) else {
                throw MarginCLIError.executionFailed("Cannot decode image frame \(pageIndex) at \(url.path)")
            }
            pageBounds = CGRect(x: 0, y: 0, width: full.width, height: full.height)
            effectivePageRect = resolveTargetRect(bounds: pageBounds, cropRect: cropRect)
            if cropRect != nil {
                baseCGImage = full.cropping(to: imagePixelCropRect(
                    pageBounds: pageBounds, targetRect: effectivePageRect
                )) ?? full
            } else {
                baseCGImage = full
            }

        case .epub, .markdown:
            let text: String
            if doc.format == .markdown {
                // Legacy caches may contain only a former synthetic text chunk.
                text = try UniversalDocumentConverter.decodeText(at: url)
            } else {
                let cached = db.getDocumentPageText(documentID: doc.id, pageIndex: pageIndex)
                text = (cached?.rawText.isEmpty == false)
                    ? cached!.rawText
                    : extractSinglePageRawText(for: doc, pageIndex: pageIndex)
            }
            pageBounds = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
            effectivePageRect = resolveTargetRect(bounds: pageBounds, cropRect: cropRect)
            baseCGImage = renderSyntheticTextPageCGImage(
                title: doc.title,
                body: text,
                pageIndex: pageIndex,
                totalPages: declaredPageCount,
                scale: clampedScale,
                theme: .lightWhite
            )
            if let full = baseCGImage, cropRect != nil {
                let sx = CGFloat(full.width) / max(1, pageBounds.width)
                let sy = CGFloat(full.height) / max(1, pageBounds.height)
                let pxCrop = CGRect(
                    x: (effectivePageRect.minX - pageBounds.minX) * sx,
                    y: (pageBounds.maxY - effectivePageRect.maxY) * sy,
                    width: effectivePageRect.width * sx,
                    height: effectivePageRect.height * sy
                ).integral
                baseCGImage = full.cropping(to: pxCrop) ?? full
            }
        }

        guard var finalCG = baseCGImage else {
            throw MarginCLIError.executionFailed("Failed to rasterize page \(pageIndex) of '\(doc.title)'.")
        }

        // Apply 1:1 MarginNote 4 5-theme linear-sRGB paper filter before compositing vivid swatch annotations
        if theme != .lightWhite {
            let nsIn = NSImage(cgImage: finalCG, size: NSSize(width: finalCG.width, height: finalCG.height))
            let filteredNS = PDFThemeFilterPipeline.filteredImage(nsIn, for: theme, preserveImageColors: true)
            if let themedCG = filteredNS.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                finalCG = themedCG
            }
        }

        var excerptOverlayCount = 0
        var annotationOverlayCount = 0

        if withAnnotations {
            // Match the requested workspace scope: ordinary document renders use
            // standalone records; only an explicit study set reads study-owned marks.
            let pageExcerpts: [Excerpt]
            let pageAnnotations: [PageAnnotation]
            if let explicit = studySetID, !explicit.isEmpty {
                pageExcerpts = db.listExcerpts(studySetID: explicit, documentID: doc.id)
                    .filter { $0.pageIndex == pageIndex }
                pageAnnotations = db.listAnnotations(
                    studySetID: explicit, documentID: doc.id, pageIndex: pageIndex
                )
            } else {
                pageExcerpts = db.listDocumentExcerpts(documentID: doc.id)
                    .filter { $0.pageIndex == pageIndex }
                pageAnnotations = db.listDocumentAnnotations(
                    documentID: doc.id, pageIndex: pageIndex
                )
            }

            if !pageExcerpts.isEmpty || !pageAnnotations.isEmpty {
                let pw = finalCG.width
                let ph = finalCG.height
                let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                if let ctx = CGContext(
                    data: nil,
                    width: pw,
                    height: ph,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: srgb,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) {
                    ctx.draw(finalCG, in: CGRect(x: 0, y: 0, width: pw, height: ph))
                    let sx = CGFloat(pw) / max(1.0, effectivePageRect.width)
                    let sy = CGFloat(ph) / max(1.0, effectivePageRect.height)
                    ctx.saveGState()
                    ctx.scaleBy(x: sx, y: sy)
                    ctx.translateBy(x: -effectivePageRect.minX, y: -effectivePageRect.minY)

                    let isDark = (theme == .darkBlack)
                    for ex in pageExcerpts {
                        let swatch = MarginTokens.swatch(ex.colorIndex)
                        let rectsToDraw: [CGRect] = ex.rects.map { r in
                            if r.isNormalized {
                                return CGRect(
                                    x: pageBounds.minX + CGFloat(r.x) * pageBounds.width,
                                    y: pageBounds.minY + CGFloat(r.y) * pageBounds.height,
                                    width: max(6, CGFloat(r.width) * pageBounds.width),
                                    height: max(6, CGFloat(r.height) * pageBounds.height)
                                )
                            }
                            return r.cgRect
                        }
                        for r in rectsToDraw {
                            let fillAlpha = isDark ? 0.34 : 0.38
                            ctx.setFillColor(swatch.base.withOpacity(fillAlpha).cgColor)
                            let path = CGPath(roundedRect: r, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
                            ctx.addPath(path)
                            ctx.fillPath()
                            ctx.setStrokeColor(swatch.cardHeader.withOpacity(0.85).cgColor)
                            ctx.setLineWidth(1.2)
                            ctx.addPath(path)
                            ctx.strokePath()
                            excerptOverlayCount += 1
                        }
                    }

                    for ann in pageAnnotations {
                        let swatch = MarginTokens.swatch(ann.colorIndex)
                        let strokeColor = swatch.cardHeader.withOpacity(max(0.25, min(1.0, ann.opacity))).cgColor
                        ctx.setStrokeColor(strokeColor)
                        ctx.setLineWidth(max(1.0, CGFloat(ann.lineWidth)))
                        ctx.setLineCap(.round)
                        ctx.setLineJoin(.round)

                        let r: CGRect = ann.rect.isNormalized
                            ? CGRect(
                                x: pageBounds.minX + CGFloat(ann.rect.x) * pageBounds.width,
                                y: pageBounds.minY + CGFloat(ann.rect.y) * pageBounds.height,
                                width: CGFloat(ann.rect.width) * pageBounds.width,
                                height: CGFloat(ann.rect.height) * pageBounds.height
                            )
                            : ann.rect.cgRect

                        switch ann.kind {
                        case .inkPen, .highlighterStroke:
                            if ann.kind == .highlighterStroke {
                                ctx.setStrokeColor(swatch.base.withOpacity(0.42).cgColor)
                                ctx.setLineWidth(max(8.0, CGFloat(ann.lineWidth) * 3.0))
                            }
                            if let first = ann.points.first {
                                ctx.beginPath()
                                ctx.move(to: first.cgPoint)
                                for pt in ann.points.dropFirst() {
                                    ctx.addLine(to: pt.cgPoint)
                                }
                                ctx.strokePath()
                                annotationOverlayCount += 1
                            } else if r.width > 1 && r.height > 1 {
                                ctx.stroke(r)
                                annotationOverlayCount += 1
                            }
                        case .rect:
                            ctx.stroke(r)
                            annotationOverlayCount += 1
                        case .textbox:
                            ctx.setFillColor(swatch.base.withOpacity(0.16).cgColor)
                            ctx.fill(r)
                            ctx.stroke(r)
                            annotationOverlayCount += 1
                        case .ellipse:
                            ctx.strokeEllipse(in: r)
                            annotationOverlayCount += 1
                        case .line, .arrow:
                            if ann.points.count >= 2 {
                                ctx.beginPath()
                                ctx.move(to: ann.points[0].cgPoint)
                                ctx.addLine(to: ann.points[ann.points.count - 1].cgPoint)
                                ctx.strokePath()
                            } else {
                                ctx.beginPath()
                                ctx.move(to: CGPoint(x: r.minX, y: r.minY))
                                ctx.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                                ctx.strokePath()
                            }
                            annotationOverlayCount += 1
                        }
                    }

                    ctx.restoreGState()
                    if let composited = ctx.makeImage() {
                        finalCG = composited
                    }
                }
            }
        }

        guard writeCGImageAsPNG(finalCG, to: destinationURL) else {
            throw MarginCLIError.executionFailed("Failed to write PNG output to '\(destinationURL.path)'.")
        }
        let sizeBytes = (try? FileManager.default.attributesOfItem(atPath: destinationURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        return RenderedPageResult(
            documentID: doc.id,
            documentTitle: doc.title,
            pageIndex: pageIndex,
            pageNumber: pageIndex + 1,
            theme: theme.rawValue,
            scale: Double(clampedScale),
            withAnnotations: withAnnotations,
            excerptOverlayCount: excerptOverlayCount,
            annotationOverlayCount: annotationOverlayCount,
            widthPixels: finalCG.width,
            heightPixels: finalCG.height,
            sizeBytes: sizeBytes,
            outputPath: destinationURL.path
        )
    }

    /// Exports, regenerates, or replaces a document's cover PNG image.
    public static func manageDocumentCover(
        doc: inout MarginDocument,
        replaceFromPath: String?,
        exportToPath: String?,
        regenerate: Bool,
        pageIndex: Int = 0,
        maxDimension: CGFloat = 640,
        mediaDir: URL,
        db: MarginDatabase
    ) throws -> CoverOperationResult {
        let canonicalCoverURL = mediaDir.appendingPathComponent("cover_\(doc.id).png")
        var action = "inspected"

        if let srcRaw = replaceFromPath, !srcRaw.isEmpty {
            let srcPath = MarginCLIPaths.expand(srcRaw)
            let srcURL = URL(fileURLWithPath: srcPath)
            guard FileManager.default.fileExists(atPath: srcURL.path) else {
                throw MarginCLIError.notFound("Replacement cover image not found at: \(srcURL.path)")
            }
            guard let imgSrc = CGImageSourceCreateWithURL(srcURL as CFURL, nil),
                  let cg = orientedImageFrame(from: imgSrc, pageIndex: 0) else {
                throw MarginCLIError.invalidInput("Invalid image file for cover replacement: \(srcURL.path)")
            }
            guard writeCGImageAsPNG(cg, to: canonicalCoverURL) else {
                throw MarginCLIError.executionFailed("Failed to write cover PNG to \(canonicalCoverURL.path)")
            }
            doc.coverImagePath = canonicalCoverURL.path
            try db.upsertDocument(doc)
            action = "replaced"
        } else if regenerate || doc.coverImagePath == nil || !FileManager.default.fileExists(atPath: doc.coverImagePath ?? "") {
            var availablePages = doc.format == .markdown ? 1 : max(1, doc.pageCount)
            if doc.format == .image,
               let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: doc.filePath) as CFURL, nil) {
                availablePages = max(1, CGImageSourceGetCount(source))
            }
            let pIdx = max(0, min(availablePages - 1, pageIndex))
            let scale = max(1.0, min(3.0, maxDimension / 595.28))
            _ = try renderDocumentPagePNG(
                doc: doc,
                pageIndex: pIdx,
                scale: scale,
                theme: .lightWhite,
                withAnnotations: false,
                cropRect: nil,
                studySetID: nil,
                db: db,
                destinationURL: canonicalCoverURL
            )
            doc.coverImagePath = canonicalCoverURL.path
            try db.upsertDocument(doc)
            action = regenerate ? "regenerated" : "generated"
        }

        let activeCoverPath = doc.coverImagePath ?? canonicalCoverURL.path
        let outPath: String
        if let expRaw = exportToPath, !expRaw.isEmpty {
            let expanded = MarginCLIPaths.expand(expRaw)
            let dstURL = URL(fileURLWithPath: expanded)
            try FileManager.default.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if dstURL.standardizedFileURL.path != URL(fileURLWithPath: activeCoverPath).standardizedFileURL.path {
                if FileManager.default.fileExists(atPath: dstURL.path) {
                    try FileManager.default.removeItem(at: dstURL)
                }
                try FileManager.default.copyItem(at: URL(fileURLWithPath: activeCoverPath), to: dstURL)
            }
            outPath = dstURL.path
            if action == "inspected" { action = "exported" }
        } else {
            outPath = activeCoverPath
        }

        var w = 0
        var h = 0
        if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: outPath) as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        }
        let sizeBytes = (try? FileManager.default.attributesOfItem(atPath: outPath)[.size] as? NSNumber)?.int64Value ?? 0
        return CoverOperationResult(
            documentID: doc.id,
            documentTitle: doc.title,
            action: action,
            coverImagePath: activeCoverPath,
            outputPath: outPath,
            widthPixels: w,
            heightPixels: h,
            sizeBytes: sizeBytes
        )
    }

    public static func extractTOC(for doc: MarginDocument) throws -> [TOCItem] {
        let url = URL(fileURLWithPath: doc.filePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MarginCLIError.notFound("Document file missing at \(url.path)")
        }
        switch doc.format {
        case .pdf:
            guard let pdf = PDFDocument(url: url) else {
                throw MarginCLIError.invalidInput("Cannot open PDF at \(url.path)")
            }
            guard let root = pdf.outlineRoot else { return [] }
            return convertPDFOutlineChildren(of: root, in: pdf, level: 0)

        case .markdown:
            let text = try UniversalDocumentConverter.decodeText(at: url)
            var items: [TOCItem] = []
            var codeFence: Character?
            var codeFenceLength = 0
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if let marker = trimmed.first, marker == "`" || marker == "~" {
                    let length = trimmed.prefix { $0 == marker }.count
                    if length >= 3 {
                        if codeFence == nil {
                            codeFence = marker
                            codeFenceLength = length
                        } else if codeFence == marker, length >= codeFenceLength,
                                  trimmed.dropFirst(length).trimmingCharacters(in: .whitespaces).isEmpty {
                            codeFence = nil
                            codeFenceLength = 0
                        }
                        continue
                    }
                }
                guard codeFence == nil, trimmed.hasPrefix("#") else { continue }
                let hashes = trimmed.prefix { $0 == "#" }.count
                guard hashes >= 1 && hashes <= 6 else { continue }
                let suffix = trimmed.dropFirst(hashes)
                guard suffix.first?.isWhitespace == true else { continue }
                let title = suffix.trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty else { continue }
                items.append(TOCItem(title: title, pageIndex: 0, level: hashes - 1))
            }
            return items

        case .epub:
            if let book = NativeEPUBParser.parseBook(at: url), !book.toc.isEmpty {
                return book.toc
            }
            let info = inspectEPUBQuick(at: url, fallbackTitle: doc.title)
            return info.chapterTitles.enumerated().map { idx, title in
                TOCItem(title: unescapeXMLEntities(title), pageIndex: idx, level: 0)
            }

        case .image:
            return [TOCItem(title: doc.title, pageIndex: 0, level: 0)]
        case .media:
            return []
        }
    }

    private static func convertPDFOutlineChildren(of parent: PDFOutline, in pdf: PDFDocument, level: Int) -> [TOCItem] {
        var result: [TOCItem] = []
        for i in 0..<parent.numberOfChildren {
            guard let child = parent.child(at: i) else { continue }
            let label = (child.label ?? "Section \(i + 1)").trimmingCharacters(in: .whitespacesAndNewlines)
            var pageIdx = 0
            if let destPage = child.destination?.page {
                let idx = pdf.index(for: destPage)
                if idx != NSNotFound { pageIdx = idx }
            } else if let actionGoTo = child.action as? PDFActionGoTo, let destPage = actionGoTo.destination.page {
                let idx = pdf.index(for: destPage)
                if idx != NSNotFound { pageIdx = idx }
            }
            let sub = convertPDFOutlineChildren(of: child, in: pdf, level: level + 1)
            result.append(TOCItem(title: label.isEmpty ? "Untitled" : label, pageIndex: pageIdx, level: level, children: sub))
        }
        return result
    }

    public static func runVisionOCR(
        doc: MarginDocument,
        pageIndex: Int,
        cropRect: CodableRect?,
        languages: [String] = ["zh-Hans", "zh-Hant", "en-US"],
        saveCropTo mediaDir: URL? = nil
    ) throws -> (recognizedText: String, croppedImagePath: String?) {
        let fileURL = URL(fileURLWithPath: doc.filePath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw MarginCLIError.notFound("Document file not found: \(fileURL.path)")
        }

        var cgImg: CGImage?
        var savedPath: String? = nil

        if doc.format == .pdf {
            guard let pdf = PDFDocument(url: fileURL) else {
                throw MarginCLIError.invalidInput("Cannot open PDF: \(fileURL.path)")
            }
            guard pageIndex >= 0 && pageIndex < pdf.pageCount, let page = pdf.page(at: pageIndex) else {
                throw MarginCLIError.invalidInput("Page index \(pageIndex) out of bounds (0..<\(pdf.pageCount)).")
            }
            cgImg = renderPDFPageToCGImage(page: page, scale: 2.5, cropRect: cropRect)
            if let cg = cgImg, let dir = mediaDir {
                let outURL = dir.appendingPathComponent("ocr_\(UUID().uuidString).png")
                if writeCGImageAsPNG(cg, to: outURL) {
                    savedPath = outURL.path
                }
            }
        } else if doc.format == .image {
            guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else {
                throw MarginCLIError.invalidInput("Cannot open image: \(fileURL.path)")
            }
            let frameCount = CGImageSourceGetCount(source)
            guard pageIndex >= 0, pageIndex < frameCount else {
                throw MarginCLIError.invalidInput("Image frame index \(pageIndex) out of bounds (0..<\(frameCount)).")
            }
            cgImg = orientedImageFrame(from: source, pageIndex: pageIndex)
            if let full = cgImg, cropRect != nil {
                let bounds = CGRect(x: 0, y: 0, width: full.width, height: full.height)
                let target = resolveTargetRect(bounds: bounds, cropRect: cropRect)
                cgImg = full.cropping(to: imagePixelCropRect(pageBounds: bounds, targetRect: target)) ?? full
            }
            if let cg = cgImg, let dir = mediaDir {
                let outURL = dir.appendingPathComponent("ocr_\(UUID().uuidString).png")
                if writeCGImageAsPNG(cg, to: outURL) {
                    savedPath = outURL.path
                }
            }
        } else {
            if doc.format == .markdown, pageIndex != 0 {
                throw MarginCLIError.invalidInput("Markdown is one reflowable page; page index must be 0.")
            }
            let content = extractSinglePageRawText(for: doc, pageIndex: pageIndex)
            return (normalizeMathSymbols(in: content), nil)
        }

        guard let targetCGImage = cgImg else {
            throw MarginCLIError.executionFailed("Failed to rasterize page \(pageIndex) for Vision OCR.")
        }

        var observations: [VNRecognizedTextObservation] = []
        var visionErr: Error?
        let request = VNRecognizeTextRequest { req, err in
            if let err {
                visionErr = err
                return
            }
            observations = (req.results as? [VNRecognizedTextObservation]) ?? []
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages.isEmpty ? ["zh-Hans", "zh-Hant", "en-US"] : languages

        let handler = VNImageRequestHandler(cgImage: targetCGImage, options: [:])
        try handler.perform([request])
        if let visionErr {
            throw MarginCLIError.executionFailed("Vision OCR failed: \(visionErr.localizedDescription)")
        }

        let sorted = observations.sorted { a, b in
            let dy = abs(a.boundingBox.midY - b.boundingBox.midY)
            if dy > 0.016 {
                return a.boundingBox.midY > b.boundingBox.midY
            }
            return a.boundingBox.minX < b.boundingBox.minX
        }

        let lines = sorted.compactMap { $0.topCandidates(1).first?.string }
        let merged = normalizeMathSymbols(in: lines.joined(separator: "\n"))
        return (merged, savedPath)
    }

    public static func normalizeMathSymbols(in raw: String) -> String {
        var text = raw
        let replacements: [(String, String)] = [
            ("<=", "≤"), (">=", "≥"), ("!=", "≠"), ("->", "→"), ("<-", "←"), ("<=>", "⇔"),
            ("+-", "±"), ("\\infty", "∞"), ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"),
            ("\\delta", "δ"), ("\\lambda", "λ"), ("\\sigma", "σ"), ("\\theta", "θ"), ("\\pi", "π")
        ]
        for (k, v) in replacements {
            text = text.replacingOccurrences(of: k, with: v)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Pixel dimensions after applying the selected frame's EXIF orientation.
    /// Metadata inspection does not decode every frame of a multipage image.
    private static func orientedImageFrameBounds(in source: CGImageSource, pageIndex: Int) -> CGRect? {
        guard pageIndex >= 0, pageIndex < CGImageSourceGetCount(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, pageIndex, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapsAxes = (5...8).contains(orientation)
        return CGRect(x: 0, y: 0, width: swapsAxes ? height : width, height: swapsAxes ? width : height)
    }

    /// Transform orientation once so rendering, cropping and OCR share upright pixels.
    /// Without a size limit, the selected frame retains its source pixel dimensions.
    private static func orientedImageFrame(
        from source: CGImageSource,
        pageIndex: Int,
        maxDimension: Int? = nil
    ) -> CGImage? {
        guard let bounds = orientedImageFrameBounds(in: source, pageIndex: pageIndex) else { return nil }
        let sourceMaxDimension = max(bounds.width, bounds.height)
        guard sourceMaxDimension < CGFloat(Int.max) else { return nil }
        let fullDimension = max(1, Int(ceil(sourceMaxDimension)))
        let targetDimension = min(fullDimension, max(1, maxDimension ?? fullDimension))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetDimension,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, pageIndex, options as CFDictionary)
    }

    /// Document rectangles use a bottom-left origin; CGImage crops use top-left pixels.
    private static func imagePixelCropRect(pageBounds: CGRect, targetRect: CGRect) -> CGRect {
        CGRect(
            x: targetRect.minX - pageBounds.minX,
            y: pageBounds.maxY - targetRect.maxY,
            width: targetRect.width,
            height: targetRect.height
        ).integral.intersection(CGRect(origin: .zero, size: pageBounds.size))
    }

    private static func resolveTargetRect(bounds: CGRect, cropRect: CodableRect?) -> CGRect {
        guard let crop = cropRect else { return bounds }
        let requested: CGRect
        if crop.isNormalized {
            requested = CGRect(
                x: bounds.minX + CGFloat(crop.x) * bounds.width,
                y: bounds.minY + CGFloat(crop.y) * bounds.height,
                width: max(4, CGFloat(crop.width) * bounds.width),
                height: max(4, CGFloat(crop.height) * bounds.height)
            )
        } else {
            requested = crop.cgRect
        }
        let clipped = requested.intersection(bounds)
        return clipped.isNull || clipped.isEmpty ? bounds : clipped
    }

    public static func renderPDFPageToCGImage(page: PDFPage, scale: CGFloat = 2.0, cropRect: CodableRect? = nil) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let targetPageRect = resolveTargetRect(bounds: bounds, cropRect: cropRect)

        let pixelW = max(8, Int(ceil(targetPageRect.width * scale)))
        let pixelH = max(8, Int(ceil(targetPageRect.height * scale)))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -targetPageRect.minX, y: -targetPageRect.minY)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    private static func renderSyntheticTextPageCGImage(
        title: String,
        body: String,
        pageIndex: Int,
        totalPages: Int,
        scale: CGFloat,
        theme: ThemePreset
    ) -> CGImage? {
        let pageW: CGFloat = 595.28
        let pageH: CGFloat = 841.89
        let pw = max(64, Int(ceil(pageW * scale)))
        let ph = max(64, Int(ceil(pageH * scale)))
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pw,
            height: ph,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let paper = PDFThemeFilterPipeline.paperBackgroundRGBA(for: theme)
        let palette = MarginTokens.palette(for: theme)
        ctx.setFillColor(paper.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
        ctx.scaleBy(x: scale, y: scale)

        // Accent book header band
        ctx.setFillColor(palette.accent.withOpacity(0.14).cgColor)
        ctx.fill(CGRect(x: 42, y: pageH - 86, width: pageW - 84, height: 34))

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 16),
            .foregroundColor: palette.primaryText.nsColor
        ]
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: palette.primaryText.nsColor
        ]
        let footerAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: palette.mutedText.nsColor
        ]

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let cleanTitle = String(title.prefix(64)) as NSString
        cleanTitle.draw(in: CGRect(x: 52, y: pageH - 80, width: pageW - 104, height: 24), withAttributes: titleAttrs)
        let cleanBody = String(body.prefix(1800)) as NSString
        cleanBody.draw(in: CGRect(x: 52, y: 64, width: pageW - 104, height: pageH - 168), withAttributes: bodyAttrs)
        let footer = "P.\(pageIndex + 1) / \(max(1, totalPages))" as NSString
        footer.draw(in: CGRect(x: 52, y: 28, width: 200, height: 18), withAttributes: footerAttrs)
        NSGraphicsContext.restoreGraphicsState()

        return ctx.makeImage()
    }

    public static func renderPDFPageToPNG(page: PDFPage, maxDimension: CGFloat, cropRect: CodableRect?, destinationURL: URL) -> Bool {
        let bounds = page.bounds(for: .mediaBox)
        let maxSide = max(bounds.width, bounds.height, 1)
        let scale = cropRect == nil ? max(1.0, maxDimension / maxSide) : 2.2
        guard let cg = renderPDFPageToCGImage(page: page, scale: scale, cropRect: cropRect) else { return false }
        return writeCGImageAsPNG(cg, to: destinationURL)
    }

    public static func writeCGImageAsPNG(_ cgImage: CGImage, to url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        return CGImageDestinationFinalize(dest)
    }

    private static func unescapeXMLEntities(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&amp;", with: "&")
           .replacingOccurrences(of: "&lt;", with: "<")
           .replacingOccurrences(of: "&gt;", with: ">")
           .replacingOccurrences(of: "&quot;", with: "\"")
           .replacingOccurrences(of: "&apos;", with: "'")
    }

    private static func inspectEPUBQuick(at url: URL, fallbackTitle: String) -> (title: String, chapterTitles: [String], chapters: [String]) {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("margin_epub_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-qq", "-o", url.path, "-d", tmpDir.path]
        try? proc.run()
        proc.waitUntilExit()

        var title = fallbackTitle
        var chapterTitles: [String] = []
        var chapters: [String] = []

        if let enumerator = FileManager.default.enumerator(at: tmpDir, includingPropertiesForKeys: nil) {
            var htmlFiles: [URL] = []
            for case let f as URL in enumerator {
                let ext = f.pathExtension.lowercased()
                if ext == "opf", let opf = try? String(contentsOf: f, encoding: .utf8) {
                    if let range = opf.range(of: "<dc:title[^>]*>(.*?)</dc:title>", options: .regularExpression) {
                        let raw = String(opf[range]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                        if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                } else if ["xhtml", "html", "htm"].contains(ext) {
                    htmlFiles.append(f)
                }
            }
            htmlFiles.sort { $0.path < $1.path }
            for hf in htmlFiles {
                if let raw = try? String(contentsOf: hf, encoding: .utf8) {
                    let stripped = raw
                        .replacingOccurrences(of: "<script[\\s\\S]*?</script>", with: " ", options: .regularExpression)
                        .replacingOccurrences(of: "<style[\\s\\S]*?</style>", with: " ", options: .regularExpression)
                        .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !stripped.isEmpty {
                        chapterTitles.append(hf.deletingPathExtension().lastPathComponent)
                        chapters.append(stripped)
                    }
                }
            }
        }
        return (title, chapterTitles, chapters)
    }
}

// MARK: - 2. Deterministic 5-Style MindMap Layout Engine

public enum MarginCLILayoutEngine {
    public static func applyLayout(nodes: [MindMapNode], style: MindMapLayoutStyle) -> [MindMapNode] {
        guard !nodes.isEmpty, style != .freeform else { return nodes }
        return MindMapEngineServices.computeLayout(style: style, nodes: nodes)
    }
}
