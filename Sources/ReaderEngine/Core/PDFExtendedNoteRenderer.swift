import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MarginCore
import XmindCore

/// Paper-local block and stroke geometry is measured from the top left. Render
/// into an ordinary y-up Quartz context, including PDF pages and bitmap exports.
public enum PDFExtendedNoteRenderer {
    static let header: CGFloat = 30
    private static let pigment = CGColor(srgbRed: 0.14, green: 0.18, blue: 0.20, alpha: 1)
    private static let accent = CGColor(srgbRed: 0.14, green: 0.42, blue: 0.40, alpha: 1)
    private static let paper = CGColor(srgbRed: 0.977, green: 0.982, blue: 0.973, alpha: 1)

    public static func height(of note: PDFExtendedNote, width: CGFloat) -> CGFloat {
        layout(note, width: width).height
    }

    public static func blockFrames(of note: PDFExtendedNote, width: CGFloat) -> [String: CGRect] {
        Dictionary(uniqueKeysWithValues: layout(note, width: width).blocks.map { ($0.id, $0.frame) })
    }

    /// Scale only when required to fit the saved handwriting. Returning to a
    /// wider paper restores the original positions, thickness and proportions.
    public static func inkScale(of note: PDFExtendedNote, width: CGFloat) -> CGFloat {
        let right = note.strokes.reduce(CGFloat.zero) { right, stroke in
            max(right, stroke.points.reduce(0) { max($0, $1.x) } + stroke.width / 2)
        }
        return right > 0 ? min(1, max(1, width) / right) : 1
    }

