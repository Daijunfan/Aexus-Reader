import XCTest
import Foundation
import CoreGraphics
import MindMapCore

/// Semantic and vector-geometry regressions; no snapshots, font-file assumptions,
/// wall-clock assertions, AppKit windows or main-actor test discovery are involved.
final class MathTypesetterTests: XCTestCase {
    @discardableResult
    private func assertFiniteGeometry(
        _ layout: MathLayout,
        visible: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> CGPath {
        XCTAssertTrue(layout.size.width.isFinite, file: file, line: line)
        XCTAssertTrue(layout.size.height.isFinite, file: file, line: line)
        XCTAssertTrue(layout.baseline.isFinite, file: file, line: line)
        XCTAssertGreaterThanOrEqual(layout.size.width, 0, file: file, line: line)
        XCTAssertGreaterThanOrEqual(layout.size.height, 0, file: file, line: line)
        XCTAssertGreaterThanOrEqual(layout.baseline, 0, file: file, line: line)
        XCTAssertLessThanOrEqual(layout.baseline, layout.size.height, file: file, line: line)
        for glyph in layout.glyphs {
            XCTAssertTrue(glyph.position.x.isFinite && glyph.position.y.isFinite, file: file, line: line)
            XCTAssertTrue(glyph.fontSize.isFinite, file: file, line: line)
            XCTAssertGreaterThan(glyph.fontSize, 0, file: file, line: line)
            XCTAssertFalse(glyph.fontName.isEmpty, file: file, line: line)
        }
        for rule in layout.rules {
            XCTAssertTrue(rule.start.x.isFinite && rule.start.y.isFinite, file: file, line: line)
            XCTAssertTrue(rule.end.x.isFinite && rule.end.y.isFinite, file: file, line: line)
            XCTAssertTrue(rule.width.isFinite, file: file, line: line)
            XCTAssertGreaterThan(rule.width, 0, file: file, line: line)
        }
        let path = MathTypesetter.path(layout)
        if visible {
            XCTAssertFalse(layout.isEmpty, file: file, line: line)
            XCTAssertFalse(path.isEmpty, "A visible equation must have real vector outlines", file: file, line: line)
            let bounds = path.boundingBoxOfPath
            XCTAssertFalse(bounds.isNull || bounds.isInfinite, file: file, line: line)
            XCTAssertTrue(bounds.minX.isFinite && bounds.minY.isFinite &&
                          bounds.maxX.isFinite && bounds.maxY.isFinite, file: file, line: line)
            // Bounds, rather than a particular font's pixel metrics, are the contract
            // used by the canvas and PDF/SVG renderers to avoid clipped equations.
            let tolerance: CGFloat = 0.01
            XCTAssertGreaterThanOrEqual(bounds.minX, -tolerance, file: file, line: line)
            XCTAssertGreaterThanOrEqual(bounds.minY, -tolerance, file: file, line: line)
            XCTAssertLessThanOrEqual(bounds.maxX, layout.size.width + tolerance, file: file, line: line)
            XCTAssertLessThanOrEqual(bounds.maxY, layout.size.height + tolerance, file: file, line: line)
        } else {
            XCTAssertTrue(layout.isEmpty, file: file, line: line)
            XCTAssertTrue(path.isEmpty, file: file, line: line)
        }
        return path
    }

    private func pathElements(_ path: CGPath) -> (types: [CGPathElementType], points: [CGPoint]) {
        var types: [CGPathElementType] = []
        var points: [CGPoint] = []
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            types.append(element.type)
            let count: Int
            switch element.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            case .closeSubpath: count = 0
            @unknown default: count = 0
            }
            for index in 0..<count { points.append(element.points[index]) }
        }
        return (types, points)
    }

    func testEmptyGroupsAndMathWrappersProduceNoPhantomGeometry() {
        for source in ["", " \n\t ", "{}", "$ $", "$$ $$", #"\( \)"#, #"\[ \]"#] {
            let layout = MathTypesetter.layout(source)
            assertFiniteGeometry(layout, visible: false)
            XCTAssertEqual(layout.size, .zero, source)
            XCTAssertEqual(layout.baseline, 0, source)
            XCTAssertTrue(layout.unsupportedCommands.isEmpty, source)
        }
    }

    func testInlineAndDisplayWrappersPreserveTheSameEquationGeometry() {
        let source = #"\frac{x_1^2+\alpha}{\sqrt{y}}"#
        let expected = MathTypesetter.layout(source, fontSize: 20)
        for wrapped in [
            "$" + source + "$", "$$" + source + "$$",
            #"\("# + source + #"\)"#, #"\["# + source + #"\]"#
        ] {
            XCTAssertEqual(MathTypesetter.layout(wrapped, fontSize: 20), expected)
        }
        assertFiniteGeometry(expected)
    }

    func testFractionKeepsNumeratorAndDenominatorOnOppositeSidesOfTheRule() throws {
        let layout = MathTypesetter.layout(#"\frac{a}{b}"#, fontSize: 24)
        let numerator = try XCTUnwrap(layout.glyphs.first { $0.text == "a" })
        let denominator = try XCTUnwrap(layout.glyphs.first { $0.text == "b" })
        let bar = try XCTUnwrap(layout.rules.first {
            abs($0.start.y - $0.end.y) < 0.001 && $0.end.x > $0.start.x
        })
        XCTAssertLessThan(numerator.position.y, bar.start.y)
        XCTAssertGreaterThan(denominator.position.y, bar.start.y)
        XCTAssertGreaterThan(denominator.position.y, numerator.position.y)
        XCTAssertGreaterThan(layout.size.height, MathTypesetter.layout("a", fontSize: 24).size.height)
        XCTAssertTrue(layout.unsupportedCommands.isEmpty)
        assertFiniteGeometry(layout)
    }

    func testSquareAndIndexedRootsHaveVectorBarsAndVisibleDegrees() throws {
        let simple = MathTypesetter.layout(#"\sqrt{x}"#, fontSize: 24)
        let radicand = try XCTUnwrap(simple.glyphs.first { $0.text == "x" })
        XCTAssertTrue(simple.rules.contains {
            abs($0.start.y - $0.end.y) < 0.001 && $0.start.y < radicand.position.y &&
                $0.end.x > $0.start.x
        }, "The radical bar must be drawn above its body")
        XCTAssertGreaterThan(simple.size.width, MathTypesetter.layout("x", fontSize: 24).size.width)
        assertFiniteGeometry(simple)

        let indexed = MathTypesetter.layout(#"\sqrt[3]{x}"#, fontSize: 24)
        let degree = try XCTUnwrap(indexed.glyphs.first { $0.text == "3" })
        let body = try XCTUnwrap(indexed.glyphs.first { $0.text == "x" })
        XCTAssertLessThan(degree.fontSize, body.fontSize)
        XCTAssertLessThan(degree.position.x, body.position.x)
        XCTAssertLessThan(degree.position.y, body.position.y)
        XCTAssertTrue(indexed.unsupportedCommands.isEmpty)
        assertFiniteGeometry(indexed)
    }

    func testPairedScriptsAreSmallerAndStraddleTheBaseBaseline() throws {
        let layout = MathTypesetter.layout("x_i^2", fontSize: 24)
        let base = try XCTUnwrap(layout.glyphs.first { $0.text == "x" })
        let lower = try XCTUnwrap(layout.glyphs.first { $0.text == "i" })
        let upper = try XCTUnwrap(layout.glyphs.first { $0.text == "2" })
        XCTAssertLessThan(lower.fontSize, base.fontSize)
        XCTAssertLessThan(upper.fontSize, base.fontSize)
        XCTAssertGreaterThan(lower.position.y, base.position.y)
        XCTAssertLessThan(upper.position.y, base.position.y)
        XCTAssertGreaterThan(lower.position.x, base.position.x)
        XCTAssertEqual(lower.position.x, upper.position.x, accuracy: 0.001)
        XCTAssertGreaterThan(layout.size.height, MathTypesetter.layout("x", fontSize: 24).size.height)
        assertFiniteGeometry(layout)
    }

    func testUngroupedScriptConsumesOneAtomAndPreservesFollowingText() throws {
        let ungrouped = MathTypesetter.layout("x^ab", fontSize: 24)
        let first = try XCTUnwrap(ungrouped.glyphs.first { $0.text == "a" })
        let following = try XCTUnwrap(ungrouped.glyphs.first { $0.text == "b" })
        let base = try XCTUnwrap(ungrouped.glyphs.first { $0.text == "x" })
        XCTAssertLessThan(first.fontSize, following.fontSize)
        XCTAssertEqual(following.fontSize, base.fontSize, accuracy: 0.001)
        XCTAssertEqual(following.position.y, base.position.y, accuracy: 0.001)
        assertFiniteGeometry(ungrouped)

        let grouped = MathTypesetter.layout("x^{ab}", fontSize: 24)
        let exponent = try XCTUnwrap(grouped.glyphs.first { $0.text == "ab" })
        let groupedBase = try XCTUnwrap(grouped.glyphs.first { $0.text == "x" })
        XCTAssertLessThan(exponent.fontSize, groupedBase.fontSize)
        XCTAssertLessThan(exponent.position.y, groupedBase.position.y)
        assertFiniteGeometry(grouped)
    }

    func testKnownGreekOperatorsAndLargeSymbolsRemainRecognized() {
        let source = #"\alpha+\beta\leq\infty+\sum_{i=1}^{n}i^2+\int_0^\infty e^{-x}\,dx"#
        let layout = MathTypesetter.layout(source, fontSize: 20)
        let visible = layout.glyphs.map(\.text).joined()
        for symbol in ["α", "β", "≤", "∞", "∑", "∫"] {
            XCTAssertTrue(visible.contains(symbol), "Missing visible symbol " + symbol)
        }
        XCTAssertTrue(layout.unsupportedCommands.isEmpty)
        assertFiniteGeometry(layout)
    }

    func testUnknownCommandsRemainVisibleAndAreReportedOnce() {
        let layout = MathTypesetter.layout(#"\mystery{x}+\other{y}+\mystery{z}"#)
        let visible = layout.glyphs.map(\.text).joined()
        XCTAssertTrue(visible.contains(#"\mystery"#))
        XCTAssertTrue(visible.contains(#"\other"#))
        for value in ["x", "y", "z"] { XCTAssertTrue(visible.contains(value)) }
        XCTAssertEqual(layout.unsupportedCommands, [#"\mystery"#, #"\other"#])
        assertFiniteGeometry(layout)
    }

    func testTextAndEscapedSymbolsRetainLiteralContent() {
        let layout = MathTypesetter.layout(##"\text{speed in m/s}+\{x\}\_\%\#\$\&"##)
        let visible = layout.glyphs.map(\.text).joined()
        XCTAssertTrue(visible.contains("speed in m/s"), "Spaces in a text group are significant")
        for value in ["{", "}", "_", "%", "#", "$", "&"] {
            XCTAssertTrue(visible.contains(value), "Missing escaped literal " + value)
        }
        XCTAssertTrue(layout.unsupportedCommands.isEmpty)
        assertFiniteGeometry(layout)
    }

    func testAccentsAndNestedExpressionsFitTheirAdvertisedBounds() {
        let expressions = [
            #"\hat{x}"#, #"\overline{x+y}"#, #"\underline{z}"#, #"\vec{xy}"#,
            #"\left(\frac{a+\sqrt[3]{b_i^2}}{\frac{c}{d}}\right)^{n+1}"#,
            #"\frac{\overline{x+y}}{\sqrt{1+\frac{a}{b}}}"#,
            #"\left\langle\sum_{i=1}^{n}\frac{\alpha_i}{i^2}\right\rangle"#
        ]
        for source in expressions {
            for size: CGFloat in [12, 24, 60] {
                let layout = MathTypesetter.layout(source, fontSize: size)
                XCTAssertTrue(layout.unsupportedCommands.isEmpty, source)
                assertFiniteGeometry(layout)
            }
        }
    }

    func testMovingTheVectorPathPreservesEveryGlyphAndRuleControlPoint() {
        let layout = MathTypesetter.layout(#"\frac{a+b}{\sqrt{x_1}}+\widehat{yz}"#, fontSize: 24)
        let originalPath = assertFiniteGeometry(layout)
        let original = pathElements(originalPath)
        XCTAssertFalse(original.points.isEmpty)
        for origin in [CGPoint(x: 37.25, y: 19.5), CGPoint(x: -71.5, y: 26.75)] {
            let shiftedPath = MathTypesetter.path(layout, at: origin)
            let shifted = pathElements(shiftedPath)
            XCTAssertEqual(shifted.types, original.types)
            XCTAssertEqual(shifted.points.count, original.points.count)
            for (before, after) in zip(original.points, shifted.points) {
                XCTAssertEqual(after.x, before.x + origin.x, accuracy: 0.001)
                XCTAssertEqual(after.y, before.y + origin.y, accuracy: 0.001)
            }
            XCTAssertEqual(shiftedPath.boundingBoxOfPath.width,
                           originalPath.boundingBoxOfPath.width, accuracy: 0.001)
            XCTAssertEqual(shiftedPath.boundingBoxOfPath.height,
                           originalPath.boundingBoxOfPath.height, accuracy: 0.001)
        }
    }

    func testIncreasingFontSizeScalesVisualGeometryWithoutChangingTheExpression() {
        let small = MathTypesetter.layout(#"x+\frac{1}{y}"#, fontSize: 16)
        let large = MathTypesetter.layout(#"x+\frac{1}{y}"#, fontSize: 32)
        XCTAssertEqual(small.glyphs.map(\.text), large.glyphs.map(\.text))
        XCTAssertEqual(small.unsupportedCommands, large.unsupportedCommands)
        XCTAssertGreaterThan(large.size.width, small.size.width)
        XCTAssertGreaterThan(large.size.height, small.size.height)
        XCTAssertEqual(large.glyphs.count, small.glyphs.count)
        for (before, after) in zip(small.glyphs, large.glyphs) {
            XCTAssertGreaterThan(after.fontSize, before.fontSize)
        }
        assertFiniteGeometry(small)
        assertFiniteGeometry(large)
    }

    func testUnfinishedInputAndInvalidFontSizesKeepRenderableFiniteGeometry() {
        for source in [#"\frac{a}"#, #"\sqrt{"#, "x^", #"\left(\frac{x}{y}"#, #"\"#] {
            let layout = MathTypesetter.layout(source)
            assertFiniteGeometry(layout)
        }
        let unfinished = MathTypesetter.layout(#"\frac{a}"#)
        XCTAssertTrue(unfinished.glyphs.map(\.text).joined().contains("?"),
                      "A missing required argument must remain visible while editing")
        for size: CGFloat in [.nan, .infinity, -.infinity, -20, 0] {
            assertFiniteGeometry(MathTypesetter.layout(#"x+\frac{1}{y}"#, fontSize: size))
        }
        let layout = MathTypesetter.layout("x")
        XCTAssertTrue(MathTypesetter.path(layout, at: CGPoint(x: CGFloat.nan, y: 0)).isEmpty)
        XCTAssertTrue(MathTypesetter.path(layout, at: CGPoint(x: 0, y: CGFloat.infinity)).isEmpty)
    }

    func testColorOnlyGraphemesHaveVisibleVectorFallbackWithoutLosingSource() {
        let emoji = MathTypesetter.layout(#"\text{🧭}"#, fontSize: 24)
        XCTAssertTrue(emoji.glyphs.map(\.text).joined().contains("🧭"))
        let emojiPath = assertFiniteGeometry(emoji)
        XCTAssertGreaterThan(emojiPath.boundingBoxOfPath.width, 0)
        XCTAssertGreaterThan(emojiPath.boundingBoxOfPath.height, 0)

        let mixed = MathTypesetter.layout(#"\text{a🧭b}"#, fontSize: 24)
        XCTAssertEqual(mixed.glyphs.map(\.text).joined(), "a🧭b")
        let mixedPath = assertFiniteGeometry(mixed)
        let letters = MathTypesetter.path(MathTypesetter.layout(#"\text{ab}"#, fontSize: 24))
        XCTAssertGreaterThan(mixedPath.boundingBoxOfPath.width, letters.boundingBoxOfPath.width,
                             "The visible fallback must retain space between the ordinary glyphs")
    }

    func testWhitespaceOnlyTextDoesNotCreateABlankEquationRow() {
        let whitespace = MathTypesetter.layout(#"\text{   }"#, fontSize: 24)
        assertFiniteGeometry(whitespace, visible: false)
        XCTAssertEqual(whitespace.size, .zero)
        XCTAssertEqual(whitespace.baseline, 0)

        let spaced = MathTypesetter.layout(#"a\text{ }b"#, fontSize: 24)
        let joined = MathTypesetter.layout("ab", fontSize: 24)
        XCTAssertGreaterThan(spaced.size.width, joined.size.width,
                             "Interior text spaces still separate neighboring math atoms")
        XCTAssertEqual(spaced.glyphs.map(\.text).joined(), "ab")
        assertFiniteGeometry(spaced)
    }

    func testLongRootDegreeRemainsInsideTheAdvertisedVectorBounds() throws {
        let degreeText = "123456789012345678901234567890"
        let layout = MathTypesetter.layout(#"\sqrt["# + degreeText + "]{x}", fontSize: 24)
        let degree = try XCTUnwrap(layout.glyphs.first { $0.text == degreeText })
        let body = try XCTUnwrap(layout.glyphs.first { $0.text == "x" })
        XCTAssertLessThan(degree.fontSize, body.fontSize)
        XCTAssertLessThan(degree.position.y, body.position.y)
        XCTAssertTrue(layout.unsupportedCommands.isEmpty)
        assertFiniteGeometry(layout)
    }
}
