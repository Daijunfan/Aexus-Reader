import AppKit
import ImageIO

/// Logical layout is independent of the bounded raster kept in memory.
/// ImageIO applies EXIF orientation to pixels; the logical source size follows the same axes.
enum EPUBImageDecoder {
    static func image(
        data: Data,
        maximumPixelDimension: Int = 4096,
        fitting boundingSize: CGSize? = nil,
        backingScale: CGFloat = 2
    ) -> NSImage? {
        let pixelLimit = max(1, min(4096, maximumPixelDimension))
        if let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
           width.isFinite, height.isFinite, width > 0, height > 0 {
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let swapsAxes = (5...8).contains(orientation)
            let original = CGSize(width: swapsAxes ? height : width, height: swapsAxes ? width : height)
            let displayed = fittedSize(original, in: boundingSize)
            let density = backingScale.isFinite ? min(3, max(0.25, backingScale)) : 2
            let requestedPixels = boundingSize == nil ? CGFloat(pixelLimit)
                : min(CGFloat(pixelLimit), ceil(max(displayed.width, displayed.height) * density))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, Int(requestedPixels)),
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let raster = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return bitmapImage(raster, logicalSize: displayed)
            }
        }
        // AppKit retains vector formats such as SVG/PDF without confusing points and pixels.
        guard let fallback = NSImage(data: data) else { return nil }
        fallback.size = fittedSize(fallback.size, in: boundingSize)
        fallback.cacheMode = .never
        return fallback
    }

    /// NSImage(cgImage:size:) may use a resolution-independent representation whose
    /// reported/snapshotted pixels follow the logical size. Retain the decoded bitmap
    /// explicitly so logical points never trigger an implicit full-resolution cache.
    static func bitmapImage(_ raster: CGImage, logicalSize: CGSize) -> NSImage {
        let representation = NSBitmapImageRep(cgImage: raster)
        representation.size = logicalSize
        let image = NSImage(size: logicalSize)
        image.cacheMode = .never
        image.addRepresentation(representation)
        return image
    }

    private static func fittedSize(_ original: CGSize, in bounds: CGSize?) -> CGSize {
        guard let bounds, original.width > 0, original.height > 0 else { return original }
        let width = bounds.width.isFinite ? max(1, bounds.width) : original.width
        let height = bounds.height.isFinite ? max(1, bounds.height) : original.height
        let ratio = min(1, width / original.width, height / original.height)
        return CGSize(width: original.width * ratio, height: original.height * ratio)
    }
}
