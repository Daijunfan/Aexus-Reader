import Foundation
import CoreGraphics
import PDFKit
import os

// MARK: - MarginNote 1:1 SmartCrop & Page Margin Expansion ("裁边 & 留白")

public struct PageMarginExpansion: Codable, Equatable, Hashable, Sendable {
    public var left: CGFloat
    public var right: CGFloat
    public var top: CGFloat
    public var bottom: CGFloat

    public init(left: CGFloat = 0, right: CGFloat = 0, top: CGFloat = 0, bottom: CGFloat = 0) {
        self.left = max(0, left)
        self.right = max(0, right)
        self.top = max(0, top)
        self.bottom = max(0, bottom)
    }

    public static let none = PageMarginExpansion()
    public static let rightNoteMargin = PageMarginExpansion(left: 0, right: 160, top: 0, bottom: 0)
    public static let wideBilateralMargin = PageMarginExpansion(left: 96, right: 180, top: 24, bottom: 36)

    public var isActive: Bool {
        left > 0.5 || right > 0.5 || top > 0.5 || bottom > 0.5
    }

    public var displayTitle: String {
        if !isActive { return "无留白" }
        if left == 0 && right > 0 && top == 0 && bottom == 0 {
            return "右侧留白 +\(Int(right))pt"
        }
        return "四周留白"
    }
}

public struct SmartCropResult: Codable, Equatable, Sendable {
    public let pageIndex: Int
    public let originalMediaBox: CGRect
    public let originalCropBox: CGRect
    public let detectedInkBox: CGRect

    public var horizontalTrimRatio: Double {
        guard originalMediaBox.width > 1 else { return 0 }
        return max(0, Double(1.0 - (detectedInkBox.width / originalMediaBox.width)))
    }

    public var verticalTrimRatio: Double {
        guard originalMediaBox.height > 1 else { return 0 }
        return max(0, Double(1.0 - (detectedInkBox.height / originalMediaBox.height)))
    }

    public func effectiveBounds(
        smartCropEnabled: Bool,
        expansion: PageMarginExpansion = .none
    ) -> CGRect {
        let base = smartCropEnabled ? detectedInkBox : originalCropBox
        guard expansion.isActive else { return base }
        return CGRect(
            x: base.minX - expansion.left,
            y: base.minY - expansion.bottom,
            width: base.width + expansion.left + expansion.right,
            height: base.height + expansion.top + expansion.bottom
        )
    }
}

/// Detects tight, uniform ink bounding boxes across PDF pages using a low-overhead 8-bit grayscale
/// raster projection on an isolated background `CGPDFDocument` handle, and applies non-destructive
/// reversible `.cropBox` adjustments on `PDFDocument` for SmartCrop and Margin Expansion.
public final class SmartCropEngine: @unchecked Sendable {
    public static let shared = SmartCropEngine()

    private struct CacheKey: Hashable {
        let filePath: String
        let pageIndex: Int
        let modificationDate: Date?
        let fileSize: Int?
    }

    private struct CachedAnalysis {
        let result: SmartCropResult
        var lastAccess: UInt64
    }

    /// Original geometry belongs to a live PDFKit object, not a reusable file path.
    /// Values never retain their PDFPage/PDFDocument keys.
    private final class OriginalPageBounds: NSObject {
        let media: CGRect
        let crop: CGRect

        init(media: CGRect, crop: CGRect) {
            self.media = media
            self.crop = crop
            super.init()
        }
    }

    private final class OriginalDocumentBounds: NSObject {
        var pages: [Int: OriginalPageBounds] = [:]
    }

    private final class ConfigurationRequest: NSObject, @unchecked Sendable {
        private let stateLock = NSLock()
        private var cancelled = false

        func cancel() {
            stateLock.lock()
            cancelled = true
            stateLock.unlock()
        }

