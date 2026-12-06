import Foundation

// MARK: - Shared structured search query

public enum MarginSearchQueryError: Error, LocalizedError, Sendable, Equatable {
    case syntax(message: String, position: Int)
    case unsupportedFileScope(position: Int)
    case unsupportedNearOperand(position: Int)
    case tooComplex(position: Int)

    public var errorDescription: String? {
        let message: String
        let position: Int
        switch self {
        case .syntax(let detail, let offset):
            message = detail; position = offset
        case .unsupportedFileScope(let offset):
            message = "file: 只能作为最外层 AND 条件，不能放在 OR、NOT 或 NEAR 内"; position = offset
        case .unsupportedNearOperand(let offset):
            message = "NEAR 两侧必须是单个词或引号短语，不支持复杂或链式 NEAR"; position = offset
        case .tooComplex(let offset):
            message = "检索式过于复杂，请减少词项、文件条件或括号层数"; position = offset
        }
        return "\(message)（位置 \(position + 1)）"
    }
}

/// Error positions are zero-based UTF-16 offsets. Empty input is rejected here;
/// database callers can retain their existing early return for an empty query.
public struct MarginSearchQueryPlan: Sendable {
    public let ftsExpression: String?
    public let fileFilters: [String]
    public let usesStructuredSyntax: Bool
    public let allowsLiteralSupplement: Bool
    public let substringFallbackTerms: [String]?
    public let positiveHighlightTerms: [String]
    let substringFallbackFTSExpression: String?
    private let supplementTerms: [MarginSearchBareTerm]
    private let supplementFallbackTerms: Set<String>

    public init(query: String) throws {
        var lexer = try MarginSearchLexer(query)
        var parser = MarginSearchParser(tokens: try lexer.tokens())
        let root = try parser.parse()
        if parser.hasExplicitSyntax || parser.hasQuotedText,
           let position = root.literalOnlyPosition {
            throw MarginSearchQueryError.syntax(
                message: "结构化检索的每个操作数都需要包含文字或数字，请移除纯符号条件",
                position: position
            )
        }
        var files: [String] = []
        let expression = try root.extractingFiles(into: &files)
        let compiled = expression?.fts
        let fallback: [String]?
        let fallbackFTS: String?
        if expression == nil {
            fallback = []
            fallbackFTS = nil
        } else if !parser.hasUnsafeBoolean && !parser.hasQuotedText
                    && !parser.bareTerms.contains(where: \.isExact)
                    && parser.bareTerms.contains(where: \.needsSubstringFallback) {
            fallback = parser.bareTerms.filter(\.needsSubstringFallback).map(\.text)
            // A CJK or punctuation compatibility clause must not weaken adjacent
            // ordinary words from token-prefix matching to arbitrary substrings.
            let clauses = parser.bareTerms.filter { !$0.needsSubstringFallback }.flatMap { term in
                MarginSearchBareTerm.parts(term.text).map { part in
                    MarginSearchAtom(text: part, isExact: term.isExact, position: 0).fts
                }
            }
            fallbackFTS = clauses.isEmpty ? nil : "(" + clauses.joined(separator: " AND ") + ")"
        } else {
            fallback = nil
            fallbackFTS = nil
        }
        if expression != nil, compiled == nil, fallback == nil {
            throw MarginSearchQueryError.syntax(message: "检索词中没有可搜索的文字或数字", position: root.position)
        }
        var seen = Set<String>()
        let highlights = (expression?.positiveTerms ?? []).filter {
            !$0.isEmpty && seen.insert($0.lowercased()).inserted
        }
        ftsExpression = compiled
        fileFilters = files
        usesStructuredSyntax = parser.hasExplicitSyntax || parser.hasQuotedText || !files.isEmpty
        allowsLiteralSupplement = !parser.hasExplicitSyntax && !parser.hasQuotedText && files.isEmpty
        substringFallbackTerms = fallback
        substringFallbackFTSExpression = fallbackFTS
        positiveHighlightTerms = highlights
        supplementTerms = parser.bareTerms
        supplementFallbackTerms = Set(fallback ?? [])
    }

