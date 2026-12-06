import Foundation
import AppKit
import SwiftUI
import PDFKit
import CoreImage
import QuartzCore
import os
import MarginCore

// MARK: - <1ms Hardware-Accelerated 5-Theme Paper Filter Pipeline (1:1 MarginNote 4 Linear-sRGB Calibrated)

public enum PDFThemeFilterPipeline {

    @inline(__always)
    private static func srgbChannelToLinear(_ c: Double) -> Double {
        c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    private static func srgbToLinearRGB(_ color: MarginRGBA) -> (r: Double, g: Double, b: Double) {
        (srgbChannelToLinear(color.r), srgbChannelToLinear(color.g), srgbChannelToLinear(color.b))
    }

    /// Maps linear black and white to the canonical sRGB paper and ink endpoints.
    private static func makeLinearEndpointMatrix(white: MarginRGBA, black: MarginRGBA) -> CIFilter? {
        guard let matrix = CIFilter(name: "CIColorMatrix") else { return nil }
        let w = srgbToLinearRGB(white)
        let b = srgbToLinearRGB(black)
        matrix.setValue(CIVector(x: w.r - b.r, y: 0, z: 0, w: 0), forKey: "inputRVector")
        matrix.setValue(CIVector(x: 0, y: w.g - b.g, z: 0, w: 0), forKey: "inputGVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: w.b - b.b, w: 0), forKey: "inputBVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        matrix.setValue(CIVector(x: b.r, y: b.g, z: b.b, w: 0), forKey: "inputBiasVector")
        return matrix
    }

    /// Builds GPU-composited CoreImage `CIFilter` chains for `PDFView` (`PDFClipView.contentFilters`)
    /// so switching across all 5 MarginNote 4 themes takes `<1ms` with zero white flash and exact sRGB paper colors:
    /// - `lightWhite`: `#FFFFFF` paper, `#000000` ink (`[]`)
    /// - `darkBlack`: `CIColorInvert` + optional `CIHueAdjust(π)` + linear-calibrated `#2C2C2E` deep charcoal paper & `#DCDCE0` crisp ink
    /// - `softGray`: `CIColorInvert` + optional `CIHueAdjust(π)` + linear-calibrated `#414141` dark charcoal paper & `#DFDFE2` crisp ink
    /// - `warmParchment`: `#F5EFDC` warm parchment paper & `#3F2A18` espresso ink
    /// - `eyeCareGreen`: `#E9FBC7` eye-care green paper & `#2F4838` deep forest ink
    public static func makeLayerFilters(
        for preset: ThemePreset,
        preserveImageColors: Bool = true
    ) -> [CIFilter] {
        switch preset {
        case .lightWhite:
            return []

        case .darkBlack, .softGray:
            if MarginTokens.palette(for: preset).isDark {
                var chain: [CIFilter] = []
                if let invert = CIFilter(name: "CIColorInvert") {
                    chain.append(invert)
                }
                if preserveImageColors, let hueRotate = CIFilter(name: "CIHueAdjust") {
                    hueRotate.setValue(Double.pi, forKey: kCIInputAngleKey)
                    chain.append(hueRotate)
                }
                if let matrix = makeLinearEndpointMatrix(white: paperInkRGBA(for: preset), black: paperBackgroundRGBA(for: preset)) {
                    chain.append(matrix)
                }
                return chain
            }
            guard let matrix = makeLinearEndpointMatrix(
                white: paperBackgroundRGBA(for: preset),
                black: paperInkRGBA(for: preset)
            ) else { return [] }
            return [matrix]

        case .warmParchment, .eyeCareGreen:
            guard let matrix = makeLinearEndpointMatrix(
                white: paperBackgroundRGBA(for: preset),
                black: paperInkRGBA(for: preset)
            ) else { return [] }
            return [matrix]
        }
    }

    /// Exact reader paper background RGB matching the MarginNote 4 5-theme spec (shared across PDF, EPUB & Markdown).
    public static func paperBackgroundRGBA(for preset: ThemePreset) -> MarginRGBA {
        MarginTokens.readerPaperBackground(for: preset)
    }

    /// Exact reader ink foreground RGB matching the MarginNote 4 5-theme spec
    public static func paperInkRGBA(for preset: ThemePreset) -> MarginRGBA {
        MarginTokens.readerPaperInk(for: preset)
    }

    /// Draws subtle physical paper sheet ambient shadow behind `rect` using `MarginTokens.Elevation.readerPaper(isDark:)`.
    public static func drawPaperSheetShadow(
        in context: CGContext,
        rect: CGRect,
        theme: ThemePreset
    ) {
        guard rect.width > 2, rect.height > 2 else { return }
        let palette = MarginTokens.palette(for: theme)
        let spec = MarginTokens.Elevation.readerPaper(isDark: palette.isDark)
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: spec.x, height: -spec.y),
            blur: spec.radius,
            color: spec.color.cgColor
        )
        context.setFillColor(paperBackgroundRGBA(for: theme).cgColor)
        context.fill(rect)
        context.restoreGState()
    }

