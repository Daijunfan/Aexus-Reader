import XCTest
import CoreGraphics
import MindMapCore

/// Public rendering contracts for the V10 parser and script-bound fixes.
/// These tests are authored for the Manager; Members do not execute them.
final class V10MathTests: XCTestCase {
    @discardableResult
    private func assertContained(
        _ source: String, fontSize: CGFloat = 24,
        file: StaticString = #filePath, line: UInt = #line
    ) -> MathLayout {
        let layout = MathTypesetter.layout(source, fontSize: fontSize)
        XCTAssertTrue(layout.size.width.isFinite && layout.size.height.isFinite,
                      source, file: file, line: line)
        XCTAssertTrue(layout.baseline.isFinite, source, file: file, line: line)
        XCTAssertGreaterThanOrEqual(layout.baseline, 0, source, file: file, line: line)
        XCTAssertLessThanOrEqual(layout.baseline, layout.size.height, source, file: file, line: line)
        let path = MathTypesetter.path(layout)
        XCTAssertFalse(path.isEmpty, source, file: file, line: line)
        let bounds = path.boundingBoxOfPath
        XCTAssertFalse(bounds.isNull || bounds.isInfinite, source, file: file, line: line)
        XCTAssertTrue(bounds.minX.isFinite && bounds.minY.isFinite &&
                      bounds.maxX.isFinite && bounds.maxY.isFinite,
                      source, file: file, line: line)
        let tolerance: CGFloat = 0.01
        XCTAssertGreaterThanOrEqual(bounds.minX, -tolerance, source, file: file, line: line)
        XCTAssertGreaterThanOrEqual(bounds.minY, -tolerance, source, file: file, line: line)
        XCTAssertLessThanOrEqual(bounds.maxX, layout.size.width + tolerance, source, file: file, line: line)
        XCTAssertLessThanOrEqual(bounds.maxY, layout.size.height + tolerance, source, file: file, line: line)
        return layout
    }

    func testNegativeSpacingScriptsCannotClipTheBaseOrMoveInkBeforeTheOrigin() {
        let examples = [
            #"\overline{}^\!_\!"#,
            #"\!^{\overline{}}"#,
            #"\!_{\underline{}}"#,
            #"\mathrm\!^{\overline{}}"#,
            #"\overline{}^\negthinspace_\negthinspace"#
        ]
        for source in examples {
            for size: CGFloat in [12, 72, 144, 256] {
                let layout = assertContained(source, fontSize: size)
                XCTAssertTrue(layout.unsupportedCommands.isEmpty, source)
            }
        }
    }

    func testRepeatedScriptTokensMatchOneFlatScriptWithoutLosingText() {
        let ones = String(repeating: "1", count: 1500)
        for marker in ["_", "^"] {
            let repeated = MathTypesetter.layout("x" + String(repeating: marker + "1", count: 1500))
            let grouped = MathTypesetter.layout("x" + marker + "{" + ones + "}")
            XCTAssertEqual(repeated, grouped)
            XCTAssertEqual(repeated.glyphs.map(\.text), ["x", ones])
            XCTAssertTrue(repeated.unsupportedCommands.isEmpty)
        }
    }

    func testInterleavedRepeatedScriptsKeepBothIndependentRuns() {
        let repeated = MathTypesetter.layout("x_i^2_j^3")
        let grouped = MathTypesetter.layout("x_{ij}^{23}")
        XCTAssertEqual(repeated, grouped)
        XCTAssertEqual(repeated.glyphs.map(\.text), ["x", "ij", "23"])
    }

