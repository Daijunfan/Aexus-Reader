import Foundation
import CoreGraphics
import CoreText

/// A positioned run whose origin is its baseline in top-down logical points.
public struct MathGlyph: Equatable, Sendable {
    public let text: String
    public let position: CGPoint
    public let fontName: String
    public let fontSize: CGFloat
}

/// A vector rule in top-down logical points (fraction, radical, or accent).
public struct MathRule: Equatable, Sendable {
    public let start: CGPoint
    public let end: CGPoint
    public let width: CGFloat
}

/// Immutable, reusable math geometry. No AppKit, WebView, process, or network is needed.
public struct MathLayout: Equatable, Sendable {
    public let size: CGSize
    public let baseline: CGFloat
    public let glyphs: [MathGlyph]
    public let rules: [MathRule]
    public let unsupportedCommands: [String]
    public var isEmpty: Bool { glyphs.isEmpty && rules.isEmpty }
}

/// A small offline inline-math typesetter, deliberately not a full TeX engine.
/// Supports groups, fractions, roots, scripts, Greek letters, common operators,
/// scalable paired delimiters and accents. Unrecognized commands remain visible.
public enum MathTypesetter {
    public static func layout(_ source: String, fontSize: CGFloat = 16, fontName: String? = nil) -> MathLayout {
        let size = fontSize.isFinite ? max(1, min(256, fontSize)) : 16
        var parser = MathParser(source)
        let expression = parser.parse()
        let box = render(expression, size: size, fontName: fontName, face: .italic)
        guard !box.glyphs.isEmpty || !box.rules.isEmpty else {
            return MathLayout(size: .zero, baseline: 0, glyphs: [], rules: [], unsupportedCommands: parser.unsupported.sorted())
        }
        // Protect antialiasing and round caps, including large font sizes,
        // without changing the baseline convention used by all renderers.
        let inset: CGFloat = max(1, size * 0.04)
        let moved = box.shifted(x: inset, y: box.ascent + inset)
        return MathLayout(size: CGSize(width: ceil(max(0, box.width) + inset * 2),
                                       height: ceil(max(0, box.ascent + box.descent) + inset * 2)),
                          baseline: box.ascent + inset, glyphs: moved.glyphs, rules: moved.rules,
                          unsupportedCommands: parser.unsupported.sorted())
    }

