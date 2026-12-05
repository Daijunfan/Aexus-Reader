import AppKit
import CoreGraphics
import PDFKit
import XCTest
@testable import MarginCore
@testable import ReaderEngine

@MainActor
final class V16InkPDFProjectionTests: XCTestCase {
    func testStoredWidthsFollowNativePDFProjectionAtHalfAndDoubleZoom() throws {
        let annotations = [
            PageAnnotation(
                studySetID: "projection", documentID: "pdf", pageIndex: 0, kind: .inkPen,
                points: [CodablePoint(x: 0.25, y: 0.5), CodablePoint(x: 0.75, y: 0.5)],
                rect: CodableRect(x: 0.25, y: 0.5, width: 0.5, height: 0.002, isNormalized: true),
                lineWidth: 2.6
            ),
            PageAnnotation(
                studySetID: "projection", documentID: "pdf", pageIndex: 0, kind: .highlighterStroke,
                points: [CodablePoint(x: 0.25, y: 0.5), CodablePoint(x: 0.75, y: 0.5)],
                rect: CodableRect(x: 0.25, y: 0.5, width: 0.5, height: 0.002, isNormalized: true),
                lineWidth: 14
            )
        ]
        let cases: [(zoom: CGFloat, expectedWidths: [CGFloat])] = [
            (0.5, [1.3, 7]),
            (2, [5.2, 28])
        ]

        for rotation in [0, 90, 180, 270] {
            try withPDFProjection(rotation: rotation) { fixture in
                for scenario in cases {
                    setZoom(scenario.zoom, on: fixture.pdfView)
                    XCTAssertEqual(fixture.pdfView.scaleFactor, scenario.zoom, accuracy: 0.000_001)
                    let scale = try observedScale(in: fixture.overlay, fixture: fixture)
                    XCTAssertEqual(scale, scenario.zoom, accuracy: 0.000_001,
                                   "Native PDF rotation and a nonzero crop origin must not change the scale.")

                    for (annotation, expectedWidth) in zip(annotations, scenario.expectedWidths) {
                        let projectedWidth = CGFloat(annotation.lineWidth) * scale
                        XCTAssertEqual(projectedWidth, expectedWidth, accuracy: 0.000_001,
                                       "Stored PDF page-point widths must follow the visible page magnification.")
                        assertNativeProjectedWidth(
                            pageWidth: CGFloat(annotation.lineWidth),
                            expectedViewWidth: projectedWidth,
                            overlay: fixture.overlay,
                            fixture: fixture
                        )
                    }
                }
            }
        }
    }

    func testObservedBasisIncludesOverlayBoundsScaleAndCoordinateReflection() throws {
        try withPDFProjection(rotation: 270) { fixture in
            setZoom(2, on: fixture.pdfView)

            for overlay in [fixture.overlay, fixture.flippedOverlay] {
                let originalOrigin = project(.zero, into: overlay, fixture: fixture)
                XCTAssertEqual(try observedScale(in: overlay, fixture: fixture), 2, accuracy: 0.000_001)

                // Moving a viewport's origin changes translation, not document stroke width.
                overlay.bounds = CGRect(x: 113, y: -79, width: overlay.frame.width, height: overlay.frame.height)
                let translatedOrigin = project(.zero, into: overlay, fixture: fixture)
                XCTAssertGreaterThan(
                    hypot(translatedOrigin.x - originalOrigin.x, translatedOrigin.y - originalOrigin.y),
                    10
                )
                XCTAssertEqual(try observedScale(in: overlay, fixture: fixture), 2, accuracy: 0.000_001)

                // A container can scale its local coordinates independently of PDFView.scaleFactor.
                // The drawing context uses these local units, so taking scaleFactor alone is incorrect.
                overlay.bounds = CGRect(
                    x: 113, y: -79,
                    width: overlay.frame.width / 2,
                    height: overlay.frame.height / 2
                )
                let scale = try observedScale(in: overlay, fixture: fixture)
                XCTAssertEqual(fixture.pdfView.scaleFactor, 2, accuracy: 0.000_001)
                XCTAssertEqual(scale, 1, accuracy: 0.000_001)
                assertNativeProjectedWidth(
                    pageWidth: 14, expectedViewWidth: 14 * scale,
                    overlay: overlay, fixture: fixture
                )
            }
            XCTAssertFalse(fixture.overlay.isFlipped)
            XCTAssertTrue(fixture.flippedOverlay.isFlipped)
        }
    }

    func testInvalidOrCollapsedPageProjectionsCannotProduceAStrokeScale() {
        let invalidValues: [CGFloat] = [.nan, .infinity, -.infinity]
        for invalid in invalidValues {
            let cases: [(origin: CGPoint, x: CGPoint, y: CGPoint)] = [
                (CGPoint(x: invalid, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)),
                (CGPoint(x: 0, y: invalid), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)),
                (.zero, CGPoint(x: invalid, y: 0), CGPoint(x: 0, y: 1)),
                (.zero, CGPoint(x: 1, y: invalid), CGPoint(x: 0, y: 1)),
                (.zero, CGPoint(x: 1, y: 0), CGPoint(x: invalid, y: 1)),
                (.zero, CGPoint(x: 1, y: 0), CGPoint(x: 0, y: invalid))
            ]
            for basis in cases {
                XCTAssertNil(ReaderCanvasCaptureGeometry.pageStrokeScale(
                    origin: basis.origin, xUnit: basis.x, yUnit: basis.y
                ))
            }
        }