    /// Treats input as text terms joined by AND, with no query operators or
    /// file scope. Word order and adjacency are not implied. Uppercase cased
    /// terms keep full-token matching; other terms use prefixes, with eligible
    /// CJK/math/punctuation terms retaining literal substring supplementation.
    public init(literalText: String) throws {
        guard literalText.utf8.count <= 16_384 else {
            throw MarginSearchQueryError.tooComplex(position: 0)
        }
        if let nul = literalText.utf16.enumerated().first(where: { $0.element == 0 }) {
            throw MarginSearchQueryError.syntax(
                message: "检索文本不能包含 NUL 字符", position: nul.offset
            )
        }
        let slices = literalText.split(whereSeparator: { $0.isWhitespace })
        guard !slices.isEmpty else {
            throw MarginSearchQueryError.syntax(message: "请输入检索文本", position: 0)
        }
        guard slices.count <= 256 else {
            throw MarginSearchQueryError.tooComplex(
                position: slices[256].startIndex.utf16Offset(in: literalText)
            )
        }

        var terms: [MarginSearchBareTerm] = []
        var nodes: [MarginSearchNode] = []
        var fallback: [String] = []
        var residualFTS: [String] = []
        for slice in slices {
            let position = slice.startIndex.utf16Offset(in: literalText)
            let raw = String(slice)
            let term = MarginSearchBareTerm(text: raw)
            let pieces = MarginSearchBareTerm.parts(raw)
            guard nodes.count + max(1, pieces.count) + 1 <= 512 else {
                throw MarginSearchQueryError.tooComplex(position: position)
            }
            terms.append(term)
            let usesSubstring = term.needsSubstringFallback && !term.isExact
            if usesSubstring { fallback.append(raw) }
            if pieces.isEmpty {
                nodes.append(.literalOnly(raw, position))
            } else {
                for piece in pieces {
                    let atom = MarginSearchAtom(
                        text: piece, isExact: term.isExact, position: position
                    )
                    nodes.append(.atom(atom))
                    if !usesSubstring { residualFTS.append(atom.fts) }
                }
            }
        }
        let root: MarginSearchNode = nodes.count == 1
            ? nodes[0] : .all(nodes, nodes[0].position)
        let compiled = root.fts
        guard compiled != nil || !fallback.isEmpty else {
            throw MarginSearchQueryError.syntax(
                message: "检索文本中没有可搜索的内容", position: root.position
            )
        }

        var seen = Set<String>()
        ftsExpression = compiled
        fileFilters = []
        usesStructuredSyntax = false
        allowsLiteralSupplement = true
        substringFallbackTerms = fallback.isEmpty ? nil : fallback
        substringFallbackFTSExpression = !fallback.isEmpty && !residualFTS.isEmpty
            ? "(" + residualFTS.joined(separator: " AND ") + ")" : nil
        positiveHighlightTerms = root.positiveTerms.filter {
            !$0.isEmpty && seen.insert($0.lowercased()).inserted
        }
        supplementTerms = terms
        supplementFallbackTerms = Set(fallback)
    }

    public func matchesLiteralSupplement(in text: String) -> Bool {
        guard allowsLiteralSupplement, !supplementTerms.isEmpty else { return false }
        let tokens = MarginSearchBareTerm.parts(text).map { $0.lowercased() }
        return supplementTerms.allSatisfy { term in
            if supplementFallbackTerms.contains(term.text) {
                return text.range(of: term.text, options: .caseInsensitive) != nil
            }
            let pieces = MarginSearchBareTerm.parts(term.text)
            return !pieces.isEmpty && pieces.allSatisfy { piece in
                let sought = piece.lowercased()
                return tokens.contains { term.isExact ? $0 == sought : $0.hasPrefix(sought) }
            }
        }
    }
}