    /// Vector outlines using each glyph's actual fallback font and all rules.
    /// Visible glyphs without outlines receive a replacement mark; source text
    /// remains intact. The caller uses top-down coordinates; no context flip occurs.
    public static func path(_ layout: MathLayout, at origin: CGPoint = .zero) -> CGPath {
        let result = CGMutablePath()
        guard origin.x.isFinite, origin.y.isFinite else { return result }
        for glyph in layout.glyphs {
            let font = CTFontCreateWithName(glyph.fontName as CFString, glyph.fontSize, nil)
            let line = makeLine(glyph.text, font: font)
            let source = glyph.text as NSString
            let runs = CTLineGetGlyphRuns(line) as! [CTRun]
            var replacements: Set<Int> = []
            for run in runs {
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let value = attributes[kCTFontAttributeName] else { continue }
                let runFont = value as! CTFont
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                var advances = [CGSize](repeating: .zero, count: count)
                var stringIndices = [CFIndex](repeating: 0, count: count)
                let range = CFRange(location: 0, length: count)
                CTRunGetGlyphs(run, range, &glyphs)
                CTRunGetPositions(run, range, &positions)
                CTRunGetAdvances(run, range, &advances)
                CTRunGetStringIndices(run, range, &stringIndices)
                // A color-only grapheme can have several component glyphs.
                // Give the whole cluster one visible replacement, using its
                // actual advance, rather than dropping it or drawing many boxes.
                var clusters = [NSRange?](repeating: nil, count: count)
                var widths: [Int: CGFloat] = [:]
                var starts: [Int: CGFloat] = [:]
                for index in 0..<count where stringIndices[index] >= 0 && stringIndices[index] < source.length {
                    let cluster = source.rangeOfComposedCharacterSequence(at: stringIndices[index])
                    clusters[index] = cluster
                    widths[cluster.location, default: 0] += abs(advances[index].width)
                    starts[cluster.location] = min(starts[cluster.location] ?? positions[index].x, positions[index].x)
                }
                for index in 0..<count {
                    let outline: CGPath
                    var x = positions[index].x
                    if let actual = CTFontCreatePathForGlyph(runFont, glyphs[index], nil), !actual.isEmpty {
                        outline = actual
                    } else {
                        guard let cluster = clusters[index],
                              !isInvisible(source.substring(with: cluster)),
                              replacements.insert(cluster.location).inserted else { continue }
                        x = starts[cluster.location] ?? x
                        outline = replacementOutline(width: widths[cluster.location] ?? abs(advances[index].width),
                                                     font: runFont, size: glyph.fontSize)
                    }
                    let transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                        tx: origin.x + glyph.position.x + x,
                        ty: origin.y + glyph.position.y - positions[index].y)
                    result.addPath(outline, transform: transform)
                }
            }
        }
        for rule in layout.rules {
            let line = CGMutablePath()
            line.move(to: CGPoint(x: origin.x + rule.start.x, y: origin.y + rule.start.y))
            line.addLine(to: CGPoint(x: origin.x + rule.end.x, y: origin.y + rule.end.y))
            result.addPath(line.copy(strokingWithWidth: rule.width, lineCap: .round, lineJoin: .round, miterLimit: 2))
        }
        return result
    }

    public static func draw(_ layout: MathLayout, in context: CGContext, at origin: CGPoint = .zero, color: CGColor) {
        guard !layout.isEmpty else { return }
        context.saveGState()
        context.setFillColor(color)
        context.addPath(path(layout, at: origin))
        context.fillPath()
        context.restoreGState()
    }

    private static func isInvisible(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) ||
            (0x200B...0x200F).contains(scalar.value) || (0x202A...0x202E).contains(scalar.value) ||
            (0x2060...0x206F).contains(scalar.value) || (0xFE00...0xFE0F).contains(scalar.value)
        }
    }

    /// Visible vector placeholder for fonts that have bitmap/color glyphs only.
    /// The original text stays in MathGlyph; this makes no emoji-fidelity claim.
    private static func replacementOutline(width: CGFloat, font: CTFont, size: CGFloat) -> CGPath {
        let advance = max(0.5, width.isFinite ? width : size * 0.6)
        let ascent = max(0.5, CTFontGetAscent(font)), descent = max(0, CTFontGetDescent(font))
        let height = max(0.5, min(ascent + descent, size * 0.9))
        let rect = CGRect(x: advance * 0.12, y: (ascent - descent - height) / 2,
                          width: advance * 0.76, height: height)
        let stroke = min(max(0.35, size * 0.045), min(rect.width, rect.height) * 0.22)
        let inset = rect.insetBy(dx: stroke / 2, dy: stroke / 2)
        let mark = CGMutablePath()
        mark.addRect(inset)
        mark.move(to: CGPoint(x: inset.minX + inset.width * 0.23, y: inset.minY + inset.height * 0.23))
        mark.addLine(to: CGPoint(x: inset.maxX - inset.width * 0.23, y: inset.maxY - inset.height * 0.23))
        mark.move(to: CGPoint(x: inset.minX + inset.width * 0.23, y: inset.maxY - inset.height * 0.23))
        mark.addLine(to: CGPoint(x: inset.maxX - inset.width * 0.23, y: inset.minY + inset.height * 0.23))
        return mark.copy(strokingWithWidth: stroke, lineCap: .round, lineJoin: .round, miterLimit: 2)
    }

    private static func makeLine(_ text: String, font: CTFont) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font
        ]))
    }

    private static func text(_ value: String, size: CGFloat, fontName: String?, face: MathFace) -> MathBox {
        guard !value.isEmpty else { return .empty }
        let baseName: String
        switch face {
        case .monospaced: baseName = "Menlo-Regular"
        case .sansSerif: baseName = "Helvetica"
        default: baseName = fontName ?? "TimesNewRomanPSMT"
        }
        let base = CTFontCreateWithName(baseName as CFString, size, nil)
        let traits: CTFontSymbolicTraits = face == .italic ? .traitItalic : face == .bold ? .traitBold : []
        let font = CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, [.traitItalic, .traitBold]) ?? base
        let line = makeLine(value, font: font)
        // Keep intentional spaces between visible atoms without giving an
        // all-whitespace expression a glyph or an otherwise empty equation row.
        if isInvisible(value) {
            return .space(max(0, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))))
        }
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let advance = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let hasInk = !ink.isNull && !ink.isInfinite
        let left = hasInk ? max(0, -ink.minX) : 0
        let width = max(advance, hasInk ? ink.maxX : advance) + left
        ascent = max(ascent, hasInk ? ink.maxY : 0)
        descent = max(descent, hasInk ? -ink.minY : 0)
        return MathBox(width: max(0, width), ascent: max(0, ascent), descent: max(0, descent),
                       glyphs: [MathGlyph(text: value, position: CGPoint(x: left, y: 0),
                                          fontName: CTFontCopyPostScriptName(font) as String, fontSize: size)], rules: [])
    }

    /// Only a function's own trailing operator space belongs outside its
    /// centered limits. Preserve style and grouping without trimming arbitrary
    /// compound expressions or intentional spaces.
    private static func limitsBase(_ node: MathNode, size: CGFloat, fontName: String?,
                                   face: MathFace) -> (box: MathBox, spacing: CGFloat) {
        switch node {
        case .function(let name):
            return (render(.text(name, upright: true), size: size, fontName: fontName, face: face), size * 0.12)
        case .styled(let child, let style):
            return limitsBase(child, size: size, fontName: fontName, face: style)
        case .sequence(let children) where children.count == 1:
            return limitsBase(children[0], size: size, fontName: fontName, face: face)
        default:
            return (render(node, size: size, fontName: fontName, face: face), 0)
        }
    }

    private static func render(_ node: MathNode, size: CGFloat, fontName: String?, face: MathFace) -> MathBox {
        switch node {
        case .empty:
            return .empty
        case .text(let value, let upright):
            return text(value, size: size, fontName: fontName, face: upright && face == .italic ? .roman : face)
        case .space(let em):
            return MathBox(width: size * em, ascent: 0, descent: 0, glyphs: [], rules: [])
        case .operation(let value):
            let glyph = text(value, size: size, fontName: fontName, face: face == .bold ? .bold : .roman)
            return MathBox.join([.space(size * 0.17), glyph, .space(size * 0.17)])
        case .large(let value):
            return text(value, size: size * 1.3, fontName: fontName, face: .roman)
        case .function(let value):
            let name = render(.text(value, upright: true), size: size, fontName: fontName, face: face)
            return MathBox.join([name, .space(size * 0.12)])
        case .styled(let child, let style):
            return render(child, size: size, fontName: fontName, face: style)
        case .sequence(let children):
            // Merge compatible text atoms before CoreText shaping. Single-token
            // script semantics were already resolved by the parser.
            var compact: [MathNode] = []
            compact.reserveCapacity(children.count)
            var pendingText = ""
            var pendingUpright: Bool?
            func flushText() {
                if let upright = pendingUpright {
                    compact.append(.text(pendingText, upright: upright))
                    pendingText = ""
                    pendingUpright = nil
                }
            }
            for child in children {
                if case .text(let value, let upright) = child {
                    if pendingUpright != upright {
                        flushText()
                        pendingUpright = upright
                    }
                    // Keep a unique mutable buffer instead of copying the
                    // entire preceding run for every appended text atom.
                    pendingText.append(contentsOf: value)
                } else {
                    flushText()
                    compact.append(child)
                }
            }
            flushText()
            return MathBox.join(compact.map { render($0, size: size, fontName: fontName, face: face) })
        case .fraction(let numerator, let denominator):
            let top = render(numerator, size: max(1, size * 0.86), fontName: fontName, face: face)
            let bottom = render(denominator, size: max(1, size * 0.86), fontName: fontName, face: face)
            let padding = size * 0.18, gap = max(1, size * 0.14), thickness = max(0.55, size * 0.055)
            let width = max(top.width, bottom.width) + padding * 2
            let axis = -size * 0.25
            let topY = axis - gap - thickness / 2 - top.descent
            let bottomY = axis + gap + thickness / 2 + bottom.ascent
            var result = MathBox(width: width, ascent: max(0, top.ascent - topY),
                                 descent: max(0, bottomY + bottom.descent), glyphs: [], rules: [])
            result.append(top, x: (width - top.width) / 2, y: topY)
            result.append(bottom, x: (width - bottom.width) / 2, y: bottomY)
            result.rules.append(MathRule(start: CGPoint(x: padding * 0.3, y: axis),
                                         end: CGPoint(x: width - padding * 0.3, y: axis), width: thickness))
            return result
        case .radical(let radicand, let degree):
            let body = render(radicand, size: size, fontName: fontName, face: face)
            let index = degree.map { render($0, size: max(1, size * 0.55), fontName: fontName, face: face) }
            let radicalWidth = max(size * 0.75, (index?.width ?? 0) * 0.7 + size * 0.3)
            let thickness = max(0.55, size * 0.055), gap = size * 0.12
            let barY = -body.ascent - gap
            let bodyX = radicalWidth + size * 0.06
            let width = max(bodyX + body.width + size * 0.10, index?.width ?? 0)
            let indexY = barY + size * 0.28
            // The degree is an arbitrary expression: its descenders can extend
            // below the radical baseline, especially with an empty radicand.
            let radicalDescent = max(body.descent + size * 0.02, size * 0.03) + thickness / 2
            var result = MathBox(width: width,
                                 ascent: max(max(-barY, size * 0.23) + thickness / 2, (index?.ascent ?? 0) - indexY),
                                 descent: max(radicalDescent, index.map { indexY + $0.descent } ?? 0),
                                 glyphs: [], rules: [])
            result.append(body, x: bodyX, y: 0)
            if let index { result.append(index, x: 0, y: indexY) }
            let points = [CGPoint(x: radicalWidth * 0.04, y: -size * 0.15),
                          CGPoint(x: radicalWidth * 0.25, y: -size * 0.23),
                          CGPoint(x: radicalWidth * 0.47, y: body.descent + size * 0.02),
                          CGPoint(x: radicalWidth * 0.81, y: barY), CGPoint(x: width, y: barY)]
            for i in 0..<(points.count - 1) {
                result.rules.append(MathRule(start: points[i], end: points[i + 1], width: thickness))
            }
            return result
        case .scripts(let base, let lower, let upper, let placement):
            let renderedBase: (box: MathBox, spacing: CGFloat)
            if placement == .limits {
                renderedBase = limitsBase(base, size: size, fontName: fontName, face: face)
            } else {
                renderedBase = (render(base, size: size, fontName: fontName, face: face), 0)
            }
            let main = renderedBase.box
            let functionSpacing = renderedBase.spacing
            let sub = lower.map { render($0, size: max(1, size * 0.68), fontName: fontName, face: face) }
            let sup = upper.map { render($0, size: max(1, size * 0.68), fontName: fontName, face: face) }
            if placement == .limits {
                let width = max(max(0, main.width), max(sub?.width ?? 0, sup?.width ?? 0))
                let gap = max(1, size * 0.12)
                let supY = -main.ascent - gap - (sup?.descent ?? 0)
                let subY = main.descent + gap + (sub?.ascent ?? 0)
                var result = MathBox(width: width + functionSpacing,
                                     ascent: max(main.ascent, sup.map { $0.ascent - supY } ?? 0),
                                     descent: max(main.descent, sub.map { subY + $0.descent } ?? 0),
                                     glyphs: [], rules: [])
                result.append(main, x: (width - max(0, main.width)) / 2, y: 0)
                if let sub { result.append(sub, x: (width - max(0, sub.width)) / 2, y: subY) }
                if let sup { result.append(sup, x: (width - max(0, sup.width)) / 2, y: supY) }
                return result
            }
            let supY = min(-size * 0.48, -main.ascent + (sup?.ascent ?? 0) * 0.45)
            var subY = max(size * 0.26, main.descent + (sub?.ascent ?? 0) * 0.6)
            if let sub, let sup { subY = max(subY, supY + sup.descent + sub.ascent + size * 0.14) }
            // A negative spacing atom may tighten a sequence, but cannot move
            // a script outside the base's advertised bounds or erase its ink.
            let x = max(0, main.width) + size * 0.06
            let scriptWidth = max(0, max(sub?.width ?? 0, sup?.width ?? 0))
            // Both scripts can cross the base baseline. Union their placed
            // vertical extents without moving glyphs or adding blanket padding.
            let scriptAscent = max(sub.map { $0.ascent - subY } ?? 0, sup.map { $0.ascent - supY } ?? 0)
            let scriptDescent = max(sub.map { subY + $0.descent } ?? 0, sup.map { supY + $0.descent } ?? 0)
            var result = MathBox(width: x + scriptWidth,
                                 ascent: max(main.ascent, scriptAscent),
                                 descent: max(main.descent, scriptDescent), glyphs: main.glyphs, rules: main.rules)
            if let sub { result.append(sub, x: x, y: subY) }
            if let sup { result.append(sup, x: x, y: supY) }
            return result
        case .accent(let child, let kind):
            var body = render(child, size: size, fontName: fontName, face: face)
            body.width = max(body.width, size * 0.5)
            let thickness = max(0.55, size * 0.05), gap = size * 0.13
            let y = kind == "underline" ? body.descent + gap : -body.ascent - gap
            let left: CGFloat = kind == "bar" ? body.width * 0.2 : 0
            let right = kind == "bar" ? body.width * 0.8 : body.width
            if kind == "hat" || kind == "widehat" {
                let peak = y - size * 0.17
                body.rules.append(MathRule(start: CGPoint(x: left, y: y), end: CGPoint(x: body.width / 2, y: peak), width: thickness))
                body.rules.append(MathRule(start: CGPoint(x: body.width / 2, y: peak), end: CGPoint(x: right, y: y), width: thickness))
                body.ascent = -peak + thickness / 2
            } else {
                body.rules.append(MathRule(start: CGPoint(x: left, y: y), end: CGPoint(x: right, y: y), width: thickness))
                if kind == "vec" || kind == "overrightarrow" {
                    let wing = size * 0.16
                    body.rules.append(MathRule(start: CGPoint(x: right - wing, y: y - wing * 0.6), end: CGPoint(x: right, y: y), width: thickness))
                    body.rules.append(MathRule(start: CGPoint(x: right - wing, y: y + wing * 0.6), end: CGPoint(x: right, y: y), width: thickness))
                    body.ascent = -y + wing * 0.6 + thickness / 2
                } else if kind == "underline" { body.descent = y + thickness / 2 }
                else { body.ascent = -y + thickness / 2 }
            }
            return body
        case .delimited(let left, let child, let right):
            let body = render(child, size: size, fontName: fontName, face: face)
            let delimiterSize = max(size, (body.ascent + body.descent) * 0.98)
            let lhs = text(left, size: delimiterSize, fontName: fontName, face: .roman)
            let rhs = text(right, size: delimiterSize, fontName: fontName, face: .roman)
            let center = (body.descent - body.ascent) / 2
            let lhsY = center - (lhs.descent - lhs.ascent) / 2
            let rhsY = center - (rhs.descent - rhs.ascent) / 2
            let gap = size * 0.04
            var result = MathBox(width: lhs.width + body.width + rhs.width + gap * 2,
                                 ascent: max(body.ascent, max(lhs.ascent - lhsY, rhs.ascent - rhsY)),
                                 descent: max(body.descent, max(lhs.descent + lhsY, rhs.descent + rhsY)), glyphs: [], rules: [])
            result.append(lhs, x: 0, y: lhsY)
            result.append(body, x: lhs.width + gap, y: 0)
            result.append(rhs, x: lhs.width + gap * 2 + body.width, y: rhsY)
            return result
        }
    }
}

