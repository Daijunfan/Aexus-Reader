import AppKit

/// A conservative cache weight for retained encoded data plus decoded pixels.
/// NSCache's cost limit is advisory; this makes that advice meaningful for a
/// highly compressed photograph instead of treating its PNG/JPEG size as RAM.
@MainActor enum CanvasImageCache {
    static func cost(of image: NSImage, encodedBytes: Int) -> Int {
        var decoded = 0
        for representation in image.representations {
            let width = representation.pixelsWide, height = representation.pixelsHigh
            guard width > 0, height > 0 else { continue }
            let rgba = product(product(width, height), 4)
            let raster = (representation as? NSBitmapImageRep).map {
                product(max(0, $0.bytesPerRow), height)
            } ?? 0
            decoded = sum(decoded, max(rgba, raster))
        }
        return max(1, sum(max(0, encodedBytes), decoded))
    }

    private static func product(_ lhs: Int, _ rhs: Int) -> Int {
        let result = lhs.multipliedReportingOverflow(by: rhs)
        return result.overflow ? Int.max : result.partialValue
    }

    private static func sum(_ lhs: Int, _ rhs: Int) -> Int {
        let result = lhs.addingReportingOverflow(rhs)
        return result.overflow ? Int.max : result.partialValue
    }
}
