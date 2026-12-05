import Foundation
import CoreGraphics
import AppKit
import PDFKit
import Vision
import ImageIO
import MarginCore

// MARK: - Structured OCR Models

public struct OCRBlock: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var text: String
    public var rawText: String
    public var confidence: Float
    /// Normalized [0, 1] bounding box in Vision / PDF bottom-left origin coordinate space
    public var normalizedBox: CodableRect
    /// Exact bounding box in PDF page point space (origin bottom-left)
    public var pdfRect: CodableRect

    public init(
        id: String = UUID().uuidString,
        text: String,
        rawText: String,
        confidence: Float,
        normalizedBox: CodableRect,
        pdfRect: CodableRect
    ) {
        self.id = id
        self.text = text
        self.rawText = rawText
        self.confidence = confidence
        self.normalizedBox = normalizedBox
        self.pdfRect = pdfRect
    }
}

public struct OCRPageResult: Codable, Hashable, Sendable {
    public var pageIndex: Int
    public var fullText: String
    public var blocks: [OCRBlock]
    public var croppedImagePath: String?
    public var elapsedMs: Double

    public init(
        pageIndex: Int,
        fullText: String,
        blocks: [OCRBlock],
        croppedImagePath: String? = nil,
        elapsedMs: Double = 0
    ) {
        self.pageIndex = pageIndex
        self.fullText = fullText
        self.blocks = blocks
        self.croppedImagePath = croppedImagePath
        self.elapsedMs = elapsedMs
    }
}

public enum VisionOCRError: Error, LocalizedError {
    case documentNotFound(String)
    case pageOutOfBounds(Int)
    case rasterizationFailed
    case imageLoadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .documentNotFound(let p): return "无法打开文档进行离线 OCR：\(p)"
        case .pageOutOfBounds(let idx): return "页码越界：P.\(idx + 1)"
        case .rasterizationFailed: return "高分位图光栅化失败"
        case .imageLoadFailed(let p): return "无法读取图像文件：\(p)"
        }
    }
}

// MARK: - Bounded Background Concurrency Gate (Prevents CGPDFDocument Lock Contention)