private enum MathFace { case italic, roman, bold, monospaced, sansSerif }
private enum MathScriptPlacement { case side, limits }
private indirect enum MathNode {
    case empty
    case text(String, upright: Bool)
    case operation(String)
    case large(String)
    case function(String)
    case space(CGFloat)
    case sequence([MathNode])
    case fraction(MathNode, MathNode)
    case radical(MathNode, MathNode?)
    case scripts(MathNode, MathNode?, MathNode?, MathScriptPlacement)
    case styled(MathNode, MathFace)
    case accent(MathNode, String)
    case delimited(String, MathNode, String)
}

private struct MathBox {
    var width: CGFloat
    var ascent: CGFloat
    var descent: CGFloat
    var glyphs: [MathGlyph]
    var rules: [MathRule]
    static var empty: MathBox { MathBox(width: 0, ascent: 0, descent: 0, glyphs: [], rules: []) }
    static func space(_ width: CGFloat) -> MathBox { MathBox(width: width, ascent: 0, descent: 0, glyphs: [], rules: []) }
    func shifted(x: CGFloat, y: CGFloat) -> MathBox {
        MathBox(width: width, ascent: ascent, descent: descent,
                glyphs: glyphs.map { MathGlyph(text: $0.text, position: CGPoint(x: $0.position.x + x, y: $0.position.y + y),
                                              fontName: $0.fontName, fontSize: $0.fontSize) },
                rules: rules.map { MathRule(start: CGPoint(x: $0.start.x + x, y: $0.start.y + y),
                                           end: CGPoint(x: $0.end.x + x, y: $0.end.y + y), width: $0.width) })
    }
    mutating func append(_ box: MathBox, x: CGFloat, y: CGFloat) {
        let placed = box.shifted(x: x, y: y)
        glyphs.append(contentsOf: placed.glyphs)
        rules.append(contentsOf: placed.rules)
    }
    static func join(_ boxes: [MathBox]) -> MathBox {
        var result = MathBox.empty
        var x: CGFloat = 0
        for box in boxes {
            result.append(box, x: x, y: 0)
            result.ascent = max(result.ascent, box.ascent)
            result.descent = max(result.descent, box.descent)
            // Negative thin spaces tighten a sequence but never shift its first
            // visible atom outside the promised geometry.
            if box.width > 0 { result.width = max(result.width, x + box.width) }
            x = max(0, x + box.width)
        }
        result.width = max(result.width, x)
        return result
    }
}

