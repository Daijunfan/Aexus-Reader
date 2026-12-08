import XCTest
import Foundation
import CoreGraphics
import MindMapCore

/// Regression source only. The integration Manager executes this suite.
final class V10MediaTests: XCTestCase {
    func testAspectProjectionUsesTheActualCornerBeforeTheMaximumLimit() {
        let cases: [(original: CGSize, proposed: CGSize, expected: CGSize)] = [
            (CGSize(width: 240, height: 120), CGSize(width: 3000, height: 1200),
             CGSize(width: 2048, height: 1024)),
            (CGSize(width: 120, height: 240), CGSize(width: 1200, height: 3000),
             CGSize(width: 1024, height: 2048)),
            (CGSize(width: 160, height: 100), CGSize(width: 4096, height: 100),
             CGSize(width: 2048, height: 1280))
        ]
        for sample in cases {
            let result = TopicMedia.resizedImageSize(from: sample.original, to: sample.proposed)
            XCTAssertEqual(result.width, sample.expected.width, accuracy: 0.000001)
            XCTAssertEqual(result.height, sample.expected.height, accuracy: 0.000001)
        }
    }

    func testMovingTheHandleFartherOutwardDoesNotShrinkTheImage() {
        let original = CGSize(width: 100, height: 100)
        let samples: [(width: CGFloat, expected: CGFloat)] = [
            (2048, 1074), (4096, 2048), (8192, 2048)
        ]
        var previous = original.width
        for sample in samples {
            let result = TopicMedia.resizedImageSize(
                from: original, to: CGSize(width: sample.width, height: 100))
            XCTAssertGreaterThanOrEqual(result.width, previous)
            XCTAssertEqual(result.width, sample.expected, accuracy: 0.000001)
            XCTAssertEqual(result.height, result.width, accuracy: 0.000001)
            previous = result.width
        }
    }

    func testTinyCornerReachesTheMinimumOnTheOriginalAspectRatio() {
        let landscape = TopicMedia.resizedImageSize(
            from: CGSize(width: 160, height: 100), to: CGSize(width: 1, height: 1))
        XCTAssertEqual(landscape.width, 24, accuracy: 0.000001)
        XCTAssertEqual(landscape.height, 15, accuracy: 0.000001)

        let portrait = TopicMedia.resizedImageSize(
            from: CGSize(width: 100, height: 160), to: CGSize(width: 1, height: 1))
        XCTAssertEqual(portrait.width, 15, accuracy: 0.000001)
        XCTAssertEqual(portrait.height, 24, accuracy: 0.000001)
    }

    func testExtremeFiniteCornersRetainAspectAndFiniteBounds() {
        let originals = [
            CGSize(width: 160, height: 100),
            CGSize(width: 100, height: 160),
            CGSize(width: 100, height: 100)
        ]
        let maximum = CGFloat.greatestFiniteMagnitude
        let largeCorners = [
            CGSize(width: maximum, height: maximum),
            CGSize(width: maximum, height: 1),
            CGSize(width: 1, height: maximum)
        ]
        for original in originals {
            for corner in largeCorners {
                let result = TopicMedia.resizedImageSize(from: original, to: corner)
                XCTAssertTrue(TopicMedia.isValidImageSize(result))
                XCTAssertEqual(max(result.width, result.height),
                               TopicMedia.maximumImageLongEdge, accuracy: 0.000001)
                XCTAssertEqual(result.width / result.height,
                               original.width / original.height, accuracy: 0.000001)
            }
            let tiny = CGSize(width: CGFloat.leastNonzeroMagnitude,
                              height: CGFloat.leastNonzeroMagnitude)
            let result = TopicMedia.resizedImageSize(from: original, to: tiny)
            XCTAssertTrue(TopicMedia.isValidImageSize(result))
            XCTAssertEqual(max(result.width, result.height),
                           TopicMedia.minimumImageLongEdge, accuracy: 0.000001)
            XCTAssertEqual(result.width / result.height,
                           original.width / original.height, accuracy: 0.000001)
        }
    }

    func testInteriorProjectionAndUnlockedResizeKeepTheirExistingMeaning() {
        let original = CGSize(width: 240, height: 120)
        let locked = TopicMedia.resizedImageSize(
            from: original, to: CGSize(width: 480, height: 120))
        XCTAssertEqual(locked.width, 432, accuracy: 0.000001)
        XCTAssertEqual(locked.height, 216, accuracy: 0.000001)

        let unlocked = TopicMedia.resizedImageSize(
            from: original, to: CGSize(width: 5000, height: 1000),
            preservingAspectRatio: false)
        XCTAssertEqual(unlocked.width, 2048, accuracy: 0.000001)
        XCTAssertEqual(unlocked.height, 409.6, accuracy: 0.000001)

        let invalid = TopicMedia.resizedImageSize(
            from: original, to: CGSize(width: CGFloat.infinity, height: 1))
        XCTAssertEqual(invalid, original)
    }

    func testPreviewCommitsExactlyAndPreservesImageMetadata() throws {
        var topic = Topic(title: "Picture")
        topic.image = Data([1, 2, 3])
        topic.extras["image"] = .object([
            "src": .string("xap:resources/original.png"),
            "width": .string("160pt"),
            "height": .string("100 px"),
            "custom": .string("retain")
        ])
        topic.extras["aexus"] = .object(["custom": .bool(true)])
        topic.setImageIntrinsicSize(CGSize(width: 1600, height: 1000))
        let before = topic
        let preview = TopicMedia.resizedImageSize(
            from: try XCTUnwrap(topic.imageDisplaySize),
            to: CGSize(width: 4096, height: 100))
        XCTAssertEqual(topic, before, "A preview must not mutate document state")
        XCTAssertEqual(preview, CGSize(width: 2048, height: 1280))

        // Match the canvas mouse-up path: commit its finished preview directly.
        topic.setImageDisplaySize(preview, preservingAspectRatio: false)
        XCTAssertEqual(try XCTUnwrap(topic.imageDisplaySize), preview)
        XCTAssertEqual(topic.image, before.image)
        XCTAssertEqual(topic.imageIntrinsicSize, before.imageIntrinsicSize)
        XCTAssertEqual(topic.extras["aexus"], before.extras["aexus"])
        guard case .object(let fields) = topic.extras["image"] else {
            return XCTFail("Native image metadata was lost")
        }
        XCTAssertEqual(fields["src"], .string("xap:resources/original.png"))
        XCTAssertEqual(fields["custom"], .string("retain"))
        XCTAssertEqual(fields["width"], .number(2048))
        XCTAssertEqual(fields["height"], .number(1280))
    }
}
