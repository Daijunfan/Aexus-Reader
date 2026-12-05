import XCTest
import Foundation
@testable import MarginCore

final class ReaderHighlightContrastTests: XCTestCase {

    // MARK: - WCAG 2.1 Color Math Helpers

    private func srgbToLinear(_ c: Double) -> Double {
        let clamped = min(1.0, max(0.0, c))
        return clamped <= 0.04045 ? (clamped / 12.92) : pow((clamped + 0.055) / 1.055, 2.4)
    }

    private func relativeLuminance(_ rgb: (Double, Double, Double)) -> Double {
        0.2126 * srgbToLinear(rgb.0) + 0.7152 * srgbToLinear(rgb.1) + 0.0722 * srgbToLinear(rgb.2)
    }

    private func contrastRatio(_ c1: (Double, Double, Double), _ c2: (Double, Double, Double)) -> Double {
        let l1 = relativeLuminance(c1)
        let l2 = relativeLuminance(c2)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// Exact Porter-Duff `.multiply` compositing of source `(r, g, b, a)` over opaque destination `d`.
    private func blendMultiply(dst: MarginRGBA, src: MarginRGBA) -> (Double, Double, Double) {
        let a = src.a
        return (
            dst.r * (1.0 - a * (1.0 - src.r)),
            dst.g * (1.0 - a * (1.0 - src.g)),
            dst.b * (1.0 - a * (1.0 - src.b))
        )
    }

    /// Exact Porter-Duff `.screen` compositing of source `(r, g, b, a)` over opaque destination `d`.
    private func blendScreen(dst: MarginRGBA, src: MarginRGBA) -> (Double, Double, Double) {
        let a = src.a
        return (
            dst.r + a * src.r * (1.0 - dst.r),
            dst.g + a * src.g * (1.0 - dst.g),
            dst.b + a * src.b * (1.0 - dst.b)
        )
    }

    // MARK: - 5 Themes x 16 Swatches Contrast & Ink Preservation Tests

    func testLightThemesAchieveAAAContrastAndNeverLiftDarkInkUnderMultiply() {
        let lightThemes: [ThemePreset] = [.lightWhite, .warmParchment, .eyeCareGreen]
        for theme in lightThemes {
            let paper = MarginTokens.readerPaperBackground(for: theme)
            let ink = MarginTokens.readerPaperInk(for: theme)
            let plainInkLuma = relativeLuminance((ink.r, ink.g, ink.b))

            for colorIndex in 0..<MarginTokens.highlightPalette.count {
                let swatchName = MarginTokens.swatch(colorIndex).englishName
                for selected in [false, true] {
                    let fill = MarginTokens.readerHighlightFill(
                        colorIndex: colorIndex,
                        theme: theme,
                        selected: selected
                    )
                    let hlPaper = blendMultiply(dst: paper, src: fill)
                    let hlInk = blendMultiply(dst: ink, src: fill)

                    // Dark ink must NEVER be lifted (lightened) under .multiply.
                    let hlInkLuma = relativeLuminance(hlInk)
                    XCTAssertLessThanOrEqual(
                        hlInkLuma,
                        plainInkLuma + 1e-9,
                        "\(theme) swatch \(colorIndex) (\(swatchName), selected=\(selected)) lifted dark ink!"
                    )

                    // WCAG AAA >= 7.0:1 across all 16 swatches.
                    let cr = contrastRatio(hlInk, hlPaper)
                    XCTAssertGreaterThanOrEqual(
                        cr,
                        7.0,
                        "\(theme) swatch \(colorIndex) (\(swatchName), selected=\(selected)) contrast \(String(format: "%.2f", cr)):1 < 7.0:1"
                    )
                }
            }
        }
    }

    func testDarkThemesAchieveTargetContrastAndNeverDimBrightInkUnderScreen() {
        let darkConfigs: [(ThemePreset, Double)] = [
            (.darkBlack, 6.0),
            (.softGray, 4.8)
        ]
        for (theme, minContrast) in darkConfigs {
            let paper = MarginTokens.readerPaperBackground(for: theme)
            let ink = MarginTokens.readerPaperInk(for: theme)
            let plainInkLuma = relativeLuminance((ink.r, ink.g, ink.b))

            for colorIndex in 0..<MarginTokens.highlightPalette.count {
                let swatchName = MarginTokens.swatch(colorIndex).englishName
                for selected in [false, true] {
                    let fill = MarginTokens.readerHighlightFill(
                        colorIndex: colorIndex,
                        theme: theme,
                        selected: selected
                    )
                    let hlPaper = blendScreen(dst: paper, src: fill)
                    let hlInk = blendScreen(dst: ink, src: fill)

                    // Bright ink must NEVER be dimmed (darkened) under .screen.
                    let hlInkLuma = relativeLuminance(hlInk)
                    XCTAssertGreaterThanOrEqual(
                        hlInkLuma,
                        plainInkLuma - 1e-9,
                        "\(theme) swatch \(colorIndex) (\(swatchName), selected=\(selected)) dimmed bright ink!"
                    )

                    // WCAG contrast target across all 16 swatches.
                    let cr = contrastRatio(hlInk, hlPaper)
                    XCTAssertGreaterThanOrEqual(
                        cr,
                        minContrast,
                        "\(theme) swatch \(colorIndex) (\(swatchName), selected=\(selected)) contrast \(String(format: "%.2f", cr)):1 < \(minContrast):1"
                    )
                }
            }
        }
    }

    func testDarkThemePastelsPreserveVividJewelChromaInsteadOfGreySlabs() {
        // Chromatic pastel swatches (Light Yellow, Light Green, Light Blue, Light Pink, Light Purple)
        let pastelIndices = [0, 1, 2, 3, 15]
        for theme in [ThemePreset.darkBlack, ThemePreset.softGray] {
            for idx in pastelIndices {
                let fill = MarginTokens.readerHighlightFill(colorIndex: idx, theme: theme, selected: false)
                let maxC = max(fill.r, max(fill.g, fill.b))
                let minC = min(fill.r, min(fill.g, fill.b))
                let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
                XCTAssertGreaterThanOrEqual(
                    saturation,
                    0.50,
                    "\(theme) pastel swatch \(idx) should retain rich jewel saturation (>= 0.50), got \(String(format: "%.2f", saturation))"
                )
            }
        }
    }
}
