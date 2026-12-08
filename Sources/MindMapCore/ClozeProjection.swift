import Foundation

/// Canonical projection-layer cloze markup parser, scanner, and stripper shared across
/// MindMapCore, MindMapCanvas, MindMapUI, MindMapCodec, AexusCore, MindMapEngine, ReaderEngine,
/// ReviewEngine, and AexusUI.
///
/// Storage text (e.g. `Topic.title`) remains lossless raw markup (`{{c1::answer}}` or
/// `{{c1::answer::hint}}`). Token and display-span ranges use UTF-16 code units,
/// matching `NSString`, `NSTextView`, and CoreText/AppKit attributed strings.
public enum ClozeMarkupProjection: Sendable {
    /// A parsed cloze token inside the original raw source string (UTF-16 `range`).
    public struct Token: Equatable, Hashable, Sendable {
        public let range: NSRange
        public let markup: String
        public let index: Int
        public let answer: String
        public let hint: String?

        public init(range: NSRange, markup: String, index: Int, answer: String, hint: String?) {
            self.range = range
            self.markup = markup
            self.index = index
            self.answer = answer
            self.hint = hint
        }
    }

    /// A single cloze span inside `ProjectedText.plainText`, measured in UTF-16 code units.
    public struct ClozeDisplaySpan: Equatable, Hashable, Sendable {
        public let range: NSRange
        public let index: Int
        public let hint: String?

        public init(range: NSRange, index: Int, hint: String? = nil) {
            self.range = range
            self.index = index
            self.hint = hint
        }
    }

    /// Projected display text paired with the UTF-16 ranges of every cloze answer.
    public struct ProjectedText: Equatable, Hashable, Sendable {
        public let plainText: String
        public let spans: [ClozeDisplaySpan]

        public var hasClozes: Bool { !spans.isEmpty }

        public init(plainText: String, spans: [ClozeDisplaySpan]) {
            self.plainText = plainText
            self.spans = spans
        }
    }

    private struct Header {
        let contentStart: Int
        let index: Int?
    }

    private static func header(in units: [UInt16], at start: Int) -> Header? {
        guard start + 3 < units.count,
              units[start] == 0x7B, units[start + 1] == 0x7B,
              units[start + 2] == 0x63 || units[start + 2] == 0x43 else { return nil }
        let digitsStart = start + 3
        var cursor = digitsStart
        while cursor < units.count, units[cursor] >= 0x30, units[cursor] <= 0x39 {
            cursor += 1
        }
        guard cursor > digitsStart, cursor + 1 < units.count,
              units[cursor] == 0x3A, units[cursor + 1] == 0x3A else { return nil }
        let number = String(decoding: units[digitsStart..<cursor], as: UTF16.self)
        return Header(contentStart: cursor + 2, index: Int(number))
    }

    /// Reusable UTF-16 scanner matching `NSTextView` / `NSString` indexing.
    public struct Scanner {
        private let units: [UInt16]
        private let source: NSString

        public init(_ text: String) {
            units = Array(text.utf16)
            source = text as NSString
        }

        public func token(atUTF16Offset offset: Int) -> Token? {
            guard offset >= 0, offset < units.count else { return nil }
            var prefixStart = offset
            while prefixStart > 0, units[prefixStart - 1] == 0x5C { prefixStart -= 1 }
            guard (offset - prefixStart) % 2 == 0 else { return nil }
            return scan(at: offset)?.token
        }

        public func allTokens() -> [Token] {
            var result: [Token] = []
            var cursor = 0
            while let token = nextToken(from: &cursor) {
                result.append(token)
            }
            return result
        }

        fileprivate func nextToken(from cursor: inout Int) -> Token? {
            while cursor < units.count {
                if units[cursor] == 0x5C {
                    cursor += min(2, units.count - cursor)
                    continue
                }
                guard let scanned = scan(at: cursor) else {
                    cursor += 1
                    continue
                }
                cursor = scanned.end
                if let token = scanned.token { return token }
            }
            return nil
        }

        private func scan(at start: Int) -> (token: Token?, end: Int)? {
            guard let opening = ClozeMarkupProjection.header(in: units, at: start) else { return nil }
            let answerStart = opening.contentStart
            var cursor = answerStart
            var braceDepth = 0
            var answerEnd: Int?
            var hintStart: Int?
            var closingStart: Int?
            var containsNestedCloze = false

            while cursor < units.count {
                let unit = units[cursor]
                if unit == 0x5C {
                    cursor += min(2, units.count - cursor)
                    continue
                }
                if braceDepth == 0, cursor + 1 < units.count {
                    if unit == 0x7D, units[cursor + 1] == 0x7D {
                        closingStart = cursor
                        break
                    }
                    if hintStart == nil, unit == 0x3A, units[cursor + 1] == 0x3A {
                        answerEnd = cursor
                        hintStart = cursor + 2
                        cursor += 2
                        continue
                    }
                }
                if let nested = ClozeMarkupProjection.header(in: units, at: cursor) {
                    containsNestedCloze = true
                    braceDepth += 2
                    cursor = nested.contentStart
                    continue
                }
                if unit == 0x7B {
                    braceDepth += 1
                } else if unit == 0x7D, braceDepth > 0 {
                    braceDepth -= 1
                }
                cursor += 1
            }

            // An unterminated outer token keeps the remaining text literal.
            guard let closingStart else { return (token: nil, end: units.count) }
            let end = closingStart + 2
            let contentEnd = answerEnd ?? closingStart
            guard !containsNestedCloze, let index = opening.index, contentEnd > answerStart else {
                return (token: nil, end: end)
            }
            let range = NSRange(location: start, length: end - start)
            let token = Token(
                range: range,
                markup: source.substring(with: range),
                index: index,
                answer: source.substring(with: NSRange(location: answerStart, length: contentEnd - answerStart)),
                hint: hintStart.map { source.substring(with: NSRange(location: $0, length: closingStart - $0)) }
            )
            return (token: token, end: end)
        }
    }

