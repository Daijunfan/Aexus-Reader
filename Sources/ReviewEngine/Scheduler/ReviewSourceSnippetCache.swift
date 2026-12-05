import Foundation
import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import PDFKit
import MarginCore
import ReaderEngine
import MindMapEngine

final class ReviewSourceSnippetCache: @unchecked Sendable {
    static let shared = ReviewSourceSnippetCache()
    private let imageCache = NSCache<NSString, NSImage>()
    private let pdfDocCache = NSCache<NSString, PDFDocument>()
    // PDFDocument/PDFPage instances are shared across crop and full-page requests.
    private let renderingLock = NSRecursiveLock()

    private init() {
        imageCache.countLimit = 64
        // Retained pixel cost, independent from total process RSS.
        imageCache.totalCostLimit = 32 * 1024 * 1024
        pdfDocCache.countLimit = 4
    }

    static func rectCacheSignature(_ rect: CodableRect?) -> String {
        guard let r = rect else { return "nil" }
        return String(
            format: "%.4f_%.4f_%.4f_%.4f_%d",
            r.x, r.y, r.width, r.height, r.isNormalized ? 1 : 0
        )
    }

    static func cropCacheKey(
        docID: String,
        pageIndex: Int,
        highlightRect: CodableRect?,
        colorIndex: Int,
        themePreset: ThemePreset,
        preserveImageColors: Bool
    ) -> String {
        "crop#\(docID)#\(pageIndex)#\(rectCacheSignature(highlightRect))#\(colorIndex)#\(themePreset.rawValue)#\(preserveImageColors ? 1 : 0)"
    }

    func cachedImage(for key: String) -> NSImage? {
        imageCache.object(forKey: key as NSString)
    }

    func cachedPDFDocument(at filePath: String) -> PDFDocument? {
        if let hit = pdfDocCache.object(forKey: filePath as NSString) {
            return hit
        }
        guard FileManager.default.fileExists(atPath: filePath),
              let doc = PDFDocument(url: URL(fileURLWithPath: filePath)) else {
            return nil
        }
        pdfDocCache.setObject(doc, forKey: filePath as NSString)
        return doc
    }

    /// Geometry from imported PDF pages and annotations must remain representable
    /// before a bitmap size is converted to Int or passed to Core Graphics.
    private static func isFinitePositiveRect(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.width.isFinite && rect.height.isFinite
            && rect.width > 0 && rect.height > 0
            && rect.maxX.isFinite && rect.maxY.isFinite
    }

    private static func resolvedHighlightRect(
        _ highlightRect: CodableRect?, in mediaBounds: CGRect
    ) -> CGRect? {
        guard let rect = highlightRect,
              rect.x.isFinite, rect.y.isFinite,
              rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0 else { return nil }
        let resolved = rect.isNormalized
            ? CGRect(
                x: mediaBounds.minX + CGFloat(rect.x) * mediaBounds.width,
                y: mediaBounds.minY + CGFloat(rect.y) * mediaBounds.height,
                width: CGFloat(rect.width) * mediaBounds.width,
                height: CGFloat(rect.height) * mediaBounds.height
            )
            : rect.cgRect
        return isFinitePositiveRect(resolved) ? resolved : nil
    }