        let huge = CGFloat.greatestFiniteMagnitude
        let collapsedOrOverflowing: [(origin: CGPoint, x: CGPoint, y: CGPoint)] = [
            (.zero, .zero, CGPoint(x: 0, y: 1)),
            (.zero, CGPoint(x: 1, y: 0), .zero),
            (CGPoint(x: 10, y: 20), CGPoint(x: 11, y: 22), CGPoint(x: 12, y: 24)),
            (.zero, CGPoint(x: huge, y: 0), CGPoint(x: 0, y: huge)),
            (CGPoint(x: -huge, y: 0), CGPoint(x: huge, y: 0), CGPoint(x: -huge, y: 1))
        ]
        for basis in collapsedOrOverflowing {
            XCTAssertNil(ReaderCanvasCaptureGeometry.pageStrokeScale(
                origin: basis.origin, xUnit: basis.x, yUnit: basis.y
            ), "A degenerate or nonfinite derived transform must not reach CGContext line-width APIs.")
        }
    }

    private struct Fixture {
        let pdfView: PDFView
        let page: PDFPage
        let overlay: NSView
        let flippedOverlay: NSView
    }

    private final class FlippedProjectionView: NSView {
        override var isFlipped: Bool { true }
    }

    private func withPDFProjection(rotation: Int, _ body: (Fixture) throws -> Void) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let document = try XCTUnwrap(PDFDocument(data: makePDFData(rotation: rotation)))
        let page = try XCTUnwrap(document.page(at: 0))
        let rawPage = try XCTUnwrap(page.pageRef)
        let media = CGRect(x: -37, y: 51, width: 240, height: 360)
        let crop = CGRect(x: -17, y: 71, width: 200, height: 320)
        XCTAssertEqual(rawPage.getBoxRect(.mediaBox), media)
        XCTAssertEqual(page.bounds(for: .mediaBox), media)
        XCTAssertEqual(page.bounds(for: .cropBox), crop)
        XCTAssertEqual(page.rotation, rotation)

        // This fixture is only instantiated when the Manager runs tests. It is never shown.
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 1024, height: 920))
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        let pdfView = PDFView(frame: CGRect(x: 83, y: 47, width: 800, height: 760))
        let overlayFrame = CGRect(x: 29, y: 31, width: 960, height: 840)
        let overlay = NSView(frame: overlayFrame)
        let flippedOverlay = FlippedProjectionView(frame: overlayFrame)
        host.addSubview(pdfView)
        host.addSubview(overlay)
        host.addSubview(flippedOverlay)
        defer {
            XCTAssertFalse(window.isVisible)
            XCTAssertFalse(window.isKeyWindow)
            XCTAssertFalse(window.isMainWindow)
            pdfView.document = nil
            window.contentView = nil
            window.close()
        }

        pdfView.displayMode = .singlePage
        pdfView.displayBox = .cropBox
        pdfView.displaysPageBreaks = false
        pdfView.autoScales = false
        pdfView.minScaleFactor = 0.1
        pdfView.maxScaleFactor = 8
        pdfView.document = document
        pdfView.go(to: page)
        host.layoutSubtreeIfNeeded()
        setZoom(1, on: pdfView)

        try body(Fixture(pdfView: pdfView, page: page, overlay: overlay, flippedOverlay: flippedOverlay))
    }

    private func setZoom(_ zoom: CGFloat, on pdfView: PDFView) {
        pdfView.scaleFactor = zoom
        pdfView.layoutSubtreeIfNeeded()
        pdfView.layoutDocumentView()
    }

    private func project(_ point: CGPoint, into overlay: NSView, fixture: Fixture) -> CGPoint {
        overlay.convert(fixture.pdfView.convert(point, from: fixture.page), from: fixture.pdfView)
    }

    private func observedScale(in overlay: NSView, fixture: Fixture) throws -> CGFloat {
        try XCTUnwrap(ReaderCanvasCaptureGeometry.pageStrokeScale(
            origin: project(.zero, into: overlay, fixture: fixture),
            xUnit: project(CGPoint(x: 1, y: 0), into: overlay, fixture: fixture),
            yUnit: project(CGPoint(x: 0, y: 1), into: overlay, fixture: fixture)
        ))
    }

    private func assertNativeProjectedWidth(
        pageWidth: CGFloat,
        expectedViewWidth: CGFloat,
        overlay: NSView,
        fixture: Fixture,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        // Independently project two endpoints a full pen/highlighter width apart on the real page.
        // This oracle uses PDFKit, not another copy of the production basis/determinant formula.
        let crop = fixture.page.bounds(for: .cropBox)
        let pagePoint = CGPoint(x: crop.midX, y: crop.midY)
        let start = project(pagePoint, into: overlay, fixture: fixture)
        let endpoints = [
            CGPoint(x: pagePoint.x + pageWidth, y: pagePoint.y),
            CGPoint(x: pagePoint.x, y: pagePoint.y + pageWidth)
        ]
        for endpoint in endpoints {
            let end = project(endpoint, into: overlay, fixture: fixture)
            XCTAssertEqual(
                hypot(end.x - start.x, end.y - start.y), expectedViewWidth,
                accuracy: 0.000_001, file: file, line: line
            )
        }
    }

    private func makePDFData(rotation: Int) -> Data {
        // Writing through CGContext/PDFKit can normalize nonzero page origins.
        // Explicit PDF objects keep both boxes and /Rotate intact for actual PDFKit conversion.
        let content = "q\n0.8 g\n-17 71 200 320 re f\nQ\n"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [-37 51 203 411] /CropBox [-17 71 183 391] "
                + "/Rotate \(rotation) /Resources << >> /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream"
        ]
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
        return data
    }
}
