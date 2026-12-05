import AppKit
import Foundation
import SwiftUI
import MarginCore

// MARK: - SwiftUI Formula & Mixed Markdown/Cloze Views

@MainActor
public struct NativeMathView: View {
    public let latex: String
    public var fontSize: CGFloat
    public var textRGBA: MarginRGBA
    public var displayMode: Bool
    public var recallMasked: Bool

    @Environment(\.displayScale) private var displayScale
    @State private var activeRequest: NativeMathRenderRequest?
    @State private var renderedRequest: NativeMathRenderRequest?
    @State private var renderedRaster: NativeMathRaster?
    @State private var measuredRequest: NativeMathRenderRequest?
    @State private var measuredSize: CGSize?

    public init(
        latex: String,
        fontSize: CGFloat = 15,
        textRGBA: MarginRGBA = MarginTokens.palette(for: .lightWhite).primaryText,
        displayMode: Bool = true,
        recallMasked: Bool = false
    ) {
        self.latex = latex
        self.fontSize = fontSize
        self.textRGBA = textRGBA
        self.displayMode = displayMode
        self.recallMasked = recallMasked
    }

    public var body: some View {
        let backingScale = max(2.0, min(3.0, max(displayScale, NSScreen.main?.backingScaleFactor ?? 2.0)))
        let request = NativeMathRenderRequest(
            latex: latex,
            fontSize: fontSize,
            rgba: textRGBA,
            displayMode: displayMode,
            scale: backingScale,
            recallMasked: recallMasked
        )
        // Match the canvas's explicit prohibited-activation snapshot context:
        // headless NSHostingView capture cannot wait for SwiftUI task delivery.
        let isOffscreenRendering = NSApp?.activationPolicy() == .prohibited
        let retainedRaster = renderedRequest == request ? renderedRaster : nil
        let raster = isOffscreenRendering
            ? NativeMathRenderer.renderRaster(for: request)
            : retainedRaster ?? NativeMathRenderer.cachedRaster(for: request)
        let size = raster?.size ?? placeholderSize(for: request)
        let safeAspect = max(0.05, size.width / max(1.0, size.height))
        let accessibilityText = raster?.accessibilityText
            ?? (request.recallMasked ? "数学公式" : request.latex)

        ZStack(alignment: .leading) {
            if let image = raster?.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
            } else {
                Color.clear
                    .allowsHitTesting(false)
            }
        }
        .aspectRatio(safeAspect, contentMode: .fit)
        .frame(maxWidth: size.width, maxHeight: size.height, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
        .task(id: request) {
            guard !Task.isCancelled, !isOffscreenRendering else { return }
            activeRequest = request
            renderedRequest = nil
            renderedRaster = nil

            if let cached = NativeMathRenderer.cachedRaster(for: request) {
                measuredRequest = request
                measuredSize = cached.size
                renderedRaster = cached
                renderedRequest = request
                return
            }

            // Publish exact layout before rasterization; color/scale changes
            // retain their previous measured geometry while work is queued.
            guard let size = await NativeMathRenderWorker.shared.measuredSize(for: request),
                  !Task.isCancelled, activeRequest == request else { return }
            measuredRequest = request
            measuredSize = size

            guard let result = await NativeMathRenderWorker.shared.raster(for: request),
                  !Task.isCancelled, activeRequest == request else { return }
            renderedRaster = result
            renderedRequest = request
        }
        .onDisappear {
            activeRequest = nil
            renderedRequest = nil
            renderedRaster = nil
            measuredRequest = nil
            measuredSize = nil
        }
    }

    private func placeholderSize(for request: NativeMathRenderRequest) -> CGSize {
        if let measuredRequest, measuredRequest.hasSameLayout(as: request), let measuredSize {
            return measuredSize
        }
        // Reserve one typographic line only until the worker returns its exact
        // dimensions; never call CoreText or bitmap rendering from a live body.
        return CGSize(
            width: request.latex.isEmpty ? 4 : request.fontSize * 4 + 8,
            height: request.fontSize * (request.displayMode ? 1.5 : 1.0) + 6
        )
    }
}

/// Parses mixed Markdown, block `$$...$$` math, inline `$...$` math, and `{{c1::answer::hint}}` cloze pills.
public struct MixedMathMarkdownView: View {
    public let source: String
    public let palette: MarginThemePalette
    public var fontSize: CGFloat
    public var accentColorIndex: Int
    public var recallMasked: Bool
    public var highlightQuery: String

    @State private var revealedClozeIDs: Set<String> = []

    public init(
        source: String,
        palette: MarginThemePalette,
        fontSize: CGFloat = 13.0,
        accentColorIndex: Int = 0,
        recallMasked: Bool = false,
        highlightQuery: String = ""
    ) {
        self.source = source
        self.palette = palette
        self.fontSize = fontSize
        self.accentColorIndex = accentColorIndex
        self.recallMasked = recallMasked
        self.highlightQuery = highlightQuery
    }

    public enum BlockPart: Identifiable, Sendable, Equatable {
        case displayMath(id: Int, latex: String)
        case codeFence(id: Int, code: String)
        case paragraphLine(id: Int, line: String)