    /// Synchronously renders a crisp 2x Retina PDF excerpt crop filtered through `PDFThemeFilterPipeline`
    /// with un-inverted 16-color highlight overlay on top.
    func renderCrop(
        filePath: String,
        pageIndex: Int,
        highlightRect: CodableRect?,
        colorIndex: Int = 0,
        themePreset: ThemePreset = .lightWhite,
        preserveImageColors: Bool = true,
        key: String
    ) -> NSImage? {
        renderingLock.lock()
        defer { renderingLock.unlock() }
        if let hit = cachedImage(for: key) {
            return hit
        }
        guard let pdf = cachedPDFDocument(at: filePath),
              pageIndex >= 0,
              pageIndex < pdf.pageCount,
              let page = pdf.page(at: pageIndex) else {
            return nil
        }

        let mediaBounds = page.bounds(for: .mediaBox)
        guard Self.isFinitePositiveRect(mediaBounds),
              mediaBounds.width > 10, mediaBounds.height > 10 else {
            return nil
        }

        let highlightPDFRect = Self.resolvedHighlightRect(highlightRect, in: mediaBounds)
        let targetPDFRect: CGRect = {
            guard let raw = highlightPDFRect else {
                let h = min(mediaBounds.height, 230)
                return CGRect(x: mediaBounds.minX, y: mediaBounds.maxY - h - 36, width: mediaBounds.width, height: h)
            }
            return raw.insetBy(dx: -84, dy: -56).intersection(mediaBounds)
        }()

        let crop = (!Self.isFinitePositiveRect(targetPDFRect) || targetPDFRect.width < 20 || targetPDFRect.height < 16)
            ? mediaBounds : targetPDFRect
        let uniformScale = min(2.0, min(1120.0 / crop.width, 580.0 / crop.height))
        let scaledWidth = crop.width * uniformScale
        let scaledHeight = crop.height * uniformScale
        guard scaledWidth.isFinite, scaledHeight.isFinite else { return nil }
        let pixelW = max(64, Int(round(min(1120.0, scaledWidth))))
        let pixelH = max(48, Int(round(min(580.0, scaledHeight))))
        let logicalSize = NSSize(width: CGFloat(pixelW) / 2.0, height: CGFloat(pixelH) / 2.0)

        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bytesPerRow = pixelW * 4
        guard let rawCtx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        rawCtx.interpolationQuality = .high
        let whitePaper = MarginTokens.readerPaperBackground(for: .lightWhite)
        rawCtx.setFillColor(whitePaper.cgColor)
        rawCtx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        let sx = CGFloat(pixelW) / crop.width
        let sy = CGFloat(pixelH) / crop.height
        rawCtx.saveGState()
        rawCtx.scaleBy(x: sx, y: sy)
        rawCtx.translateBy(x: -crop.minX, y: -crop.minY)
        withExtendedLifetime(pdf) {
            page.draw(with: .mediaBox, to: rawCtx)
        }
        rawCtx.restoreGState()

        guard let rawCG = rawCtx.makeImage() else { return nil }
        let themedCG: CGImage
        if themePreset == .lightWhite {
            themedCG = rawCG
        } else {
            themedCG = PDFThemeFilterPipeline.filteredCGImage(
                rawCG,
                for: themePreset,
                preserveImageColors: preserveImageColors
            )
        }

        guard let outCtx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        outCtx.interpolationQuality = .high
        outCtx.draw(themedCG, in: CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        if let exactRect = highlightPDFRect {
            outCtx.saveGState()
            outCtx.scaleBy(x: sx, y: sy)
            outCtx.translateBy(x: -crop.minX, y: -crop.minY)
            let swatch = MarginTokens.swatch(colorIndex)
            let isDarkTheme = MarginTokens.palette(for: themePreset).isDark
            let markerRect = exactRect.insetBy(dx: -2, dy: -1.5)
            let markerPath = CGPath(roundedRect: markerRect, cornerWidth: 2, cornerHeight: 2, transform: nil)
            outCtx.addPath(markerPath)
            outCtx.setFillColor(swatch.base.withOpacity(isDarkTheme ? 0.26 : 0.28).cgColor)
            outCtx.fillPath()
            outCtx.addPath(markerPath)
            outCtx.setStrokeColor(swatch.cardHeader.withOpacity(0.55).cgColor)
            outCtx.setLineWidth(0.75)
            outCtx.strokePath()
            outCtx.restoreGState()
        }

        guard let finalCG = outCtx.makeImage() else { return nil }
        let img = NSImage(cgImage: finalCG, size: logicalSize)
        let pixelCost = finalCG.bytesPerRow * finalCG.height
        if pixelCost <= imageCache.totalCostLimit {
            imageCache.setObject(img, forKey: key as NSString, cost: pixelCost)
        }
        return img
    }

    func renderCropAsync(
        filePath: String,
        pageIndex: Int,
        highlightRect: CodableRect?,
        colorIndex: Int = 0,
        themePreset: ThemePreset = .lightWhite,
        preserveImageColors: Bool = true,
        key: String,
        completion: @escaping @Sendable (NSImage?) -> Void
    ) {
        if let hit = cachedImage(for: key) {
            completion(hit)
            return
        }
        Task.detached(priority: .userInitiated) {
            let img = self.renderCrop(
                filePath: filePath,
                pageIndex: pageIndex,
                highlightRect: highlightRect,
                colorIndex: colorIndex,
                themePreset: themePreset,
                preserveImageColors: preserveImageColors,
                key: key
            )
            completion(img)
        }
    }

    /// Synchronously renders a full PDF page at up to 2x Retina through `PDFThemeFilterPipeline`
    /// with an un-inverted 16-color highlight overlay. PDF drawing is direct, without
    /// capturing an offscreen AppKit view, and unusually tall pages use a bounded bitmap.
    func renderThemedFullPage(
        filePath: String,
        pageIndex: Int,
        highlightRect: CodableRect?,
        colorIndex: Int,
        themePreset: ThemePreset,
        preserveImageColors: Bool = true
    ) -> NSImage? {
        renderingLock.lock()
        defer { renderingLock.unlock() }
        // A request can be cancelled while waiting for another PDF draw.
        guard !Task.isCancelled else { return nil }
        let key = "fullpage#\(filePath)#\(pageIndex)#\(Self.rectCacheSignature(highlightRect))#\(colorIndex)#\(themePreset.rawValue)#\(preserveImageColors ? 1 : 0)"
        if let hit = cachedImage(for: key) {
            return hit
        }
        guard let pdf = cachedPDFDocument(at: filePath),
              pageIndex >= 0,
              pageIndex < pdf.pageCount,
              let page = pdf.page(at: pageIndex) else {
            return nil
        }
        let mediaBounds = page.bounds(for: .mediaBox)
        guard Self.isFinitePositiveRect(mediaBounds),
              mediaBounds.width > 10, mediaBounds.height > 10 else { return nil }
        let highlightPDFRect = Self.resolvedHighlightRect(highlightRect, in: mediaBounds)

        let targetLogicalWidth: CGFloat = 340.0
        let aspect = mediaBounds.height / mediaBounds.width
        let logicalW = targetLogicalWidth
        let logicalH = max(120.0, targetLogicalWidth * aspect)
        guard logicalH.isFinite else { return nil }
        // The cache's cost limit applies only after rendering. Bound temporary
        // contexts too: long PDF pages keep their layout aspect without allocating
        // an unbounded full-height bitmap. Ordinary pages still render at 2x.
        let maximumPixelDimension: CGFloat = 4096.0
        let scale = min(2.0, maximumPixelDimension / max(logicalW, logicalH))
        let pixelW = max(1, Int(round(min(maximumPixelDimension, logicalW * scale))))
        let pixelH = max(1, Int(round(min(maximumPixelDimension, logicalH * scale))))
        let bytesPerRow = pixelW * 4
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let rawCtx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        rawCtx.interpolationQuality = .high
        let whitePaper = MarginTokens.readerPaperBackground(for: .lightWhite)
        rawCtx.setFillColor(whitePaper.cgColor)
        rawCtx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        let sx = CGFloat(pixelW) / mediaBounds.width
        let sy = CGFloat(pixelH) / mediaBounds.height
        rawCtx.saveGState()
        rawCtx.scaleBy(x: sx, y: sy)
        rawCtx.translateBy(x: -mediaBounds.minX, y: -mediaBounds.minY)
        withExtendedLifetime(pdf) {
            page.draw(with: .mediaBox, to: rawCtx)
        }
        rawCtx.restoreGState()

        guard let rawCG = rawCtx.makeImage() else { return nil }
        let themedCG: CGImage
        if themePreset == .lightWhite {
            themedCG = rawCG
        } else {
            themedCG = PDFThemeFilterPipeline.filteredCGImage(
                rawCG,
                for: themePreset,
                preserveImageColors: preserveImageColors
            )
        }

        guard let outCtx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        outCtx.interpolationQuality = .high
        outCtx.draw(themedCG, in: CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        if let exactRect = highlightPDFRect {
            outCtx.saveGState()
            outCtx.scaleBy(x: sx, y: sy)
            outCtx.translateBy(x: -mediaBounds.minX, y: -mediaBounds.minY)
            let swatch = MarginTokens.swatch(colorIndex)
            let isDarkTheme = MarginTokens.palette(for: themePreset).isDark
            let markerRect = exactRect.insetBy(dx: -2.5, dy: -1.5)
            let markerPath = CGPath(roundedRect: markerRect, cornerWidth: 2, cornerHeight: 2, transform: nil)
            outCtx.addPath(markerPath)
            outCtx.setFillColor(swatch.base.withOpacity(isDarkTheme ? 0.26 : 0.28).cgColor)
            outCtx.fillPath()
            outCtx.addPath(markerPath)
            outCtx.setStrokeColor(swatch.cardHeader.withOpacity(0.55).cgColor)
            outCtx.setLineWidth(0.75)
            outCtx.strokePath()
            outCtx.restoreGState()
        }

        guard let cgImg = outCtx.makeImage() else { return nil }
        let nsImg = NSImage(cgImage: cgImg, size: NSSize(width: logicalW, height: logicalH))
        let pixelCost = cgImg.bytesPerRow * cgImg.height
        if pixelCost <= imageCache.totalCostLimit {
            imageCache.setObject(nsImg, forKey: key as NSString, cost: pixelCost)
        }
        return nsImg
    }
}

// MARK: - 5-Theme Synced PDF Context Page Viewer (`ReviewContextPDFPageView`)

struct ReviewContextPDFPageView: View {
    let filePath: String
    let pageIndex: Int
    let highlightRect: CodableRect?
    let colorIndex: Int
    let zoomScale: CGFloat
    let themePreset: ThemePreset
    let preserveImageColors: Bool

    @State private var renderedPage: NSImage?
    @State private var completedRequestKey: String?

    var palette: MarginThemePalette { MarginTokens.palette(for: themePreset) }

    private var pageRequestKey: String {
        "fullpage#\(filePath)#\(pageIndex)#\(ReviewSourceSnippetCache.rectCacheSignature(highlightRect))#\(colorIndex)#\(themePreset.rawValue)#\(preserveImageColors ? 1 : 0)"
    }

    var body: some View {
        let effectiveZoom = zoomScale > 0.1 ? max(0.7, min(2.5, zoomScale)) : 1.0
        let rendered = completedRequestKey == pageRequestKey ? renderedPage
            : ReviewSourceSnippetCache.shared.cachedImage(for: pageRequestKey)

        GeometryReader { geo in
            ScrollView([.vertical, .horizontal], showsIndicators: true) {
                if let img = rendered {
                    let availW = max(120, geo.size.width - 20)
                    let displayW = availW * effectiveZoom
                    let displayH = displayW * (img.size.height / max(1, img.size.width))

                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: displayW, height: displayH)
                        .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .stroke(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                        )
                        .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
                        .padding(MarginTokens.Spacing.md)
                        .frame(minWidth: geo.size.width, alignment: .top)
                } else {
                    Text(completedRequestKey == pageRequestKey ? "无法加载对应文档页面" : "正在载入原书页面…")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        .background(palette.readerBackdrop.color)
        .task(id: pageRequestKey) {
            let key = pageRequestKey
            if let cached = ReviewSourceSnippetCache.shared.cachedImage(for: key) {
                renderedPage = cached
                completedRequestKey = key
                return
            }
            let path = filePath, page = pageIndex, rect = highlightRect, color = colorIndex
            let theme = themePreset, preserve = preserveImageColors
            let worker = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil as NSImage? }
                return ReviewSourceSnippetCache.shared.renderThemedFullPage(
                    filePath: path, pageIndex: page, highlightRect: rect,
                    colorIndex: color, themePreset: theme, preserveImageColors: preserve
                )
            }
            let image = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, pageRequestKey == key else { return }
            renderedPage = image
            completedRequestKey = key
        }
    }
}
