#!/usr/bin/env swift

import CoreGraphics
import Foundation
import ImageIO

// MARK: - Aexus Artwork
// V9 reference: MarginNote 4.4.6 AppIcon2.icns, read only, and the official
// /mn4/mn4-logo.png web image. The native silhouette, blue ramp and restrained
// light guide the material; the folded document and excerpt links remain Aexus.
// All coordinates use a 1024 x 1024, bottom-up design space. No installed app,
// network resource, font, random texture or GUI session is needed to render.

private enum IconInk {
    // Sampled from unobstructed rows of the original macOS icon in sRGB.
    static let blueTop: UInt32 = 0x33B2F9
    static let blueBottom: UInt32 = 0x0D83FD
    static let paperTop: UInt32 = 0xFFFFFF
    static let paperBottom: UInt32 = 0xF0F7FF
    static let foldedPaper: UInt32 = 0xD5EAFE
    static let pageEdge: UInt32 = 0xC7E1FA
    static let excerpt: UInt32 = 0x208DF0
    static let excerptWash: UInt32 = 0xDCEEFF
    static let secondaryInk: UInt32 = 0x86BCEB
    static let shadow: UInt32 = 0x07539F
}

@inline(__always)
private func rgba(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

/// Continuous native icon silhouette; the source's opaque bounds are 832/1024.
private func makeSquirclePath(in rect: CGRect) -> CGPath {
    let path = CGMutablePath()
    let power: CGFloat = 2 / 5
    for step in 0..<512 {
        let theta = CGFloat(step) / 512 * .pi * 2
        let x = cos(theta)
        let y = sin(theta)
        let point = CGPoint(
            x: rect.midX + rect.width / 2 * copysign(pow(abs(x), power), x),
            y: rect.midY + rect.height / 2 * copysign(pow(abs(y), power), y)
        )
        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()
    return path
}

private func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

private func drawGradient(
    in context: CGContext,
    colors: [CGColor],
    from start: CGPoint,
    to end: CGPoint
) {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) else {
        return
    }
    context.drawLinearGradient(
        gradient,
        start: start,
        end: end,
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}

private func fill(_ path: CGPath, in context: CGContext, color: CGColor) {
    context.addPath(path)
    context.setFillColor(color)
    context.fillPath()
}

private func fillRoundedRect(_ rect: CGRect, radius: CGFloat, in context: CGContext, color: CGColor) {
    fill(roundedRect(rect, radius: radius), in: context, color: color)
}

/// A real folded upper-right corner, not a letter or the original trademark.
private func makeDocumentPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 280, y: 236))
    path.addLine(to: CGPoint(x: 646, y: 236))
    path.addQuadCurve(to: CGPoint(x: 672, y: 262), control: CGPoint(x: 672, y: 236))
    path.addLine(to: CGPoint(x: 672, y: 660))
    path.addLine(to: CGPoint(x: 536, y: 796))
    path.addLine(to: CGPoint(x: 280, y: 796))
    path.addQuadCurve(to: CGPoint(x: 254, y: 770), control: CGPoint(x: 254, y: 796))
    path.addLine(to: CGPoint(x: 254, y: 262))
    path.addQuadCurve(to: CGPoint(x: 280, y: 236), control: CGPoint(x: 254, y: 236))
    path.closeSubpath()
    return path
}