    public static func draw(_ note: PDFExtendedNote, in rect: CGRect, context: CGContext,
                            includingEditableContent: Bool = true) {
        guard rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(paper)
        context.fill(CGRect(origin: .zero, size: rect.size))
        context.setFillColor(accent)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: rect.height))
        let collapsed = note.mode == .collapsed
        let label = collapsed ? "笔记已折叠" : "扩展笔记"
        drawText(attributed(label, size: 10, color: accent, bold: true),
                 in: CGRect(x: 12, y: 7, width: max(1, rect.width - 22), height: 16), context: context)
        if collapsed { return }

        for block in layout(note, width: rect.width).blocks {
            switch block.content {
            case .text(let text):
                if includingEditableContent || block.kind == .image { drawText(text, in: block.frame, context: context) }
            case .formula(let formula, let scale):
                context.saveGState()
                context.translateBy(x: block.frame.minX, y: block.frame.minY)
                context.scaleBy(x: scale, y: scale)
                MathTypesetter.draw(formula, in: context, color: pigment)
                context.restoreGState()
            case .image(let image, let imageSize, let caption):
                if let raster = image.raster(longEdge: max(imageSize.width, imageSize.height)) {
                    context.saveGState()
                    context.translateBy(x: block.frame.minX, y: block.frame.minY + imageSize.height)
                    context.scaleBy(x: 1, y: -1)
                    context.interpolationQuality = .high
                    context.draw(raster, in: CGRect(origin: .zero, size: imageSize))
                    context.restoreGState()
                }
                if let caption {
                    let y = block.frame.minY + imageSize.height + 4
                    drawText(caption, in: CGRect(x: block.frame.minX, y: y, width: block.frame.width,
                                                height: block.frame.maxY - y), context: context)
                }
            }
        }
        guard includingEditableContent else { return }
        let scale = inkScale(of: note, width: rect.width)
        context.scaleBy(x: scale, y: scale)
        for stroke in note.strokes { draw(stroke, in: context) }
    }

    static func draw(_ stroke: PDFExtendedNote.Stroke, in context: CGContext) {
        guard let first = stroke.points.first else { return }
        let color = MarginTokens.swatch(stroke.colorIndex).cardHeader.cgColor
        if stroke.points.count == 1 {
            let radius = stroke.width / 2
            context.setFillColor(color)
            context.fillEllipse(in: CGRect(x: first.x - radius, y: first.y - radius, width: stroke.width, height: stroke.width))
        } else {
            context.setStrokeColor(color)
            context.setLineWidth(stroke.width)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.beginPath()
            context.move(to: first.cgPoint)
            for point in stroke.points.dropFirst() { context.addLine(to: point.cgPoint) }
            context.strokePath()
        }
    }

    private struct Block {
        let id: String
        let kind: CommentBlockKind
        let frame: CGRect
        let content: Content
    }

    private enum Content {
        case text(NSAttributedString)
        case formula(MathLayout, CGFloat)
        case image(Image, CGSize, NSAttributedString?)
    }

    private static func layout(_ note: PDFExtendedNote, width: CGFloat) -> (blocks: [Block], height: CGFloat) {
        if note.mode == .collapsed { return ([], 26) }
        let available = max(1, width - 28)
        var y = header
        var blocks: [Block] = []
        for block in note.blocks {
            let content: Content
            let height: CGFloat
            switch block.kind {
            case .latex:
                let math = MathTypesetter.layout(block.content, fontSize: 17)
                let scale = min(1, available / max(1, math.size.width))
                content = .formula(math, scale)
                height = max(20, math.size.height * scale)
            case .image:
                if let path = block.imagePath, let image = Image.load(path) {
                    let fit = min(1, available / image.size.width, 270 / image.size.height)
                    let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
                    let caption = block.content.isEmpty ? nil : attributed(block.content, size: 11)
                    content = .image(image, size, caption)
                    height = size.height + (caption.map { 4 + textHeight($0, width: available) } ?? 0)
                } else {
                    let text = attributed(block.content.isEmpty ? "图片不可用" : block.content, size: 12)
                    content = .text(text)
                    height = textHeight(text, width: available)
                }
            case .plainText, .markdown, .drawing:
                let text = block.kind == .markdown ? markdown(block.content) : attributed(block.content)
                content = .text(text)
                height = textHeight(text, width: available)
            }
            blocks.append(Block(id: block.id, kind: block.kind,
                                frame: CGRect(x: 14, y: y, width: available, height: height), content: content))
            y += height + 7
        }
        let bottomInk = note.strokes.reduce(CGFloat.zero) { bottom, stroke in
            max(bottom, stroke.points.reduce(0) { max($0, $1.y) } + stroke.width / 2)
        } * inkScale(of: note, width: width)
        return (blocks, ceil(max(note.minimumHeight, max(y, bottomInk) + 9)))
    }

    private static func attributed(_ text: String, size: CGFloat = 13, color: CGColor = pigment,
                                   bold: Bool = false, italic: Bool = false, code: Bool = false) -> NSAttributedString {
        var font = CTFontCreateWithName((code ? "Menlo" : "Helvetica Neue") as CFString, size, nil)
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.boldTrait) }
        if italic { traits.insert(.italicTrait) }
        if !traits.isEmpty { font = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, traits, traits) ?? font }
        return NSAttributedString(string: text, attributes: [
            .init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): color
        ])
    }

    private static func markdown(_ source: String) -> NSAttributedString {
        guard let parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return attributed(source)
        }
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent
            result.append(attributed(String(parsed[run.range].characters), bold: intent?.contains(.stronglyEmphasized) == true,
                                     italic: intent?.contains(.emphasized) == true, code: intent?.contains(.code) == true))
        }
        return result
    }

    private static func textHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        let framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(), nil,
                                                                CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        return max(18, ceil(size.height) + 2)
    }

    private static func drawText(_ text: NSAttributedString, in rect: CGRect, context: CGContext) {
        guard text.length > 0, rect.width > 0, rect.height > 0 else { return }
        let setter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        let path = CGPath(rect: CGRect(origin: .zero, size: rect.size), transform: nil)
        let frame = CTFramesetterCreateFrame(setter, CFRange(), path, nil)
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        context.restoreGState()
    }

    /// Newly inserted images have immutable content-addressed file names.
    /// Cache their dimensions separately so layout never decodes a full raster.
    private final class Image {
        private static let metadata = NSCache<NSString, Image>()
        private static let rasters: NSCache<NSString, CGImage> = {
            let cache = NSCache<NSString, CGImage>()
            cache.totalCostLimit = 32 * 1024 * 1024
            return cache
        }()
        let path: String
        let size: CGSize

        private init(path: String, size: CGSize) { self.path = path; self.size = size }

        static func load(_ path: String) -> Image? {
            if let image = metadata.object(forKey: path as NSString) { return image }
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? CGFloat, width > 0,
                  let height = info[kCGImagePropertyPixelHeight] as? CGFloat, height > 0 else { return nil }
            let side = (5...8).contains(info[kCGImagePropertyOrientation] as? Int ?? 1)
            let image = Image(path: path, size: CGSize(width: side ? height : width, height: side ? width : height))
            metadata.setObject(image, forKey: path as NSString)
            return image
        }

        func raster(longEdge: CGFloat) -> CGImage? {
            let limit = min(4096, max(256, Int(ceil(longEdge * 3 / 256)) * 256))
            let key = "\(path)@\(limit)" as NSString
            if let raster = Self.rasters.object(forKey: key) { return raster }
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let raster = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: limit
                  ] as CFDictionary) else { return nil }
            Self.rasters.setObject(raster, forKey: key, cost: raster.bytesPerRow * raster.height)
            return raster
        }
    }
}