private struct MathParser {
    private var characters: [Character]
    private var position = 0
    private(set) var unsupported: Set<String> = []
    init(_ source: String) {
        var value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("$$", "$$"), ("$", "$"), ("\\(", "\\)"), ("\\[", "\\]")] {
            if value.hasPrefix(open), value.hasSuffix(close), value.count >= open.count + close.count {
                value = String(value.dropFirst(open.count).dropLast(close.count))
                break
            }
        }
        characters = Array(value.prefix(4097))
        if characters.count > 4096 {
            characters = Array(characters.prefix(4096)) + ["…"]
            unsupported.insert("input-truncated")
        }
    }
    mutating func parse() -> MathNode { sequence(depth: 0) }
    private var current: Character? { position < characters.count ? characters[position] : nil }
    private mutating func skipSpaces() { while let c = current, c.isWhitespace { position += 1 } }
    private func commandAhead() -> String? {
        guard current == "\\" else { return nil }
        var index = position + 1
        var name = ""
        while index < characters.count, asciiLetter(characters[index]) {
            name.append(characters[index]); index += 1
        }
        return name
    }
    private func asciiLetter(_ c: Character) -> Bool {
        c.unicodeScalars.count == 1 && c.unicodeScalars.first!.value < 128 && c.isLetter
    }
    private mutating func command() -> String {
        position += 1 // backslash
        var name = ""
        while let c = current, asciiLetter(c) { name.append(c); position += 1 }
        if name.isEmpty, let c = current { name.append(c); position += 1 }
        return name
    }
    private mutating func sequence(depth: Int, until terminator: Character? = nil,
                                   stopAtRight: Bool = false, enclosingTerminator: Character? = nil) -> MathNode {
        let boundary = terminator ?? enclosingTerminator
        guard depth < 64 else {
            return literalRemainder(until: boundary, consumingTerminator: terminator != nil,
                                    stopAtRight: stopAtRight)
        }
        var nodes: [MathNode] = []
        while let c = current {
            if c == terminator { position += 1; break }
            if let enclosingTerminator, c == enclosingTerminator { break }
            // A missing \right must not consume the enclosing fraction/group
            // or root-index boundary. Its owner still needs to close that scope.
            if stopAtRight && (c == "}" || commandAhead() == "right") { break }
            if c.isWhitespace { position += 1; continue }
            var node = atom(depth: depth + 1, terminator: boundary, stopAtRight: stopAtRight)
            var lower: [MathNode] = [], upper: [MathNode] = []
            var placement: MathScriptPlacement = .side
            while true {
                skipSpaces()
                if let directive = commandAhead(), directive == "limits" || directive == "nolimits" {
                    _ = command()
                    placement = directive == "limits" ? .limits : .side
                    continue
                }
                guard let suffix = current, suffix == "_" || suffix == "^" else { break }
                position += 1
                let argument = required(depth: depth + 1, terminator: boundary, stopAtRight: stopAtRight)
                if suffix == "_" { lower.append(argument) }
                else { upper.append(argument) }
            }
            if !lower.isEmpty || !upper.isEmpty {
                // Repeated suffixes are one flat run, not an unbounded chain
                // of nested sequences that bypasses the parser's depth limit.
                node = .scripts(node, Self.script(lower), Self.script(upper), placement)
            }
            nodes.append(node)
        }
        return nodes.isEmpty ? .empty : .sequence(nodes)
    }
    private static func script(_ nodes: [MathNode]) -> MathNode? {
        guard !nodes.isEmpty else { return nil }
        return nodes.count == 1 ? nodes[0] : .sequence(nodes)
    }
    private func atBoundary(_ terminator: Character?, stopAtRight: Bool) -> Bool {
        current == nil || current == "}" || current == terminator ||
            (stopAtRight && commandAhead() == "right")
    }
    private mutating func required(depth: Int, terminator: Character?, stopAtRight: Bool) -> MathNode {
        skipSpaces()
        guard !atBoundary(terminator, stopAtRight: stopAtRight) else { return .text("?", upright: true) }
        return atom(depth: depth + 1, terminator: terminator, stopAtRight: stopAtRight)
    }
    private mutating func atom(depth: Int, terminator: Character?, stopAtRight: Bool) -> MathNode {
        guard depth < 64 else {
            return literalRemainder(until: terminator ?? "}", consumingTerminator: false,
                                    stopAtRight: stopAtRight)
        }
        guard let c = current else { return .empty }
        if c == "{" { position += 1; return sequence(depth: depth + 1, until: "}") }
        if c != "\\" {
            position += 1
            if "+−-=<>±∓×÷∈∉≤≥≈≠".contains(c) { return .operation(c == "-" ? "−" : String(c)) }
            return .text(String(c), upright: !c.isLetter)
        }
        let name = command()
        switch name {
        case "frac", "dfrac", "tfrac":
            let numerator = required(depth: depth + 1, terminator: terminator, stopAtRight: stopAtRight)
            let denominator = required(depth: depth + 1, terminator: terminator, stopAtRight: stopAtRight)
            return .fraction(numerator, denominator)
        case "sqrt":
            skipSpaces()
            var degree: MathNode?
            if current == "[" {
                position += 1
                degree = sequence(depth: depth + 1, until: "]", stopAtRight: stopAtRight,
                                  enclosingTerminator: terminator)
            }
            return .radical(required(depth: depth + 1, terminator: terminator, stopAtRight: stopAtRight), degree)
        case "left":
            let left = delimiter(stopAtRight: stopAtRight)
            let body = sequence(depth: depth + 1, stopAtRight: true, enclosingTerminator: terminator)
            let right: String
            if commandAhead() == "right" {
                _ = command()
                right = delimiter(stopAtRight: stopAtRight)
            } else { right = "" }
            return .delimited(left, body, right)
        case "right", "big", "Big", "bigg", "Bigg", "bigl", "bigr":
            return .text(delimiter(stopAtRight: stopAtRight), upright: true)
        case "text", "textrm", "operatorname":
            return .text(rawText(terminator: terminator, stopAtRight: stopAtRight), upright: true)
        case "mathrm", "mathnormal", "mathit", "mathbf", "mathsf", "mathtt", "boldsymbol":
            let style: MathFace
            switch name {
            case "mathbf", "boldsymbol": style = .bold
            case "mathtt": style = .monospaced
            case "mathsf": style = .sansSerif
            case "mathit", "mathnormal": style = .italic
            default: style = .roman
            }
            return .styled(required(depth: depth + 1, terminator: terminator, stopAtRight: stopAtRight), style)
        case "overline", "bar", "underline", "hat", "widehat", "vec", "overrightarrow":
            return .accent(required(depth: depth + 1, terminator: terminator, stopAtRight: stopAtRight), name)
        case "sum", "prod", "coprod", "int", "iint", "iiint", "oint", "bigcup", "bigcap":
            return .large(Self.symbols[name] ?? name)
        case "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "log", "ln", "exp", "lim", "max", "min", "sup", "inf", "det", "gcd":
            return .function(name)
        case ",", "thinspace": return .space(1.0 / 6)
        case ":", "medspace": return .space(2.0 / 9)
        case ";", "thickspace": return .space(5.0 / 18)
        case "!", "negthinspace": return .space(-1.0 / 6)
        case "quad": return .space(1)
        case "qquad": return .space(2)
        case " ", "enspace", "enskip", "\\": return .space(0.5)
        case "{", "}", "_", "^", "%", "#", "$", "&", "|": return .text(name, upright: true)
        case "displaystyle", "textstyle", "scriptstyle", "scriptscriptstyle", "limits", "nolimits": return .empty
        default:
            if let symbol = Self.symbols[name] {
                let operation = Self.operators.contains(name)
                return operation ? .operation(symbol) : .text(symbol, upright: !Self.greek.contains(name))
            }
            return .text(unsupportedCommand(name), upright: true)
        }
    }
    private mutating func unsupportedCommand(_ name: String) -> String {
        let literal = "\\" + name
        unsupported.insert(literal)
        return literal
    }
    private mutating func delimiter(stopAtRight: Bool) -> String {
        skipSpaces()
        // A raw "]" can be the delimiter itself inside a root index; only the
        // next token then closes that index. An unescaped group end still belongs
        // to its enclosing scope.
        guard let c = current, c != "}",
              !(stopAtRight && commandAhead() == "right") else { return "" }
        if c == "\\" {
            let name = command()
            if let symbol = Self.symbols[name] { return symbol }
            if ["{", "}", "|", "\\"].contains(name) { return name }
            return unsupportedCommand(name)
        }
        position += 1
        return c == "." ? "" : String(c)
    }
    private mutating func rawText(terminator: Character?, stopAtRight: Bool) -> String {
        skipSpaces()
        guard !atBoundary(terminator, stopAtRight: stopAtRight), let first = current else { return "?" }
        guard first == "{" else {
            if first == "\\" {
                let name = command()
                if ["{", "}", "_", "^", "%", "#", "$", "&", "|", "\\", " "].contains(name) { return name }
                return unsupportedCommand(name)
            }
            position += 1
            return String(first)
        }
        position += 1
        var depth = 1, result = ""
        while let c = current {
            position += 1
            if c == "\\", let next = current, "{}_%#$&\\ ".contains(next) {
                result.append(next); position += 1; continue
            }
            // Grouping braces affect scope; only escaped braces are visible.
            if c == "{" { depth += 1; continue }
            if c == "}" { depth -= 1; if depth == 0 { break }; continue }
            result.append(c)
        }
        return result
    }
    private mutating func literalRemainder(until terminator: Character?, consumingTerminator: Bool = true,
                                          stopAtRight: Bool = false) -> MathNode {
        unsupported.insert("nesting-limit")
        var result = ""
        while let c = current {
            if c == terminator {
                if consumingTerminator { position += 1 }
                break
            }
            if c == "}" || (stopAtRight && commandAhead() == "right") { break }
            position += 1
            result.append(c)
        }
        return .text(result, upright: true)
    }
    private static let greek: Set<String> = ["alpha", "beta", "gamma", "delta", "epsilon", "varepsilon", "zeta", "eta", "theta", "vartheta", "iota", "kappa", "lambda", "mu", "nu", "xi", "omicron", "pi", "varpi", "rho", "varrho", "sigma", "varsigma", "tau", "upsilon", "phi", "varphi", "chi", "psi", "omega"]
    private static let operators: Set<String> = ["pm", "mp", "times", "div", "cdot", "ast", "circ", "bullet", "le", "leq", "ge", "geq", "ne", "neq", "approx", "sim", "simeq", "equiv", "propto", "in", "notin", "ni", "subset", "subseteq", "supset", "supseteq", "cup", "cap", "land", "lor", "to", "rightarrow", "leftarrow", "leftrightarrow", "Rightarrow", "Leftarrow", "Leftrightarrow", "mapsto", "perp", "parallel"]
    private static let symbols: [String: String] = [
        "alpha":"α", "beta":"β", "gamma":"γ", "delta":"δ", "epsilon":"ϵ", "varepsilon":"ε", "zeta":"ζ", "eta":"η",
        "theta":"θ", "vartheta":"ϑ", "iota":"ι", "kappa":"κ", "lambda":"λ", "mu":"μ", "nu":"ν", "xi":"ξ", "omicron":"ο",
        "pi":"π", "varpi":"ϖ", "rho":"ρ", "varrho":"ϱ", "sigma":"σ", "varsigma":"ς", "tau":"τ", "upsilon":"υ",
        "phi":"ϕ", "varphi":"φ", "chi":"χ", "psi":"ψ", "omega":"ω", "Gamma":"Γ", "Delta":"Δ", "Theta":"Θ",
        "Lambda":"Λ", "Xi":"Ξ", "Pi":"Π", "Sigma":"Σ", "Upsilon":"Υ", "Phi":"Φ", "Psi":"Ψ", "Omega":"Ω",
        "pm":"±", "mp":"∓", "times":"×", "div":"÷", "cdot":"·", "ast":"∗", "circ":"∘", "bullet":"•",
        "le":"≤", "leq":"≤", "ge":"≥", "geq":"≥", "ne":"≠", "neq":"≠", "approx":"≈", "sim":"∼", "simeq":"≃", "equiv":"≡", "propto":"∝",
        "in":"∈", "notin":"∉", "ni":"∋", "subset":"⊂", "subseteq":"⊆", "supset":"⊃", "supseteq":"⊇", "cup":"∪", "cap":"∩",
        "land":"∧", "lor":"∨", "neg":"¬", "forall":"∀", "exists":"∃", "emptyset":"∅", "varnothing":"∅",
        "to":"→", "rightarrow":"→", "leftarrow":"←", "leftrightarrow":"↔", "Rightarrow":"⇒", "Leftarrow":"⇐", "Leftrightarrow":"⇔", "mapsto":"↦",
        "infty":"∞", "partial":"∂", "nabla":"∇", "ell":"ℓ", "hbar":"ℏ", "Re":"ℜ", "Im":"ℑ", "aleph":"ℵ",
        "sum":"∑", "prod":"∏", "coprod":"∐", "int":"∫", "iint":"∬", "iiint":"∭", "oint":"∮", "bigcup":"⋃", "bigcap":"⋂",
        "ldots":"…", "dots":"…", "cdots":"⋯", "vdots":"⋮", "ddots":"⋱", "langle":"⟨", "rangle":"⟩",
        "lceil":"⌈", "rceil":"⌉", "lfloor":"⌊", "rfloor":"⌋", "vert":"|", "Vert":"‖", "perp":"⊥", "parallel":"∥", "degree":"°",
        "lbrace":"{", "rbrace":"}", "lbrack":"[", "rbrack":"]", "lvert":"|", "rvert":"|",
        "lVert":"‖", "rVert":"‖", "backslash":"\\"
    ]
}