private func drawDocument(in context: CGContext, pixelSize: Int) {
    let document = makeDocumentPath()
    let scale = CGFloat(pixelSize) / 1024

    // A narrow page edge and one soft contact shadow give the sheet its depth.
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -8 * scale),
        blur: 16 * scale,
        color: rgba(IconInk.shadow, alpha: 0.22)
    )
    context.translateBy(x: 0, y: -4)
    fill(document, in: context, color: rgba(IconInk.pageEdge))
    context.restoreGState()

    context.saveGState()
    context.addPath(document)
    context.clip()
    drawGradient(
        in: context,
        colors: [rgba(IconInk.paperTop), rgba(IconInk.paperBottom)],
        from: CGPoint(x: 460, y: 796),
        to: CGPoint(x: 460, y: 236)
    )
    context.restoreGState()

    // The turned corner sits on the paper; a fine crease replaces glass rims.
    let corner = CGMutablePath()
    corner.move(to: CGPoint(x: 536, y: 796))
    corner.addLine(to: CGPoint(x: 536, y: 684))
    corner.addQuadCurve(to: CGPoint(x: 560, y: 660), control: CGPoint(x: 536, y: 660))
    corner.addLine(to: CGPoint(x: 672, y: 660))
    corner.closeSubpath()
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: -2 * scale, height: -3 * scale),
        blur: 5 * scale,
        color: rgba(IconInk.shadow, alpha: 0.16)
    )
    fill(corner, in: context, color: rgba(IconInk.foldedPaper))
    context.restoreGState()

    context.saveGState()
    context.addPath(corner)
    context.clip()
    drawGradient(
        in: context,
        colors: [rgba(IconInk.paperTop), rgba(IconInk.foldedPaper)],
        from: CGPoint(x: 534, y: 792),
        to: CGPoint(x: 628, y: 654)
    )
    context.restoreGState()

    // The large blue margin excerpt survives small Dock/Finder representations.
    let compact = pixelSize <= 32
    fillRoundedRect(
        CGRect(x: 300, y: 470, width: 278, height: 106),
        radius: compact ? 12 : 10,
        in: context,
        color: rgba(IconInk.excerptWash)
    )
    fillRoundedRect(
        CGRect(x: 300, y: 470, width: compact ? 24 : 14, height: 106),
        radius: 7,
        in: context,
        color: rgba(IconInk.excerpt)
    )
    fillRoundedRect(
        CGRect(x: 338, y: compact ? 508 : 532, width: 184, height: compact ? 30 : 14),
        radius: compact ? 10 : 7,
        in: context,
        color: rgba(IconInk.excerpt)
    )

    // Tiny sizes deliberately omit hairlines instead of compressing noisy detail.
    if !compact {
        fillRoundedRect(CGRect(x: 302, y: 688, width: 162, height: 19), radius: 9.5,
                        in: context, color: rgba(IconInk.excerpt))
        fillRoundedRect(CGRect(x: 302, y: 642, width: 190, height: 12), radius: 6,
                        in: context, color: rgba(IconInk.secondaryInk))
        fillRoundedRect(CGRect(x: 338, y: 501, width: 146, height: 12), radius: 6,
                        in: context, color: rgba(IconInk.secondaryInk))
        fillRoundedRect(CGRect(x: 302, y: 410, width: 190, height: 12), radius: 6,
                        in: context, color: rgba(IconInk.secondaryInk, alpha: 0.72))
        fillRoundedRect(CGRect(x: 302, y: 370, width: 148, height: 12), radius: 6,
                        in: context, color: rgba(IconInk.secondaryInk, alpha: 0.72))
    }
}

private func drawExcerptLinks(in context: CGContext, pixelSize: Int) {
    let compact = pixelSize <= 32
    let scale = CGFloat(pixelSize) / 1024

    // One controlled branch connects the marked passage to two excerpt cards.
    // It keeps Aexus's reading-to-mindmap identity without nodes, glows or orbits
    // competing with the main paper silhouette.
    let branch = CGMutablePath()
    branch.move(to: CGPoint(x: 576, y: 522))
    branch.addLine(to: CGPoint(x: 604, y: 522))
    branch.addQuadCurve(to: CGPoint(x: 624, y: 502), control: CGPoint(x: 624, y: 522))
    branch.addLine(to: CGPoint(x: 624, y: 388))
    branch.addQuadCurve(to: CGPoint(x: 646, y: 366), control: CGPoint(x: 624, y: 366))
    branch.addLine(to: CGPoint(x: 698, y: 366))
    branch.move(to: CGPoint(x: 604, y: 522))
    branch.addLine(to: CGPoint(x: 698, y: 522))
    context.saveGState()
    context.addPath(branch)
    context.setLineWidth(compact ? 20 : 10)
    context.setLineJoin(.round)
    context.setLineCap(.round)
    context.setStrokeColor(rgba(IconInk.excerpt))
    context.strokePath()
    context.restoreGState()

    for centerY in [CGFloat(522), CGFloat(366)] {
        let card = roundedRect(CGRect(x: 680, y: centerY - 49, width: 126, height: 98), radius: 19)
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -4 * scale),
            blur: 8 * scale,
            color: rgba(IconInk.shadow, alpha: 0.20)
        )
        fill(card, in: context, color: rgba(IconInk.paperTop))
        context.restoreGState()

        fillRoundedRect(
            CGRect(x: 708, y: centerY - (compact ? 10 : 6), width: 70, height: compact ? 20 : 12),
            radius: compact ? 10 : 6,
            in: context,
            color: rgba(IconInk.excerpt)
        )
    }
}

// MARK: - Offscreen sRGB PNG Renderer