private struct MarginSearchBareTerm: Sendable {
    let text: String
    var isExact: Bool { text != text.lowercased() && text == text.uppercased() }
    var needsSubstringFallback: Bool {
        text.unicodeScalars.contains { scalar in
            let value = scalar.value
            let cjk = (0x1100...0x11FF).contains(value) || (0x2E80...0x31FF).contains(value)
                || (0x3400...0x9FFF).contains(value) || (0xAC00...0xD7AF).contains(value)
                || (0xF900...0xFAFF).contains(value) || (0xFF66...0xFF9F).contains(value)
                || (0x20000...0x3FFFF).contains(value)
            return cjk || !CharacterSet.alphanumerics.contains(scalar)
        }
    }
    static func parts(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
}

private struct MarginSearchAtom: Sendable {
    let text: String
    let isExact: Bool
    let position: Int
    var fts: String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" + (isExact ? "" : "*") }
}

private indirect enum MarginSearchNode: Sendable {
    case atom(MarginSearchAtom)
    case literalOnly(String, Int)
    case all([MarginSearchNode], Int)
    case anyOf([MarginSearchNode], Int)
    case excluding(MarginSearchNode, MarginSearchNode, Int)
    case near(MarginSearchAtom, MarginSearchAtom, Int, Int)
    case file(String, Int)

    var position: Int {
        switch self {
        case .atom(let atom): return atom.position
        case .literalOnly(_, let position), .all(_, let position), .anyOf(_, let position),
             .excluding(_, _, let position), .near(_, _, _, let position), .file(_, let position):
            return position
        }
    }
    var depth: Int {
        switch self {
        case .all(let nodes, _), .anyOf(let nodes, _): return 1 + (nodes.map(\.depth).max() ?? 0)
        case .excluding(let left, let right, _): return 1 + max(left.depth, right.depth)
        case .near: return 2
        case .atom, .literalOnly, .file: return 1
        }
    }
    var filePosition: Int? {
        switch self {
        case .file(_, let position): return position
        case .all(let nodes, _), .anyOf(let nodes, _): return nodes.lazy.compactMap(\.filePosition).first
        case .excluding(let left, let right, _): return left.filePosition ?? right.filePosition
        case .atom, .literalOnly, .near: return nil
        }
    }
    var literalOnlyPosition: Int? {
        switch self {
        case .literalOnly(_, let position): return position
        case .all(let nodes, _), .anyOf(let nodes, _): return nodes.lazy.compactMap(\.literalOnlyPosition).first
        case .excluding(let left, let right, _): return left.literalOnlyPosition ?? right.literalOnlyPosition
        case .atom, .file, .near: return nil
        }
    }
    func extractingFiles(into filters: inout [String]) throws -> MarginSearchNode? {
        switch self {
        case .file(let value, let position):
            guard filters.count < 8 else { throw MarginSearchQueryError.tooComplex(position: position) }
            filters.append(value)
            return nil
        case .all(let nodes, let position):
            var remaining: [MarginSearchNode] = []
            for node in nodes {
                if let child = try node.extractingFiles(into: &filters) { remaining.append(child) }
            }
            if remaining.isEmpty { return nil }
            return remaining.count == 1 ? remaining[0] : .all(remaining, position)
        default:
            if let position = filePosition {
                throw MarginSearchQueryError.unsupportedFileScope(position: position)
            }
            return self
        }
    }
    var fts: String? {
        switch self {
        case .atom(let atom): return atom.fts
        case .literalOnly, .file: return nil
        case .all(let nodes, _), .anyOf(let nodes, _):
            let expressions = nodes.compactMap(\.fts)
            guard expressions.count == nodes.count else { return nil }
            let separator: String
            if case .all = self { separator = " AND " } else { separator = " OR " }
            return "(" + expressions.joined(separator: separator) + ")"
        case .excluding(let left, let right, _):
            guard let lhs = left.fts, let rhs = right.fts else { return nil }
            return "(" + lhs + " NOT " + rhs + ")"
        case .near(let left, let right, let distance, _):
            return "NEAR(\(left.fts) \(right.fts), \(distance))"
        }
    }
    var positiveTerms: [String] {
        switch self {
        case .atom(let atom): return [atom.text]
        case .literalOnly(let text, _): return [text]
        case .all(let nodes, _), .anyOf(let nodes, _): return nodes.flatMap(\.positiveTerms)
        case .excluding(let left, _, _): return left.positiveTerms
        case .near(let left, let right, _, _): return [left.text, right.text]
        case .file: return []
        }
    }
}

private struct MarginSearchToken: Sendable {
    enum Kind: Sendable {
        case word(String), quoted(String), file(String)
        case and, or, not, near(Int), left, right, end
    }
    let kind: Kind
    let position: Int
}

private struct MarginSearchLexer {
    private let characters: [Character]
    private let offsets: [Int]
    private var index = 0

