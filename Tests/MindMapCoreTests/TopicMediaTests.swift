import XCTest
import Foundation
import CoreGraphics
import ImageIO
import MindMapCore
import MindMapCodec

/// Image dimensions are document state shared by layout, native dragging, and
/// standard archive output. These assertions have no timing or display-rate gate.
final class TopicMediaTests: XCTestCase {
    private func picture(width: Double = 240, height: Double = 120) -> Topic {
        var topic = Topic(title: "Picture")
        // Metadata/layout tests intentionally treat bytes as opaque. Archive
        // tests below use an actual generated PNG, not this placeholder payload.
        topic.image = Data([1, 2, 3])
        topic.extras["image"] = .object([
            "src": .string("xap:resources/original.png"),
            "width": .number(width), "height": .number(height),
            "custom-image-field": .object(["retained": .bool(true)])
        ])
        topic.extras["aexus"] = .object(["unrelated-extension": .string("keep")])
        return topic
    }

    private func imageFields(_ topic: Topic) -> [String: JSONValue] {
        if case .object(let fields) = topic.extras["image"] { return fields }
        return [:]
    }

    private func png() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 8, bitsPerComponent: 8,
                                              bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.15, green: 0.42, blue: 0.85, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 8))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testNativeImageDimensionsAndUnknownMetadataSurviveResize() throws {
        var topic = picture()
        var fields = imageFields(topic)
        fields["width"] = .string("240pt")
        fields["height"] = .string("120 px")
        topic.extras["image"] = .object(fields)
        XCTAssertEqual(try XCTUnwrap(topic.imageDisplaySize), CGSize(width: 240, height: 120))
        XCTAssertEqual(imageFields(topic)["width"], .string("240pt"), "Reading display metadata must not rewrite an imported value")
        topic.setImageDisplaySize(CGSize(width: 480, height: 240))
        XCTAssertEqual(try XCTUnwrap(topic.imageDisplaySize), CGSize(width: 480, height: 240))
        XCTAssertEqual(imageFields(topic)["src"], .string("xap:resources/original.png"))
        XCTAssertEqual(imageFields(topic)["custom-image-field"], .object(["retained": .bool(true)]))
        XCTAssertEqual(imageFields(topic)["width"], .number(480))
        XCTAssertEqual(imageFields(topic)["height"], .number(240))
    }

    func testIntrinsicAspectFillsMissingDimensionsWithoutReplacingExplicitSize() throws {
        var topic = picture()
        topic.setImageIntrinsicSize(CGSize(width: 600, height: 300))
        XCTAssertEqual(topic.imageIntrinsicSize, CGSize(width: 600, height: 300))
        XCTAssertEqual(topic.imageDisplaySize, CGSize(width: 240, height: 120))
        topic.resetImageDisplaySize()
        XCTAssertEqual(topic.imageDisplaySize, CGSize(width: 160, height: 80))
        var fields = imageFields(topic)
        fields["width"] = .number(300)
        topic.extras["image"] = .object(fields)
        XCTAssertEqual(topic.imageDisplaySize, CGSize(width: 300, height: 150))
        fields.removeValue(forKey: "width"); fields["height"] = .number(96)
        topic.extras["image"] = .object(fields)
        XCTAssertEqual(topic.imageDisplaySize, CGSize(width: 192, height: 96))
        guard case .object(let app) = topic.extras["aexus"] else { return XCTFail("Aexus extension lost") }
        XCTAssertEqual(app["unrelated-extension"], .string("keep"))
    }

    func testResizeAspectAndFiniteBoundsAreStable() throws {
        var topic = picture()
        topic.setImageDisplaySize(CGSize(width: 480, height: 120))
        let locked = try XCTUnwrap(topic.imageDisplaySize)
        XCTAssertEqual(locked.width / locked.height, 2, accuracy: 0.000001)
        XCTAssertEqual(locked.width, 432, accuracy: 0.000001)
        XCTAssertEqual(locked.height, 216, accuracy: 0.000001)
        topic.setImageDisplaySize(CGSize(width: 480, height: 120), preservingAspectRatio: false)
        XCTAssertEqual(topic.imageDisplaySize, CGSize(width: 480, height: 120))
        let before = topic
        for invalid in [CGSize(width: CGFloat.nan, height: 10), CGSize(width: CGFloat.infinity, height: 10),
                        CGSize(width: -1, height: 10), CGSize(width: 0, height: 10)] {
            topic.setImageDisplaySize(invalid)
            XCTAssertEqual(topic, before, "Invalid drag sizes must not mutate document metadata")
        }
        for proposed in [CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                         CGSize(width: CGFloat.leastNonzeroMagnitude, height: CGFloat.leastNonzeroMagnitude),
                         CGSize(width: 100_000, height: 50_000)] {
            let result = TopicMedia.constrainedImageSize(proposed)
            XCTAssertTrue(TopicMedia.isValidImageSize(result))
            XCTAssertLessThanOrEqual(max(result.width, result.height), TopicMedia.maximumImageLongEdge)
            XCTAssertGreaterThanOrEqual(max(result.width, result.height), TopicMedia.minimumImageLongEdge)
        }
        XCTAssertEqual(TopicMedia.constrainedImageSize(CGSize(width: CGFloat.nan, height: 10)), TopicMedia.defaultImageSize)
        topic.image = nil
        let noImage = topic
        topic.setImageDisplaySize(CGSize(width: 320, height: 160))
        XCTAssertNil(topic.imageDisplaySize)
        XCTAssertEqual(topic, noImage)
    }

    func testLayoutAndSharedMediaRectRespondToRealDisplayDimensions() throws {
        var topic = picture(width: 160, height: 80)
        let before = MindLayout.compute(Sheet(root: topic))
        let first = try XCTUnwrap(before.frames[topic.id])
        let firstImage = try XCTUnwrap(topic.imageDisplayRect(in: first.insetBy(dx: 8, dy: 8)))
        XCTAssertEqual(firstImage.size, CGSize(width: 160, height: 80))
        XCTAssertEqual(firstImage.midX, first.midX, accuracy: 0.000001)
        XCTAssertEqual(firstImage.minY, first.minY + 8, accuracy: 0.000001)
        topic.setImageDisplaySize(CGSize(width: 320, height: 160))
        let after = MindLayout.compute(Sheet(root: topic))
        let second = try XCTUnwrap(after.frames[topic.id])
        XCTAssertGreaterThanOrEqual(second.width - first.width, 159, "Layout must honor image width, not retain a fixed thumbnail reservation")
        XCTAssertGreaterThanOrEqual(second.height - first.height, 79, "Layout must reserve image height above the title")
        let secondImage = try XCTUnwrap(topic.imageDisplayRect(in: second.insetBy(dx: 8, dy: 8)))
        XCTAssertEqual(secondImage.size, CGSize(width: 320, height: 160))
        XCTAssertTrue(second.contains(secondImage))
        XCTAssertNil(topic.imageDisplayRect(in: CGRect(x: CGFloat.nan, y: 0, width: 320, height: 160)))
    }

    func testStandardXmindRoundTripRetainsResizedDimensionsAndImageAttributes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-media-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var topic = picture()
        let bytes = try png()
        topic.image = bytes
        var workbook = Workbook(sheets: [Sheet(root: topic)])
        workbook.resources["resources/original.png"] = bytes
        let initial = directory.appendingPathComponent("initial.xmind")
        try MindMapArchive.save(workbook, to: initial)
        var restored = try MindMapArchive.load(initial)
        XCTAssertEqual(restored.sheets[0].root.imageDisplaySize, CGSize(width: 240, height: 120))
        XCTAssertEqual(restored.sheets[0].root.image, bytes)
        restored.sheets[0].root.setImageDisplaySize(CGSize(width: 480, height: 240))
        let resized = directory.appendingPathComponent("resized.xmind")
        try MindMapArchive.save(restored, to: resized)
        let final = try MindMapArchive.load(resized).sheets[0].root
        XCTAssertEqual(final.imageDisplaySize, CGSize(width: 480, height: 240))
        XCTAssertEqual(final.image, bytes)
        XCTAssertEqual(imageFields(final)["src"], .string("xap:resources/original.png"))
        XCTAssertEqual(imageFields(final)["width"], .number(480))
        XCTAssertEqual(imageFields(final)["height"], .number(240))
        XCTAssertEqual(imageFields(final)["custom-image-field"], .object(["retained": .bool(true)]))
    }

    func testResetRemovesOnlyDisplayDimensions() {
        var topic = picture()
        topic.setImageIntrinsicSize(CGSize(width: 600, height: 300))
        topic.resetImageDisplaySize()
        XCTAssertNil(imageFields(topic)["width"])
        XCTAssertNil(imageFields(topic)["height"])
        XCTAssertEqual(imageFields(topic)["src"], .string("xap:resources/original.png"))
        XCTAssertEqual(imageFields(topic)["custom-image-field"], .object(["retained": .bool(true)]))
        XCTAssertEqual(topic.imageDisplaySize, CGSize(width: 160, height: 80))
        topic.setImageIntrinsicSize(nil)
        XCTAssertNil(topic.imageIntrinsicSize)
        XCTAssertEqual(topic.extras["aexus"], .object(["unrelated-extension": .string("keep")]))
    }
}