func renderIcon(pixelSize: Int) -> Data? {
    guard pixelSize > 0,
          let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: pixelSize * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
          ) else {
        return nil
    }
    context.clear(CGRect(x: 0, y: 0, width: CGFloat(pixelSize), height: CGFloat(pixelSize)))
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high
    let scale = CGFloat(pixelSize) / 1024
    context.scaleBy(x: scale, y: scale)

    let bounds = CGRect(x: 96, y: 96, width: 832, height: 832)
    let silhouette = makeSquirclePath(in: bounds)
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -16 * scale),
        blur: 18 * scale,
        color: rgba(0x000000, alpha: 0.19)
    )
    fill(silhouette, in: context, color: rgba(IconInk.blueBottom))
    context.restoreGState()

    context.saveGState()
    context.addPath(silhouette)
    context.clip()
    drawGradient(
        in: context,
        colors: [rgba(IconInk.blueTop), rgba(IconInk.blueBottom)],
        from: CGPoint(x: bounds.midX, y: bounds.maxY),
        to: CGPoint(x: bounds.midX, y: bounds.minY)
    )
    drawDocument(in: context, pixelSize: pixelSize)
    drawExcerptLinks(in: context, pixelSize: pixelSize)
    context.restoreGState()

    guard let image = context.makeImage(),
          let data = CFDataCreateMutable(kCFAllocatorDefault, 0),
          let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return data as Data
}

// MARK: - Existing --output / iconset Contract

func resolveOutputPath() -> URL {
    let args = CommandLine.arguments
    if let outIdx = args.firstIndex(of: "--output"), outIdx + 1 < args.count {
        let raw = args[outIdx + 1]
        if raw.hasPrefix("/") {
            return URL(fileURLWithPath: raw).standardizedFileURL
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(raw)
            .standardizedFileURL
    }
    let scriptPath = #filePath
    let scriptURL = scriptPath.hasPrefix("/")
        ? URL(fileURLWithPath: scriptPath).standardizedFileURL
        : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(scriptPath).standardizedFileURL
    return scriptURL.deletingLastPathComponent().appendingPathComponent("AppIcon.icns")
}

private enum IconGenerationError: Error, CustomStringConvertible {
    case renderFailed(String)
    case conversionFailed(Int32)
    case invalidContainer

    var description: String {
        switch self {
        case .renderFailed(let name): return "failed to render \(name)"
        case .conversionFailed(let status): return "iconutil failed with status \(status)"
        case .invalidContainer: return "iconutil produced an invalid ICNS container"
        }
    }
}

/// Flat vector art compresses well: the original MN4 ICNS is only 38,879 bytes.
/// Validate the actual container instead of rejecting an icon below 50 KB.
private func validateIconContainer(at url: URL) throws -> Int {
    let data = try Data(contentsOf: url)
    guard data.count >= 16, data.prefix(4) == Data("icns".utf8) else {
        throw IconGenerationError.invalidContainer
    }
    func length(at offset: Int) -> Int {
        data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
    }
    guard length(at: 4) == data.count else { throw IconGenerationError.invalidContainer }
    var offset = 8
    var elementCount = 0
    while offset + 8 <= data.count {
        let elementLength = length(at: offset + 4)
        guard elementLength >= 8, elementLength <= data.count - offset else {
            throw IconGenerationError.invalidContainer
        }
        offset += elementLength
        elementCount += 1
    }
    guard offset == data.count, elementCount > 0 else { throw IconGenerationError.invalidContainer }
    return data.count
}

private func generateIcon() throws {
    let outputURL = resolveOutputPath()
    let fm = FileManager.default
    try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let tempRoot = fm.temporaryDirectory.appendingPathComponent("AexusMarginReaderIcon-\(UUID().uuidString)")
    let iconsetURL = tempRoot.appendingPathComponent("AppIcon.iconset")
    try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempRoot) }

    let iconSpecs: [(filename: String, pixels: Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024)
    ]
    var renderedSizes: [Int: Data] = [:]
    for spec in iconSpecs {
        if renderedSizes[spec.pixels] == nil {
            guard let png = renderIcon(pixelSize: spec.pixels) else {
                throw IconGenerationError.renderFailed(spec.filename)
            }
            renderedSizes[spec.pixels] = png
        }
        guard let png = renderedSizes[spec.pixels] else {
            throw IconGenerationError.renderFailed(spec.filename)
        }
        try png.write(to: iconsetURL.appendingPathComponent(spec.filename))
    }

    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
    iconutil.standardError = FileHandle.standardError
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else {
        throw IconGenerationError.conversionFailed(iconutil.terminationStatus)
    }
    let byteSize = try validateIconContainer(at: outputURL)
    print("Successfully generated \(outputURL.path) (\(byteSize) bytes)")
}

do {
    try generateIcon()
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
