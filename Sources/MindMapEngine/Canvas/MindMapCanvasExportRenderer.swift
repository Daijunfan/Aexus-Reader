import Foundation
import AppKit
import CoreGraphics
import MarginCore

// MARK: - High-DPI Offscreen MindMap Snapshot Renderer (`MindMapCanvasExportRenderer`)

public enum MindMapCanvasExportRenderer {

    /// Renders a complete high-DPI Retina `CGImage` of any `StudySet` MindMap using the exact 1:1 MarginNote 4
    /// 5-mode layout engine, pastel/composite dual-tier cards, smooth cubic S-Bezier branches, frames, and cross-links.
    public static func renderCGImage(
        nodes: [MindMapNode],
        frames: [MindMapFrame] = [],
        crossLinks: [CrossLink] = [],
        layoutStyle: MindMapLayoutStyle = .treeRight,
        theme: ThemePreset = .lightWhite,
        scale: CGFloat = 2.0,
        maxDimensionPixels: Int = 8192,
        recallMasked: Bool = false,
        showDotGrid: Bool = false
    ) -> CGImage? {
        let snapshot = AdvancedMindMapLayoutEngine.buildSnapshot(
            nodes: nodes,
            frames: frames,
            crossLinks: crossLinks,
            layoutStyle: layoutStyle
        )
        let wb = snapshot.worldBounds
        guard wb.width > 1, wb.height > 1 else { return nil }

        let rawPixelW = ceil(wb.width * scale)
        let rawPixelH = ceil(wb.height * scale)
        let clampFactor = min(1.0, CGFloat(maxDimensionPixels) / max(rawPixelW, rawPixelH))
        let effScale = max(0.25, scale * clampFactor)
        let pixelW = max(64, Int(ceil(wb.width * effScale)))
        let pixelH = max(64, Int(ceil(wb.height * effScale)))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        let palette = MarginTokens.palette(for: theme)
        let cache = MindMapCardBitmapCache(maxByteCost: 64 * 1024 * 1024)
        cache.synchronousDecodeThumbnails = true

        // Top-down world coordinate transform
        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: effScale, y: -effScale)
        ctx.translateBy(x: -wb.minX, y: -wb.minY)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)

        // 1. Authentic MarginNote 4 Smooth Canvas Ground
        ctx.setFillColor(palette.mindMapBackground.cgColor)
        ctx.fill(wb)

        if showDotGrid && effScale >= 0.75 && wb.width * wb.height <= 9_000_000 {
            let step: CGFloat = 24.0
            let startX = floor(wb.minX / step) * step
            let startY = floor(wb.minY / step) * step
            var dotRects: [CGRect] = []
            dotRects.reserveCapacity(Int((wb.width / step + 2) * (wb.height / step + 2)))
            var y = startY
            while y <= wb.maxY {
                var x = startX
                while x <= wb.maxX {
                    dotRects.append(CGRect(x: x - 0.65, y: y - 0.65, width: 1.3, height: 1.3))
                    x += step
                }
                y += step
            }
            if !dotRects.isEmpty {
                ctx.setFillColor(palette.mindMapGridDot.cgColor)
                ctx.fill(dotRects)
            }
        }

        // 2. MindMap Frames Background
        for rf in snapshot.resolvedFrames {
            MN4NodeCardRenderer.drawMindMapFrameBody(rf, in: ctx, palette: palette)
        }

        // 3. Framework Mode Curly Braces
        if layoutStyle == .framework {
            for group in snapshot.frameworkGroups {
                MN4NodeCardRenderer.drawFrameworkGroup(group, in: ctx, palette: palette)
            }
        }

        // 4. Smooth S-Bezier Branch Connectors
        for conn in snapshot.connectors {
            MN4NodeCardRenderer.drawBranchConnector(conn, in: ctx, palette: palette)
        }

        // 5. Cards (Ambient Shadow + 1:1 MN4 `.titleOnly` / `.composite` Vector Card)
        let validNodeIDs = Set(nodes.map(\.id))
        let lod: CanvasLODLevel = effScale < 0.40 ? .compact : .highDetail
        let rasterScale = max(2.0, min(4.0, effScale))
        let inset = MN4NodeCardRenderer.cardInset

        for node in snapshot.visibleNodes {
            guard let r = snapshot.nodeRects[node.id] else { continue }
            let isRoot = (snapshot.nodeDepths[node.id] ?? 0) == 0
            let hidden = snapshot.hiddenDescendantCounts[node.id] ?? 0

            if lod != .micro {
                MN4NodeCardRenderer.drawCardAmbientShadow(
                    for: r.insetBy(dx: inset, dy: inset),
                    in: ctx,
                    palette: palette
                )
            }

            ctx.saveGState()
            ctx.translateBy(x: r.minX, y: r.minY)
            cache.drawCardVectorContent(
                in: ctx,
                bounds: CGRect(origin: .zero, size: r.size),
                node: node,
                palette: palette,
                lod: lod,
                hiddenDescendantCount: hidden,
                isRoot: isRoot,
                recallMasked: recallMasked,
                rasterScale: rasterScale,
                validNodeIDs: validNodeIDs
            )
            ctx.restoreGState()

            let visibleChildCount = snapshot.childIDsByParent[node.id]?.count ?? 0
            if hidden > 0 || visibleChildCount > 0 {
                MN4NodeCardRenderer.drawParentBranchPortBadge(
                    for: node,
                    cardRect: r,
                    visibleChildCount: visibleChildCount,
                    hiddenDescendantCount: hidden,
                    layoutStyle: layoutStyle,
                    in: ctx,
                    palette: palette,
                    cache: cache,
                    drawText: lod != .micro
                )
            }
        }

        // 6. Frame Foreground Header Pills (Positioned Strictly Above Member Cards)
        for rf in snapshot.resolvedFrames {
            MN4NodeCardRenderer.drawMindMapFrameHeaderPill(rf, in: ctx, palette: palette, cache: cache)
        }

        // 7. CrossLinks (Obstacle-Aware Bezier Arcs + Vector Arrowheads + Midpoint Label Pill)
        for rl in snapshot.resolvedCrossLinks {
            MN4NodeCardRenderer.drawCrossLink(
                rl,
                in: ctx,
                palette: palette,
                cache: cache,
                showLabelPill: lod != .micro
            )
        }

        return ctx.makeImage()
    }

    public static func renderPNGData(
        nodes: [MindMapNode],
        frames: [MindMapFrame] = [],
        crossLinks: [CrossLink] = [],
        layoutStyle: MindMapLayoutStyle = .treeRight,
        theme: ThemePreset = .lightWhite,
        scale: CGFloat = 2.0,
        recallMasked: Bool = false
    ) -> Data? {
        guard let cgImage = renderCGImage(
            nodes: nodes,
            frames: frames,
            crossLinks: crossLinks,
            layoutStyle: layoutStyle,
            theme: theme,
            scale: scale,
            recallMasked: recallMasked
        ) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .png, properties: [:])
    }
}