    init(_ source: String) throws {
        guard source.utf8.count <= 16_384 else { throw MarginSearchQueryError.tooComplex(position: 0) }
        if let nul = source.utf16.enumerated().first(where: { $0.element == 0 }) {
            throw MarginSearchQueryError.syntax(message: "检索式不能包含 NUL 字符", position: nul.offset)
        }
        characters = Array(source)
        var positions = [Int]()
        var offset = 0
        for character in characters {
            positions.append(offset)
            offset += String(character).utf16.count
        }
        positions.append(offset)
        offsets = positions
    }
    mutating func tokens() throws -> [MarginSearchToken] {
        var result: [MarginSearchToken] = []
        while true {
            skipWhitespace()
            guard index < characters.count else { break }
            guard result.count < 256 else { throw MarginSearchQueryError.tooComplex(position: offsets[index]) }
            let start = index
            let kind: MarginSearchToken.Kind
            switch characters[index] {
            case "(": index += 1; kind = .left
            case ")": index += 1; kind = .right
            case "\"": kind = .quoted(try quoted())
            default:
                while index < characters.count && !characters[index].isWhitespace
                    && characters[index] != "(" && characters[index] != ")" && characters[index] != "\"" {
                    if characters[index].unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                        throw MarginSearchQueryError.syntax(message: "检索式包含不支持的控制字符", position: offsets[index])
                    }
                    index += 1
                }
                let raw = String(characters[start..<index])
                if raw.lowercased().hasPrefix("file:") {
                    var value = String(raw.dropFirst(5))
                    if value.isEmpty {
                        skipWhitespace()
                        if index < characters.count && characters[index] == "\"" {
                            value = try quoted()
                        } else {
                            throw MarginSearchQueryError.syntax(message: "file: 后需要文件名或双引号路径", position: offsets[start])
                        }
                    } else if index < characters.count && characters[index] == "\"" {
                        throw MarginSearchQueryError.syntax(message: "含空格的完整文件路径应放在双引号内", position: offsets[index])
                    }
                    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw MarginSearchQueryError.syntax(message: "文件限制不能为空", position: offsets[start])
                    }
                    kind = .file(value)
                } else {
                    if index < characters.count && characters[index] == "\"" {
                        throw MarginSearchQueryError.syntax(message: "引号前需要空格", position: offsets[index])
                    }
                    switch raw {
                    case "AND": kind = .and
                    case "OR": kind = .or
                    case "NOT": kind = .not
                    case "NEAR": kind = .near(10)
                    default:
                        if raw.hasPrefix("NEAR/") {
                            let digits = raw.dropFirst(5)
                            guard !digits.isEmpty, digits.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                                  let distance = Int(digits), distance <= 1_000_000 else {
                                throw MarginSearchQueryError.syntax(message: "NEAR/ 后需要 0 至 1000000 的整数", position: offsets[start])
                            }
                            kind = .near(distance)
                        } else { kind = .word(raw) }
                    }
                }
            }
            result.append(MarginSearchToken(kind: kind, position: offsets[start]))
        }
        result.append(MarginSearchToken(kind: .end, position: offsets[index]))
        return result
    }
    private mutating func skipWhitespace() {
        while index < characters.count && characters[index].isWhitespace { index += 1 }
    }
    private mutating func quoted() throws -> String {
        let start = index
        index += 1
        var value = ""
        while index < characters.count {
            let character = characters[index]
            index += 1
            if character == "\"" {
                if index < characters.count && characters[index] == "\"" {
                    value.append("\""); index += 1
                } else {
                    if index < characters.count && !characters[index].isWhitespace
                        && characters[index] != "(" && characters[index] != ")" {
                        throw MarginSearchQueryError.syntax(message: "引号后需要空格或括号", position: offsets[index])
                    }
                    return value
                }
            } else {
                if !character.isWhitespace && character.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                    throw MarginSearchQueryError.syntax(message: "引号内容包含不支持的控制字符", position: offsets[index - 1])
                }
                value.append(character)
            }
        }
        throw MarginSearchQueryError.syntax(message: "双引号没有闭合", position: offsets[start])
    }
}

private struct MarginSearchParser {
    let tokens: [MarginSearchToken]
    private var index = 0
    private var groupingDepth = 0
    private var nodeCount = 0
    private(set) var bareTerms: [MarginSearchBareTerm] = []
    private(set) var hasExplicitSyntax = false
    private(set) var hasUnsafeBoolean = false
    private(set) var hasQuotedText = false

