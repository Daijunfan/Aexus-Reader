import Foundation
import CoreGraphics

/// Shared image geometry. No image bytes are decoded here: callers record the
/// intrinsic dimensions once when importing or inserting an image. Native mind-map
/// image.width/image.height remain the source of explicit display dimensions.
public enum TopicMedia {
    public static let defaultImageSize = CGSize(width: 160, height: 100)
    public static let defaultImageLimit = CGSize(width: 160, height: 120)
    public static let minimumImageLongEdge: CGFloat = 24
    public static let maximumImageLongEdge: CGFloat = 2048
    public static let imageSpacing: CGFloat = 8
    public static let minimumSideImageWidth: CGFloat = 36
    public static let minimumSideImageTitleWidth: CGFloat = 72

    /// Caps horizontal side-image (`left`/`right`) width inside a `fixedWidth`
    /// topic to at most `max(36, floor(availableContentWidth * 0.40))` while
    /// preserving aspect ratio and guaranteeing readable title space (`>= 72pt`).
    public static func effectiveSideImageSize(for size: CGSize, availableContentWidth: CGFloat) -> CGSize {
        guard isValidImageSize(size), availableContentWidth.isFinite, availableContentWidth > 0 else {
            return size
        }
        let ratioCap = max(minimumSideImageWidth, floor(availableContentWidth * 0.40))
        let titleReserveCap = max(minimumSideImageWidth, availableContentWidth - minimumSideImageTitleWidth - imageSpacing)
        let maxWidth = min(size.width, min(ratioCap, titleReserveCap))
        guard maxWidth < size.width else { return size }
        let scale = maxWidth / size.width
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    public static func isValidImageSize(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    /// Bounds the long edge while retaining the requested aspect ratio. Invalid
    /// or numerically degenerate dimensions cannot propagate into layout frames.
    public static func constrainedImageSize(_ size: CGSize) -> CGSize {
        guard isValidImageSize(size) else { return defaultImageSize }
        let ratio = size.width / size.height
        guard ratio.isFinite, ratio > 0 else { return defaultImageSize }
        let long = min(maximumImageLongEdge, max(minimumImageLongEdge, max(size.width, size.height)))
        let result = ratio >= 1 ? CGSize(width: long, height: long / ratio)
                                : CGSize(width: long * ratio, height: long)
        return isValidImageSize(result) ? result : defaultImageSize
    }

    /// Projects a dragged corner onto the starting aspect ratio. Pass the size
    /// captured at mouseDown on every preview; do not repeatedly compound the
    /// previously previewed size. Holding a modifier may opt out of aspect lock.
    public static func resizedImageSize(from original: CGSize, to proposed: CGSize,
                                        preservingAspectRatio: Bool = true) -> CGSize {
        let start = constrainedImageSize(original)
        guard isValidImageSize(proposed) else { return start }
        guard preservingAspectRatio else { return constrainedImageSize(proposed) }
        // Project the actual corner onto the original aspect ratio before clamping.
        // Scaling the proposal first can shrink an image while its handle is
        // dragged farther outward beyond the size limit.
        let originalLongEdge = max(start.width, start.height)
        let unitWidth = start.width / originalLongEdge
        let unitHeight = start.height / originalLongEdge
        let denominator = unitWidth * unitWidth + unitHeight * unitHeight
        // Both contributions are nonnegative, so saturating each at the final
        // upper bound preserves the clamped sum. The normalized weights are at
        // most one, keeping even greatestFiniteMagnitude proposals finite.
        let projectedLongEdge = min(maximumImageLongEdge, proposed.width * (unitWidth / denominator))
            + min(maximumImageLongEdge, proposed.height * (unitHeight / denominator))
        let longEdge = min(maximumImageLongEdge, max(minimumImageLongEdge, projectedLongEdge))
        return CGSize(width: longEdge * unitWidth, height: longEdge * unitHeight)
    }

    fileprivate static func object(_ value: JSONValue?) -> [String: JSONValue] {
        if case .object(let object) = value { return object }
        return [:]
    }

    fileprivate static func dimension(_ value: JSONValue?) -> CGFloat? {
        let number: Double?
        switch value {
        case .number(let value): number = value
        case .string(let value):
            var text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if text.hasSuffix("px") || text.hasSuffix("pt") { text = String(text.dropLast(2)).trimmingCharacters(in: .whitespaces) }
            number = Double(text)
        default: number = nil
        }
        guard let number, number.isFinite, number > 0 else { return nil }
        return CGFloat(number)
    }

    fileprivate static func size(_ value: JSONValue?) -> CGSize? {
        let raw = object(value)
        guard let width = dimension(raw["width"]), let height = dimension(raw["height"]) else { return nil }
        return CGSize(width: width, height: height)
    }
}

public extension Topic {
    /// Original pixel ratio cached by import/insertion; it is not a layout-time
    /// decoder or an additional stored Codable property.
    var imageIntrinsicSize: CGSize? {
        TopicMedia.size(TopicMedia.object(extras["aexus"])["imageIntrinsicSize"])
    }

    /// Display dimensions in logical points. Both native dimensions are honored;
    /// a single native dimension can be completed from cached intrinsic metadata.
    /// Invalid native values stay untouched in extras until an intentional edit.
    var imageDisplaySize: CGSize? {
        guard image != nil else { return nil }
        let raw = TopicMedia.object(extras["image"])
        let width = TopicMedia.dimension(raw["width"])
        let height = TopicMedia.dimension(raw["height"])
        if let width, let height { return TopicMedia.constrainedImageSize(CGSize(width: width, height: height)) }
        if let intrinsic = imageIntrinsicSize {
            let ratio = intrinsic.width / intrinsic.height
            if ratio.isFinite, ratio > 0 {
                if let width { return TopicMedia.constrainedImageSize(CGSize(width: width, height: width / ratio)) }
                if let height { return TopicMedia.constrainedImageSize(CGSize(width: height * ratio, height: height)) }
                let scale = min(1, TopicMedia.defaultImageLimit.width / intrinsic.width,
                                TopicMedia.defaultImageLimit.height / intrinsic.height)
                return TopicMedia.constrainedImageSize(CGSize(width: intrinsic.width * scale, height: intrinsic.height * scale))
            }
        }
        if let width { return TopicMedia.constrainedImageSize(CGSize(width: width, height: width * 0.625)) }
        if let height { return TopicMedia.constrainedImageSize(CGSize(width: height * 1.6, height: height)) }
        return TopicMedia.defaultImageSize
    }

    /// Normalized image placement (`top`, `bottom`, `left`, `right`).
    var resolvedImagePlacement: String {
        switch imagePlacement?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "bottom": "bottom"
        case "left": "left"
        case "right": "right"
        default: "top"
        }
    }

    /// Media rect inside content bounds, honoring `imagePlacement` (`top`/`bottom`/`left`/`right`).
    /// Shared by canvas and vector/raster exporters.
    func imageDisplayRect(in contentBounds: CGRect) -> CGRect? {
        guard let size = imageDisplaySize, contentBounds.minX.isFinite, contentBounds.minY.isFinite,
              contentBounds.width.isFinite, contentBounds.height.isFinite,
              contentBounds.width > 0, contentBounds.height > 0 else { return nil }
        var targetSize = size
        if (resolvedImagePlacement == "left" || resolvedImagePlacement == "right"),
           let fixedWidth = style.fixedWidth, fixedWidth.isFinite, fixedWidth > 0 {
            targetSize = TopicMedia.effectiveSideImageSize(for: size, availableContentWidth: contentBounds.width)
        }
        let scale = min(1, contentBounds.width / targetSize.width, contentBounds.height / targetSize.height)
        let fitted = CGSize(width: targetSize.width * scale, height: targetSize.height * scale)
        switch resolvedImagePlacement {
        case "bottom":
            return CGRect(x: contentBounds.midX - fitted.width / 2, y: contentBounds.maxY - fitted.height,
                          width: fitted.width, height: fitted.height)
        case "left":
            return CGRect(x: contentBounds.minX, y: contentBounds.midY - fitted.height / 2,
                          width: fitted.width, height: fitted.height)
        case "right":
            return CGRect(x: contentBounds.maxX - fitted.width, y: contentBounds.midY - fitted.height / 2,
                          width: fitted.width, height: fitted.height)
        default:
            return CGRect(x: contentBounds.midX - fitted.width / 2, y: contentBounds.minY,
                          width: fitted.width, height: fitted.height)
        }
    }

    /// Remaining text/accessory rect inside `contentBounds` after reserving space
    /// for the image according to `resolvedImagePlacement` (`top`/`bottom`/`left`/`right`).
    /// Guaranteed disjoint from `imageDisplayRect(in: contentBounds)`.
    func contentTextRect(in contentBounds: CGRect) -> CGRect {
        imageAndContentRects(in: contentBounds).content
    }

    /// Computes both the image rect and the disjoint content/text rect inside `contentBounds`
    /// for all four placements (`top`, `bottom`, `left`, `right`).
    func imageAndContentRects(in contentBounds: CGRect) -> (image: CGRect?, content: CGRect) {
        guard let imageRect = imageDisplayRect(in: contentBounds) else {
            return (nil, contentBounds)
        }
        let spacing = TopicMedia.imageSpacing
        let content: CGRect
        switch resolvedImagePlacement {
        case "bottom":
            let maxY = max(contentBounds.minY, imageRect.minY - spacing)
            content = CGRect(x: contentBounds.minX, y: contentBounds.minY,
                             width: contentBounds.width, height: max(0, maxY - contentBounds.minY))
        case "left":
            let minX = min(contentBounds.maxX, imageRect.maxX + spacing)
            content = CGRect(x: minX, y: contentBounds.minY,
                             width: max(0, contentBounds.maxX - minX), height: contentBounds.height)
        case "right":
            let maxX = max(contentBounds.minX, imageRect.minX - spacing)
            content = CGRect(x: contentBounds.minX, y: contentBounds.minY,
                             width: max(0, maxX - contentBounds.minX), height: contentBounds.height)
        default:
            let minY = min(contentBounds.maxY, imageRect.maxY + spacing)
            content = CGRect(x: contentBounds.minX, y: minY,
                             width: contentBounds.width, height: max(0, contentBounds.maxY - minY))
        }
        return (imageRect, content)
    }

    /// Call once after image metadata is read. This does not overwrite imported
    /// native display dimensions and it preserves unrelated Aexus extensions.
    mutating func setImageIntrinsicSize(_ size: CGSize?) {
        var app = TopicMedia.object(extras["aexus"])
        if let size, TopicMedia.isValidImageSize(size) {
            app["imageIntrinsicSize"] = .object(["width": .number(Double(size.width)), "height": .number(Double(size.height))])
        } else { app.removeValue(forKey: "imageIntrinsicSize") }
        extras["aexus"] = app.isEmpty ? nil : .object(app)
    }

    /// A real document edit: width/height are written to standard mind-map image
    /// metadata, so history, clipboard, native archives, and exports see one size.
    /// Preview through TopicMedia.resizedImageSize; commit once on mouseUp.
    mutating func setImageDisplaySize(_ size: CGSize, preservingAspectRatio: Bool = true) {
        guard let current = imageDisplaySize, TopicMedia.isValidImageSize(size) else { return }
        let result = TopicMedia.resizedImageSize(from: current, to: size, preservingAspectRatio: preservingAspectRatio)
        var raw = TopicMedia.object(extras["image"])
        raw["width"] = .number(Double(result.width))
        raw["height"] = .number(Double(result.height))
        extras["image"] = .object(raw)
    }

    /// Used when removing/replacing an image to discard only its size metadata;
    /// source references and unrelated unknown image attributes remain intact.
    mutating func resetImageDisplaySize() {
        var raw = TopicMedia.object(extras["image"])
        raw.removeValue(forKey: "width"); raw.removeValue(forKey: "height")
        extras["image"] = raw.isEmpty ? nil : .object(raw)
    }
}
