import Foundation
import MarginCore

// MARK: - MarginNote 4 Progressive Cloze & Occlusion Reveal Modes

/// Exact 3 MarginNote 4 Cloze reveal modes (`Localizable.strings`: `全遮单显` / `全遮全显` / `单遮单显`).
public enum ClozeRevealMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Hide ALL clozes (`c1, c2, c3...`), reveal ONE step-by-step on Space / tap (`全遮单显` — Progressive Cloze Reveal).
    case hideAllRevealOne
    /// Hide ALL clozes on front, reveal ALL simultaneously on flip (`全遮全显`).
    case hideAllRevealAll
    /// Hide ONE target group (`c_k`) while sibling clozes stay visible as context (`单遮单显` — Anki/MN classic).
    case hideOneRevealAll

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .hideAllRevealOne: return "全遮单显 (渐进揭示)"
        case .hideAllRevealAll: return "全遮全显"
        case .hideOneRevealAll: return "单遮单显"
        }
    }

    public var shortLabel: String {
        switch self {
        case .hideAllRevealOne: return "渐进揭示"
        case .hideAllRevealAll: return "全遮全显"
        case .hideOneRevealAll: return "单遮单显"
        }
    }
}

// MARK: - Parsed Cloze Token & Inline Renderable Segment

public struct ProgressiveClozeToken: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: Int
    public let groupIndex: Int
    public let groupTag: String // e.g. "c1", "c2"
    public let answer: String
    public let hint: String?
    public let utf16Location: Int
    public let utf16Length: Int

    public init(
        id: Int,
        groupIndex: Int,
        groupTag: String,
        answer: String,
        hint: String?,
        utf16Location: Int,
        utf16Length: Int
    ) {
        self.id = id
        self.groupIndex = groupIndex
        self.groupTag = groupTag
        self.answer = answer
        self.hint = hint
        self.utf16Location = utf16Location
        self.utf16Length = utf16Length
    }
}

public struct ParsedProgressiveCloze: Codable, Equatable, Hashable, Sendable {
    public let rawMarkup: String
    public let hasCloze: Bool
    public let orderedGroupIndices: [Int]
    public let tokens: [ProgressiveClozeToken]
    public let plainText: String

    public init(
        rawMarkup: String,
        hasCloze: Bool,
        orderedGroupIndices: [Int],
        tokens: [ProgressiveClozeToken],
        plainText: String
    ) {
        self.rawMarkup = rawMarkup
        self.hasCloze = hasCloze
        self.orderedGroupIndices = orderedGroupIndices
        self.tokens = tokens
        self.plainText = plainText
    }
}

public enum ProgressiveClozeSegment: Identifiable, Equatable, Hashable, Sendable {
    case text(id: Int, value: String)
    case blank(
        id: Int,
        tokenID: Int,
        groupIndex: Int,
        answer: String,
        hint: String?,
        isRevealed: Bool,
        isNextFocus: Bool
    )

    public var id: Int {
        switch self {
        case .text(let id, _): return id
        case .blank(let id, _, _, _, _, _, _): return id
        }
    }
}

// MARK: - Progressive Cloze Parser Engine