    func testTextGroupsAndEscapedBracesHaveDistinctVisibleSemantics() {
        XCTAssertEqual(MathTypesetter.layout(#"\text{a{b}c}"#),
                       MathTypesetter.layout(#"\text{abc}"#))
        let escaped = MathTypesetter.layout(#"\text{a\{b\}c}"#)
        XCTAssertEqual(escaped.glyphs.map(\.text).joined(), "a{b}c")
        XCTAssertTrue(escaped.unsupportedCommands.isEmpty)
        XCTAssertEqual(MathTypesetter.layout(#"\text{a\ b}"#),
                       MathTypesetter.layout(#"\text{a b}"#))
        let token = MathTypesetter.layout(#"\text\{+x"#)
        XCTAssertEqual(token.glyphs.map(\.text).joined(), "{+x")
        XCTAssertTrue(token.unsupportedCommands.isEmpty)
    }

    func testUnknownDelimitersRetainTheirWholeCommandAndReportItOnce() {
        let layout = assertContained(#"\left\mystery x\right\mystery"#)
        XCTAssertEqual(layout.unsupportedCommands, [#"\mystery"#])
        XCTAssertEqual(layout.glyphs.filter { $0.text == #"\mystery"# }.count, 2)
        XCTAssertTrue(layout.glyphs.contains { $0.text == "x" })
    }

    func testNamedDelimiterAliasesMatchTheirLiteralForms() {
        let pairs = [
            (#"\left\lbrace x\right\rbrace"#, #"\left\{x\right\}"#),
            (#"\left\lbrack x\right\rbrack"#, #"\left[x\right]"#),
            (#"\left\lvert x\right\rvert"#, #"\left|x\right|"#),
            (#"\left\lVert x\right\rVert"#, #"\left\Vert x\right\Vert"#)
        ]
        for (named, literal) in pairs {
            let layout = assertContained(named)
            XCTAssertEqual(layout, MathTypesetter.layout(literal, fontSize: 24))
            XCTAssertTrue(layout.unsupportedCommands.isEmpty)
        }
        let slash = MathTypesetter.layout(#"\backslash"#)
        XCTAssertEqual(slash.glyphs.map(\.text).joined(), "\\")
        XCTAssertTrue(slash.unsupportedCommands.isEmpty)
    }

    func testMissingRightDoesNotConsumeAnOuterFractionOrRootIndex() {
        let pairs = [
            (#"\frac{\left(x}{y}+z"#, #"\frac{\left(x\right.}{y}+z"#),
            (#"\sqrt[\left(x]{y}+z"#, #"\sqrt[\left(x\right.]{y}+z"#)
        ]
        for (unfinished, recovered) in pairs {
            let layout = assertContained(unfinished)
            XCTAssertEqual(layout, MathTypesetter.layout(recovered, fontSize: 24))
            XCTAssertTrue(layout.glyphs.contains { $0.text == "y" })
            XCTAssertTrue(layout.glyphs.contains { $0.text == "z" })
            XCTAssertFalse(layout.glyphs.map(\.text).joined().contains("?"))
        }
    }

    func testMissingArgumentsLeaveClosingScopesAvailableToTheirOwners() {
        let pairs = [
            (#"\left(\frac{x}\right)"#, #"\left(\frac{x}{?}\right)"#),
            (#"\sqrt[\frac{x}]{y}"#, #"\sqrt[\frac{x}{?}]{y}"#),
            (#"\frac{\text}{y}+z"#, #"\frac{?}{y}+z"#)
        ]
        for (unfinished, recovered) in pairs {
            let layout = assertContained(unfinished)
            XCTAssertEqual(layout, MathTypesetter.layout(recovered, fontSize: 24))
            XCTAssertTrue(layout.glyphs.map(\.text).joined().contains("?"))
        }
    }

    func testRightBracketDelimiterInsideRootDegreeDoesNotCloseTheDegreeEarly() {
        let literal = assertContained(#"\sqrt[\left(x\right]]{y}"#)
        let named = MathTypesetter.layout(#"\sqrt[\left(x\right\rbrack]{y}"#, fontSize: 24)
        XCTAssertEqual(literal, named)
        XCTAssertTrue(literal.unsupportedCommands.isEmpty)
        XCTAssertEqual(literal.glyphs.map(\.text).joined(), "y(x]")
    }

    func testUnclosedRootDegreeCannotSwallowTheOuterFractionOrRightDelimiter() {
        let pairs = [
            (#"\frac{\sqrt[3}{y}+z"#, #"\frac{\sqrt[3]{?}}{y}+z"#),
            (#"\left(\sqrt[3\right)+z"#, #"\left(\sqrt[3]{?}\right)+z"#)
        ]
        for (unfinished, recovered) in pairs {
            let layout = assertContained(unfinished)
            XCTAssertEqual(layout, MathTypesetter.layout(recovered, fontSize: 24))
            XCTAssertTrue(layout.glyphs.contains { $0.text == "z" })
        }
    }

    func testSansSerifSelectionPreservesOtherCustomFontBehavior() {
        let source = #"\mathsf{abc123}"#
        let sans = MathTypesetter.layout(source, fontSize: 24, fontName: "Menlo-Regular")
        let roman = MathTypesetter.layout(#"\mathrm{abc123}"#, fontSize: 24, fontName: "Menlo-Regular")
        let monospaced = MathTypesetter.layout(#"\mathtt{abc123}"#, fontSize: 24)
        XCTAssertEqual(sans.glyphs.map(\.text), roman.glyphs.map(\.text))
        XCTAssertNotEqual(sans.glyphs.map(\.fontName), roman.glyphs.map(\.fontName))
        XCTAssertEqual(roman, monospaced)
        XCTAssertEqual(sans, MathTypesetter.layout(source, fontSize: 24))
        XCTAssertTrue(sans.unsupportedCommands.isEmpty)
        assertContained(source)
    }

    func testExplicitLimitsCenterTheBaseAndBothRuleOnlyScripts() throws {
        // The lower rule is wider than the base, so this also verifies that the
        // base itself moves to the center of the shared stack.
        let source = #"\overline{}\limits_{\overline{\quad\quad}}^{\overline{}}"#
        for size: CGFloat in [12, 72, 256] {
            let layout = assertContained(source, fontSize: size)
            XCTAssertEqual(layout.rules.count, 3)
            let base = try XCTUnwrap(layout.rules.first)
            let lower = try XCTUnwrap(layout.rules.dropFirst().first)
            let upper = try XCTUnwrap(layout.rules.dropFirst(2).first)
            let center = (base.start.x + base.end.x) / 2
            XCTAssertEqual((lower.start.x + lower.end.x) / 2, center, accuracy: 0.001)
            XCTAssertEqual((upper.start.x + upper.end.x) / 2, center, accuracy: 0.001)
            XCTAssertGreaterThan(lower.start.y, base.start.y)
            XCTAssertLessThan(upper.start.y, base.start.y)
            XCTAssertTrue(layout.unsupportedCommands.isEmpty)
        }
    }

    func testExplicitLimitsPlaceActualOperatorScriptsAboveAndBelow() throws {
        let layout = assertContained(#"\sum\limits_i^n"#)
        let base = try XCTUnwrap(layout.glyphs.first { $0.text == "∑" })
        let lower = try XCTUnwrap(layout.glyphs.first { $0.text == "i" })
        let upper = try XCTUnwrap(layout.glyphs.first { $0.text == "n" })
        XCTAssertGreaterThan(lower.position.y, base.position.y)
        XCTAssertLessThan(upper.position.y, base.position.y)
        XCTAssertLessThan(lower.fontSize, base.fontSize)
        XCTAssertLessThan(upper.fontSize, base.fontSize)
        XCTAssertTrue(layout.unsupportedCommands.isEmpty)
    }

    func testNoLimitsPreservesDefaultSidePlacementAndLastDirectiveWins() {
        let side = MathTypesetter.layout(#"\sum_i^n"#)
        for source in [
            #"\sum\nolimits_i^n"#,
            #"\sum\limits\nolimits_i^n"#,
            #"\sum_i\limits^n\nolimits"#
        ] {
            XCTAssertEqual(MathTypesetter.layout(source), side)
        }
        let limits = MathTypesetter.layout(#"\sum\limits_i^n"#)
        for source in [
            #"\sum\nolimits\limits_i^n"#,
            #"\sum_i^n\limits"#
        ] {
            XCTAssertEqual(MathTypesetter.layout(source), limits)
        }
        XCTAssertNotEqual(limits, side)
    }

    func testLimitsCenterFunctionNamesAndContainNegativeOrMissingScripts() {
        let function = MathTypesetter.layout(#"\lim\limits_{x\to0}"#, fontSize: 24)
        let name = MathTypesetter.layout(#"\operatorname{lim}\limits_{x\to0}"#, fontSize: 24)
        XCTAssertEqual(function.glyphs, name.glyphs)
        XCTAssertEqual(function.rules, name.rules)
        XCTAssertGreaterThan(function.size.width, name.size.width,
                             "The function's following operator space belongs outside the centered stack")
        let examples = [
            #"\!\limits_{\underline{}}^{\overline{}}"#,
            #"\overline{}\limits_\!^\!"#,
            #"\sum\limits_1"#,
            #"\sum\limits^2"#,
            #"{}\limits_1"#,
            #"\left(\sum\limits_{i=1}^{n}\frac{1}{i}\right)"#
        ]
        for source in examples {
            for size: CGFloat in [12, 72, 256] {
                let layout = assertContained(source, fontSize: size)
                XCTAssertTrue(layout.unsupportedCommands.isEmpty, source)
            }
        }
    }

    func testStyledAndGroupedFunctionLimitsKeepTheSameTextCenter() {
        let pairs = [
            (#"\mathrm\lim\limits_{x\to0}"#, #"\mathrm{\operatorname{lim}}\limits_{x\to0}"#),
            (#"\mathbf{\lim}\limits_{x\to0}"#, #"\mathbf{\operatorname{lim}}\limits_{x\to0}"#),
            (#"{\mathsf{\lim}}\limits_{x\to0}"#, #"{\mathsf{\operatorname{lim}}}\limits_{x\to0}"#)
        ]
        for (function, name) in pairs {
            let actual = assertContained(function)
            let expected = MathTypesetter.layout(name, fontSize: 24)
            XCTAssertEqual(actual.glyphs, expected.glyphs)
            XCTAssertEqual(actual.rules, expected.rules)
            XCTAssertGreaterThan(actual.size.width, expected.size.width)
            XCTAssertTrue(actual.unsupportedCommands.isEmpty)
        }
    }
}
