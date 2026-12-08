import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import MindMapCore

/// Local, synchronous export. Vector exports and raster exports share exactly the
/// same scene and use the core layout engine rather than a separate tree layout.
public enum MindMapExport {
    public enum ExportError: LocalizedError {
        case unsupportedFormat(String), invalidScale, emptyWorkbook, invalidLayout, imageTooLarge, encodingFailed
        public var errorDescription: String? {
            switch self {
            case .unsupportedFormat(let name): "Unsupported export format: \(name)"
            case .invalidScale: "Export scale must be finite and greater than zero."
            case .emptyWorkbook: "The workbook has no sheets."
            case .invalidLayout: "The sheet has no valid drawable layout."
            case .imageTooLarge: "Raster export exceeds 32,768 pixels per side or 100 megapixels. Reduce scale or choose SVG/PDF."
            case .encodingFailed: "Could not encode the exported document."
            }
        }
    }

    public static func write(_ book: Workbook, format: String, to url: URL,
                             scale: Double = 1, transparent: Bool = false,
                             sheetID: UUID? = nil, branchID: UUID? = nil) throws {
        let name = format.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scoped = scopedWorkbook(book, sheetID: sheetID, branchID: branchID)
        guard !scoped.sheets.isEmpty else { throw ExportError.emptyWorkbook }
        switch name {
        case "xmind":
            try MindMapArchive.save(scoped, to: url)
        case "json":
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(scoped).write(to: url, options: .atomic)
        case "md", "markdown":
            try text(ExportTextFormats.markdown(scoped), to: url)
        case "txt", "text":
            try text(ExportTextFormats.plainText(scoped), to: url)
        case "html", "htm":
            try text(ExportTextFormats.html(scoped), to: url)
        case "mm", "freemind":
            try text(ExportTextFormats.freeMind(scoped), to: url)
        case "csv":
            try text(ExportTextFormats.csv(scoped), to: url)
        case "opml":
            try text(ExportTextFormats.opml(scoped), to: url)
        case "mermaid", "mmd":
            try text(ExportTextFormats.mermaid(scoped), to: url)
        case "svg", "pdf", "png", "jpg", "jpeg":
            guard scale.isFinite, scale > 0 else { throw ExportError.invalidScale }
            let isJPEG = name == "jpg" || name == "jpeg"
            let effectiveTransparent = isJPEG ? false : transparent
            var pages: [Scene] = []
            var stackedSize = CGSize.zero
            for sheet in scoped.sheets {
                let gap: CGFloat = pages.isEmpty ? 0 : 24
                let prefix = (name == "png" || isJPEG) ? CGSize(width: stackedSize.width, height: stackedSize.height + gap) : nil
                let page = try Scene(sheet: sheet, includeHeading: scoped.sheets.count > 1,
                                     transparent: effectiveTransparent, imageScale: scale,
                                     embedImageData: name == "svg", rasterPrefix: prefix)
                pages.append(page)
                stackedSize = CGSize(width: max(stackedSize.width, page.size.width),
                                     height: stackedSize.height + gap + page.size.height)
            }
            switch name {
            case "svg": try text(svg(pages, scale: scale, transparent: effectiveTransparent), to: url)
            case "pdf": try pdf(pages, scale: scale, to: url)
            case "jpg", "jpeg": try raster(pages, scale: scale, transparent: false, utType: UTType.jpeg, to: url)
            default: try raster(pages, scale: scale, transparent: effectiveTransparent, utType: UTType.png, to: url)
            }
        default: throw ExportError.unsupportedFormat(format)
        }
    }

    /// Render PNG image bytes directly in memory for clipboard copy, previews, and CLI render.
    public static func pngData(
        for workbook: Workbook,
        sheetID: UUID? = nil,
        branchID: UUID? = nil,
        scale: Double = 2.0,
        transparent: Bool = false
    ) throws -> Data {
        guard scale.isFinite, scale > 0 else { throw ExportError.invalidScale }
        let scoped = scopedWorkbook(workbook, sheetID: sheetID, branchID: branchID)
        guard !scoped.sheets.isEmpty else { throw ExportError.emptyWorkbook }
        var pages: [Scene] = []
        var stackedSize = CGSize.zero
        for sheet in scoped.sheets {
            let gap: CGFloat = pages.isEmpty ? 0 : 24
            let prefix = CGSize(width: stackedSize.width, height: stackedSize.height + gap)
            let page = try Scene(sheet: sheet, includeHeading: scoped.sheets.count > 1,
                                 transparent: transparent, imageScale: scale,
                                 embedImageData: false, rasterPrefix: prefix)
            pages.append(page)
            stackedSize = CGSize(width: max(stackedSize.width, page.size.width),
                                 height: stackedSize.height + gap + page.size.height)
        }
        return try rasterData(pages, scale: scale, transparent: transparent, utType: UTType.png)
    }

    /// Render SVG XML directly in memory for clipboard copy, previews, and CLI render.
    public static func svgString(
        for workbook: Workbook,
        sheetID: UUID? = nil,
        branchID: UUID? = nil,
        transparent: Bool = false
    ) throws -> String {
        let scoped = scopedWorkbook(workbook, sheetID: sheetID, branchID: branchID)
        guard !scoped.sheets.isEmpty else { throw ExportError.emptyWorkbook }
        var pages: [Scene] = []
        for sheet in scoped.sheets {
            let page = try Scene(sheet: sheet, includeHeading: scoped.sheets.count > 1,
                                 transparent: transparent, imageScale: 1.0,
                                 embedImageData: true, rasterPrefix: nil)
            pages.append(page)
        }
        return try svg(pages, scale: 1.0, transparent: transparent)
    }

    /// Render a crisp thumbnail PNG (default 640×400) for `.xmind` archive previews and Finder QuickLook.
    public static func thumbnailPNG(for sheet: Sheet, size: CGSize = CGSize(width: 640, height: 400)) -> Data? {
        guard size.width >= 32, size.height >= 32,
              let scene = try? Scene(sheet: sheet, includeHeading: false, transparent: false,
                                     imageScale: 1, embedImageData: false) else { return nil }
        let width = Int(ceil(size.width)), height = Int(ceil(size.height))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let palette = Palette(sheet.theme)
        let bg = sheet.options.background.map(Ink.init) ?? palette.background
        context.setFillColor(bg.cg)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let pad: CGFloat = 16
        let availW = max(1, size.width - pad * 2)
        let availH = max(1, size.height - pad * 2)
        let fitScale = min(availW / max(1, scene.size.width), availH / max(1, scene.size.height))
        let drawW = scene.size.width * fitScale
        let drawH = scene.size.height * fitScale
        let offsetX = (size.width - drawW) / 2
        let offsetY = (size.height - drawH) / 2

        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: offsetX, y: offsetY)
        context.scaleBy(x: fitScale, y: fitScale)
        scene.draw(context)

        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func scopedWorkbook(_ book: Workbook, sheetID: UUID?, branchID: UUID?) -> Workbook {
        var result = book
        if let sheetID {
            result.sheets = book.sheets.filter { $0.id == sheetID }
        }
        if let branchID {
            for sheet in result.sheets {
                if let branch = sheet.find(branchID) {
                    var focused = sheet
                    focused.root = branch
                    focused.floating = []
                    let validIDs = Set(branch.flattened.map(\.id))
                    focused.relationships = sheet.relationships.filter { validIDs.contains($0.source) && validIDs.contains($0.target) }
                    focused.boundaries = sheet.boundaries.compactMap { b in
                        var copy = b
                        copy.topics = b.topics.filter { validIDs.contains($0) }
                        return copy.topics.isEmpty ? nil : copy
                    }
                    focused.summaries = sheet.summaries.compactMap { s in
                        var copy = s
                        copy.topics = s.topics.filter { validIDs.contains($0) }
                        return copy.topics.isEmpty ? nil : copy
                    }
                    result.sheets = [focused]
                    break
                }
            }
        }
        return result
    }

    private static func text(_ string: String, to url: URL) throws {
        try Data(string.utf8).write(to: url, options: .atomic)
    }

    fileprivate static func xml(_ input: String) -> String {
        ExportTextFormats.xml(input)
    }

    private static func combinedSize(_ pages: [Scene]) -> CGSize {
        CGSize(width: pages.map(\.size.width).max() ?? 1,
               height: pages.reduce(0) { $0 + $1.size.height } + CGFloat(max(0, pages.count - 1)) * 24)
    }

