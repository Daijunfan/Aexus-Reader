import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import XCTest
import MarginCore
import ReaderEngine

/// Geometry-only regressions use visible color regions, without Vision text recognition or a GUI.
final class V16OCRGeometryTests: XCTestCase {
    func testRotatedCropsRetainNativeCoordinatesAndUprightQuadrants() throws {
        try withDirectory { directory in
            let expected: [[Swatch]] = [
                [.blue, .yellow, .red, .green],
                [.red, .blue, .green, .yellow],
                [.green, .red, .yellow, .blue],
                [.yellow, .green, .blue, .red]
            ]
            let samplePoints = [
                CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.25),
                CGPoint(x: 0.25, y: 0.75), CGPoint(x: 0.75, y: 0.75)
            ]
            for origin in [CGPoint.zero, CGPoint(x: 40, y: 70)] {
                let media = CGRect(origin: origin, size: CGSize(width: 612, height: 792))
                for (index, rotation) in [0, 90, 180, 270].enumerated() {
                    try autoreleasepool {
                        let source = try writeFixture(in: directory, media: media, rotation: rotation)
                        // This is valid native page space even when 90/270 display height is only 612.
                        let nativeCrop = CGRect(x: media.minX + 100, y: media.minY + 700, width: 50, height: 20)
                        let cropped = try crop(source, in: directory, rect: CodableRect(nativeCrop))
                        let quarterTurn = rotation == 90 || rotation == 270
                        XCTAssertEqual(Double(cropped.width), quarterTurn ? 60 : 150, accuracy: 1)
                        XCTAssertEqual(Double(cropped.height), quarterTurn ? 150 : 60, accuracy: 1)
                        try assertColor(cropped, is: .blue)

                        let full = try crop(source, in: directory, rect: CodableRect(media), scale: 1.5)
                        for position in samplePoints.indices {
                            try assertColor(full, at: samplePoints[position], is: expected[index][position])
                        }
                    }
                }
            }
        }
    }

    func testNormalizedLassoUsesOriginalMediaOriginAcrossRotations() throws {
        try withDirectory { directory in
            let media = CGRect(x: 40, y: 70, width: 612, height: 792)
            let rect = CodableRect(x: 0.1, y: 0.8, width: 0.15, height: 0.1, isNormalized: true)
            // Keep the left half of the native crop. It rotates with the selected page content.
            let lasso = [
                CodablePoint(x: 0.1, y: 0.8), CodablePoint(x: 0.175, y: 0.8),
                CodablePoint(x: 0.175, y: 0.9), CodablePoint(x: 0.1, y: 0.9)
            ]
            let inside = [
                CGPoint(x: 0.25, y: 0.5), CGPoint(x: 0.5, y: 0.25),
                CGPoint(x: 0.75, y: 0.5), CGPoint(x: 0.5, y: 0.75)
            ]
            for (index, rotation) in [0, 90, 180, 270].enumerated() {
                let source = try writeFixture(in: directory, media: media, rotation: rotation)
                let image = try crop(source, in: directory, rect: rect, lasso: lasso)
                try assertColor(image, at: inside[index], is: .blue)
                let outside = CGPoint(x: 1 - inside[index].x, y: 1 - inside[index].y)
                try assertColor(image, at: outside, is: .white)
            }
        }
    }

    func testLongCropPreservesAspectRatioAtRasterLimit() throws {
        try withDirectory { directory in
            let media = CGRect(x: 0, y: 0, width: 240, height: 2400)
            for rotation in [0, 90] {
                try autoreleasepool {
                    let source = try writeFixture(in: directory, media: media, rotation: rotation)
                    let image = try crop(source, in: directory, rect: CodableRect(media))
                    let longEdge = max(image.width, image.height)
                    let shortEdge = min(image.width, image.height)
                    XCTAssertEqual(longEdge, 4096)
                    XCTAssertEqual(Double(shortEdge), Double(longEdge) * 0.1, accuracy: 1)
                    XCTAssertEqual(image.width > image.height, rotation == 90)
                }
            }
        }
    }

    func testExistingPDFAnnotationAppearanceSurvivesCrop() throws {
        try withDirectory { directory in
            for origin in [CGPoint.zero, CGPoint(x: 40, y: 70)] {
                let media = CGRect(origin: origin, size: CGSize(width: 612, height: 792))
                let rect = CGRect(x: media.minX + 100, y: media.minY + 700, width: 50, height: 20)
                for rotation in [0, 90, 180, 270] {
                    let source = try writeFixture(in: directory, media: media, rotation: rotation, annotated: true)
                    let image = try crop(source, in: directory, rect: CodableRect(rect))
                    // The original content here is blue; the saved annotation fills it magenta.
                    try assertColor(image, is: .magenta)
                }
            }
        }
    }

    func testSubPointCropIsNotReinterpretedAsNormalizedAndOutsideCropIsRejected() throws {
        try withDirectory { directory in
            let media = CGRect(x: 0, y: 0, width: 612, height: 792)
            let source = try writeFixture(in: directory, media: media, rotation: 0)
            let tiny = CodableRect(x: 0.25, y: 0.25, width: 0.5, height: 0.25, isNormalized: false)
            let image = try crop(source, in: directory, rect: tiny)
            XCTAssertEqual(image.width, 2)
            XCTAssertEqual(image.height, 1)
            try assertColor(image, is: .red)
            XCTAssertNil(VisionOCREngine.captureHighDPICrop(
                filePath: source.path, pageIndex: 0,
                cropRect: CodableRect(x: 700, y: 100, width: 50, height: 20),
                mediaDirectoryURL: directory
            ))
        }
    }

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v16-ocr-geometry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    private func writeFixture(in directory: URL, media: CGRect, rotation: Int, annotated: Bool = false) throws -> URL {
        // The CoreGraphics/PDFKit write round trip did not preserve this fixture's origin.
        // Keep its original coordinates and annotation appearance explicit on disk.
        func number(_ value: CGFloat) -> String { String(Double(value)) }
        func rectangle(_ value: CGRect) -> String {
            [value.minX, value.minY, value.maxX, value.maxY].map(number).joined(separator: " ")
        }
        let halfWidth = media.width / 2
        let halfHeight = media.height / 2
        let quadrants: [(Swatch, CGRect)] = [
            (.red, CGRect(x: media.minX, y: media.minY, width: halfWidth, height: halfHeight)),
            (.green, CGRect(x: media.midX, y: media.minY, width: halfWidth, height: halfHeight)),
            (.blue, CGRect(x: media.minX, y: media.midY, width: halfWidth, height: halfHeight)),
            (.yellow, CGRect(x: media.midX, y: media.midY, width: halfWidth, height: halfHeight))
        ]
        let content = quadrants.map { color, rect in
            let c = color.components
            return "\(number(c[0])) \(number(c[1])) \(number(c[2])) rg\n"
                + "\(number(rect.minX)) \(number(rect.minY)) \(number(rect.width)) \(number(rect.height)) re f\n"
        }.joined()
        let mediaBox = rectangle(media)
        let annotationRect = CGRect(x: media.minX + 90, y: media.minY + 690, width: 70, height: 40)
        let annotations = annotated ? "/Annots [5 0 R]" : ""
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [\(mediaBox)] /CropBox [\(mediaBox)] "
                + "/Rotate \(rotation) /Resources << >> /Contents 4 0 R \(annotations) >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream"
        ]
        if annotated {
            // A stored normal appearance avoids relying on PDFKit to synthesize one.
            let appearance = "q\n1 0 1 rg\n0 0 70 40 re f\nQ\n"
            objects.append(
                "<< /Type /Annot /Subtype /Square /Rect [\(rectangle(annotationRect))] "
                    + "/F 4 /C [1 0 1] /IC [1 0 1] /Border [0 0 0] /BS << /W 0 >> "
                    + "/AP << /N 6 0 R >> >>"
            )
            objects.append(
                "<< /Type /XObject /Subtype /Form /FormType 1 /BBox [0 0 70 40] "
                    + "/Matrix [1 0 0 1 0 0] /Resources << >> /Length \(appearance.utf8.count) >>\n"
                    + "stream\n\(appearance)endstream"
            )
        }

        var data = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(data.count)
            data.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xrefOffset = data.count
        let entries = offsets.map { offset in
            let digits = String(offset)
            return String(repeating: "0", count: 10 - digits.count) + digits + " 00000 n \n"
        }.joined()
        data.append(Data(
            ("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n\(entries)"
                + "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\n"
                + "startxref\n\(xrefOffset)\n%%EOF\n").utf8
        ))
        let url = directory.appendingPathComponent("quadrants-\(UUID().uuidString).pdf")
        try data.write(to: url, options: .atomic)

        let saved = try XCTUnwrap(PDFDocument(url: url))
        let savedPage = try XCTUnwrap(saved.page(at: 0))
        let rawPage = try XCTUnwrap(savedPage.pageRef)
        XCTAssertEqual(rawPage.getBoxRect(.mediaBox), media)
        XCTAssertEqual(savedPage.bounds(for: .mediaBox), media)
        XCTAssertEqual(savedPage.bounds(for: .cropBox), media)
        XCTAssertEqual(savedPage.rotation, rotation)
        XCTAssertEqual(savedPage.annotations.count, annotated ? 1 : 0)
        if annotated {
            let annotation = try XCTUnwrap(savedPage.annotations.first)
            XCTAssertEqual(annotation.bounds, annotationRect)
            XCTAssertTrue(annotation.hasAppearanceStream)
            XCTAssertTrue(annotation.shouldDisplay)
            XCTAssertTrue(savedPage.displaysAnnotations)
        }
        return url
    }

    private func crop(
        _ source: URL,
        in directory: URL,
        rect: CodableRect,
        lasso: [CodablePoint]? = nil,
        scale: CGFloat = 3
    ) throws -> CGImage {
        let path = try XCTUnwrap(VisionOCREngine.captureHighDPICrop(
            filePath: source.path, pageIndex: 0, cropRect: rect,
            lassoNormalizedPoints: lasso, scale: scale, mediaDirectoryURL: directory
        ), "Expected a crop of the requested native region.")
        let sourceImage = try XCTUnwrap(CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(sourceImage, 0, nil))
    }

    private func assertColor(
        _ image: CGImage,
        at topLeftPoint: CGPoint = CGPoint(x: 0.5, y: 0.5),
        is expected: Swatch,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let x = min(image.width - 1, max(0, Int(topLeftPoint.x * CGFloat(image.width))))
        let y = min(image.height - 1, max(0, Int(topLeftPoint.y * CGFloat(image.height))))
        let sample = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)), file: file, line: line)
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB), file: file, line: line)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ), file: file, line: line)
        context.interpolationQuality = .none
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixels = try XCTUnwrap(context.data, file: file, line: line).assumingMemoryBound(to: UInt8.self)
        for (index, component) in expected.components.enumerated() {
            XCTAssertEqual(Double(pixels[index]) / 255, Double(component), accuracy: 0.08, file: file, line: line)
        }
    }

    private enum Swatch {
        case red, green, blue, yellow, magenta, white

        var components: [CGFloat] {
            switch self {
            case .red: return [1, 0, 0]
            case .green: return [0, 1, 0]
            case .blue: return [0, 0, 1]
            case .yellow: return [1, 1, 0]
            case .magenta: return [1, 0, 1]
            case .white: return [1, 1, 1]
            }
        }

        var cgColor: CGColor {
            let c = components
            return CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1)
        }
    }
}