private actor OCRConcurrencyLimiter {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private let limit: Int
    private var active = 0
    private var waiters: [Waiter] = []

    init(limit: Int = 2) {
        self.limit = max(1, limit)
    }

    /// A successful return owns one permit even if cancellation races admission.
    /// The caller must release that permit before throwing for cancellation.
    func acquire() async throws {
        try Task.checkCancellation()
        if active < limit {
            active += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append(Waiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    func release() {
        if !waiters.isEmpty {
            // Transfer the existing permit instead of incrementing the active count.
            waiters.removeFirst().continuation.resume(returning: ())
        } else {
            active = max(0, active - 1)
        }
    }
}

// MARK: - Native Offline Apple Vision OCR + Math Heuristic Engine

public enum VisionOCREngine {
    public static let defaultLanguages: [String] = ["zh-Hans", "zh-Hant", "en-US"]
    private static let limiter = OCRConcurrencyLimiter(limit: 2)

    /// Restores mathematical symbols, Greek operators, super/subscript notation, and de-hyphenated academic lines
    /// across raw multi-line Vision OCR output.
    public static func restoreMathAndSymbols(in raw: String) -> String {
        let lines = raw
            .components(separatedBy: .newlines)
            .map { VisionMathPostProcessor.normalizeMathSymbols(in: $0) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "" }
        var result = lines[0]
        for next in lines.dropFirst() {
            if result.hasSuffix("-"),
               let before = result.dropLast().last, before.isASCII && before.isLetter,
               let first = next.first, first.isASCII && first.isLowercase {
                result.removeLast()
                result += next
            } else {
                result += "\n" + next
            }
        }
        return result
    }

    /// Drop-in high-accuracy offline OCR on a PDF page or crop rectangle.
    /// Coordinates in `cropRect` are in PDF page points (`isNormalized == false`, bottom-left origin)
    /// or normalized `[0, 1]` bottom-left page space (`isNormalized == true`).
    public static func performOfflineOCR(
        filePath: String,
        pageIndex: Int,
        cropRect: CodableRect? = nil,
        scale: CGFloat = 3.0
    ) throws -> (recognizedText: String, croppedImagePath: String?) {
        let res = try recognizePage(
            filePath: filePath,
            pageIndex: pageIndex,
            cropRect: cropRect,
            lassoNormalizedPoints: nil,
            scale: scale,
            accurate: true,
            saveSnapshot: cropRect != nil
        )
        return (res.fullText, res.croppedImagePath)
    }

    /// Full-featured synchronous page/region OCR supporting both rectangular and freehand lasso masks.
    /// Uses an isolated local `PDFDocument` instance so main-thread `PDFView` never experiences CGPDF lock stalls.
    public static func recognizePage(
        filePath: String,
        pageIndex: Int,
        cropRect: CodableRect? = nil,
        lassoNormalizedPoints: [CodablePoint]? = nil,
        scale: CGFloat = 3.0,
        accurate: Bool = true,
        saveSnapshot: Bool = false,
        mediaDirectoryURL: URL? = nil
    ) throws -> OCRPageResult {
        try Task.checkCancellation()
        let t0 = CFAbsoluteTimeGetCurrent()
        let url = URL(fileURLWithPath: (filePath as NSString).expandingTildeInPath)
        let format = DocumentFormat.detect(from: url)

        if format == .image {
            return try recognizeImage(
                at: url.path,
                cropRect: cropRect,
                accurate: accurate,
                saveSnapshot: saveSnapshot,
                mediaDirectoryURL: mediaDirectoryURL,
                pageIndex: pageIndex,
                lassoNormalizedPoints: lassoNormalizedPoints
            )
        }

        if format == .epub || format == .markdown {
            guard let renderedCG = rasterizeTextDocumentRegion(
                url: url,
                format: format,
                pageIndex: pageIndex,
                cropRect: cropRect,
                lassoNormalizedPoints: lassoNormalizedPoints,
                scale: scale
            ) else {
                throw VisionOCRError.rasterizationFailed
            }
            return try recognizeCGImage(
                renderedCG,
                pageIndex: pageIndex,
                accurate: accurate,
                saveSnapshot: saveSnapshot,
                mediaDirectoryURL: mediaDirectoryURL
            )
        }

        guard let pdf = PDFDocument(url: url) else {
            throw VisionOCRError.documentNotFound(filePath)
        }
        guard pageIndex >= 0, pageIndex < pdf.pageCount, let page = pdf.page(at: pageIndex) else {
            throw VisionOCRError.pageOutOfBounds(pageIndex)
        }

        let mediaBounds = nativeMediaBounds(for: page)
        let targetPDFRect = resolveTargetPDFRect(cropRect: cropRect, mediaBounds: mediaBounds)

        guard let raster = rasterizePDFRegion(
            page: page,
            mediaBounds: mediaBounds,
            targetPDFRect: targetPDFRect,
            lassoPointsInPDF: resolveLassoPDFPoints(lassoNormalizedPoints, mediaBounds: mediaBounds),
            scale: scale
        ) else {
            try Task.checkCancellation()
            throw VisionOCRError.rasterizationFailed
        }

        let cgImage = raster.image
        let displayBounds = raster.displayBounds
        let displayToPage = raster.pageToDisplay.inverted()
        let rawObservations = try runVisionTextRequest(on: cgImage, accurate: accurate)
        let blocks: [OCRBlock] = rawObservations.compactMap { obs in
            guard let candidate = obs.topCandidates(1).first else { return nil }
            let bbox = obs.boundingBox
            let displayBox = CGRect(
                x: displayBounds.minX + bbox.minX * displayBounds.width,
                y: displayBounds.minY + bbox.minY * displayBounds.height,
                width: bbox.width * displayBounds.width,
                height: bbox.height * displayBounds.height
            )
            let nativeBox = displayBox.applying(displayToPage).intersection(targetPDFRect)
            guard isUsableRegion(nativeBox) else { return nil }
            let normInPage = CodableRect(
                x: Double((nativeBox.minX - mediaBounds.minX) / mediaBounds.width),
                y: Double((nativeBox.minY - mediaBounds.minY) / mediaBounds.height),
                width: Double(nativeBox.width / mediaBounds.width),
                height: Double(nativeBox.height / mediaBounds.height),
                isNormalized: true
            )
            let cleaned = VisionMathPostProcessor.normalizeMathSymbols(in: candidate.string)
            return OCRBlock(
                text: cleaned,
                rawText: candidate.string,
                confidence: candidate.confidence,
                normalizedBox: normInPage,
                pdfRect: CodableRect(nativeBox, isNormalized: false)
            )
        }

        // Persist native page geometry, but reconstruct text in the same upright
        // coordinates that Vision saw; rotated native Y is not reading order.
        let displayBlocks = blocks.map { block -> OCRBlock in
            var displayBlock = block
            displayBlock.pdfRect = CodableRect(
                block.pdfRect.cgRect.applying(raster.pageToDisplay), isNormalized: false
            )
            return displayBlock
        }
        let reconstructed = VisionMathPostProcessor.reconstructAcademicText(
            blocks: displayBlocks,
            regionBounds: displayBounds,
            isFullPage: cropRect == nil
        )
        let savedPath = try saveRecognitionSnapshot(
            cgImage,
            enabled: saveSnapshot,
            prefix: lassoNormalizedPoints != nil ? "lasso_crop" : "rect_crop",
            mediaDirectoryURL: mediaDirectoryURL
        )
        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        return OCRPageResult(
            pageIndex: pageIndex,
            fullText: reconstructed,
            blocks: blocks,
            croppedImagePath: savedPath,
            elapsedMs: elapsed
        )
    }

    /// Recognizes text & math formulas directly from a standalone image file (PNG/JPG/HEIC/TIFF/WebP).
    public static func recognizeImage(
        at imagePath: String,
        cropRect: CodableRect? = nil,
        accurate: Bool = true,
        saveSnapshot: Bool = false,
        mediaDirectoryURL: URL? = nil,
        pageIndex: Int = 0,
        lassoNormalizedPoints: [CodablePoint]? = nil
    ) throws -> OCRPageResult {
        try Task.checkCancellation()
        let t0 = CFAbsoluteTimeGetCurrent()
        let url = URL(fileURLWithPath: (imagePath as NSString).expandingTildeInPath)
        let fullCG = try decodeOrientedImage(at: url, pageIndex: pageIndex)
        guard let region = imageRegion(
            from: fullCG, cropRect: cropRect, lassoNormalizedPoints: lassoNormalizedPoints
        ) else {
            try Task.checkCancellation()
            throw VisionOCRError.rasterizationFailed
        }
        let imgW = CGFloat(fullCG.width)
        let imgH = CGFloat(fullCG.height)
        let targetCG = region.image
        let regionBounds = region.bounds
        try Task.checkCancellation()

        let observations = try runVisionTextRequest(on: targetCG, accurate: accurate)
        let blocks: [OCRBlock] = observations.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let b = obs.boundingBox
            let px = regionBounds.minX + b.minX * regionBounds.width
            let py = regionBounds.minY + b.minY * regionBounds.height
            let pw = b.width * regionBounds.width
            let ph = b.height * regionBounds.height
            let cleaned = VisionMathPostProcessor.normalizeMathSymbols(in: top.string)
            return OCRBlock(
                text: cleaned,
                rawText: top.string,
                confidence: top.confidence,
                normalizedBox: CodableRect(
                    x: Double(px / max(1, imgW)),
                    y: Double(py / max(1, imgH)),
                    width: Double(pw / max(1, imgW)),
                    height: Double(ph / max(1, imgH)),
                    isNormalized: true
                ),
                pdfRect: CodableRect(CGRect(x: px, y: py, width: pw, height: ph), isNormalized: false)
            )
        }

        let text = VisionMathPostProcessor.reconstructAcademicText(
            blocks: blocks,
            regionBounds: regionBounds,
            isFullPage: cropRect == nil
        )
        let savedPath = try saveRecognitionSnapshot(
            targetCG, enabled: saveSnapshot, prefix: "img_ocr_crop", mediaDirectoryURL: mediaDirectoryURL
        )
        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        return OCRPageResult(
            pageIndex: pageIndex,
            fullText: text,
            blocks: blocks,
            croppedImagePath: savedPath,
            elapsedMs: elapsed
        )
    }

    /// Recognizes text & math formulas directly from an in-memory CGImage (e.g. rasterized EPUB / Markdown / Canvas subrect).
    public static func recognizeCGImage(
        _ cgImage: CGImage,
        pageIndex: Int = 0,
        accurate: Bool = true,
        saveSnapshot: Bool = false,
        mediaDirectoryURL: URL? = nil
    ) throws -> OCRPageResult {
        try Task.checkCancellation()
        let t0 = CFAbsoluteTimeGetCurrent()
        let imgW = CGFloat(max(1, cgImage.width))
        let imgH = CGFloat(max(1, cgImage.height))
        let regionBounds = CGRect(x: 0, y: 0, width: imgW, height: imgH)

        let observations = try runVisionTextRequest(on: cgImage, accurate: accurate)
        let blocks: [OCRBlock] = observations.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let b = obs.boundingBox
            let px = b.minX * imgW
            let py = b.minY * imgH
            let pw = b.width * imgW
            let ph = b.height * imgH
            let cleaned = VisionMathPostProcessor.normalizeMathSymbols(in: top.string)
            return OCRBlock(
                text: cleaned,
                rawText: top.string,
                confidence: top.confidence,
                normalizedBox: CodableRect(
                    x: Double(b.minX),
                    y: Double(b.minY),
                    width: Double(b.width),
                    height: Double(b.height),
                    isNormalized: true
                ),
                pdfRect: CodableRect(CGRect(x: px, y: py, width: pw, height: ph), isNormalized: false)
            )
        }

        let text = VisionMathPostProcessor.reconstructAcademicText(
            blocks: blocks,
            regionBounds: regionBounds,
            isFullPage: false
        )
        let savedPath = try saveRecognitionSnapshot(
            cgImage, enabled: saveSnapshot, prefix: "view_ocr_crop", mediaDirectoryURL: mediaDirectoryURL
        )
        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        return OCRPageResult(
            pageIndex: pageIndex,
            fullText: text,
            blocks: blocks,
            croppedImagePath: savedPath,
            elapsedMs: elapsed
        )
    }

    public static func saveCroppedCGImage(
        _ cgImage: CGImage,
        prefix: String = "rect_excerpt",
        mediaDirectoryURL: URL? = nil
    ) -> String? {
        writePNGToMediaDirectory(cgImage: cgImage, prefix: prefix, mediaDirectoryURL: mediaDirectoryURL)
    }

    /// Captures a crisp Retina PNG snapshot of a rectangular or freehand lasso region on a PDF/Image/EPUB/Markdown page
    /// without running Vision OCR (used when `autoOCR == false` in `rectExcerpt` / `lassoExcerpt`).
    public static func captureHighDPICrop(
        filePath: String,
        pageIndex: Int,
        cropRect: CodableRect,
        lassoNormalizedPoints: [CodablePoint]? = nil,
        scale: CGFloat = 3.0,
        mediaDirectoryURL: URL? = nil
    ) -> String? {
        guard !Task.isCancelled else { return nil }
        let url = URL(fileURLWithPath: (filePath as NSString).expandingTildeInPath)
        let format = DocumentFormat.detect(from: url)

        if format == .image {
            guard let image = try? decodeOrientedImage(at: url, pageIndex: pageIndex),
                  let region = imageRegion(
                    from: image, cropRect: cropRect, lassoNormalizedPoints: lassoNormalizedPoints
                  ), !Task.isCancelled else { return nil }
            return writePNGToMediaDirectory(
                cgImage: region.image,
                prefix: lassoNormalizedPoints != nil ? "img_lasso_excerpt" : "img_excerpt",
                mediaDirectoryURL: mediaDirectoryURL
            )
        }

        if format == .epub || format == .markdown {
            guard let cgImg = rasterizeTextDocumentRegion(
                url: url,
                format: format,
                pageIndex: pageIndex,
                cropRect: cropRect,
                lassoNormalizedPoints: lassoNormalizedPoints,
                scale: scale
            ) else { return nil }
            return writePNGToMediaDirectory(
                cgImage: cgImg,
                prefix: lassoNormalizedPoints != nil ? "lasso_excerpt" : "rect_excerpt",
                mediaDirectoryURL: mediaDirectoryURL
            )
        }

        guard let pdf = PDFDocument(url: url),
              pageIndex >= 0, pageIndex < pdf.pageCount,
              let page = pdf.page(at: pageIndex) else { return nil }
        let mediaBounds = nativeMediaBounds(for: page)
        let targetPDFRect = resolveTargetPDFRect(cropRect: cropRect, mediaBounds: mediaBounds)
        guard let raster = rasterizePDFRegion(
            page: page,
            mediaBounds: mediaBounds,
            targetPDFRect: targetPDFRect,
            lassoPointsInPDF: resolveLassoPDFPoints(lassoNormalizedPoints, mediaBounds: mediaBounds),
            scale: scale
        ) else { return nil }

        return writePNGToMediaDirectory(
            cgImage: raster.image,
            prefix: lassoNormalizedPoints != nil ? "lasso_excerpt" : "rect_excerpt",
            mediaDirectoryURL: mediaDirectoryURL
        )
    }

    /// Asynchronous batch OCR across a document or page range, including multipage images.
    /// Keeps only two child tasks scheduled and indexes completed pages into SQLite FTS5.
    public static func recognizeDocument(
        filePath: String,
        documentID: String? = nil,
        documentTitle: String? = nil,
        pageRange: ClosedRange<Int>? = nil,
        database: MarginDatabase? = nil,
        accurate: Bool = true,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> [OCRPageResult] {
        try Task.checkCancellation()
        let url = URL(fileURLWithPath: (filePath as NSString).expandingTildeInPath)
        let format = DocumentFormat.detect(from: url)

        let totalDocPages: Int
        if format == .image {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw VisionOCRError.imageLoadFailed(filePath)
            }
            totalDocPages = CGImageSourceGetCount(source)
        } else if format == .epub {
            guard FileManager.default.fileExists(atPath: url.path),
                  let book = NativeEPUBParser.parseBook(at: url),
                  !book.sections.isEmpty else {
                try Task.checkCancellation()
                throw VisionOCRError.documentNotFound(filePath)
            }
            totalDocPages = book.sections.count
        } else if format == .markdown {
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw VisionOCRError.documentNotFound(filePath)
            }
            totalDocPages = 1
        } else {
            guard let probePDF = PDFDocument(url: url) else {
                throw VisionOCRError.documentNotFound(filePath)
            }
            totalDocPages = probePDF.pageCount
        }
        try Task.checkCancellation()
        guard totalDocPages > 0 else { return [] }
        let lower = max(0, pageRange?.lowerBound ?? 0)
        let upper = min(totalDocPages - 1, pageRange?.upperBound ?? (totalDocPages - 1))
        guard lower <= upper else { return [] }

        let totalCount = upper - lower + 1
        let resolvedTitle = documentTitle ?? url.deletingPathExtension().lastPathComponent
        var collected: [OCRPageResult] = []
        collected.reserveCapacity(totalCount)

        try await withThrowingTaskGroup(of: OCRPageResult.self) { group in
            var nextPageIndex = lower
            for _ in 0..<min(2, totalCount) {
                try Task.checkCancellation()
                let pageIndex = nextPageIndex
                nextPageIndex += 1
                group.addTask {
                    try await recognizePageWithPermit(
                        fileURL: url, pageIndex: pageIndex, accurate: accurate
                    )
                }
            }

            var completed = 0
            for try await pageResult in group {
                try Task.checkCancellation()
                collected.append(pageResult)
                completed += 1
                if let db = database, let docID = documentID, !pageResult.fullText.isEmpty {
                    try Task.checkCancellation()
                    // The incremental API preserves stored raw text when this argument is empty.
                    // Avoid reading and later overwriting a newer raw-text snapshot.
                    try? db.upsertDocumentPageText(
                        documentID: docID,
                        documentTitle: resolvedTitle,
                        pageIndex: pageResult.pageIndex,
                        rawText: "",
                        ocrText: pageResult.fullText
                    )
                }
                try Task.checkCancellation()
                onProgress?(completed, totalCount)

                if nextPageIndex <= upper {
                    try Task.checkCancellation()
                    let pageIndex = nextPageIndex
                    nextPageIndex += 1
                    group.addTask {
                        try await recognizePageWithPermit(
                            fileURL: url, pageIndex: pageIndex, accurate: accurate
                        )
                    }
                }
            }
        }

        try Task.checkCancellation()
        return collected.sorted { $0.pageIndex < $1.pageIndex }
    }

    private static func recognizePageWithPermit(
        fileURL: URL,
        pageIndex: Int,
        accurate: Bool
    ) async throws -> OCRPageResult {
        try Task.checkCancellation()
        try await limiter.acquire()
        do {
            try Task.checkCancellation()
            let result = try autoreleasepool {
                try recognizePage(
                    filePath: fileURL.path,
                    pageIndex: pageIndex,
                    scale: accurate ? 2.6 : 2.0,
                    accurate: accurate,
                    saveSnapshot: false
                )
            }
            try Task.checkCancellation()
            await limiter.release()
            return result
        } catch {
            await limiter.release()
            try Task.checkCancellation()
            throw error
        }
    }

    /// Smart horizontal expansion for MarginNote's "自动横向拓展矩形选区" feature:
    /// Expands a user's narrow rectangular marquee horizontally to embrace full text column bounds on the page.
    public static func smartHorizontalExpand(
        rectInPDF: CGRect,
        on page: PDFPage
    ) -> CGRect {
        let media = SmartCropEngine.shared.originalMediaBox(for: page)
        let probeStrip = CGRect(
            x: media.minX + media.width * 0.04,
            y: rectInPDF.minY,
            width: media.width * 0.92,
            height: max(8, rectInPDF.height)
        )
        if let sel = page.selection(for: probeStrip) {
            let lineBounds = sel.bounds(for: page)
            if lineBounds.width > rectInPDF.width && !lineBounds.isNull && !lineBounds.isEmpty {
                return CGRect(
                    x: min(rectInPDF.minX, lineBounds.minX - 4),
                    y: rectInPDF.minY,
                    width: max(rectInPDF.maxX, lineBounds.maxX + 4) - min(rectInPDF.minX, lineBounds.minX - 4),
                    height: rectInPDF.height
                )
            }
        }
        return rectInPDF
    }

    // MARK: - Private Rasterization & Vision Helpers

    /// Decode the selected frame in the same display orientation as the native image reader.
    private static func decodeOrientedImage(at url: URL, pageIndex: Int) throws -> CGImage {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw VisionOCRError.imageLoadFailed(url.path)
        }
        guard pageIndex >= 0, pageIndex < CGImageSourceGetCount(source) else {
            throw VisionOCRError.pageOutOfBounds(pageIndex)
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, pageIndex, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 1
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 1
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, max(width, height)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, pageIndex, options as CFDictionary) else {
            throw VisionOCRError.imageLoadFailed(url.path)
        }
        try Task.checkCancellation()
        return image
    }

    /// Region bounds remain in the oriented image's bottom-left pixel space.
    /// ImageIO cropping uses top-left pixels; round there once and map the actual crop back.
    private static func imageRegion(
        from image: CGImage,
        cropRect: CodableRect?,
        lassoNormalizedPoints: [CodablePoint]?
    ) -> (image: CGImage, bounds: CGRect)? {
        guard !Task.isCancelled else { return nil }
        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        let fullBounds = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
        let requestedBounds: CGRect
        if let cropRect {
            guard [cropRect.x, cropRect.y, cropRect.width, cropRect.height].allSatisfy({ $0.isFinite }),
                  cropRect.width > 0, cropRect.height > 0 else { return nil }
            if cropRect.isNormalized {
                requestedBounds = CGRect(
                    x: CGFloat(cropRect.x) * imageWidth,
                    y: CGFloat(cropRect.y) * imageHeight,
                    width: CGFloat(cropRect.width) * imageWidth,
                    height: CGFloat(cropRect.height) * imageHeight
                )
            } else {
                requestedBounds = cropRect.cgRect
            }
        } else {
            requestedBounds = fullBounds
        }
        let clipped = requestedBounds.intersection(fullBounds)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        let topLeftRect = CGRect(
            x: clipped.minX,
            y: imageHeight - clipped.maxY,
            width: clipped.width,
            height: clipped.height
        ).integral.intersection(fullBounds)
        guard !topLeftRect.isNull, !topLeftRect.isEmpty else { return nil }
        let cropped: CGImage
        if topLeftRect == fullBounds {
            cropped = image
        } else if let subimage = image.cropping(to: topLeftRect) {
            cropped = subimage
        } else {
            return nil
        }
        let regionBounds = CGRect(
            x: topLeftRect.minX,
            y: imageHeight - topLeftRect.maxY,
            width: topLeftRect.width,
            height: topLeftRect.height
        )

        guard let lasso = resolveLassoPDFPoints(lassoNormalizedPoints, mediaBounds: fullBounds) else {
            return (cropped, regionBounds)
        }
        guard lasso.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              let context = CGContext(
                data: nil, width: cropped.width, height: cropped.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        let localBounds = CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(localBounds)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: lasso[0].x - regionBounds.minX, y: lasso[0].y - regionBounds.minY))
        for point in lasso.dropFirst() {
            path.addLine(to: CGPoint(x: point.x - regionBounds.minX, y: point.y - regionBounds.minY))
        }
        path.closeSubpath()
        context.addPath(path)
        context.clip()
        context.draw(cropped, in: localBounds)
        guard !Task.isCancelled, let masked = context.makeImage() else { return nil }
        return (masked, regionBounds)
    }

    private static func nativeMediaBounds(for page: PDFPage) -> CGRect {
        // PDFSelection/PDFView conversion and persisted normalized lasso points
        // use unrotated page space, including a nonzero media-box origin.
        page.bounds(for: .mediaBox)
    }

    private static func isUsableRegion(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height, rect.maxX, rect.maxY]
            .allSatisfy { $0.isFinite } && rect.width > 0 && rect.height > 0
    }

    private static func resolveTargetPDFRect(cropRect: CodableRect?, mediaBounds: CGRect) -> CGRect {
        guard isUsableRegion(mediaBounds) else { return .null }
        guard let cropRect else { return mediaBounds }
        guard [cropRect.x, cropRect.y, cropRect.width, cropRect.height].allSatisfy({ $0.isFinite }),
              cropRect.width > 0, cropRect.height > 0 else { return .null }

        let raw: CGRect
        // A tiny rectangle in page points is still a point rectangle. The explicit
        // coordinate flag is shared by PDF selection, persistence, and OCR callers.
        if cropRect.isNormalized {
            raw = CGRect(
                x: mediaBounds.minX + CGFloat(cropRect.x) * mediaBounds.width,
                y: mediaBounds.minY + CGFloat(cropRect.y) * mediaBounds.height,
                width: CGFloat(cropRect.width) * mediaBounds.width,
                height: CGFloat(cropRect.height) * mediaBounds.height
            )
        } else {
            raw = cropRect.cgRect
        }
        guard isUsableRegion(raw) else { return .null }
        let clamped = raw.intersection(mediaBounds)
        // An outside-page selection must not silently OCR a different region.
        return isUsableRegion(clamped) ? clamped : .null
    }

    private static func rasterPixelDimensions(for region: CGRect, scale: CGFloat) -> (width: Int, height: Int)? {
        guard !Task.isCancelled, isUsableRegion(region), scale.isFinite, scale > 0 else { return nil }
        let requestedScale = min(4.0, max(1.5, scale))
        // Bound a common scale before rounding either dimension. Independent caps
        // stretch long pages and narrow regions when just one edge exceeds 4096.
        let boundedScale = min(requestedScale, 4096.0 / max(region.width, region.height))
        let width = max(1.0, min(4096.0, ceil(region.width * boundedScale)))
        let height = max(1.0, min(4096.0, ceil(region.height * boundedScale)))
        guard width.isFinite, height.isFinite else { return nil }
        return (Int(width), Int(height))
    }

    private static func resolveLassoPDFPoints(_ points: [CodablePoint]?, mediaBounds: CGRect) -> [CGPoint]? {
        guard let points, points.count >= 3 else { return nil }
        let looksNormalized = points.allSatisfy { $0.x >= -0.05 && $0.x <= 1.05 && $0.y >= -0.05 && $0.y <= 1.05 }
        return points.map { pt in
            if looksNormalized {
                return CGPoint(
                    x: mediaBounds.minX + CGFloat(pt.x) * mediaBounds.width,
                    y: mediaBounds.minY + CGFloat(pt.y) * mediaBounds.height
                )
            } else {
                return pt.cgPoint
            }
        }
    }

    private struct PDFRasterizedRegion {
        let image: CGImage
        let displayBounds: CGRect
        let pageToDisplay: CGAffineTransform
    }

    private static func rasterizePDFRegion(
        page: PDFPage,
        mediaBounds: CGRect,
        targetPDFRect: CGRect,
        lassoPointsInPDF: [CGPoint]?,
        scale: CGFloat
    ) -> PDFRasterizedRegion? {
        guard isUsableRegion(mediaBounds), isUsableRegion(targetPDFRect) else { return nil }
        // PDFKit's transform includes the page rotation and media-box offset.
        // Keep native selection coordinates unchanged until this one transform.
        let pageToDisplay = page.transform(for: .mediaBox)
        let determinant = pageToDisplay.a * pageToDisplay.d - pageToDisplay.b * pageToDisplay.c
        guard [pageToDisplay.a, pageToDisplay.b, pageToDisplay.c, pageToDisplay.d,
               pageToDisplay.tx, pageToDisplay.ty, determinant].allSatisfy({ $0.isFinite }),
              determinant != 0 else { return nil }
        let displayBounds = targetPDFRect.applying(pageToDisplay)
        guard let dimensions = rasterPixelDimensions(for: displayBounds, scale: scale) else { return nil }
        if let lassoPointsInPDF,
           !lassoPointsInPDF.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) { return nil }
        let pixelW = dimensions.width
        let pixelH = dimensions.height
        let scaleX = CGFloat(pixelW) / displayBounds.width
        let scaleY = CGFloat(pixelH) / displayBounds.height
        guard scaleX.isFinite, scaleY.isFinite else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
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

        // Clean paper background so Vision OCR has crisp contrast.
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.scaleBy(x: scaleX, y: scaleY)
        ctx.translateBy(x: -displayBounds.minX, y: -displayBounds.minY)

        if let lasso = lassoPointsInPDF, lasso.count >= 3 {
            let clipPath = CGMutablePath()
            clipPath.move(to: lasso[0].applying(pageToDisplay))
            for pt in lasso.dropFirst() {
                clipPath.addLine(to: pt.applying(pageToDisplay))
            }
            clipPath.closeSubpath()
            ctx.addPath(clipPath)
            ctx.clip()
        }

        // PDFKit applies the page rotation/box offset once and preserves existing
        // PDF annotation appearances. Only the lasso was explicitly transformed.
        page.draw(with: .mediaBox, to: ctx)
        ctx.restoreGState()

        guard !Task.isCancelled, let image = ctx.makeImage() else { return nil }
        return PDFRasterizedRegion(image: image, displayBounds: displayBounds, pageToDisplay: pageToDisplay)
    }

    private static func runVisionTextRequest(
        on cgImage: CGImage,
        accurate: Bool
    ) throws -> [VNRecognizedTextObservation] {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        request.usesLanguageCorrection = true
        request.recognitionLanguages = defaultLanguages
        request.minimumTextHeight = 0.0075

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        try Task.checkCancellation()
        return request.results ?? []
    }

    private static func rasterizeTextDocumentRegion(
        url: URL,
        format: DocumentFormat,
        pageIndex: Int,
        cropRect: CodableRect?,
        lassoNormalizedPoints: [CodablePoint]?,
        scale: CGFloat
    ) -> CGImage? {
        let plainContent: String
        if format == .epub, let book = NativeEPUBParser.parseBook(at: url), !book.sections.isEmpty {
            let idx = max(0, min(book.sections.count - 1, pageIndex))
            let sec = book.sections[idx]
            plainContent = "\(sec.title)\n\n\(sec.plainText)"
        } else if let md = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) {
            plainContent = md
        } else {
            return nil
        }

        let canvasW: CGFloat = 760
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 5
        let attr = NSAttributedString(string: plainContent, attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .regular),
            .foregroundColor: NSColor.black,
            .paragraphStyle: para
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRangeMake(0, min(attr.length, 16000)),
            nil,
            CGSize(width: canvasW - 72, height: 12000),
            nil
        )
        let canvasH = max(560, min(12000, ceil(suggested.height) + 72))
        let mediaBounds = CGRect(x: 0, y: 0, width: canvasW, height: canvasH)
        let targetRect = resolveTargetPDFRect(cropRect: cropRect, mediaBounds: mediaBounds)

        guard let dimensions = rasterPixelDimensions(for: targetRect, scale: scale) else { return nil }
        let pixelW = dimensions.width
        let pixelH = dimensions.height
        let scaleX = CGFloat(pixelW) / targetRect.width
        let scaleY = CGFloat(pixelH) / targetRect.height
        guard scaleX.isFinite, scaleY.isFinite else { return nil }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pixelW,
                  height: pixelH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        ctx.saveGState()
        ctx.scaleBy(x: scaleX, y: scaleY)
        ctx.translateBy(x: -targetRect.minX, y: -targetRect.minY)

        if let lasso = resolveLassoPDFPoints(lassoNormalizedPoints, mediaBounds: mediaBounds), lasso.count >= 3 {
            let clipPath = CGMutablePath()
            clipPath.move(to: lasso[0])
            for pt in lasso.dropFirst() { clipPath.addLine(to: pt) }
            clipPath.closeSubpath()
            ctx.addPath(clipPath)
            ctx.clip()
        }

        let textPath = CGPath(rect: mediaBounds.insetBy(dx: 36, dy: 36), transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, min(attr.length, 16000)), textPath, nil)
        CTFrameDraw(ctFrame, ctx)
        ctx.restoreGState()
        return ctx.makeImage()
    }

    /// Save only completed recognition. Until this returns, the engine owns the
    /// generated file and removes it if cancellation races the atomic write.
    private static func saveRecognitionSnapshot(
        _ cgImage: CGImage,
        enabled: Bool,
        prefix: String,
        mediaDirectoryURL: URL?
    ) throws -> String? {
        try Task.checkCancellation()
        guard enabled else { return nil }
        let path = writePNGToMediaDirectory(
            cgImage: cgImage, prefix: prefix, mediaDirectoryURL: mediaDirectoryURL
        )
        if Task.isCancelled {
            if let path { try? FileManager.default.removeItem(atPath: path) }
            throw CancellationError()
        }
        return path
    }

    private static func writePNGToMediaDirectory(
        cgImage: CGImage,
        prefix: String,
        mediaDirectoryURL: URL? = nil
    ) -> String? {
        guard !Task.isCancelled else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]),
              !Task.isCancelled else { return nil }
        let baseDir = mediaDirectoryURL ?? FileManager.default.temporaryDirectory.appendingPathComponent("aexus-margin-media", isDirectory: true)
        let outURL = baseDir
            .appendingPathComponent("\(prefix)_\(UUID().uuidString).png")
        do {
            try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
            guard !Task.isCancelled else { return nil }
            try pngData.write(to: outURL, options: .atomic)
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: outURL)
                return nil
            }
            return outURL.path
        } catch {
            return nil
        }
    }
}