        public var id: Int {
            switch self {
            case .displayMath(let i, _), .codeFence(let i, _), .paragraphLine(let i, _):
                return i
            }
        }
    }

    private enum InlineSegment: Identifiable {
        case plain(id: Int, text: String)
        case inlineMath(id: Int, latex: String, displayMode: Bool)
        case cloze(id: Int, key: String, index: Int, answer: String, hint: String?)
        case inlineCode(id: Int, code: String)

        var id: Int {
            switch self {
            case .plain(let i, _), .inlineMath(let i, _, _), .cloze(let i, _, _, _, _), .inlineCode(let i, _):
                return i
            }
        }
    }

    private var themeInsetSurfaceColor: Color {
        palette.cardElevatedBackground.color
    }

    public var body: some View {
        let cleanedSource = Self.cleanMN4RichHTMLIfNeeded(source)
        let blocks = Self.parseBlocks(from: cleanedSource)
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
            ForEach(blocks) { block in
                switch block {
                case .displayMath(let blockID, let latex):
                    let dmClozeKey = "dm-\(blockID)-\(latex)"
                    let hasCloze = CardClozeMarkup.contains(latex)
                    let maskDisplayMath = hasCloze && recallMasked && !revealedClozeIDs.contains(dmClozeKey)
                    NativeMathView(
                        latex: latex,
                        fontSize: fontSize + 1.5,
                        textRGBA: palette.primaryText,
                        displayMode: true,
                        recallMasked: maskDisplayMath
                    )
                    .padding(.vertical, 5)
                    .padding(.horizontal, MarginTokens.Spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .fill(themeInsetSurfaceColor)
                            .overlay(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .strokeBorder(palette.divider.withOpacity(0.62).color, lineWidth: MarginTokens.Stroke.hairline)
                            )
                    )
                    .onTapGesture {
                        guard hasCloze && recallMasked else { return }
                        if revealedClozeIDs.contains(dmClozeKey) {
                            revealedClozeIDs.remove(dmClozeKey)
                        } else {
                            revealedClozeIDs.insert(dmClozeKey)
                        }
                    }

                case .codeFence(_, let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(size: max(11, fontSize - 1), design: .monospaced))
                            .foregroundStyle(palette.primaryText.color)
                            .padding(MarginTokens.Spacing.sm)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .fill(themeInsetSurfaceColor)
                            .overlay(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                            )
                    )

                case .paragraphLine(_, let line):
                    renderLine(line)
                }
            }
        }
        .onChange(of: source) { _, _ in
            revealedClozeIDs.removeAll()
        }
        .onChange(of: recallMasked) { _, newVal in
            if !newVal {
                revealedClozeIDs.removeAll()
            }
        }
    }

    @ViewBuilder
    private func renderLine(_ rawLine: String) -> some View {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Spacer().frame(height: 2)
        } else if trimmed.hasPrefix("### ") {
            renderInlineSegments(String(trimmed.dropFirst(4)), size: fontSize + 1.0, bold: true)
        } else if trimmed.hasPrefix("## ") {
            renderInlineSegments(String(trimmed.dropFirst(3)), size: fontSize + 2.0, bold: true)
        } else if trimmed.hasPrefix("# ") {
            renderInlineSegments(String(trimmed.dropFirst(2)), size: fontSize + 3.0, bold: true)
        } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
            HStack(alignment: .top, spacing: MarginTokens.Spacing.xs) {
                MarginMN4Icon(.selectionCircleOn, size: max(11.5, fontSize - 0.5), lineWidth: 1.35)
                    .foregroundStyle((palette.isDark ? MarginTokens.swatch(accentColorIndex).base : MarginTokens.swatch(accentColorIndex).cardHeader).color)
                    .padding(.top, 1.5)
                renderInlineSegments(String(trimmed.dropFirst(6)), size: fontSize, bold: false)
                    .opacity(0.76)
            }
        } else if trimmed.hasPrefix("- [ ] ") {
            HStack(alignment: .top, spacing: MarginTokens.Spacing.xs) {
                MarginMN4Icon(.selectionCircleOff, size: max(11.5, fontSize - 0.5), lineWidth: 1.35)
                    .foregroundStyle(palette.mutedText.color)
                    .padding(.top, 1.5)
                renderInlineSegments(String(trimmed.dropFirst(6)), size: fontSize, bold: false)
            }
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
            HStack(alignment: .top, spacing: MarginTokens.Spacing.xs) {
                Circle()
                    .fill((palette.isDark ? MarginTokens.swatch(accentColorIndex).base : MarginTokens.swatch(accentColorIndex).cardHeader).color)
                    .frame(width: 4.5, height: 4.5)
                    .padding(.top, fontSize * 0.48)
                renderInlineSegments(String(trimmed.dropFirst(2)), size: fontSize, bold: false)
            }
        } else if let orderedSplit = Self.splitOrderedListPrefix(trimmed) {
            HStack(alignment: .top, spacing: 5) {
                Text(orderedSplit.prefix)
                    .font(.system(size: max(10.5, fontSize - 0.5), weight: .semibold).monospacedDigit())
                    .foregroundStyle(palette.secondaryText.color)
                    .padding(.top, 0.5)
                renderInlineSegments(orderedSplit.body, size: fontSize, bold: false)
            }
        } else if trimmed.hasPrefix("> ") {
            HStack(alignment: .top, spacing: MarginTokens.Spacing.sm) {
                RoundedRectangle(cornerRadius: 1.25, style: .continuous)
                    .fill(MarginTokens.swatch(accentColorIndex).cardHeader.color)
                    .frame(width: 2.5)
                renderInlineSegments(String(trimmed.dropFirst(2)), size: fontSize, bold: false)
                    .opacity(0.92)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                    .fill(palette.cardElevatedBackground.color)
            )
        } else {
            renderInlineSegments(rawLine, size: fontSize, bold: false)
        }
    }

    private static func splitOrderedListPrefix(_ s: String) -> (prefix: String, body: String)? {
        var digits = ""
        var idx = s.startIndex
        while idx < s.endIndex, s[idx].isNumber, digits.count < 4 {
            digits.append(s[idx])
            idx = s.index(after: idx)
        }
        guard !digits.isEmpty, idx < s.endIndex, s[idx] == "." else { return nil }
        let afterDot = s.index(after: idx)
        guard afterDot < s.endIndex, s[afterDot] == " " else { return nil }
        let bodyStart = s.index(after: afterDot)
        return ("\(digits).", String(s[bodyStart...]))
    }

    /// Converts legacy MarginNote 4 `ZBOOKNOTE` HTML fragments (`<span style="...font-weight: bold...">`, `<br/>`, `<p>`, `<li>`)
    /// and inline MN4 bullet chains (`：- **`) into clean native Markdown text while leaving non-HTML strings, code, and LaTeX untouched.
    public static func cleanMN4RichHTMLIfNeeded(_ raw: String) -> String {
        let hasInlineBulletChain = raw.contains("：- ") || raw.contains("。- ") || raw.contains("；- ") || raw.contains(" • ")
        guard (raw.contains("<") && raw.contains(">")) || raw.contains("&nbsp;") || hasInlineBulletChain else {
            return raw
        }
        var out = raw
        if hasInlineBulletChain && !raw.contains("```") {
            out = out
                .replacingOccurrences(of: "：- ", with: "：\n- ")
                .replacingOccurrences(of: "。- ", with: "。\n- ")
                .replacingOccurrences(of: "；- ", with: "；\n- ")
                .replacingOccurrences(of: " - **", with: "\n- **")
                .replacingOccurrences(of: " • ", with: "\n• ")
        }
        let lower = out.lowercased()
        let looksLikeMN4HTML = lower.contains("<span") || lower.contains("</span")
            || lower.contains("<div") || lower.contains("</div")
            || lower.contains("<p>") || lower.contains("<p ") || lower.contains("</p>")
            || lower.contains("<li") || lower.contains("<ul") || lower.contains("<ol")
            || lower.contains("<br") || lower.contains("<font")
            || lower.contains("<b>") || lower.contains("<strong>")
            || lower.contains("&nbsp;")
        guard looksLikeMN4HTML else { return out }

        // Convert bold `<span style="...font-weight: bold...">...</span>` and `<b>`/`<strong>` to Markdown `**...**`
        if let boldSpanRegex = try? NSRegularExpression(
            pattern: #"<span\b[^>]*font-weight\s*:\s*(?:bold|[6-9]00)[^>]*>([\s\S]*?)</span>"#,
            options: [.caseInsensitive]
        ) {
            let ns = out as NSString
            out = boldSpanRegex.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: ns.length), withTemplate: "**$1**")
        }
        out = out.replacingOccurrences(of: #"<\s*(?:b|strong)\s*>"#, with: "**", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(of: #"</\s*(?:b|strong)\s*>"#, with: "**", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(of: #"<\s*li\b[^>]*>"#, with: "\n- ", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(of: #"<\s*br\s*/?\s*>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(of: #"</\s*(?:p|div|li|ul|ol)\s*>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(of: #"</?\s*(?:span|div|p|font|u|i|em|ul|ol)\b[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
        out = out
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
        while out.contains("\n\n\n") {
            out = out.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return out.trimmingCharacters(in: .newlines)
    }

    private static let cjkTrailingPunctuation: Set<Character> = [
        "，", "。", "、", "；", "：", "！", "？", "）", "》", "】", "」", "』", "”", "’", ",", ".", ";", ":", "!", "?", ")"
    ]

    private struct FlowTextAtom {
        let text: String
        let forceHighlight: Bool
    }

    /// Splits a plain text segment into fine-grained CJK/word/Markdown atoms so `FlowInlineSegmentsView`
    /// wraps smoothly right around inline `{{c1::cloze}}` and `$math$` tokens while preserving multi-char `highlightQuery` hits.
    private static func splitPlainTextIntoFlowAtoms(_ text: String, highlightQuery: String = "") -> [FlowTextAtom] {
        guard !text.isEmpty else { return [] }
        let chars = Array(text)
        let n = chars.count
        let cleanQ = highlightQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var matchedMask = Array(repeating: false, count: n)
        if !cleanQ.isEmpty {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let found = text.range(of: cleanQ, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<text.endIndex) {
                let lo = text.distance(from: text.startIndex, to: found.lowerBound)
                let hi = text.distance(from: text.startIndex, to: found.upperBound)
                if lo >= 0 && hi <= n && lo < hi {
                    for idx in lo..<hi {
                        matchedMask[idx] = true
                    }
                }
                searchStart = found.upperBound
            }
        }

        if n <= 2 && cleanQ.isEmpty {
            return [FlowTextAtom(text: text, forceHighlight: false)]
        }

        var atoms: [FlowTextAtom] = []
        var i = 0

        while i < n {
            // Keep Markdown `**...**` bold span intact as one atom
            if i + 3 < n && chars[i] == "*" && chars[i + 1] == "*" {
                var k = i + 2
                var foundEnd: Int? = nil
                while k + 1 < n {
                    if chars[k] == "*" && chars[k + 1] == "*" {
                        foundEnd = k + 2
                        break
                    }
                    k += 1
                }
                if let end = foundEnd {
                    let allHit = (i..<end).allSatisfy { matchedMask[$0] }
                    atoms.append(FlowTextAtom(text: String(chars[i..<end]), forceHighlight: allHit))
                    i = end
                    continue
                }
            }

            // Keep Markdown `*...*` italic span intact as one atom
            if i + 2 < n && chars[i] == "*" && chars[i + 1] != "*" && chars[i + 1] != " " {
                var k = i + 1
                var foundEnd: Int? = nil
                while k < n {
                    if chars[k] == "*" && chars[k - 1] != " " {
                        foundEnd = k + 1
                        break
                    }
                    k += 1
                }
                if let end = foundEnd {
                    let allHit = (i..<end).allSatisfy { matchedMask[$0] }
                    atoms.append(FlowTextAtom(text: String(chars[i..<end]), forceHighlight: allHit))
                    i = end
                    continue
                }
            }

            let ch = chars[i]
            let scalarVal = ch.unicodeScalars.first?.value ?? 0
            let isCJK = (scalarVal >= 0x2E80 && scalarVal <= 0x9FFF)
                || (scalarVal >= 0xF900 && scalarVal <= 0xFAFF)
                || (scalarVal >= 0x3000 && scalarVal <= 0x303F)
                || (scalarVal >= 0xFF00 && scalarVal <= 0xFFEF)

            if isCJK {
                let leadHit = matchedMask[i]
                var chunk = String(ch)
                i += 1
                while i < n && cjkTrailingPunctuation.contains(chars[i]) && matchedMask[i] == leadHit {
                    chunk.append(chars[i])
                    i += 1
                }
                atoms.append(FlowTextAtom(text: chunk, forceHighlight: leadHit))
            } else {
                let startIdx = i
                var word = ""
                while i < n {
                    if i + 1 < n && chars[i] == "*" && chars[i + 1] == "*" { break }
                    let sv = chars[i].unicodeScalars.first?.value ?? 0
                    if (sv >= 0x2E80 && sv <= 0x9FFF) || (sv >= 0x3000 && sv <= 0x303F) || (sv >= 0xFF00 && sv <= 0xFFEF) {
                        break
                    }
                    let c = chars[i]
                    word.append(c)
                    i += 1
                    if c == " " { break }
                }
                if !word.isEmpty {
                    let allHit = (startIdx..<i).allSatisfy { matchedMask[$0] }
                    atoms.append(FlowTextAtom(text: word, forceHighlight: allHit))
                }
            }
        }
        return atoms
    }

    @ViewBuilder
    private func renderInlineSegments(_ line: String, size: CGFloat, bold: Bool) -> some View {
        let segments = Self.parseInlineSegments(from: line)
        if segments.count == 1, case .plain(_, let txt) = segments[0] {
            styledMarkdownText(txt, size: size, bold: bold, forceHighlight: false)
        } else {
            FlowInlineSegmentsView(spacing: 0, lineSpacing: 4) {
                ForEach(segments) { seg in
                    switch seg {
                    case .plain(_, let txt):
                        let atoms = Self.splitPlainTextIntoFlowAtoms(txt, highlightQuery: highlightQuery)
                        ForEach(Array(atoms.enumerated()), id: \.offset) { _, atom in
                            styledMarkdownText(atom.text, size: size, bold: bold, forceHighlight: atom.forceHighlight)
                        }

                    case .inlineMath(let segID, let latex, let isDisplay):
                        let mathClozeKey = "im-\(segID)-\(latex)"
                        let hasCloze = CardClozeMarkup.contains(latex)
                        let maskInlineMath = hasCloze && recallMasked && !revealedClozeIDs.contains(mathClozeKey)
                        if hasCloze && recallMasked {
                            Button {
                                if revealedClozeIDs.contains(mathClozeKey) {
                                    revealedClozeIDs.remove(mathClozeKey)
                                } else {
                                    revealedClozeIDs.insert(mathClozeKey)
                                }
                            } label: {
                                NativeMathView(
                                    latex: latex,
                                    fontSize: isDisplay ? (size + 1.5) : (size + 0.5),
                                    textRGBA: palette.primaryText,
                                    displayMode: isDisplay,
                                    recallMasked: maskInlineMath
                                )
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(maskInlineMath ? MarginTokens.swatch(accentColorIndex).base.withOpacity(palette.isDark ? 0.30 : 0.38).color : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 2)
                            .help("点击揭晓/遮挡公式内挖空")
                        } else {
                            NativeMathView(
                                latex: latex,
                                fontSize: isDisplay ? (size + 1.5) : (size + 0.5),
                                textRGBA: palette.primaryText,
                                displayMode: isDisplay,
                                recallMasked: false
                            )
                            .padding(.horizontal, 2)
                        }

                    case .inlineCode(_, let code):
                        Text(code)
                            .font(.system(size: max(11, size - 1), design: .monospaced))
                            .foregroundStyle(palette.primaryText.color)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                    .fill(palette.cardElevatedBackground.color)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                            .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                                    )
                            )
                            .padding(.horizontal, 2)

                    case .cloze(_, let key, let cIdx, let answer, let hint):
                        let isHidden = recallMasked && !revealedClozeIDs.contains(key)
                        let swatch = MarginTokens.swatch(accentColorIndex)
                        Button {
                            if recallMasked {
                                if revealedClozeIDs.contains(key) {
                                    revealedClozeIDs.remove(key)
                                } else {
                                    revealedClozeIDs.insert(key)
                                }
                            }
                        } label: {
                            if isHidden {
                                // 1:1 MarginNote 4 Recall Mask Block: solid rounded swatch-tinted mask across all 5 themes
                                HStack(spacing: 3) {
                                    Text(hint?.isEmpty == false ? "[\(hint!)]" : "[ ••• ]")
                                        .font(.system(size: max(11, size - 0.5), weight: .semibold, design: .rounded))
                                        .foregroundStyle(palette.isDark ? swatch.base.color : palette.primaryText.withOpacity(0.88).color)
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 1.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                        .fill(swatch.clozeMaskFill(isDark: palette.isDark).color)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                                .strokeBorder(swatch.borderStroke(isDark: palette.isDark).color, lineWidth: 1.0)
                                        )
                                )
                            } else {
                                // 1:1 MarginNote 4 Emphasis / Cloze Span: pastel header tint + crisp bottom underline (zero neon leak)
                                HStack(alignment: .firstTextBaseline, spacing: 2) {
                                    Text(answer)
                                        .font(.system(size: size, weight: .medium))
                                        .foregroundStyle(palette.primaryText.color)
                                    if cIdx > 1 {
                                        Text("\(cIdx)")
                                            .font(.system(size: max(8.5, size - 4), weight: .bold, design: .rounded))
                                            .foregroundStyle(palette.isDark ? swatch.base.color : swatch.cardHeader.color)
                                            .baselineOffset(3)
                                    }
                                }
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(
                                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                        .fill(swatch.headerFill(isDark: palette.isDark).withOpacity(palette.isDark ? 0.85 : 0.88).color)
                                )
                                .overlay(alignment: .bottom) {
                                    Rectangle()
                                        .fill((palette.isDark ? swatch.base : swatch.cardHeader).withOpacity(0.88).color)
                                        .frame(height: 1.6)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 2)
                        .help(recallMasked ? "点击揭晓或重新遮挡填空" : "填空项 #\(cIdx)")
                    }
                }
            }
        }
    }

    private func styledMarkdownText(_ txt: String, size: CGFloat, bold: Bool, forceHighlight: Bool = false) -> some View {
        let cleanQuery = highlightQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var baseAttr: AttributedString
        if let parsed = try? AttributedString(markdown: txt) {
            baseAttr = parsed
        } else {
            baseAttr = AttributedString(txt)
        }
        if !cleanQuery.isEmpty {
            let hiSwatch = MarginTokens.swatch(palette.preset == .warmParchment ? 8 : 4)
            let hiColor = palette.isDark
                ? hiSwatch.cardHeader.withOpacity(0.42).color
                : hiSwatch.base.withOpacity(palette.preset == .warmParchment ? 0.42 : 0.62).color
            if forceHighlight {
                let fullRange = baseAttr.startIndex..<baseAttr.endIndex
                baseAttr[fullRange].backgroundColor = hiColor
                baseAttr[fullRange].foregroundColor = palette.primaryText.color
            } else {
                let plainStr = String(baseAttr.characters)
                var searchStart = plainStr.startIndex
                while searchStart < plainStr.endIndex,
                      let found = plainStr.range(of: cleanQuery, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<plainStr.endIndex) {
                    if let lower = AttributedString.Index(found.lowerBound, within: baseAttr),
                       let upper = AttributedString.Index(found.upperBound, within: baseAttr) {
                        baseAttr[lower..<upper].backgroundColor = hiColor
                        baseAttr[lower..<upper].foregroundColor = palette.primaryText.color
                    }
                    searchStart = found.upperBound
                }
            }
        }
        return Text(baseAttr)
            .font(.system(size: size, weight: bold ? .semibold : .regular))
            .foregroundStyle(palette.primaryText.color)
    }

    public static func parseBlocks(from raw: String) -> [BlockPart] {
        var parts: [BlockPart] = []
        var nextID = 0
        let lines = raw.components(separatedBy: .newlines)

        // Pre-mark Markdown code fences (``` and ~~~) so inner lines never participate in $$ or \[ math scanning
        var isInsideFence = Array(repeating: false, count: lines.count)
        var activeFenceMarker: String? = nil
        for idx in 0..<lines.count {
            let t = lines[idx].trimmingCharacters(in: .whitespaces)
            if let marker = activeFenceMarker {
                isInsideFence[idx] = true
                if t.hasPrefix(marker) {
                    activeFenceMarker = nil
                }
            } else if t.hasPrefix("```") {
                isInsideFence[idx] = true
                activeFenceMarker = "```"
            } else if t.hasPrefix("~~~") {
                isInsideFence[idx] = true
                activeFenceMarker = "~~~"
            }
        }

        func contiguousMathParagraphEnd(from startIdx: Int) -> Int {
            var k = startIdx + 1
            while k < lines.count {
                if isInsideFence[k] { break }
                let kt = lines[k].trimmingCharacters(in: .whitespaces)
                if kt.isEmpty || kt.hasPrefix("#") || kt.hasPrefix("```") || kt.hasPrefix("~~~") {
                    break
                }
                k += 1
            }
            return k
        }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 1. Protected Code Fence (``` or ~~~)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = trimmed.hasPrefix("~~~") ? "~~~" : "```"
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(marker) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                parts.append(.codeFence(id: nextID, code: codeLines.joined(separator: "\n")))
                nextID += 1
                continue
            }

            // 2. Display Math $$ ... $$
            if trimmed.hasPrefix("$$") {
                let restAfterOpen = String(trimmed.dropFirst(2))
                if let sameLineClose = restAfterOpen.range(of: "$$") {
                    let inner = String(restAfterOpen[..<sameLineClose.lowerBound])
                    let trailing = String(restAfterOpen[sameLineClose.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if trailing.isEmpty &&
                       !inner.trimmingCharacters(in: .whitespaces).isEmpty &&
                       !inner.contains("{{c") &&
                       !inner.contains("{{C") {
                        parts.append(.displayMath(id: nextID, latex: inner))
                        nextID += 1
                        i += 1
                        continue
                    }
                } else if !restAfterOpen.contains("$") {
                    let paraEnd = contiguousMathParagraphEnd(from: i)
                    let openHasInlineBody = !restAfterOpen.trimmingCharacters(in: .whitespaces).isEmpty
                    var foundCloseIdx: Int? = nil

                    for candIdx in (i + 1)..<paraEnd {
                        let candLine = lines[candIdx]
                        let candTrimmed = candLine.trimmingCharacters(in: .whitespaces)
                        let doubleDollarCount = candLine.components(separatedBy: "$$").count - 1
                        if doubleDollarCount == 0 {
                            if candLine.contains("$") {
                                break
                            }
                            continue
                        } else if doubleDollarCount > 1 {
                            break
                        } else {
                            if candTrimmed.hasPrefix("$$") && candTrimmed != "$$" {
                                // Another inline-open `$$ expr` starts a new block -> current `$$` was unclosed
                                break
                            } else if !candTrimmed.hasPrefix("$$") && candTrimmed.hasSuffix("$$") {
                                let prefixBeforeClose = String(candTrimmed.dropLast(2))
                                if prefixBeforeClose.contains("$") {
                                    break
                                }
                                foundCloseIdx = candIdx
                                break
                            } else if candTrimmed == "$$" {
                                if openHasInlineBody {
                                    // Verify within the SAME contiguous paragraph `(candIdx + 1)..<paraEnd`
                                    // that `candIdx` is not the opening `$$` of a subsequent valid paired block.
                                    var openInline = false
                                    var barePending = false
                                    var orphanCloser = false
                                    for laterIdx in (candIdx + 1)..<paraEnd {
                                        let lt = lines[laterIdx].trimmingCharacters(in: .whitespaces)
                                        let ldd = lines[laterIdx].components(separatedBy: "$$").count - 1
                                        guard ldd == 1 else { continue }
                                        if lt.hasPrefix("$$") && lt != "$$" {
                                            if barePending {
                                                orphanCloser = true
                                                barePending = false
                                            }
                                            openInline = true
                                        } else if !lt.hasPrefix("$$") && lt.hasSuffix("$$") {
                                            if openInline {
                                                openInline = false
                                            } else if barePending {
                                                barePending = false
                                            } else {
                                                orphanCloser = true
                                            }
                                        } else if lt == "$$" {
                                            if openInline {
                                                openInline = false
                                            } else if barePending {
                                                barePending = false
                                            } else {
                                                barePending = true
                                            }
                                        }
                                    }
                                    if orphanCloser || barePending {
                                        break
                                    }
                                }
                                foundCloseIdx = candIdx
                                break
                            } else {
                                break
                            }
                        }
                    }

                    if let closeLineIdx = foundCloseIdx {
                        var mathLines: [String] = []
                        if !restAfterOpen.isEmpty { mathLines.append(restAfterOpen) }
                        for midIdx in (i + 1)..<closeLineIdx {
                            mathLines.append(lines[midIdx])
                        }
                        let closeLine = lines[closeLineIdx]
                        if let endRange = closeLine.range(of: "$$", options: .backwards) {
                            let prefix = String(closeLine[..<endRange.lowerBound])
                            if !prefix.trimmingCharacters(in: .whitespaces).isEmpty {
                                mathLines.append(prefix)
                            }
                        }
                        let joinedLatex = mathLines.joined(separator: "\n")
                        if !joinedLatex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                           !joinedLatex.contains("$") {
                            parts.append(.displayMath(id: nextID, latex: joinedLatex))
                            nextID += 1
                            i = closeLineIdx + 1
                            continue
                        }
                    }
                }
            } else if trimmed.hasPrefix("\\[") {
                let restAfterOpen = String(trimmed.dropFirst(2))
                if let sameLineClose = restAfterOpen.range(of: "\\]") {
                    let inner = String(restAfterOpen[..<sameLineClose.lowerBound])
                    let trailing = String(restAfterOpen[sameLineClose.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if trailing.isEmpty &&
                       !inner.trimmingCharacters(in: .whitespaces).isEmpty &&
                       !inner.contains("{{c") &&
                       !inner.contains("{{C") {
                        parts.append(.displayMath(id: nextID, latex: inner))
                        nextID += 1
                        i += 1
                        continue
                    }
                } else if !restAfterOpen.contains("$") {
                    let paraEnd = contiguousMathParagraphEnd(from: i)
                    var foundCloseIdx: Int? = nil
                    for candIdx in (i + 1)..<paraEnd {
                        let candTrimmed = lines[candIdx].trimmingCharacters(in: .whitespaces)
                        if candTrimmed.contains("\\[") {
                            break
                        }
                        if lines[candIdx].contains("\\]") {
                            if !candTrimmed.hasSuffix("\\]") {
                                break
                            }
                            foundCloseIdx = candIdx
                            break
                        } else if lines[candIdx].contains("$") {
                            break
                        }
                    }
                    if let closeLineIdx = foundCloseIdx {
                        var mathLines: [String] = []
                        if !restAfterOpen.isEmpty { mathLines.append(restAfterOpen) }
                        for midIdx in (i + 1)..<closeLineIdx {
                            mathLines.append(lines[midIdx])
                        }
                        let closeLine = lines[closeLineIdx]
                        if let endRange = closeLine.range(of: "\\]", options: .backwards) {
                            let prefix = String(closeLine[..<endRange.lowerBound])
                            if !prefix.trimmingCharacters(in: .whitespaces).isEmpty {
                                mathLines.append(prefix)
                            }
                        }
                        let joinedLatex = mathLines.joined(separator: "\n")
                        if !joinedLatex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                           !joinedLatex.contains("$") {
                            parts.append(.displayMath(id: nextID, latex: joinedLatex))
                            nextID += 1
                            i = closeLineIdx + 1
                            continue
                        }
                    }
                }
            }

            parts.append(.paragraphLine(id: nextID, line: line))
            nextID += 1
            i += 1
        }
        return parts
    }

    private static func parseInlineSegments(from line: String) -> [InlineSegment] {
        let rawTokens = NativeMathInlineTokenizer.tokenize(line, parseInlineCode: true)
        var segments: [InlineSegment] = []
        segments.reserveCapacity(rawTokens.count)
        for (nextID, tok) in rawTokens.enumerated() {
            switch tok {
            case .plain(let text):
                segments.append(.plain(id: nextID, text: text))
            case .math(let latex, let displayMode):
                segments.append(.inlineMath(id: nextID, latex: latex, displayMode: displayMode))
            case .cloze(let cIdx, let answer, let hint):
                segments.append(.cloze(id: nextID, key: "\(nextID)-\(cIdx)-\(answer)", index: cIdx, answer: answer, hint: hint))
            case .inlineCode(let code):
                segments.append(.inlineCode(id: nextID, code: code))
            }
        }
        return segments
    }
}

// MARK: - Shared Zero-Overhead Math / Cloze / Code Inline Tokenizer (`$$...$$`, `\[...\]`, `\(...\)`, `$...$`)

public enum NativeMathInlineTokenizer {
    public enum Token: Sendable, Equatable {
        case plain(String)
        case math(latex: String, displayMode: Bool)
        case cloze(index: Int, answer: String, hint: String?)
        case inlineCode(String)
    }

    @inline(__always)
    public static func containsMathDelimiters(_ text: String) -> Bool {
        guard text.contains("$") || text.contains("\\") else { return false }
        if text.contains("$") { return true }
        return text.contains("\\(") || text.contains("\\[")
    }

    public static func tokenize(_ source: String, parseInlineCode: Bool = false) -> [Token] {
        guard !source.isEmpty else { return [] }
        var tokens: [Token] = []
        let chars = Array(source)
        let n = chars.count
        var i = 0
        var plainBuffer = ""
        let clozeScanner = (source.contains("{{c") || source.contains("{{C"))
            ? CardClozeMarkup.Scanner(source) : nil
        var utf16Offsets: [Int] = []
        if clozeScanner != nil {
            utf16Offsets.reserveCapacity(n + 1)
            utf16Offsets.append(0)
            var offset = 0
            for character in chars {
                offset += String(character).utf16.count
                utf16Offsets.append(offset)
            }
        }

        func flushPlain() {
            if !plainBuffer.isEmpty {
                tokens.append(.plain(plainBuffer))
                plainBuffer = ""
            }
        }

        while i < n {
            // Scan only the current plain-text context; code/math branches skip their bodies.
            if chars[i] == "{", let clozeScanner,
               let cloze = clozeScanner.token(atUTF16Offset: utf16Offsets[i]) {
                let endOffset = NSMaxRange(cloze.range)
                var endIndex = i + 1
                while endIndex < n && utf16Offsets[endIndex] < endOffset {
                    endIndex += 1
                }
                if utf16Offsets[endIndex] == endOffset {
                    flushPlain()
                    tokens.append(.cloze(
                        index: max(1, cloze.index),
                        answer: cloze.answer,
                        hint: cloze.hint
                    ))
                    i = endIndex
                    continue
                }
            }

            // 2. Inline code `` `...` ``
            if parseInlineCode && chars[i] == "`" {
                var endTick: Int?
                var k = i + 1
                while k < n {
                    if chars[k] == "`" {
                        endTick = k
                        break
                    }
                    k += 1
                }
                if let end = endTick, end > i + 1 {
                    flushPlain()
                    tokens.append(.inlineCode(String(chars[(i + 1)..<end])))
                    i = end + 1
                    continue
                }
            }

            // 3. Display math `$$...$$`
            if i + 3 < n,
               chars[i] == "$", chars[i + 1] == "$",
               (i == 0 || chars[i - 1] != "\\") {
                var endDoubleDollar: Int?
                var k = i + 2
                while k + 1 < n {
                    if chars[k] == "$" && chars[k + 1] == "$" && chars[k - 1] != "\\" {
                        endDoubleDollar = k
                        break
                    }
                    k += 1
                }
                if let end = endDoubleDollar, end > i + 2 {
                    let latex = String(chars[(i + 2)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !latex.isEmpty {
                        flushPlain()
                        tokens.append(.math(latex: latex, displayMode: true))
                        i = end + 2
                        continue
                    }
                }
            }

            // 4. Display math `\[...\]`
            if i + 3 < n, chars[i] == "\\", chars[i + 1] == "[" {
                var endBracket: Int?
                var k = i + 2
                while k + 1 < n {
                    if chars[k] == "\\" && chars[k + 1] == "]" {
                        endBracket = k
                        break
                    }
                    k += 1
                }
                if let end = endBracket, end > i + 2 {
                    let latex = String(chars[(i + 2)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !latex.isEmpty {
                        flushPlain()
                        tokens.append(.math(latex: latex, displayMode: true))
                        i = end + 2
                        continue
                    }
                }
            }

            // 5. Inline math `\(...\)`
            if i + 3 < n, chars[i] == "\\", chars[i + 1] == "(" {
                var endParen: Int?
                var k = i + 2
                while k + 1 < n {
                    if chars[k] == "\\" && chars[k + 1] == ")" {
                        endParen = k
                        break
                    }
                    k += 1
                }
                if let end = endParen, end > i + 2 {
                    let latex = String(chars[(i + 2)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !latex.isEmpty {
                        flushPlain()
                        tokens.append(.math(latex: latex, displayMode: false))
                        i = end + 2
                        continue
                    }
                }
            }

            // 6. Inline math `$...$`
            if chars[i] == "$", (i == 0 || chars[i - 1] != "\\") {
                var endDollar: Int?
                var k = i + 1
                while k < n {
                    if chars[k] == "$" && chars[k - 1] != "\\" {
                        endDollar = k
                        break
                    }
                    k += 1
                }
                if let end = endDollar, end > i + 1 {
                    let latex = String(chars[(i + 1)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !latex.isEmpty {
                        flushPlain()
                        tokens.append(.math(latex: latex, displayMode: false))
                        i = end + 1
                        continue
                    }
                }
            }

            plainBuffer.append(chars[i])
            i += 1
        }
        flushPlain()
        return tokens
    }
}

struct FlowInlineSegmentsView: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 600
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        var usedMaxW: CGFloat = 0

        for sub in subviews {
            let sz = sub.sizeThatFits(.init(width: maxW, height: nil))
            if x > 0 && x + sz.width > maxW {
                usedMaxW = max(usedMaxW, x)
                x = 0
                y += rowH + lineSpacing
                rowH = 0
            }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
        usedMaxW = max(usedMaxW, max(0, x - spacing))
        return CGSize(width: min(maxW, usedMaxW), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxW = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var rowItems: [(LayoutSubview, CGSize)] = []
        var rowH: CGFloat = 0

        func flushRow() {
            var cx = bounds.minX
            for (sv, sz) in rowItems {
                let offsetY = y + (rowH - sz.height) * 0.5
                sv.place(at: CGPoint(x: cx, y: offsetY), proposal: .init(width: sz.width, height: sz.height))
                cx += sz.width + spacing
            }
            rowItems.removeAll(keepingCapacity: true)
        }

        for sub in subviews {
            let sz = sub.sizeThatFits(.init(width: maxW, height: nil))
            if !rowItems.isEmpty && (x - bounds.minX) + sz.width > maxW {
                flushRow()
                x = bounds.minX
                y += rowH + lineSpacing
                rowH = 0
            }
            rowItems.append((sub, sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
        if !rowItems.isEmpty {
            flushRow()
        }
    }
}