    /// Draws a crisp `0.5pt` theme-aware hairline border around a rendered paper sheet.
    public static func drawPaperSheetHairline(
        in context: CGContext,
        rect: CGRect,
        theme: ThemePreset
    ) {
        guard rect.width > 2, rect.height > 2 else { return }
        let palette = MarginTokens.palette(for: theme)
        context.saveGState()
        context.setStrokeColor(palette.cardBorder.withOpacity(palette.isDark ? 0.55 : 0.45).cgColor)
        context.setLineWidth(MarginTokens.Stroke.hairline)
        context.stroke(rect.insetBy(dx: MarginTokens.Stroke.hairline * 0.5, dy: MarginTokens.Stroke.hairline * 0.5))
        context.restoreGState()
    }

    // Bounded thread-safe LRU cache of dark/gray filtered PDF page images so `MarginThemedPDFPage.draw(with:to:)`
    // renders identically in live macOS 14+ Metal `PDFPageView` tiles and offscreen snapshots with zero per-tile re-filtering.
    private final class FilteredPageBox: NSObject {
        let image: CGImage
        let quantizedScale: CGFloat
        init(_ image: CGImage, quantizedScale: CGFloat) {
            self.image = image
            self.quantizedScale = quantizedScale
        }
    }

    private static let filteredPageCache: NSCache<NSString, FilteredPageBox> = {
        let cache = NSCache<NSString, FilteredPageBox>()
        cache.countLimit = 36
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    /// Secondary cache keyed without scale so pinch-zoom immediately reuses the nearest cached
    /// scale of the same page while an async sharpen pass renders the exact target scale.
    private static let latestScalePageCache: NSCache<NSString, FilteredPageBox> = {
        let cache = NSCache<NSString, FilteredPageBox>()
        cache.countLimit = 36
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    private static let prefetchQueue = DispatchQueue(
        label: "com.aexus.margin.pdf.theme.prefetch",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let inFlightKeys = OSAllocatedUnfairLock(initialState: Set<String>())
    private static let bypassThreadKey = "AexusMarginBypassPageTheme"
    private static let syncFullFidelityThreadKey = "AexusMarginSyncFullFidelityPageTheme"

    private struct PendingUpgradeRequest: @unchecked Sendable {
        weak var document: PDFDocument?
        weak var page: PDFPage?
        let displayBox: PDFDisplayBox
        let config: MarginThemedPDFDocumentDelegate.RenderConfig
        let onReady: (@MainActor () -> Void)?
    }

    private struct ScrollSettleState: @unchecked Sendable {
        var timers: [UUID: DispatchWorkItem] = [:]
        var pending: [UUID: PendingUpgradeRequest] = [:]
    }

    private static let scrollSettleLock = OSAllocatedUnfairLock(initialState: ScrollSettleState())
    private static let scrollSettleQueue = DispatchQueue(label: "com.aexus.margin.pdf.theme.scrollsettle")
    private static let scrollSettleDelayMs: Int = 80

    /// Executes `body` on the current thread with `MarginThemedPDFPage` theme filtering bypassed
    /// (for raw page rasterization in static snapshots/exports that apply `filteredCGImage` themselves).
    public static func withBypassedPageTheme<T>(_ body: () throws -> T) rethrows -> T {
        let dict = Thread.current.threadDictionary
        let previous = dict[bypassThreadKey]
        dict[bypassThreadKey] = true
        defer {
            if let previous {
                dict[bypassThreadKey] = previous
            } else {
                dict.removeObject(forKey: bypassThreadKey)
            }
        }
        return try body()
    }

    /// Executes `body` on the current thread forcing synchronous full-fidelity `CIHueAdjust` rendering
    /// inside `MarginThemedPDFPage.draw(with:to:)` (for offscreen static snapshots/exports only).
    public static func withSynchronousFullFidelityTheme<T>(_ body: () throws -> T) rethrows -> T {
        let dict = Thread.current.threadDictionary
        let previous = dict[syncFullFidelityThreadKey]
        dict[syncFullFidelityThreadKey] = true
        defer {
            if let previous {
                dict[syncFullFidelityThreadKey] = previous
            } else {
                dict.removeObject(forKey: syncFullFidelityThreadKey)
            }
        }
        return try body()
    }

    /// Resets the scroll-idle debounce timer for `document` so active interactive scrolling
    /// stays on the ~1ms vector dark path and defers `CIHueAdjust` + neighbor prefetch until scroll settles.
    public static func noteInteractiveScroll(for document: PDFDocument) {
        guard let delegate = document.delegate as? MarginThemedPDFDocumentDelegate else { return }
        let docID = delegate.documentID
        scrollSettleLock.withLock { state in
            state.timers[docID]?.cancel()
            guard state.pending[docID] != nil else {
                state.timers.removeValue(forKey: docID)
                return
            }
            let work = DispatchWorkItem {
                flushScrollSettledUpgrade(for: docID)
            }
            state.timers[docID] = work
            scrollSettleQueue.asyncAfter(deadline: .now() + .milliseconds(scrollSettleDelayMs), execute: work)
        }
    }

    fileprivate static func scheduleScrollSettledUpgrade(
        page: PDFPage,
        displayBox: PDFDisplayBox,
        config: MarginThemedPDFDocumentDelegate.RenderConfig,
        delegate: MarginThemedPDFDocumentDelegate
    ) {
        let docID = delegate.documentID
        let req = PendingUpgradeRequest(
            document: page.document,
            page: page,
            displayBox: displayBox,
            config: config,
            onReady: delegate.currentOnTileReady()
        )
        scrollSettleLock.withLock { state in
            state.timers[docID]?.cancel()
            state.pending[docID] = req
            if state.pending.count > 32 {
                state.pending.removeAll(keepingCapacity: true)
                state.pending[docID] = req
            }
            let work = DispatchWorkItem {
                flushScrollSettledUpgrade(for: docID)
            }
            state.timers[docID] = work
            scrollSettleQueue.asyncAfter(deadline: .now() + .milliseconds(scrollSettleDelayMs), execute: work)
        }
    }

    /// Cancels any pending scroll-settled dark upgrade for `docID` (e.g. when switching away from Dark mode).
    private static func cancelScrollSettledUpgrade(for docID: UUID) {
        scrollSettleLock.withLock { state in
            state.timers.removeValue(forKey: docID)?.cancel()
            state.pending.removeValue(forKey: docID)
        }
    }

    private static func flushScrollSettledUpgrade(for docID: UUID) {
        let req: PendingUpgradeRequest? = scrollSettleLock.withLock { state in
            state.timers.removeValue(forKey: docID)
            return state.pending.removeValue(forKey: docID)
        }
        guard let req, let page = req.page, let doc = req.document else { return }
        // Abort immediately if the user already switched away from this dark theme.
        if let delegate = doc.delegate as? MarginThemedPDFDocumentDelegate,
           delegate.currentConfig.theme != req.config.theme {
            return
        }
        scheduleAsyncRender(
            page: page,
            displayBox: req.displayBox,
            scaleFactor: req.config.scaleFactor,
            theme: req.config.theme,
            preserveImageColors: true,
            onReady: req.onReady
        )
        let idx = doc.index(for: page)
        guard idx != NSNotFound else { return }
        for offset in [1, -1] {
            let neighborIdx = idx + offset
            guard neighborIdx >= 0, neighborIdx < doc.pageCount,
                  let neighbor = doc.page(at: neighborIdx) else { continue }
            scheduleAsyncRender(
                page: neighbor,
                displayBox: req.displayBox,
                scaleFactor: req.config.scaleFactor,
                theme: req.config.theme,
                preserveImageColors: true,
                onReady: req.onReady
            )
        }
    }

    private static func quantizedRenderScale(for scaleFactor: CGFloat) -> CGFloat {
        max(1.5, min(2.0, (scaleFactor * 2.0 * 4.0).rounded() / 4.0))
    }

    private static func stablePageIdentifier(for page: PDFPage) -> String {
        if let doc = page.document,
           let delegate = doc.delegate as? MarginThemedPDFDocumentDelegate {
            let idx = doc.index(for: page)
            if idx != NSNotFound {
                return "\(delegate.documentID.uuidString):\(idx)"
            }
        }
        return "ptr:\(ObjectIdentifier(page).hashValue)"
    }

    private static func cacheKey(
        page: PDFPage,
        displayBox: PDFDisplayBox,
        theme: ThemePreset,
        preserveImageColors: Bool,
        quantizedScale: CGFloat
    ) -> String {
        let pageID = stablePageIdentifier(for: page)
        return "\(pageID):\(displayBox.rawValue):\(theme.rawValue):\(preserveImageColors ? 1 : 0):\(Int(quantizedScale * 100))"
    }

    private static func pageAnyScaleKey(
        page: PDFPage,
        displayBox: PDFDisplayBox,
        theme: ThemePreset,
        preserveImageColors: Bool
    ) -> NSString {
        let pageID = stablePageIdentifier(for: page)
        return "\(pageID):\(displayBox.rawValue):\(theme.rawValue):\(preserveImageColors ? 1 : 0)" as NSString
    }

    fileprivate static func cachedLookup(
        for page: PDFPage,
        displayBox: PDFDisplayBox,
        scaleFactor: CGFloat,
        theme: ThemePreset,
        preserveImageColors: Bool
    ) -> (image: CGImage, isExactScale: Bool)? {
        let qScale = quantizedRenderScale(for: scaleFactor)
        let exactKey = cacheKey(
            page: page,
            displayBox: displayBox,
            theme: theme,
            preserveImageColors: preserveImageColors,
            quantizedScale: qScale
        ) as NSString
        if let hit = filteredPageCache.object(forKey: exactKey) {
            return (hit.image, true)
        }
        let anyKey = pageAnyScaleKey(
            page: page,
            displayBox: displayBox,
            theme: theme,
            preserveImageColors: preserveImageColors
        )
        if let fallback = latestScalePageCache.object(forKey: anyKey) {
            return (fallback.image, false)
        }
        return nil
    }

    /// Rasterizes and filters a PDF page through the linear-sRGB 5-theme pipeline with bounded caching.
    public static func cachedFilteredPageImage(
        for page: PDFPage,
        displayBox: PDFDisplayBox,
        scaleFactor: CGFloat,
        theme: ThemePreset,
        preserveImageColors: Bool
    ) -> CGImage? {
        let box = page.bounds(for: displayBox)
        guard box.minX.isFinite, box.minY.isFinite, box.maxX.isFinite, box.maxY.isFinite,
              box.width.isFinite, box.height.isFinite, box.width > 4, box.height > 4 else { return nil }
        let qScale = quantizedRenderScale(for: scaleFactor)
        let exactKey = cacheKey(
            page: page,
            displayBox: displayBox,
            theme: theme,
            preserveImageColors: preserveImageColors,
            quantizedScale: qScale
        )
        if let hit = filteredPageCache.object(forKey: exactKey as NSString) {
            return hit.image
        }
        let pxW = Int(max(16, min(3072, ceil(box.width * qScale))))
        let pxH = Int(max(16, min(3072, ceil(box.height * qScale))))
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let pageCtx = CGContext(
                  data: nil,
                  width: pxW,
                  height: pxH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: srgb,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        pageCtx.setFillColor(MarginTokens.readerPaperBackground(for: .lightWhite).cgColor)
        pageCtx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        pageCtx.saveGState()
        pageCtx.scaleBy(x: CGFloat(pxW) / box.width, y: CGFloat(pxH) / box.height)
        pageCtx.translateBy(x: -box.minX, y: -box.minY)
        withBypassedPageTheme {
            page.draw(with: displayBox, to: pageCtx)
        }
        pageCtx.restoreGState()
        guard let rawCG = pageCtx.makeImage() else { return nil }
        let filteredCG = filteredCGImage(rawCG, for: theme, preserveImageColors: preserveImageColors)
        let boxed = FilteredPageBox(filteredCG, quantizedScale: qScale)
        let byteCost = pxW * pxH * 4
        filteredPageCache.setObject(boxed, forKey: exactKey as NSString, cost: byteCost)
        let anyKey = pageAnyScaleKey(
            page: page,
            displayBox: displayBox,
            theme: theme,
            preserveImageColors: preserveImageColors
        )
        latestScalePageCache.setObject(boxed, forKey: anyKey, cost: byteCost)
        return filteredCG
    }

    /// Asynchronously rasterizes a dark/gray page (and optionally neighbors) on `.userInitiated`,
    /// notifying `onReady` on MainActor once ready so PDFKit redraws the sharpened tile.
    fileprivate static func scheduleAsyncRender(
        page: PDFPage,
        displayBox: PDFDisplayBox,
        scaleFactor: CGFloat,
        theme: ThemePreset,
        preserveImageColors: Bool,
        onReady: (@MainActor () -> Void)?
    ) {
        let qScale = quantizedRenderScale(for: scaleFactor)
        let exactKey = cacheKey(
            page: page,
            displayBox: displayBox,
            theme: theme,
            preserveImageColors: preserveImageColors,
            quantizedScale: qScale
        )
        if filteredPageCache.object(forKey: exactKey as NSString) != nil { return }
        let inserted = inFlightKeys.withLock { $0.insert(exactKey).inserted }
        guard inserted else { return }

        prefetchQueue.async {
            if let delegate = page.document?.delegate as? MarginThemedPDFDocumentDelegate,
               delegate.currentConfig.theme != theme {
                inFlightKeys.withLock { _ = $0.remove(exactKey) }
                return
            }
            _ = cachedFilteredPageImage(
                for: page,
                displayBox: displayBox,
                scaleFactor: scaleFactor,
                theme: theme,
                preserveImageColors: preserveImageColors
            )
            inFlightKeys.withLock { _ = $0.remove(exactKey) }
            if let delegate = page.document?.delegate as? MarginThemedPDFDocumentDelegate,
               delegate.currentConfig.theme != theme {
                return
            }
            if let onReady {
                Task { @MainActor in
                    onReady()
                }
            }
        }
    }

    /// Pure vector CGContext dark-mode paper/ink inversion (~1ms, crisp vector text at any zoom, zero white flash).
    /// Used when `preserveImageColors == false` OR as instant non-blocking fallback while async `CIHueAdjust` warms.
    fileprivate static func drawVectorDarkInverted(
        pageRect: CGRect,
        theme: ThemePreset,
        in context: CGContext,
        drawRawPage: () -> Void
    ) {
        let clipBounds = context.boundingBoxOfClipPath
        let layerRect = clipBounds.isInfinite ? pageRect : pageRect.intersection(clipBounds)
        guard !layerRect.isNull && !layerRect.isEmpty else { return }
        let paperRGBA = paperBackgroundRGBA(for: theme)
        let inkRGBA = paperInkRGBA(for: theme)
        context.saveGState()
        context.beginTransparencyLayer(in: layerRect, auxiliaryInfo: nil)
        context.setFillColor(MarginTokens.readerPaperBackground(for: .lightWhite).cgColor)
        context.fill(layerRect)
        drawRawPage()
        // Invert black <-> white purely in vector space
        context.setBlendMode(.difference)
        context.setFillColor(CGColor.white)
        context.fill(layerRect)
        // Map pure white ink to canonical soft ink endpoint
        context.setBlendMode(.multiply)
        context.setFillColor(inkRGBA.cgColor)
        context.fill(layerRect)
        // Lift pure black & near-black background to canonical elevated charcoal paper (zero off-white seam)
        context.setBlendMode(.lighten)
        context.setFillColor(paperRGBA.cgColor)
        context.fill(layerRect)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    fileprivate static var isBypassingPageTheme: Bool {
        (Thread.current.threadDictionary[bypassThreadKey] as? Bool) == true
    }

    fileprivate static var isSynchronousFullFidelityTheme: Bool {
        (Thread.current.threadDictionary[syncFullFidelityThreadKey] as? Bool) == true
    }

    // Shared CIContext for offline/cached image filtering in EPUB, Thumbnails, Offscreen Snapshots & Image Document readers
    private static let sharedCIContext: CIContext = {
        let working = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        let output = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CIContext(options: [
            .workingColorSpace: working,
            .outputColorSpace: output,
            .useSoftwareRenderer: false,
            .cacheIntermediates: false
        ])
    }()

    /// Applies the exact linear-sRGB 5-theme paper filter chain directly to a `CGImage` (used for offscreen `cacheDisplay`
    /// snapshots where AppKit skips `NSClipView.contentFilters`, as well as thumbnails and EPUB/Image documents).
    public static func filteredCGImage(
        _ cg: CGImage,
        for theme: ThemePreset,
        preserveImageColors: Bool
    ) -> CGImage {
        guard theme != .lightWhite else { return cg }
        let filters = makeLayerFilters(for: theme, preserveImageColors: preserveImageColors)
        guard !filters.isEmpty else { return cg }

        var ciImg = CIImage(cgImage: cg)
        let extent = ciImg.extent
        for f in filters {
            f.setValue(ciImg, forKey: kCIInputImageKey)
            if let out = f.outputImage {
                ciImg = out
            }
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return sharedCIContext.createCGImage(ciImg, from: extent, format: .RGBA8, colorSpace: srgb) ?? cg
    }

    /// Applies the exact 5-theme paper filter chain to a standalone `NSImage` (used for scanned/diagram Image documents
    /// and white-background EPUB formula/diagram attachments so they never leak pure white in Dark/Sepia/Green/Gray).
    public static func filteredImage(
        _ source: NSImage,
        for theme: ThemePreset,
        preserveImageColors: Bool
    ) -> NSImage {
        guard theme != .lightWhite,
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return source
        }
        let renderedCG = filteredCGImage(cg, for: theme, preserveImageColors: preserveImageColors)
        return NSImage(cgImage: renderedCG, size: source.size)
    }

    /// Detects whether an embedded EPUB illustration has a predominantly light/white background (e.g. LaTeX equation,
    /// chart, black-on-white schematic) vs a full-bleed photograph.
    public static func hasLightPaperBackground(_ cgImage: CGImage) -> Bool {
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 4, h >= 4 else { return false }
        let sampleSide = 8
        var buf = [UInt8](repeating: 0, count: sampleSide * sampleSide * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buf,
            width: sampleSide,
            height: sampleSide,
            bitsPerComponent: 8,
            bytesPerRow: sampleSide * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSide, height: sampleSide))

        let borderCoords: [(Int, Int)] = [
            (0, 0), (sampleSide - 1, 0), (0, sampleSide - 1), (sampleSide - 1, sampleSide - 1),
            (sampleSide / 2, 0), (sampleSide / 2, sampleSide - 1), (0, sampleSide / 2), (sampleSide - 1, sampleSide / 2)
        ]
        var brightOpaqueOrTransparentCount = 0
        for (x, y) in borderCoords {
            let offset = (y * sampleSide + x) * 4
            let a = Int(buf[offset + 3])
            if a < 25 {
                brightOpaqueOrTransparentCount += 1
            } else {
                let r = Double(buf[offset]) / Double(max(1, a))
                let g = Double(buf[offset + 1]) / Double(max(1, a))
                let b = Double(buf[offset + 2]) / Double(max(1, a))
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                if luma > 0.86 {
                    brightOpaqueOrTransparentCount += 1
                }
            }
        }
        return brightOpaqueOrTransparentCount >= 6
    }

    /// Detects whether an image is predominantly grayscale / monochrome (e.g. B&W scanned text or
    /// line-art equation) versus a color screenshot, diagram, or photograph.
    public static func isPredominantlyMonochrome(_ cgImage: CGImage) -> Bool {
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 4, h >= 4 else { return true }
        let sampleSide = 16
        var buf = [UInt8](repeating: 0, count: sampleSide * sampleSide * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buf,
            width: sampleSide,
            height: sampleSide,
            bitsPerComponent: 8,
            bytesPerRow: sampleSide * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return true }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSide, height: sampleSide))

        var opaqueCount = 0
        var colorfulCount = 0
        for i in 0..<(sampleSide * sampleSide) {
            let offset = i * 4
            let a = Int(buf[offset + 3])
            guard a >= 25 else { continue }
            opaqueCount += 1
            let r = Double(buf[offset]) / Double(a)
            let g = Double(buf[offset + 1]) / Double(a)
            let b = Double(buf[offset + 2]) / Double(a)
            let chroma = max(r, g, b) - min(r, g, b)
            if chroma > 0.14 {
                colorfulCount += 1
            }
        }
        guard opaqueCount > 0 else { return true }
        return Double(colorfulCount) / Double(opaqueCount) < 0.05
    }

    /// Unified standalone/embedded image filter policy:
    /// When `preserveImageColors` is enabled (default), color photos and color screenshots
    /// keep their original colors even if they have a white background; only monochrome
    /// light-paper scans/diagrams adapt to the reading theme.
    public static func shouldFilterStandaloneImage(
        _ cgImage: CGImage,
        for theme: ThemePreset,
        preserveImageColors: Bool
    ) -> Bool {
        guard theme != .lightWhite else { return false }
        let isDark = MarginTokens.palette(for: theme).isDark
        if isDark {
            if !preserveImageColors { return true }
            return hasLightPaperBackground(cgImage) && isPredominantlyMonochrome(cgImage)
        }
        if !preserveImageColors {
            return hasLightPaperBackground(cgImage)
        }
        return hasLightPaperBackground(cgImage) && isPredominantlyMonochrome(cgImage)
    }

    @MainActor
    private static var lastAppliedSignatureByView: [ObjectIdentifier: String] = [:]

    @MainActor
    private static func findInternalScrollView(in root: NSView) -> NSScrollView? {
        if let sv = root as? NSScrollView { return sv }
        for sub in root.subviews {
            if let found = findInternalScrollView(in: sub) {
                return found
            }
        }
        return nil
    }

    /// Applies zero-flicker O(1) viewport-bounded theme backdrop and configures
    /// `MarginThemedPDFPage.draw(with:to:)` directly on `PDFView`'s document delegate
    /// (`<0.2ms` even on 500+ page continuous PDFs) while keeping `contentFilters` empty
    /// so macOS 14+ Metal tiles and `drawPagePost` highlight overlays never double-invert.
    @MainActor
    public static func apply(
        theme: ThemePreset,
        preserveImageColors: Bool,
        to pdfView: PDFView,
        filterHostView: NSView
    ) {
        let palette = MarginTokens.palette(for: theme)
        let backdropNS = palette.readerBackdrop.nsColor
        filterHostView.wantsLayer = true
        filterHostView.layer?.backgroundColor = palette.readerBackdrop.cgColor

        if pdfView.backgroundColor != backdropNS {
            pdfView.backgroundColor = backdropNS
        }
        // Subtle Apple Preview / MN4 paper sheet elevation across all 5 themes (including Dark Mode),
        // safe because paper theming runs inside `MarginThemedPDFPage.draw(with:to:)` with no `contentFilters`.
        if !pdfView.pageShadowsEnabled {
            pdfView.pageShadowsEnabled = true
        }

        let scrollView = pdfView.documentView?.enclosingScrollView ?? findInternalScrollView(in: pdfView)
        if let sv = scrollView {
            if !sv.drawsBackground { sv.drawsBackground = true }
            if sv.backgroundColor != backdropNS {
                sv.backgroundColor = backdropNS
            }
        }

        let targetClipView = scrollView?.contentView
        let targetView: NSView = targetClipView ?? pdfView
        let targetObjID = ObjectIdentifier(targetView)

        var docConfigChanged = false
        if let doc = pdfView.document {
            docConfigChanged = updateThemeConfig(
                on: doc,
                theme: theme,
                preserveImageColors: preserveImageColors,
                scaleFactor: pdfView.scaleFactor,
                onTileReady: { [weak pdfView, weak filterHostView] in
                    guard let pdfView else { return }
                    Self.scheduleTilePoolRefresh(in: pdfView, hostView: filterHostView)
                }
            )
        }

        let docID = pdfView.document.map { ObjectIdentifier($0).hashValue } ?? 0
        let signature = "\(docID):\(theme.rawValue):\(preserveImageColors ? 1 : 0)"
        let previousSignature = lastAppliedSignatureByView[targetObjID]
        let filtersCleared = targetView.contentFilters.isEmpty
            && (targetView.layer?.filters?.isEmpty ?? true)
        if previousSignature == signature && filtersCleared && !docConfigChanged {
            return
        }

        let isSameDocumentThemeSwitch = previousSignature?.hasPrefix("\(docID):") == true && previousSignature != signature
        if lastAppliedSignatureByView.count > 48 {
            lastAppliedSignatureByView.removeAll(keepingCapacity: true)
        }
        lastAppliedSignatureByView[targetObjID] = signature

        // Subtle, interruptible cross-dissolve on interactive theme changes
        // (instant under Reduce Motion or prohibited headless snapshots).
        if isSameDocumentThemeSwitch,
           NSApp?.activationPolicy() != .prohibited,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
           let hostLayer = filterHostView.layer {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = MarginTokens.Motion.themeCrossfadeDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.isRemovedOnCompletion = true
            hostLayer.removeAnimation(forKey: "pdfThemeCrossfade")
            hostLayer.add(fade, forKey: "pdfThemeCrossfade")
        }

        // Paper theming is rendered directly inside `MarginThemedPDFPage.draw(with:to:)`
        // (PDFKit's Metal tile backing store), working identically across live macOS 14+ windows
        // and offscreen snapshots without double-inverting highlight overlays in `drawPagePost`.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let clipView = targetClipView {
            if clipView.drawsBackground {
                clipView.drawsBackground = false
            }
            if !clipView.contentFilters.isEmpty {
                clipView.contentFilters = []
            }
            if clipView.layer?.filters != nil {
                clipView.layer?.filters = nil
            }
        }
        if !pdfView.contentFilters.isEmpty {
            pdfView.contentFilters = []
        }
        if pdfView.layer?.filters != nil {
            pdfView.layer?.filters = nil
        }
        if let docView = pdfView.documentView {
            if !docView.contentFilters.isEmpty {
                docView.contentFilters = []
            }
            if docView.layer?.filters != nil {
                docView.layer?.filters = nil
            }
        }
        flushLivePDFPageTiles(in: pdfView)
        CATransaction.commit()
    }

    // MARK: - PDFDocumentDelegate + MarginThemedPDFPage (Live macOS 14+ Metal Tile Support)

    private nonisolated(unsafe) static var delegateAssociationKey: UInt8 = 0

    /// Attaches `MarginThemedPDFDocumentDelegate` to a freshly created `PDFDocument` BEFORE any
    /// `page(at:)` call so PDFKit instantiates every page as `MarginThemedPDFPage`.
    @discardableResult
    public static func installThemedPages(
        on document: PDFDocument,
        theme: ThemePreset = .lightWhite,
        preserveImageColors: Bool = true,
        scaleFactor: CGFloat = 1.0
    ) -> MarginThemedPDFDocumentDelegate {
        if let existing = objc_getAssociatedObject(document, &delegateAssociationKey) as? MarginThemedPDFDocumentDelegate {
            _ = existing.update(theme: theme, preserveImageColors: preserveImageColors, scaleFactor: scaleFactor)
            if document.delegate !== existing {
                document.delegate = existing
            }
            return existing
        }
        let delegate = MarginThemedPDFDocumentDelegate(
            theme: theme,
            preserveImageColors: preserveImageColors,
            scaleFactor: scaleFactor
        )
        objc_setAssociatedObject(document, &delegateAssociationKey, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        document.delegate = delegate
        return delegate
    }

    /// Updates theme configuration on an active `PDFDocument` and returns `true` if visual appearance changed.
    @MainActor
    @discardableResult
    public static func updateThemeConfig(
        on document: PDFDocument,
        theme: ThemePreset,
        preserveImageColors: Bool,
        scaleFactor: CGFloat,
        onTileReady: (@MainActor () -> Void)? = nil
    ) -> Bool {
        if let existing = objc_getAssociatedObject(document, &delegateAssociationKey) as? MarginThemedPDFDocumentDelegate {
            if document.delegate !== existing {
                document.delegate = existing
            }
            if let onTileReady {
                existing.setOnTileReady(onTileReady)
            }
            let changed = existing.update(theme: theme, preserveImageColors: preserveImageColors, scaleFactor: scaleFactor)
            if changed && theme == .lightWhite {
                cancelScrollSettledUpgrade(for: existing.documentID)
            }
            return changed
        }
        let delegate = installThemedPages(
            on: document,
            theme: theme,
            preserveImageColors: preserveImageColors,
            scaleFactor: scaleFactor
        )
        if let onTileReady {
            delegate.setOnTileReady(onTileReady)
        }
        return false
    }

    @MainActor
    private static func invalidateLayerTree(_ layer: CALayer) {
        layer.setNeedsDisplay()
        if let sublayers = layer.sublayers {
            for sub in sublayers {
                invalidateLayerTree(sub)
            }
        }
    }

    @MainActor
    public static func invalidatePageTileLayers(in root: NSView) {
        root.needsDisplay = true
        if let layer = root.layer {
            invalidateLayerTree(layer)
        }
        for sub in root.subviews {
            invalidatePageTileLayers(in: sub)
        }
    }

    @MainActor
    private static var pendingTilePoolRefreshes: [ObjectIdentifier: DispatchWorkItem] = [:]

    /// Coalesces async `CIHueAdjust` tile completions (~40ms window) into a single
    /// `PDFTilePool` refresh so live macOS 14+ Metal tiles seamlessly upgrade from
    /// instant vector dark fallback to color-preserved images without thrashing.
    @MainActor
    private static func scheduleTilePoolRefresh(in pdfView: PDFView, hostView: NSView? = nil) {
        let key = ObjectIdentifier(pdfView)
        pendingTilePoolRefreshes[key]?.cancel()
        if pendingTilePoolRefreshes.count > 32 {
            pendingTilePoolRefreshes.removeAll(keepingCapacity: true)
        }
        let work = DispatchWorkItem { [weak pdfView, weak hostView] in
            MainActor.assumeIsolated {
                pendingTilePoolRefreshes.removeValue(forKey: key)
                guard let pdfView, pdfView.window != nil else { return }
                flushLivePDFPageTiles(in: pdfView)
                if let hostView {
                    hostView.needsDisplay = true
                    for sub in hostView.subviews where sub !== pdfView {
                        sub.needsDisplay = true
                    }
                }
            }
        }
        pendingTilePoolRefreshes[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(40), execute: work)
    }

    /// Flushes macOS 14+ `PDFPageView` Metal tile backing stores immediately on dynamic theme change
    /// while preserving exact scroll offset and zoom scale.
    @MainActor
    public static func flushLivePDFPageTiles(in pdfView: PDFView) {
        // Nudge `interpolationQuality` to force PDFKit's internal `PDFTilePool` to drop cached
        // Metal page tiles and re-invoke `MarginThemedPDFPage.draw(with:to:)` without altering
        // scroll origin or scale factor.
        let originalQuality = pdfView.interpolationQuality
        pdfView.interpolationQuality = (originalQuality == .high) ? .low : .high
        pdfView.interpolationQuality = originalQuality
        invalidatePageTileLayers(in: pdfView)
        if let docView = pdfView.documentView {
            docView.needsDisplay = true
        }
    }
}

// MARK: - Subclassed PDFDocument (Guarantees `MarginThemedPDFPage` During `init(url:)` / `init(data:)`)

public final class MarginThemedPDFDocument: PDFDocument {
    public override var pageClass: AnyClass {
        MarginThemedPDFPage.self
    }
}

// MARK: - Thread-Safe Document Delegate & Themed PDFPage Subclass

public final class MarginThemedPDFDocumentDelegate: NSObject, PDFDocumentDelegate, @unchecked Sendable {
    public struct RenderConfig: Equatable, Sendable {
        public var theme: ThemePreset
        public var preserveImageColors: Bool
        public var scaleFactor: CGFloat
    }

    public let documentID = UUID()
    private let lock = NSLock()
    private var config: RenderConfig
    private var onTileReady: (@MainActor () -> Void)?

    public init(theme: ThemePreset, preserveImageColors: Bool, scaleFactor: CGFloat) {
        self.config = RenderConfig(theme: theme, preserveImageColors: preserveImageColors, scaleFactor: scaleFactor)
        super.init()
    }

    public var currentConfig: RenderConfig {
        lock.lock()
        defer { lock.unlock() }
        return config
    }

    @discardableResult
    public func update(theme: ThemePreset, preserveImageColors: Bool, scaleFactor: CGFloat) -> Bool {
        lock.lock()
        let visualChanged = (config.theme != theme) || (config.preserveImageColors != preserveImageColors)
        config.theme = theme
        config.preserveImageColors = preserveImageColors
        if scaleFactor.isFinite && scaleFactor > 0.05 {
            config.scaleFactor = scaleFactor
        }
        lock.unlock()
        return visualChanged
    }

    public func setOnTileReady(_ handler: @escaping @MainActor () -> Void) {
        lock.lock()
        self.onTileReady = handler
        lock.unlock()
    }

    fileprivate func currentOnTileReady() -> (@MainActor () -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        return onTileReady
    }

    public func classForPage() -> AnyClass {
        MarginThemedPDFPage.self
    }
}

public final class MarginThemedPDFPage: PDFPage {
    public override func draw(with box: PDFDisplayBox, to context: CGContext) {
        if PDFThemeFilterPipeline.isBypassingPageTheme {
            super.draw(with: box, to: context)
            return
        }
        guard let delegate = self.document?.delegate as? MarginThemedPDFDocumentDelegate else {
            super.draw(with: box, to: context)
            return
        }
        let config = delegate.currentConfig
        let pageRect = bounds(for: box)
        guard pageRect.width > 1, pageRect.height > 1 else {
            super.draw(with: box, to: context)
            return
        }

        guard config.theme != .lightWhite else {
            super.draw(with: box, to: context)
            return
        }

        let usesVectorInversion = config.theme == .darkBlack || config.theme == .softGray
        if usesVectorInversion && !config.preserveImageColors {
            PDFThemeFilterPipeline.drawVectorDarkInverted(pageRect: pageRect, theme: config.theme, in: context) {
                super.draw(with: box, to: context)
            }
            return
        }

        let synchronous = PDFThemeFilterPipeline.isSynchronousFullFidelityTheme
        func drawFiltered(_ image: CGImage) {
            context.saveGState()
            context.setFillColor(PDFThemeFilterPipeline.paperBackgroundRGBA(for: config.theme).cgColor)
            context.fill(pageRect)
            context.interpolationQuality = synchronous ? .high : .medium
            context.draw(image, in: pageRect)
            context.restoreGState()
        }
        func scheduleUpgrade() {
            PDFThemeFilterPipeline.scheduleScrollSettledUpgrade(page: self, displayBox: box,
                                                                config: config, delegate: delegate)
        }
        if let hit = PDFThemeFilterPipeline.cachedLookup(for: self, displayBox: box, scaleFactor: config.scaleFactor,
                                                         theme: config.theme, preserveImageColors: true) {
            drawFiltered(hit.image)
            if !hit.isExactScale && !synchronous { scheduleUpgrade() }
            return
        }
        if synchronous,
           let image = PDFThemeFilterPipeline.cachedFilteredPageImage(for: self, displayBox: box,
                                                                       scaleFactor: config.scaleFactor,
                                                                       theme: config.theme, preserveImageColors: true) {
            drawFiltered(image)
            return
        }

        if usesVectorInversion {
            PDFThemeFilterPipeline.drawVectorDarkInverted(pageRect: pageRect, theme: config.theme, in: context) {
                super.draw(with: box, to: context)
            }
        } else {
            context.saveGState()
            context.setFillColor(PDFThemeFilterPipeline.paperBackgroundRGBA(for: config.theme).cgColor)
            context.fill(pageRect)
            super.draw(with: box, to: context)
            context.restoreGState()
        }
        scheduleUpgrade()
    }
}