        var isCancelled: Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return cancelled
        }
    }

    private var lock = os_unfair_lock_s()
    private var pageCache: [CacheKey: CachedAnalysis] = [:]
    private var accessSequence: UInt64 = 0
    private let maximumCachedPages = 512
    private let originalBoundsByPage = NSMapTable<PDFPage, OriginalPageBounds>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .strongMemory
    )
    private let originalBoundsByDocument = NSMapTable<PDFDocument, OriginalDocumentBounds>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .strongMemory
    )
    // Bound physical rasterization to one worker; each sample batch reuses one CGPDFDocument.
    private let analysisQueue = DispatchQueue(label: "com.aexus.marginreader.smartcrop", qos: .userInitiated)

    @MainActor
    private lazy var configurationRequestsByDocument = NSMapTable<PDFDocument, ConfigurationRequest>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .strongMemory
    )

    public init() {}

    /// Stops pending analysis and page updates when a reader replaces or releases its
    /// document. Original geometry remains available if the same instance is reused.
    @MainActor
    public func cancelConfiguration(for document: PDFDocument) {
        configurationRequestsByDocument.object(forKey: document)?.cancel()
        configurationRequestsByDocument.removeObject(forKey: document)
    }

    /// Preserves annotation coordinates even after crop/expansion changes a live page.
    /// The optional filePath label remains source-compatible with existing callers.
    public func originalMediaBox(for page: PDFPage, filePath _: String? = nil) -> CGRect {
        originalBounds(for: page).media
    }

    private func originalBounds(
        for page: PDFPage,
        in suppliedDocument: PDFDocument? = nil,
        at suppliedIndex: Int? = nil
    ) -> OriginalPageBounds {
        let validSuppliedIndex = suppliedIndex.flatMap { index -> Int? in
            guard let suppliedDocument, index != NSNotFound,
                  index >= 0, index < suppliedDocument.pageCount else { return nil }
            return index
        }
        os_unfair_lock_lock(&lock)
        if let saved = originalBoundsByPage.object(forKey: page) {
            if let suppliedDocument, let validSuppliedIndex {
                // A page may have been inspected before it was inserted into a document.
                // Register that saved identity before a document-wide restore needs it.
                let documentBounds = originalBoundsByDocument.object(forKey: suppliedDocument) ?? OriginalDocumentBounds()
                documentBounds.pages[validSuppliedIndex] = saved
                originalBoundsByDocument.setObject(documentBounds, forKey: suppliedDocument)
            }
            os_unfair_lock_unlock(&lock)
            return saved
        }
        os_unfair_lock_unlock(&lock)

        // PDFKit access stays outside the bookkeeping lock.
        var document = suppliedDocument ?? page.document
        let index = validSuppliedIndex ?? document?.index(for: page) ?? NSNotFound
        if index == NSNotFound || index < 0 || index >= (document?.pageCount ?? 0) {
            document = nil
        }

        os_unfair_lock_lock(&lock)
        if let document,
           let saved = originalBoundsByDocument.object(forKey: document)?.pages[index] {
            originalBoundsByPage.setObject(saved, forKey: page)
            os_unfair_lock_unlock(&lock)
            return saved
        }
        os_unfair_lock_unlock(&lock)

        let captured = OriginalPageBounds(
            media: page.bounds(for: .mediaBox),
            crop: page.bounds(for: .cropBox)
        )
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        if let saved = originalBoundsByPage.object(forKey: page) { return saved }
        let original: OriginalPageBounds
        if let document {
            let documentBounds = originalBoundsByDocument.object(forKey: document) ?? OriginalDocumentBounds()
            original = documentBounds.pages[index] ?? captured
            documentBounds.pages[index] = original
            originalBoundsByDocument.setObject(documentBounds, forKey: document)
        } else {
            original = captured
        }
        originalBoundsByPage.setObject(original, forKey: page)
        return original
    }

    private func cachedAnalysis(for key: CacheKey) -> SmartCropResult? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard var entry = pageCache[key] else { return nil }
        accessSequence &+= 1
        entry.lastAccess = accessSequence
        pageCache[key] = entry
        return entry.result
    }

    private func storeAnalysis(_ result: SmartCropResult, for key: CacheKey) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        accessSequence &+= 1
        pageCache[key] = CachedAnalysis(result: result, lastAccess: accessSequence)
        while pageCache.count > maximumCachedPages,
              let oldest = pageCache.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key {
            pageCache.removeValue(forKey: oldest)
        }
    }

    /// Synchronous analysis for worker-side consumers. No live PDFView document is used.
    public func analyzePage(filePath: String, pageIndex: Int) -> SmartCropResult? {
        analyzePages(filePath: filePath, pageIndices: [pageIndex]).first
    }

    private func analyzePages(
        filePath: String,
        pageIndices: [Int],
        request: ConfigurationRequest? = nil
    ) -> [SmartCropResult] {
        guard request?.isCancelled != true else { return [] }
        let url = URL(fileURLWithPath: filePath).standardizedFileURL
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        var sourceDocument: CGPDFDocument?
        var results: [SmartCropResult] = []
        for pageIndex in pageIndices where pageIndex >= 0 {
            guard request?.isCancelled != true else { return [] }
            let key = CacheKey(
                filePath: url.path,
                pageIndex: pageIndex,
                modificationDate: values?.contentModificationDate,
                fileSize: values?.fileSize
            )
            if let cached = cachedAnalysis(for: key) {
                results.append(cached)
                continue
            }
            if sourceDocument == nil { sourceDocument = CGPDFDocument(url as CFURL) }
            guard let document = sourceDocument else { break }
            guard pageIndex < document.numberOfPages,
                  let page = document.page(at: pageIndex + 1) else { continue }
            let result = autoreleasepool {
                Self.detectInkBounds(cgPage: page, pageIndex: pageIndex)
            }
            guard Self.isUsableBox(result.originalMediaBox),
                  Self.isUsableBox(result.detectedInkBox) else { continue }
            storeAnalysis(result, for: key)
            results.append(result)
        }
        return results
    }

    @MainActor
    private func restoreOriginalBounds(
        in document: PDFDocument,
        range: ClosedRange<Int>,
        isCurrentRequest: @MainActor @Sendable (PDFDocument) -> Bool
    ) -> Bool {
        for index in range {
            guard isCurrentRequest(document) else { return false }
            os_unfair_lock_lock(&lock)
            let saved = originalBoundsByDocument.object(forKey: document)?.pages[index]
            os_unfair_lock_unlock(&lock)
            // Do not instantiate untouched pages just to restore a large document.
            guard let saved, let page = document.page(at: index) else { continue }
            os_unfair_lock_lock(&lock)
            originalBoundsByPage.setObject(saved, forKey: page)
            os_unfair_lock_unlock(&lock)
            page.setBounds(saved.media, for: .mediaBox)
            guard isCurrentRequest(document) else { return false }
            page.setBounds(saved.crop, for: .cropBox)
        }
        return isCurrentRequest(document)
    }

    /// Computes a consistent document-wide crop profile by sampling representative pages in the background,
    /// avoiding jittery page-width jumps during continuous scrolling while tightly trimming whitespace margins.
    @MainActor
    public func applyConfiguration(
        to pdfDocument: PDFDocument,
        filePath: String,
        smartCropEnabled: Bool,
        marginExpansion: PageMarginExpansion,
        aroundPage centerPage: Int = 0,
        completion: (@MainActor @Sendable () -> Void)? = nil
    ) {
        configurationRequestsByDocument.object(forKey: pdfDocument)?.cancel()
        let request = ConfigurationRequest()
        configurationRequestsByDocument.setObject(request, forKey: pdfDocument)
        let isCurrentRequest: @MainActor @Sendable (PDFDocument) -> Bool = { [weak self, request] document in
            guard let self,
                  let current = self.configurationRequestsByDocument.object(forKey: document) else { return false }
            return current === request
        }

        let pageCount = pdfDocument.pageCount
        guard pageCount > 0 else {
            if let completion {
                Task { @MainActor [weak pdfDocument] in
                    guard let pdfDocument, isCurrentRequest(pdfDocument) else { return }
                    completion()
                }
            }
            return
        }

        let clampedCenter = min(max(0, centerPage), pageCount - 1)
        let hotStart = max(0, clampedCenter - 24)
        let hotEnd = min(pageCount - 1, clampedCenter + 24)

        // Restore the visible neighborhood immediately, then yield between bounded
        // chunks. A new request invalidates both analysis and unfinished restoration.
        if !smartCropEnabled && !marginExpansion.isActive {
            guard restoreOriginalBounds(
                in: pdfDocument, range: hotStart...hotEnd, isCurrentRequest: isCurrentRequest
            ) else { return }
            Task { @MainActor [weak self, weak pdfDocument] in
                guard let self, let pdfDocument, isCurrentRequest(pdfDocument) else { return }
                completion?()
                guard isCurrentRequest(pdfDocument) else { return }
                var chunkStart = 0
                while chunkStart < pageCount {
                    guard !Task.isCancelled, isCurrentRequest(pdfDocument) else { return }
                    let chunkEnd = min(pageCount - 1, chunkStart + 63)
                    if chunkEnd < hotStart || chunkStart > hotEnd {
                        guard self.restoreOriginalBounds(
                            in: pdfDocument, range: chunkStart...chunkEnd, isCurrentRequest: isCurrentRequest
                        ) else { return }
                    } else {
                        if chunkStart < hotStart {
                            guard self.restoreOriginalBounds(
                                in: pdfDocument, range: chunkStart...(hotStart - 1), isCurrentRequest: isCurrentRequest
                            ) else { return }
                        }
                        if chunkEnd > hotEnd {
                            guard self.restoreOriginalBounds(
                                in: pdfDocument, range: (hotEnd + 1)...chunkEnd, isCurrentRequest: isCurrentRequest
                            ) else { return }
                        }
                    }
                    chunkStart += 64
                    await Task.yield()
                }
            }
            return
        }

        // Preserve both original boxes before any page can be expanded or cropped.
        for idx in hotStart...hotEnd {
            if let page = pdfDocument.page(at: idx) {
                _ = originalBounds(for: page, in: pdfDocument, at: idx)
            }
        }

        var sampleIndices = Set<Int>()
        sampleIndices.insert(clampedCenter)
        for delta in [-2, -1, 1, 2] {
            let pageIndex = clampedCenter + delta
            if pageIndex >= 0 && pageIndex < pageCount { sampleIndices.insert(pageIndex) }
        }
        if pageCount > 4 {
            sampleIndices.insert(min(pageCount - 1, pageCount / 4))
            sampleIndices.insert(min(pageCount - 1, pageCount / 2))
            sampleIndices.insert(min(pageCount - 1, (pageCount * 3) / 4))
        }
        let sortedSamples = sampleIndices.sorted()

        Task { @MainActor [weak self, weak pdfDocument] in
            guard let self else { return }
            if let document = pdfDocument {
                guard isCurrentRequest(document) else { return }
            } else {
                return
            }

            let sampleResults: [SmartCropResult]
            if smartCropEnabled {
                sampleResults = await withCheckedContinuation {
                    (continuation: CheckedContinuation<[SmartCropResult], Never>) in
                    // One worker-owned source handle per batch; live PDFKit objects stay on MainActor.
                    self.analysisQueue.async { [self, filePath, sortedSamples, request, continuation] in
                        let results = self.analyzePages(
                            filePath: filePath, pageIndices: sortedSamples, request: request
                        )
                        continuation.resume(returning: results)
                    }
                }
            } else {
                // Adding note margins does not require inspecting or rasterizing source content.
                sampleResults = []
            }
            guard let pdfDocument, isCurrentRequest(pdfDocument) else { return }

            let normLefts = sampleResults.map { ($0.detectedInkBox.minX - $0.originalMediaBox.minX) / max(1, $0.originalMediaBox.width) }.sorted()
            let normRights = sampleResults.map { ($0.detectedInkBox.maxX - $0.originalMediaBox.minX) / max(1, $0.originalMediaBox.width) }.sorted()
            let normBottoms = sampleResults.map { ($0.detectedInkBox.minY - $0.originalMediaBox.minY) / max(1, $0.originalMediaBox.height) }.sorted()
            let normTops = sampleResults.map { ($0.detectedInkBox.maxY - $0.originalMediaBox.minY) / max(1, $0.originalMediaBox.height) }.sorted()
            let minLeftNorm = normLefts.isEmpty ? 0.0 : normLefts[max(0, normLefts.count / 6)]
            let maxRightNorm = normRights.isEmpty ? 1.0 : normRights[min(normRights.count - 1, (normRights.count * 5) / 6)]
            let minBottomNorm = normBottoms.isEmpty ? 0.0 : normBottoms[max(0, normBottoms.count / 6)]
            let maxTopNorm = normTops.isEmpty ? 1.0 : normTops[min(normTops.count - 1, (normTops.count * 5) / 6)]
            let exactByPage = Dictionary(uniqueKeysWithValues: sampleResults.map { ($0.pageIndex, $0) })

            @MainActor
            func applySlice(_ range: ClosedRange<Int>) -> Bool {
                guard isCurrentRequest(pdfDocument) else { return false }
                for idx in range where idx >= 0 && idx < pageCount {
                    guard isCurrentRequest(pdfDocument) else { return false }
                    guard let page = pdfDocument.page(at: idx) else { continue }
                    let original = self.originalBounds(for: page, in: pdfDocument, at: idx)

                    let baseBox: CGRect
                    if smartCropEnabled && !sampleResults.isEmpty {
                        if let exact = exactByPage[idx], pageCount <= 16 {
                            baseBox = exact.detectedInkBox
                        } else {
                            let media = original.media
                            let x = media.minX + minLeftNorm * media.width
                            let y = media.minY + minBottomNorm * media.height
                            let width = max(media.width * 0.45, (maxRightNorm - minLeftNorm) * media.width)
                            let height = max(media.height * 0.45, (maxTopNorm - minBottomNorm) * media.height)
                            baseBox = CGRect(x: x, y: y, width: width, height: height).intersection(media)
                        }
                    } else {
                        baseBox = original.crop
                    }
                    let pageMargins = Self.pageSpaceMargins(marginExpansion, rotation: page.rotation)
                    let finalBox = CGRect(
                        x: baseBox.minX - pageMargins.left,
                        y: baseBox.minY - pageMargins.bottom,
                        width: baseBox.width + pageMargins.left + pageMargins.right,
                        height: baseBox.height + pageMargins.top + pageMargins.bottom
                    )
                    let finalMediaBox = original.media.union(finalBox)
                    guard Self.isUsableBox(finalBox), Self.isUsableBox(finalMediaBox) else { continue }
                    guard isCurrentRequest(pdfDocument) else { return false }
                    page.setBounds(finalMediaBox, for: .mediaBox)
                    guard isCurrentRequest(pdfDocument) else { return false }
                    page.setBounds(finalBox, for: .cropBox)
                }
                return isCurrentRequest(pdfDocument)
            }

            guard applySlice(hotStart...hotEnd) else { return }
            guard isCurrentRequest(pdfDocument) else { return }
            completion?()
            guard isCurrentRequest(pdfDocument) else { return }

            guard pageCount > (hotEnd - hotStart + 1) else { return }
            var chunkStart = 0
            while chunkStart < pageCount {
                guard isCurrentRequest(pdfDocument) else { return }
                let chunkEnd = min(pageCount - 1, chunkStart + 63)
                if chunkEnd < hotStart || chunkStart > hotEnd {
                    guard applySlice(chunkStart...chunkEnd) else { return }
                } else {
                    if chunkStart < hotStart {
                        guard applySlice(chunkStart...(hotStart - 1)) else { return }
                    }
                    if chunkEnd > hotEnd {
                        guard applySlice((hotEnd + 1)...chunkEnd) else { return }
                    }
                }
                chunkStart += 64
                await Task.yield()
            }
        }
    }

    /// Presets describe the edges as seen by the reader. PDFKit box bounds are in
    /// unrotated page space, while positive /Rotate values turn the displayed page clockwise.
    static func pageSpaceMargins(_ margins: PageMarginExpansion, rotation: Int) -> PageMarginExpansion {
        switch ((rotation % 360) + 360) % 360 {
        case 90:
            return PageMarginExpansion(
                left: margins.top, right: margins.bottom, top: margins.right, bottom: margins.left
            )
        case 180:
            return PageMarginExpansion(
                left: margins.right, right: margins.left, top: margins.bottom, bottom: margins.top
            )
        case 270:
            return PageMarginExpansion(
                left: margins.bottom, right: margins.top, top: margins.left, bottom: margins.right
            )
        default:
            return margins
        }
    }

    // MARK: - Bounded 8-bit Grayscale Luminance Projection

    private static func isUsableBox(_ box: CGRect) -> Bool {
        box.minX.isFinite && box.minY.isFinite && box.maxX.isFinite && box.maxY.isFinite
            && box.width.isFinite && box.height.isFinite && box.width > 0 && box.height > 0
    }

    public static func detectInkBounds(cgPage: CGPDFPage, pageIndex: Int, paddingPoints: CGFloat = 12.0) -> SmartCropResult {
        let mediaBox = cgPage.getBoxRect(.mediaBox)
        let rawCropBox = cgPage.getBoxRect(.cropBox)
        let cropBox = Self.isUsableBox(rawCropBox) && rawCropBox.width > 8 && rawCropBox.height > 8
            ? rawCropBox : mediaBox
        guard Self.isUsableBox(mediaBox) else {
            return SmartCropResult(
                pageIndex: pageIndex,
                originalMediaBox: mediaBox,
                originalCropBox: cropBox,
                detectedInkBox: cropBox
            )
        }
        let padding = paddingPoints.isFinite ? max(0, paddingPoints) : 12
        let sampleW = 180
        // Clamp before Int conversion: unusually tall pages must not allocate
        // aspect-ratio-sized buffers or overflow the integer pixel dimensions.
        let desiredHeight = (CGFloat(sampleW) * (mediaBox.height / mediaBox.width)).rounded()
        let sampleH = Int(min(512, max(120, desiredHeight)))
        var pixels = [UInt8](repeating: 255, count: sampleW * sampleH)

        let graySpace = CGColorSpaceCreateDeviceGray()
        let renderedOK: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: sampleW,
                      height: sampleH,
                      bitsPerComponent: 8,
                      bytesPerRow: sampleW,
                      space: graySpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
            ctx.saveGState()
            ctx.scaleBy(x: CGFloat(sampleW) / mediaBox.width, y: CGFloat(sampleH) / mediaBox.height)
            ctx.translateBy(x: -mediaBox.minX, y: -mediaBox.minY)
            ctx.drawPDFPage(cgPage)
            ctx.restoreGState()
            return true
        }

        guard renderedOK else {
            return SmartCropResult(
                pageIndex: pageIndex,
                originalMediaBox: mediaBox,
                originalCropBox: cropBox,
                detectedInkBox: cropBox
            )
        }

        // Note: CoreGraphics CGBitmapContext row 0 is at the TOP of the buffer, while PDF Y=0 is at the BOTTOM.
        let inkThreshold: UInt8 = 242
        var rowInkCounts = [Int](repeating: 0, count: sampleH)
        var colInkCounts = [Int](repeating: 0, count: sampleW)

        // Ignore 2px outer border artifacts (scanner black edge lines)
        let borderSkip = 2
        for row in borderSkip..<(sampleH - borderSkip) {
            let rowOffset = row * sampleW
            for col in borderSkip..<(sampleW - borderSkip) {
                if pixels[rowOffset + col] < inkThreshold {
                    rowInkCounts[row] += 1
                    colInkCounts[col] += 1
                }
            }
        }

        let minRowHits = 2
        let minColHits = 2

        guard let topRow = (borderSkip..<(sampleH - borderSkip)).first(where: { rowInkCounts[$0] >= minRowHits }),
              let bottomRow = (borderSkip..<(sampleH - borderSkip)).reversed().first(where: { rowInkCounts[$0] >= minRowHits }),
              let leftCol = (borderSkip..<(sampleW - borderSkip)).first(where: { colInkCounts[$0] >= minColHits }),
              let rightCol = (borderSkip..<(sampleW - borderSkip)).reversed().first(where: { colInkCounts[$0] >= minColHits }),
              leftCol < rightCol, topRow < bottomRow else {
            return SmartCropResult(
                pageIndex: pageIndex,
                originalMediaBox: mediaBox,
                originalCropBox: cropBox,
                detectedInkBox: cropBox
            )
        }

        // Convert top-down raster rows [topRow...bottomRow] back to bottom-left PDF coordinates
        let scaleX = mediaBox.width / CGFloat(sampleW)
        let scaleY = mediaBox.height / CGFloat(sampleH)

        let pdfMinX = mediaBox.minX + CGFloat(leftCol) * scaleX - padding
        let pdfMaxX = mediaBox.minX + CGFloat(rightCol + 1) * scaleX + padding
        let pdfMaxY = mediaBox.maxY - CGFloat(topRow) * scaleY + padding
        let pdfMinY = mediaBox.maxY - CGFloat(bottomRow + 1) * scaleY - padding

        var detected = CGRect(
            x: max(mediaBox.minX, pdfMinX),
            y: max(mediaBox.minY, pdfMinY),
            width: min(mediaBox.maxX, pdfMaxX) - max(mediaBox.minX, pdfMinX),
            height: min(mediaBox.maxY, pdfMaxY) - max(mediaBox.minY, pdfMinY)
        )

        // Guard against near-empty cover/divider pages shrinking too aggressively
        if detected.width < mediaBox.width * 0.42 {
            let cx = mediaBox.midX
            let targetW = mediaBox.width * 0.72
            detected.origin.x = max(mediaBox.minX, cx - targetW / 2)
            detected.size.width = min(mediaBox.width, targetW)
        }
        if detected.height < mediaBox.height * 0.42 {
            let cy = mediaBox.midY
            let targetH = mediaBox.height * 0.78
            detected.origin.y = max(mediaBox.minY, cy - targetH / 2)
            detected.size.height = min(mediaBox.height, targetH)
        }

        return SmartCropResult(
            pageIndex: pageIndex,
            originalMediaBox: mediaBox,
            originalCropBox: cropBox,
            detectedInkBox: detected
        )
    }
}