// MARK: - Academic 2-Column Reading Order + Mathematical Symbol & Formula Restorer

public enum VisionMathPostProcessor {
    private static let symbolReplacements: [(String, String)] = [
        ("<= ", "≤ "), (" >=", " ≥"), ("!=", "≠"), ("~=", "≈"),
        ("+-", "±"), ("->", "→"), ("=>", "⇒"), ("<=>", "⇔"),
        ("\\infty", "∞"), ("\\partial", "∂"), ("\\nabla", "∇"),
        ("\\sum", "∑"), ("\\prod", "∏"), ("\\int", "∫"),
        ("\\forall", "∀"), ("\\exists", "∃"), ("\\in", "∈")
    ]

    public static func normalizeMathSymbols(in raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        for (src, dst) in symbolReplacements {
            text = text.replacingOccurrences(of: src, with: dst)
        }

        // Convert standalone mathematical equation lines into clean inline LaTeX-friendly spacing
        if looksLikeStandaloneEquation(text) && !text.contains("$") {
            text = normalizeEquationTokens(text)
        }
        return text
    }

    /// Reconstructs natural reading order (including 2-column academic papers),
    /// merges same-baseline horizontal fragments (with superscript/subscript heuristic),
    /// and removes English end-of-line hyphenation splits.
    public static func reconstructAcademicText(
        blocks: [OCRBlock],
        regionBounds: CGRect,
        isFullPage: Bool
    ) -> String {
        guard !blocks.isEmpty else { return "" }

        if isFullPage && blocks.count >= 10 {
            let midX = Double(regionBounds.midX)
            let spanW = max(1.0, Double(regionBounds.width))
            let gutterLeft = midX - spanW * 0.035
            let gutterRight = midX + spanW * 0.035

            var headerBlocks: [OCRBlock] = []
            var leftCol: [OCRBlock] = []
            var rightCol: [OCRBlock] = []
            var spanningBody: [OCRBlock] = []

            for b in blocks {
                let r = b.pdfRect
                let minX = r.x
                let maxX = r.x + r.width
                let crossesGutter = minX < gutterLeft && maxX > gutterRight
                let relY = (r.y - Double(regionBounds.minY)) / max(1.0, Double(regionBounds.height))

                if crossesGutter {
                    if relY > 0.78 {
                        headerBlocks.append(b)
                    } else {
                        spanningBody.append(b)
                    }
                } else if maxX <= gutterRight {
                    leftCol.append(b)
                } else if minX >= gutterLeft {
                    rightCol.append(b)
                }
            }

            // Confirmed 2-column layout when both columns have >= 4 blocks and minimal spanning body lines.
            if leftCol.count >= 4 && rightCol.count >= 4 && spanningBody.count <= 2 {
                var parts = [assembleSingleColumn(headerBlocks)]
                // A full-width formula/caption separates column bands. Preserve it
                // after the left and right text above it instead of dropping it.
                for spanning in spanningBody.sorted(by: { $0.pdfRect.y > $1.pdfRect.y }) {
                    let centerY = spanning.pdfRect.y + spanning.pdfRect.height * 0.5
                    let leftAbove = leftCol.filter { $0.pdfRect.y + $0.pdfRect.height * 0.5 > centerY }
                    let rightAbove = rightCol.filter { $0.pdfRect.y + $0.pdfRect.height * 0.5 > centerY }
                    parts.append(assembleSingleColumn(leftAbove))
                    parts.append(assembleSingleColumn(rightAbove))
                    parts.append(assembleSingleColumn([spanning]))
                    leftCol.removeAll { $0.pdfRect.y + $0.pdfRect.height * 0.5 > centerY }
                    rightCol.removeAll { $0.pdfRect.y + $0.pdfRect.height * 0.5 > centerY }
                }
                parts.append(assembleSingleColumn(leftCol))
                parts.append(assembleSingleColumn(rightCol))
                return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
            }
        }

        return assembleSingleColumn(blocks)
    }