    init(tokens: [MarginSearchToken]) { self.tokens = tokens }
    private var current: MarginSearchToken { tokens[index] }
    mutating func parse() throws -> MarginSearchNode {
        let result = try parseOr()
        guard case .end = current.kind else {
            throw MarginSearchQueryError.syntax(message: "存在多余的右括号或无法识别的操作符", position: current.position)
        }
        return result
    }
    private mutating func made(_ node: MarginSearchNode) throws -> MarginSearchNode {
        nodeCount += 1
        guard nodeCount <= 512, node.depth <= 32 else {
            throw MarginSearchQueryError.tooComplex(position: node.position)
        }
        return node
    }
    private mutating func parseOr() throws -> MarginSearchNode {
        var nodes = [try parseAnd()]
        while case .or = current.kind {
            hasExplicitSyntax = true; hasUnsafeBoolean = true; index += 1
            nodes.append(try parseAnd())
        }
        if nodes.count == 1 { return nodes[0] }
        return try made(.anyOf(nodes, nodes[0].position))
    }
    private mutating func parseAnd() throws -> MarginSearchNode {
        var nodes = [try parseNot()]
        while case .and = current.kind {
            hasExplicitSyntax = true; index += 1
            nodes.append(try parseNot())
        }
        if nodes.count == 1 { return nodes[0] }
        return try made(.all(nodes, nodes[0].position))
    }
    private mutating func parseNot() throws -> MarginSearchNode {
        var left = try parseImplicitAnd()
        while case .not = current.kind {
            let position = current.position
            hasExplicitSyntax = true; hasUnsafeBoolean = true; index += 1
            let right = try parseImplicitAnd()
            left = try made(.excluding(left, right, position))
        }
        return left
    }
    private var startsOperand: Bool {
        switch current.kind {
        case .word, .quoted, .file, .left: return true
        default: return false
        }
    }
    private mutating func parseImplicitAnd() throws -> MarginSearchNode {
        var nodes = [try parseNear()]
        while startsOperand { nodes.append(try parseNear()) }
        if nodes.count == 1 { return nodes[0] }
        return try made(.all(nodes, nodes[0].position))
    }
    private mutating func parseNear() throws -> MarginSearchNode {
        let left = try parsePrimary()
        guard case .near(let distance) = current.kind else { return left }
        let position = current.position
        hasExplicitSyntax = true; hasUnsafeBoolean = true; index += 1
        let right = try parsePrimary()
        guard case .atom(let lhs) = left, case .atom(let rhs) = right else {
            throw MarginSearchQueryError.unsupportedNearOperand(position: position)
        }
        if case .near = current.kind {
            throw MarginSearchQueryError.unsupportedNearOperand(position: current.position)
        }
        return try made(.near(lhs, rhs, distance, position))
    }
    private mutating func parsePrimary() throws -> MarginSearchNode {
        let token = current
        switch token.kind {
        case .word(let raw):
            index += 1
            let term = MarginSearchBareTerm(text: raw)
            bareTerms.append(term)
            let parts = MarginSearchBareTerm.parts(raw)
            if parts.isEmpty { return try made(.literalOnly(raw, token.position)) }
            var nodes: [MarginSearchNode] = []
            for part in parts {
                nodes.append(try made(.atom(MarginSearchAtom(text: part, isExact: term.isExact, position: token.position))))
            }
            if nodes.count == 1 { return nodes[0] }
            return try made(.all(nodes, token.position))
        case .quoted(let text):
            index += 1; hasQuotedText = true
            guard !MarginSearchBareTerm.parts(text).isEmpty else {
                throw MarginSearchQueryError.syntax(message: "引号短语需要包含文字或数字", position: token.position)
            }
            return try made(.atom(MarginSearchAtom(text: text, isExact: true, position: token.position)))
        case .file(let value):
            index += 1
            return try made(.file(value, token.position))
        case .left:
            index += 1; groupingDepth += 1; hasExplicitSyntax = true
            guard groupingDepth <= 32 else { throw MarginSearchQueryError.tooComplex(position: token.position) }
            let nested = try parseOr()
            guard case .right = current.kind else {
                throw MarginSearchQueryError.syntax(message: "缺少右括号", position: token.position)
            }
            index += 1; groupingDepth -= 1
            return nested
        default:
            throw MarginSearchQueryError.syntax(message: "此处需要检索词、引号短语或左括号", position: token.position)
        }
    }
}

