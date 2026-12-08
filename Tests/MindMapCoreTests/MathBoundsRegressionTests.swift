import XCTest
import Foundation
import CoreGraphics
import CoreText
import MindMapCore

/// Compound math atoms can cross either side of their assigned baseline.
/// Test their actual ink and stroked rules against the public layout contract,
/// without font-specific pixel snapshots or larger padding tolerances.
final class MathBoundsRegressionTests: XCTestCase {
    private func assertBounds(
        _ bounds: CGRect, inside size: CGSize, context: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertFalse(bounds.isNull || bounds.isInfinite, context, file: file, line: line)
        XCTAssertTrue(bounds.minX.isFinite && bounds.minY.isFinite &&
                      bounds.maxX.isFinite && bounds.maxY.isFinite, context, file: file, line: line)
        let tolerance: CGFloat = 0.01
        XCTAssertGreaterThanOrEqual(bounds.minX, -tolerance, context, file: file, line: line)
        XCTAssertGreaterThanOrEqual(bounds.minY, -tolerance, context, file: file, line: line)
        XCTAssertLessThanOrEqual(bounds.maxX, size.width + tolerance, context, file: file, line: line)
        XCTAssertLessThanOrEqual(bounds.maxY, size.height + tolerance, context, file: file, line: line)
    }

    private func assertContained(
        _ source: String, fontSize: CGFloat,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let layout = MathTypesetter.layout(source, fontSize: fontSize)
        let context = "\(source) at \(fontSize) pt"
        XCTAssertFalse(layout.isEmpty, context, file: file, line: line)
        XCTAssertTrue(layout.unsupportedCommands.isEmpty, context, file: file, line: line)
        XCTAssertTrue(layout.size.width.isFinite && layout.size.height.isFinite &&
                      layout.baseline.isFinite, context, file: file, line: line)
        XCTAssertGreaterThan(layout.size.width, 0, context, file: file, line: line)
        XCTAssertGreaterThan(layout.size.height, 0, context, file: file, line: line)
        XCTAssertGreaterThanOrEqual(layout.baseline, 0, context, file: file, line: line)
        XCTAssertLessThanOrEqual(layout.baseline, layout.size.height, context, file: file, line: line)

        for glyph in layout.glyphs {
            XCTAssertTrue(glyph.position.x.isFinite && glyph.position.y.isFinite &&
                          glyph.fontSize.isFinite, context, file: file, line: line)
            let font = CTFontCreateWithName(glyph.fontName as CFString, glyph.fontSize, nil)
            let attributed = NSAttributedString(string: glyph.text, attributes: [
                NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font
            ])
            let shaped = CTLineCreateWithAttributedString(attributed)
            let ink = CTLineGetBoundsWithOptions(shaped, .useGlyphPathBounds)
            XCTAssertFalse(ink.isEmpty, context + " visible glyph " + glyph.text, file: file, line: line)
            let placed = CGRect(x: glyph.position.x + ink.minX,
                                y: glyph.position.y - ink.maxY,
                                width: ink.width, height: ink.height)
            assertBounds(placed, inside: layout.size, context: context + " glyph " + glyph.text,
                         file: file, line: line)
        }
        for rule in layout.rules {
            XCTAssertTrue(rule.start.x.isFinite && rule.start.y.isFinite &&
                          rule.end.x.isFinite && rule.end.y.isFinite, context, file: file, line: line)
            XCTAssertTrue(rule.width.isFinite && rule.width > 0, context, file: file, line: line)
            let stroke = CGMutablePath()
            stroke.move(to: rule.start)
            stroke.addLine(to: rule.end)
            let outline = stroke.copy(strokingWithWidth: rule.width, lineCap: .round,
                                      lineJoin: .round, miterLimit: 2)
            assertBounds(outline.boundingBoxOfPath, inside: layout.size,
                         context: context + " rule", file: file, line: line)
        }
        let path = MathTypesetter.path(layout)
        XCTAssertFalse(path.isEmpty, context, file: file, line: line)
        assertBounds(path.boundingBoxOfPath, inside: layout.size,
                     context: context + " vector path", file: file, line: line)
    }

    func testIndexedRadicalIncludesDegreeDescendersAndTallDegree() {
        let examples = [
            #"\sqrt[g]{}"#,
            #"\sqrt[y_j]{}"#,
            #"\sqrt[\frac{g_j}{p^q}]{}"#,
            #"\sqrt[123456789012345678901234567890g]{x}"#
        ]
        for source in examples {
            for size: CGFloat in [12, 72, 144, 256] {
                assertContained(source, fontSize: size)
            }
        }
    }

    func testSuperscriptIncludesInkBelowTheBaseBaseline() {
        let examples = [
            #"{}^{\frac{x}{\frac{y}{\frac{g}{p}}}}"#,
            #"x^{\frac{a}{\frac{b}{\frac{g}{p}}}}"#,
            #"{}^{\sqrt[\frac{g_j}{p^q}]{} }"#
        ]
        for source in examples {
            for size: CGFloat in [12, 72, 144, 256] {
                assertContained(source, fontSize: size)
            }
        }
    }

    func testSubscriptIncludesInkAboveTheBaseBaseline() {
        let examples = [
            #"{}_{\frac{\frac{\frac{g}{p}}{a}}{b}}"#,
            #"x_{\frac{\frac{\frac{g}{p}}{a}}{b}}"#,
            #"x_{\frac{\frac{g}{p}}{a}}^{\frac{b}{\frac{g}{p}}}"#
        ]
        for source in examples {
            for size: CGFloat in [12, 72, 144, 256] {
                assertContained(source, fontSize: size)
            }
        }
    }
}