    private static func assembleSingleColumn(_ blocks: [OCRBlock]) -> String {
        guard !blocks.isEmpty else { return "" }

        // Group blocks into horizontal visual lines (PDF Y increases upward)
        let sortedTopDown = blocks.sorted { a, b in
            let ay = a.pdfRect.y + a.pdfRect.height * 0.5
            let by = b.pdfRect.y + b.pdfRect.height * 0.5
            // A pair-dependent baseline tolerance is not a transitive sort
            // relation. Apply tolerance only in the line-grouping pass below.
            if ay != by { return ay > by }
            return a.pdfRect.x < b.pdfRect.x
        }

        var lines: [[OCRBlock]] = []
        for block in sortedTopDown {
            if var lastLine = lines.last, let anchor = lastLine.first {
                let anchorMidY = anchor.pdfRect.y + anchor.pdfRect.height * 0.5
                let curMidY = block.pdfRect.y + block.pdfRect.height * 0.5
                let refH = max(anchor.pdfRect.height, block.pdfRect.height, 4.0)
                if abs(anchorMidY - curMidY) <= refH * 0.58 {
                    lastLine.append(block)
                    lines[lines.count - 1] = lastLine.sorted { $0.pdfRect.x < $1.pdfRect.x }
                    continue
                }
            }
            lines.append([block])
        }

        let mergedLineStrings: [(text: String, minY: Double, maxY: Double, height: Double)] = lines.compactMap { row in
            guard let first = row.first else { return nil }
            var acc = first.text
            var prev = first
            var minY = first.pdfRect.y
            var maxY = first.pdfRect.y + first.pdfRect.height

            for cur in row.dropFirst() {
                minY = min(minY, cur.pdfRect.y)
                maxY = max(maxY, cur.pdfRect.y + cur.pdfRect.height)

                let prevMidY = prev.pdfRect.y + prev.pdfRect.height * 0.5
                let curMidY = cur.pdfRect.y + cur.pdfRect.height * 0.5
                let dy = curMidY - prevMidY
                let gapX = cur.pdfRect.x - (prev.pdfRect.x + prev.pdfRect.width)

                // Heuristic superscript / subscript detection for short mathematical tokens
                if cur.text.count <= 4,
                   cur.pdfRect.height < prev.pdfRect.height * 0.80,
                   gapX < prev.pdfRect.height * 0.65,
                   looksAlphanumericMathToken(cur.text),
                   let prevLast = acc.last, (prevLast.isLetter || prevLast.isNumber || prevLast == ")") {
                    if dy > prev.pdfRect.height * 0.18 {
                        acc += cur.text.count == 1 ? "^\(cur.text)" : "^{\(cur.text)}"
                        prev = cur
                        continue
                    } else if dy < -prev.pdfRect.height * 0.16 {
                        acc += cur.text.count == 1 ? "_\(cur.text)" : "_{\(cur.text)}"
                        prev = cur
                        continue
                    }
                }

                let needsSpace = shouldInsertHorizontalSpace(between: acc, and: cur.text, gapX: gapX, lineHeight: prev.pdfRect.height)
                acc += (needsSpace ? " " : "") + cur.text
                prev = cur
            }
            return (acc, minY, maxY, max(4.0, maxY - minY))
        }

        // Join lines into paragraphs: de-hyphenate English splits and join wrapped paragraph lines cleanly
        var output = ""
        for idx in mergedLineStrings.indices {
            let line = mergedLineStrings[idx]
            if idx == 0 {
                output = line.text
                continue
            }
            let prevLine = mergedLineStrings[idx - 1]
            let verticalGap = prevLine.minY - line.maxY
            let isParagraphBreak = verticalGap > max(prevLine.height, line.height) * 0.78

            if isParagraphBreak {
                output += "\n" + line.text
            } else if output.hasSuffix("-"),
                      let beforeHyphen = output.dropLast().last,
                      beforeHyphen.isASCII && beforeHyphen.isLetter,
                      let nextFirst = line.text.first,
                      nextFirst.isASCII && nextFirst.isLowercase {
                output.removeLast()
                output += line.text
            } else if endsWithCJK(output) && startsWithCJK(line.text) {
                output += line.text
            } else {
                output += "\n" + line.text
            }
        }

        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func looksLikeStandaloneEquation(_ s: String) -> Bool {
        let mathChars = CharacterSet(charactersIn: "=∑∏∫√≤≥≠≈∞∂∇±×÷∈∉⊂⊆∪∩∀∃→⇒⇔^_")
        let count = s.unicodeScalars.filter { mathChars.contains($0) }.count
        return count >= 2 && s.count <= 96
    }

    private static func normalizeEquationTokens(_ s: String) -> String {
        var out = s
        out = out.replacingOccurrences(of: "  ", with: " ")
        return out
    }

    private static func looksAlphanumericMathToken(_ s: String) -> Bool {
        s.allSatisfy { $0.isLetter || $0.isNumber || "+-*/=()′'".contains($0) }
    }

    private static func shouldInsertHorizontalSpace(between left: String, and right: String, gapX: Double, lineHeight: Double) -> Bool {
        if gapX > lineHeight * 0.55 { return true }
        if endsWithCJK(left) || startsWithCJK(right) { return false }
        return true
    }

    private static func endsWithCJK(_ s: String) -> Bool {
        guard let scalar = s.unicodeScalars.last else { return false }
        return isCJKScalar(scalar)
    }

    private static func startsWithCJK(_ s: String) -> Bool {
        guard let scalar = s.unicodeScalars.first else { return false }
        return isCJKScalar(scalar)
    }

    private static func isCJKScalar(_ u: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(u.value) ||
        (0x3400...0x4DBF).contains(u.value) ||
        (0x3000...0x303F).contains(u.value) ||
        (0xFF00...0xFFEF).contains(u.value)
    }
}