public enum ProgressiveClozeEngine {
    private static let htmlClozeSpanRegex: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: #"<(?:span[^>]*class=['"][^'"]*cloze[^'"]*['"][^>]*|cloze)>([\s\S]*?)</(?:span|cloze)>"#,
            options: [.caseInsensitive]
        )
    }()

    /// Pre-cleans MarginNote 4 HTML cloze spans (`<span class="cloze">...</span>`) into `==...==` before group numbering.
    private static func preprocessHTMLClozeSpans(_ raw: String) -> String {
        guard raw.contains("<") && (raw.localizedCaseInsensitiveContains("cloze") || raw.contains("<br")) else {
            return raw
        }
        var work = raw
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
        let ns = work as NSString
        let matches = htmlClozeSpanRegex.matches(in: work, options: [], range: NSRange(location: 0, length: ns.length))
        if !matches.isEmpty {
            work = htmlClozeSpanRegex.stringByReplacingMatches(
                in: work,
                options: [],
                range: NSRange(location: 0, length: ns.length),
                withTemplate: "==$1=="
            )
        }
        return work
    }

    private struct ScannedBraceMatch {
        let startUTF16: Int
        let endUTF16: Int
        let innerStartUTF16: Int
        let innerEndUTF16: Int
        let explicitGroup: Int?
        let isCanonicalLowercaseC: Bool
    }

    /// Exact pure-Swift UTF-16 scanner equivalent to `\{\{(?:[cC]([1-9]\d{0,2})::)?([^{}]+)\}\}`.
    private static func scanBraceClozes(in utf16: [UInt16]) -> [ScannedBraceMatch] {
        let count = utf16.count
        guard count >= 5 else { return [] }
        var matches: [ScannedBraceMatch] = []
        var i = 0
        while i + 1 < count {
            if utf16[i] == 0x7B && utf16[i + 1] == 0x7B { // `{{`
                var j = i + 2
                var hitBrace = false
                while j + 1 < count {
                    let u = utf16[j]
                    if u == 0x7B { // `{` invalidates this candidate (can restart at j)
                        hitBrace = true
                        break
                    }
                    if u == 0x7D {
                        if utf16[j + 1] == 0x7D { // `}}`
                            if j > i + 2 {
                                var explicitGroup: Int? = nil
                                var innerStart = i + 2
                                var isLowerC = false
                                // Check optional `[cC]([1-9]\d{0,2})::`
                                let c = utf16[i + 2]
                                if (c == 0x63 || c == 0x43), i + 5 < j {
                                    let d0 = utf16[i + 3]
                                    if d0 >= 0x31 && d0 <= 0x39 { // `1`..`9`
                                        var num = Int(d0 - 0x30)
                                        var dEnd = i + 4
                                        var digits = 1
                                        while dEnd < j && digits < 3 {
                                            let du = utf16[dEnd]
                                            if du >= 0x30 && du <= 0x39 {
                                                num = num * 10 + Int(du - 0x30)
                                                dEnd += 1
                                                digits += 1
                                            } else {
                                                break
                                            }
                                        }
                                        if dEnd + 2 < j && utf16[dEnd] == 0x3A && utf16[dEnd + 1] == 0x3A {
                                            explicitGroup = num
                                            innerStart = dEnd + 2
                                            isLowerC = (c == 0x63)
                                        }
                                    }
                                }
                                matches.append(ScannedBraceMatch(
                                    startUTF16: i,
                                    endUTF16: j + 2,
                                    innerStartUTF16: innerStart,
                                    innerEndUTF16: j,
                                    explicitGroup: explicitGroup,
                                    isCanonicalLowercaseC: isLowerC
                                ))
                                i = j + 2
                                hitBrace = false
                                break
                            }
                        }
                        // Single `}` inside `[^{}]+` invalidates match
                        hitBrace = true
                        j += 1
                        break
                    }
                    j += 1
                }
                if hitBrace {
                    i = j
                } else if j + 1 >= count {
                    break
                }
            } else {
                i += 1
            }
        }
        return matches
    }

    private struct ScannedHighlightMatch {
        let startUTF16: Int
        let endUTF16: Int
        let innerStartUTF16: Int
        let innerEndUTF16: Int
    }

    /// Exact pure-Swift UTF-16 scanner equivalent to `==([^=\n]+)==`.
    private static func scanMarkdownHighlights(in utf16: [UInt16]) -> [ScannedHighlightMatch] {
        let count = utf16.count
        guard count >= 5 else { return [] }
        var matches: [ScannedHighlightMatch] = []
        var i = 0
        while i + 1 < count {
            if utf16[i] == 0x3D && utf16[i + 1] == 0x3D { // `==`
                var j = i + 2
                var matched = false
                while j + 1 < count {
                    let u = utf16[j]
                    if u == 0x0A { // `\n`
                        i = j + 1
                        matched = true
                        break
                    }
                    if u == 0x3D {
                        if utf16[j + 1] == 0x3D && j > i + 2 {
                            matches.append(ScannedHighlightMatch(
                                startUTF16: i,
                                endUTF16: j + 2,
                                innerStartUTF16: i + 2,
                                innerEndUTF16: j
                            ))
                            i = j + 2
                            matched = true
                            break
                        }
                        // Single `=` breaks `[^=\n]+`; advance to j so `===foo==` catches `==foo==`
                        i = j
                        matched = true
                        break
                    }
                    j += 1
                }
                if !matched {
                    break
                }
            } else {
                i += 1
            }
        }
        return matches
    }

    @inline(__always)
    private static func splitAnswerAndHint(from inner: String) -> (answer: String, hint: String?) {
        if let sep = inner.range(of: "::") {
            let answer = String(inner[..<sep.lowerBound])
            let hintRaw = String(inner[sep.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (answer, hintRaw.isEmpty ? nil : hintRaw)
        }
        return (inner, nil)
    }

    @inline(__always)
    private static func sliceUTF16(_ utf16: [UInt16], _ start: Int, _ end: Int) -> String {
        guard start < end else { return "" }
        return String(decoding: utf16[start..<end], as: UTF16.self)
    }

    /// Normalizes `==emphasis==`, HTML `<span class="cloze">`, unnumbered `{{answer}}` / `{{answer::hint}}`, and uppercase `{{C1::answer}}`
    /// into canonical `{{cN::answer}}` / `{{cN::answer::hint}}` while preserving explicit `{{c1::...}}` groups.
    public static func normalizeMarkup(_ rawInput: String) -> String {
        let input = preprocessHTMLClozeSpans(rawInput)
        guard !input.isEmpty else { return input }
        let hasEq = input.contains("==")
        let hasBrace = input.contains("{{")
        guard hasEq || hasBrace else { return input }

        let utf16 = Array(input.utf16)
        let braceMatches = hasBrace ? scanBraceClozes(in: utf16) : []

        // Fast path: already canonical `{{cN::...}}` with no `==` highlights — zero string rebuild!
        if !hasEq && !braceMatches.isEmpty {
            var allCanonical = true
            for bm in braceMatches {
                if bm.explicitGroup == nil || !bm.isCanonicalLowercaseC {
                    allCanonical = false
                    break
                }
            }
            if allCanonical {
                return input
            }
        }

        var usedGroups = Set<Int>()
        for bm in braceMatches {
            if let g = bm.explicitGroup { usedGroups.insert(g) }
        }

        let highlightMatches: [ScannedHighlightMatch] = hasEq
            ? scanMarkdownHighlights(in: utf16).filter { hm in
                !braceMatches.contains { bm in
                    max(hm.startUTF16, bm.startUTF16) < min(hm.endUTF16, bm.endUTF16)
                }
            }
            : []

        enum CandidateKind {
            case brace(explicitGroup: Int?, innerStart: Int, innerEnd: Int)
            case highlight(innerStart: Int, innerEnd: Int)
        }
        struct Candidate {
            let startUTF16: Int
            let endUTF16: Int
            let kind: CandidateKind
        }

        var candidates: [Candidate] = []
        candidates.reserveCapacity(braceMatches.count + highlightMatches.count)
        for bm in braceMatches {
            candidates.append(Candidate(
                startUTF16: bm.startUTF16,
                endUTF16: bm.endUTF16,
                kind: .brace(explicitGroup: bm.explicitGroup, innerStart: bm.innerStartUTF16, innerEnd: bm.innerEndUTF16)
            ))
        }
        for hm in highlightMatches {
            candidates.append(Candidate(
                startUTF16: hm.startUTF16,
                endUTF16: hm.endUTF16,
                kind: .highlight(innerStart: hm.innerStartUTF16, innerEnd: hm.innerEndUTF16)
            ))
        }

        guard !candidates.isEmpty else { return input }
        if !braceMatches.isEmpty && !highlightMatches.isEmpty {
            candidates.sort { $0.startUTF16 < $1.startUTF16 }
        }

        var result = ""
        result.reserveCapacity(input.utf8.count + candidates.count * 6)
        var cursor = 0
        var nextGroup = 1

        for cand in candidates {
            if cand.startUTF16 > cursor {
                result += sliceUTF16(utf16, cursor, cand.startUTF16)
            }

            switch cand.kind {
            case .brace(let explicitGroup, let innerStart, let innerEnd):
                let inner = sliceUTF16(utf16, innerStart, innerEnd)
                let (rawAnswer, _) = splitAnswerAndHint(from: inner)
                if rawAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result += sliceUTF16(utf16, cand.startUTF16, cand.endUTF16)
                } else if let groupNum = explicitGroup {
                    result += "{{c\(groupNum)::\(inner)}}"
                } else {
                    while usedGroups.contains(nextGroup) {
                        nextGroup += 1
                    }
                    usedGroups.insert(nextGroup)
                    result += "{{c\(nextGroup)::\(inner)}}"
                    nextGroup += 1
                }

            case .highlight(let innerStart, let innerEnd):
                let inner = sliceUTF16(utf16, innerStart, innerEnd).trimmingCharacters(in: .whitespacesAndNewlines)
                if inner.isEmpty {
                    result += sliceUTF16(utf16, cand.startUTF16, cand.endUTF16)
                } else {
                    while usedGroups.contains(nextGroup) {
                        nextGroup += 1
                    }
                    usedGroups.insert(nextGroup)
                    result += "{{c\(nextGroup)::\(inner)}}"
                    nextGroup += 1
                }
            }

            cursor = cand.endUTF16
        }

        if cursor < utf16.count {
            result += sliceUTF16(utf16, cursor, utf16.count)
        }
        return result
    }

    /// Parses Cloze markup into ordered groups and tokens with full CJK/Emoji UTF-16 safety.
    public static func parse(_ rawInput: String) -> ParsedProgressiveCloze {
        guard !rawInput.isEmpty else {
            return ParsedProgressiveCloze(rawMarkup: rawInput, hasCloze: false, orderedGroupIndices: [], tokens: [], plainText: rawInput)
        }
        let hasLess = rawInput.utf8.contains(0x3C)
        let hasEq = rawInput.contains("==")
        let hasBrace = rawInput.contains("{{")
        guard hasLess || hasEq || hasBrace else {
            return ParsedProgressiveCloze(rawMarkup: rawInput, hasCloze: false, orderedGroupIndices: [], tokens: [], plainText: rawInput)
        }

        // Single-pass fast path: canonical `{{cN::...}}` without HTML spans or `==...==` avoids double UTF-16 scanning.
        if !hasLess && !hasEq && hasBrace {
            let utf16 = Array(rawInput.utf16)
            let matches = scanBraceClozes(in: utf16)
            if matches.isEmpty {
                return ParsedProgressiveCloze(rawMarkup: rawInput, hasCloze: false, orderedGroupIndices: [], tokens: [], plainText: rawInput)
            }
            var allCanonical = true
            for bm in matches {
                if bm.explicitGroup == nil || !bm.isCanonicalLowercaseC {
                    allCanonical = false
                    break
                }
            }
            if allCanonical {
                return buildParsedCloze(from: rawInput, utf16: utf16, matches: matches)
            }
        }

        let normalized = normalizeMarkup(rawInput)
        guard !normalized.isEmpty, normalized.contains("{{") else {
            return ParsedProgressiveCloze(
                rawMarkup: rawInput,
                hasCloze: false,
                orderedGroupIndices: [],
                tokens: [],
                plainText: rawInput
            )
        }

        let utf16 = Array(normalized.utf16)
        let matches = scanBraceClozes(in: utf16)
        guard !matches.isEmpty else {
            return ParsedProgressiveCloze(
                rawMarkup: normalized,
                hasCloze: false,
                orderedGroupIndices: [],
                tokens: [],
                plainText: normalized
            )
        }
        return buildParsedCloze(from: normalized, utf16: utf16, matches: matches)
    }

    private static func buildParsedCloze(
        from normalized: String,
        utf16: [UInt16],
        matches: [ScannedBraceMatch]
    ) -> ParsedProgressiveCloze {
        var tokens: [ProgressiveClozeToken] = []
        tokens.reserveCapacity(matches.count)
        var orderedGroups: [Int] = []
        orderedGroups.reserveCapacity(matches.count)
        var seenGroups = Set<Int>()
        var plain = ""
        plain.reserveCapacity(normalized.utf8.count)
        var cursor = 0
        var autoUnnumberedCounter = 1

        for (idx, match) in matches.enumerated() {
            let inner = sliceUTF16(utf16, match.innerStartUTF16, match.innerEndUTF16)
            let (answer, hint) = splitAnswerAndHint(from: inner)
            guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            let groupIndex: Int
            if let parsedNum = match.explicitGroup {
                autoUnnumberedCounter = max(autoUnnumberedCounter, parsedNum + 1)
                groupIndex = parsedNum
            } else {
                groupIndex = autoUnnumberedCounter
                autoUnnumberedCounter += 1
            }

            if match.startUTF16 > cursor {
                plain += sliceUTF16(utf16, cursor, match.startUTF16)
            }
            plain += answer
            cursor = match.endUTF16

            if seenGroups.insert(groupIndex).inserted {
                orderedGroups.append(groupIndex)
            }

            tokens.append(
                ProgressiveClozeToken(
                    id: idx,
                    groupIndex: groupIndex,
                    groupTag: "c\(groupIndex)",
                    answer: answer,
                    hint: hint,
                    utf16Location: match.startUTF16,
                    utf16Length: match.endUTF16 - match.startUTF16
                )
            )
        }

        guard !tokens.isEmpty else {
            return ParsedProgressiveCloze(
                rawMarkup: normalized,
                hasCloze: false,
                orderedGroupIndices: [],
                tokens: [],
                plainText: normalized
            )
        }

        if cursor < utf16.count {
            plain += sliceUTF16(utf16, cursor, utf16.count)
        }

        return ParsedProgressiveCloze(
            rawMarkup: normalized,
            hasCloze: true,
            orderedGroupIndices: orderedGroups,
            tokens: tokens,
            plainText: plain
        )
    }

    /// Computes interactive inline segments supporting progressive reveal (`Space` or individual tap).
    public static func buildSegments(
        from parsed: ParsedProgressiveCloze,
        mode: ClozeRevealMode = .hideAllRevealOne,
        activeTargetGroup: Int? = nil,
        revealedTokenIDs: Set<Int> = [],
        revealedGroupIndices: Set<Int> = [],
        revealAll: Bool = false
    ) -> [ProgressiveClozeSegment] {
        guard parsed.hasCloze else {
            return parsed.rawMarkup.isEmpty ? [] : [.text(id: 0, value: parsed.rawMarkup)]
        }

        let utf16 = Array(parsed.rawMarkup.utf16)
        var output: [ProgressiveClozeSegment] = []
        output.reserveCapacity(parsed.tokens.count * 2 + 1)
        var cursor = 0
        var segID = 0

        var nextUnrevealedTokenID: Int? = nil
        if !revealAll {
            var bestGroup = Int.max
            var bestID = Int.max
            for token in parsed.tokens {
                if mode == .hideOneRevealAll, let target = activeTargetGroup, token.groupIndex != target {
                    continue
                }
                if revealedTokenIDs.contains(token.id) || revealedGroupIndices.contains(token.groupIndex) {
                    continue
                }
                if token.groupIndex < bestGroup || (token.groupIndex == bestGroup && token.id < bestID) {
                    bestGroup = token.groupIndex
                    bestID = token.id
                    nextUnrevealedTokenID = token.id
                }
            }
        }

        for token in parsed.tokens {
            if token.utf16Location > cursor {
                output.append(.text(id: segID, value: sliceUTF16(utf16, cursor, token.utf16Location)))
                segID += 1
            }

            let isContextVisible = (mode == .hideOneRevealAll) && (activeTargetGroup != nil) && (token.groupIndex != activeTargetGroup)
            if isContextVisible {
                output.append(.text(id: segID, value: token.answer))
                segID += 1
            } else {
                let revealed = revealAll || revealedTokenIDs.contains(token.id) || revealedGroupIndices.contains(token.groupIndex)
                output.append(
                    .blank(
                        id: segID,
                        tokenID: token.id,
                        groupIndex: token.groupIndex,
                        answer: token.answer,
                        hint: token.hint,
                        isRevealed: revealed,
                        isNextFocus: token.id == nextUnrevealedTokenID
                    )
                )
                segID += 1
            }

            cursor = token.utf16Location + token.utf16Length
        }

        if cursor < utf16.count {
            output.append(.text(id: segID, value: sliceUTF16(utf16, cursor, utf16.count)))
        }

        return output
    }

    /// Splits a flat segment list into visual lines on `\r\n` / `\n` inside `.text` segments
    /// so multi-line cloze cards render explicit line breaks instead of collapsing onto one line.
    public static func splitSegmentsIntoLines(_ segments: [ProgressiveClozeSegment]) -> [[ProgressiveClozeSegment]] {
        guard !segments.isEmpty else { return [] }
        var lines: [[ProgressiveClozeSegment]] = [[]]
        var nextTextID = (segments.map(\.id).max() ?? 0) + 10_000
        for seg in segments {
            switch seg {
            case .text(_, let value):
                let normalized = value
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                if !normalized.contains("\n") {
                    if !normalized.isEmpty {
                        lines[lines.count - 1].append(seg)
                    }
                } else {
                    let parts = normalized.components(separatedBy: "\n")
                    for (idx, part) in parts.enumerated() {
                        if idx > 0 {
                            lines.append([])
                        }
                        if !part.isEmpty {
                            lines[lines.count - 1].append(.text(id: nextTextID, value: part))
                            nextTextID += 1
                        }
                    }
                }
            case .blank:
                lines[lines.count - 1].append(seg)
            }
        }
        return lines
    }

    /// Plain-text masked preview (e.g. `"心理学家 [人物] 提出了 […]"`) for deck lists and CLI output.
    public static func maskedPlainPreview(_ rawInput: String, activeTargetGroup: Int? = nil) -> String {
        let parsed = parse(rawInput)
        guard parsed.hasCloze else { return rawInput }
        let utf16 = Array(parsed.rawMarkup.utf16)
        var out = ""
        out.reserveCapacity(parsed.rawMarkup.utf8.count)
        var cursor = 0
        for token in parsed.tokens {
            if token.utf16Location > cursor {
                out += sliceUTF16(utf16, cursor, token.utf16Location)
            }
            if let target = activeTargetGroup, token.groupIndex != target {
                out += token.answer
            } else if let hint = token.hint, !hint.isEmpty {
                out += "[\(hint)]"
            } else {
                out += "[…]"
            }
            cursor = token.utf16Location + token.utf16Length
        }
        if cursor < utf16.count {
            out += sliceUTF16(utf16, cursor, utf16.count)
        }
        return out
    }

    /// Wraps a selected substring as `{{cN::selected::hint}}` inside unclozed text, or appends a new Cloze blank when absent.
    public static func wrapSubstringAsCloze(in text: String, substring: String, hint: String? = nil) -> String {
        let trimmedSub = substring.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSub.isEmpty else { return text }
        let parsed = parse(text)
        let nextIndex = max(MarginWorkspaceStore.nextClozeIndex(in: text), (parsed.orderedGroupIndices.max() ?? 0) + 1)
        let hintPart = (hint?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? "::\(hint!)" : ""
        let token = "{{c\(nextIndex)::\(trimmedSub)\(hintPart)}}"
        if let nsRange = MarginWorkspaceStore.findUnclozedRange(of: trimmedSub, in: text),
           let swiftRange = Range(nsRange, in: text) {
            var copy = text
            copy.replaceSubrange(swiftRange, with: token)
            return copy
        }
        if text.contains(trimmedSub) {
            return text
        }
        return text.isEmpty ? token : "\(text) \(token)"
    }

    /// Isolates a single target cloze group (`c_k`) as `{{c1::answer::hint}}` while restoring all sibling groups to plain-text context.
    public static func isolateGroup(_ targetGroup: Int, in parsed: ParsedProgressiveCloze) -> String {
        guard parsed.hasCloze else { return parsed.rawMarkup }
        let ns = parsed.rawMarkup as NSString
        var output = ""
        var cursor = 0
        for token in parsed.tokens {
            let prefixLen = token.utf16Location - cursor
            if prefixLen > 0 {
                output += ns.substring(with: NSRange(location: cursor, length: prefixLen))
            }
            if token.groupIndex == targetGroup {
                let hintSuffix = (token.hint?.isEmpty == false) ? "::\(token.hint!)" : ""
                output += "{{c1::\(token.answer)\(hintSuffix)}}"
            } else {
                output += token.answer
            }
            cursor = token.utf16Location + token.utf16Length
        }
        if cursor < ns.length {
            output += ns.substring(from: cursor)
        }
        return output
    }
}

// MARK: - Smart Flashcard & Deck Generator (MindMap Branch / Excerpts / Clozes)

public struct DeckGenerationOptions: Codable, Equatable, Sendable {
    public var studySetID: String
    public var deckName: String?
    public var rootBranchNodeID: String?
    public var includeNodes: Bool
    public var includeUnlinkedExcerpts: Bool
    public var preferredModeForPlainCards: FlashcardQuestionMode
    public var splitMultiClozeIntoSeparateCards: Bool
    public var filterColorIndices: Set<Int>
    public var filterTags: Set<String>
    public var onlyEmphasisOrCloze: Bool

    public init(
        studySetID: String,
        deckName: String? = nil,
        rootBranchNodeID: String? = nil,
        includeNodes: Bool = true,
        includeUnlinkedExcerpts: Bool = true,
        preferredModeForPlainCards: FlashcardQuestionMode = .titleToContent,
        splitMultiClozeIntoSeparateCards: Bool = false,
        filterColorIndices: Set<Int> = [],
        filterTags: Set<String> = [],
        onlyEmphasisOrCloze: Bool = false
    ) {
        self.studySetID = studySetID
        self.deckName = deckName
        self.rootBranchNodeID = rootBranchNodeID
        self.includeNodes = includeNodes
        self.includeUnlinkedExcerpts = includeUnlinkedExcerpts
        self.preferredModeForPlainCards = preferredModeForPlainCards
        self.splitMultiClozeIntoSeparateCards = splitMultiClozeIntoSeparateCards
        self.filterColorIndices = filterColorIndices
        self.filterTags = filterTags
        self.onlyEmphasisOrCloze = onlyEmphasisOrCloze
    }
}

public struct DeckGenerationSummary: Codable, Equatable, Sendable {
    public let studySetID: String
    public let deckName: String
    public let createdCount: Int
    public let updatedCount: Int
    public let skippedCount: Int
    public let totalDeckCards: Int
    public let generatedCards: [Flashcard]

    public init(
        studySetID: String,
        deckName: String,
        createdCount: Int,
        updatedCount: Int,
        skippedCount: Int,
        totalDeckCards: Int,
        generatedCards: [Flashcard]
    ) {
        self.studySetID = studySetID
        self.deckName = deckName
        self.createdCount = createdCount
        self.updatedCount = updatedCount
        self.skippedCount = skippedCount
        self.totalDeckCards = totalDeckCards
        self.generatedCards = generatedCards
    }
}

/// Result of an explicit source refresh. Card membership and scheduling are not
/// changed; skipped records retain their existing question content.
public struct ExistingFlashcardRefreshSummary: Codable, Equatable, Sendable {
    public let requestedCount: Int
    public let updatedCardIDs: [String]
    public let updatedCount: Int
    public let unchangedCount: Int
    public let missingCardCount: Int
    public let unlinkedCardCount: Int
    public let unavailableSourceCount: Int
    public let unmatchedSplitClozeCount: Int
    public let skippedCount: Int

    public init(
        requestedCount: Int,
        updatedCardIDs: [String],
        unchangedCount: Int,
        missingCardCount: Int,
        unlinkedCardCount: Int,
        unavailableSourceCount: Int,
        unmatchedSplitClozeCount: Int
    ) {
        self.requestedCount = requestedCount
        self.updatedCardIDs = updatedCardIDs
        self.updatedCount = updatedCardIDs.count
        self.unchangedCount = unchangedCount
        self.missingCardCount = missingCardCount
        self.unlinkedCardCount = unlinkedCardCount
        self.unavailableSourceCount = unavailableSourceCount
        self.unmatchedSplitClozeCount = unmatchedSplitClozeCount
        self.skippedCount = missingCardCount + unlinkedCardCount
            + unavailableSourceCount + unmatchedSplitClozeCount
    }
}

public enum FlashcardDeckGenerator {
    /// Returns `true` strictly when `cardID` ends with a `#c<digits>` split-cloze suffix (`#c\d+$`),
    /// avoiding false positives on deck names starting with `c` (such as `<nodeID>#chapter1` or `<nodeID>#core`).
    public static func isSplitClozeCardID(_ cardID: String) -> Bool {
        guard let range = cardID.range(of: "#c", options: .backwards) else { return false }
        let suffix = cardID[range.upperBound...]
        return !suffix.isEmpty && suffix.allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    /// Resolves the canonical target deck name matching `generateDeck` rules.
    public static func resolveDeckName(
        studySetID: String,
        deckName: String?,
        rootBranchNodeID: String?,
        in database: MarginDatabase
    ) -> String {
        let study = database.getStudySet(id: studySetID)
        let custom = deckName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let custom, !custom.isEmpty { return custom }
        guard let branch = rootBranchNodeID, !branch.isEmpty else { return study?.title ?? "默认卡片组" }
        var title: String?
        if let saved = try? database.studyMindMap(id: studySetID),
           let book = try? StudyXmindMigration.decodeWorkbook(saved.payload),
           let id = try? StudyXmindMigration.resolveTopics([branch], in: book)[branch] {
            title = book.sheets.lazy.compactMap { $0.find(id)?.title }.first
        } else { title = database.getNode(id: branch)?.title }
        return generatedDeckName(custom: nil, study: study, branch: title)
    }

    private static func generatedDeckName(custom: String?, study: StudySet?, branch: String?) -> String {
        if let name = custom?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        if let branch, !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(study?.title ?? "学习集") · \(branch)"
        }
        return study?.title ?? "默认卡片组"
    }

    /// Lists all review card decks with real-time per-state (`New / Learning / Review`) & due counts.
    public static func listDecks(
        studySetID: String? = nil,
        at now: Date = Date(),
        in database: MarginDatabase
    ) -> [DeckSummaryMetric] {
        let scheduler = FSRSv5Scheduler.load(from: database)
        let report = ReviewAnalyticsEngine.computeStats(
            studySetID: studySetID,
            in: database,
            scheduler: scheduler,
            now: now
        )
        return report.deckBreakdowns
    }

    /// Generates or refreshes flashcards from a StudySet's MindMap branches, Excerpts, and Cloze annotations.
    /// Preserves existing FSRS/SM-2 scheduling state (`stability`, `difficulty`, `reps`, `dueAt`) when refreshing!
    @discardableResult
    public static func generateDeck(
        options: DeckGenerationOptions,
        in database: MarginDatabase,
        now: Date = Date()
    ) throws -> DeckGenerationSummary {
        let study = database.getStudySet(id: options.studySetID)
        let allExcerpts = database.listExcerpts(studySetID: options.studySetID)
        let rawNodes = database.listNodes(studySetID: options.studySetID)
        let allNodes: [MindMapNode]
        var rootID = options.rootBranchNodeID
        if let requested = rootID, let study, try database.studyMindMapRevision(id: study.id) != nil {
            let opened = try StudyXmindMigration.openWorkbook(studyID: study.id, database: database)
            let graph = StudyXmindNodeProjection(workbook: opened.workbook, study: study, legacyNodes: rawNodes, excerpts: allExcerpts)
            guard let topic = try StudyXmindMigration.resolveTopics([requested], in: opened.workbook)[requested],
                  let projectedID = graph.nodeID(forTopicID: topic) else { throw StudyXmindError.unresolvedTopic(requested) }
            rootID = projectedID
            allNodes = graph.nodes
        } else { allNodes = rawNodes }
        let branchTitle = rootID.flatMap { id in allNodes.first { $0.id == id }?.title }
        let resolvedDeckName = generatedDeckName(custom: options.deckName, study: study, branch: branchTitle)
        let excerptsByID = Dictionary(uniqueKeysWithValues: allExcerpts.map { ($0.id, $0) })
        let allowedNodeIDs: Set<String>? = {
            guard let rootID else { return nil }
            var childrenMap: [String: Set<String>] = [:]
            for n in allNodes {
                if let pid = n.parentID {
                    childrenMap[pid, default: []].insert(n.id)
                }
                if let oid = n.childMindMapOwnerID {
                    childrenMap[oid, default: []].insert(n.id)
                }
            }
            var visited: Set<String> = [rootID]
            var queue: [String] = [rootID]
            var head = 0
            while head < queue.count {
                let current = queue[head]
                head += 1
                for childID in childrenMap[current] ?? [] where visited.insert(childID).inserted {
                    queue.append(childID)
                }
            }
            return visited
        }()

        var createdCount = 0
        var updatedCount = 0
        var skippedCount = 0
        var touchedCards: [Flashcard] = []
        var linkedExcerptIDs = Set<String>()

        for n in allNodes {
            if let eid = n.excerptID { linkedExcerptIDs.insert(eid) }
            for mid in n.mergedExcerptIDs { linkedExcerptIDs.insert(mid) }
        }

        try database.inTransaction {
            // Read question provenance under the same writer transaction that
            // regenerates cards; a just-saved manual question must not be missed.
            let existingCards = database.listFlashcards(studySetID: options.studySetID)
            let protectedCardIDs = Set(existingCards.filter { $0.isQuestionManuallyEdited == true }.map(\.id))

            let existingByID = Dictionary(existingCards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let candidateNodeIDs = Set(allNodes.map(\.id))
            var existingNodePoolByDeckKey: [String: [Flashcard]] = [:]
            var existingExcerptPoolByDeckKey: [String: [Flashcard]] = [:]
            for card in existingCards {
                let trimmedDeck = card.deckName.trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveDeck = trimmedDeck.isEmpty ? resolvedDeckName : card.deckName
                // An excerpt can point directly to a native topic with no study-card row.
                // Match its existing card through the same source used by this generation.
                if let nid = card.sourceNodeID, candidateNodeIDs.contains(nid) {
                    let dKey = "\(nid)#\(effectiveDeck)"
                    existingNodePoolByDeckKey[dKey, default: []].append(card)
                } else if let eid = card.sourceExcerptID {
                    let dKey = "\(eid)#\(effectiveDeck)"
                    existingExcerptPoolByDeckKey[dKey, default: []].append(card)
                }
            }

            var identityPreservingCardIDs = Set<String>()

            if options.includeNodes {
                let hasChildNodes = allNodes.contains(where: { $0.parentID != nil })
                let candidateNodes = allNodes.filter { node in
                    // Skip structural root nodes that have no excerpt, no comments, no cloze, and no substantive body text
                    if node.parentID == nil && node.childMindMapOwnerID == nil && hasChildNodes {
                        let cleanBody = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let hasRootContent = node.excerptID != nil ||
                            !node.mergedExcerptIDs.isEmpty ||
                            !node.comments.isEmpty ||
                            node.title.contains("{{") ||
                            (!cleanBody.isEmpty && cleanBody != "核心知识框架根节点")
                        if !hasRootContent {
                            return false
                        }
                    }
                    if let allowed = allowedNodeIDs, !allowed.contains(node.id) { return false }
                    if !options.filterColorIndices.isEmpty && !options.filterColorIndices.contains(node.colorIndex) {
                        return false
                    }
                    if !options.filterTags.isEmpty && options.filterTags.isDisjoint(with: Set(node.tags)) {
                        return false
                    }
                    return true
                }

                for node in candidateNodes {
                    let linkedExcerpt = node.excerptID.flatMap { excerptsByID[$0] }
                    let mergedTexts: [String] = node.mergedExcerptIDs.compactMap { eid in
                        excerptsByID[eid].map(Self.alignedClozeMarkup(for:))
                    }
                    let commentTexts = node.comments
                        .map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }

                    let rawExcerptMarkup = linkedExcerpt.map(Self.alignedClozeMarkup(for:)) ?? ""
                    let cleanNodeBody = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanLinkedText = linkedExcerpt?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let primaryCandidates: [String]
                    if !rawExcerptMarkup.isEmpty,
                       rawExcerptMarkup.contains("{{"),
                       !cleanNodeBody.contains("{{"),
                       (node.mergedExcerptIDs.isEmpty || cleanNodeBody == cleanLinkedText || cleanLinkedText.contains(cleanNodeBody)) {
                        primaryCandidates = [rawExcerptMarkup] + mergedTexts
                    } else if !rawExcerptMarkup.isEmpty && cleanNodeBody == cleanLinkedText {
                        primaryCandidates = [rawExcerptMarkup] + mergedTexts
                    } else {
                        primaryCandidates = [node.bodyText, rawExcerptMarkup] + mergedTexts
                    }
                    let combinedBody = Self.deduplicatePreferringCloze(
                        candidates: primaryCandidates
                    ).joined(separator: "\n\n")

                    let cleanTitle = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let fullClozeCandidate = [cleanTitle, combinedBody, commentTexts.joined(separator: "\n")]
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n")
                    let parsedCloze = ProgressiveClozeEngine.parse(fullClozeCandidate)
                    let isEmphasisNode = (linkedExcerpt?.isEmphasis == true) || parsedCloze.hasCloze

                    if options.onlyEmphasisOrCloze && !isEmphasisNode {
                        skippedCount += 1
                        continue
                    }

                    if cleanTitle.isEmpty && combinedBody.isEmpty && commentTexts.isEmpty && node.imagePath == nil && linkedExcerpt?.imagePath == nil {
                        skippedCount += 1
                        continue
                    }

                    let resolvedMode: FlashcardQuestionMode
                    let frontTitle: String
                    let frontPrompt: String
                    let backContent: String
                    let clozeMarkup: String

                    if parsedCloze.hasCloze {
                        resolvedMode = .cloze
                        let titleCloze = ProgressiveClozeEngine.parse(cleanTitle)
                        let bodyCloze = ProgressiveClozeEngine.parse(combinedBody.isEmpty ? fullClozeCandidate : combinedBody)
                        let titleRedundantWithBody = !cleanTitle.isEmpty && !combinedBody.isEmpty
                            && Self.isTitleRedundantWithBody(title: cleanTitle, body: combinedBody)
                        if titleRedundantWithBody {
                            if bodyCloze.hasCloze {
                                clozeMarkup = bodyCloze.rawMarkup
                            } else if titleCloze.hasCloze {
                                clozeMarkup = titleCloze.rawMarkup
                            } else {
                                let deduped = [combinedBody, commentTexts.joined(separator: "\n")]
                                    .filter { !$0.isEmpty }
                                    .joined(separator: "\n")
                                clozeMarkup = ProgressiveClozeEngine.normalizeMarkup(deduped)
                            }
                        } else if titleCloze.hasCloze && !combinedBody.isEmpty && bodyCloze.hasCloze {
                            clozeMarkup = ProgressiveClozeEngine.normalizeMarkup("\(cleanTitle)\n\(combinedBody)")
                        } else {
                            clozeMarkup = bodyCloze.hasCloze ? bodyCloze.rawMarkup : parsedCloze.rawMarkup
                        }
                        if cleanTitle.isEmpty {
                            frontTitle = "挖空记忆卡"
                        } else if titleRedundantWithBody {
                            let cleanFirstLine = ProgressiveClozeEngine.parse(clozeMarkup).plainText
                                .components(separatedBy: .newlines).first ?? ""
                            frontTitle = Self.smartTruncateTitle(
                                ProgressiveClozeEngine.maskedPlainPreview(cleanTitle),
                                limit: max(36, min(64, cleanFirstLine.count))
                            )
                        } else {
                            frontTitle = ProgressiveClozeEngine.maskedPlainPreview(cleanTitle)
                        }
                        frontPrompt = ProgressiveClozeEngine.maskedPlainPreview(clozeMarkup)
                        backContent = Self.deduplicatePreferringCloze(
                            candidates: [ProgressiveClozeEngine.parse(clozeMarkup).plainText] + commentTexts
                        ).joined(separator: "\n\n")
                    } else if !commentTexts.isEmpty && (!combinedBody.isEmpty || !cleanTitle.isEmpty) && options.preferredModeForPlainCards == .excerptToComment {
                        resolvedMode = .excerptToComment
                        frontTitle = cleanTitle.isEmpty ? "摘录批注卡" : cleanTitle
                        frontPrompt = combinedBody.isEmpty ? cleanTitle : combinedBody
                        backContent = Self.deduplicatePreferringCloze(candidates: commentTexts).joined(separator: "\n\n")
                        clozeMarkup = ""
                    } else if !cleanTitle.isEmpty && (!combinedBody.isEmpty || !commentTexts.isEmpty) && cleanTitle != combinedBody {
                        resolvedMode = options.preferredModeForPlainCards == .frontBack ? .frontBack : .titleToContent
                        frontTitle = cleanTitle
                        frontPrompt = cleanTitle
                        backContent = Self.deduplicatePreferringCloze(
                            candidates: [combinedBody] + commentTexts
                        ).joined(separator: "\n\n")
                        clozeMarkup = ""
                    } else {
                        let singleText = !combinedBody.isEmpty ? combinedBody : cleanTitle
                        if options.preferredModeForPlainCards != .frontBack && singleText.count > 14 {
                            let autoMarkup = Self.makeSmartClozeFromSentence(singleText)
                            let autoParsed = ProgressiveClozeEngine.parse(autoMarkup)
                            if autoParsed.hasCloze {
                                resolvedMode = .cloze
                                frontTitle = cleanTitle.isEmpty ? "重点回忆卡" : Self.smartTruncateTitle(cleanTitle, limit: 36)
                                frontPrompt = ProgressiveClozeEngine.maskedPlainPreview(autoMarkup)
                                backContent = singleText
                                clozeMarkup = autoMarkup
                            } else {
                                resolvedMode = .frontBack
                                frontTitle = Self.smartTruncateTitle(singleText, limit: 32)
                                let cleanPrompt = Self.smartTruncateTitle(singleText, limit: 240)
                                frontPrompt = cleanPrompt
                                backContent = singleText
                                clozeMarkup = ""
                            }
                        } else if !singleText.isEmpty || node.imagePath != nil || linkedExcerpt?.imagePath != nil {
                            resolvedMode = .frontBack
                            frontTitle = singleText.isEmpty ? "图文闪卡" : Self.smartTruncateTitle(singleText, limit: 32)
                            frontPrompt = singleText.isEmpty ? "请辨识并回忆此截图摘录的核心内容" : Self.smartTruncateTitle(singleText, limit: 240)
                            backContent = commentTexts.isEmpty ? (singleText.isEmpty ? "参见原书截图" : singleText) : ([singleText] + commentTexts).filter { !$0.isEmpty }.joined(separator: "\n\n")
                            clozeMarkup = ""
                        } else {
                            skippedCount += 1
                            continue
                        }
                    }

                    let resolvedDocID = node.documentID ?? linkedExcerpt?.documentID
                    let rawPage = node.pageIndex ?? linkedExcerpt?.pageIndex
                    let resolvedPage: Int? = rawPage.flatMap { p in
                        guard p >= 0 else { return nil }
                        if (p + 1) >= 0x10000 {
                            let low = (p + 1) & 0xFF
                            return low > 0 ? (low - 1) : nil
                        }
                        return p < 10_000 ? p : nil
                    }
                    let resolvedRect = node.highlightRect ?? linkedExcerpt?.rects.first
                    let resolvedImage = node.imagePath ?? linkedExcerpt?.imagePath
                    let mergedTags = (node.tags + (linkedExcerpt?.tags ?? [])).uniquedSchedulerItems()

                    let nodeDeckKey = "\(node.id)#\(resolvedDeckName)"
                    let nodePool = existingNodePoolByDeckKey[nodeDeckKey] ?? []
                    let splitParsedNode = (resolvedMode == .cloze) ? ProgressiveClozeEngine.parse(clozeMarkup) : nil
                    let proposedNodeIDs: [String]
                    if options.splitMultiClozeIntoSeparateCards, let splitParsedNode,
                       splitParsedNode.orderedGroupIndices.count > 1 {
                        proposedNodeIDs = splitParsedNode.orderedGroupIndices.map { "\(nodeDeckKey)#c\($0)" }
                    } else {
                        proposedNodeIDs = [Self.isSplitClozeCardID(nodeDeckKey) ? "\(nodeDeckKey)#base" : nodeDeckKey]
                    }
                    if nodePool.contains(where: { $0.isQuestionManuallyEdited == true })
                        || !protectedCardIDs.isDisjoint(with: proposedNodeIDs) {
                        // Also reserve IDs retained by a custom card moved to another
                        // deck. Never adopt it through the positional-ID fallback.
                        identityPreservingCardIDs.formUnion(nodePool.map(\.id))
                        if nodePool.isEmpty { skippedCount += 1 }
                        continue
                    }

                    if options.splitMultiClozeIntoSeparateCards,
                       let splitParsedNode,
                       splitParsedNode.orderedGroupIndices.count > 1 {
                        let groups = splitParsedNode.orderedGroupIndices
                        var consumedIDs = Set<String>()
                        var survivingIDs = Set<String>()
                        var orderedSurvivingIDs: [String] = []

                        struct SplitGroupSpec {
                            let splitIdx: Int
                            let gIdx: Int
                            let singleCloze: String
                            let splitID: String
                            let splitTitle: String
                            let splitPrompt: String
                            let answers: [String]
                        }
                        let specs: [SplitGroupSpec] = groups.enumerated().map { splitIdx, gIdx in
                            let singleCloze = ProgressiveClozeEngine.isolateGroup(gIdx, in: splitParsedNode)
                            let splitID = "\(node.id)#\(resolvedDeckName)#c\(gIdx)"
                            let answers = splitParsedNode.tokens.filter { $0.groupIndex == gIdx }.map(\.answer)
                            return SplitGroupSpec(
                                splitIdx: splitIdx,
                                gIdx: gIdx,
                                singleCloze: singleCloze,
                                splitID: splitID,
                                splitTitle: "\(frontTitle) (\(splitIdx + 1)/\(groups.count))",
                                splitPrompt: ProgressiveClozeEngine.maskedPlainPreview(singleCloze),
                                answers: answers
                            )
                        }
                        let candAnswersByID: [String: [String]] = Dictionary(
                            nodePool.map { ($0.id, ProgressiveClozeEngine.parse($0.clozeMarkup).tokens.map(\.answer)) },
                            uniquingKeysWith: { first, _ in first }
                        )

                        // Pass 1: Semantic cloze match (exact isolated markup, then exact cloze answer list) so renumbering c3->c2 preserves FSRS progress & logs
                        var matchedByGroup: [Int: Flashcard] = [:]
                        for spec in specs {
                            let exactMarkupCands = nodePool.filter { !consumedIDs.contains($0.id) && $0.clozeMarkup == spec.singleCloze }
                            if let bestExact = Self.selectBestProgressCard(from: exactMarkupCands) {
                                matchedByGroup[spec.gIdx] = bestExact
                                consumedIDs.insert(bestExact.id)
                                continue
                            }
                            if !spec.answers.isEmpty {
                                let sameAnswerCands = nodePool.filter {
                                    !consumedIDs.contains($0.id) && candAnswersByID[$0.id] == spec.answers
                                }
                                if let bestAns = Self.selectBestProgressCard(from: sameAnswerCands) {
                                    matchedByGroup[spec.gIdx] = bestAns
                                    consumedIDs.insert(bestAns.id)
                                }
                            }
                        }
                        // Pass 2: Positional ID / legacy base card fallback for edited answers
                        for spec in specs where matchedByGroup[spec.gIdx] == nil {
                            if let exact = existingByID[spec.splitID], !consumedIDs.contains(exact.id) {
                                matchedByGroup[spec.gIdx] = exact
                                consumedIDs.insert(exact.id)
                            } else if spec.splitIdx == 0 {
                                let baseCandidates = nodePool.filter { !consumedIDs.contains($0.id) && !Self.isSplitClozeCardID($0.id) }
                                if let legacy = Self.selectBestProgressCard(from: baseCandidates) {
                                    matchedByGroup[spec.gIdx] = legacy
                                    consumedIDs.insert(legacy.id)
                                }
                            }
                        }

                        var stagedTempTargets = Set<String>()
                        for spec in specs {
                            orderedSurvivingIDs.append(spec.splitID)
                            survivingIDs.insert(spec.splitID)
                            if var existing = matchedByGroup[spec.gIdx] {
                                let previousCardID = existing.id
                                existing.id = spec.splitID
                                existing.deckName = resolvedDeckName
                                existing.questionMode = .cloze
                                existing.frontTitle = spec.splitTitle
                                existing.frontPrompt = spec.splitPrompt
                                existing.backContent = backContent
                                existing.clozeMarkup = spec.singleCloze
                                existing.documentID = resolvedDocID
                                existing.pageIndex = resolvedPage
                                existing.highlightRect = resolvedRect
                                existing.imagePath = resolvedImage
                                existing.tags = mergedTags
                                existing.colorIndex = node.colorIndex
                                try database.upsertFlashcard(existing)
                                if previousCardID != spec.splitID {
                                    try database.rebindReviewLogs(
                                        fromCardID: previousCardID,
                                        toCardID: "__rebind_tmp__\(spec.splitID)",
                                        studySetID: options.studySetID
                                    )
                                    stagedTempTargets.insert(spec.splitID)
                                }
                                updatedCount += 1
                                touchedCards.append(existing)
                            } else {
                                let card = Flashcard(
                                    id: spec.splitID,
                                    studySetID: options.studySetID,
                                    deckName: resolvedDeckName,
                                    sourceNodeID: node.id,
                                    sourceExcerptID: node.excerptID,
                                    documentID: resolvedDocID,
                                    pageIndex: resolvedPage,
                                    highlightRect: resolvedRect,
                                    questionMode: .cloze,
                                    frontTitle: spec.splitTitle,
                                    frontPrompt: spec.splitPrompt,
                                    backContent: backContent,
                                    clozeMarkup: spec.singleCloze,
                                    imagePath: resolvedImage,
                                    tags: mergedTags,
                                    colorIndex: node.colorIndex,
                                    dueAt: now,
                                    createdAt: now
                                )
                                try database.upsertFlashcard(card)
                                createdCount += 1
                                touchedCards.append(card)
                            }
                        }
                        for stale in nodePool where !survivingIDs.contains(stale.id) {
                            if !consumedIDs.contains(stale.id), let primarySurvivorID = orderedSurvivingIDs.first {
                                try database.rebindReviewLogs(
                                    fromCardID: stale.id,
                                    toCardID: "__rebind_tmp__\(primarySurvivorID)",
                                    studySetID: options.studySetID
                                )
                                stagedTempTargets.insert(primarySurvivorID)
                            }
                            try database.deleteFlashcard(id: stale.id)
                        }
                        for finalID in stagedTempTargets {
                            try database.rebindReviewLogs(
                                fromCardID: "__rebind_tmp__\(finalID)",
                                toCardID: finalID,
                                studySetID: options.studySetID
                            )
                        }
                    } else if var existing = Self.selectBestProgressCard(from: nodePool) {
                        let previousCardID = existing.id
                        if Self.isSplitClozeCardID(existing.id) {
                            let fallbackID = Self.isSplitClozeCardID(nodeDeckKey) ? "\(nodeDeckKey)#base" : nodeDeckKey
                            existing.id = nodePool.first(where: { !Self.isSplitClozeCardID($0.id) })?.id ?? fallbackID
                        }
                        existing.deckName = resolvedDeckName
                        existing.questionMode = resolvedMode
                        existing.frontTitle = frontTitle
                        existing.frontPrompt = frontPrompt
                        existing.backContent = backContent
                        existing.clozeMarkup = clozeMarkup
                        existing.documentID = resolvedDocID
                        existing.pageIndex = resolvedPage
                        existing.highlightRect = resolvedRect
                        existing.imagePath = resolvedImage
                        existing.tags = mergedTags
                        existing.colorIndex = node.colorIndex
                        try database.upsertFlashcard(existing)
                        if previousCardID != existing.id {
                            try database.rebindReviewLogs(
                                fromCardID: previousCardID,
                                toCardID: existing.id,
                                studySetID: options.studySetID
                            )
                        }
                        updatedCount += 1
                        touchedCards.append(existing)
                        for stale in nodePool where stale.id != existing.id {
                            try database.rebindReviewLogs(
                                fromCardID: stale.id,
                                toCardID: existing.id,
                                studySetID: options.studySetID
                            )
                            try database.deleteFlashcard(id: stale.id)
                        }
                    } else {
                        let card = Flashcard(
                            studySetID: options.studySetID,
                            deckName: resolvedDeckName,
                            sourceNodeID: node.id,
                            sourceExcerptID: node.excerptID,
                            documentID: resolvedDocID,
                            pageIndex: resolvedPage,
                            highlightRect: resolvedRect,
                            questionMode: resolvedMode,
                            frontTitle: frontTitle,
                            frontPrompt: frontPrompt,
                            backContent: backContent,
                            clozeMarkup: clozeMarkup,
                            imagePath: resolvedImage,
                            tags: mergedTags,
                            colorIndex: node.colorIndex,
                            dueAt: now,
                            createdAt: now
                        )
                        try database.upsertFlashcard(card)
                        createdCount += 1
                        touchedCards.append(card)
                    }
                }
            }

            if options.includeUnlinkedExcerpts && options.rootBranchNodeID == nil {
                let mirrors = try database.virtualExcerptMirrorIDs(studySetID: options.studySetID)
                let covered = mirrors.isEmpty ? linkedExcerptIDs : try database.virtualExcerptGroupIDs(for: linkedExcerptIDs)
                for excerpt in allExcerpts where !covered.contains(excerpt.id) && !mirrors.contains(excerpt.id) {
                    if !options.filterColorIndices.isEmpty && !options.filterColorIndices.contains(excerpt.colorIndex) {
                        continue
                    }
                    if !options.filterTags.isEmpty && options.filterTags.isDisjoint(with: Set(excerpt.tags)) {
                        continue
                    }

                    let markup = Self.alignedClozeMarkup(for: excerpt).trimmingCharacters(in: .whitespacesAndNewlines)
                    let ocr = (excerpt.ocrText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let baseText = !markup.isEmpty ? markup : ocr
                    guard !baseText.isEmpty || excerpt.imagePath != nil else {
                        skippedCount += 1
                        continue
                    }

                    let parsed = ProgressiveClozeEngine.parse(baseText)
                    if options.onlyEmphasisOrCloze && !parsed.hasCloze && !excerpt.isEmphasis {
                        skippedCount += 1
                        continue
                    }

                    let mode: FlashcardQuestionMode
                    let frontTitle: String
                    let frontPrompt: String
                    let backContent: String
                    let clozeMarkup: String

                    if parsed.hasCloze {
                        mode = .cloze
                        clozeMarkup = parsed.rawMarkup
                        frontTitle = Self.smartTruncateTitle(parsed.plainText, limit: 32)
                        frontPrompt = ProgressiveClozeEngine.maskedPlainPreview(parsed.rawMarkup)
                        backContent = parsed.plainText
                    } else if options.preferredModeForPlainCards != .frontBack,
                              excerpt.isEmphasis,
                              baseText.count > 12,
                              case let autoCloze = Self.makeSmartClozeFromSentence(baseText),
                              ProgressiveClozeEngine.parse(autoCloze).hasCloze {
                        mode = .cloze
                        clozeMarkup = autoCloze
                        frontTitle = Self.smartTruncateTitle(baseText, limit: 32)
                        frontPrompt = ProgressiveClozeEngine.maskedPlainPreview(autoCloze)
                        backContent = baseText
                    } else {
                        mode = .frontBack
                        let headline = Self.extractHeadline(from: baseText)
                        frontTitle = headline
                        frontPrompt = headline
                        backContent = baseText.isEmpty ? "参见截图摘录 (P.\(excerpt.pageIndex + 1))" : baseText
                        clozeMarkup = ""
                    }

                    let exDeckKey = "\(excerpt.id)#\(resolvedDeckName)"
                    let exPool = existingExcerptPoolByDeckKey[exDeckKey] ?? []
                    let splitParsedEx = (mode == .cloze) ? ProgressiveClozeEngine.parse(clozeMarkup) : nil
                    let proposedExcerptIDs: [String]
                    if options.splitMultiClozeIntoSeparateCards, let splitParsedEx,
                       splitParsedEx.orderedGroupIndices.count > 1 {
                        proposedExcerptIDs = splitParsedEx.orderedGroupIndices.map { "\(exDeckKey)#c\($0)" }
                    } else {
                        proposedExcerptIDs = [Self.isSplitClozeCardID(exDeckKey) ? "\(exDeckKey)#base" : exDeckKey]
                    }
                    if exPool.contains(where: { $0.isQuestionManuallyEdited == true })
                        || !protectedCardIDs.isDisjoint(with: proposedExcerptIDs) {
                        identityPreservingCardIDs.formUnion(exPool.map(\.id))
                        if exPool.isEmpty { skippedCount += 1 }
                        continue
                    }

                    if options.splitMultiClozeIntoSeparateCards,
                       let splitParsedEx,
                       splitParsedEx.orderedGroupIndices.count > 1 {
                        let groups = splitParsedEx.orderedGroupIndices
                        var consumedIDs = Set<String>()
                        var survivingIDs = Set<String>()
                        var orderedSurvivingIDs: [String] = []

                        struct SplitExSpec {
                            let splitIdx: Int
                            let gIdx: Int
                            let singleCloze: String
                            let splitID: String
                            let splitTitle: String
                            let splitPrompt: String
                            let answers: [String]
                        }
                        let specs: [SplitExSpec] = groups.enumerated().map { splitIdx, gIdx in
                            let singleCloze = ProgressiveClozeEngine.isolateGroup(gIdx, in: splitParsedEx)
                            let splitID = "\(excerpt.id)#\(resolvedDeckName)#c\(gIdx)"
                            let answers = splitParsedEx.tokens.filter { $0.groupIndex == gIdx }.map(\.answer)
                            return SplitExSpec(
                                splitIdx: splitIdx,
                                gIdx: gIdx,
                                singleCloze: singleCloze,
                                splitID: splitID,
                                splitTitle: "\(frontTitle) (\(splitIdx + 1)/\(groups.count))",
                                splitPrompt: ProgressiveClozeEngine.maskedPlainPreview(singleCloze),
                                answers: answers
                            )
                        }
                        let candAnswersByID: [String: [String]] = Dictionary(
                            exPool.map { ($0.id, ProgressiveClozeEngine.parse($0.clozeMarkup).tokens.map(\.answer)) },
                            uniquingKeysWith: { first, _ in first }
                        )

                        var matchedByGroup: [Int: Flashcard] = [:]
                        for spec in specs {
                            let exactMarkupCands = exPool.filter { !consumedIDs.contains($0.id) && $0.clozeMarkup == spec.singleCloze }
                            if let bestExact = Self.selectBestProgressCard(from: exactMarkupCands) {
                                matchedByGroup[spec.gIdx] = bestExact
                                consumedIDs.insert(bestExact.id)
                                continue
                            }
                            if !spec.answers.isEmpty {
                                let sameAnswerCands = exPool.filter {
                                    !consumedIDs.contains($0.id) && candAnswersByID[$0.id] == spec.answers
                                }
                                if let bestAns = Self.selectBestProgressCard(from: sameAnswerCands) {
                                    matchedByGroup[spec.gIdx] = bestAns
                                    consumedIDs.insert(bestAns.id)
                                }
                            }
                        }
                        for spec in specs where matchedByGroup[spec.gIdx] == nil {
                            if let exact = existingByID[spec.splitID], !consumedIDs.contains(exact.id) {
                                matchedByGroup[spec.gIdx] = exact
                                consumedIDs.insert(exact.id)
                            } else if spec.splitIdx == 0 {
                                let baseCandidates = exPool.filter { !consumedIDs.contains($0.id) && !Self.isSplitClozeCardID($0.id) }
                                if let legacy = Self.selectBestProgressCard(from: baseCandidates) {
                                    matchedByGroup[spec.gIdx] = legacy
                                    consumedIDs.insert(legacy.id)
                                }
                            }
                        }

                        var stagedTempTargets = Set<String>()
                        for spec in specs {
                            orderedSurvivingIDs.append(spec.splitID)
                            survivingIDs.insert(spec.splitID)
                            if var existing = matchedByGroup[spec.gIdx] {
                                let previousCardID = existing.id
                                existing.id = spec.splitID
                                existing.deckName = resolvedDeckName
                                existing.questionMode = .cloze
                                existing.frontTitle = spec.splitTitle
                                existing.frontPrompt = spec.splitPrompt
                                existing.backContent = backContent
                                existing.clozeMarkup = spec.singleCloze
                                existing.documentID = excerpt.documentID
                                existing.pageIndex = excerpt.pageIndex
                                existing.highlightRect = excerpt.rects.first
                                existing.imagePath = excerpt.imagePath
                                existing.tags = excerpt.tags
                                existing.colorIndex = excerpt.colorIndex
                                try database.upsertFlashcard(existing)
                                if previousCardID != spec.splitID {
                                    try database.rebindReviewLogs(
                                        fromCardID: previousCardID,
                                        toCardID: "__rebind_tmp__\(spec.splitID)",
                                        studySetID: options.studySetID
                                    )
                                    stagedTempTargets.insert(spec.splitID)
                                }
                                updatedCount += 1
                                touchedCards.append(existing)
                            } else {
                                let card = Flashcard(
                                    id: spec.splitID,
                                    studySetID: options.studySetID,
                                    deckName: resolvedDeckName,
                                    sourceNodeID: excerpt.linkedNodeID,
                                    sourceExcerptID: excerpt.id,
                                    documentID: excerpt.documentID,
                                    pageIndex: excerpt.pageIndex,
                                    highlightRect: excerpt.rects.first,
                                    questionMode: .cloze,
                                    frontTitle: spec.splitTitle,
                                    frontPrompt: spec.splitPrompt,
                                    backContent: backContent,
                                    clozeMarkup: spec.singleCloze,
                                    imagePath: excerpt.imagePath,
                                    tags: excerpt.tags,
                                    colorIndex: excerpt.colorIndex,
                                    dueAt: now,
                                    createdAt: now
                                )
                                try database.upsertFlashcard(card)
                                createdCount += 1
                                touchedCards.append(card)
                            }
                        }
                        for stale in exPool where !survivingIDs.contains(stale.id) {
                            if !consumedIDs.contains(stale.id), let primarySurvivorID = orderedSurvivingIDs.first {
                                try database.rebindReviewLogs(
                                    fromCardID: stale.id,
                                    toCardID: "__rebind_tmp__\(primarySurvivorID)",
                                    studySetID: options.studySetID
                                )
                                stagedTempTargets.insert(primarySurvivorID)
                            }
                            try database.deleteFlashcard(id: stale.id)
                        }
                        for finalID in stagedTempTargets {
                            try database.rebindReviewLogs(
                                fromCardID: "__rebind_tmp__\(finalID)",
                                toCardID: finalID,
                                studySetID: options.studySetID
                            )
                        }
                    } else if var existing = Self.selectBestProgressCard(from: exPool) {
                        let previousCardID = existing.id
                        if Self.isSplitClozeCardID(existing.id) {
                            let fallbackID = Self.isSplitClozeCardID(exDeckKey) ? "\(exDeckKey)#base" : exDeckKey
                            existing.id = exPool.first(where: { !Self.isSplitClozeCardID($0.id) })?.id ?? fallbackID
                        }
                        existing.deckName = resolvedDeckName
                        existing.questionMode = mode
                        existing.frontTitle = frontTitle
                        existing.frontPrompt = frontPrompt
                        existing.backContent = backContent
                        existing.clozeMarkup = clozeMarkup
                        existing.documentID = excerpt.documentID
                        existing.pageIndex = excerpt.pageIndex
                        existing.highlightRect = excerpt.rects.first
                        existing.imagePath = excerpt.imagePath
                        existing.tags = excerpt.tags
                        existing.colorIndex = excerpt.colorIndex
                        try database.upsertFlashcard(existing)
                        if previousCardID != existing.id {
                            try database.rebindReviewLogs(
                                fromCardID: previousCardID,
                                toCardID: existing.id,
                                studySetID: options.studySetID
                            )
                        }
                        updatedCount += 1
                        touchedCards.append(existing)
                        for stale in exPool where stale.id != existing.id {
                            try database.rebindReviewLogs(
                                fromCardID: stale.id,
                                toCardID: existing.id,
                                studySetID: options.studySetID
                            )
                            try database.deleteFlashcard(id: stale.id)
                        }
                    } else {
                        let card = Flashcard(
                            studySetID: options.studySetID,
                            deckName: resolvedDeckName,
                            sourceNodeID: excerpt.linkedNodeID,
                            sourceExcerptID: excerpt.id,
                            documentID: excerpt.documentID,
                            pageIndex: excerpt.pageIndex,
                            highlightRect: excerpt.rects.first,
                            questionMode: mode,
                            frontTitle: frontTitle,
                            frontPrompt: frontPrompt,
                            backContent: backContent,
                            clozeMarkup: clozeMarkup,
                            imagePath: excerpt.imagePath,
                            tags: excerpt.tags,
                            colorIndex: excerpt.colorIndex,
                            dueAt: now,
                            createdAt: now
                        )
                        try database.upsertFlashcard(card)
                        createdCount += 1
                        touchedCards.append(card)
                    }
                }
            }

            if !identityPreservingCardIDs.isEmpty {
                // Nested transactions use database savepoints. One batched refresh
                // shares the source cache across all protected pools in this deck.
                let refreshed = try refreshExistingCards(
                    cardIDs: identityPreservingCardIDs, in: database
                )
                updatedCount += refreshed.updatedCount
                skippedCount += refreshed.unchangedCount + refreshed.skippedCount
                touchedCards.append(contentsOf: identityPreservingCardIDs.sorted().compactMap {
                    database.getFlashcard(id: $0)
                })
            }
        }

        let totalDeckCards = database
            .listFlashcards(studySetID: options.studySetID)
            .filter { $0.deckName == resolvedDeckName }
            .count

        return DeckGenerationSummary(
            studySetID: options.studySetID,
            deckName: resolvedDeckName,
            createdCount: createdCount,
            updatedCount: updatedCount,
            skippedCount: skippedCount,
            totalDeckCards: totalDeckCards,
            generatedCards: touchedCards
        )
    }

    /// Refreshes only explicitly requested, still-existing cards from their
    /// current source notes. Unlike deck generation, this never adds, merges,
    /// removes, rekeys cards, or rebinds review logs.
    @discardableResult
    public static func refreshExistingCards(
        cardIDs: Set<String>,
        in database: MarginDatabase
    ) throws -> ExistingFlashcardRefreshSummary {
        guard !cardIDs.isEmpty else {
            return ExistingFlashcardRefreshSummary(
                requestedCount: 0, updatedCardIDs: [], unchangedCount: 0,
                missingCardCount: 0, unlinkedCardCount: 0,
                unavailableSourceCount: 0, unmatchedSplitClozeCount: 0
            )
        }
        return try database.inTransaction {
            // Read inside the writer transaction: a card removed before this
            // operation must remain removed, and a recent rating must survive.
            let existing = cardIDs.sorted().compactMap { database.getFlashcard(id: $0) }
            var updatedIDs: [String] = []
            var unchangedCount = 0
            var unlinkedCount = 0
            var unavailableCount = 0
            var unmatchedCount = 0
            var contentCache: [RefreshSourceKey: RefreshQuestionContent] = [:]
            var unavailableSources = Set<RefreshSourceKey>()
            var excerptsByStudySet: [String: [String: Excerpt]] = [:]
            var peerCardsByStudySet: [String: [Flashcard]] = [:]
            var splitAssignments: [RefreshSplitKey: [String: Int]] = [:]

            for card in existing {
                guard card.sourceNodeID != nil || card.sourceExcerptID != nil else {
                    unlinkedCount += 1
                    continue
                }
                let sourceKey = RefreshSourceKey(
                    nodeID: card.sourceNodeID,
                    excerptID: card.sourceNodeID == nil ? card.sourceExcerptID : nil,
                    preferredMode: card.questionMode.rawValue
                )
                if unavailableSources.contains(sourceKey) {
                    unavailableCount += 1
                    continue
                }
                let content: RefreshQuestionContent
                if let cached = contentCache[sourceKey] {
                    content = cached
                } else if let derived = deriveRefreshContent(
                    for: card, in: database, excerptsByStudySet: &excerptsByStudySet
                ) {
                    contentCache[sourceKey] = derived
                    content = derived
                } else {
                    unavailableSources.insert(sourceKey)
                    unavailableCount += 1
                    continue
                }

                var updated = card
                updated.sourceNodeID = content.sourceNodeID
                updated.sourceExcerptID = content.sourceExcerptID
                if card.isQuestionManuallyEdited != true {
                    updated.questionMode = content.mode
                    updated.frontTitle = content.frontTitle
                    updated.frontPrompt = content.frontPrompt
                    updated.clozeMarkup = content.clozeMarkup
                }
                updated.backContent = content.backContent
                updated.documentID = content.documentID
                updated.pageIndex = content.pageIndex
                updated.highlightRect = content.highlightRect
                updated.imagePath = content.imagePath
                updated.tags = content.tags
                updated.colorIndex = content.colorIndex

                if card.isQuestionManuallyEdited != true, isSplitClozeCardID(card.id) {
                    let parsed = ProgressiveClozeEngine.parse(content.clozeMarkup)
                    let splitKey = RefreshSplitKey(
                        studySetID: card.studySetID, deckName: card.deckName,
                        nodeID: sourceKey.nodeID, excerptID: sourceKey.excerptID
                    )
                    let assignments: [String: Int]
                    if let cached = splitAssignments[splitKey] {
                        assignments = cached
                    } else {
                        let peers: [Flashcard]
                        if let cached = peerCardsByStudySet[card.studySetID] {
                            peers = cached
                        } else {
                            let loaded = database.listFlashcards(studySetID: card.studySetID)
                            peerCardsByStudySet[card.studySetID] = loaded
                            peers = loaded
                        }
                        let pool = peers.filter { candidate in
                            guard candidate.deckName == card.deckName,
                                  isSplitClozeCardID(candidate.id) else { return false }
                            if let nodeID = card.sourceNodeID {
                                return candidate.sourceNodeID == nodeID
                            }
                            return candidate.sourceNodeID == nil
                                && candidate.sourceExcerptID == card.sourceExcerptID
                        }
                        assignments = matchExistingSplitGroups(cards: pool, source: parsed)
                        splitAssignments[splitKey] = assignments
                    }
                    guard let group = assignments[card.id],
                          let position = parsed.orderedGroupIndices.firstIndex(of: group) else {
                        // A removed or ambiguous cloze remains the same card;
                        // it must not silently become a different or full-note question.
                        unmatchedCount += 1
                        continue
                    }
                    let isolated = ProgressiveClozeEngine.isolateGroup(group, in: parsed)
                    updated.questionMode = .cloze
                    updated.frontTitle = "\(content.frontTitle) (\(position + 1)/\(parsed.orderedGroupIndices.count))"
                    updated.frontPrompt = ProgressiveClozeEngine.maskedPlainPreview(isolated)
                    updated.clozeMarkup = isolated
                }

                guard updated != card else {
                    unchangedCount += 1
                    continue
                }
                // Every identity, deck-membership, creation-time and scheduler
                // field comes from the existing value above and is left intact.
                try database.upsertFlashcard(updated)
                updatedIDs.append(card.id)
            }
            return ExistingFlashcardRefreshSummary(
                requestedCount: cardIDs.count,
                updatedCardIDs: updatedIDs,
                unchangedCount: unchangedCount,
                missingCardCount: cardIDs.count - existing.count,
                unlinkedCardCount: unlinkedCount,
                unavailableSourceCount: unavailableCount,
                unmatchedSplitClozeCount: unmatchedCount
            )
        }
    }

    private struct RefreshSourceKey: Hashable {
        let nodeID: String?
        let excerptID: String?
        let preferredMode: String
    }

    private struct RefreshSplitKey: Hashable {
        let studySetID: String
        let deckName: String
        let nodeID: String?
        let excerptID: String?
    }

    private struct RefreshQuestionContent {
        let sourceNodeID: String?
        let sourceExcerptID: String?
        let mode: FlashcardQuestionMode
        let frontTitle: String
        let frontPrompt: String
        let backContent: String
        let clozeMarkup: String
        let documentID: String?
        let pageIndex: Int?
        let highlightRect: CodableRect?
        let imagePath: String?
        let tags: [String]
        let colorIndex: Int
    }

    private static func deriveRefreshContent(
        for card: Flashcard,
        in database: MarginDatabase,
        excerptsByStudySet: inout [String: [String: Excerpt]]
    ) -> RefreshQuestionContent? {
        if let nodeID = card.sourceNodeID {
            guard let node = database.getNode(id: nodeID) else { return nil }
            let excerpts: [String: Excerpt]
            if let cached = excerptsByStudySet[node.studySetID] {
                excerpts = cached
            } else {
                let loaded = database.listExcerpts(studySetID: node.studySetID)
                    .reduce(into: [String: Excerpt]()) { $0[$1.id] = $1 }
                excerptsByStudySet[node.studySetID] = loaded
                excerpts = loaded
            }
            return deriveNodeRefreshContent(
                node, excerptsByID: excerpts, preferredMode: card.questionMode
            )
        }
        guard let excerptID = card.sourceExcerptID,
              let excerpt = database.getExcerpt(id: excerptID) else { return nil }
        return deriveExcerptRefreshContent(excerpt, preferredMode: card.questionMode)
    }

    private static func deriveNodeRefreshContent(
        _ node: MindMapNode,
        excerptsByID: [String: Excerpt],
        preferredMode: FlashcardQuestionMode
    ) -> RefreshQuestionContent? {
        let excerpt = node.excerptID.flatMap { excerptsByID[$0] }
        let mergedTexts = node.mergedExcerptIDs.compactMap { id in
            excerptsByID[id].map(Self.alignedClozeMarkup(for:))
        }
        let comments = node.comments
            .map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let excerptMarkup = excerpt.map(Self.alignedClozeMarkup(for:)) ?? ""
        let cleanBody = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExcerpt = excerpt?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let candidates: [String]
        if !excerptMarkup.isEmpty, excerptMarkup.contains("{{"), !cleanBody.contains("{{"),
           node.mergedExcerptIDs.isEmpty || cleanBody == cleanExcerpt || cleanExcerpt.contains(cleanBody) {
            candidates = [excerptMarkup] + mergedTexts
        } else if !excerptMarkup.isEmpty && cleanBody == cleanExcerpt {
            candidates = [excerptMarkup] + mergedTexts
        } else {
            candidates = [node.bodyText, excerptMarkup] + mergedTexts
        }
        let body = deduplicatePreferringCloze(candidates: candidates).joined(separator: "\n\n")
        let title = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || !body.isEmpty || !comments.isEmpty
            || node.imagePath != nil || excerpt?.imagePath != nil else { return nil }
        let fullCandidate = [title, body, comments.joined(separator: "\n")]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        let parsed = ProgressiveClozeEngine.parse(fullCandidate)
        let mode: FlashcardQuestionMode
        let frontTitle: String
        let prompt: String
        let back: String
        let cloze: String

        if parsed.hasCloze {
            mode = .cloze
            let titleCloze = ProgressiveClozeEngine.parse(title)
            let bodyCloze = ProgressiveClozeEngine.parse(body.isEmpty ? fullCandidate : body)
            let titleRedundantWithBody = !title.isEmpty && !body.isEmpty
                && isTitleRedundantWithBody(title: title, body: body)
            if titleRedundantWithBody {
                if bodyCloze.hasCloze {
                    cloze = bodyCloze.rawMarkup
                } else if titleCloze.hasCloze {
                    cloze = titleCloze.rawMarkup
                } else {
                    let deduped = [body, comments.joined(separator: "\n")]
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n")
                    cloze = ProgressiveClozeEngine.normalizeMarkup(deduped)
                }
            } else if titleCloze.hasCloze && !body.isEmpty && bodyCloze.hasCloze {
                cloze = ProgressiveClozeEngine.normalizeMarkup("\(title)\n\(body)")
            } else {
                cloze = bodyCloze.hasCloze ? bodyCloze.rawMarkup : parsed.rawMarkup
            }
            frontTitle = title.isEmpty ? "挖空记忆卡" : ProgressiveClozeEngine.maskedPlainPreview(title)
            prompt = ProgressiveClozeEngine.maskedPlainPreview(cloze)
            back = deduplicatePreferringCloze(
                candidates: [ProgressiveClozeEngine.parse(cloze).plainText] + comments
            ).joined(separator: "\n\n")
        } else if !comments.isEmpty && (!body.isEmpty || !title.isEmpty)
                    && preferredMode == .excerptToComment {
            mode = .excerptToComment
            frontTitle = title.isEmpty ? "摘录批注卡" : title
            prompt = body.isEmpty ? title : body
            back = deduplicatePreferringCloze(candidates: comments).joined(separator: "\n\n")
            cloze = ""
        } else if !title.isEmpty && (!body.isEmpty || !comments.isEmpty) && title != body {
            mode = preferredMode == .frontBack ? .frontBack : .titleToContent
            frontTitle = title
            prompt = title
            back = deduplicatePreferringCloze(candidates: [body] + comments).joined(separator: "\n\n")
            cloze = ""
        } else {
            let text = body.isEmpty ? title : body
            let automatic = (preferredMode != .frontBack && text.count > 14) ? makeSmartClozeFromSentence(text) : ""
            if ProgressiveClozeEngine.parse(automatic).hasCloze {
                mode = .cloze
                frontTitle = title.isEmpty ? "重点回忆卡" : smartTruncateTitle(title, limit: 36)
                prompt = ProgressiveClozeEngine.maskedPlainPreview(automatic)
                back = text
                cloze = automatic
            } else {
                mode = .frontBack
                frontTitle = text.isEmpty ? "图文闪卡" : smartTruncateTitle(text, limit: 32)
                prompt = text.count > 14
                    ? smartTruncateTitle(text, limit: 240)
                    : (text.isEmpty ? "请辨识并回忆此截图摘录的核心内容" : text)
                back = comments.isEmpty
                    ? (text.isEmpty ? "参见原书截图" : text)
                    : comments.joined(separator: "\n\n")
                cloze = ""
            }
        }
        let page = (node.pageIndex ?? excerpt?.pageIndex).flatMap { value -> Int? in
            guard value >= 0, value < Int.max else { return nil }
            if value >= 0xFFFF {
                let low = (value + 1) & 0xFF
                return low > 0 ? low - 1 : nil
            }
            return value < 10_000 ? value : nil
        }
        return RefreshQuestionContent(
            sourceNodeID: node.id, sourceExcerptID: node.excerptID,
            mode: mode, frontTitle: frontTitle, frontPrompt: prompt,
            backContent: back, clozeMarkup: cloze,
            documentID: node.documentID ?? excerpt?.documentID,
            pageIndex: page, highlightRect: node.highlightRect ?? excerpt?.rects.first,
            imagePath: node.imagePath ?? excerpt?.imagePath,
            tags: (node.tags + (excerpt?.tags ?? [])).uniquedSchedulerItems(),
            colorIndex: node.colorIndex
        )
    }

    private static func deriveExcerptRefreshContent(
        _ excerpt: Excerpt,
        preferredMode: FlashcardQuestionMode
    ) -> RefreshQuestionContent? {
        let markup = alignedClozeMarkup(for: excerpt).trimmingCharacters(in: .whitespacesAndNewlines)
        let ocr = (excerpt.ocrText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = markup.isEmpty ? ocr : markup
        guard !text.isEmpty || excerpt.imagePath != nil else { return nil }
        let parsed = ProgressiveClozeEngine.parse(text)
        let automatic = (preferredMode != .frontBack && excerpt.isEmphasis && text.count > 12) ? makeSmartClozeFromSentence(text) : ""
        let comment = (excerpt.commentText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let mode: FlashcardQuestionMode
        let title: String
        let prompt: String
        let back: String
        let cloze: String
        if parsed.hasCloze {
            mode = .cloze
            title = smartTruncateTitle(parsed.plainText, limit: 32)
            prompt = ProgressiveClozeEngine.maskedPlainPreview(parsed.rawMarkup)
            back = parsed.plainText
            cloze = parsed.rawMarkup
        } else if preferredMode == .excerptToComment && !comment.isEmpty {
            mode = .excerptToComment
            title = extractHeadline(from: text)
            prompt = text
            back = comment
            cloze = ""
        } else if ProgressiveClozeEngine.parse(automatic).hasCloze {
            mode = .cloze
            title = smartTruncateTitle(text, limit: 32)
            prompt = ProgressiveClozeEngine.maskedPlainPreview(automatic)
            back = text
            cloze = automatic
        } else {
            mode = .frontBack
            title = extractHeadline(from: text)
            prompt = title
            back = text.isEmpty ? "参见截图摘录 (P.\(max(0, excerpt.pageIndex) + 1))" : text
            cloze = ""
        }
        return RefreshQuestionContent(
            sourceNodeID: nil, sourceExcerptID: excerpt.id,
            mode: mode, frontTitle: title, frontPrompt: prompt,
            backContent: back, clozeMarkup: cloze,
            documentID: excerpt.documentID, pageIndex: excerpt.pageIndex,
            highlightRect: excerpt.rects.first, imagePath: excerpt.imagePath,
            tags: excerpt.tags, colorIndex: excerpt.colorIndex
        )
    }

    /// Reserve semantic matches for the whole existing source/deck pool,
    /// including unselected siblings, before falling back to stable positions.
    /// This keeps a selected stale group from taking an unselected sibling's answer.
    private static func matchExistingSplitGroups(
        cards: [Flashcard],
        source: ParsedProgressiveCloze
    ) -> [String: Int] {
        guard source.hasCloze else { return [:] }
        let groups = source.orderedGroupIndices
        let isolated = Dictionary(uniqueKeysWithValues: groups.map {
            ($0, ProgressiveClozeEngine.isolateGroup($0, in: source))
        })
        let answers = Dictionary(uniqueKeysWithValues: groups.map { group in
            (group, source.tokens.filter { $0.groupIndex == group }.map(\.answer))
        })
        let peers = cards.sorted { $0.id < $1.id }
        let oldMarkup = Dictionary(uniqueKeysWithValues: peers.map {
            ($0.id, ProgressiveClozeEngine.parse($0.clozeMarkup))
        })
        var assignment: [String: Int] = [:]
        var consumed = Set<Int>()

        for pass in 0..<3 {
            for card in peers where assignment[card.id] == nil {
                guard let old = oldMarkup[card.id], old.hasCloze,
                      old.orderedGroupIndices.count == 1 else { continue }
                let available = groups.filter { !consumed.contains($0) }
                let matches: [Int]
                if pass == 0 {
                    matches = available.filter { isolated[$0] == old.rawMarkup }
                } else if pass == 1 {
                    let oldAnswers = old.tokens.map(\.answer)
                    matches = available.filter { answers[$0] == oldAnswers }
                } else if let position = splitRefreshPosition(in: card.frontTitle),
                          position.total == groups.count,
                          groups.indices.contains(position.index) {
                    let group = groups[position.index]
                    matches = available.contains(group) ? [group] : []
                } else {
                    // Without a prior split position, only unchanged surrounding
                    // text makes the encoded numeric suffix a safe fallback.
                    let ordinal = splitClozeOrdinal(of: card.id)
                    matches = old.plainText == source.plainText && available.contains(ordinal)
                        ? [ordinal] : []
                }
                guard matches.count == 1, let group = matches.first else { continue }
                assignment[card.id] = group
                consumed.insert(group)
            }
        }
        return assignment
    }

    private static func splitRefreshPosition(in title: String) -> (index: Int, total: Int)? {
        guard title.hasSuffix(")"),
              let opening = title.range(of: "(", options: .backwards) else { return nil }
        let closing = title.index(before: title.endIndex)
        let parts = title[opening.upperBound..<closing].split(separator: "/")
        guard parts.count == 2, let position = Int(parts[0]), let total = Int(parts[1]),
              position > 0, total >= position else { return nil }
        return (position - 1, total)
    }

    private static let smartQuoteRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"「([^」]{2,28})」"#),
        try! NSRegularExpression(pattern: #"“([^”]{2,28})”"#),
        try! NSRegularExpression(pattern: #"《([^》]{2,28})》"#)
    ]
    private static let existingClozeSpanRegex = try! NSRegularExpression(pattern: #"\{\{[^{}]+\}\}"#)

    private static func makeSmartClozeFromSentence(_ sentence: String) -> String {
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sentence }

        let ns = trimmed as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        for regex in smartQuoteRegexes {
            if let m = regex.firstMatch(in: trimmed, range: fullRange), m.numberOfRanges > 1 {
                let innerRange = m.range(at: 1)
                let term = ns.substring(with: innerRange)
                return ns.replacingCharacters(in: innerRange, with: "{{c1::\(term)}}")
            }
        }

        let separators = ["：", ": ", "是指", "定义为", "核心是", " — ", " is "]
        for sep in separators {
            if let r = trimmed.range(of: sep) {
                let rhs = String(trimmed[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if rhs.count >= 2 && rhs.count <= 60 {
                    let prefix = String(trimmed[..<r.upperBound])
                    return "\(prefix){{c1::\(rhs)}}"
                }
            }
        }

        let clauses = splitClausesPreservingDecimals(trimmed)
        if clauses.count >= 2, let target = clauses.dropFirst().first?.trimmingCharacters(in: .whitespaces), target.count >= 3 {
            if let r = trimmed.range(of: target) {
                var copy = trimmed
                copy.replaceSubrange(r, with: "{{c1::\(target)}}")
                return copy
            }
        }

        return trimmed
    }

    /// Splits a sentence into clauses on Chinese/English punctuation and newlines,
    /// while NEVER splitting on a period `.` surrounded by ASCII digits (e.g. `1.3`, `3.14`).
    public static func splitClausesPreservingDecimals(_ text: String) -> [String] {
        let hardDelims: Set<Character> = ["，", ",", "；", ";", "。", "\n"]
        var clauses: [String] = []
        var chunkStart = text.startIndex
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            var isBoundary = hardDelims.contains(ch)
            if ch == "." {
                let prevIsDigit: Bool = {
                    guard idx > text.startIndex else { return false }
                    let prev = text[text.index(before: idx)]
                    return prev.isASCII && prev.isNumber
                }()
                let nextIsDigit: Bool = {
                    let nextIdx = text.index(after: idx)
                    guard nextIdx < text.endIndex else { return false }
                    let next = text[nextIdx]
                    return next.isASCII && next.isNumber
                }()
                isBoundary = !(prevIsDigit && nextIsDigit)
            }
            if isBoundary {
                let piece = text[chunkStart..<idx].trimmingCharacters(in: .whitespaces)
                if !piece.isEmpty { clauses.append(piece) }
                chunkStart = text.index(after: idx)
            }
            idx = text.index(after: idx)
        }
        if chunkStart < text.endIndex {
            let tail = text[chunkStart..<text.endIndex].trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { clauses.append(tail) }
        }
        return clauses
    }

    static func isTitleRedundantWithBody(title: String, body: String) -> Bool {
        func normalize(_ raw: String, stripEllipsis: Bool) -> String {
            var work = ProgressiveClozeEngine.parse(raw).plainText
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if stripEllipsis {
                while work.hasSuffix("…") || work.hasSuffix("...") {
                    if work.hasSuffix("…") {
                        work.removeLast()
                    } else if work.hasSuffix("...") {
                        work.removeLast(3)
                    }
                    work = work.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return work
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .lowercased()
        }
        let normTitle = normalize(title, stripEllipsis: true)
        let normBody = normalize(body, stripEllipsis: false)
        guard !normTitle.isEmpty, !normBody.isEmpty else { return false }
        return normBody == normTitle || normBody.hasPrefix(normTitle)
    }

    public static func smartTruncateTitle(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, trimmed.count > limit else { return trimmed }

        var spans: [Range<String.Index>] = []
        var i = trimmed.startIndex
        let end = trimmed.endIndex
        while i < end {
            let ch = trimmed[i]
            if ch == "\\" {
                let next = trimmed.index(after: i)
                i = next < end ? trimmed.index(after: next) : end
                continue
            }
            if ch == "{", let next = trimmed.index(i, offsetBy: 1, limitedBy: end), next < end, trimmed[next] == "{" {
                var j = trimmed.index(after: next)
                var close: String.Index?
                while j < end {
                    if trimmed[j] == "}", let jNext = trimmed.index(j, offsetBy: 1, limitedBy: end), jNext < end, trimmed[jNext] == "}" {
                        close = trimmed.index(after: jNext)
                        break
                    }
                    j = trimmed.index(after: j)
                }
                if let close {
                    spans.append(i..<close)
                    i = close
                    continue
                }
            }
            if ch == "$", let next = trimmed.index(i, offsetBy: 1, limitedBy: end), next < end, trimmed[next] == "$" {
                var j = trimmed.index(after: next)
                var close: String.Index?
                while j < end {
                    if trimmed[j] == "\\" {
                        let skip = trimmed.index(after: j)
                        j = skip < end ? trimmed.index(after: skip) : end
                        continue
                    }
                    if trimmed[j] == "$", let jNext = trimmed.index(j, offsetBy: 1, limitedBy: end), jNext < end, trimmed[jNext] == "$" {
                        close = trimmed.index(after: jNext)
                        break
                    }
                    j = trimmed.index(after: j)
                }
                if let close {
                    spans.append(i..<close)
                    i = close
                    continue
                }
            }
            if ch == "$" {
                var j = trimmed.index(after: i)
                var close: String.Index?
                while j < end {
                    if trimmed[j] == "\\" {
                        let skip = trimmed.index(after: j)
                        j = skip < end ? trimmed.index(after: skip) : end
                        continue
                    }
                    if trimmed[j] == "\n" { break }
                    if trimmed[j] == "$" {
                        if j > trimmed.index(after: i) { close = trimmed.index(after: j) }
                        break
                    }
                    j = trimmed.index(after: j)
                }
                if let close {
                    spans.append(i..<close)
                    i = close
                    continue
                }
            }
            i = trimmed.index(after: i)
        }

        var cutIndex = trimmed.index(trimmed.startIndex, offsetBy: limit)
        if let enclosing = spans.first(where: { $0.lowerBound < cutIndex && cutIndex < $0.upperBound }) {
            let beforeSpan = trimmed[..<enclosing.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            cutIndex = beforeSpan.isEmpty ? enclosing.upperBound : enclosing.lowerBound
        }
        let slice = String(trimmed[..<cutIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        if cutIndex >= trimmed.endIndex { return slice }
        return slice.isEmpty ? trimmed : "\(slice)…"
    }

    /// Resolves `Excerpt.clozeSpans` into `{{cN::answer::hint}}` markup while automatically realigning
    /// any hand-seeded or imported UTF-16 `location` drift to the exact `answerText` substring when present.
    public static func alignedClozeMarkup(for excerpt: Excerpt) -> String {
        guard !excerpt.clozeSpans.isEmpty else { return excerpt.text }
        let text = excerpt.text
        let ns = text as NSString
        var claimedRanges: [NSRange] = []
        if text.contains("{{") {
            claimedRanges = existingClozeSpanRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        }

        let orderedSpans = excerpt.clozeSpans.sorted {
            if $0.location != $1.location { return $0.location < $1.location }
            return $0.clozeIndex < $1.clozeIndex
        }

        var resolvedSpans: [(range: NSRange, span: ClozeSpan)] = []
        for span in orderedSpans {
            let directRange = NSRange(location: span.location, length: span.length)
            let directValid = directRange.location >= 0
                && directRange.length > 0
                && directRange.location + directRange.length <= ns.length
                && !claimedRanges.contains(where: { NSIntersectionRange($0, directRange).length > 0 })

            if directValid && (span.answerText.isEmpty || ns.substring(with: directRange) == span.answerText) {
                claimedRanges.append(directRange)
                resolvedSpans.append((directRange, span))
                continue
            }

            if !span.answerText.isEmpty {
                var searchStart = 0
                var candidates: [NSRange] = []
                while searchStart < ns.length {
                    let remaining = NSRange(location: searchStart, length: ns.length - searchStart)
                    let found = ns.range(of: span.answerText, options: [], range: remaining)
                    if found.location == NSNotFound { break }
                    if !claimedRanges.contains(where: { NSIntersectionRange($0, found).length > 0 }) {
                        candidates.append(found)
                    }
                    searchStart = found.location + max(1, found.length)
                }
                if let bestMatch = candidates.min(by: { abs($0.location - span.location) < abs($1.location - span.location) }) {
                    claimedRanges.append(bestMatch)
                    resolvedSpans.append((bestMatch, span))
                    continue
                }
            }

            if directValid && !text.contains("{{") {
                claimedRanges.append(directRange)
                resolvedSpans.append((directRange, span))
            }
        }

        guard !resolvedSpans.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for (range, span) in resolvedSpans.sorted(by: { $0.range.location > $1.range.location }) {
            let answer = span.answerText.isEmpty ? ns.substring(with: range) : span.answerText
            let hintPart = (span.hint?.isEmpty == false) ? "::\(span.hint!)" : ""
            let token = "{{c\(span.clozeIndex)::\(answer)\(hintPart)}}"
            mutable.replaceCharacters(in: range, with: token)
        }
        return mutable as String
    }

    private static func deduplicatePreferringCloze(candidates: [String]) -> [String] {
        var plainKeys: [String] = []
        var bestByPlainKey: [String: String] = [:]
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parsed = ProgressiveClozeEngine.parse(trimmed)
            let key = parsed.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if let existing = bestByPlainKey[key] {
                let existingParsed = ProgressiveClozeEngine.parse(existing)
                if parsed.tokens.count > existingParsed.tokens.count {
                    bestByPlainKey[key] = trimmed
                }
            } else {
                plainKeys.append(key)
                bestByPlainKey[key] = trimmed
            }
        }
        return plainKeys.compactMap { bestByPlainKey[$0] }
    }

    private static func selectBestProgressCard(from pool: [Flashcard]) -> Flashcard? {
        guard !pool.isEmpty else { return nil }
        return pool.max { a, b in
            let aReviewed = (a.reps > 0 || a.state != .new)
            let bReviewed = (b.reps > 0 || b.state != .new)
            if aReviewed != bReviewed {
                return !aReviewed && bReviewed
            }
            if a.reps != b.reps {
                return a.reps < b.reps
            }
            if abs(a.stability - b.stability) > 1e-6 {
                return a.stability < b.stability
            }
            if abs(a.sm2Interval - b.sm2Interval) > 1e-6 {
                return a.sm2Interval < b.sm2Interval
            }
            let aLast = a.lastReviewedAt ?? .distantPast
            let bLast = b.lastReviewedAt ?? .distantPast
            if aLast != bLast {
                return aLast < bLast
            }
            let aIsBase = !isSplitClozeCardID(a.id)
            let bIsBase = !isSplitClozeCardID(b.id)
            if aIsBase != bIsBase {
                return !aIsBase && bIsBase
            }
            let aOrd = splitClozeOrdinal(of: a.id)
            let bOrd = splitClozeOrdinal(of: b.id)
            if aOrd != bOrd {
                return aOrd > bOrd
            }
            return a.createdAt > b.createdAt
        }
    }

    private static func splitClozeOrdinal(of cardID: String) -> Int {
        guard isSplitClozeCardID(cardID),
              let range = cardID.range(of: "#c", options: .backwards) else { return 0 }
        return Int(cardID[range.upperBound...]) ?? Int.max
    }

    private static func extractHeadline(from text: String) -> String {
        let firstLine = text.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if firstLine.isEmpty { return "原书摘录卡" }
        if firstLine.count <= 120 { return firstLine }
        return smartTruncateTitle(firstLine, limit: 118)
    }
}

private extension Array where Element: Hashable {
    func uniquedSchedulerItems() -> [Element] {
        var seen = Set<Element>()
        var out: [Element] = []
        out.reserveCapacity(count)
        for item in self where seen.insert(item).inserted {
            out.append(item)
        }
        return out
    }
}