    private static func svg(_ pages: [Scene], scale: Double, transparent: Bool) throws -> String {
        let size = combinedSize(pages)
        let width = size.width * scale, height = size.height * scale
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { throw ExportError.invalidLayout }
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="\(num(width))" height="\(num(height))" viewBox="0 0 \(num(size.width)) \(num(size.height))">
        <title>Aexus Reader</title>
        """
        if !transparent { out += "\n<rect width=\"100%\" height=\"100%\" fill=\"#FFFFFF\"/>" }
        var y: CGFloat = 0
        for (pageIndex, page) in pages.enumerated() {
            out += "\n<g transform=\"translate(0 \(num(y)))\">"
            for (itemIndex, item) in page.items.enumerated() {
                // A workbook may reuse topic IDs across sheets. Document-local
                // page/item indices keep every clip reference unique and stable.
                out += "\n" + (try item.svg(clipID: "aexus-clip-p\(pageIndex)-i\(itemIndex)"))
            }
            out += "\n</g>"
            y += page.size.height + 24
        }
        return out + "\n</svg>\n"
    }

    private static func pdf(_ pages: [Scene], scale: Double, to url: URL) throws {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { throw ExportError.encodingFailed }
        var box = CGRect(origin: .zero, size: CGSize(width: pages[0].size.width * scale, height: pages[0].size.height * scale))
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0,
              let context = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextCreator: "Aexus Reader"] as CFDictionary)
        else { throw ExportError.encodingFailed }
        for page in pages {
            var pageBox = CGRect(origin: .zero, size: CGSize(width: page.size.width * scale, height: page.size.height * scale))
            guard pageBox.width.isFinite, pageBox.height.isFinite, pageBox.width > 0, pageBox.height > 0 else { throw ExportError.invalidLayout }
            let boxData = NSData(bytes: &pageBox, length: MemoryLayout<CGRect>.size)
            context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
            context.saveGState()
            context.translateBy(x: 0, y: pageBox.height)
            context.scaleBy(x: scale, y: -scale)
            page.draw(context)
            context.restoreGState()
            context.endPDFPage()
        }
        context.closePDF()
        try (data as Data).write(to: url, options: .atomic)
    }

    /// Reject an oversized accumulated artboard before decoding the next sheet's
    /// images, instead of allocating large thumbnails for an invalid PNG scale.
    fileprivate static func validateRasterSize(_ size: CGSize, scale: Double) throws {
        let width = ceil(size.width * scale), height = ceil(size.height * scale)
        guard width.isFinite, height.isFinite, width >= 1, height >= 1,
              width <= 32_768, height <= 32_768, width * height <= 100_000_000 else {
            throw ExportError.imageTooLarge
        }
    }

    private static func rasterData(_ pages: [Scene], scale: Double, transparent: Bool, utType: UTType) throws -> Data {
        let size = combinedSize(pages)
        let w = ceil(size.width * scale), h = ceil(size.height * scale)
        guard w.isFinite, h.isFinite, w >= 1, h >= 1, w <= 32_768, h <= 32_768, w * h <= 100_000_000 else {
            throw ExportError.imageTooLarge
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ExportError.encodingFailed }
        if !transparent {
            context.setFillColor(Ink.white.cg)
            context.fill(CGRect(x:0,y:0,width:w,height:h))
        }
        context.translateBy(x: 0, y: h)
        context.scaleBy(x: scale, y: -scale)
        var y: CGFloat = 0
        for page in pages {
            context.saveGState()
            context.translateBy(x: 0, y: y)
            page.draw(context)
            context.restoreGState()
            y += page.size.height + 24
        }
        guard let image = context.makeImage() else { throw ExportError.encodingFailed }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, utType.identifier as CFString, 1, nil)
        else { throw ExportError.encodingFailed }
        let props: CFDictionary? = utType == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary : nil
        CGImageDestinationAddImage(destination, image, props)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.encodingFailed }
        return data as Data
    }

    private static func raster(_ pages: [Scene], scale: Double, transparent: Bool, utType: UTType, to url: URL) throws {
        let data = try rasterData(pages, scale: scale, transparent: transparent, utType: utType)
        try data.write(to: url, options: .atomic)
    }
}

private func num(_ x: CGFloat) -> String {
    let rounded = (x * 1000).rounded() / 1000
    return rounded == 0 ? "0" : String(Double(rounded))
}

private struct Ink {
    let r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat
    init(_ hex: String) {
        let raw = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        let expanded = (raw.count == 3 || raw.count == 4) ? raw.map { String(repeating: String($0), count: 2) }.joined() : raw
        let bits = UInt64(expanded, radix: 16) ?? 0
        let rgba = expanded.count == 8 ? bits : ((bits << 8) | 255)
        r = CGFloat((rgba >> 24) & 255) / 255
        g = CGFloat((rgba >> 16) & 255) / 255
        b = CGFloat((rgba >> 8) & 255) / 255
        a = hex.lowercased() == "transparent" || hex.lowercased() == "none" ? 0 : CGFloat(rgba & 255) / 255
    }
    var cg: CGColor { CGColor(red: r, green: g, blue: b, alpha: a) }
    var hex: String { String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) }
    func withAlpha(_ opacity: CGFloat) -> Ink {
        Ink(r: r, g: g, b: b, a: max(0, min(1, opacity)))
    }
    func tint(_ opacity: CGFloat) -> Ink {
        Ink(r: r, g: g, b: b, a: a * opacity)
    }
    func mixed(with other: Ink, amount: CGFloat) -> Ink {
        Ink(r: r + (other.r-r)*amount, g: g + (other.g-g)*amount,
            b: b + (other.b-b)*amount, a: a + (other.a-a)*amount)
    }
    /// Keep the canvas's preferred ink when it remains legible after a custom
    /// fill, opacity or paper color is applied. Explicit text colors bypass this.
    func readable(on fill: Ink, paper: Ink, adjust: Bool) -> Ink {
        guard adjust else { return self }
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        func luminance(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGFloat {
            0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        let alpha = max(0, min(1, fill.a))
        let cr = fill.r * alpha + paper.r * (1 - alpha)
        let cg = fill.g * alpha + paper.g * (1 - alpha)
        let cb = fill.b * alpha + paper.b * (1 - alpha)
        let chroma = max(cr, max(cg, cb)) - min(cr, min(cg, cb))
        if alpha >= 0.85 && chroma >= 0.25 {
            let compositeHex = Ink(r: cr, g: cg, b: cb, a: 1).hex
            return Ink(ThemePalette.contrastingTextHex(for: compositeHex))
        }
        let background = luminance(cr, cg, cb)
        let foreground = luminance(r, g, b)
        if (max(background, foreground) + 0.05) / (min(background, foreground) + 0.05) >= 4.5 {
            return self
        }
        let dark = Ink("#172033")
        let darkLight = luminance(dark.r, dark.g, dark.b)
        let darkContrast = (max(background, darkLight) + 0.05) / (min(background, darkLight) + 0.05)
        let whiteContrast = 1.05 / (background + 0.05)
        if max(darkContrast, whiteContrast) >= 4.5 {
            return darkContrast >= whiteContrast ? dark : .white
        }
        // Compare the actual painted ink; branded dark can fail on mid-gray.
        return (background + 0.05) / 0.05 >= whiteContrast ? Ink("#000000") : .white
    }
    private init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) { self.r=r; self.g=g; self.b=b; self.a=a }
    static let white = Ink("#FFFFFF"), dark = Ink("#242A35"), muted = Ink("#697489"), none = Ink("transparent")
}

private struct Palette {
    let background: Ink, root: Ink, rootText: Ink, text: Ink, branches: [Ink]
    let boundary: Ink, relationship: Ink, summary: Ink, calloutFill: Ink, calloutText: Ink
    let solidMainTopics: Bool, defaultTapered: Bool
    let rootShape: String, mainShape: String, subtopicShape: String
    init(_ theme: String) {
        let palette = ThemePalette.lookup(theme)
        background = Ink(palette.canvas); root = Ink(palette.root); rootText = Ink(palette.rootText); text = Ink(palette.topicText)
        branches = palette.branches.map(Ink.init)
        boundary = Ink(palette.boundaryColor)
        relationship = Ink(palette.relationshipColor)
        summary = Ink(palette.summaryColor)
        calloutFill = Ink(palette.calloutFill)
        calloutText = Ink(palette.calloutText)
        solidMainTopics = palette.usesSolidMainTopics
        defaultTapered = palette.defaultTapered
        rootShape = palette.rootShape
        mainShape = palette.mainShape
        subtopicShape = palette.subtopicShape
    }
    func resolvedShape(for topic: Topic, depth: Int, isRoot: Bool) -> String {
        let raw = topic.style.shape.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !raw.isEmpty && raw != "rounded" { return raw }
        if isRoot { return rootShape.lowercased() }
        if depth == 1 { return mainShape.lowercased() }
        return subtopicShape.lowercased()
    }
}

private func svgFontFamily(_ rawName: String) -> String {
    let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallback = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', 'PingFang SC', sans-serif"
    if trimmed.isEmpty || trimmed.hasPrefix(".") || trimmed.lowercased() == "system" {
        return fallback
    }
    return "'\(MindMapExport.xml(trimmed))', \(fallback)"
}

private struct LineText {
    let line: CTLine
    let text: String
    let origin: CGPoint
    let fontName: String
    let fontSize: CGFloat
    let color: Ink
    let weight: Int
    let italic: Bool
    var svg: String {
        "<text x=\"\(num(origin.x))\" y=\"\(num(origin.y))\" font-family=\"\(svgFontFamily(fontName))\" font-size=\"\(num(fontSize))\" font-weight=\"\(weight)\" font-style=\"\(italic ? "italic" : "normal")\" fill=\"\(color.hex)\" fill-opacity=\"\(num(color.a))\" xml:space=\"preserve\">\(MindMapExport.xml(text))</text>"
    }
}

private func svgPathData(_ path: CGPath) -> String {
    var data = ""
    path.applyWithBlock { element in
        let e = element.pointee
        func p(_ i: Int) -> String { "\(num(e.points[i].x)) \(num(e.points[i].y))" }
        switch e.type {
        case .moveToPoint: data += "M\(p(0)) "
        case .addLineToPoint: data += "L\(p(0)) "
        case .addQuadCurveToPoint: data += "Q\(p(0)) \(p(1)) "
        case .addCurveToPoint: data += "C\(p(0)) \(p(1)) \(p(2)) "
        case .closeSubpath: data += "Z "
        @unknown default: break
        }
    }
    return data
}

private enum Graphic {
    case path(CGPath, fill: Ink, stroke: Ink, width: CGFloat, dash: [CGFloat],
              semantic: String? = nil, clip: CGPath? = nil)
    case text(LineText)
    case image(CGImage, svgPNG: Data?, rect: CGRect)

    func draw(_ ctx: CGContext) {
        switch self {
        case .path(let path, let fill, let stroke, let width, let dash, _, let clip):
            ctx.saveGState()
            if let clip {
                ctx.addPath(clip)
                ctx.clip()
            }
            ctx.addPath(path)
            ctx.setFillColor(fill.cg); ctx.setStrokeColor(stroke.cg)
            ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.setLineDash(phase: 0, lengths: dash)
            if fill.a > 0 && stroke.a > 0 && width > 0 { ctx.drawPath(using: .fillStroke) }
            else if fill.a > 0 { ctx.fillPath() }
            else if stroke.a > 0 && width > 0 { ctx.strokePath() }
            else { ctx.beginPath() }
            ctx.restoreGState()
        case .text(let label):
            ctx.saveGState()
            ctx.translateBy(x: label.origin.x, y: label.origin.y)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textMatrix = .identity
            ctx.textPosition = .zero
            CTLineDraw(label.line, ctx)
            ctx.restoreGState()
        case .image(let image, _, let rect):
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
            ctx.restoreGState()
        }
    }

    func svg(clipID: String) throws -> String {
        switch self {
        case .text(let label): return label.svg
        case .image(_, let data, let rect):
            guard let data else { throw MindMapExport.ExportError.encodingFailed }
            return "<image x=\"\(num(rect.minX))\" y=\"\(num(rect.minY))\" width=\"\(num(rect.width))\" height=\"\(num(rect.height))\" preserveAspectRatio=\"none\" xlink:href=\"data:image/png;base64,\(data.base64EncodedString())\"/>"
        case .path(let path, let fill, let stroke, let width, let dash, let semantic, let clip):
            let f = fill.a > 0 ? "fill=\"\(fill.hex)\" fill-opacity=\"\(num(fill.a))\"" : "fill=\"none\""
            let s = stroke.a > 0 && width > 0 ? "stroke=\"\(stroke.hex)\" stroke-opacity=\"\(num(stroke.a))\" stroke-width=\"\(num(width))\" stroke-linecap=\"round\" stroke-linejoin=\"round\"" : "stroke=\"none\""
            let dashAttr = dash.isEmpty ? "" : " stroke-dasharray=\"\(dash.map(num).joined(separator: " "))\""
            let role = semantic.map { " data-structure=\"\(MindMapExport.xml($0))\"" } ?? ""
            let definition: String
            let clipping: String
            if let clip {
                let id = MindMapExport.xml(clipID)
                definition = "<defs><clipPath id=\"\(id)\" clipPathUnits=\"userSpaceOnUse\"><path d=\"\(svgPathData(clip))\" clip-rule=\"nonzero\"/></clipPath></defs>\n"
                clipping = " clip-path=\"url(#\(id))\""
            } else {
                definition = ""
                clipping = ""
            }
            return definition + "<path d=\"\(svgPathData(path))\" \(f) \(s)\(dashAttr)\(role)\(clipping)/>"
        }
    }
}

private struct Curve {
    var a: CGPoint, b: CGPoint, c1: CGPoint, c2: CGPoint
    var horizontal: Bool
    init(_ p: CGRect, _ q: CGRect) {
        let dx = q.midX - p.midX, dy = q.midY - p.midY
        horizontal = abs(dx) >= abs(dy) * 0.72
        if horizontal {
            let sign: CGFloat = dx >= 0 ? 1 : -1
            a = CGPoint(x: sign > 0 ? p.maxX : p.minX, y: p.midY)
            b = CGPoint(x: sign > 0 ? q.minX : q.maxX, y: q.midY)
            let reach = max(12, min(140, abs(b.x-a.x)*0.52))
            c1 = CGPoint(x: a.x + sign*reach, y: a.y)
            c2 = CGPoint(x: b.x - sign*reach, y: b.y)
        } else {
            let sign: CGFloat = dy >= 0 ? 1 : -1
            a = CGPoint(x: p.midX, y: sign > 0 ? p.maxY : p.minY)
            b = CGPoint(x: q.midX, y: sign > 0 ? q.minY : q.maxY)
            let reach = max(12, min(140, abs(b.y-a.y)*0.52))
            c1 = CGPoint(x: a.x, y: a.y + sign*reach)
            c2 = CGPoint(x: b.x, y: b.y - sign*reach)
        }
    }
    init(a: CGPoint, b: CGPoint, c1: CGPoint, c2: CGPoint) {
        self.a = a; self.b = b; self.c1 = c1; self.c2 = c2
        horizontal = abs(b.x - a.x) >= abs(b.y - a.y) * 0.72
    }
    func offsetBy(dx: CGFloat, dy: CGFloat) -> Curve {
        Curve(a: CGPoint(x: a.x + dx, y: a.y + dy),
              b: CGPoint(x: b.x + dx, y: b.y + dy),
              c1: CGPoint(x: c1.x + dx, y: c1.y + dy),
              c2: CGPoint(x: c2.x + dx, y: c2.y + dy))
    }
    func point(_ t: CGFloat) -> CGPoint {
        let u = 1-t
        return CGPoint(x: u*u*u*a.x + 3*u*u*t*c1.x + 3*u*t*t*c2.x + t*t*t*b.x,
                       y: u*u*u*a.y + 3*u*u*t*c1.y + 3*u*t*t*c2.y + t*t*t*b.y)
    }
    func path(_ style: String) -> CGPath {
        let p = CGMutablePath(); p.move(to: a)
        switch style.lowercased() {
        case "straight", "line": p.addLine(to: b)
        case "elbow", "orthogonal", "bracket", "rightangle":
            if horizontal {
                let x = (a.x+b.x)/2
                p.addLine(to: CGPoint(x: x, y: a.y)); p.addLine(to: CGPoint(x: x, y: b.y))
            } else {
                let y = (a.y+b.y)/2
                p.addLine(to: CGPoint(x: a.x, y: y)); p.addLine(to: CGPoint(x: b.x, y: y))
            }
            p.addLine(to: b)
        default: p.addCurve(to: b, control1: c1, control2: c2)
        }
        return p
    }
    func handDrawnPath() -> CGPath {
        let p = CGMutablePath(); p.move(to:a)
        for i in 1...24 {
            let t = CGFloat(i)/24
            var pt = point(t)
            pt.y += sin(t*16 * .pi)*sin(t * .pi)*0.9
            p.addLine(to:pt)
        }
        return p
    }
    func tapered(_ width: CGFloat) -> CGPath {
        var left: [CGPoint] = [], right: [CGPoint] = []
        for i in 0...18 {
            let t = CGFloat(i)/18, u = 1-t, center = point(t)
            let dx = 3*u*u*(c1.x-a.x)+6*u*t*(c2.x-c1.x)+3*t*t*(b.x-c2.x)
            let dy = 3*u*u*(c1.y-a.y)+6*u*t*(c2.y-c1.y)+3*t*t*(b.y-c2.y)
            let length = max(0.001, hypot(dx,dy)), half = width*(1.35-1.12*t)/2
            left.append(CGPoint(x: center.x-dy/length*half, y: center.y+dx/length*half))
            right.append(CGPoint(x: center.x+dy/length*half, y: center.y-dx/length*half))
        }
        let p = CGMutablePath(); p.addLines(between: left + right.reversed()); p.closeSubpath(); return p
    }
}


// All three graphical export formats consume the same shared world-space
// structure routes. Do not infer a second connection from topic rectangles:
// a fishbone rib may begin on the spine, and an organization child on a bus.
private struct ExportRoute {
    let points: [CGPoint]
    let cubic: Bool

    init?(_ connection: StructureConnection) {
        let points = connection.points
        guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        switch connection.kind {
        case .cubic:
            guard points.count == 4 else { return nil }
            cubic = true
        case .polyline:
            guard points.count >= 2 else { return nil }
            cubic = false
        }
        self.points = points
    }

    var path: CGPath {
        let p = CGMutablePath()
        p.move(to: points[0])
        if cubic {
            p.addCurve(to: points[3], control1: points[1], control2: points[2])
        } else {
            for point in points.dropFirst() { p.addLine(to: point) }
        }
        return p
    }

    private func cubicPoint(_ t: CGFloat) -> CGPoint {
        let u = 1-t
        let p = points
        return CGPoint(x: u*u*u*p[0].x + 3*u*u*t*p[1].x + 3*u*t*t*p[2].x + t*t*t*p[3].x,
                       y: u*u*u*p[0].y + 3*u*u*t*p[1].y + 3*u*t*t*p[2].y + t*t*t*p[3].y)
    }

    /// Match the canvas style precedence. Semantic polylines retain their
    /// exact junctions. Only ordinary map cubics may use straight/elbow
    /// overrides, and both taper and hand-drawn rendering use the shared
    /// endpoints, never a rectangle-to-rectangle heuristic.
    func styledPath(style: TopicStyle, isStructural: Bool, width: CGFloat) -> CGPath {
        if !cubic {
            if style.tapered {
                var lengths: [CGFloat] = [0]
                for (a,b) in zip(points,points.dropFirst()) {
                    lengths.append((lengths.last ?? 0) + hypot(b.x-a.x,b.y-a.y))
                }
                let length = max(0.001,lengths.last ?? 0)
                let p = CGMutablePath()
                for i in 0..<(points.count-1) {
                    let a = points[i], b = points[i+1]
                    let dx = b.x-a.x, dy = b.y-a.y, len = hypot(dx,dy)
                    guard len > 0.001 else { continue }
                    let r0 = width*(1-0.675*lengths[i]/length)
                    let r1 = width*(1-0.675*lengths[i+1]/length)
                    let nx = -dy/len, ny = dx/len
                    p.addLines(between:[
                        CGPoint(x:a.x+nx*r0,y:a.y+ny*r0),
                        CGPoint(x:a.x-nx*r0,y:a.y-ny*r0),
                        CGPoint(x:b.x-nx*r1,y:b.y-ny*r1),
                        CGPoint(x:b.x+nx*r1,y:b.y+ny*r1)
                    ])
                    p.closeSubpath()
                    p.addEllipse(in:CGRect(x:a.x-r0,y:a.y-r0,width:r0*2,height:r0*2))
                    if i == points.count-2 {
                        p.addEllipse(in:CGRect(x:b.x-r1,y:b.y-r1,width:r1*2,height:r1*2))
                    }
                }
                return p.isEmpty ? path.copy(strokingWithWidth:width,lineCap:.round,lineJoin:.round,miterLimit:2) : p
            }
            guard style.handDrawn else { return path }
            let p = CGMutablePath()
            p.move(to:points[0])
            for (a,b) in zip(points,points.dropFirst()) {
                let dx = b.x-a.x, dy = b.y-a.y, len = hypot(dx,dy)
                if len > 10 {
                    let subdivisions = Int(min(24,max(2,len/9)))
                    for i in 1..<subdivisions {
                        let t = CGFloat(i)/CGFloat(subdivisions)
                        let noise = sin(t*CGFloat.pi*6)*sin(t*CGFloat.pi)*0.7
                        p.addLine(to:CGPoint(x:a.x+dx*t-dy/len*noise,y:a.y+dy*t+dx/len*noise))
                    }
                }
                p.addLine(to:b)
            }
            return p
        }

        let a = points[0], c1 = points[1], c2 = points[2], b = points[3]
        if style.tapered {
            var left: [CGPoint] = [], right: [CGPoint] = []
            let endWidth = max(0.7,width*0.65)
            for i in 0...18 {
                let t = CGFloat(i)/18, u = 1-t
                let center = cubicPoint(t)
                let dx = 3*u*u*(c1.x-a.x)+6*u*t*(c2.x-c1.x)+3*t*t*(b.x-c2.x)
                let dy = 3*u*u*(c1.y-a.y)+6*u*t*(c2.y-c1.y)+3*t*t*(b.y-c2.y)
                let len = max(0.001,hypot(dx,dy))
                let half = (width*2+(endWidth-width*2)*t)/2
                let nx = -dy/len*half, ny = dx/len*half
                left.append(CGPoint(x:center.x+nx,y:center.y+ny))
                right.append(CGPoint(x:center.x-nx,y:center.y-ny))
            }
            let p = CGMutablePath()
            p.addLines(between:left+right.reversed()); p.closeSubpath()
            return p
        }
        if style.handDrawn {
            let p = CGMutablePath()
            p.move(to:a)
            for i in 1...24 {
                let t = CGFloat(i)/24
                var pt = cubicPoint(t)
                pt.y += sin(t*16 * .pi)*sin(t * .pi)*0.9
                p.addLine(to:pt)
            }
            return p
        }
        let line = style.lineStyle.lowercased()
        if !isStructural && (line.contains("straight") || line == "line") {
            let p = CGMutablePath(); p.move(to:a); p.addLine(to:b); return p
        }
        if !isStructural && (line.contains("elbow") || line.contains("orthogonal") || line.contains("angle")) {
            let p = CGMutablePath(); p.move(to:a)
            if abs(c1.x-a.x)>0.01 {
                let x = (a.x+b.x)/2
                p.addLine(to:CGPoint(x:x,y:a.y)); p.addLine(to:CGPoint(x:x,y:b.y))
            } else {
                let y = (a.y+b.y)/2
                p.addLine(to:CGPoint(x:a.x,y:y)); p.addLine(to:CGPoint(x:b.x,y:y))
            }
            p.addLine(to:b)
            return p
        }
        return path
    }
}

private struct ExportDecoration {
    let owner: UUID
    let kind: StructureDecorationKind
    let path: CGPath
    let rect: CGRect?
    let title: String?
    let labelRect: CGRect?

    init?(_ decoration: StructureDecoration) {
        guard decoration.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let validRect = decoration.rect.flatMap { r in
            r.isNull || r.isInfinite || r.width <= 0 || r.height <= 0 ||
            !r.minX.isFinite || !r.minY.isFinite || !r.maxX.isFinite || !r.maxY.isFinite
            ? nil : r
        }
        let p = CGMutablePath()
        if let r = validRect, decoration.kind == .matrixCell || decoration.kind == .matrixHeader || decoration.points.count < 2 {
            // Rectangles are intentionally square-sided: these are actual
            // matrix grid cells and headers, not loose topic boxes.
            p.addRect(r)
        }
        if decoration.points.count >= 2 {
            p.move(to: decoration.points[0])
            for point in decoration.points.dropFirst() { p.addLine(to:point) }
        }
        guard !p.isEmpty else { return nil }
        owner = decoration.owner
        kind = decoration.kind
        path = p
        rect = validRect
        title = decoration.title
        if let title = decoration.title, !title.isEmpty {
            if let r = validRect {
                labelRect = r.insetBy(dx:min(4,r.width*0.15),dy:min(3,r.height*0.15))
            } else {
                let r = p.boundingBoxOfPath
                let width = min(220,max(90,CGFloat(title.count)*8+16))
                labelRect = CGRect(x:r.midX-width/2,y:r.minY-24,width:width,height:22)
            }
        } else {
            labelRect = nil
        }
    }

    var role: String { String(describing:kind) }

    var bounds: CGRect {
        var result = path.boundingBoxOfPath.insetBy(dx:-4,dy:-4)
        if let labelRect { result = result.union(labelRect) }
        return result
    }

    var isCell: Bool { kind == .matrixCell || kind == .matrixHeader }

    /// Match the canvas palette and relative visual weights at 100% zoom.
    func colors(accent: Ink, dark: Bool) -> (fill: Ink, stroke: Ink, width: CGFloat) {
        switch kind {
        case .matrixCell: return (accent.tint(dark ? 0.065 : 0.038),accent.tint(0.24),0.8)
        case .matrixHeader: return (accent.tint(dark ? 0.18 : 0.10),accent.tint(0.45),0.8)
        case .spine, .axis: return (.none,accent.tint(0.90),2.6)
        case .tick: return (.none,accent.tint(0.72),1.4)
        case .bracket, .bus: return (.none,accent.tint(0.72),1.8)
        @unknown default: return (.none,accent,1.6)
        }
    }
}

/// Built once per sheet. Relationship scoring queries only nearby nodes even
/// when an arc spans thousands of topics. Very large frames use a side list.
private struct ExportRelationshipIndex {
    private struct Cell: Hashable { let x: Int; let y: Int }
    private var cells: [Cell: [UUID]] = [:]
    private var paddedBounds: [UUID: CGRect] = [:]
    private var wide: [UUID] = []

    init(_ frames: [UUID: CGRect]) {
        paddedBounds.reserveCapacity(frames.count)
        for (id, frame) in frames {
            let rect = frame.insetBy(dx: -22, dy: -22)
            guard Self.isValid(rect) else { continue }
            paddedBounds[id] = rect
            guard let ranges = Self.cellRanges(rect, limit: 16),
                  ranges.x.count * ranges.y.count <= 64 else {
                wide.append(id)
                continue
            }
            for y in ranges.y {
                for x in ranges.x {
                    cells[Cell(x: x, y: y), default: []].append(id)
                }
            }
        }
    }

    func query(_ rect: CGRect) -> Set<UUID> {
        guard Self.isValid(rect) else { return [] }
        guard let ranges = Self.cellRanges(rect, limit: 128),
              ranges.x.count * ranges.y.count <= max(64, cells.count * 2) else {
            return Set(paddedBounds.compactMap { $0.value.intersects(rect) ? $0.key : nil })
        }
        var result = Set<UUID>()
        for y in ranges.y {
            for x in ranges.x {
                for id in cells[Cell(x: x, y: y)] ?? [] {
                    if paddedBounds[id]?.intersects(rect) == true { result.insert(id) }
                }
            }
        }
        for id in wide where paddedBounds[id]?.intersects(rect) == true { result.insert(id) }
        return result
    }

    private static func isValid(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && !rect.isEmpty &&
        rect.minX.isFinite && rect.maxX.isFinite && rect.minY.isFinite && rect.maxY.isFinite
    }

    private static func cellRanges(_ rect: CGRect, limit: Int)
        -> (x: ClosedRange<Int>, y: ClosedRange<Int>)? {
        guard isValid(rect),
              let x0 = Int(exactly: floor(rect.minX / 256)),
              let x1 = Int(exactly: floor(rect.maxX / 256)),
              let y0 = Int(exactly: floor(rect.minY / 256)),
              let y1 = Int(exactly: floor(rect.maxY / 256)) else { return nil }
        let (width, widthOverflow) = x1.subtractingReportingOverflow(x0)
        let (height, heightOverflow) = y1.subtractingReportingOverflow(y0)
        guard !widthOverflow, !heightOverflow, width >= 0, height >= 0,
              width <= limit, height <= limit else { return nil }
        return (x0...x1, y0...y1)
    }
}

/// Use the native canvas's exterior anchors, candidate order and collision
/// weights. Saved control points are applied later, after choosing the anchors.
private func defaultRelationshipCurve(source: UUID, target: UUID, labelSize: CGSize?,
                                      frames: [UUID: CGRect], index: ExportRelationshipIndex,
                                      matrixRects: [CGRect] = [], calloutRects: [CGRect] = [],
                                      boundaryRects: [CGRect] = [], summaryRects: [CGRect] = [],
                                      taskPillRects: [CGRect] = []) -> Curve? {
    guard let a = frames[source], let b = frames[target] else { return nil }
    let dx = b.midX - a.midX
    let dy = b.midY - a.midY
    let vertical = abs(dy) > abs(dx)
    let length = hypot(dx, dy)
    let reach = max(36, min(140, length * 0.36))
    var alternatives: [Curve] = []
    alternatives.reserveCapacity(44)
    // 1. Primary monotonic outer arch curves across multiple clearances (identical to MapCanvasAnnotations)
    for multiplier: CGFloat in [0.75, 1.2, 1.75, 2.4, 3.2, 4.2, 5.4] {
        for sign: CGFloat in [-1, 1] {
            let offset = reach * multiplier
            if vertical {
                let p = CGPoint(x: sign > 0 ? a.maxX : a.minX, y: a.midY)
                let q = CGPoint(x: sign > 0 ? b.maxX : b.minX, y: b.midY)
                let edge = sign > 0 ? max(p.x, q.x) + offset : min(p.x, q.x) - offset
                alternatives.append(Curve(a: p, b: q, c1: CGPoint(x: edge, y: p.y),
                                          c2: CGPoint(x: edge, y: q.y)))
            } else {
                let p = CGPoint(x: a.midX, y: sign > 0 ? a.maxY : a.minY)
                let q = CGPoint(x: b.midX, y: sign > 0 ? b.maxY : b.minY)
                let edge = sign > 0 ? max(p.y, q.y) + offset : min(p.y, q.y) - offset
                alternatives.append(Curve(a: p, b: q, c1: CGPoint(x: p.x, y: edge),
                                          c2: CGPoint(x: q.x, y: edge)))
            }
        }
    }
    // 2. Smooth facing-edge S-curves / gentle arches strictly bounded within endpoint span
    let dirX: CGFloat = dx >= 0 ? 1 : -1
    let dirY: CGFloat = dy >= 0 ? 1 : -1
    if !vertical, abs(dx) > 36 {
        let p = CGPoint(x: dirX > 0 ? a.maxX : a.minX, y: a.midY)
        let q = CGPoint(x: dirX > 0 ? b.minX : b.maxX, y: b.midY)
        let spanX = q.x - p.x
        if spanX * dirX > 20 {
            for bowSign: CGFloat in [-1, 1] {
                for bowScale: CGFloat in [0.45, 1.0, 1.7, 2.5] {
                    let bow = bowSign * reach * bowScale
                    alternatives.append(Curve(
                        a: p, b: q,
                        c1: CGPoint(x: p.x + spanX * 0.30, y: p.y + bow),
                        c2: CGPoint(x: q.x - spanX * 0.30, y: q.y + bow)
                    ))
                }
            }
        }
    } else if vertical, abs(dy) > 36 {
        let p = CGPoint(x: a.midX, y: dirY > 0 ? a.maxY : a.minY)
        let q = CGPoint(x: b.midX, y: dirY > 0 ? b.minY : b.maxY)
        let spanY = q.y - p.y
        if spanY * dirY > 20 {
            for bowSign: CGFloat in [-1, 1] {
                for bowScale: CGFloat in [0.45, 1.0, 1.7, 2.5] {
                    let bow = bowSign * reach * bowScale
                    alternatives.append(Curve(
                        a: p, b: q,
                        c1: CGPoint(x: p.x + bow, y: p.y + spanY * 0.30),
                        c2: CGPoint(x: q.x + bow, y: q.y - spanY * 0.30)
                    ))
                }
            }
        }
    }
    // 3. Mixed-face L-curves exiting strictly toward target (bounded handles, no hairpins)
    let handleX = min(reach * 1.4, max(44, abs(dx) * 0.5))
    let handleY = min(reach * 1.4, max(44, abs(dy) * 0.5))
    let pVert = CGPoint(x: a.midX, y: dirY > 0 ? a.maxY : a.minY)
    let qSide = CGPoint(x: dirX > 0 ? b.minX : b.maxX, y: b.midY)
    alternatives.append(Curve(
        a: pVert, b: qSide,
        c1: CGPoint(x: pVert.x, y: pVert.y + dirY * handleY),
        c2: CGPoint(x: qSide.x - dirX * handleX, y: qSide.y)
    ))
    let pSide = CGPoint(x: dirX > 0 ? a.maxX : a.minX, y: a.midY)
    let qVert = CGPoint(x: b.midX, y: dirY > 0 ? b.minY : b.maxY)
    alternatives.append(Curve(
        a: pSide, b: qVert,
        c1: CGPoint(x: pSide.x + dirX * handleX, y: pSide.y),
        c2: CGPoint(x: qVert.x, y: qVert.y - dirY * handleY)
    ))

    func penalty(_ curve: Curve, idx: Int) -> Int {
        var score = idx
        let sampleCount = 28
        let samples = (1..<sampleCount).map { curve.point(CGFloat($0) / CGFloat(sampleCount)) }
        for point in samples {
            let region = CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)
            for id in index.query(region) where id != source && id != target {
                if let frame = frames[id], frame.insetBy(dx: -8, dy: -8).contains(point) { score += 65 }
            }
            for pr in taskPillRects where pr.insetBy(dx: -4, dy: -4).contains(point) { score += 65 }
            for cr in calloutRects where cr.insetBy(dx: -6, dy: -6).contains(point) { score += 50 }
            for sr in summaryRects where sr.insetBy(dx: -6, dy: -6).contains(point) { score += 50 }
        }
        for mr in matrixRects {
            let containsEndpoint = mr.intersects(a) || mr.intersects(b)
            if !containsEndpoint {
                for point in samples where mr.insetBy(dx: -3, dy: -3).contains(point) { score += 32 }
            } else {
                for point in samples.dropFirst(2).dropLast(2) where mr.contains(point) { score += 10 }
            }
        }
        for br in boundaryRects {
            let containsSource = br.contains(a)
            let containsTarget = br.contains(b)
            if containsSource == containsTarget {
                for point in samples where br.contains(point) { score += 14 }
            }
        }
        if let labelSize {
            let mid = curve.point(0.5)
            let label = CGRect(x: mid.x - labelSize.width / 2 - 9,
                               y: mid.y - labelSize.height / 2 - 5,
                               width: labelSize.width + 18, height: labelSize.height + 10)
            for id in index.query(label) {
                if let frame = frames[id], frame.insetBy(dx: -6, dy: -4).intersects(label) { score += 120 }
            }
            for mr in matrixRects where mr.intersects(label) { score += 55 }
            for cr in calloutRects where cr.intersects(label) { score += 80 }
            for sr in summaryRects where sr.intersects(label) { score += 80 }
            for pr in taskPillRects where pr.intersects(label) { score += 100 }
        }
        return score
    }
    guard var best = alternatives.first else { return nil }
    var bestScore = penalty(best, idx: 0)
    for (idx, candidate) in alternatives.enumerated().dropFirst() {
        let score = penalty(candidate, idx: idx)
        if score < bestScore { best = candidate; bestScore = score }
    }
    return best
}

private func translated(_ path: CGPath, dx: CGFloat, dy: CGFloat) -> CGPath {
    var transform = CGAffineTransform(translationX:dx,y:dy)
    return path.copy(using:&transform) ?? path
}

private func rounded(_ r: CGRect, radius: CGFloat = 10) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: min(radius,r.width/2), cornerHeight: min(radius,r.height/2), transform: nil)
}

/// One world-space outline supplies page bounds, topic paint and task clipping.
private func exportTopicPath(_ r: CGRect, shape: String) -> CGPath {
    let name = shape.lowercased()
    switch name {
    case "ellipse", "oval", "circle":
        return CGPath(ellipseIn: r, transform: nil)
    case "rectangle", "rect", "square":
        return CGPath(rect: r, transform: nil)
    case "diamond", "rhombus":
        let p = CGMutablePath()
        p.addLines(between: [CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
                            CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)])
        p.closeSubpath()
        return p
    case "underline", "line":
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        return p
    case "pill", "capsule":
        return rounded(r, radius: r.height / 2)
    case "parallelogram", "hexagon":
        // Match the native Canvas quarter-height cut for both polygon types.
        let cut = min(r.height * 0.25, r.width * 0.20)
        let points: [CGPoint] = name == "parallelogram"
            ? [CGPoint(x: r.minX + cut, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
               CGPoint(x: r.maxX - cut, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            : [CGPoint(x: r.minX + cut, y: r.minY), CGPoint(x: r.maxX - cut, y: r.minY),
               CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX - cut, y: r.maxY),
               CGPoint(x: r.minX + cut, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
        let p = CGMutablePath()
        p.addLines(between: points)
        p.closeSubpath()
        return p
    case "cloud":
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y)
        }
        let p = CGMutablePath()
        p.move(to: at(0.09, 0.68))
        p.addCurve(to: at(0.15, 0.21), control1: at(-0.02, 0.68), control2: at(-0.02, 0.21))
        p.addCurve(to: at(0.38, 0.12), control1: at(0.13, -0.01), control2: at(0.31, -0.03))
        p.addCurve(to: at(0.65, 0.12), control1: at(0.43, -0.02), control2: at(0.58, -0.03))
        p.addCurve(to: at(0.87, 0.21), control1: at(0.72, -0.03), control2: at(0.89, 0.01))
        p.addCurve(to: at(0.92, 0.69), control1: at(1.04, 0.20), control2: at(1.03, 0.62))
        p.addCurve(to: at(0.68, 0.89), control1: at(0.96, 0.91), control2: at(0.78, 1.01))
        p.addCurve(to: at(0.40, 0.89), control1: at(0.62, 1.03), control2: at(0.45, 1.02))
        p.addCurve(to: at(0.09, 0.68), control1: at(0.31, 1.02), control2: at(0.09, 0.98))
        p.closeSubpath()
        return p
    case "bracket":
        let width = min(9, r.width * 0.12)
        let p = CGMutablePath()
        p.addLines(between: [CGPoint(x: r.minX + width, y: r.minY), CGPoint(x: r.minX, y: r.minY),
                            CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX + width, y: r.maxY)])
        p.move(to: CGPoint(x: r.maxX - width, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - width, y: r.maxY))
        return p
    case "callout":
        let radius = min(7, r.height * 0.18), tail = min(9, r.height * 0.24)
        let bottom = r.maxY - tail
        let tailX = r.minX + min(18, r.width * 0.28)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX + radius, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + radius), control: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: bottom - radius))
        p.addQuadCurve(to: CGPoint(x: r.maxX - radius, y: bottom), control: CGPoint(x: r.maxX, y: bottom))
        p.addLine(to: CGPoint(x: tailX + tail * 1.5, y: bottom))
        p.addLine(to: CGPoint(x: tailX, y: r.maxY))
        p.addLine(to: CGPoint(x: tailX, y: bottom))
        p.addLine(to: CGPoint(x: r.minX + radius, y: bottom))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: bottom - radius), control: CGPoint(x: r.minX, y: bottom))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addQuadCurve(to: CGPoint(x: r.minX + radius, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.closeSubpath()
        return p
    default:
        return rounded(r, radius: min(9, r.height / 3))
    }
}

private func exportTopicStrokeWidth(_ style: TopicStyle) -> CGFloat {
    CGFloat(style.borderWidth.flatMap { $0.isFinite ? max(0, min(12, $0)) : nil }
        ?? (style.lineWidth.isFinite ? max(0.7, min(4, style.lineWidth * 0.65)) : 1.3))
}

private struct ExportEquationKey: Hashable {
    let source: String
    let fontSize: CGFloat
}

private struct ExportEquation {
    let layout: MathLayout
    let path: CGPath
}

private func exportTopicFontSize(_ style: TopicStyle, root: Bool) -> CGFloat {
    let requested = style.fontSize ?? (root ? 22 : 15)
    return CGFloat(requested.isFinite ? min(144, max(8, requested)) : 15)
}

private func exportAnnotationFont(_ size: CGFloat, medium: Bool) -> CTFont {
    let base = CTFontCreateUIFontForLanguage(.system, size, nil)
        ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    guard medium else { return base }
    let descriptor = CTFontDescriptorCreateWithAttributes([
        kCTFontTraitsAttribute as String: [kCTFontWeightTrait as String: 0.23]
    ] as CFDictionary)
    return CTFontCreateCopyWithAttributes(base, size, nil, descriptor)
}

private func annotationRectIsValid(_ rect: CGRect) -> Bool {
    !rect.isNull && !rect.isInfinite && rect.width > 0 && rect.height > 0
        && rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
}

private func annotationNearestPoint(to point: CGPoint, in rect: CGRect) -> CGPoint {
    CGPoint(x: min(rect.maxX, max(rect.minX, point.x)),
            y: min(rect.maxY, max(rect.minY, point.y)))
}

/// The base sits inside the body so its later fill hides the joined seam.
private func annotationCalloutTail(bubble: CGRect, topic: CGRect) -> CGPath {
    let path = CGMutablePath()
    guard annotationRectIsValid(bubble), annotationRectIsValid(topic),
          !bubble.intersects(topic) else { return path }
    // Match the canvas: first anchor to the owning frame's nearest edge.
    // Clamping before choosing the face also handles overlapping projections.
    let tip = annotationNearestPoint(to: CGPoint(x: bubble.midX, y: bubble.midY), in: topic)
    let dx = tip.x - bubble.midX, dy = tip.y - bubble.midY
    path.move(to: tip)
    if abs(dx) / max(1, bubble.width) > abs(dy) / max(1, bubble.height) {
        let margin = min(13, bubble.height / 2)
        let y = max(bubble.minY + margin, min(bubble.maxY - margin, tip.y))
        let x = dx < 0 ? bubble.minX + 1 : bubble.maxX - 1
        path.addLine(to: CGPoint(x: x, y: y - 6))
        path.addLine(to: CGPoint(x: x, y: y + 6))
    } else {
        let margin = min(13, bubble.width / 2)
        let x = max(bubble.minX + margin, min(bubble.maxX - margin, tip.x))
        let y = dy < 0 ? bubble.minY + 1 : bubble.maxY - 1
        path.addLine(to: CGPoint(x: x - 6, y: y))
        path.addLine(to: CGPoint(x: x + 6, y: y))
    }
    path.closeSubpath()
    return path
}

private func annotationSummaryBrace(in group: CGRect, rootMidX: CGFloat, shape: String? = nil) -> (path: CGPath, tip: CGPoint) {
    let sign: CGFloat = group.midX < rootMidX ? -1 : 1
    let x = (sign < 0 ? group.minX : group.maxX) + 15 * sign
    let y = group.midY, edge = x + 12 * sign
    let tip = CGPoint(x: edge + 12 * sign, y: y)
    let brace = CGMutablePath()
    switch Summary.canonicalBraceShape(shape) ?? "curly" {
    case "square":
        brace.move(to: CGPoint(x: x, y: group.minY))
        brace.addLine(to: CGPoint(x: edge, y: group.minY))
        brace.addLine(to: CGPoint(x: edge, y: group.maxY))
        brace.addLine(to: CGPoint(x: x, y: group.maxY))
        brace.move(to: CGPoint(x: edge, y: y))
        brace.addLine(to: tip)
    case "angled":
        brace.move(to: CGPoint(x: x, y: group.minY))
        brace.addLine(to: CGPoint(x: edge, y: group.minY + 10))
        brace.addLine(to: CGPoint(x: edge, y: y - 8))
        brace.addLine(to: tip)
        brace.addLine(to: CGPoint(x: edge, y: y + 8))
        brace.addLine(to: CGPoint(x: edge, y: group.maxY - 10))
        brace.addLine(to: CGPoint(x: x, y: group.maxY))
    case "round":
        let span = max(8, group.height)
        let ctrlY = min(span * 0.28, 28)
        brace.move(to: CGPoint(x: x, y: group.minY))
        brace.addCurve(to: CGPoint(x: edge, y: y),
                       control1: CGPoint(x: edge, y: group.minY + ctrlY * 0.25),
                       control2: CGPoint(x: edge, y: y - ctrlY))
        brace.addCurve(to: CGPoint(x: x, y: group.maxY),
                       control1: CGPoint(x: edge, y: y + ctrlY),
                       control2: CGPoint(x: edge, y: group.maxY - ctrlY * 0.25))
        brace.move(to: CGPoint(x: edge, y: y))
        brace.addLine(to: tip)
    default: // "curly" — smooth 4-segment cubic Bezier curly brace
        let halfH = max(8, group.height / 2)
        let midX = (x + tip.x) / 2
        let topCorner = CGPoint(x: midX, y: group.minY + min(halfH * 0.45, 16))
        let botCorner = CGPoint(x: midX, y: group.maxY - min(halfH * 0.45, 16))
        let upperPinch = CGPoint(x: midX, y: y - min(halfH * 0.35, 14))
        let lowerPinch = CGPoint(x: midX, y: y + min(halfH * 0.35, 14))
        brace.move(to: CGPoint(x: x, y: group.minY))
        brace.addCurve(to: topCorner,
                       control1: CGPoint(x: midX, y: group.minY),
                       control2: CGPoint(x: midX, y: group.minY + min(halfH * 0.2, 6)))
        brace.addLine(to: upperPinch)
        brace.addCurve(to: tip,
                       control1: CGPoint(x: midX, y: y - min(halfH * 0.12, 4)),
                       control2: CGPoint(x: midX + (tip.x - midX) * 0.45, y: y))
        brace.addCurve(to: lowerPinch,
                       control1: CGPoint(x: midX + (tip.x - midX) * 0.45, y: y),
                       control2: CGPoint(x: midX, y: y + min(halfH * 0.12, 4)))
        brace.addLine(to: botCorner)
        brace.addCurve(to: CGPoint(x: x, y: group.maxY),
                       control1: CGPoint(x: midX, y: group.maxY - min(halfH * 0.2, 6)),
                       control2: CGPoint(x: midX, y: group.maxY))
    }
    return (brace, tip)
}

private func exportBoundaryPath(_ r: CGRect, shape: String?) -> CGPath {
    switch Boundary.canonicalShape(shape) ?? "rounded" {
    case "rectangle":
        return CGPath(rect: r, transform: nil)
    case "cloud":
        return exportTopicPath(r, shape: "cloud")
    case "bracket":
        return exportTopicPath(r, shape: "bracket")
    case "tension":
        let p = CGMutablePath()
        let pull = min(14, min(r.width, r.height) * 0.14)
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.midX, y: r.minY + pull))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.maxX - pull, y: r.midY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY), control: CGPoint(x: r.midX, y: r.maxY - pull))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY), control: CGPoint(x: r.minX + pull, y: r.midY))
        p.closeSubpath()
        return p
    case "scallop", "wave":
        let p = CGMutablePath()
        let step: CGFloat = 16
        let hCount = max(2, Int((r.width / step).rounded()))
        let vCount = max(2, Int((r.height / step).rounded()))
        let dx = r.width / CGFloat(hCount)
        let dy = r.height / CGFloat(vCount)
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        for i in 0..<hCount {
            let x0 = r.minX + CGFloat(i) * dx
            p.addQuadCurve(to: CGPoint(x: x0 + dx, y: r.minY), control: CGPoint(x: x0 + dx / 2, y: r.minY - 5))
        }
        for i in 0..<vCount {
            let y0 = r.minY + CGFloat(i) * dy
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: y0 + dy), control: CGPoint(x: r.maxX + 5, y: y0 + dy / 2))
        }
        for i in (0..<hCount).reversed() {
            let x0 = r.minX + CGFloat(i) * dx
            p.addQuadCurve(to: CGPoint(x: x0, y: r.maxY), control: CGPoint(x: x0 + dx / 2, y: r.maxY + 5))
        }
        for i in (0..<vCount).reversed() {
            let y0 = r.minY + CGFloat(i) * dy
            p.addQuadCurve(to: CGPoint(x: r.minX, y: y0), control: CGPoint(x: r.minX - 5, y: y0 + dy / 2))
        }
        p.closeSubpath()
        return p
    default:
        return rounded(r, radius: 14)
    }
}

private func exportArrowheadPath(at tip: CGPoint, angle: CGFloat, style: String?) -> (path: CGPath, filled: Bool)? {
    let kind = style?.lowercased() ?? "arrow"
    if kind == "none" { return nil }
    let p = CGMutablePath()
    switch kind {
    case "dot", "circle":
        p.addEllipse(in: CGRect(x: tip.x - 3.5, y: tip.y - 3.5, width: 7, height: 7))
        return (p, true)
    case "diamond":
        let back = CGPoint(x: tip.x - 10 * cos(angle), y: tip.y - 10 * sin(angle))
        let mid = CGPoint(x: tip.x - 5 * cos(angle), y: tip.y - 5 * sin(angle))
        let nx = -sin(angle) * 4, ny = cos(angle) * 4
        p.move(to: tip)
        p.addLine(to: CGPoint(x: mid.x + nx, y: mid.y + ny))
        p.addLine(to: back)
        p.addLine(to: CGPoint(x: mid.x - nx, y: mid.y - ny))
        p.closeSubpath()
        return (p, true)
    case "square":
        let back = CGPoint(x: tip.x - 7 * cos(angle), y: tip.y - 7 * sin(angle))
        let nx = -sin(angle) * 3.5, ny = cos(angle) * 3.5
        p.move(to: CGPoint(x: tip.x + nx, y: tip.y + ny))
        p.addLine(to: CGPoint(x: back.x + nx, y: back.y + ny))
        p.addLine(to: CGPoint(x: back.x - nx, y: back.y - ny))
        p.addLine(to: CGPoint(x: tip.x - nx, y: tip.y - ny))
        p.closeSubpath()
        return (p, true)
    case "open":
        p.move(to: CGPoint(x: tip.x - 9 * cos(angle - 0.48), y: tip.y - 9 * sin(angle - 0.48)))
        p.addLine(to: tip)
        p.addLine(to: CGPoint(x: tip.x - 9 * cos(angle + 0.48), y: tip.y - 9 * sin(angle + 0.48)))
        return (p, false)
    default: // "arrow" / "triangle" — crisp filled triangular arrowhead matching Canvas
        p.move(to: tip)
        p.addLine(to: CGPoint(x: tip.x - 10 * cos(angle - 0.42), y: tip.y - 10 * sin(angle - 0.42)))
        p.addLine(to: CGPoint(x: tip.x - 10 * cos(angle + 0.42), y: tip.y - 10 * sin(angle + 0.42)))
        p.closeSubpath()
        return (p, true)
    }
}

private func annotationPathBounds(_ path: CGPath, strokeWidth: CGFloat) -> CGRect {
    guard !path.isEmpty else { return .null }
    let padding = max(1, strokeWidth / 2)
    return path.boundingBoxOfPath.insetBy(dx: -padding, dy: -padding)
}

private struct Scene {
    var items: [Graphic] = []
    let size: CGSize

    init(sheet: Sheet, includeHeading: Bool, transparent: Bool, imageScale: Double,
         embedImageData: Bool, rasterPrefix: CGSize? = nil) throws {
        let layout = MindLayout.compute(sheet)
        let structure = StructureGeometry.compute(sheet, layout:layout)
        let raw = layout.frames.filter { _, r in
            !r.isNull && !r.isInfinite && r.width > 0 && r.height > 0 &&
            r.minX.isFinite && r.minY.isFinite && r.maxX.isFinite && r.maxY.isFinite
        }
        guard !raw.isEmpty else { throw MindMapExport.ExportError.invalidLayout }
        let annotations = AnnotationLayout.compute(sheet, layout: layout)
        let calloutFont = exportAnnotationFont(AnnotationLayout.calloutFontSize, medium: false)
        let boundaryFont = exportAnnotationFont(AnnotationLayout.boundaryFontSize, medium: true)
        let summaryFont = exportAnnotationFont(AnnotationLayout.summaryFontSize, medium: true)
        let palette = Palette(sheet.theme)
        let bg = sheet.options.background.map(Ink.init) ?? palette.background
        let topics = sheet.allTopics
        let lookup = topics.reduce(into: [UUID: Topic]()) { $0[$1.id] = $1 }
        var equationCache: [ExportEquationKey: ExportEquation] = [:]
        var equations: [UUID: ExportEquation] = [:]
        for topic in topics where raw[topic.id] != nil {
            guard let source = topic.equation,
                  !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let fontSize = exportTopicFontSize(topic.style, root: topic.id == sheet.root.id)
            let key = ExportEquationKey(source: source, fontSize: fontSize)
            if let cached = equationCache[key] {
                equations[topic.id] = cached
            } else {
                let math = MathTypesetter.layout(source, fontSize: fontSize)
                guard !math.isEmpty, math.size.width.isFinite, math.size.height.isFinite,
                      math.size.width > 0, math.size.height > 0 else { continue }
                let equation = ExportEquation(layout: math, path: MathTypesetter.path(math))
                equationCache[key] = equation
                equations[topic.id] = equation
            }
        }
        func topicContentRect(for topic: Topic, frame: CGRect, isRoot: Bool) -> CGRect {
            let paddingX: CGFloat = isRoot ? 24 : 15
            let paddingY: CGFloat = isRoot ? 14 : 9
            var content = frame.insetBy(dx: paddingX, dy: paddingY)
            if topic.imageDisplaySize != nil {
                let mediaBounds = frame.insetBy(dx: 8, dy: 8)
                let (_, mediaContent) = topic.imageAndContentRects(in: mediaBounds)
                let minX = max(content.minX, mediaContent.minX)
                let maxX = min(content.maxX, mediaContent.maxX)
                let minY = max(content.minY, mediaContent.minY)
                let maxY = min(content.maxY, mediaContent.maxY)
                content = CGRect(
                    x: minX, y: minY,
                    width: max(1, maxX - minX),
                    height: max(1, maxY - minY)
                )
            } else {
                content.size.width = max(1, content.width)
                content.size.height = max(1, content.height)
            }
            return content
        }
        func equationOrigin(_ topic: Topic, frame: CGRect, math: MathLayout) -> CGPoint {
            let content = topicContentRect(for: topic, frame: frame, isRoot: topic.id == sheet.root.id)
            let labelHeight: CGFloat = topic.labels.isEmpty ? 0 : 19
            return CGPoint(x: content.midX - math.size.width / 2,
                           y: content.maxY - labelHeight - math.size.height)
        }
        var bounds = raw.values.reduce(CGRect.null) { $0.union($1) }
        var preDepths: [UUID: Int] = [:]
        var depthStack: [(Topic, Int)] = sheet.floating.reversed().map { ($0, 0) }
        depthStack.append((sheet.root, 0))
        while let (t, d) = depthStack.popLast() {
            preDepths[t.id] = d
            for c in t.children.reversed() { depthStack.append((c, d + 1)) }
        }
        var topicPaths: [UUID: CGPath] = [:]
        topicPaths.reserveCapacity(raw.count)
        for topic in topics {
            guard let frame = raw[topic.id] else { continue }
            let shape = palette.resolvedShape(for: topic, depth: preDepths[topic.id] ?? 0, isRoot: topic.id == sheet.root.id)
            let path = exportTopicPath(frame, shape: shape)
            topicPaths[topic.id] = path
            if !["none", "plain", "text"].contains(shape) {
                // Include the true outline and stroke before choosing the page
                // translation. Cloud lobes are not bounded by control-point guesses.
                bounds = bounds.union(annotationPathBounds(
                    path, strokeWidth: exportTopicStrokeWidth(topic.style)))
            }
        }
        if !annotations.bounds.isNull {
            bounds = bounds.union(annotations.bounds.insetBy(dx: -2, dy: -2))
        }
        // Include routes and structural decoration in the artboard. An axis,
        // fishbone tail or matrix header can legitimately lie outside all
        // topic frames; cropping to node bounds loses essential semantics.
        let decorations = structure.decorations.compactMap(ExportDecoration.init)
        for decoration in decorations { bounds = bounds.union(decoration.bounds) }
        var routes: [(StructureConnection,ExportRoute,CGPath,CGFloat,Bool)] = []
        routes.reserveCapacity(structure.connections.count)
        for connection in structure.connections {
            guard !connection.suppressesStroke,
                  raw[connection.parent] != nil, raw[connection.child] != nil,
                  let topic = lookup[connection.child], let route = ExportRoute(connection) else { continue }
            let width = CGFloat(topic.style.lineWidth.isFinite ? max(0.6,min(16,topic.style.lineWidth)) : 2)
            let isMainBranch = connection.parent == sheet.root.id
            let tapered = (topic.style.tapered || (isMainBranch && sheet.taperedDefault && palette.defaultTapered))
                && connection.skeleton.supportsTaperedBranches
            var effectiveStyle = topic.style
            effectiveStyle.tapered = tapered
            let path = route.styledPath(style:effectiveStyle,isStructural:connection.isStructural,width:width)
            bounds = bounds.union(path.boundingBoxOfPath.insetBy(dx:-width-2,dy:-width-2))
            routes.append((connection,route,path,width,tapered))
        }
        // Cache every annotation path in world space, before page translation.
        var calloutTails: [UUID: CGPath] = [:]
        calloutTails.reserveCapacity(annotations.callouts.count)
        for topic in topics {
            guard let frame = raw[topic.id], let bubble = annotations.callouts[topic.id] else { continue }
            calloutTails[topic.id] = annotationCalloutTail(bubble: bubble, topic: frame)
        }
        // This helper is used only with world-space frames. Boundary groups are
        // also cached before translation, so shared annotation rects never mix
        // with page-space node frames.
        func adornmentBounds(_ topic: Topic, _ frame: CGRect) -> CGRect {
            var result = frame
            if let bubble = annotations.callouts[topic.id] {
                result = result.union(bubble.insetBy(dx: -2, dy: -2))
            }
            if let tail = calloutTails[topic.id] {
                result = result.union(annotationPathBounds(tail, strokeWidth: 1))
            }
            if !topic.notes.isEmpty || topic.link != nil || topic.attachmentName != nil || topic.task != nil {
                result = result.union(CGRect(x: frame.minX, y: frame.minY - 17, width: max(frame.width, 140), height: frame.height + 39))
            }
            if topic.collapsed && !topic.children.isEmpty {
                result = result.union(CGRect(x: frame.minX - 22, y: frame.midY - 10, width: frame.width + 44, height: 20))
            }
            if let equation = equations[topic.id] {
                let origin = equationOrigin(topic, frame: frame, math: equation.layout)
                result = result.union(equation.path.boundingBoxOfPath.offsetBy(dx: origin.x, dy: origin.y))
            }
            return result
        }
        for topic in topics {
            if let r = raw[topic.id] { bounds = bounds.union(adornmentBounds(topic,r)) }
        }
        let descTaskCounts = AnnotationLayout.descendantTaskCounts(in: sheet)
        func groupRect(_ ids: [UUID], in frames: [UUID: CGRect]) -> CGRect {
            var rect = CGRect.null, pending = ids
            var seen = Set<UUID>()
            while let id = pending.popLast() {
                guard seen.insert(id).inserted, let frame = frames[id] else { continue }
                if let topic = lookup[id] {
                    let expanded = AnnotationLayout.envelopeFrame(for: topic, frame: frame, descendantTaskCount: descTaskCounts[id] ?? 0)
                    rect = rect.union(expanded)
                    if !topic.collapsed { pending.append(contentsOf: topic.children.map(\.id)) }
                } else { rect = rect.union(frame) }
            }
            return rect
        }
        var boundaryFrames: [UUID: CGRect] = [:]
        for boundary in sheet.boundaries {
            let group = groupRect(boundary.topics, in: raw)
            guard annotationRectIsValid(group) else { continue }
            let frame = group.insetBy(dx: -14, dy: -14)
            boundaryFrames[boundary.id] = frame
            bounds = bounds.union(frame.insetBy(dx: -2, dy: -2))
        }
        var summaryBraces: [UUID: CGPath] = [:], summaryConnectors: [UUID: CGPath] = [:]
        // Reuse one visible, world-space body list for every summary route.
        let summaryObstacles: [CGRect] = sheet.summaries.isEmpty
            ? [] : topics.compactMap { raw[$0.id] }
        for summary in sheet.summaries {
            let group = groupRect(summary.topics, in: raw)
            guard annotationRectIsValid(group) else { continue }
            let brace = annotationSummaryBrace(in: group, rootMidX: raw[sheet.root.id]?.midX ?? 0, shape: summary.braceShape)
            summaryBraces[summary.id] = brace.path
            bounds = bounds.union(annotationPathBounds(brace.path, strokeWidth: 1.7))
            if let label = annotations.summaryLabels[summary.id] {
                let connector = AnnotationLayout.summaryConnector(
                    from: brace.tip, to: label, avoiding: summaryObstacles)
                if !connector.isEmpty {
                    summaryConnectors[summary.id] = connector
                    bounds = bounds.union(annotationPathBounds(connector, strokeWidth: 1.2))
                }
            }
        }
        let relationshipIndex = ExportRelationshipIndex(sheet.relationships.isEmpty ? [:] : raw)
        var relationshipCurves: [UUID: Curve] = [:]
        var relationshipLabelSizes: [UUID: CGSize] = [:]
        relationshipCurves.reserveCapacity(sheet.relationships.count)
        relationshipLabelSizes.reserveCapacity(sheet.relationships.count)
        // Match the canvas's 12pt medium label metrics without an AppKit
        // dependency or accessing self before the scene size is initialized.
        let relationshipBaseFont = CTFontCreateUIFontForLanguage(.system, 12, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let relationshipDescriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontTraitsAttribute as String: [kCTFontWeightTrait as String: 0.23]
        ] as CFDictionary)
        let relationshipFont = CTFontCreateCopyWithAttributes(
            relationshipBaseFont, 12, nil, relationshipDescriptor)
        let labelFont = CTFontCreateCopyWithAttributes(relationshipFont, 10, nil, nil)
        func relationshipLabelSize(_ text: String) -> CGSize? {
            guard !text.isEmpty else { return nil }
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(rawValue: kCTFontAttributeName as String): relationshipFont
            ]
            let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            let attributed = NSAttributedString(string: normalized, attributes: attributes)
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let measured = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter, CFRange(location: 0, length: 0), nil,
                CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude), nil)
            guard measured.width.isFinite, measured.height.isFinite else { return nil }
            let lineHeight = max(12 * 1.12, CTFontGetAscent(relationshipFont) +
                                 CTFontGetDescent(relationshipFont) + CTFontGetLeading(relationshipFont))
            let lineCount = normalized.components(separatedBy: .newlines).count
            return CGSize(width: ceil(max(0, measured.width)) + 1,
                          height: ceil(max(measured.height, lineHeight * CGFloat(lineCount))))
        }
        let exportMatrixRects: [CGRect] = decorations.compactMap { dec in
            guard dec.isCell else { return nil }
            let r = dec.rect ?? dec.bounds
            return r.isNull ? nil : r
        }
        let exportCalloutRects = Array(annotations.callouts.values)
        let exportBoundaryRects = Array(boundaryFrames.values)
        let exportSummaryRects = Array(annotations.summaryLabels.values)
        let exportTaskPillRects: [CGRect] = topics.compactMap { topic in
            guard let frame = raw[topic.id] else { return nil }
            return AnnotationLayout.taskMetadataPillRect(
                for: topic, frame: frame, descendantTaskCount: descTaskCounts[topic.id] ?? 0
            )
        }
        for relationship in sheet.relationships {
            let labelSize = relationshipLabelSize(relationship.title)
            guard var curve = defaultRelationshipCurve(
                source: relationship.source, target: relationship.target, labelSize: labelSize,
                frames: raw, index: relationshipIndex,
                matrixRects: exportMatrixRects, calloutRects: exportCalloutRects,
                boundaryRects: exportBoundaryRects, summaryRects: exportSummaryRects,
                taskPillRects: exportTaskPillRects) else { continue }
            if let control = relationship.control1, control.x.isFinite, control.y.isFinite {
                curve.c1 = control
            }
            if let control = relationship.control2, control.x.isFinite, control.y.isFinite {
                curve.c2 = control
            }
            relationshipCurves[relationship.id] = curve
            let relShape = relationship.lineShape ?? "curve"
            bounds = bounds.union(curve.path(relShape).boundingBoxOfPath.insetBy(dx: -10, dy: -10))
            if let labelSize {
                relationshipLabelSizes[relationship.id] = labelSize
                let isStraight = relShape.lowercased() == "straight" || relShape.lowercased() == "line"
                let mid = isStraight
                    ? CGPoint(x: (curve.a.x + curve.b.x) / 2, y: (curve.a.y + curve.b.y) / 2)
                    : curve.point(0.5)
                bounds = bounds.union(CGRect(x: mid.x - labelSize.width / 2 - 7,
                                            y: mid.y - labelSize.height / 2 - 3,
                                            width: labelSize.width + 14, height: labelSize.height + 6))
            }
        }
        var legendMarkers: [String] = []
        if sheet.showLegend {
            var seenMarkers: Set<String> = []
            for topic in topics {
                for marker in topic.markers {
                    if seenMarkers.insert(marker).inserted {
                        legendMarkers.append(marker)
                        if legendMarkers.count >= 12 { break }
                    }
                }
                if legendMarkers.count >= 12 { break }
            }
        }
        let legendExtraHeight: CGFloat = legendMarkers.isEmpty ? 0 : (20 + 22 + CGFloat(legendMarkers.count) * 20 + 20)
        let margin: CGFloat = 40, header: CGFloat = includeHeading ? 32 : 0
        size = CGSize(width: max(160, ceil(bounds.width + margin*2)),
                      height: max(100, ceil(bounds.height + margin*2 + header + legendExtraHeight)))
        guard size.width.isFinite, size.height.isFinite else {
            throw MindMapExport.ExportError.invalidLayout
        }
        if let rasterPrefix {
            try MindMapExport.validateRasterSize(
                CGSize(width: max(rasterPrefix.width, size.width), height: rasterPrefix.height + size.height),
                scale: imageScale)
        } else if !(size.width * imageScale).isFinite || !(size.height * imageScale).isFinite {
            throw MindMapExport.ExportError.invalidLayout
        }
        let dx = margin-bounds.minX, dy = margin+header-bounds.minY
        let frames = raw.mapValues { $0.offsetBy(dx: dx, dy: dy) }
        let floatingRootIDs = Set(sheet.floating.map(\.id))
        var all: [UUID: Topic] = [:], depths: [UUID: Int] = [:], inks: [UUID: Ink] = [:]
        var numbers: [UUID: String] = [:], progress: [UUID: (sum: Int, count: Int)] = [:]
        var taskRollups: [UUID: (done: Int, total: Int)] = [:]
        var descendantCounts: [UUID: Int] = [:]
        var stack: [(Topic, Int, Int, String)] = sheet.floating.enumerated().reversed().map { ($0.element, 0, $0.offset+1, "") }
        stack.append((sheet.root, 0, 0, ""))
        while let (topic, depth, branch, number) = stack.popLast() {
            all[topic.id] = topic; depths[topic.id] = depth
            if sheet.options.numbering && !number.isEmpty { numbers[topic.id] = number }
            inks[topic.id] = sheet.options.rainbow ? palette.branches[branch % palette.branches.count] : palette.branches[0]
            for (index, child) in topic.children.enumerated().reversed() {
                let seg = sheet.options.numbering ? MindLayout.formatNumber(index, depth: depth + 1, style: sheet.numberingStyle) : ""
                let childNumber = !seg.isEmpty ? (number.isEmpty ? seg : number + "." + seg) : ""
                stack.append((child, depth+1, depth == 0 ? index : branch, childNumber))
            }
        }
        for topic in topics.reversed() {
            var descCount = 0
            var rollupDone = 0, rollupTotal = 0
            let descendant = topic.children.reduce((sum:0,count:0)) { acc, child in
                descCount += 1 + (descendantCounts[child.id] ?? 0)
                if let childRollup = taskRollups[child.id] {
                    rollupDone += childRollup.done
                    rollupTotal += childRollup.total
                }
                let value = progress[child.id] ?? (sum:0,count:0)
                return (acc.sum+value.sum,acc.count+value.count)
            }
            descendantCounts[topic.id] = descCount
            if descendant.count > 0 { progress[topic.id] = descendant }
            else if let task = topic.task { progress[topic.id] = (max(0,min(100,task.progress)),1) }
            if rollupTotal > 0 {
                taskRollups[topic.id] = (rollupDone, rollupTotal)
            } else if let task = topic.task {
                taskRollups[topic.id] = (task.progress >= 100 ? 1 : 0, 1)
            }
        }
        if !transparent {
            items.append(.path(CGPath(rect: CGRect(origin: .zero, size: size), transform: nil),
                               fill: bg, stroke: .none, width: 0, dash: []))
        }
        if includeHeading {
            addText(sheet.title, in: CGRect(x: margin, y: 12, width: size.width-margin*2, height: 26),
                    fontSize: 14, fontName: nil, color: palette.text, centered: false)
        }

        // Matrix grid cells sit below boundary fills, like the native canvas.
        let dark = bg.r*0.2126+bg.g*0.7152+bg.b*0.0722 < 0.4
        for decoration in decorations where decoration.isCell {
            let accent = decoration.owner == sheet.root.id ? palette.text :
                (lookup[decoration.owner]?.style.border.map(Ink.init) ?? inks[decoration.owner] ?? palette.branches[0])
            addDecoration(decoration,accent:accent,text:palette.text,dark:dark,dx:dx,dy:dy)
        }

        // Boundary fills belong below all branches and nodes.
        for boundary in sheet.boundaries {
            guard let worldFrame = boundaryFrames[boundary.id] else { continue }
            let r = worldFrame.offsetBy(dx: dx, dy: dy)
            let borderInk = boundary.borderColor.map(Ink.init) ?? palette.boundary
            let fillInk = boundary.fillColor.map { Ink($0).tint(dark ? 0.14 : 0.08) } ?? borderInk.tint(dark ? 0.14 : 0.08)
            let strokeWidth = CGFloat(boundary.borderWidth.flatMap { $0.isFinite ? max(0.5, min(8, $0)) : nil } ?? 1.5)
            let dash: [CGFloat]
            switch boundary.lineStyle?.lowercased() {
            case "solid": dash = []
            case "dotted": dash = [1, 4]
            default: dash = [6, 4]
            }
            items.append(.path(exportBoundaryPath(r, shape: boundary.shape), fill: fillInk, stroke: borderInk.tint(0.88),
                               width: strokeWidth, dash: dash, semantic: "boundary"))
            if !boundary.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let bAttrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(rawValue: kCTFontAttributeName as String): boundaryFont
                ]
                let bFramesetter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: boundary.title, attributes: bAttrs))
                let bMeasured = CTFramesetterSuggestFrameSizeWithConstraints(
                    bFramesetter, CFRange(location: 0, length: 0), nil,
                    CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude), nil)
                let pillW = ceil(max(0, bMeasured.width.isFinite ? bMeasured.width : 40)) + 14
                let pillH = max(18, ceil(max(0, bMeasured.height.isFinite ? bMeasured.height : 12)) + 6)
                let pillRect = CGRect(x: r.minX + 14, y: r.minY - pillH / 2, width: pillW, height: pillH)
                items.append(.path(rounded(pillRect, radius: 6), fill: borderInk, stroke: .none, width: 0, dash: [], semantic: "boundary-label-bg"))
                let pillTextInk = Ink(ThemePalette.contrastingTextHex(for: borderInk.hex))
                addAnnotationText(boundary.title, in: pillRect.insetBy(dx: 7, dy: 2),
                                  font: boundaryFont, weight: 600, color: pillTextInk)
            }
        }

        // Draw semantic structure below topic bodies and shared branches.
        // The same paths drive SVG, PDF and PNG; no format-specific fallback.
        for decoration in decorations where !decoration.isCell {
            let accent = decoration.owner == sheet.root.id ? palette.text :
                (lookup[decoration.owner]?.style.branchColor.map(Ink.init)
                 ?? lookup[decoration.owner]?.style.border.map(Ink.init)
                 ?? inks[decoration.owner] ?? palette.branches[0])
            addDecoration(decoration,accent:accent,text:palette.text,dark:dark,dx:dx,dy:dy)
        }
        for (connection,route,path,width,tapered) in routes {
            guard let topic = all[connection.child] else { continue }
            let color = topic.style.branchColor.map(Ink.init) ?? topic.style.border.map(Ink.init) ?? inks[connection.child] ?? palette.branches[0]
            let style = topic.style.lineStyle.lowercased()
            let branchDash = topic.style.branchDash?.lowercased() ?? ""
            let lineDash: [CGFloat]
            if tapered { lineDash = [] }
            else if branchDash == "dashed" || branchDash == "dash" || style.contains("dash") { lineDash = [5, 4] }
            else if branchDash == "dotted" || branchDash == "dot" || style.contains("dot") { lineDash = [0.6, 4] }
            else { lineDash = [] }
            items.append(.path(translated(path,dx:dx,dy:dy),
                               fill:tapered ? color : .none,
                               stroke:tapered ? .none : color,
                               width:tapered ? 0 : width,
                               dash:lineDash,
                               semantic:route.cubic ? "connection-cubic" : "connection-polyline"))
        }
        for relationship in sheet.relationships {
            guard let worldCurve = relationshipCurves[relationship.id] else { continue }
            let curve = worldCurve.offsetBy(dx: dx, dy: dy)
            let color = relationship.lineColor.map(Ink.init) ?? palette.relationship
            let strokeWidth = CGFloat(relationship.lineWidth.flatMap { $0.isFinite ? max(0.8, min(8, $0)) : nil } ?? 1.8)
            let dash: [CGFloat]
            switch relationship.lineStyle?.lowercased() {
            case "solid": dash = []
            case "dotted": dash = [1.5, 4]
            default: dash = [6, 4]
            }
            let shape = relationship.lineShape ?? "curve"
            let isStraight = shape.lowercased() == "straight" || shape.lowercased() == "line"
            items.append(.path(curve.path(shape), fill: .none, stroke: color, width: strokeWidth, dash: dash, semantic: "relationship"))
            let endAngle = isStraight
                ? atan2(curve.b.y - curve.a.y, curve.b.x - curve.a.x)
                : atan2(curve.b.y - curve.c2.y, curve.b.x - curve.c2.x)
            if let endHead = exportArrowheadPath(at: curve.b, angle: endAngle, style: relationship.endArrow ?? "arrow") {
                items.append(.path(endHead.path, fill: endHead.filled ? color : .none,
                                   stroke: endHead.filled ? .none : color, width: strokeWidth, dash: [], semantic: "relationship-arrow-end"))
            }
            if let startStyle = relationship.startArrow, startStyle.lowercased() != "none" {
                let startAngle = isStraight
                    ? atan2(curve.a.y - curve.b.y, curve.a.x - curve.b.x)
                    : atan2(curve.a.y - curve.c1.y, curve.a.x - curve.c1.x)
                if let startHead = exportArrowheadPath(at: curve.a, angle: startAngle, style: startStyle) {
                    items.append(.path(startHead.path, fill: startHead.filled ? color : .none,
                                       stroke: startHead.filled ? .none : color, width: strokeWidth, dash: [], semantic: "relationship-arrow-start"))
                }
            }
            if let labelSize = relationshipLabelSizes[relationship.id] {
                let mid = isStraight
                    ? CGPoint(x: (curve.a.x + curve.b.x) / 2, y: (curve.a.y + curve.b.y) / 2)
                    : curve.point(0.5)
                let r = CGRect(x: mid.x - labelSize.width / 2 - 7,
                               y: mid.y - labelSize.height / 2 - 3,
                               width: labelSize.width + 14, height: labelSize.height + 6)
                let pillFill = transparent ? Ink.white : bg
                items.append(.path(rounded(r, radius: 6), fill: pillFill, stroke: color.tint(0.35), width: 0.9, dash: [], semantic: "relationship-label-bg"))
                addText(relationship.title, in: r.insetBy(dx: 7, dy: 2), fontSize: 12, fontName: nil,
                        color: palette.text, centered: false, emphasized: true, fontOverride: relationshipFont, fontWeight: 500)
            }
        }
        for summary in sheet.summaries {
            guard let brace = summaryBraces[summary.id] else { continue }
            let sColor = summary.lineColor.map(Ink.init) ?? palette.summary
            items.append(.path(translated(brace, dx: dx, dy: dy), fill: .none,
                               stroke: sColor, width: 1.7, dash: [], semantic: "summary-brace"))
            if let connector = summaryConnectors[summary.id] {
                items.append(.path(translated(connector, dx: dx, dy: dy), fill: .none,
                                   stroke: sColor, width: 1.2, dash: [],
                                   semantic: "summary-connector"))
            }
            if let label = annotations.summaryLabels[summary.id] {
                let labelRect = label.offsetBy(dx: dx, dy: dy)
                let pillRect = labelRect.insetBy(dx: -6, dy: -3)
                let sStyle = summary.topicStyle
                let pillFill = sStyle?.fill.map(Ink.init) ?? (transparent ? Ink.white : bg)
                let pillStroke = sStyle?.border.map(Ink.init) ?? sColor.tint(0.35)
                let pillText = sStyle?.textColor.map(Ink.init) ?? palette.text.readable(on: pillFill, paper: bg, adjust: sStyle?.fill != nil)
                items.append(.path(rounded(pillRect, radius: 6), fill: pillFill, stroke: pillStroke, width: 0.9, dash: [], semantic: "summary-label-bg"))
                addAnnotationText(summary.title, in: labelRect,
                                  font: summaryFont, weight: 500, color: pillText)
            }
        }

        // Preserve deterministic preorder (including free-floating topic trees).
        let chromeAccent = Ink("#2B7DE9")
        let rootMidX = frames[sheet.root.id]?.midX ?? (size.width / 2)
        for topic in topics {
            guard let r = frames[topic.id] else { continue }
            let depth = depths[topic.id] ?? 0, isRoot = topic.id == sheet.root.id
            let isFloatingRoot = floatingRootIDs.contains(topic.id)
            let color = inks[topic.id] ?? palette.branches[0]
            var shape = palette.resolvedShape(for: topic, depth: depth, isRoot: isRoot)
            let inTreeTable = layout.isInsideTreeTable(topic.id)
            if inTreeTable && (shape == "underline" || shape == "line") {
                shape = "none"
            }
            let floatingCardFallback = isFloatingRoot && topic.style.shape == "rounded" && (shape == "underline" || shape == "line")
            if floatingCardFallback { shape = "rounded" }
            let defaultFill: Ink
            if floatingCardFallback {
                defaultFill = dark ? Ink("#32363F") : Ink("#F2F4F7")
            } else if isRoot {
                defaultFill = palette.root
            } else if depth == 1 {
                defaultFill = palette.solidMainTopics ? color : bg.mixed(with: color, amount: dark ? 0.20 : 0.17)
            } else {
                defaultFill = bg
            }
            let baseFill = topic.style.fill.map(Ink.init) ?? defaultFill
            let fill = baseFill.tint(
                CGFloat(topic.style.fillOpacity.flatMap { $0.isFinite ? max(0,min(1,$0)) : nil } ?? 1))
            let border = topic.style.border.map(Ink.init) ?? (floatingCardFallback ? palette.text.tint(0.24) : (isRoot ? baseFill : color))
            let unfilled = ["none", "plain", "text", "underline", "line", "bracket"].contains(shape)
            let preferredText = isRoot && !unfilled ? palette.rootText : palette.text
            let textColor = topic.style.textColor.map(Ink.init) ?? preferredText.readable(
                on: unfilled ? bg : fill, paper: bg,
                adjust: topic.style.fill != nil || topic.style.fillOpacity != nil || sheet.options.background != nil || (palette.solidMainTopics && depth == 1 && !unfilled))
            let path: CGPath
            if floatingCardFallback {
                path = rounded(r, radius: min(9, r.height / 3))
            } else if let worldPath = topicPaths[topic.id] {
                path = translated(worldPath, dx: dx, dy: dy)
            } else {
                continue
            }
            if shape != "none" && shape != "plain" && shape != "text" {
                let baseStrokeWidth = floatingCardFallback ? CGFloat(1.0) : exportTopicStrokeWidth(topic.style)
                let isUnderline = shape == "underline" || shape == "line"
                let strokeWidth = isUnderline ? max(baseStrokeWidth, 1.8) : baseStrokeWidth
                let dash: [CGFloat]
                switch topic.style.borderDash?.lowercased() {
                case "dashed": dash = [max(3,strokeWidth*3),max(2,strokeWidth*2)]
                case "dotted": dash = [max(0.1,strokeWidth*0.1),max(2,strokeWidth*2.5)]
                default: dash = []
                }
                let outlineOnly = isUnderline || shape == "bracket"
                let defaultStroke = floatingCardFallback ? border : (isUnderline ? border.tint(0.92) : border.tint(isRoot ? 0.3 : depth == 1 ? 0.9 : 0.65))
                items.append(.path(path, fill: outlineOnly ? .none : fill,
                                   stroke: topic.style.border == nil ? defaultStroke : border,
                                   width: strokeWidth,dash:dash,semantic:"topic-shape-"+shape))
            }
            let contentArea = topicContentRect(for: topic, frame: r, isRoot: isRoot)
            let mediaSplit = topic.imageAndContentRects(in: r.insetBy(dx: 8, dy: 8))
            var textRect = contentArea
            if let imageRect = mediaSplit.image {
                // Decode for the final display size and export scale. Clamp before
                // converting to Int, including finite scales whose product overflows.
                let requestedPixels = ceil(max(imageRect.width, imageRect.height) * imageScale)
                let maximumPixels = Int(min(8192, max(1, requestedPixels)))
                if let imageData = topic.image,
                   let source = CGImageSourceCreateWithData(imageData as CFData, nil),
                   let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                       kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: maximumPixels
                   ] as CFDictionary) {
                    // All formats share orientation-normalized pixels and the
                    // authored rectangle. Only SVG needs a compressed payload;
                    // PDF and PNG draw this CGImage directly without re-encoding it.
                    let embeddedPNG: Data?
                    if embedImageData {
                        let png = NSMutableData()
                        guard let destination = CGImageDestinationCreateWithData(
                            png, UTType.png.identifier as CFString, 1, nil) else {
                            throw MindMapExport.ExportError.encodingFailed
                        }
                        CGImageDestinationAddImage(destination, image, nil)
                        guard CGImageDestinationFinalize(destination) else {
                            throw MindMapExport.ExportError.encodingFailed
                        }
                        embeddedPNG = png as Data
                    } else {
                        embeddedPNG = nil
                    }
                    items.append(.image(image, svgPNG: embeddedPNG, rect: imageRect))
                }
            }
            if !topic.labels.isEmpty { textRect.size.height -= 19 }
            if let equation = equations[topic.id] { textRect.size.height -= equation.layout.size.height + 8 }
            textRect.size.height = max(0, textRect.height)
            let fontSize = exportTopicFontSize(topic.style, root: isRoot)
            let requestedFontName: String? = {
                if let name = topic.style.fontName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty, name.lowercased() != "system" { return name }
                if let global = sheet.globalFont?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !global.isEmpty, global.lowercased() != "system" { return global }
                return nil
            }()
            let font = exportFont(fontSize, requestedFontName, emphasized: false,
                                  bold: topic.style.bold, italic: topic.style.italic,
                                  defaultWeight: isRoot ? 600 : depth == 1 ? 500 : 400,
                                  weightName: topic.style.fontWeight)
            let fontWeight = exportFontWeight(font)
            let projected = ClozeMarkupProjection.project(topic.title)
            var title = projected.plainText
            switch topic.style.textCase?.lowercased() {
            case "uppercase", "upper": title = title.uppercased()
            case "lowercase", "lower": title = title.lowercased()
            case "capitalize", "title": title = title.capitalized
            default: break
            }
            let prefixShift: Int
            if let number = numbers[topic.id] {
                let prefix = number + "  "
                prefixShift = (prefix as NSString).length
                title = prefix + title
            } else {
                prefixShift = 0
            }
            let totalUTF16 = (title as NSString).length
            let clozeRanges: [NSRange] = projected.hasClozes
                ? projected.spans.compactMap { span in
                    let shifted = NSRange(location: span.range.location + prefixShift, length: span.range.length)
                    guard shifted.location >= 0, NSMaxRange(shifted) <= totalUTF16, shifted.length > 0 else { return nil }
                    return shifted
                }
                : []
            if let sticker = topic.sticker?.trimmingCharacters(in: .whitespacesAndNewlines),
               !sticker.isEmpty, textRect.width > 28 {
                let stickerSide: CGFloat = min(24, max(16, textRect.height - 2))
                let stickerRect = CGRect(x: textRect.minX, y: textRect.midY - stickerSide / 2,
                                         width: stickerSide, height: stickerSide)
                addSticker(sticker, in: stickerRect)
                textRect.origin.x += stickerSide + 5
                textRect.size.width = max(1, textRect.width - stickerSide - 5)
            }
            // Inline 15x15pt task checkbox matching MapCanvasTopics
            let topicTaskPct: Int? = topic.task.map { t in
                progress[topic.id].map { $0.count > 0 ? $0.sum / $0.count : t.progress } ?? t.progress
            }
            if let pct = topicTaskPct, textRect.width > 20 {
                let side: CGFloat = 15
                let boxRect = CGRect(x: textRect.minX, y: textRect.midY - side / 2, width: side, height: side)
                let done = pct >= 100
                if done {
                    items.append(.path(rounded(boxRect, radius: 4), fill: chromeAccent, stroke: .none, width: 0, dash: [], semantic: "task-checkbox"))
                    let check = CGMutablePath()
                    check.move(to: CGPoint(x: boxRect.minX + 3.5, y: boxRect.midY + 0.3))
                    check.addLine(to: CGPoint(x: boxRect.midX - 0.8, y: boxRect.maxY - 3.6))
                    check.addLine(to: CGPoint(x: boxRect.maxX - 3.2, y: boxRect.minY + 3.8))
                    items.append(.path(check, fill: .none, stroke: .white, width: 1.8, dash: [], semantic: "task-checkmark"))
                } else {
                    items.append(.path(rounded(boxRect, radius: 4), fill: bg.withAlpha(0.95),
                                       stroke: pct > 0 ? chromeAccent : palette.text.tint(0.45),
                                       width: 1.3, dash: [], semantic: "task-checkbox"))
                    if pct > 0 {
                        let center = CGPoint(x: boxRect.midX, y: boxRect.midY)
                        let radius = boxRect.width * 0.32
                        let pie = CGMutablePath()
                        pie.move(to: center)
                        let startAngle = -CGFloat.pi / 2
                        let endAngle = startAngle + CGFloat.pi * 2 * CGFloat(pct) / 100
                        pie.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
                        pie.closeSubpath()
                        items.append(.path(pie, fill: chromeAccent, stroke: .none, width: 0, dash: [], semantic: "task-progress-pie"))
                    }
                }
                textRect.origin.x += side + 5
                textRect.size.width = max(1, textRect.width - side - 5)
            }
            let markers = Array(topic.markers.prefix(8))
            if !markers.isEmpty, textRect.width > 0 {
                let advance: CGFloat = 15, side: CGFloat = 13
                let neededMarkerWidth = CGFloat(markers.count) * advance
                if textRect.width - neededMarkerWidth < TopicMedia.minimumSideImageTitleWidth {
                    // Place markers cleanly in compact row(s) above the title so narrow fixedWidth
                    // + side image never starves or drops the title text.
                    let perRow = max(1, Int(floor((textRect.width + 2) / advance)))
                    let rowCount = (markers.count + perRow - 1) / perRow
                    let markerBlockHeight = CGFloat(rowCount) * 16 + 2
                    let markerStartY = textRect.minY
                    for (index, marker) in markers.enumerated() {
                        let row = index / perRow
                        let col = index % perRow
                        let rowItems = min(perRow, markers.count - row * perRow)
                        let rowW = CGFloat(rowItems) * advance - 2
                        let rowStartX: CGFloat
                        switch topic.style.textAlignment?.lowercased() {
                        case "left": rowStartX = textRect.minX
                        case "right": rowStartX = textRect.maxX - rowW
                        default: rowStartX = textRect.midX - rowW / 2
                        }
                        let x = rowStartX + CGFloat(col) * advance
                        let y = markerStartY + CGFloat(row) * 16
                        addMarker(marker, in: CGRect(x: x, y: y, width: side, height: side))
                    }
                    textRect.origin.y += markerBlockHeight
                    textRect.size.height = max(1, textRect.height - markerBlockHeight)
                } else {
                    let attrs = [NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font]
                    let measuredTitle = title.isEmpty ? " " : title
                    let framesetter = CTFramesetterCreateWithAttributedString(
                        NSAttributedString(string: measuredTitle, attributes: attrs))
                    let measured = CTFramesetterSuggestFrameSizeWithConstraints(
                        framesetter, CFRange(location: 0, length: 0), nil,
                        CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude), nil)
                    let reserve = min(max(0, textRect.width - 1), neededMarkerWidth)
                    let usable = max(1, textRect.width - reserve)
                    let naturalWidth = measured.width.isFinite ? ceil(max(0, measured.width)) : usable
                    let titleWidth = min(usable, naturalWidth)
                    let start: CGFloat
                    switch topic.style.textAlignment?.lowercased() {
                    case "left": start = textRect.minX
                    case "right": start = textRect.maxX - titleWidth - reserve
                    default: start = textRect.midX - (titleWidth + reserve) / 2
                    }
                    for (index, marker) in markers.enumerated() {
                        let x = start + CGFloat(index) * advance
                        guard x + side <= start + reserve else { break }
                        addMarker(marker, in: CGRect(x: x, y: textRect.midY - side / 2,
                                                    width: side, height: side))
                    }
                    textRect.origin.x = start + reserve
                    textRect.size.width = titleWidth
                }
            }
            let taskDone = (topicTaskPct ?? 0) >= 100 && topic.task != nil
            let effectiveStrike = (topic.style.strikethrough == true) || (topic.style.strikethrough == nil && taskDone)
            let effectiveTitleColor = (taskDone && topic.style.textColor == nil) ? textColor.tint(0.62) : textColor
            addText(title,in:textRect,fontSize:fontSize,fontName:requestedFontName,color:effectiveTitleColor,
                    emphasized:isRoot || depth == 1,bold:topic.style.bold,italic:topic.style.italic,
                    underline:topic.style.underline == true,strikethrough:effectiveStrike,
                    alignment:topic.style.textAlignment?.lowercased(), fontOverride:font, fontWeight:fontWeight,
                    clozeSpans: clozeRanges)
            if let equation = equations[topic.id] {
                let origin = equationOrigin(topic, frame: r, math: equation.layout)
                items.append(.path(translated(equation.path, dx: origin.x, dy: origin.y),
                                   fill:textColor, stroke:.none, width:0, dash:[], semantic:"equation"))
            }
            addLabels(topic.labels, in: contentArea, paper: bg, border: border,
                      ink: palette.text, font: labelFont)
            // Keep clipped task-track semantics only for explicit non-standard shapes (e.g. diamond)
            // or invisible zero-progress underline/none/bracket markers; never draw phantom bottom
            // stripes on ancestor topics or double underlines on underline topics.
            if let ownTask = topic.task, ["diamond", "rhombus", "none", "underline", "bracket"].contains(shape) {
                let pct = CGFloat(max(0, min(100, ownTask.progress))) / 100
                let bar = CGRect(x: r.minX + 8, y: r.maxY - 4, width: max(0, r.width - 16), height: 2)
                if bar.width > 0 {
                    let clip: CGPath? = unfilled ? nil : path
                    let trackFill = (shape == "underline") ? Ink.none : border.tint(0.2)
                    items.append(.path(CGPath(rect: bar, transform: nil), fill: trackFill,
                                       stroke: .none, width: 0, dash: [], semantic: "task-track", clip: clip))
                    if pct > 0 && shape != "underline" {
                        let completed = CGRect(x: bar.minX, y: bar.minY, width: bar.width * pct, height: bar.height)
                        items.append(.path(CGPath(rect: completed, transform: nil), fill: border,
                                           stroke: .none, width: 0, dash: [], semantic: "task-progress", clip: clip))
                    }
                }
            }

            // Task rollup pills (e.g. "1/5", "0/2") + Due Date / Assignee pills below topic frame (matching Canvas)
            let rollup = taskRollups[topic.id]
            let showRollup = (rollup?.total ?? 0) > 0 && (topic.task == nil || (rollup?.total ?? 0) > 1)
            let trimmedDue = topic.task?.due?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let trimmedAssignee = topic.task?.assignee.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var taskPills: [(text: String, bg: Ink, fg: Ink)] = []
            if showRollup, let rollup {
                let pct = progress[topic.id].map { $0.count > 0 ? $0.sum / $0.count : 0 } ?? 0
                let fg = pct >= 100 ? Ink("#34C759") : (dark ? Ink("#70B0FF") : chromeAccent)
                let pbg = pct >= 100 ? Ink("#34C759").tint(dark ? 0.28 : 0.16) : chromeAccent.tint(dark ? 0.26 : 0.12)
                taskPills.append(("\(rollup.done)/\(rollup.total)", pbg, fg))
            }
            if !trimmedDue.isEmpty {
                let fg = dark ? Ink("#FF9F0A") : Ink("#B45309")
                taskPills.append((trimmedDue, Ink("#FF9F0A").tint(dark ? 0.25 : 0.13), fg))
            }
            if !trimmedAssignee.isEmpty {
                let fg = dark ? palette.text : color
                taskPills.append(("@" + trimmedAssignee, color.tint(dark ? 0.24 : 0.13), fg))
            }
            if !taskPills.isEmpty {
                var px = r.minX + 4
                let py = r.maxY + 3
                let pillAttrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(rawValue: kCTFontAttributeName as String): labelFont
                ]
                for pill in taskPills {
                    let fs = CTFramesetterCreateWithAttributedString(NSAttributedString(string: pill.text, attributes: pillAttrs))
                    let ms = CTFramesetterSuggestFrameSizeWithConstraints(
                        fs, CFRange(location: 0, length: 0), nil,
                        CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude), nil)
                    let pw = ceil(max(16, ms.width.isFinite ? ms.width : CGFloat(pill.text.count) * 5.8)) + 10
                    let pillRect = CGRect(x: px, y: py, width: pw, height: 15)
                    items.append(.path(rounded(pillRect, radius: 4), fill: bg.withAlpha(0.95), stroke: .none, width: 0, dash: [], semantic: "task-rollup-bg"))
                    items.append(.path(rounded(pillRect, radius: 4), fill: pill.bg, stroke: pill.fg.tint(0.28), width: 0.7, dash: [], semantic: "task-meta-pill"))
                    addText(pill.text, in: pillRect.insetBy(dx: 5, dy: 1), fontSize: 9.5, fontName: nil,
                            color: pill.fg, centered: false, emphasized: true, fontOverride: labelFont, fontWeight: 500)
                    px += pw + 4
                }
            }

            // Note / Link / Attachment badges positioned matching MapCanvasAnnotations.detailsBadges
            var detailKinds: [String] = []
            if !topic.notes.isEmpty { detailKinds.append("note") }
            if let link = topic.link?.trimmingCharacters(in: .whitespacesAndNewlines), !link.isEmpty {
                detailKinds.append(link.lowercased().hasPrefix("xmind:#") ? "topicLink" : "link")
            }
            if topic.attachmentName != nil || topic.attachmentResource != nil { detailKinds.append("attachment") }
            if !detailKinds.isEmpty {
                let resolvedSkel = layout.resolvedSkeletons[topic.id] ?? sheet.skeleton
                let downwardStructure: Bool
                switch resolvedSkel {
                case .organization, .tree, .treeLeft, .matrix, .treeTableVertical, .timelineVertical:
                    downwardStructure = true
                default:
                    downwardStructure = false
                }
                let placeTopRight = downwardStructure || !taskPills.isEmpty
                let badgeW: CGFloat = 14, badgeH: CGFloat = 13, step: CGFloat = 17
                let totalW = CGFloat(detailKinds.count - 1) * step + badgeW
                let proposedTopRight = CGRect(x: r.maxX - totalW - 4, y: r.minY - badgeH - 2, width: totalW, height: badgeH)
                let calloutBody = annotations.callouts[topic.id]?.offsetBy(dx: dx, dy: dy)
                let topRightCollides = calloutBody.map { $0.insetBy(dx: -4, dy: -6).intersects(proposedTopRight) } ?? false
                let startX: CGFloat
                let badgeY: CGFloat
                if placeTopRight && !topRightCollides {
                    startX = r.maxX - totalW - 4
                    badgeY = r.minY - badgeH - 2
                } else if placeTopRight && !downwardStructure {
                    startX = r.maxX - totalW - 4
                    badgeY = r.maxY + 2
                } else if placeTopRight {
                    startX = r.minX + 4
                    badgeY = r.minY - badgeH - 2
                } else {
                    startX = r.minX + 3
                    badgeY = r.maxY + 2
                }
                let badgeInk = palette.text.tint(0.75)
                for (index, kind) in detailKinds.enumerated() {
                    let bRect = CGRect(x: startX + CGFloat(index) * step, y: badgeY, width: badgeW, height: badgeH)
                    let pillRect = bRect.insetBy(dx: -1.5, dy: -1)
                    items.append(.path(rounded(pillRect, radius: 3.5), fill: bg.withAlpha(0.92),
                                       stroke: palette.text.tint(0.14), width: 0.6, dash: [], semantic: "badge-pill"))
                    let iconOrigin = CGPoint(x: bRect.minX + 1, y: bRect.minY + 0.5)
                    switch kind {
                    case "note": addNoteIcon(at: iconOrigin, size: 12, color: badgeInk)
                    case "topicLink": addLinkIcon(at: iconOrigin, size: 12, color: Ink("#AF52DE"))
                    case "link": addLinkIcon(at: iconOrigin, size: 12, color: chromeAccent)
                    default: addAttachmentIcon(at: iconOrigin, size: 12, color: Ink("#FF9500"))
                    }
                }
            }
            if let callout = topic.callout, let worldBubble = annotations.callouts[topic.id] {
                let bubble = worldBubble.offsetBy(dx: dx, dy: dy)
                let cFill = topic.calloutStyle?.fill.map(Ink.init) ?? palette.calloutFill
                let cStroke = topic.calloutStyle?.border.map(Ink.init) ?? border.tint(0.7)
                let cText = topic.calloutStyle?.textColor.map(Ink.init) ?? palette.calloutText
                if let tail = calloutTails[topic.id], !tail.isEmpty {
                    items.append(.path(translated(tail, dx: dx, dy: dy), fill: cFill,
                                       stroke: cStroke, width: 1, dash: [], semantic: "callout-tail"))
                }
                items.append(.path(rounded(bubble,radius:7),fill:cFill,stroke:cStroke,width:1,dash:[],semantic:"callout"))
                let inset = AnnotationLayout.calloutTextInset
                addAnnotationText(callout, in: bubble.insetBy(dx: inset.width, dy: inset.height),
                                  font: calloutFont, weight: 400, color: cText)
            }
            if topic.collapsed && !topic.children.isEmpty {
                let count = descendantCounts[topic.id] ?? topic.children.count
                let countText = count > 99 ? "99+" : String(count)
                let badgeH: CGFloat = 16
                let badgeW: CGFloat = max(16, CGFloat(countText.count) * 6.5 + 8)
                let onLeft = !isRoot && r.midX < rootMidX
                let cx = onLeft ? r.minX - badgeW / 2 - 2 : r.maxX + badgeW / 2 + 2
                let badgeRect = CGRect(x: cx - badgeW / 2, y: r.midY - badgeH / 2, width: badgeW, height: badgeH)
                let badgePath = rounded(badgeRect, radius: badgeH / 2)
                items.append(.path(badgePath, fill: .none, stroke: bg, width: 2.2, dash: [], semantic: "fold-badge-halo"))
                items.append(.path(badgePath, fill: border, stroke: border, width: 1.0, dash: [], semantic: "fold-badge"))
                let countInk = Ink(ThemePalette.contrastingTextHex(for: border.hex))
                addText(countText, in: badgeRect, fontSize: 9.5, fontName: nil, color: countInk,
                        centered: true, emphasized: true, fontOverride: labelFont, fontWeight: 600)
            }
        }

        // Render Marker Legend card when sheet.showLegend is enabled
        if !legendMarkers.isEmpty {
            let rowHeight: CGFloat = 20
            let headerHeight: CGFloat = 22
            let padX: CGFloat = 12, padY: CGFloat = 10
            let cardW: CGFloat = 168
            let cardH = padY * 2 + headerHeight + CGFloat(legendMarkers.count) * rowHeight
            let cardRect = CGRect(x: margin, y: max(margin, size.height - cardH - 16), width: cardW, height: cardH)
            items.append(.path(rounded(cardRect, radius: 10), fill: bg.withAlpha(0.95),
                               stroke: palette.text.tint(0.14), width: 1.0, dash: [], semantic: "marker-legend"))
            addText("Legend", in: CGRect(x: cardRect.minX + padX, y: cardRect.minY + padY, width: cardW - padX * 2, height: 16),
                    fontSize: 11, fontName: nil, color: palette.text.tint(0.85), centered: false, emphasized: true, fontWeight: 600)
            var ly = cardRect.minY + padY + headerHeight
            for markerID in legendMarkers {
                let iconRect = CGRect(x: cardRect.minX + padX, y: ly + 2.5, width: 15, height: 15)
                addMarker(markerID, in: iconRect)
                let title = exportMarkerDisplayName(for: markerID)
                addText(title, in: CGRect(x: iconRect.maxX + 7, y: ly + 2, width: cardW - padX * 2 - 22, height: 16),
                        fontSize: 11, fontName: nil, color: palette.text.tint(0.82), centered: false, emphasized: false, fontWeight: 400)
                ly += rowHeight
            }
        }
    }

    private mutating func addNoteIcon(at origin: CGPoint, size: CGFloat, color: Ink) {
        let rect = CGRect(origin: origin, size: CGSize(width: size, height: size))
        items.append(.path(rounded(rect, radius: 2.2), fill: color.tint(0.08), stroke: color, width: 1.0, dash: [], semantic: "badge-note"))
        let lines = CGMutablePath()
        for idx in 0..<3 {
            let y = origin.y + size * (0.30 + CGFloat(idx) * 0.21)
            let right = idx == 2 ? origin.x + size * 0.64 : origin.x + size * 0.78
            lines.move(to: CGPoint(x: origin.x + size * 0.22, y: y))
            lines.addLine(to: CGPoint(x: right, y: y))
        }
        items.append(.path(lines, fill: .none, stroke: color, width: 0.95, dash: [], semantic: "badge-note-lines"))
    }

    private mutating func addLinkIcon(at origin: CGPoint, size: CGFloat, color: Ink) {
        let u = size / 12
        let p = CGMutablePath()
        // Outer rounded box with open top-right corner
        p.move(to: CGPoint(x: origin.x + 5.5 * u, y: origin.y + 2 * u))
        p.addLine(to: CGPoint(x: origin.x + 2.5 * u, y: origin.y + 2 * u))
        p.addQuadCurve(to: CGPoint(x: origin.x + 1.5 * u, y: origin.y + 3 * u), control: CGPoint(x: origin.x + 1.5 * u, y: origin.y + 2 * u))
        p.addLine(to: CGPoint(x: origin.x + 1.5 * u, y: origin.y + 9.5 * u))
        p.addQuadCurve(to: CGPoint(x: origin.x + 2.5 * u, y: origin.y + 10.5 * u), control: CGPoint(x: origin.x + 1.5 * u, y: origin.y + 10.5 * u))
        p.addLine(to: CGPoint(x: origin.x + 9 * u, y: origin.y + 10.5 * u))
        p.addQuadCurve(to: CGPoint(x: origin.x + 10 * u, y: origin.y + 9.5 * u), control: CGPoint(x: origin.x + 10 * u, y: origin.y + 10.5 * u))
        p.addLine(to: CGPoint(x: origin.x + 10 * u, y: origin.y + 6.5 * u))
        // Diagonal arrow
        p.move(to: CGPoint(x: origin.x + 5.5 * u, y: origin.y + 6.5 * u))
        p.addLine(to: CGPoint(x: origin.x + 10.5 * u, y: origin.y + 1.5 * u))
        p.move(to: CGPoint(x: origin.x + 7.2 * u, y: origin.y + 1.5 * u))
        p.addLine(to: CGPoint(x: origin.x + 10.5 * u, y: origin.y + 1.5 * u))
        p.addLine(to: CGPoint(x: origin.x + 10.5 * u, y: origin.y + 4.8 * u))
        items.append(.path(p, fill: .none, stroke: color, width: 1.15, dash: [], semantic: "badge-link"))
    }

    private mutating func addAttachmentIcon(at origin: CGPoint, size: CGFloat, color: Ink) {
        let u = size / 12
        let p = CGMutablePath()
        p.move(to: CGPoint(x: origin.x + 8.5 * u, y: origin.y + 4.2 * u))
        p.addLine(to: CGPoint(x: origin.x + 4.6 * u, y: origin.y + 8.1 * u))
        p.addCurve(to: CGPoint(x: origin.x + 2.4 * u, y: origin.y + 5.9 * u),
                   control1: CGPoint(x: origin.x + 3.6 * u, y: origin.y + 9.1 * u),
                   control2: CGPoint(x: origin.x + 1.4 * u, y: origin.y + 6.9 * u))
        p.addLine(to: CGPoint(x: origin.x + 7.1 * u, y: origin.y + 1.2 * u))
        p.addCurve(to: CGPoint(x: origin.x + 10.2 * u, y: origin.y + 4.3 * u),
                   control1: CGPoint(x: origin.x + 8.6 * u, y: origin.y - 0.3 * u),
                   control2: CGPoint(x: origin.x + 11.7 * u, y: origin.y + 2.8 * u))
        p.addLine(to: CGPoint(x: origin.x + 5.2 * u, y: origin.y + 9.3 * u))
        items.append(.path(p, fill: .none, stroke: color, width: 1.1, dash: [], semantic: "badge-attachment"))
    }

    /// Export is deliberately independent of AppKit/SwiftUI. These normalized
    /// vector paths match CanvasMarkerArtwork.swift 1:1.
    private mutating func addMarker(_ marker: String, in r: CGRect) {
        let original = marker.lowercased()
        let aliases = ["star-yellow":"star","smiley":"smiley-smile","question":"symbol-question",
                       "warning":"symbol-warning","task-3quarter":"task-3quar","task-three-quarter":"task-3quar",
                       "task-0":"task-start","task-1":"task-quarter","task-2":"task-half","task-3":"task-3quar",
                       "task-4":"task-done","task-complete":"task-done","task-completed":"task-done",
                       "task-1eighth":"task-1oct","task-3eighth":"task-3oct",
                       "task-5eighth":"task-5oct","task-7eighth":"task-7oct",
                       "symbol-right":"symbol-check","symbol-wrong":"symbol-cross"]
        let key = aliases[original] ?? original
        let unit = r.width / 20
        func point(_ x: CGFloat,_ y: CGFloat) -> CGPoint { CGPoint(x:r.minX+x*unit,y:r.minY+y*unit) }
        func rect(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat) -> CGRect {
            CGRect(x:r.minX+x*unit,y:r.minY+y*unit,width:w*unit,height:h*unit)
        }
        func circle(_ x: CGFloat,_ y: CGFloat,_ side: CGFloat) -> CGPath { CGPath(ellipseIn:rect(x,y,side,side),transform:nil) }
        func polygon(_ coords: [(CGFloat,CGFloat)], close: Bool = true) -> CGPath {
            let p = CGMutablePath(); p.addLines(between:coords.map { point($0.0,$0.1) })
            if close { p.closeSubpath() }; return p
        }
        let white = Ink.white, brown = Ink("#493A20"), gray = Ink("#718096")
        let green = Ink("#46B780"), blue = Ink("#4594E8")
        let disc = circle(1.8, 1.8, 16.4)
        func path(_ p: CGPath, _ fill: Ink, _ stroke: Ink = .none, _ width: CGFloat = 0) -> Graphic {
            .path(p,fill:fill,stroke:stroke,width:width*unit,dash:[],semantic:"marker-"+original)
        }
        func hue(_ id: String) -> Ink {
            switch id.split(separator:"-").last {
            case "red": Ink("#E94E50")
            case "orange": Ink("#F38B39")
            case "green": Ink("#42B77A")
            case "blue": Ink("#4C91EA")
            case "purple": Ink("#9C72DF")
            default: Ink("#F5BE3C")
            }
        }
        if key.hasPrefix("priority-"), let n = Int(key.dropFirst(9)), (1...9).contains(n) {
            let colors = ["#E94E50","#F38B39","#F5BE3C","#42B77A","#4C91EA","#9C72DF","#8B95A5","#728094","#728094"]
            items.append(path(disc, Ink(colors[n-1])))
            addText(String(n),in:r,fontSize:12.1*unit,fontName:nil,color:white,emphasized:true); return
        }
        let fractions: [String:CGFloat] = ["task-start":0,"task-1oct":0.125,"task-quarter":0.25,
                                           "task-3oct":0.375,"task-half":0.5,"task-5oct":0.625,
                                           "task-3quar":0.75,"task-7oct":0.875,"task-done":1]
        if let fraction = fractions[key] {
            if fraction == 1 {
                items.append(path(disc, green))
                items.append(path(polygon([(5.8,10.2),(8.6,13),(14.2,7.2)],close:false),.none,white,1.8))
            } else {
                let ring = circle(2.7,2.7,14.6)
                items.append(path(ring, green.tint(0.06)))
                if fraction == 0 {
                    items.append(path(polygon([(8.2,6.5),(13.1,10),(8.2,13.5)]), green))
                } else {
                    let wedge = CGMutablePath(); wedge.move(to:point(10,10))
                    wedge.addArc(center:point(10,10),radius:6.1*unit,startAngle:-.pi/2,
                                 endAngle:-.pi/2+2 * .pi*fraction,clockwise:false)
                    wedge.closeSubpath(); items.append(path(wedge, green))
                }
                items.append(path(ring,.none,green,1.45))
            }
            return
        }
        if ["flag-red", "flag-orange", "flag-yellow", "flag-green", "flag-blue", "flag-purple"].contains(key) {
            items.append(path(disc, hue(key)))
            let p = CGMutablePath(); p.move(to:point(6.4,5.2))
            p.addQuadCurve(to:point(10.2,5.6),control:point(8.4,4.6))
            p.addQuadCurve(to:point(14,5.2),control:point(12.2,6.2)); p.addLine(to:point(14,11.2))
            p.addQuadCurve(to:point(10.2,11.6),control:point(12.2,12.2))
            p.addQuadCurve(to:point(6.4,11.2),control:point(8.4,10.6));p.closeSubpath()
            items.append(path(p, white))
            items.append(path(polygon([(6.1,5),(6.1,15.1)],close:false),.none,white,1.25));return
        }
        if ["star", "star-red", "star-blue", "star-green", "star-purple"].contains(key) {
            items.append(path(disc, hue(key)))
            let pts = (0..<10).map { i -> (CGFloat,CGFloat) in
                let angle = CGFloat(i)*CGFloat.pi/5-CGFloat.pi/2
                let radius: CGFloat = i.isMultiple(of:2) ? 5.6 : 2.55
                return (10+cos(angle)*radius,10+sin(angle)*radius)
            }
            items.append(path(polygon(pts), white));return
        }
        if ["arrow-up", "arrow-right", "arrow-down", "arrow-left", "arrow-up-right", "arrow-down-right"].contains(key) {
            let angle: CGFloat
            switch key {
            case "arrow-up": angle = -.pi/2
            case "arrow-down": angle = .pi/2
            case "arrow-left": angle = .pi
            case "arrow-up-right": angle = -.pi/4
            case "arrow-down-right": angle = .pi/4
            default: angle = 0
            }
            let coords: [(CGFloat,CGFloat)] = [(2.7,8),(10.3,8),(10.3,4.4),(17.4,10),(10.3,15.6),(10.3,12),(2.7,12)]
            let rotated = coords.map { p -> (CGFloat,CGFloat) in
                let x = p.0-10, y = p.1-10
                return (10+x*cos(angle)-y*sin(angle),10+x*sin(angle)+y*cos(angle))
            }
            items.append(path(polygon(rotated),Ink("#4C91EA")));return
        }
        if ["smiley-smile", "smiley-laugh", "smiley-neutral", "smiley-sad", "smiley-angry", "smiley-surprise"].contains(key) {
            items.append(path(disc,Ink("#F5BE3C")))
            let faceInk = Ink("#694D22")
            items.append(path(circle(5.5,6.4,1.8),faceInk));items.append(path(circle(12.7,6.4,1.8),faceInk))
            if key == "smiley-angry" {
                items.append(path(polygon([(5.1,5.6),(7.7,6.6)],close:false),.none,faceInk,1.1))
                items.append(path(polygon([(12.3,6.6),(14.9,5.6)],close:false),.none,faceInk,1.1))
            }
            let p = CGMutablePath()
            switch key {
            case "smiley-sad","smiley-angry":
                p.move(to:point(6.7,13.8));p.addQuadCurve(to:point(13.3,13.8),control:point(10,9.5))
            case "smiley-neutral": p.addLines(between:[point(6.8,12.7),point(13.2,12.7)])
            case "smiley-surprise": p.addEllipse(in:rect(8.4,10.4,3.2,4.3))
            case "smiley-laugh":
                p.addLines(between:[point(5.7,10.8),point(14.3,10.8)])
                p.addQuadCurve(to:point(5.7,10.8),control:point(10,19));p.closeSubpath()
            default: p.move(to:point(6.5,11.2));p.addQuadCurve(to:point(13.5,11.2),control:point(10,16.4))
            }
            let filled = key == "smiley-laugh" || key == "smiley-surprise"
            items.append(path(p,filled ? faceInk : .none,filled ? .none : faceInk,1.35));return
        }
        switch key {
        case "symbol-check","symbol-cross":
            items.append(path(disc, key == "symbol-check" ? green : Ink("#E94E50")))
            if key == "symbol-check" { items.append(path(polygon([(5.8,10.2),(8.6,13),(14.2,7.2)],close:false),.none,white,1.8)) }
            else {
                items.append(path(polygon([(6.8,6.8),(13.2,13.2)],close:false),.none,white,1.8))
                items.append(path(polygon([(13.2,6.8),(6.8,13.2)],close:false),.none,white,1.8))
            }
        case "symbol-question","symbol-info","important":
            items.append(path(disc, key == "important" ? Ink("#E94E50") : blue))
            addText(key == "symbol-question" ? "?" : key == "important" ? "!" : "i",in:r,fontSize:12.6*unit,fontName:nil,color:white,emphasized:true)
        case "symbol-warning":
            items.append(path(polygon([(10,2),(18,17),(2,17)]),Ink("#F5BE3C")))
            items.append(path(polygon([(10,6.8),(10,11.3)],close:false),.none,brown,1.65));items.append(path(circle(9.1,13.2,1.8),brown))
        case "idea":
            let p = CGMutablePath();p.move(to:point(7.4,13.7));p.addLine(to:point(7.4,12.5))
            p.addQuadCurve(to:point(4.7,7.3),control:point(4.7,9.7));p.addQuadCurve(to:point(10,2),control:point(4.7,2))
            p.addQuadCurve(to:point(15.3,7.3),control:point(15.3,2));p.addQuadCurve(to:point(12.6,12.5),control:point(15.3,9.7))
            p.addLine(to:point(12.6,13.7));p.closeSubpath();items.append(path(p,Ink("#F5BE3C")))
            items.append(path(polygon([(7.7,15.6),(12.3,15.6)],close:false),.none,gray,1.45))
            items.append(path(polygon([(8.7,17.5),(11.3,17.5)],close:false),.none,gray,1.45))
        case "people":
            let light = Ink("#8FB7EB"),dark = Ink("#4C91EA")
            items.append(path(circle(11.4,3.8,5),light));items.append(path(circle(4.1,2.9,6.5),dark))
            let back = CGMutablePath();back.move(to:point(10.5,16.6));back.addLine(to:point(17.8,16.6));back.addQuadCurve(to:point(14.2,9.5),control:point(17.8,9.5));back.addQuadCurve(to:point(10.5,16.6),control:point(10.5,9.5));back.closeSubpath()
            let front = CGMutablePath();front.move(to:point(1.8,17));front.addLine(to:point(12.9,17));front.addQuadCurve(to:point(7.35,10.1),control:point(12.9,10.1));front.addQuadCurve(to:point(1.8,17),control:point(1.8,10.1));front.closeSubpath()
            items.append(path(back,light));items.append(path(front,dark))
        case "heart":
            let p = CGMutablePath();p.move(to:point(10,17.3))
            p.addCurve(to:point(2.5,6.4),control1:point(4.5,13.1),control2:point(1.2,10.1))
            p.addCurve(to:point(10,5.4),control1:point(4,1.7),control2:point(8,2))
            p.addCurve(to:point(17.5,6.4),control1:point(12,2),control2:point(16,1.7))
            p.addCurve(to:point(10,17.3),control1:point(18.8,10.1),control2:point(15.5,13.1));p.closeSubpath()
            items.append(path(p,Ink("#E94E50")))
        case "clock":
            let ring = circle(2.7,2.7,14.6)
            items.append(path(ring,blue.tint(0.08),blue,1.45))
            items.append(path(polygon([(10,5.8),(10,10),(13.2,11.7)],close:false),.none,blue,1.45))
        case "lock":
            let p = CGMutablePath();p.move(to:point(6.1,8.6));p.addLine(to:point(6.1,6))
            p.addCurve(to:point(13.9,6),control1:point(6.1,0.8),control2:point(13.9,0.8));p.addLine(to:point(13.9,8.6))
            items.append(path(p,.none,gray,1.6))
            items.append(path(rounded(rect(3.7,7.7,12.6,9.7),radius:2.2*unit),gray))
            items.append(path(circle(9,10.7,2),white));items.append(path(polygon([(10,12.2),(10,14.1)],close:false),.none,white,1.1))
        case "lightning":
            items.append(path(polygon([(11.6,1.8),(3,11.5),(8.8,11.5),(8.1,18.2),(17,8.4),(11.2,8.4)]),Ink("#F5BE3C")))
        default:
            items.append(path(polygon([(3,3.2),(11.1,3.2),(17.4,9.5),(11.1,17.4),(3,10.8)]),Ink("#8291A8")))
            items.append(path(circle(5,5.2,2.5),white))
        }
    }

    /// Colorful 32×32 vector stickers synchronized 1:1 with CanvasMarkerArtwork.drawSticker
    /// and MindMapUI.StickerCatalog so PNG/JPEG/SVG/PDF exports match the live canvas.
    private mutating func addSticker(_ identifier: String, in r: CGRect) {
        let key = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let unit = min(r.width, r.height) / 32
        guard unit.isFinite, unit > 0 else { return }
        let ox = r.midX - 16 * unit, oy = r.midY - 16 * unit
        let role = "sticker-" + key
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * unit, y: oy + y * unit) }
        func rc(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: ox + x * unit, y: oy + y * unit, width: w * unit, height: h * unit)
        }
        func ink(_ hex: String, _ alpha: CGFloat = 1) -> Ink { Ink(hex).withAlpha(alpha) }
        func appendPath(_ p: CGPath, fill: Ink = .none, stroke: Ink = .none, width: CGFloat = 0) {
            items.append(.path(p, fill: fill, stroke: stroke, width: width * unit, dash: [], semantic: role))
        }
        func fillCircle(_ cx: CGFloat, _ cy: CGFloat, _ rad: CGFloat, _ hex: String, _ alpha: CGFloat = 1) {
            appendPath(CGPath(ellipseIn: rc(cx - rad, cy - rad, rad * 2, rad * 2), transform: nil), fill: ink(hex, alpha))
        }
        func strokeCircle(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ hex: String, _ width: CGFloat, _ alpha: CGFloat = 1) {
            appendPath(CGPath(ellipseIn: rc(x, y, w, h), transform: nil), stroke: ink(hex, alpha), width: width)
        }
        func fillRoundRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ cr: CGFloat, _ hex: String) {
            appendPath(rounded(rc(x, y, w, h), radius: cr * unit), fill: ink(hex))
        }
        func drawBadgeBase(_ bg: String, _ border: String) {
            fillCircle(16, 16, 15, bg)
            strokeCircle(1.5, 1.5, 29, 29, border, 1.2, 0.35)
        }
        func poly(_ coords: [(CGFloat, CGFloat)], close: Bool = true) -> CGPath {
            let p = CGMutablePath()
            if let first = coords.first {
                p.move(to: pt(first.0, first.1))
                for c in coords.dropFirst() { p.addLine(to: pt(c.0, c.1)) }
                if close { p.closeSubpath() }
            }
            return p
        }

        switch key {
        case "sticker-rocket", "rocket":
            drawBadgeBase("#EEF4FF", "#3B82F6")
            let body = CGMutablePath()
            body.move(to: pt(16, 5))
            body.addQuadCurve(to: pt(21, 15), control: pt(21, 9))
            body.addLine(to: pt(19.5, 22)); body.addLine(to: pt(12.5, 22)); body.addLine(to: pt(11, 15))
            body.addQuadCurve(to: pt(16, 5), control: pt(11, 9)); body.closeSubpath()
            appendPath(body, fill: ink("#3B82F6"))
            appendPath(poly([(11.5, 17), (7.5, 22.5), (12.5, 21)]), fill: ink("#EF4444"))
            appendPath(poly([(20.5, 17), (24.5, 22.5), (19.5, 21)]), fill: ink("#EF4444"))
            fillCircle(16, 13.5, 2.6, "#FFFFFF")
            fillCircle(16, 13.5, 1.5, "#93C5FD")
            appendPath(poly([(13.5, 22.5), (16, 27.5), (18.5, 22.5)]), fill: ink("#F59E0B"))

        case "sticker-trophy", "trophy":
            drawBadgeBase("#FEF3C7", "#F59E0B")
            fillRoundRect(11, 7, 10, 9.5, 3, "#F59E0B")
            strokeCircle(7.5, 8.5, 4.5, 5.5, "#D97706", 1.6)
            strokeCircle(20, 8.5, 4.5, 5.5, "#D97706", 1.6)
            fillRoundRect(14.5, 16, 3, 5, 1, "#D97706")
            fillRoundRect(10.5, 21, 11, 3.5, 1.5, "#B45309")

        case "sticker-lightbulb", "lightbulb", "idea":
            drawBadgeBase("#FEF9C3", "#EAB308")
            fillCircle(16, 13, 6.8, "#FACC15")
            fillRoundRect(12.8, 18.5, 6.4, 3.5, 1.2, "#FACC15")
            fillRoundRect(12.5, 22.2, 7, 2.2, 1, "#64748B")
            fillRoundRect(13.5, 24.8, 5, 1.8, 0.9, "#475569")
            fillCircle(14, 11, 1.8, "#FFFFFF", 0.7)

        case "sticker-target", "target":
            drawBadgeBase("#FEE2E2", "#EF4444")
            fillCircle(16, 16, 10.5, "#EF4444")
            fillCircle(16, 16, 7.2, "#FFFFFF")
            fillCircle(16, 16, 4.2, "#EF4444")
            fillCircle(16, 16, 1.8, "#FFFFFF")

        case "sticker-chart", "chart":
            drawBadgeBase("#ECFDF5", "#10B981")
            fillRoundRect(7.5, 17, 4, 7.5, 1.2, "#3B82F6")
            fillRoundRect(14, 12.5, 4, 12, 1.2, "#10B981")
            fillRoundRect(20.5, 8.5, 4, 16, 1.2, "#F59E0B")
            appendPath(poly([(6.5, 25), (25.5, 25)], close: false), stroke: ink("#047857"), width: 1.5)

        case "sticker-briefcase", "briefcase":
            drawBadgeBase("#EDE9FE", "#7C3AED")
            appendPath(rounded(rc(12.5, 8, 7, 4), radius: 1.5 * unit), stroke: ink("#6D28D9"), width: 1.8)
            fillRoundRect(7, 11.5, 18, 12.5, 2.5, "#7C3AED")
            fillRoundRect(7, 15.5, 18, 2, 0.5, "#5B21B6")
            fillRoundRect(14.5, 14.8, 3, 3.4, 0.8, "#FDE047")

        case "sticker-calendar", "calendar":
            drawBadgeBase("#E0F2FE", "#0284C7")
            fillRoundRect(7.5, 9, 17, 15.5, 2.5, "#FFFFFF")
            fillRoundRect(7.5, 9, 17, 5, 2.5, "#EF4444")
            fillRoundRect(11, 7, 2.2, 4, 1, "#334155")
            fillRoundRect(18.8, 7, 2.2, 4, 1, "#334155")
            for row in 0..<2 {
                for colIdx in 0..<3 {
                    fillRoundRect(10 + CGFloat(colIdx) * 4.5, 16 + CGFloat(row) * 3.8, 2.8, 2.4, 0.6, "#0284C7")
                }
            }

        case "sticker-clock", "clock":
            drawBadgeBase("#F3E8FF", "#9333EA")
            fillCircle(16, 16, 10, "#FFFFFF")
            strokeCircle(6, 6, 20, 20, "#9333EA", 2)
            appendPath(poly([(16, 10), (16, 16), (20.5, 18.5)], close: false), stroke: ink("#581C87"), width: 1.8)
            fillCircle(16, 16, 1.5, "#9333EA")

        case "sticker-checklist", "checklist":
            drawBadgeBase("#DCFCE7", "#16A34A")
            fillRoundRect(8.5, 7, 15, 18.5, 2.5, "#FFFFFF")
            for row in 0..<3 {
                let y = 11.5 + CGFloat(row) * 5
                appendPath(poly([(11, y), (12.5, y + 1.5), (15, y - 1.5)], close: false), stroke: ink("#16A34A"), width: 1.6)
                appendPath(poly([(17, y), (21.5, y)], close: false), stroke: ink("#16A34A"), width: 1.6)
            }

        case "sticker-book", "book":
            drawBadgeBase("#FEF2F2", "#DC2626")
            fillRoundRect(7.5, 9, 8.5, 14.5, 1.8, "#3B82F6")
            fillRoundRect(16, 9, 8.5, 14.5, 1.8, "#2563EB")
            fillRoundRect(9, 10.8, 5.5, 10.5, 1, "#FFFFFF")
            fillRoundRect(17.5, 10.8, 5.5, 10.5, 1, "#F8FAFC")

        case "sticker-gradcap", "sticker-graduation", "graduation":
            drawBadgeBase("#E0E7FF", "#4F46E5")
            appendPath(poly([(16, 8), (26, 13.5), (16, 19), (6, 13.5)]), fill: ink("#312E81"))
            fillRoundRect(11, 17, 10, 5.5, 2, "#4338CA")
            appendPath(poly([(24, 14.5), (24, 22)], close: false), stroke: ink("#F59E0B"), width: 1.5)
            fillCircle(24, 22.5, 1.5, "#F59E0B")

        case "sticker-atom", "atom":
            drawBadgeBase("#ECFEFF", "#0891B2")
            for angle in [CGFloat(0), CGFloat.pi / 3, -CGFloat.pi / 3] {
                var t = CGAffineTransform(translationX: ox + 16 * unit, y: oy + 16 * unit)
                    .rotated(by: angle)
                let oval = CGPath(ellipseIn: CGRect(x: -10 * unit, y: -4.2 * unit, width: 20 * unit, height: 8.4 * unit), transform: &t)
                appendPath(oval, stroke: ink("#06B6D4"), width: 1.5)
            }
            fillCircle(16, 16, 2.6, "#0E7490")

        case "sticker-smile", "smile":
            fillCircle(16, 16, 13.5, "#FACC15")
            fillCircle(11.5, 13, 1.8, "#422006")
            fillCircle(20.5, 13, 1.8, "#422006")
            let sm = CGMutablePath()
            sm.move(to: pt(10.5, 18.5)); sm.addQuadCurve(to: pt(21.5, 18.5), control: pt(16, 24.5))
            appendPath(sm, stroke: ink("#422006"), width: 2)

        case "sticker-fire", "fire":
            drawBadgeBase("#FFF7ED", "#EA580C")
            let outer = CGMutablePath()
            outer.move(to: pt(16, 5.5))
            outer.addQuadCurve(to: pt(23.5, 18), control: pt(24, 11))
            outer.addQuadCurve(to: pt(16, 26), control: pt(23, 25))
            outer.addQuadCurve(to: pt(8.5, 18), control: pt(9, 25))
            outer.addQuadCurve(to: pt(16, 5.5), control: pt(8.5, 11)); outer.closeSubpath()
            appendPath(outer, fill: ink("#F97316"))
            fillCircle(16, 20.5, 4, "#FDE047")

        case "sticker-heart", "heart":
            drawBadgeBase("#FCE7F3", "#EC4899")
            let h = CGMutablePath()
            h.move(to: pt(16, 25))
            h.addCurve(to: pt(6.5, 13), control1: pt(9, 20), control2: pt(5.5, 16.5))
            h.addCurve(to: pt(16, 11.5), control1: pt(8, 7.5), control2: pt(13.5, 7.5))
            h.addCurve(to: pt(25.5, 13), control1: pt(18.5, 7.5), control2: pt(24, 7.5))
            h.addCurve(to: pt(16, 25), control1: pt(26.5, 16.5), control2: pt(23, 20)); h.closeSubpath()
            appendPath(h, fill: ink("#EC4899"))

        case "sticker-thumbsup", "thumbsup":
            drawBadgeBase("#DBEAFE", "#2563EB")
            fillRoundRect(8, 15, 4.5, 9, 1.5, "#1D4ED8")
            fillRoundRect(13, 14, 10, 10, 2.5, "#3B82F6")
            fillRoundRect(14.5, 8.5, 4, 7, 2, "#3B82F6")

        case "sticker-crown", "crown":
            drawBadgeBase("#FEF3C7", "#D97706")
            appendPath(poly([(7, 22.5), (7, 12.5), (12, 16.5), (16, 9.5), (20, 16.5), (25, 12.5), (25, 22.5)]), fill: ink("#F59E0B"))
            fillCircle(16, 18.5, 1.8, "#EF4444")

        case "sticker-diamond", "diamond":
            drawBadgeBase("#E0F2FE", "#0EA5E9")
            appendPath(poly([(11, 9), (21, 9), (25.5, 14.5), (16, 25), (6.5, 14.5)]), fill: ink("#38BDF8"))
            appendPath(poly([(6.5, 14.5), (25.5, 14.5)], close: false), stroke: ink("#FFFFFF", 0.7), width: 1.2)

        case "sticker-megaphone", "megaphone":
            drawBadgeBase("#FFE4E6", "#E11D48")
            appendPath(poly([(8, 14), (22, 8.5), (22, 22.5), (8, 18)]), fill: ink("#E11D48"))
            fillRoundRect(10.5, 18, 3.2, 6, 1.2, "#475569")

        case "sticker-arrow-up", "arrow-up":
            drawBadgeBase("#DCFCE7", "#16A34A")
            appendPath(poly([(16, 7), (24, 16), (19, 16), (19, 24.5), (13, 24.5), (13, 16), (8, 16)]), fill: ink("#16A34A"))

        case "sticker-bolt", "bolt":
            drawBadgeBase("#FFF7E0", "#EA580C")
            appendPath(poly([(18, 5.5), (9.5, 17), (15.5, 17), (14, 26.5), (22.5, 15), (16.5, 15)]), fill: ink("#EA580C"))

        case "sticker-pencil", "pencil":
            drawBadgeBase("#FDF2F8", "#DB2777")
            appendPath(poly([(20.5, 7.5), (24.5, 11.5), (13, 23), (9, 19)]), fill: ink("#DB2777"))
            appendPath(poly([(9, 19), (13, 23), (7.5, 24.5)]), fill: ink("#F59E0B"))

        case "sticker-sparkles", "sparkles":
            drawBadgeBase("#F3EEFF", "#8B5CF6")
            func spark(_ cx: CGFloat, _ cy: CGFloat, _ rad: CGFloat, _ hex: String) {
                let s = CGMutablePath()
                s.move(to: pt(cx, cy - rad))
                s.addQuadCurve(to: pt(cx + rad, cy), control: pt(cx, cy))
                s.addQuadCurve(to: pt(cx, cy + rad), control: pt(cx, cy))
                s.addQuadCurve(to: pt(cx - rad, cy), control: pt(cx, cy))
                s.addQuadCurve(to: pt(cx, cy - rad), control: pt(cx, cy)); s.closeSubpath()
                appendPath(s, fill: ink(hex))
            }
            spark(14.5, 16.5, 8.5, "#8B5CF6")
            spark(22.5, 10, 4.2, "#A78BFA")
            spark(22, 22, 3, "#C4B5FD")

        case "sticker-shield", "shield":
            drawBadgeBase("#EBF3FF", "#2B7DE9")
            let sh = CGMutablePath()
            sh.move(to: pt(16, 6.5)); sh.addLine(to: pt(24, 9.8)); sh.addLine(to: pt(24, 16.5))
            sh.addQuadCurve(to: pt(16, 25.5), control: pt(24, 22.5))
            sh.addQuadCurve(to: pt(8, 16.5), control: pt(8, 22.5)); sh.addLine(to: pt(8, 9.8)); sh.closeSubpath()
            appendPath(sh, fill: ink("#2B7DE9"))
            appendPath(poly([(12.2, 16.2), (15, 19), (20.2, 13.4)], close: false), stroke: ink("#FFFFFF"), width: 2.2)

        case "sticker-next", "next":
            drawBadgeBase("#EBF3FF", "#2B7DE9")
            fillCircle(16, 16, 10.5, "#2B7DE9")
            appendPath(poly([(11, 14), (16.5, 14), (16.5, 11), (22.5, 16), (16.5, 21), (16.5, 18), (11, 18)]), fill: ink("#FFFFFF"))

        case "sticker-cycle", "cycle":
            drawBadgeBase("#E6F8FA", "#0891B2")
            let topArc = CGMutablePath()
            topArc.addArc(center: pt(16, 16), radius: 8.2 * unit, startAngle: -.pi * 0.85, endAngle: -.pi * 0.15, clockwise: false)
            appendPath(topArc, stroke: ink("#0891B2"), width: 2.4)
            let botArc = CGMutablePath()
            botArc.addArc(center: pt(16, 16), radius: 8.2 * unit, startAngle: .pi * 0.15, endAngle: .pi * 0.85, clockwise: false)
            appendPath(botArc, stroke: ink("#0891B2"), width: 2.4)
            appendPath(poly([(24.5, 12.5), (20.5, 12.5), (23.5, 8.5)]), fill: ink("#0891B2"))
            appendPath(poly([(7.5, 19.5), (11.5, 19.5), (8.5, 23.5)]), fill: ink("#0891B2"))

        case "sticker-branch", "branch":
            drawBadgeBase("#F3EEFF", "#7C3AED")
            appendPath(poly([(11, 24), (11, 9.5)], close: false), stroke: ink("#7C3AED"), width: 2.2)
            let fork = CGMutablePath()
            fork.move(to: pt(11, 18.5)); fork.addQuadCurve(to: pt(21, 11.5), control: pt(18, 18.5))
            appendPath(fork, stroke: ink("#7C3AED"), width: 2.2)
            fillCircle(11, 23, 2.6, "#7C3AED")
            fillCircle(11, 9.5, 2.6, "#7C3AED")
            fillCircle(21, 11.5, 2.6, "#9333EA")

        case "sticker-pin", "pin":
            drawBadgeBase("#FFEDE9", "#DC2626")
            fillRoundRect(11.5, 7, 9, 4.5, 2, "#DC2626")
            appendPath(poly([(13, 11.5), (19, 11.5), (21.5, 18), (10.5, 18)]), fill: ink("#EF4444"))
            appendPath(poly([(16, 18), (16, 25.5)], close: false), stroke: ink("#64748B"), width: 2)

        default:
            drawBadgeBase("#FEF3C7", "#F59E0B")
            let pts = (0..<10).map { i -> (CGFloat, CGFloat) in
                let angle = -CGFloat.pi / 2 + CGFloat(i) * CGFloat.pi / 5
                let rad: CGFloat = i.isMultiple(of: 2) ? 10 : 4.6
                return (16 + cos(angle) * rad, 16 + sin(angle) * rad)
            }
            appendPath(poly(pts), fill: ink("#F59E0B"))
        }
    }

    private mutating func addLabels(_ labels: [String], in contentRect: CGRect,
                                    paper: Ink, border: Ink, ink: Ink, font: CTFont) {
        guard !labels.isEmpty else { return }
        let available = max(1, contentRect.width)
        let shown: [String]
        if labels.count > 1, available < 64 {
            shown = [String(labels.count) + " labels"]
        } else if labels.count > 2, available < 80 {
            shown = [labels[0], "+" + String(labels.count - 1)]
        } else {
            shown = Array(labels.prefix(2)) + (labels.count > 2 ? ["+" + String(labels.count - 2)] : [])
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font
        ]
        var x = contentRect.minX
        let right = contentRect.maxX
        for (index, title) in shown.enumerated() {
            let framesetter = CTFramesetterCreateWithAttributedString(
                NSAttributedString(string: title, attributes: attributes))
            let measured = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter, CFRange(location: 0, length: 0), nil,
                CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude), nil)
            let measuredWidth = measured.width.isFinite ? max(0, measured.width) : 128
            let reserve = CGFloat(shown.count - index - 1) * 28
            let width = min(max(1, right - x - reserve), max(24, min(140, ceil(measuredWidth) + 12)))
            let rect = CGRect(x: x, y: contentRect.maxY - 16, width: width, height: 16)
            items.append(.path(rounded(rect, radius: 5), fill: paper.withAlpha(0.92),
                               stroke: border.withAlpha(0.24), width: 0.7, dash: [], semantic: "topic-label"))
            addText(title, in: rect.insetBy(dx: 6, dy: 2), fontSize: 10, fontName: nil,
                    color: ink, centered: false, emphasized: true, fontOverride: font, fontWeight: 500)
            x += width + 4
        }
    }

    private mutating func addDecoration(_ decoration: ExportDecoration, accent: Ink, text: Ink,
                                        dark: Bool, dx: CGFloat, dy: CGFloat) {
        let paint = decoration.colors(accent:accent,dark:dark)
        items.append(.path(translated(decoration.path,dx:dx,dy:dy),
                           fill:paint.fill,stroke:paint.stroke,width:paint.width,dash:[],semantic:decoration.role))
        if let title = decoration.title, let rect = decoration.labelRect, !title.isEmpty {
            addText(title,in:rect.offsetBy(dx:dx,dy:dy),fontSize:11,fontName:nil,
                    color:text.tint(0.78),emphasized:true)
        }
    }

    private mutating func addAnnotationText(_ text: String, in rect: CGRect,
                                             font: CTFont, weight: Int, color: Ink) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lineHeight = max(1, CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        addText(normalized, in: rect, fontSize: CTFontGetSize(font), fontName: nil,
                color: color, centered: false, fontOverride: font, fontWeight: weight,
                lineHeightOverride: lineHeight, maximumLineCount: max(1, normalized.utf16.count))
    }

    private func exportMarkerDisplayName(for id: String) -> String {
        let lower = id.lowercased()
        if lower.hasPrefix("priority-"), let n = Int(lower.dropFirst(9)) { return "Priority \(n)" }
        switch lower {
        case "task-start", "task-0": return "Task 0%"
        case "task-quarter", "task-1": return "Task 25%"
        case "task-half", "task-2": return "Task 50%"
        case "task-3quar", "task-3": return "Task 75%"
        case "task-done", "task-4": return "Task Done"
        case "symbol-check": return "Check"
        case "symbol-cross": return "Cross"
        case "symbol-question", "question": return "Question"
        case "symbol-info": return "Info"
        case "symbol-warning", "warning": return "Warning"
        default:
            return lower.replacingOccurrences(of: "-", with: " ").capitalized
        }
    }

    private func exportFont(_ size: CGFloat, _ name: String?, emphasized: Bool,
                            bold: Bool?, italic: Bool?, defaultWeight: Int? = nil,
                            weightName: String? = nil) -> CTFont {
        let parsedWeight: Int? = {
            switch weightName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "ultralight", "thin": return 200
            case "light": return 300
            case "regular", "normal": return 400
            case "medium": return 500
            case "semibold", "demibold": return 600
            case "bold": return 700
            case "heavy", "extrabold": return 800
            case "black": return 900
            default: return nil
            }
        }()
        let font: CTFont
        if let name, !name.isEmpty {
            // Named faces retain their authored weight; only explicit traits
            // below may alter them, just as the native canvas does.
            font = CTFontCreateWithName(name as CFString, size, nil)
        } else if let resolvedWeight = parsedWeight ?? bold.map({ $0 ? 700 : 400 }) ?? defaultWeight {
            let trait: CGFloat
            switch resolvedWeight {
            case ...200: trait = -0.60
            case 201...300: trait = -0.40
            case 301...400: trait = 0
            case 401...500: trait = 0.23
            case 501...600: trait = 0.30
            case 601...700: trait = 0.40
            case 701...800: trait = 0.56
            default: trait = 0.62
            }
            let base = CTFontCreateUIFontForLanguage(.system, size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let descriptor = CTFontDescriptorCreateWithAttributes([
                kCTFontTraitsAttribute as String: [kCTFontWeightTrait as String: trait]
            ] as CFDictionary)
            font = CTFontCreateCopyWithAttributes(base, size, nil, descriptor)
        } else {
            font = CTFontCreateUIFontForLanguage((bold ?? emphasized) ? .emphasizedSystem : .system, size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        }
        var desired: CTFontSymbolicTraits = [], mask: CTFontSymbolicTraits = []
        if let bold { mask.insert(.traitBold); if bold { desired.insert(.traitBold) } }
        else if let parsedWeight, parsedWeight >= 700 { mask.insert(.traitBold); desired.insert(.traitBold) }
        if let italic { mask.insert(.traitItalic); if italic { desired.insert(.traitItalic) } }
        return mask.isEmpty ? font : CTFontCreateCopyWithSymbolicTraits(font,size,nil,desired,mask) ?? font
    }

    /// SVG carries the selected face's weight, including custom light, medium,
    /// semibold and heavy fonts; a bold trait alone cannot encode those weights.
    private func exportFontWeight(_ font: CTFont) -> Int {
        let traits = CTFontCopyTraits(font) as NSDictionary
        guard let number = traits[kCTFontWeightTrait as String] as? NSNumber,
              number.doubleValue.isFinite else {
            return CTFontGetSymbolicTraits(font).contains(.traitBold) ? 700 : 400
        }
        let weight = number.doubleValue
        let values: [(trait: Double, css: Int)] = [
            (-0.80, 100), (-0.60, 200), (-0.40, 300), (0, 400),
            (0.23, 500), (0.30, 600), (0.40, 700), (0.56, 800), (0.62, 900)
        ]
        return values.min(by: { abs($0.trait - weight) < abs($1.trait - weight) })?.css ?? 400
    }

    mutating func addText(_ text: String, in rect: CGRect, fontSize: CGFloat, fontName: String?, color: Ink,
                          centered: Bool = true, emphasized: Bool = false, bold: Bool? = nil, italic: Bool? = nil,
                          underline: Bool = false, strikethrough: Bool = false, alignment: String? = nil,
                          fontOverride: CTFont? = nil, fontWeight: Int? = nil,
                          lineHeightOverride: CGFloat? = nil, maximumLineCount: Int = 1000,
                          clozeSpans: [NSRange] = []) {
        guard !text.isEmpty, rect.width > 2, rect.height > 2 else { return }
        let font = fontOverride ?? exportFont(fontSize,fontName,emphasized:emphasized,bold:bold,italic:italic)
        let attrs: [NSAttributedString.Key:Any] = [
            NSAttributedString.Key(rawValue:kCTFontAttributeName as String):font,
            NSAttributedString.Key(rawValue:kCTForegroundColorAttributeName as String):color.cg
        ]
        func makeLine(_ s: String) -> CTLine { CTLineCreateWithAttributedString(NSAttributedString(string:s,attributes:attrs)) }
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let typographicLineHeight = max(1, ascent + descent + CTFontGetLeading(font))
        let lineHeight = lineHeightOverride.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            ?? max(fontSize * 1.12, typographicLineHeight)
        let maxLines = max(1, Int(min(CGFloat(max(1, maximumLineCount)), floor(rect.height / lineHeight))))
        var lines: [(text: String, sourceRange: NSRange)] = [], truncated = false
        // Core layout treats a Windows CRLF pair as one logical line break.
        // Keep explicit empty paragraphs without inserting a spurious CR/LF gap.
        let normalizedText = text.replacingOccurrences(of: "\r\n", with: "\n")
        let paragraphs = normalizedText.components(separatedBy: .newlines)
        var paragraphStartUTF16 = 0
        outer: for (pIndex, paragraph) in paragraphs.enumerated() {
            if pIndex > 0 { paragraphStartUTF16 += 1 } // '\n'
            let pLen = (paragraph as NSString).length
            if lines.count == maxLines { truncated = true; break }
            // A whitespace-only paragraph is one authored blank line, even if
            // CoreText would suggest soft breaks within its trailing whitespace.
            if paragraph.allSatisfy({ $0.isWhitespace }) {
                lines.append((paragraph, NSRange(location: paragraphStartUTF16, length: pLen)))
                paragraphStartUTF16 += pLen
                continue
            }
            let ns = paragraph as NSString
            let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string:paragraph,attributes:attrs))
            var offset = 0
            while offset < ns.length {
                if lines.count == maxLines { truncated = true; break outer }
                var count = CTTypesetterSuggestLineBreak(typesetter,offset,Double(rect.width))
                if count <= 0 { count = CTTypesetterSuggestClusterBreak(typesetter,offset,Double(rect.width)) }
                if count <= 0 { count = ns.rangeOfComposedCharacterSequence(at:offset).length }
                let range = NSRange(location:offset,length:min(count,ns.length-offset))
                // Keep authored indentation and spacing in every format. The
                // typesetter already determines valid wrap boundaries; trimming
                // here destroys callout/code indentation before SVG serialization.
                lines.append((ns.substring(with:range), NSRange(location: paragraphStartUTF16 + range.location, length: range.length)))
                offset += range.length
            }
            paragraphStartUTF16 += pLen
        }
        guard !lines.isEmpty else { return }
        if truncated {
            let last = lines.removeLast()
            var chars = Array(last.text)
            while !chars.isEmpty && CTLineGetTypographicBounds(makeLine(String(chars)+"…"),nil,nil,nil) > rect.width { chars.removeLast() }
            let truncatedStr = String(chars)+"…"
            lines.append((truncatedStr, NSRange(location: last.sourceRange.location, length: min(last.sourceRange.length, (truncatedStr as NSString).length))))
        }
        let blockHeight = lineHeight * CGFloat(lines.count)
        let firstBaseline = rect.midY-blockHeight/2+(lineHeight-ascent-descent)/2+ascent
        let family = CTFontCopyFamilyName(font) as String
        for (i, lineEntry) in lines.enumerated() {
            let s = lineEntry.text
            if s.isEmpty { continue }
            let line = makeLine(s)
            // Soft-wrap separators should not shift centered/right-aligned ink.
            // Measure them away without changing the original line characters.
            let width = max(0, CGFloat(CTLineGetTypographicBounds(line,nil,nil,nil)
                - CTLineGetTrailingWhitespaceWidth(line)))
            let x: CGFloat
            switch alignment {
            case "left": x = rect.minX
            case "right": x = max(rect.minX,rect.maxX-width)
            default: x = centered ? max(rect.minX,rect.midX-width/2) : rect.minX
            }
            let baseline = firstBaseline+CGFloat(i)*lineHeight
            if !clozeSpans.isEmpty {
                let lineRange = lineEntry.sourceRange
                let lineUTF16Len = (s as NSString).length
                let isLightInk = ThemePalette.relativeLuminance(r: Double(color.r), g: Double(color.g), b: Double(color.b)) > 0.45
                let clozePillInk = isLightInk ? Ink.white.withAlpha(0.20) : Ink("#2B7DE9").withAlpha(0.14)
                let clozeUnderlineInk = isLightInk ? Ink.white.withAlpha(0.86) : Ink("#266ED6").withAlpha(0.84)
                for span in clozeSpans {
                    let inter = NSIntersectionRange(lineRange, span)
                    guard inter.length > 0 else { continue }
                    let localStart = max(0, min(lineUTF16Len, inter.location - lineRange.location))
                    let localEnd = max(localStart, min(lineUTF16Len, NSMaxRange(inter) - lineRange.location))
                    guard localEnd > localStart else { continue }
                    let startOffset = CTLineGetOffsetForStringIndex(line, localStart, nil)
                    let endOffset = CTLineGetOffsetForStringIndex(line, localEnd, nil)
                    let spanW = max(0, endOffset - startOffset)
                    guard spanW > 0.5 else { continue }
                    let pillRect = CGRect(
                        x: x + startOffset - 2,
                        y: baseline - ascent - 0.5,
                        width: spanW + 4,
                        height: ascent + descent + 1
                    )
                    items.append(.path(rounded(pillRect, radius: 3.5), fill: clozePillInk, stroke: .none, width: 0, dash: [], semantic: "cloze-pill"))
                    let underlineY = baseline + max(1.5, descent * 0.55)
                    let bar = CGMutablePath()
                    bar.move(to: CGPoint(x: x + startOffset, y: underlineY))
                    bar.addLine(to: CGPoint(x: x + endOffset, y: underlineY))
                    items.append(.path(bar, fill: .none, stroke: clozeUnderlineInk, width: 1.4, dash: [], semantic: "cloze-underline"))
                }
            }
            let traits = CTFontGetSymbolicTraits(font)
            items.append(.text(LineText(line:line,text:s,origin:CGPoint(x:x,y:baseline),
                                        fontName:family,fontSize:fontSize,color:color,
                                        weight:fontWeight ?? (traits.contains(.traitBold) ? 600 : 400),
                                        italic:traits.contains(.traitItalic))))
            let stroke = max(0.65,CTFontGetUnderlineThickness(font))
            for (enabled,y,role) in [(underline,baseline-CTFontGetUnderlinePosition(font),"text-underline"),
                                     (strikethrough,baseline-CTFontGetXHeight(font)*0.48,"text-strikethrough")] where enabled && width > 0 {
                let rule = CGMutablePath()
                rule.move(to:CGPoint(x:x,y:y)); rule.addLine(to:CGPoint(x:x+min(width,rect.width),y:y))
                items.append(.path(rule,fill:.none,stroke:color,width:stroke,dash:[],semantic:role))
            }
        }
    }

    func draw(_ ctx: CGContext) { for item in items { item.draw(ctx) } }
}
