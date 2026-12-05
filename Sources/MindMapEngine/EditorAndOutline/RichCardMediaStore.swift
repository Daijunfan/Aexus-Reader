import AppKit
import MarginCore

/// Media revisions are immutable so undo snapshots keep valid image paths.
enum RichCardMediaStore {
    private enum MediaError: LocalizedError {
        case noClipboardImage
        case imageEncodingFailed
        case drawingRenderingFailed

        var errorDescription: String? {
            switch self {
            case .noClipboardImage: return "剪贴板中未检测到图片"
            case .imageEncodingFailed: return "无法将图片保存为 PNG"
            case .drawingRenderingFailed: return "无法保存手写批注"
            }
        }
    }

    static func copyImage(from sourceURL: URL, mediaDirectoryURL: URL) throws -> String {
        let ext = sourceURL.pathExtension.isEmpty ? "png" : sourceURL.pathExtension
        let destination = mediaDirectoryURL.appendingPathComponent("comment_img_\(UUID().uuidString).\(ext)")
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return destination.path
    }

    static func pasteImage(mediaDirectoryURL: URL) throws -> String {
        guard let image = NSImage(pasteboard: NSPasteboard.general) else {
            throw MediaError.noClipboardImage
        }
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw MediaError.imageEncodingFailed
        }
        return try writePNG(png, prefix: "paste", mediaDirectoryURL: mediaDirectoryURL)
    }

    static func renderDrawing(
        strokes: [[CodablePoint]],
        strokeColor: MarginRGBA,
        mediaDirectoryURL: URL
    ) throws -> String? {
        // Clearing a drawing drops the current reference, not media held by undo.
        guard !strokes.isEmpty else { return nil }

        var maxX: CGFloat = 0
        for stroke in strokes {
            for point in stroke {
                guard point.x.isFinite, point.y.isFinite else {
                    throw MediaError.drawingRenderingFailed
                }
                maxX = max(maxX, CGFloat(point.x))
            }
        }
        let logicalWidth = max(260, ceil(maxX + 12))
        let logicalHeight: CGFloat = 124
        guard let width = Int(exactly: logicalWidth * 2),
              let height = Int(exactly: logicalHeight * 2),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw MediaError.drawingRenderingFailed
        }

        context.scaleBy(x: 2, y: 2)
        context.setStrokeColor(strokeColor.cgColor)
        context.setLineWidth(2.2)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        for stroke in strokes where stroke.count >= 2 {
            let points = stroke.map { CGPoint(x: $0.x, y: Double(logicalHeight) - $0.y) }
            context.move(to: points[0])
            if points.count == 2 {
                context.addLine(to: points[1])
            } else {
                for index in 1..<(points.count - 1) {
                    let midpoint = CGPoint(
                        x: (points[index].x + points[index + 1].x) * 0.5,
                        y: (points[index].y + points[index + 1].y) * 0.5
                    )
                    context.addQuadCurve(to: midpoint, control: points[index])
                }
                if let last = points.last { context.addLine(to: last) }
            }
            context.strokePath()
        }

        guard let image = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw MediaError.drawingRenderingFailed
        }
        return try writePNG(png, prefix: "sketch", mediaDirectoryURL: mediaDirectoryURL)
    }

    private static func writePNG(_ data: Data, prefix: String, mediaDirectoryURL: URL) throws -> String {
        let destination = mediaDirectoryURL.appendingPathComponent("\(prefix)_\(UUID().uuidString).png")
        try data.write(to: destination, options: .atomic)
        return destination.path
    }
}
