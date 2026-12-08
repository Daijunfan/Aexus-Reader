import Foundation
import MindMapCore

/// Thin MindMapEngine facade over the single canonical `MindMapCore.ClozeMarkupProjection`
/// grammar. All parsing, scanning, masking, stripping, and token restoration delegate
/// directly to `MindMapCore.ClozeMarkupProjection` so the workspace has exactly one cloze parser.
enum CardClozeMarkup {
    typealias Token = ClozeMarkupProjection.Token
    typealias Scanner = ClozeMarkupProjection.Scanner

    static func tokens(in text: String) -> [Token] {
        ClozeMarkupProjection.tokens(in: text)
    }

    static func contains(_ text: String) -> Bool {
        ClozeMarkupProjection.contains(text)
    }

    static func masked(_ text: String) -> String {
        ClozeMarkupProjection.masked(text)
    }

    static func plain(_ text: String) -> String {
        ClozeMarkupProjection.strip(text)
    }

    static func restoring(_ token: Token, in text: String) -> String? {
        ClozeMarkupProjection.restoring(token, in: text)
    }

    static func intersectsToken(_ range: NSRange, in text: String) -> Bool {
        ClozeMarkupProjection.intersectsToken(range, in: text)
    }

    static func trimmedRange(_ range: NSRange, in text: String) -> NSRange? {
        guard isValid(range, in: text), range.length > 0 else { return nil }
        let source = text as NSString
        let content = CharacterSet.whitespacesAndNewlines.inverted
        let first = source.rangeOfCharacter(from: content, options: [], range: range)
        guard first.location != NSNotFound else { return nil }
        let last = source.rangeOfCharacter(from: content, options: .backwards, range: range)
        return NSRange(location: first.location, length: NSMaxRange(last) - first.location)
    }

    static func isValid(_ range: NSRange, in text: String) -> Bool {
        let length = (text as NSString).length
        return range.location >= 0 && range.location <= length
            && range.length >= 0 && range.length <= length - range.location
    }
}