    /// Returns all valid cloze tokens in `text` in source order.
    /// Fast-paths immediately with zero allocation when `text` has no `"{{"`.
    public static func tokens(in text: String) -> [Token] {
        guard text.contains("{{") else { return [] }
        return Scanner(text).allTokens()
    }

    /// Returns `true` when `text` contains at least one valid cloze deletion.
    public static func contains(_ text: String) -> Bool {
        guard text.contains("{{") else { return false }
        var cursor = 0
        return Scanner(text).nextToken(from: &cursor) != nil
    }

    /// Projects raw text containing optional `{{cN::answer}}` or `{{cN::answer::hint}}`
    /// syntax into clean display text and exact UTF-16 cloze spans.
    ///
    /// Fast-paths immediately with zero allocation when `raw` does not contain `"{{"`.
    public static func project(_ raw: String) -> ProjectedText {
        guard raw.contains("{{") else {
            return ProjectedText(plainText: raw, spans: [])
        }
        let parsed = Scanner(raw).allTokens()
        guard !parsed.isEmpty else {
            return ProjectedText(plainText: raw, spans: [])
        }
        let source = raw as NSString
        let out = NSMutableString()
        var spans: [ClozeDisplaySpan] = []
        spans.reserveCapacity(parsed.count)

        var cursor = 0
        for token in parsed {
            if token.range.location > cursor {
                out.append(source.substring(with: NSRange(location: cursor, length: token.range.location - cursor)))
            }
            let spanStart = out.length
            out.append(token.answer)
            let spanLength = out.length - spanStart
            spans.append(ClozeDisplaySpan(
                range: NSRange(location: spanStart, length: spanLength),
                index: token.index,
                hint: token.hint
            ))
            cursor = NSMaxRange(token.range)
        }
        if cursor < source.length {
            out.append(source.substring(from: cursor))
        }
        return ProjectedText(plainText: out as String, spans: spans)
    }

    /// Strips cloze delimiters and returns plain display text.
    public static func strip(_ raw: String) -> String {
        project(raw).plainText
    }

    /// Replaces each cloze answer with `[hint]` (if a non-empty hint is present) or `[…]`.
    public static func masked(_ raw: String) -> String {
        replacingTokens(in: raw) { token in
            let hint = token.hint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return hint.isEmpty ? "[…]" : "[\(hint)]"
        }
    }

    /// Replaces every parsed cloze token in `text` using `transform`.
    public static func replacingTokens(in text: String, transform: (Token) -> String) -> String {
        let parsed = tokens(in: text)
        guard !parsed.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for token in parsed.reversed() {
            mutable.replaceCharacters(in: token.range, with: transform(token))
        }
        return mutable as String
    }

    /// Unwraps a single cloze `token` back to its raw answer if the token still matches `text`.
    public static func restoring(_ token: Token, in text: String) -> String? {
        guard isValid(token.range, in: text) else { return nil }
        let source = text as NSString
        guard source.substring(with: token.range) == token.markup else { return nil }
        return source.replacingCharacters(in: token.range, with: token.answer)
    }

    /// Returns `true` when `range` intersects any parsed cloze token in `text` (or is out of bounds).
    public static func intersectsToken(_ range: NSRange, in text: String) -> Bool {
        guard isValid(range, in: text) else { return true }
        return tokens(in: text).contains { NSIntersectionRange($0.range, range).length > 0 }
    }

    private static func isValid(_ range: NSRange, in text: String) -> Bool {
        let length = (text as NSString).length
        return range.location != NSNotFound
            && range.location >= 0
            && range.length >= 0
            && range.location <= length
            && range.length <= length - range.location
    }
}

public extension Topic {
    /// Cloze-projected title and UTF-16 cloze display spans for rendering.
    var projectedTitle: ClozeMarkupProjection.ProjectedText {
        ClozeMarkupProjection.project(title)
    }

    /// Cloze-stripped display title for layout measurement, search, and UI labels.
    var displayTitle: String {
        ClozeMarkupProjection.strip(title)
    }
}
