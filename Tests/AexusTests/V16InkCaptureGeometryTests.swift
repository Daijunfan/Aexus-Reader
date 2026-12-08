import CoreGraphics
import XCTest
@testable import ReaderEngine

final class V16InkCaptureGeometryTests: XCTestCase {
    func testLargeCapturesKeepAspectRatioWithinPixelBudget() throws {
        let cases: [(size: CGSize, width: Int, height: Int)] = [
            (CGSize(width: 2000, height: 1000), 4096, 2048),
            (CGSize(width: 1000, height: 2000), 2048, 4096)
        ]

        for fixture in cases {
            let dimensions = try XCTUnwrap(
                ReaderCanvasCaptureGeometry.pixelDimensions(
                    for: CGRect(origin: .zero, size: fixture.size)
                )
            )
            XCTAssertEqual(dimensions.width, fixture.width)
            XCTAssertEqual(dimensions.height, fixture.height)
            XCTAssertEqual(
                CGFloat(dimensions.width) / CGFloat(dimensions.height),
                fixture.size.width / fixture.size.height,
                accuracy: 0.000001
            )
        }
    }

    func testSmallCaptureUsesRequestedDensityWithoutFillingTheBudget() throws {
        let dimensions = try XCTUnwrap(
            ReaderCanvasCaptureGeometry.pixelDimensions(
                for: CGRect(x: 0, y: 0, width: 80, height: 60),
                preferredScale: 2,
                maximumDimension: 1024
            )
        )
        XCTAssertEqual(dimensions.width, 160)
        XCTAssertEqual(dimensions.height, 120)
    }

    func testVeryThinCapturesKeepAOnePixelMinorAxis() throws {
        let cases: [(size: CGSize, width: Int, height: Int)] = [
            (CGSize(width: 100_000, height: 1), 4096, 1),
            (CGSize(width: 1, height: 100_000), 1, 4096)
        ]

        for fixture in cases {
            let dimensions = try XCTUnwrap(
                ReaderCanvasCaptureGeometry.pixelDimensions(
                    for: CGRect(origin: .zero, size: fixture.size)
                )
            )
            // A minimum of 16 pixels would stretch the narrow axis after downsampling.
            XCTAssertEqual(dimensions.width, fixture.width)
            XCTAssertEqual(dimensions.height, fixture.height)
        }
    }

    func testPixelPointsUseTheActualClippedCropAndBottomLeftOrigin() throws {
        let clippedCrop = CGRect(x: 40, y: 30, width: 120, height: 60)
        let cases: [(text: CGPoint, pixel: CGPoint)] = [
            (CGPoint(x: 40, y: 30), CGPoint(x: 0, y: 120)),
            (CGPoint(x: 160, y: 90), CGPoint(x: 240, y: 0)),
            (CGPoint(x: 100, y: 60), CGPoint(x: 120, y: 60))
        ]

        for fixture in cases {
            let pixel = try XCTUnwrap(
                ReaderCanvasCaptureGeometry.pixelPoint(
                    for: fixture.text,
                    in: clippedCrop,
                    pixelWidth: 240,
                    pixelHeight: 120
                )
            )
            XCTAssertEqual(pixel.x, fixture.pixel.x, accuracy: 0.000001)
            XCTAssertEqual(pixel.y, fixture.pixel.y, accuracy: 0.000001)
        }
    }

    func testLassoVerticesOutsideTheCropRemainOutsideForClipping() throws {
        let clippedCrop = CGRect(x: 40, y: 30, width: 120, height: 60)
        let cases: [(text: CGPoint, pixel: CGPoint)] = [
            (CGPoint(x: 10, y: 10), CGPoint(x: -60, y: 160)),
            (CGPoint(x: 190, y: 110), CGPoint(x: 300, y: -40))
        ]

        for fixture in cases {
            let pixel = try XCTUnwrap(
                ReaderCanvasCaptureGeometry.pixelPoint(
                    for: fixture.text,
                    in: clippedCrop,
                    pixelWidth: 240,
                    pixelHeight: 120
                )
            )
            // Clamping these vertices changes the polygon instead of clipping it.
            XCTAssertEqual(pixel.x, fixture.pixel.x, accuracy: 0.000001)
            XCTAssertEqual(pixel.y, fixture.pixel.y, accuracy: 0.000001)
        }
    }

    func testPixelDimensionsRejectInvalidSizeScaleAndBudget() {
        let invalidCrops: [CGRect] = [
            .zero,
            CGRect(x: 0, y: 0, width: 0, height: 40),
            CGRect(x: 0, y: 0, width: 40, height: 0),
            CGRect(x: 0, y: 0, width: CGFloat.nan, height: 40),
            CGRect(x: 0, y: 0, width: 40, height: CGFloat.infinity)
        ]
        for crop in invalidCrops {
            XCTAssertNil(ReaderCanvasCaptureGeometry.pixelDimensions(for: crop))
        }

        let validCrop = CGRect(x: 0, y: 0, width: 80, height: 60)
        let invalidScales: [CGFloat] = [0, -1, .nan, .infinity]
        for scale in invalidScales {
            XCTAssertNil(
                ReaderCanvasCaptureGeometry.pixelDimensions(
                    for: validCrop,
                    preferredScale: scale
                )
            )
        }
        for maximumDimension in [0, -1] {
            XCTAssertNil(
                ReaderCanvasCaptureGeometry.pixelDimensions(
                    for: validCrop,
                    maximumDimension: maximumDimension
                )
            )
        }
    }

    func testPixelPointsRejectInvalidCoordinatesCropAndBitmapDimensions() {
        let validCrop = CGRect(x: 40, y: 30, width: 120, height: 60)
        let invalidPoints = [
            CGPoint(x: CGFloat.nan, y: 30),
            CGPoint(x: 40, y: CGFloat.infinity)
        ]
        for point in invalidPoints {
            XCTAssertNil(
                ReaderCanvasCaptureGeometry.pixelPoint(
                    for: point, in: validCrop, pixelWidth: 240, pixelHeight: 120
                )
            )
        }

        let invalidCrops: [CGRect] = [
            .zero,
            CGRect(x: 40, y: 30, width: 0, height: 60),
            CGRect(x: 40, y: 30, width: 120, height: 0),
            CGRect(x: CGFloat.infinity, y: 30, width: 120, height: 60),
            CGRect(x: 40, y: CGFloat.nan, width: 120, height: 60),
            CGRect(x: 40, y: 30, width: CGFloat.nan, height: 60),
            CGRect(x: 40, y: 30, width: 120, height: CGFloat.infinity)
        ]
        for crop in invalidCrops {
            XCTAssertNil(
                ReaderCanvasCaptureGeometry.pixelPoint(
                    for: CGPoint(x: 100, y: 60),
                    in: crop, pixelWidth: 240, pixelHeight: 120
                )
            )
        }

        for invalidDimension in [0, -1] {
            XCTAssertNil(
                ReaderCanvasCaptureGeometry.pixelPoint(
                    for: CGPoint(x: 100, y: 60), in: validCrop,
                    pixelWidth: invalidDimension, pixelHeight: 120
                )
            )
            XCTAssertNil(
                ReaderCanvasCaptureGeometry.pixelPoint(
                    for: CGPoint(x: 100, y: 60), in: validCrop,
                    pixelWidth: 240, pixelHeight: invalidDimension
                )
            )
        }
    }
}
