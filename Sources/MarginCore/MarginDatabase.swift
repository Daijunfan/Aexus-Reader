import Foundation
import SQLite3
import Darwin
import notify

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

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
    fileprivate let substringFallbackFTSExpression: String?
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

public enum MarginDatabaseError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare failed: \(msg)"
        case .stepFailed(let msg): return "SQLite step failed: \(msg)"
        case .encodingFailed: return "JSON encoding failed"
        }
    }
}

public final class MarginDatabase: @unchecked Sendable {
    public static let darwinChangeNotification = "com.aexus.marginreader.changed"

    public static var defaultDatabaseURL: URL {
        if let custom = ProcessInfo.processInfo.environment["AEXUS_MARGIN_DB"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("AexusMarginReader", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("margin.sqlite")
    }

    public static var defaultMediaDirectoryURL: URL {
        let dbDir = defaultDatabaseURL.deletingLastPathComponent()
        let media = dbDir.appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        return media
    }

    public static let shared: MarginDatabase = {
        do {
            return try MarginDatabase(path: defaultDatabaseURL.path)
        } catch {
            let fallback = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aexus_margin_fallback.sqlite")
            return try! MarginDatabase(path: fallback.path)
        }
    }()

    public let databasePath: String
    /// Stable per-file routing prevents isolated fixtures from refreshing the live workspace.
    public let changeNotificationName: String

    private static func notificationName(for path: String) -> String {
        let canonical = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        var fingerprint: UInt64 = 14_695_981_039_346_656_037
        for byte in canonical.utf8 {
            fingerprint = (fingerprint ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return "\(darwinChangeNotification).\(String(fingerprint, radix: 16))"
    }

    public var mediaDirectoryURL: URL {
        let dir = URL(fileURLWithPath: databasePath).deletingLastPathComponent().appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Per-database vault storing managed copies of locally imported documents so
    /// permanent deletion inside Aexus MarginReader NEVER affects the user's original external files.
    public var managedDocumentsDirectory: URL {
        let dir = URL(fileURLWithPath: databasePath).deletingLastPathComponent().appendingPathComponent("ManagedDocuments", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Returns `true` strictly when `path` resolves inside this database's `managedDocumentsDirectory`
    /// or `mediaDirectoryURL` (using canonical symlink-resolved prefix with trailing `/`).
    public func isPathInsideManagedStorage(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let canonicalTarget = URL(fileURLWithPath: trimmed).standardizedFileURL.resolvingSymlinksInPath().path
        let roots = [
            managedDocumentsDirectory.standardizedFileURL.resolvingSymlinksInPath().path,
            mediaDirectoryURL.standardizedFileURL.resolvingSymlinksInPath().path
        ]
        return roots.contains { root in
            let prefix = root.hasSuffix("/") ? root : (root + "/")
            return canonicalTarget.hasPrefix(prefix)
        }
    }
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var suppressBroadcastDepth: Int = 0
    private var savepointSequence: UInt64 = 0
    private var uncommittedVersionAssets: [URL] = []
    private var pendingVersionNotification = false
    public var notebookVersionNotificationName: String { changeNotificationName + ".versions" }

    func markVersionCatalogChanged() { pendingVersionNotification = true }

    func compactNotebookVersionStorage() throws -> NotebookVersionCompaction {
        lock.lock()
        defer { lock.unlock() }
        guard sqlite3_get_autocommit(db) != 0 else {
            throw MarginDatabaseError.stepFailed("存储整理必须在写入或预览事务结束后运行")
        }
        func length() -> Int64 {
            [databasePath, databasePath + "-wal"].reduce(0) {
                $0 + ((try? FileManager.default.attributesOfItem(atPath: $1)[.size] as? NSNumber)?.int64Value ?? 0)
            }
        }
        func checkpoint() throws {
            guard sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
        }
        let before = length()
        try checkpoint()
        try executeRaw("VACUUM")
        try checkpoint()
        let after = length()
        notify_post(notebookVersionNotificationName)
        return NotebookVersionCompaction(beforeBytes: before, afterBytes: after, reclaimedBytes: max(0, before - after))
    }

    /// Register only a newly created, private file or directory. Its owner must hold an open write transaction.
    public func removeOnTransactionRollback(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        precondition(sqlite3_get_autocommit(db) == 0)
        uncommittedVersionAssets.append(url)
    }
    private let statementPool = MarginSQLiteStatementPool()

    /// Copy one committed point in time, including WAL pages. A separate read handle
    /// on disk keeps the live connection available to foreground readers and writers.
    func copyCommittedLibrary(to file: URL) throws {
        let descriptor = Darwin.open(file.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: file.path])
        }
        Darwin.close(descriptor)
        var published = false
        defer {
            if !published {
                for suffix in ["", "-journal", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
            }
        }
        func copy(_ source: OpaquePointer) throws {
            var dest: OpaquePointer?
            let opened = sqlite3_open_v2(file.path, &dest, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
            defer { if let dest { sqlite3_close(dest) } }
            guard opened == SQLITE_OK, let dest else { throw WholeLibraryBackupError.database("无法打开独占快照") }
            guard let backup = sqlite3_backup_init(dest, "main", source, "main") else {
                throw WholeLibraryBackupError.database(String(cString: sqlite3_errmsg(dest)))
            }
            var outcome: Int32 = SQLITE_OK
            var waiting = 0
            while outcome != SQLITE_DONE {
                if Task.isCancelled { outcome = SQLITE_INTERRUPT; break }
                outcome = sqlite3_backup_step(backup, 256)
                if outcome == SQLITE_OK { waiting = 0; continue }
                if outcome == SQLITE_BUSY || outcome == SQLITE_LOCKED, waiting < 100 {
                    waiting += 1
                    sqlite3_sleep(30)
                    continue
                }
                break
            }
            let final = sqlite3_backup_finish(backup)
            if outcome == SQLITE_INTERRUPT { throw CancellationError() }
            guard outcome == SQLITE_DONE, final == SQLITE_OK else {
                throw WholeLibraryBackupError.database(String(cString: sqlite3_errmsg(dest)))
            }
        }
        if databasePath == ":memory:" {
            lock.lock()
            defer { lock.unlock() }
            guard let db, sqlite3_get_autocommit(db) != 0 else {
                throw WholeLibraryBackupError.database("请在内存数据库事务提交后创建快照")
            }
            try copy(db)
        } else {
            var reader: OpaquePointer?
            let opened = sqlite3_open_v2(databasePath, &reader, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
            defer { if let reader { sqlite3_close(reader) } }
            guard opened == SQLITE_OK, let reader else { throw WholeLibraryBackupError.database("无法读取原资料库") }
            sqlite3_busy_timeout(reader, 5000)
            guard sqlite3_exec(reader, "BEGIN; SELECT rootpage FROM sqlite_schema LIMIT 1;", nil, nil, nil) == SQLITE_OK else {
                throw WholeLibraryBackupError.database(String(cString: sqlite3_errmsg(reader)))
            }
            defer { sqlite3_exec(reader, "ROLLBACK", nil, nil, nil) }
            try copy(reader)
        }
        published = true
    }

    public init(path: String) throws {
        self.databasePath = (path as NSString).expandingTildeInPath
        self.changeNotificationName = Self.notificationName(for: self.databasePath)
        let parentDir = URL(fileURLWithPath: self.databasePath).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        self.decoder = dec

        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(self.databasePath, &db, flags, nil) != SQLITE_OK {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            sqlite3_close_v2(db)
            db = nil
            throw MarginDatabaseError.openFailed(msg)
        }
        sqlite3_busy_timeout(db, 5000)
        do {
            try configurePragmasAndSchema()
        } catch {
            statementPool.finalizeAll()
            sqlite3_close_v2(db)
            db = nil
            throw error
        }
    }

    deinit {
        statementPool.finalizeAll()
        if let db {
            sqlite3_close_v2(db)
        }
    }

    private func configurePragmasAndSchema() throws {
        try executeRaw("""
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA temp_store = MEMORY;
        PRAGMA mmap_size = 67108864;
        PRAGMA cache_size = -16384;
        PRAGMA foreign_keys = ON;

        CREATE TABLE IF NOT EXISTS folders (
            id TEXT PRIMARY KEY,
            parent_id TEXT,
            name TEXT NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0,
            payload_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS documents (
            id TEXT PRIMARY KEY,
            folder_id TEXT,
            title TEXT NOT NULL,
            file_path TEXT NOT NULL,
            format TEXT NOT NULL,
            is_trashed INTEGER NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL,
            payload_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS document_pages (
            document_id TEXT NOT NULL,
            page_index INTEGER NOT NULL,
            raw_text TEXT NOT NULL DEFAULT '',
            ocr_text TEXT NOT NULL DEFAULT '',
            PRIMARY KEY (document_id, page_index)
        );

        CREATE TABLE IF NOT EXISTS study_sets (
            id TEXT PRIMARY KEY,
            folder_id TEXT,
            title TEXT NOT NULL,
            is_trashed INTEGER NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL,
            payload_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS study_mind_maps (
            study_set_id TEXT PRIMARY KEY,
            revision INTEGER NOT NULL,
            payload_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS excerpts (
            id TEXT PRIMARY KEY,
            study_set_id TEXT NOT NULL,
            document_id TEXT NOT NULL,
            page_index INTEGER NOT NULL,
            color_index INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            payload_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_excerpts_studyset ON excerpts(study_set_id);
        CREATE INDEX IF NOT EXISTS idx_excerpts_doc_page ON excerpts(document_id, page_index);
        CREATE INDEX IF NOT EXISTS idx_excerpts_document_owned
            ON excerpts(document_id, page_index, created_at, id) WHERE study_set_id = '';

        CREATE TABLE IF NOT EXISTS virtual_excerpt_pages (
            study_set_id TEXT NOT NULL, source_doc TEXT NOT NULL, source_page INTEGER NOT NULL,
            destination_doc TEXT NOT NULL, destination_page INTEGER NOT NULL, occurrence_id TEXT NOT NULL, filters_json TEXT NOT NULL,
            PRIMARY KEY(study_set_id, destination_doc, occurrence_id)
        );
        CREATE INDEX IF NOT EXISTS idx_virtual_excerpt_source ON virtual_excerpt_pages(source_doc, source_page, study_set_id);
        CREATE INDEX IF NOT EXISTS idx_virtual_excerpt_destination ON virtual_excerpt_pages(destination_doc, destination_page, study_set_id);
        CREATE TABLE IF NOT EXISTS virtual_excerpt_members (
            excerpt_id TEXT PRIMARY KEY, group_id TEXT NOT NULL, study_set_id TEXT NOT NULL,
            document_id TEXT NOT NULL, page_index INTEGER NOT NULL, is_origin INTEGER NOT NULL, linked_node_id TEXT NOT NULL DEFAULT ''
        );
        CREATE INDEX IF NOT EXISTS idx_virtual_excerpt_group ON virtual_excerpt_members(group_id, study_set_id);
        CREATE INDEX IF NOT EXISTS idx_virtual_excerpt_member_page ON virtual_excerpt_members(document_id, page_index, study_set_id);
        CREATE INDEX IF NOT EXISTS idx_virtual_excerpt_member_scope ON virtual_excerpt_members(study_set_id, is_origin);

        CREATE TABLE IF NOT EXISTS page_annotations (
            id TEXT PRIMARY KEY,
            study_set_id TEXT NOT NULL,
            document_id TEXT NOT NULL,
            page_index INTEGER NOT NULL,
            created_at REAL NOT NULL,
            payload_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_annotations_doc_page ON page_annotations(study_set_id, document_id, page_index);
        CREATE INDEX IF NOT EXISTS idx_annotations_document_owned
            ON page_annotations(document_id, page_index, created_at, id) WHERE study_set_id = '';

        CREATE TABLE IF NOT EXISTS pdf_extended_notes (
            id TEXT PRIMARY KEY, document_id TEXT NOT NULL, study_set_id TEXT NOT NULL,
            page_index INTEGER NOT NULL, revision INTEGER NOT NULL, payload_json TEXT
        );
        CREATE INDEX IF NOT EXISTS pdf_extended_notes_owner ON pdf_extended_notes(study_set_id, document_id, page_index);
        CREATE UNIQUE INDEX IF NOT EXISTS pdf_extended_notes_excerpt
            ON pdf_extended_notes(json_extract(payload_json, '$.sourceExcerptID'))
            WHERE payload_json IS NOT NULL AND json_extract(payload_json, '$.sourceExcerptID') IS NOT NULL;

        CREATE TABLE IF NOT EXISTS mindmap_nodes (
            id TEXT PRIMARY KEY,
            study_set_id TEXT NOT NULL,
            parent_id TEXT,
            sort_order INTEGER NOT NULL DEFAULT 0,
            x REAL NOT NULL DEFAULT 0,
            y REAL NOT NULL DEFAULT 0,
            width REAL NOT NULL DEFAULT 236,
            height REAL NOT NULL DEFAULT 92,
            updated_at REAL NOT NULL,
            payload_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_nodes_studyset ON mindmap_nodes(study_set_id, sort_order);
        CREATE INDEX IF NOT EXISTS idx_nodes_parent ON mindmap_nodes(study_set_id, parent_id);

        CREATE TABLE IF NOT EXISTS mindmap_frames (
            id TEXT PRIMARY KEY,
            study_set_id TEXT NOT NULL,
            payload_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_frames_studyset ON mindmap_frames(study_set_id);

        CREATE TABLE IF NOT EXISTS cross_links (
            id TEXT PRIMARY KEY,
            study_set_id TEXT NOT NULL,
            source_node_id TEXT NOT NULL,
            target_node_id TEXT NOT NULL,
            payload_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_links_studyset ON cross_links(study_set_id);

        CREATE TABLE IF NOT EXISTS flashcards (
            id TEXT PRIMARY KEY,
            study_set_id TEXT NOT NULL,
            deck_name TEXT NOT NULL,
            due_at REAL NOT NULL,
            state INTEGER NOT NULL DEFAULT 0,
            payload_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_flashcards_due ON flashcards(study_set_id, due_at);

        CREATE TABLE IF NOT EXISTS review_logs (
            id TEXT PRIMARY KEY,
            card_id TEXT NOT NULL,
            study_set_id TEXT NOT NULL,
            reviewed_at REAL NOT NULL,
            payload_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_review_logs_date ON review_logs(reviewed_at);

        CREATE TABLE IF NOT EXISTS app_kv (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS notebook_versions (
            id TEXT PRIMARY KEY, owner_kind TEXT NOT NULL, owner_id TEXT NOT NULL,
            created_at_us INTEGER NOT NULL, info_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_notebook_versions_owner ON notebook_versions(owner_kind,owner_id,created_at_us DESC);
        CREATE TABLE IF NOT EXISTS notebook_version_objects (hash TEXT PRIMARY KEY, bytes BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS notebook_version_refs (
            version_id TEXT NOT NULL REFERENCES notebook_versions(id) ON DELETE CASCADE,
            role TEXT NOT NULL, name TEXT NOT NULL, hash TEXT NOT NULL REFERENCES notebook_version_objects(hash),
            extension TEXT NOT NULL DEFAULT '', PRIMARY KEY(version_id,role,name)
        );
        CREATE INDEX IF NOT EXISTS idx_notebook_version_hash ON notebook_version_refs(hash,version_id);
        CREATE TABLE IF NOT EXISTS notebook_version_file_cache (
            path TEXT PRIMARY KEY, stamp TEXT NOT NULL, hash TEXT NOT NULL REFERENCES notebook_version_objects(hash) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_notebook_file_cache_hash ON notebook_version_file_cache(hash);

        CREATE VIRTUAL TABLE IF NOT EXISTS margin_fts USING fts5(
            entity_kind,
            entity_id,
            study_set_id,
            document_id,
            page_index UNINDEXED,
            title,
            body,
            tags,
            tokenize='unicode61'
        );
        """)
    }

    public func executeRaw(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }

        // SQLite's busy handler owns the wait budget. Retrying sqlite3_exec here
        // would multiply the configured timeout while holding the database lock.
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        defer { sqlite3_free(errorMessage) }
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) }
                ?? "SQLite exec error (code \(result))"
            throw MarginDatabaseError.stepFailed(message)
        }
    }

    public func inTransaction<T>(_ block: () throws -> T) throws -> T {
        try withTransaction(broadcastChanges: true, block)
    }

    /// Materialize a coherent value snapshot using synchronous reads only.
    /// A deferred transaction does not reserve a writer; nested reads retain the
    /// surrounding transaction, and completing a snapshot emits no change event.
    public func withReadSnapshot<T>(_ block: () throws -> T) throws -> T {
        try withTransaction(broadcastChanges: false, writeIntent: false, block)
    }

    func withVersionCatalogWrite<T>(_ block: () throws -> T) throws -> T {
        try withTransaction(broadcastChanges: false, block)
    }

    /// Notification grouping is independent of SQLite transaction depth.
    /// Each nested operation gets a savepoint so a caller may catch its error
    /// without committing that operation's partially written rows.
    private func withTransaction<T>(
        broadcastChanges: Bool,
        writeIntent: Bool = true,
        _ block: () throws -> T
    ) throws -> T {
        lock.lock()
        defer { lock.unlock() }

        let ownsTransaction = sqlite3_get_autocommit(db) != 0
        savepointSequence &+= 1
        let savepoint = "aexus_margin_\(savepointSequence)"
        let beginStatement = writeIntent
            ? "BEGIN IMMEDIATE TRANSACTION;"
            : "BEGIN DEFERRED TRANSACTION;"
        try executeRaw(ownsTransaction ? beginStatement : "SAVEPOINT \(savepoint);")

        // BEGIN/SAVEPOINT failures must not alter notification suppression.
        suppressBroadcastDepth += 1
        let assetStart = uncommittedVersionAssets.count
        let priorVersionNotification = pendingVersionNotification
        var committed = false
        defer {
            suppressBroadcastDepth -= 1
            if committed && ownsTransaction && broadcastChanges {
                notifyIfTopLevel()
            }
        }

        do {
            let value = try block()
            try executeRaw(ownsTransaction
                ? "COMMIT;"
                : "RELEASE SAVEPOINT \(savepoint);")
            committed = true
            if ownsTransaction {
                uncommittedVersionAssets.removeAll()
                if pendingVersionNotification {
                    pendingVersionNotification = false
                    notify_post(notebookVersionNotificationName)
                }
            }
            return value
        } catch {
            if ownsTransaction {
                try? executeRaw("ROLLBACK;")
            } else {
                try? executeRaw("ROLLBACK TO SAVEPOINT \(savepoint);")
                try? executeRaw("RELEASE SAVEPOINT \(savepoint);")
            }
            for file in uncommittedVersionAssets[assetStart...] { try? FileManager.default.removeItem(at: file) }
            uncommittedVersionAssets.removeLast(uncommittedVersionAssets.count - assetStart)
            pendingVersionNotification = priorVersionNotification
            throw error
        }
    }

    public func postDarwinChangedNotification() {
        notify_post(changeNotificationName)
    }

    private func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder.encode(value)
        guard let str = String(data: data, encoding: .utf8) else {
            throw MarginDatabaseError.encodingFailed
        }
        return str
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from json: String) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    // MARK: - FTS5 Upsert & Delete

    public func indexFTS(
        kind: SearchHitKind,
        entityID: String,
        studySetID: String? = nil,
        documentID: String? = nil,
        pageIndex: Int? = nil,
        title: String,
        body: String,
        tags: [String] = []
    ) throws {
        try withTransaction(broadcastChanges: false) {
            try replaceFTSEntry(
                kind: kind, entityID: entityID, studySetID: studySetID,
                documentID: documentID, pageIndex: pageIndex,
                title: title, body: body, tags: tags
            )
        }
    }

    // The caller owns a transaction containing both the source row and its index.
    private func replaceFTSEntry(
        kind: SearchHitKind,
        entityID: String,
        studySetID: String? = nil,
        documentID: String? = nil,
        pageIndex: Int? = nil,
        title: String,
        body: String,
        tags: [String] = []
    ) throws {
        try deleteFTSEntry(kind: kind, entityID: entityID)
        guard !title.isEmpty || !body.isEmpty || !tags.isEmpty else { return }

        let sql = """
        INSERT INTO margin_fts (entity_kind, entity_id, study_set_id, document_id, page_index, title, body, tags)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(stmt) }

        bindText(stmt, 1, kind.rawValue)
        bindText(stmt, 2, entityID)
        bindOptionalText(stmt, 3, studySetID)
        bindOptionalText(stmt, 4, documentID)
        if let pageIndex {
            sqlite3_bind_int(stmt, 5, Int32(pageIndex))
        } else {
            sqlite3_bind_null(stmt, 5)
        }
        bindText(stmt, 6, title)
        bindText(stmt, 7, body)
        bindText(stmt, 8, tags.joined(separator: " "))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func removeFTS(kind: SearchHitKind, entityID: String) {
        lock.lock()
        defer { lock.unlock() }
        // Preserve the public nonthrowing API; transactional mutations use the
        // throwing helper so index failures roll back the source mutation too.
        try? deleteFTSEntry(kind: kind, entityID: entityID)
    }

    private func deleteFTSEntry(kind: SearchHitKind, entityID: String) throws {
        var stmt: OpaquePointer?
        guard prepareStatement("DELETE FROM margin_fts WHERE entity_kind = ? AND entity_id = ?;", into: &stmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(stmt) }
        bindText(stmt, 1, kind.rawValue)
        bindText(stmt, 2, entityID)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    /// Compatibility entry for background callers. User-facing searches should
    /// use the validated overload so syntax/database errors are not empty results.
    public func searchFTS(
        query: String,
        studySetID: String? = nil,
        documentID: String? = nil,
        kinds: [SearchHitKind]? = nil,
        limit: Int = 60
    ) -> [SearchHit] {
        (try? searchFTSValidated(
            query: query, studySetID: studySetID, documentID: documentID,
            kinds: kinds, limit: limit
        )) ?? []
    }

    public func searchFTSValidated(
        query: String,
        studySetID: String? = nil,
        documentID: String? = nil,
        kinds: [SearchHitKind]? = nil,
        limit: Int = 60
    ) throws -> [SearchHit] {
        guard limit > 0, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return try searchFTSValidated(
            plan: MarginSearchQueryPlan(query: query),
            studySetID: studySetID, documentID: documentID, kinds: kinds, limit: limit
        )
    }

    /// The same immutable plan can be reused for the panel's per-category queries.
    public func searchFTSValidated(
        plan: MarginSearchQueryPlan,
        studySetID: String? = nil,
        documentID: String? = nil,
        kinds: [SearchHitKind]? = nil,
        limit: Int = 60
    ) throws -> [SearchHit] {
        guard limit > 0,
              plan.ftsExpression != nil || !plan.fileFilters.isEmpty
                || !(plan.substringFallbackTerms ?? []).isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }

        let kindFilter = (kinds?.isEmpty == false) ? kinds : nil
        let mountedDocIDs: [String] = try {
            guard let studySetID, !studySetID.isEmpty else { return [] }
            var statement: OpaquePointer?
            defer { releaseStatement(statement) }
            guard prepareStatement("SELECT payload_json FROM study_sets WHERE id = ? AND is_trashed = 0;", into: &statement) == SQLITE_OK else {
                throw MarginDatabaseError.prepareFailed(lastErrorMessage())
            }
            _ = try bindSearchValues([studySetID], to: statement)
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return [] }
            guard step == SQLITE_ROW else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
            let payload = Data(columnString(statement, 0).utf8)
            return try decoder.decode(StudySet.self, from: payload).documentIDs
        }()
        // Scope is shared by MATCH and the explicitly permitted literal fallback.
        // It is applied before either query's result limit, never after fetching.
        // Search results must have a real active owner before LIMIT, including
        // stale imported index rows whose owner no longer exists. Document-local
        // notes have no study owner; graph/cards retain their study lifetime even
        // when the optional source document is removed or moved to the trash.
        var scopeSQL = """
         AND (
            ((margin_fts.study_set_id IS NULL OR margin_fts.study_set_id = '')
                AND margin_fts.entity_kind IN ('documentPage', 'ocrText', 'excerpt'))
            OR EXISTS (
                SELECT 1 FROM study_sets AS search_owner
                WHERE search_owner.id = margin_fts.study_set_id AND search_owner.is_trashed = 0
            )
         )
         AND (
            margin_fts.entity_kind IN ('mindMapNode', 'comment', 'flashcard')
            OR EXISTS (
                SELECT 1 FROM documents AS search_source
                WHERE search_source.id = margin_fts.document_id AND search_source.is_trashed = 0
            )
         )
        """
        var scopeValues: [String] = []
        if let studySetID {
            if !mountedDocIDs.isEmpty {
                let placeholders = Array(repeating: "?", count: mountedDocIDs.count).joined(separator: ",")
                scopeSQL += " AND (study_set_id = ? OR ((study_set_id IS NULL OR study_set_id = '') AND document_id IN (\(placeholders))))"
                scopeValues.append(studySetID)
                scopeValues.append(contentsOf: mountedDocIDs)
            } else {
                scopeSQL += " AND study_set_id = ?"
                scopeValues.append(studySetID)
            }
        }
        if let documentID {
            scopeSQL += " AND document_id = ?"
            scopeValues.append(documentID)
        }
        if let kindFilter {
            let placeholders = Array(repeating: "?", count: kindFilter.count).joined(separator: ",")
            scopeSQL += " AND entity_kind IN (\(placeholders))"
            scopeValues.append(contentsOf: kindFilter.map(\.rawValue))
        }
        for fileFilter in plan.fileFilters {
            scopeSQL += """
             AND EXISTS (
                SELECT 1 FROM documents AS search_document
                WHERE search_document.id = margin_fts.document_id
                  AND search_document.is_trashed = 0
                  AND (
                    search_document.title LIKE ? ESCAPE '^'
                    OR search_document.file_path LIKE ? ESCAPE '^'
                    OR COALESCE(json_extract(search_document.payload_json, '$.originalFilePath'), '') LIKE ? ESCAPE '^'
                  )
             )
            """
            let pattern = Self.searchContainsPattern(fileFilter)
            scopeValues.append(contentsOf: [pattern, pattern, pattern])
        }

        var results: [SearchHit] = []
        var seen = Set<String>()

        if let expression = plan.ftsExpression {
            let sql = """
            SELECT entity_kind, entity_id, study_set_id, document_id, page_index, title,
                   snippet(margin_fts, 6, '【', '】', '…', 24), tags, bm25(margin_fts)
            FROM margin_fts
            WHERE margin_fts MATCH ?\(scopeSQL)
            ORDER BY bm25(margin_fts) ASC, entity_kind ASC, entity_id ASC LIMIT ?;
            """
            var statement: OpaquePointer?
            defer { releaseStatement(statement) }
            guard prepareStatement(sql, into: &statement) == SQLITE_OK else {
                throw MarginDatabaseError.prepareFailed(lastErrorMessage())
            }
            let limitIndex = try bindSearchValues([Self.contentFTSExpression(expression)] + scopeValues, to: statement)
            guard sqlite3_bind_int64(statement, limitIndex, Int64(limit)) == SQLITE_OK else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
            while true {
                let step = sqlite3_step(statement)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else {
                    throw MarginDatabaseError.stepFailed(lastErrorMessage())
                }
                let kindRaw = columnString(statement, 0)
                guard let kind = SearchHitKind(rawValue: kindRaw) else { continue }
                let entityID = columnString(statement, 1)
                guard seen.insert("\(kindRaw):\(entityID)").inserted else { continue }
                results.append(SearchHit(
                    kind: kind,
                    entityID: entityID,
                    studySetID: columnOptionalString(statement, 2).flatMap { $0.isEmpty ? nil : $0 },
                    documentID: columnOptionalString(statement, 3),
                    pageIndex: sqlite3_column_type(statement, 4) == SQLITE_NULL
                        ? nil : Int(sqlite3_column_int(statement, 4)),
                    title: columnString(statement, 5),
                    snippet: columnString(statement, 6),
                    tags: columnString(statement, 7).split(separator: " ").map(String.init),
                    score: -sqlite3_column_double(statement, 8)
                ))
            }
        }

        // Only the parser can authorize substring supplementation. In particular,
        // NOT/NEAR/quoted/full-token queries cannot reintroduce excluded matches.
        // An empty term array represents a file-only metadata scope, not MATCH '*'.
        if results.count < limit, let terms = plan.substringFallbackTerms {
            let predicate = terms.isEmpty ? "1" : terms.map { _ in
                "(title LIKE ? ESCAPE '^' OR body LIKE ? ESCAPE '^' OR tags LIKE ? ESCAPE '^')"
            }.joined(separator: " AND ")
            let requiredMatch = plan.substringFallbackFTSExpression.map { Self.contentFTSExpression($0) }
            let matchPredicate = requiredMatch == nil ? "" : "margin_fts MATCH ? AND "
            let sql = """
            SELECT entity_kind, entity_id, study_set_id, document_id, page_index, title, body, tags
            FROM margin_fts
            WHERE \(matchPredicate)\(predicate)\(scopeSQL)
            ORDER BY entity_kind ASC, entity_id ASC LIMIT ?;
            """
            var statement: OpaquePointer?
            defer { releaseStatement(statement) }
            guard prepareStatement(sql, into: &statement) == SQLITE_OK else {
                throw MarginDatabaseError.prepareFailed(lastErrorMessage())
            }
            var values: [String] = requiredMatch.map { [$0] } ?? []
            for term in terms {
                let pattern = Self.searchContainsPattern(term)
                values.append(contentsOf: [pattern, pattern, pattern])
            }
            values.append(contentsOf: scopeValues)
            let limitIndex = try bindSearchValues(values, to: statement)
            guard sqlite3_bind_int64(statement, limitIndex, Int64(limit)) == SQLITE_OK else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }

            // Use the full requested limit, not the remaining count: any overlap
            // with MATCH consumes at most results.count of these unique index rows.
            while results.count < limit {
                let step = sqlite3_step(statement)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else {
                    throw MarginDatabaseError.stepFailed(lastErrorMessage())
                }
                let kindRaw = columnString(statement, 0)
                guard let kind = SearchHitKind(rawValue: kindRaw) else { continue }
                let entityID = columnString(statement, 1)
                guard seen.insert("\(kindRaw):\(entityID)").inserted else { continue }
                let title = columnString(statement, 5)
                let body = columnString(statement, 6)
                let source = body.isEmpty ? title : body
                let snippet = plan.positiveHighlightTerms.first.map {
                    Self.makeHighlightedSnippet(in: source, query: $0)
                } ?? String(source.prefix(160)).replacingOccurrences(of: "\n", with: " ")
                results.append(SearchHit(
                    kind: kind,
                    entityID: entityID,
                    studySetID: columnOptionalString(statement, 2).flatMap { $0.isEmpty ? nil : $0 },
                    documentID: columnOptionalString(statement, 3),
                    pageIndex: sqlite3_column_type(statement, 4) == SQLITE_NULL
                        ? nil : Int(sqlite3_column_int(statement, 4)),
                    title: title,
                    snippet: snippet,
                    tags: columnString(statement, 7).split(separator: " ").map(String.init),
                    score: 0.5
                ))
            }
        }
        return results
    }

    private static func contentFTSExpression(_ expression: String) -> String {
        // Routing identifiers are indexed by the legacy schema, but must not
        // satisfy text terms (especially short words in a mixed CJK query).
        "{title body tags} : (\(expression))"
    }

    private func bindSearchValues(_ values: [String], to statement: OpaquePointer?) throws -> Int32 {
        var index: Int32 = 1
        for value in values {
            let result = value.withCString { pointer in
                sqlite3_bind_text(statement, index, pointer, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            }
            guard result == SQLITE_OK else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
            index += 1
        }
        return index
    }

    private static func searchContainsPattern(_ value: String) -> String {
        let literal = value.replacingOccurrences(of: "^", with: "^^")
            .replacingOccurrences(of: "%", with: "^%")
            .replacingOccurrences(of: "_", with: "^_")
        return "%\(literal)%"
    }

    private static func makeHighlightedSnippet(in text: String, query: String) -> String {
        guard !text.isEmpty else { return "" }
        if let range = text.range(of: query, options: .caseInsensitive) {
            let start = text.index(range.lowerBound, offsetBy: -32, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 48, limitedBy: text.endIndex) ?? text.endIndex
            var slice = String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
            if let inner = slice.range(of: query, options: .caseInsensitive) {
                slice.replaceSubrange(inner, with: "【\(slice[inner])】")
            }
            return (start > text.startIndex ? "…" : "") + slice + (end < text.endIndex ? "…" : "")
        }
        return String(text.prefix(80)).replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: - Folders CRUD

    public func upsertFolder(_ folder: CategoryFolder) throws {
        lock.lock()
        defer { lock.unlock() }
        let json = try encodeJSON(folder)
        let sql = "INSERT OR REPLACE INTO folders (id, parent_id, name, sort_order, payload_json) VALUES (?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(stmt) }
        bindText(stmt, 1, folder.id)
        bindOptionalText(stmt, 2, folder.parentID)
        bindText(stmt, 3, folder.name)
        sqlite3_bind_int(stmt, 4, Int32(folder.sortOrder))
        bindText(stmt, 5, json)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
        notifyIfTopLevel()
    }

    public func listFolders() -> [CategoryFolder] {
        queryPayloads("SELECT payload_json FROM folders ORDER BY sort_order ASC, name ASC;", as: CategoryFolder.self)
    }

    public func getFolder(id: String) -> CategoryFolder? {
        querySinglePayload("SELECT payload_json FROM folders WHERE id = ?;", param: id, as: CategoryFolder.self)
    }

    public func deleteFolder(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try executeParamDelete("DELETE FROM folders WHERE id = ?;", id: id)
        notifyIfTopLevel()
    }

    // MARK: - Documents & Pages CRUD

    public func upsertDocument(_ doc: MarginDocument) throws {
        try withTransaction(broadcastChanges: true) {
            var updated = doc
            let latest = getDocument(id: doc.id)
            // A metadata editor may hold a value captured before the reader's
            // background progress commit. Preserve that newer location atomically.
            if let latest,
               let latestOpenedAt = latest.lastOpenedAt,
               latestOpenedAt > (doc.lastOpenedAt ?? .distantPast) {
                let pageCount = max(1, updated.pageCount)
                updated.currentPage = max(0, min(latest.currentPage, pageCount - 1))
                if latest.format == .media && latest.filePath == doc.filePath {
                    updated.mediaPositionMilliseconds = latest.mediaPositionMilliseconds
                    updated.readingProgress = latest.readingProgress
                } else {
                    updated.readingProgress = Double(updated.currentPage + 1) / Double(pageCount)
                }
                updated.lastOpenedAt = latestOpenedAt
            }
            updated.updatedAt = Date()
            let json = try encodeJSON(updated)
            let sql = """
            INSERT OR REPLACE INTO documents (id, folder_id, title, file_path, format, is_trashed, updated_at, payload_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
                throw MarginDatabaseError.prepareFailed(lastErrorMessage())
            }
            defer { releaseStatement(stmt) }
            bindText(stmt, 1, updated.id)
            bindOptionalText(stmt, 2, updated.folderID)
            bindText(stmt, 3, updated.title)
            bindText(stmt, 4, updated.filePath)
            bindText(stmt, 5, updated.format.rawValue)
            sqlite3_bind_int(stmt, 6, updated.isTrashed ? 1 : 0)
            sqlite3_bind_double(stmt, 7, updated.updatedAt.timeIntervalSince1970)
            bindText(stmt, 8, json)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
            if let latest, latest.title != updated.title {
                try retitleDocumentPageIndexes(documentID: updated.id, title: updated.title)
            }
        }
    }

    /// A rename updates every generated page title without decoding/reindexing each page body.
    private func retitleDocumentPageIndexes(documentID: String, title: String) throws {
        let sql = """
        UPDATE margin_fts
        SET title = ? || CASE entity_kind
            WHEN 'documentPage' THEN ' · P.' ELSE ' · OCR P.' END || CAST(page_index + 1 AS TEXT)
        WHERE document_id = ? AND \(Self.documentPageFTSOwnership);
        """
        var statement: OpaquePointer?
        guard prepareStatement(sql, into: &statement) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(statement) }
        bindText(statement, 1, title)
        bindText(statement, 2, documentID)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    /// Saves viewport progress without changing document metadata or broadcasting a content reload.
    /// The predicate runs under the transaction lock so superseded queued samples can be discarded.
    @discardableResult
    public func updateDocumentReadingProgress(
        documentID: String,
        pageIndex: Int,
        lastOpenedAt: Date = Date(),
        expectedFilePath: String? = nil,
        ifCurrent: () -> Bool = { true }
    ) throws -> MarginDocument? {
        try withTransaction(broadcastChanges: false) { () throws -> MarginDocument? in
            guard ifCurrent() else { return nil }
            guard var document = getDocument(id: documentID), document.format != .media,
                  expectedFilePath == nil || document.filePath == expectedFilePath else { return nil }

            let safePageCount = max(1, document.pageCount)
            let clampedPage = max(0, min(pageIndex, safePageCount - 1))
            let progress = Double(clampedPage + 1) / Double(safePageCount)
            let nextOpenedAt = max(document.lastOpenedAt ?? lastOpenedAt, lastOpenedAt)
            guard document.currentPage != clampedPage || document.readingProgress != progress
                || document.lastOpenedAt != nextOpenedAt else {
                return document
            }

            document.currentPage = clampedPage
            document.readingProgress = progress
            document.lastOpenedAt = nextOpenedAt
            try updateStoredDocumentPayload(document)
            return document
        }
    }

    public func updateMediaPlaybackPosition(
        documentID: String, filePath: String, milliseconds: Int64, recordedAt: Date, refreshLibrary: Bool = false
    ) throws {
        try withTransaction(broadcastChanges: refreshLibrary) {
            guard var document = getDocument(id: documentID), !document.isTrashed,
                  document.filePath == filePath, let info = document.mediaInfo, info.durationMilliseconds > 0,
                  recordedAt >= (document.lastOpenedAt ?? .distantPast) else { return }
            let value = min(info.durationMilliseconds, max(0, milliseconds))
            document.mediaPositionMilliseconds = value
            document.readingProgress = Double(value) / Double(info.durationMilliseconds)
            document.lastOpenedAt = recordedAt
            try updateStoredDocumentPayload(document)
        }
    }

    /// Presentation-only changes retain the latest progress and metadata.
    @discardableResult
    public func updateDocumentSmartCrop(documentID: String, enabled: Bool) throws -> MarginDocument? {
        try withTransaction(broadcastChanges: false) { () throws -> MarginDocument? in
            guard var document = getDocument(id: documentID) else { return nil }
            guard document.smartCropEnabled != enabled else { return document }
            document.smartCropEnabled = enabled
            try updateStoredDocumentPayload(document)
            return document
        }
    }

    // The caller owns a transaction; this patch never replaces or recreates a row.
    private func updateStoredDocumentPayload(_ document: MarginDocument) throws {
        let json = try encodeJSON(document)
        var statement: OpaquePointer?
        guard prepareStatement(
            "UPDATE documents SET payload_json = ? WHERE id = ?;", into: &statement
        ) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(statement) }
        bindText(statement, 1, json)
        bindText(statement, 2, document.id)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func getDocument(id: String) -> MarginDocument? {
        querySinglePayload("SELECT payload_json FROM documents WHERE id = ?;", param: id, as: MarginDocument.self)
    }

    public func listDocuments(includeTrashed: Bool = false) -> [MarginDocument] {
        let sql = includeTrashed
            ? "SELECT payload_json FROM documents ORDER BY updated_at DESC;"
            : "SELECT payload_json FROM documents WHERE is_trashed = 0 ORDER BY updated_at DESC;"
        return queryPayloads(sql, as: MarginDocument.self)
    }

    public func deleteDocumentPermanently(id: String) throws {
        // Capture file paths BEFORE removing the DB row so we can safely clean up ONLY managed copies
        // after the transaction commits — NEVER touching external original local files!
        let existingDoc = getDocument(id: id)
        try withTransaction(broadcastChanges: true) {
            if let dependent = listDocuments(includeTrashed: true).first(where: {
                $0.id != id && $0.virtualPDF?.pages.contains(where: { $0.documentID == id }) == true
            }) {
                throw MarginDatabaseError.stepFailed("「\(dependent.title)」仍在引用这个 PDF 的书页")
            }
            try reorganizeVirtualExcerptPages(documentID: id, positions: nil)
            try executeParamDelete("DELETE FROM documents WHERE id = ?;", id: id)
            try executeParamDelete("DELETE FROM document_pages WHERE document_id = ?;", id: id)
            try executeParamDelete(
                "DELETE FROM margin_fts WHERE document_id = ? AND entity_kind IN ('documentPage', 'ocrText');",
                id: id
            )
            try executeParamDelete("DELETE FROM page_annotations WHERE document_id = ?;", id: id)
            try rememberPurgedPaperRevisions("document_id=?", id: id)
            try executeParamDelete("DELETE FROM pdf_extended_notes WHERE document_id = ?;", id: id)
            let docExcerpts = queryPayloadsSingleParam(
                "SELECT payload_json FROM excerpts WHERE document_id = ?;",
                param: id,
                as: Excerpt.self
            )
            for ex in docExcerpts { try deleteExcerptRow(id: ex.id) }
            for var ss in listStudySets(includeTrashed: true) {
                let hadDoc = ss.documentIDs.contains(id) || ss.activeDocumentID == id || ss.inkLayersByDocument?[id] != nil
                if hadDoc {
                    ss.documentIDs.removeAll { $0 == id }
                    ss.inkLayersByDocument?.removeValue(forKey: id)
                    if ss.activeDocumentID == id {
                        ss.activeDocumentID = ss.documentIDs.first
                    }
                    try upsertStudySet(ss)
                }
                for var node in listNodes(studySetID: ss.id) where node.documentID == id {
                    node.documentID = nil
                    node.highlightRect = nil
                    try upsertNode(node)
                }
                for var card in listFlashcards(studySetID: ss.id) where card.documentID == id {
                    card.documentID = nil
                    try upsertFlashcard(card)
                }
            }
        }

        // Post-commit safe disk cleanup: strictly inside managed storage AND unreferenced by any remaining doc.
        let remainingDocs = listDocuments(includeTrashed: true)
        let referencedPaths: Set<String> = Set(
            remainingDocs.flatMap { doc -> [String] in
                var list = [URL(fileURLWithPath: doc.filePath).standardizedFileURL.resolvingSymlinksInPath().path]
                if let base = doc.virtualPDF?.basePDFPath {
                    list.append(URL(fileURLWithPath: base).standardizedFileURL.resolvingSymlinksInPath().path)
                }
                if let cover = doc.coverImagePath, !cover.isEmpty {
                    list.append(URL(fileURLWithPath: cover).standardizedFileURL.resolvingSymlinksInPath().path)
                }
                return list
            }
        )
        let fm = FileManager.default
        if let doc = existingDoc {
            let candidatePaths = [doc.filePath, doc.coverImagePath, doc.virtualPDF?.basePDFPath].compactMap { $0 }
            for path in candidatePaths where isPathInsideManagedStorage(path) {
                let canonical = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
                if !referencedPaths.contains(canonical), fm.fileExists(atPath: path) {
                    try? fm.removeItem(atPath: path)
                }
            }
        }

        // Clean up per-document managed subdirectories (`ManagedDocuments/<id>/` and `Media/documents/<id>/`)
        // strictly when `existingDoc != nil`, `id` is a safe single path component (no `/`, `\`, `.`, `..`),
        // `dir.deletingLastPathComponent()` equals the canonical base root, AND no remaining doc references it.
        let isSafeSingleComponentID = !id.isEmpty && !id.contains("/") && !id.contains("\\") && id != "." && id != ".."
        if existingDoc != nil && isSafeSingleComponentID {
            let managedBase = managedDocumentsDirectory.standardizedFileURL.resolvingSymlinksInPath()
            let mediaDocsBase = mediaDirectoryURL.appendingPathComponent("documents", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            let perDocRoots: [(dir: URL, base: URL)] = [
                (managedBase.appendingPathComponent(id, isDirectory: true), managedBase),
                (mediaDocsBase.appendingPathComponent(id, isDirectory: true), mediaDocsBase)
            ]
            for (dir, baseRoot) in perDocRoots
            where isPathInsideManagedStorage(dir.path)
                && dir.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath() == baseRoot
                && fm.fileExists(atPath: dir.path) {
                let dirPrefix = dir.standardizedFileURL.resolvingSymlinksInPath().path + "/"
                let stillReferenced = referencedPaths.contains { $0.hasPrefix(dirPrefix) }
                if !stillReferenced {
                    try? fm.removeItem(at: dir)
                }
            }
        }
    }

    public func upsertDocumentPageText(documentID: String, documentTitle: String, pageIndex: Int, rawText: String, ocrText: String = "") throws {
        try withTransaction(broadcastChanges: false) {
            // A background indexer may retain an earlier title after a foreground rename.
            let indexedTitle = try documentTitleForIndexing(documentID: documentID, fallback: documentTitle)
            let sql = """
            INSERT INTO document_pages (document_id, page_index, raw_text, ocr_text)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(document_id, page_index) DO UPDATE SET
                raw_text = CASE WHEN excluded.raw_text != '' THEN excluded.raw_text ELSE document_pages.raw_text END,
                ocr_text = CASE WHEN excluded.ocr_text != '' THEN excluded.ocr_text ELSE document_pages.ocr_text END;
            """
            var stmt: OpaquePointer?
            guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
                throw MarginDatabaseError.prepareFailed(lastErrorMessage())
            }
            defer { releaseStatement(stmt) }
            bindText(stmt, 1, documentID)
            sqlite3_bind_int(stmt, 2, Int32(pageIndex))
            bindText(stmt, 3, rawText)
            bindText(stmt, 4, ocrText)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }

            if !rawText.isEmpty {
                try replaceFTSEntry(
                    kind: .documentPage,
                    entityID: "\(documentID)#p\(pageIndex)",
                    documentID: documentID,
                    pageIndex: pageIndex,
                    title: "\(indexedTitle) · P.\(pageIndex + 1)",
                    body: rawText
                )
            }
            if !ocrText.isEmpty {
                try replaceFTSEntry(
                    kind: .ocrText,
                    entityID: "\(documentID)#ocr\(pageIndex)",
                    documentID: documentID,
                    pageIndex: pageIndex,
                    title: "\(indexedTitle) · OCR P.\(pageIndex + 1)",
                    body: ocrText
                )
            }
        }
    }

    private func documentTitleForIndexing(documentID: String, fallback: String) throws -> String {
        var statement: OpaquePointer?
        guard prepareStatement("SELECT title FROM documents WHERE id = ?;", into: &statement) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(statement) }
        bindText(statement, 1, documentID)
        let step = sqlite3_step(statement)
        if step == SQLITE_ROW { return columnString(statement, 0) }
        if step == SQLITE_DONE { return fallback }
        throw MarginDatabaseError.stepFailed(lastErrorMessage())
    }

    /// Identifies generated page indexes, excluding OCR excerpts that share the ocrText kind.
    private static let documentPageFTSOwnership = """
    study_set_id IS NULL AND (
        (entity_kind = 'documentPage' AND entity_id = document_id || '#p' || page_index)
        OR (entity_kind = 'ocrText' AND entity_id = document_id || '#ocr' || page_index)
    )
    """

    /// Replaces one generated page exactly, including empty raw/OCR results.
    /// Other frames and user OCR excerpts retain their own rows and indexes.
    public func replaceDocumentPageText(
        documentID: String, pageIndex: Int, rawText: String, ocrText: String
    ) throws {
        try withTransaction(broadcastChanges: false) {
            guard let document = getDocument(id: documentID), !document.isTrashed,
                  pageIndex >= 0, pageIndex < document.pageCount,
                  pageIndex <= Int(Int32.max) else {
                throw MarginDatabaseError.stepFailed("Cannot replace an unavailable document page.")
            }
            let deletes = [
                "DELETE FROM document_pages WHERE document_id = ? AND page_index = ?;",
                "DELETE FROM margin_fts WHERE document_id = ? AND page_index = ? AND \(Self.documentPageFTSOwnership);"
            ]
            for sql in deletes {
                var statement: OpaquePointer?
                guard prepareStatement(sql, into: &statement) == SQLITE_OK else {
                    throw MarginDatabaseError.prepareFailed(lastErrorMessage())
                }
                defer { releaseStatement(statement) }
                bindText(statement, 1, documentID)
                sqlite3_bind_int(statement, 2, Int32(pageIndex))
                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw MarginDatabaseError.stepFailed(lastErrorMessage())
                }
            }
            try upsertDocumentPageText(
                documentID: documentID, documentTitle: document.title, pageIndex: pageIndex,
                rawText: rawText, ocrText: ocrText
            )
        }
    }

    /// Replaces a complete text snapshot, including empty pages, in one transaction.
    /// Ordinary incremental indexing keeps its existing nonempty OCR/raw-text merge behavior.
    public func replaceDocumentPageTexts(
        documentID: String,
        pageTexts: [(pageIndex: Int, rawText: String, ocrText: String)]
    ) throws {
        try withTransaction(broadcastChanges: false) {
            guard let document = getDocument(id: documentID), !document.isTrashed else {
                throw MarginDatabaseError.stepFailed("Cannot replace text for an unavailable document.")
            }
            var seen = Set<Int>()
            for page in pageTexts {
                guard page.pageIndex >= 0, page.pageIndex < document.pageCount,
                      page.pageIndex <= Int(Int32.max), seen.insert(page.pageIndex).inserted else {
                    throw MarginDatabaseError.stepFailed("The replacement text contains a duplicate or invalid page index.")
                }
            }
            try executeParamDelete("DELETE FROM document_pages WHERE document_id = ?;", id: documentID)
            try executeParamDelete(
                "DELETE FROM margin_fts WHERE document_id = ? AND \(Self.documentPageFTSOwnership);",
                id: documentID
            )
            for page in pageTexts {
                try upsertDocumentPageText(
                    documentID: documentID, documentTitle: document.title, pageIndex: page.pageIndex,
                    rawText: page.rawText, ocrText: page.ocrText
                )
            }
        }
    }

    public func getDocumentPageText(documentID: String, pageIndex: Int) -> (rawText: String, ocrText: String)? {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        let sql = "SELECT raw_text, ocr_text FROM document_pages WHERE document_id = ? AND page_index = ?;"
        guard prepareStatement(sql, into: &stmt) == SQLITE_OK else { return nil }
        defer { releaseStatement(stmt) }
        bindText(stmt, 1, documentID)
        sqlite3_bind_int(stmt, 2, Int32(pageIndex))
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return (columnString(stmt, 0), columnString(stmt, 1))
    }

    /// Updates every stored backlink before publishing the new document order.
    /// A page still holding referenced records cannot silently disappear.
    func remapVirtualPDFAnchors(documentID: String, positions: [Int: Int]) throws {
        func mapped(_ index: Int) throws -> Int {
            guard let page = positions[index] else { throw MarginVirtualPDFError.pageHasNotes(index) }
            return page
        }
        let notes = try queryExtendedNotes("document_id = ?", [documentID])
        for var note in notes {
            let index = try mapped(note.pageIndex)
            guard index != note.pageIndex else { continue }
            note.pageIndex = index
            _ = try writeExtendedNote(note, id: note.id, documentID: documentID, studySetID: note.studySetID,
                                      pageIndex: index, expectedRevision: note.revision)
        }
        // A deleted note cannot be restored onto a newly reassigned ordinal page.
        try rememberPurgedPaperRevisions("document_id=? AND payload_json IS NULL", id: documentID)
        try executeParamDelete("DELETE FROM pdf_extended_notes WHERE document_id = ? AND payload_json IS NULL;", id: documentID)
        try reorganizeVirtualExcerptPages(documentID: documentID, positions: positions)
        let excerpts = queryPayloadsSingleParam(
            "SELECT payload_json FROM excerpts WHERE document_id = ?;", param: documentID, as: Excerpt.self
        )
        for var excerpt in excerpts {
            let page = try mapped(excerpt.pageIndex)
            guard page != excerpt.pageIndex else { continue }
            excerpt.pageIndex = page
            try writeExcerptRow(excerpt)
        }
        let annotations = queryPayloadsSingleParam(
            "SELECT payload_json FROM page_annotations WHERE document_id = ?;", param: documentID, as: PageAnnotation.self
        )
        for var annotation in annotations {
            let page = try mapped(annotation.pageIndex)
            guard page != annotation.pageIndex else { continue }
            annotation.pageIndex = page
            try upsertAnnotation(annotation)
        }
        let nodes = queryPayloadsSingleParam(
            "SELECT payload_json FROM mindmap_nodes WHERE json_extract(payload_json, '$.documentID') = ?;",
            param: documentID, as: MindMapNode.self
        )
        for var node in nodes {
            guard let previous = node.pageIndex else { continue }
            let page = try mapped(previous)
            guard previous != page else { continue }
            node.pageIndex = page
            try upsertNode(node)
        }
        let cards = queryPayloadsSingleParam(
            "SELECT payload_json FROM flashcards WHERE json_extract(payload_json, '$.documentID') = ?;",
            param: documentID, as: Flashcard.self
        )
        for var card in cards {
            guard let previous = card.pageIndex else { continue }
            let page = try mapped(previous)
            guard previous != page else { continue }
            card.pageIndex = page
            try upsertFlashcard(card)
        }
        try MarginDocumentTOCResolver.remapPages(for: documentID, positions: positions, database: self)
    }

    // MARK: - StudySets CRUD

    public func upsertStudySet(_ studySet: StudySet) throws {
        lock.lock()
        defer { lock.unlock() }
        var updated = studySet
        updated.removeUnavailableAttachedNotebooks()
        updated.updatedAt = Date()
        let json = try encodeJSON(updated)
        let sql = """
        INSERT OR REPLACE INTO study_sets (id, folder_id, title, is_trashed, updated_at, payload_json)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(stmt) }
        bindText(stmt, 1, updated.id)
        bindOptionalText(stmt, 2, updated.folderID)
        bindText(stmt, 3, updated.title)
        sqlite3_bind_int(stmt, 4, updated.isTrashed ? 1 : 0)
        sqlite3_bind_double(stmt, 5, updated.updatedAt.timeIntervalSince1970)
        bindText(stmt, 6, json)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
        notifyIfTopLevel()
    }

    public func getStudySet(id: String) -> StudySet? {
        querySinglePayload("SELECT payload_json FROM study_sets WHERE id = ?;", param: id, as: StudySet.self)
    }

    public func listStudySets(includeTrashed: Bool = false) -> [StudySet] {
        let sql = includeTrashed
            ? "SELECT payload_json FROM study_sets ORDER BY updated_at DESC;"
            : "SELECT payload_json FROM study_sets WHERE is_trashed = 0 ORDER BY updated_at DESC;"
        return queryPayloads(sql, as: StudySet.self)
    }

    private func purgeStudySetRecordsInActiveTx(id: String) throws {
        // The empty owner belongs to standalone documents, never to a study set.
        guard !id.isEmpty else { return }
        try executeParamDelete("DELETE FROM study_sets WHERE id = ?;", id: id)
        try executeParamDelete("DELETE FROM excerpts WHERE study_set_id = ?;", id: id)
        try executeParamDelete("DELETE FROM virtual_excerpt_pages WHERE study_set_id = ?;", id: id)
        try executeParamDelete("DELETE FROM virtual_excerpt_members WHERE study_set_id = ?;", id: id)
        try executeParamDelete("DELETE FROM page_annotations WHERE study_set_id = ?;", id: id)
        try rememberPurgedPaperRevisions("study_set_id=?", id: id)
        try executeParamDelete("DELETE FROM pdf_extended_notes WHERE study_set_id = ?;", id: id)
        try executeParamDelete("DELETE FROM mindmap_nodes WHERE study_set_id = ?;", id: id)
        try restoreNotebookWorkbook(nil, id: id)
        try executeParamDelete("DELETE FROM mindmap_frames WHERE study_set_id = ?;", id: id)
        try executeParamDelete("DELETE FROM cross_links WHERE study_set_id = ?;", id: id)
        try executeParamDelete("DELETE FROM flashcards WHERE study_set_id = ?;", id: id)
        try executeParamDelete("DELETE FROM review_logs WHERE study_set_id = ?;", id: id)
        try executeParamDelete("DELETE FROM margin_fts WHERE study_set_id = ?;", id: id)
    }

    public func deleteStudySetPermanently(id: String) throws {
        try inTransaction {
            try purgeStudySetRecordsInActiveTx(id: id)
        }
    }

    // Versioned independently of the library's lightweight study metadata.
    public func studyMindMapRevision(id: String) throws -> Int? {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard prepareStatement("SELECT revision FROM study_mind_maps WHERE study_set_id = ?;", into: &statement) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(statement) }
        bindText(statement, 1, id)
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return Int(sqlite3_column_int64(statement, 0))
        case SQLITE_DONE: return nil
        default: throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func studyMindMap(id: String) throws -> (revision: Int, payload: Data)? {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT revision, payload_json FROM study_mind_maps WHERE study_set_id = ?;"
        var statement: OpaquePointer?
        guard prepareStatement(sql, into: &statement) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(statement) }
        bindText(statement, 1, id)
        switch sqlite3_step(statement) {
        case SQLITE_ROW:
            return (Int(sqlite3_column_int64(statement, 0)), Data(columnString(statement, 1).utf8))
        case SQLITE_DONE:
            return nil
        default:
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func saveStudyMindMap(id: String, payload: Data, expectedRevision: Int?) throws -> Int? {
        lock.lock()
        defer { lock.unlock() }
        // A historical version may predate materialization. Its later first open
        // must not reuse a revision still held by a now-stale native editor.
        let floor = expectedRevision == nil ? (getSetting(forKey: "study.map.revision-floor." + id).flatMap(Int.init) ?? 0) : 0
        let revision = (expectedRevision ?? floor) + 1
        let sql = expectedRevision == nil
            ? """
              INSERT INTO study_mind_maps (revision, payload_json, study_set_id)
              SELECT ?, ?, id FROM study_sets WHERE id = ? AND is_trashed = 0
              ON CONFLICT(study_set_id) DO NOTHING;
              """
            : """
              UPDATE study_mind_maps SET revision = ?, payload_json = ?
              WHERE study_set_id = ? AND revision = ?
                AND EXISTS (SELECT 1 FROM study_sets WHERE id = study_mind_maps.study_set_id AND is_trashed = 0);
              """
        var statement: OpaquePointer?
        guard prepareStatement(sql, into: &statement) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(statement) }
        sqlite3_bind_int64(statement, 1, Int64(revision))
        bindText(statement, 2, String(decoding: payload, as: UTF8.self))
        bindText(statement, 3, id)
        if let expectedRevision {
            sqlite3_bind_int64(statement, 4, Int64(expectedRevision))
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
        return sqlite3_changes(db) == 1 ? revision : nil
    }

    public func deleteTrashedDocumentPermanently(id: String) throws -> Bool {
        try inTransaction {
            guard let doc = getDocument(id: id), doc.isTrashed else { return false }
            try deleteDocumentPermanently(id: id)
            return true
        }
    }

    public func deleteTrashedStudySetPermanently(id: String) throws -> Bool {
        try inTransaction {
            guard let ss = getStudySet(id: id), ss.isTrashed else { return false }
            try purgeStudySetRecordsInActiveTx(id: id)
            return true
        }
    }

    // MARK: - PDF extended notes

    private func queryExtendedNotes(_ predicate: String, _ parameters: [String]) throws -> [PDFExtendedNote] {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        defer { releaseStatement(statement) }
        let sql = "SELECT payload_json FROM pdf_extended_notes WHERE \(predicate) AND payload_json IS NOT NULL ORDER BY page_index, id;"
        guard prepareStatement(sql, into: &statement) == SQLITE_OK else { throw MarginDatabaseError.prepareFailed(lastErrorMessage()) }
        for (i, value) in parameters.enumerated() { bindText(statement, Int32(i + 1), value) }
        var result: [PDFExtendedNote] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                result.append(try decoder.decode(PDFExtendedNote.self, from: Data(columnString(statement, 0).utf8)))
            case SQLITE_DONE: return result
            default: throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func listPDFExtendedNotes(documentID: String, studySetID: String = "", pageIndex: Int? = nil) throws -> [PDFExtendedNote] {
        if let pageIndex {
            return try queryExtendedNotes("document_id = ? AND study_set_id = ? AND page_index = ?",
                                          [documentID, studySetID, String(pageIndex)])
        }
        return try queryExtendedNotes("document_id = ? AND study_set_id = ?", [documentID, studySetID])
    }

    public func listPDFExtendedNotes(studySetID: String) throws -> [PDFExtendedNote] {
        try queryExtendedNotes("study_set_id = ?", [studySetID])
    }

    public func pdfExtendedNote(sourceExcerptID: String) throws -> PDFExtendedNote? {
        try queryExtendedNotes("json_extract(payload_json, '$.sourceExcerptID') = ?", [sourceExcerptID]).first
    }

    public func pdfExtendedNote(id: String) throws -> PDFExtendedNote? {
        try queryExtendedNotes("id = ?", [id]).first
    }

    @discardableResult
    public func savePDFExtendedNote(_ note: PDFExtendedNote) throws -> PDFExtendedNote {
        try inTransaction {
            try note.validate(in: self)
            var saved = note
            saved.revision = try writeExtendedNote(note, id: note.id, documentID: note.documentID, studySetID: note.studySetID,
                                                   pageIndex: note.pageIndex, expectedRevision: note.revision)
            return saved
        }
    }

    public func deletePDFExtendedNote(_ note: PDFExtendedNote) throws {
        try inTransaction {
            guard note.revision > 0 else { throw PDFExtendedNoteError.conflict }
            try note.validate(in: self)
            _ = try writeExtendedNote(nil, id: note.id, documentID: note.documentID, studySetID: note.studySetID,
                                      pageIndex: note.pageIndex, expectedRevision: note.revision)
        }
    }

    func restoreNotebookWorkbook(_ data: Data?, id: String) throws {
        let current = try studyMindMapRevision(id: id)
        if let data {
            guard try saveStudyMindMap(id: id, payload: data, expectedRevision: current) != nil else {
                throw StudyXmindError.revisionConflict
            }
        } else if let current {
            try setSettingChecked(String(current), forKey: "study.map.revision-floor." + id)
            try executeParamDelete("DELETE FROM study_mind_maps WHERE study_set_id=?", id: id)
        }
    }

    func replaceNotebookVersionPapers(_ rows: [PDFExtendedNote], owner: NotebookVersionOwner) throws {
        let previous = owner.kind == .study ? try listPDFExtendedNotes(studySetID: owner.id) : try listPDFExtendedNotes(documentID: owner.id)
        let wanted = Set(rows.map(\.id))
        // Release existing source associations before installing the saved set.
        // Tombstones keep revisions monotonic for any open editor on either side.
        for old in previous {
            _ = try writeExtendedNote(nil, id: old.id, documentID: old.documentID, studySetID: old.studySetID,
                                      pageIndex: old.pageIndex, expectedRevision: old.revision)
        }
        guard wanted.count == rows.count else { throw NotebookVersionStateError.invalid("重复留白") }
        for row in rows {
            try row.validate(in: self, archived: owner.kind == .study)
            let existing = try virtualExcerptSQL("SELECT document_id,study_set_id,revision FROM pdf_extended_notes WHERE id=?", [row.id]).first
            if let existing, existing[0] != row.documentID || existing[1] != row.studySetID {
                throw NotebookVersionStateError.conflict("留白已属于其他笔记本")
            }
            let floor = existing == nil ? getSetting(forKey: "notebook.purged-paper-revision").flatMap(Int.init) ?? 0 : 0
            guard floor < Int.max - 1 else { throw PDFExtendedNoteError.conflict }
            _ = try writeExtendedNote(row, id: row.id, documentID: row.documentID, studySetID: row.studySetID,
                                      pageIndex: row.pageIndex, expectedRevision: existing.flatMap { Int($0[2]) } ?? 0,
                                      restoring: existing != nil, minimumRevision: floor + 1)
        }
    }

    /// Keep just one high-water mark, rather than retaining permanently deleted note bodies or IDs.
    private func rememberPurgedPaperRevisions(_ predicate: String, id: String) throws {
        let rows = try virtualExcerptSQL("SELECT COALESCE(MAX(revision),0) FROM pdf_extended_notes WHERE \(predicate)", [id])
        guard let raw = rows.first?.first, let highest = Int(raw), highest > 0 else { return }
        let key = "notebook.purged-paper-revision"
        if highest > (getSetting(forKey: key).flatMap(Int.init) ?? 0) { try setSettingChecked(String(highest), forKey: key) }
    }

    /// A study archive may contain a source that the owner has temporarily unmounted.
    /// Preserve that ownership and never replace an existing note with different content.
    public func importArchivedPDFExtendedNote(_ imported: PDFExtendedNote) throws {
        try inTransaction {
            var note = imported
            note.revision = 0
            if let id = note.sourceExcerptID {
                let excerpt = getExcerpt(id: id)
                if excerpt?.documentID != note.documentID || excerpt?.studySetID != note.studySetID || excerpt?.pageIndex != note.pageIndex {
                    note.sourceExcerptID = nil
                } else if let existing = try pdfExtendedNote(sourceExcerptID: id) {
                    if existing.matchesArchived(note) { return }
                    // One active paper owns this source. Preserve distinct imported work as independent paper.
                    note.sourceExcerptID = nil
                }
            }
            try note.validate(in: self, archived: true)
            func insert(_ value: PDFExtendedNote) throws {
                _ = try writeExtendedNote(value, id: value.id, documentID: value.documentID, studySetID: value.studySetID,
                                          pageIndex: value.pageIndex, expectedRevision: 0)
            }
            var copyNumber = 0
            while true {
                do {
                    try insert(note)
                    return
                } catch PDFExtendedNoteError.conflict {
                    if try pdfExtendedNote(id: note.id)?.matchesArchived(note) == true { return }
                    // Retries find the same imported identity even among identical handwritten sheets.
                    copyNumber += 1
                    note.id = imported.archiveCopyID(copyNumber)
                }
            }
        }
    }

    /// A tombstone carries the revision through deletion. Only its guarded undo can reuse the ID.
    @discardableResult
    private func writeExtendedNote(_ value: PDFExtendedNote?, id: String, documentID: String, studySetID: String,
                                   pageIndex: Int, expectedRevision: Int, restoring: Bool = false, minimumRevision: Int = 0) throws -> Int {
        guard (0..<Int.max).contains(expectedRevision) else { throw PDFExtendedNoteError.conflict }
        var value = value
        let revision = max(expectedRevision + 1, minimumRevision)
        value?.revision = revision
        let payload = try value.map { try encodeJSON($0) }
        let sql: String
        if expectedRevision == 0 {
            sql = "INSERT INTO pdf_extended_notes(page_index, revision, payload_json, id, document_id, study_set_id) VALUES (?,?,?,?,?,?) ON CONFLICT(id) DO NOTHING;"
        } else {
            let test = restoring ? "" : " AND payload_json IS NOT NULL"
            sql = "UPDATE pdf_extended_notes SET page_index=?, revision=?, payload_json=? WHERE id=? AND document_id=? AND study_set_id=? AND revision=?\(test);"
        }
        var statement: OpaquePointer?
        defer { releaseStatement(statement) }
        guard prepareStatement(sql, into: &statement) == SQLITE_OK else { throw MarginDatabaseError.prepareFailed(lastErrorMessage()) }
        sqlite3_bind_int64(statement, 1, Int64(pageIndex))
        sqlite3_bind_int64(statement, 2, Int64(revision))
        bindOptionalText(statement, 3, payload)
        bindText(statement, 4, id)
        bindText(statement, 5, documentID)
        bindText(statement, 6, studySetID)
        if expectedRevision > 0 { sqlite3_bind_int64(statement, 7, Int64(expectedRevision)) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw MarginDatabaseError.stepFailed(lastErrorMessage()) }
        guard sqlite3_changes(db) == 1 else { throw PDFExtendedNoteError.conflict }
        return revision
    }

    public func applyPDFExtendedNoteUndo(_ step: PDFExtendedNoteUndoStep) throws -> PDFExtendedNoteUndoStep {
        try inTransaction {
            let current = try pdfExtendedNote(id: step.id)
            guard step.expectedRevision > 0, let owner = step.previous ?? current, owner.id == step.id,
                  owner.documentID == step.documentID, owner.studySetID == step.studySetID else {
                throw PDFExtendedNoteError.conflict
            }
            if let capture = step.capture, step.previous != nil { try replayPDFCapture(capture, restoring: true) }
            try owner.validate(in: self)
            let revision = try writeExtendedNote(step.previous, id: step.id, documentID: step.documentID,
                                                 studySetID: step.studySetID, pageIndex: owner.pageIndex,
                                                 expectedRevision: step.expectedRevision, restoring: true)
            if let capture = step.capture, step.previous == nil { try replayPDFCapture(capture, restoring: false) }
            var inverse = PDFExtendedNoteUndoStep(note: owner, previous: current, previousRevision: step.expectedRevision, expectedRevision: revision)
            inverse.capture = step.capture
            return inverse
        }
    }

    /// Prepared access for the virtual-page excerpt indexes; callers hold a transaction across related writes.
    func virtualExcerptSQL(_ sql: String, _ parameters: [String] = []) throws -> [[String]] {
        try queryTextRows(sql, parameters)
    }

    func queryTextRows(_ sql: String, _ parameters: [String] = []) throws -> [[String]] {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        defer { releaseStatement(statement) }
        guard prepareStatement(sql, into: &statement) == SQLITE_OK else { throw MarginDatabaseError.prepareFailed(lastErrorMessage()) }
        _ = try bindSearchValues(parameters, to: statement)
        var rows: [[String]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append((0..<sqlite3_column_count(statement)).map { columnString(statement, $0) })
            case SQLITE_DONE: return rows
            default: throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    func notebookVersionObject(_ hash: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        defer { releaseStatement(statement) }
        guard prepareStatement("SELECT bytes FROM notebook_version_objects WHERE hash=?", into: &statement) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        bindText(statement, 1, hash)
        switch sqlite3_step(statement) {
        case SQLITE_ROW:
            let count = Int(sqlite3_column_bytes(statement, 0))
            guard count > 0 else { return Data() }
            guard let pointer = sqlite3_column_blob(statement, 0) else { throw MarginDatabaseError.encodingFailed }
            return Data(bytes: pointer, count: count)
        case SQLITE_DONE: return nil
        default: throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    /// Reads immutable binary content one bounded block at a time under the connection lock.
    func readNotebookVersionObject(_ hash: String, _ consume: (UnsafeRawBufferPointer) throws -> Void) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        defer { releaseStatement(stmt) }
        guard prepareStatement("SELECT rowid FROM notebook_version_objects WHERE hash=?", into: &stmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        bindText(stmt, 1, hash)
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw NotebookVersionError.invalidArchive }
        var blob: OpaquePointer?
        guard sqlite3_blob_open(db, "main", "notebook_version_objects", "bytes", sqlite3_column_int64(stmt, 0), 0, &blob) == SQLITE_OK else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
        defer { sqlite3_blob_close(blob) }
        let length = Int(sqlite3_blob_bytes(blob))
        var block = [UInt8](repeating: 0, count: min(length, 1 << 20))
        var offset = 0
        while offset < length {
            let count = min(length - offset, block.count)
            try block.withUnsafeMutableBytes { memory in
                guard sqlite3_blob_read(blob, memory.baseAddress, Int32(count), Int32(offset)) == SQLITE_OK else {
                    throw MarginDatabaseError.stepFailed(lastErrorMessage())
                }
                try consume(UnsafeRawBufferPointer(rebasing: memory[..<count]))
            }
            offset += count
        }
        return Int64(length)
    }

    func insertNotebookVersionObject(_ data: Data, hash: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        defer { releaseStatement(statement) }
        guard prepareStatement("INSERT INTO notebook_version_objects(hash,bytes) VALUES (?,?) ON CONFLICT(hash) DO NOTHING", into: &statement) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        bindText(statement, 1, hash)
        try data.withUnsafeBytes { bytes in
            let bound = bytes.isEmpty ? sqlite3_bind_zeroblob(statement, 2, 0)
                : sqlite3_bind_blob64(statement, 2, bytes.baseAddress, UInt64(bytes.count), nil)
            defer { sqlite3_clear_bindings(statement) }
            guard bound == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw MarginDatabaseError.stepFailed(lastErrorMessage()) }
        }
    }

    // MARK: - Excerpts & Annotations CRUD

    public func upsertExcerpt(_ excerpt: Excerpt) throws {
        try inTransaction { try synchronizeVirtualExcerpt(excerpt) }
    }

    /// Importers install the archive's explicit synchronization identities after restoring all rows.
    public func upsertArchivedExcerpt(_ excerpt: Excerpt) throws {
        try inTransaction { try writeExcerptRow(excerpt) }
    }

    func writeExcerptRow(_ excerpt: Excerpt) throws {
        if let paper = try pdfExtendedNote(sourceExcerptID: excerpt.id),
           paper.documentID != excerpt.documentID || paper.studySetID != excerpt.studySetID || paper.pageIndex != excerpt.pageIndex {
            try detachPDFPaper(paper)
        }
        let json = try encodeJSON(excerpt)
        let sql = """
        INSERT OR REPLACE INTO excerpts (id, study_set_id, document_id, page_index, color_index, created_at, payload_json)
        VALUES (?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(stmt) }
        bindText(stmt, 1, excerpt.id)
        bindText(stmt, 2, excerpt.studySetID)
        bindText(stmt, 3, excerpt.documentID)
        sqlite3_bind_int(stmt, 4, Int32(excerpt.pageIndex))
        sqlite3_bind_int(stmt, 5, Int32(excerpt.colorIndex))
        sqlite3_bind_double(stmt, 6, excerpt.createdAt.timeIntervalSince1970)
        bindText(stmt, 7, json)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
        // A kind change must not leave the previous excerpt index behind.
        try deleteFTSEntry(kind: excerpt.kind == .ocrText ? .excerpt : .ocrText, entityID: excerpt.id)
        try replaceFTSEntry(
            kind: excerpt.kind == .ocrText ? .ocrText : .excerpt,
            entityID: excerpt.id,
            studySetID: excerpt.studySetID,
            documentID: excerpt.documentID,
            pageIndex: excerpt.pageIndex,
            title: String(excerpt.text.prefix(48)),
            body: [excerpt.text, excerpt.ocrText ?? "", excerpt.commentText ?? ""].joined(separator: "\n"),
            tags: excerpt.tags
        )
    }

    public func getExcerpt(id: String) -> Excerpt? {
        querySinglePayload("SELECT payload_json FROM excerpts WHERE id = ?;", param: id, as: Excerpt.self)
    }

    public func listExcerpts(studySetID: String, documentID: String? = nil) -> [Excerpt] {
        if let documentID {
            return queryPayloadsTwoParams(
                "SELECT payload_json FROM excerpts WHERE study_set_id = ? AND document_id = ? ORDER BY page_index ASC, created_at ASC;",
                p1: studySetID,
                p2: documentID,
                as: Excerpt.self
            )
        }
        return queryPayloadsSingleParam(
            "SELECT payload_json FROM excerpts WHERE study_set_id = ? ORDER BY created_at ASC;",
            param: studySetID,
            as: Excerpt.self
        )
    }

    /// Standalone reader records use an empty owner ID; study-owned excerpts stay isolated.
    public func listDocumentExcerpts(documentID: String) -> [Excerpt] {
        guard !documentID.isEmpty else { return [] }
        return queryPayloadsSingleParam(
            "SELECT payload_json FROM excerpts WHERE study_set_id = '' AND document_id = ? ORDER BY page_index ASC, created_at ASC, id ASC;",
            param: documentID,
            as: Excerpt.self
        )
    }

    private func detachPDFPaper(_ previous: PDFExtendedNote) throws {
        var paper = previous
        paper.sourceExcerptID = nil
        _ = try writeExtendedNote(paper, id: paper.id, documentID: paper.documentID, studySetID: paper.studySetID,
                                  pageIndex: paper.pageIndex, expectedRevision: paper.revision)
    }

    public func deleteExcerpt(id: String) throws {
        try inTransaction {
            for memberID in try liveVirtualExcerptIDs(for: id) { try deleteExcerptRow(id: memberID) }
        }
    }

    func deleteExcerptRow(id: String) throws {
        let ownerStudySetID = getExcerpt(id: id)?.studySetID
        if let paper = try pdfExtendedNote(sourceExcerptID: id) { try detachPDFPaper(paper) }
        try executeParamDelete("DELETE FROM excerpts WHERE id = ?;", id: id)
        try deleteFTSEntry(kind: .excerpt, entityID: id)
        try deleteFTSEntry(kind: .ocrText, entityID: id)
        if let ssID = ownerStudySetID, !ssID.isEmpty {
            for var node in listNodes(studySetID: ssID) where node.excerptID == id || node.mergedExcerptIDs.contains(id) {
                node.mergedExcerptIDs.removeAll { $0 == id }
                if node.excerptID == id {
                    if let promotedID = node.mergedExcerptIDs.first(where: { getExcerpt(id: $0) != nil }),
                       var promoted = getExcerpt(id: promotedID) {
                        node.mergedExcerptIDs.removeAll { $0 == promotedID }
                        node.excerptID = promoted.id
                        node.documentID = promoted.documentID
                        node.pageIndex = promoted.pageIndex
                        node.highlightRect = promoted.rects.first
                        if promoted.linkedNodeID != node.id {
                            promoted.linkedNodeID = node.id
                            try upsertExcerpt(promoted)
                        }
                    } else {
                        node.excerptID = nil
                    }
                }
                try upsertNode(node)
            }
            for var card in listFlashcards(studySetID: ssID) where card.sourceExcerptID == id {
                card.sourceExcerptID = nil
                try upsertFlashcard(card)
            }
        }
    }

    public func upsertAnnotation(_ annotation: PageAnnotation) throws {
        lock.lock()
        defer { lock.unlock() }
        let json = try encodeJSON(annotation)
        let sql = """
        INSERT OR REPLACE INTO page_annotations (id, study_set_id, document_id, page_index, created_at, payload_json)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(stmt) }
        bindText(stmt, 1, annotation.id)
        bindText(stmt, 2, annotation.studySetID)
        bindText(stmt, 3, annotation.documentID)
        sqlite3_bind_int(stmt, 4, Int32(annotation.pageIndex))
        sqlite3_bind_double(stmt, 5, annotation.createdAt.timeIntervalSince1970)
        bindText(stmt, 6, json)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
        notifyIfTopLevel()
    }

    public func getAnnotation(id: String) -> PageAnnotation? {
        queryPayloadsSingleParam(
            "SELECT payload_json FROM page_annotations WHERE id = ? LIMIT 1;",
            param: id,
            as: PageAnnotation.self
        ).first
    }

    public func listAnnotations(studySetID: String, documentID: String? = nil, pageIndex: Int? = nil) -> [PageAnnotation] {
        var sql = "SELECT payload_json FROM page_annotations WHERE study_set_id = ?"
        var parameters = [studySetID]
        if let documentID {
            sql += " AND document_id = ?"
            parameters.append(documentID)
        }
        if let pageIndex {
            sql += " AND page_index = ?"
            parameters.append(String(pageIndex))
        }
        sql += " ORDER BY created_at ASC;"
        return queryPayloads(sql, as: PageAnnotation.self, parameters: parameters)
    }

    /// Reads only document-owned annotations, without loading annotations from other documents.
    public func listDocumentAnnotations(documentID: String, pageIndex: Int? = nil) -> [PageAnnotation] {
        guard !documentID.isEmpty else { return [] }
        if let pageIndex, pageIndex < 0 { return [] }

        var sql = "SELECT payload_json FROM page_annotations WHERE study_set_id = '' AND document_id = ?"
        var parameters = [documentID]
        if let pageIndex {
            sql += " AND page_index = ?"
            parameters.append(String(pageIndex))
        }
        sql += " ORDER BY page_index ASC, created_at ASC, id ASC;"
        return queryPayloads(sql, as: PageAnnotation.self, parameters: parameters)
    }

    public func deleteAnnotation(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try executeParamDelete("DELETE FROM page_annotations WHERE id = ?;", id: id)
        notifyIfTopLevel()
    }

    // MARK: - MindMap Nodes, Frames & CrossLinks CRUD

    public func upsertNode(_ node: MindMapNode) throws {
        try withTransaction(broadcastChanges: true) {
            let json = try encodeJSON(node)
            let sql = """
            INSERT OR REPLACE INTO mindmap_nodes (id, study_set_id, parent_id, sort_order, x, y, width, height, updated_at, payload_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
                throw MarginDatabaseError.prepareFailed(lastErrorMessage())
            }
            defer { releaseStatement(stmt) }
            bindText(stmt, 1, node.id)
            bindText(stmt, 2, node.studySetID)
            bindOptionalText(stmt, 3, node.parentID)
            sqlite3_bind_int(stmt, 4, Int32(node.sortOrder))
            sqlite3_bind_double(stmt, 5, node.x)
            sqlite3_bind_double(stmt, 6, node.y)
            sqlite3_bind_double(stmt, 7, node.width)
            sqlite3_bind_double(stmt, 8, node.height)
            sqlite3_bind_double(stmt, 9, node.updatedAt.timeIntervalSince1970)
            bindText(stmt, 10, json)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }

            let commentBody = node.comments.map(\.content).joined(separator: "\n")
            try replaceFTSEntry(
                kind: .mindMapNode,
                entityID: node.id,
                studySetID: node.studySetID,
                documentID: node.documentID,
                pageIndex: node.pageIndex,
                title: node.title,
                body: [node.bodyText, commentBody].filter { !$0.isEmpty }.joined(separator: "\n"),
                tags: node.tags
            )
        }
    }

    public func getNode(id: String) -> MindMapNode? {
        querySinglePayload("SELECT payload_json FROM mindmap_nodes WHERE id = ?;", param: id, as: MindMapNode.self)
    }

    public func listNodes(studySetID: String) -> [MindMapNode] {
        queryPayloadsSingleParam(
            "SELECT payload_json FROM mindmap_nodes WHERE study_set_id = ? ORDER BY sort_order ASC, updated_at ASC;",
            param: studySetID,
            as: MindMapNode.self
        )
    }

    public func deleteNode(id: String) throws {
        try withTransaction(broadcastChanges: true) {
            let deletedNode = getNode(id: id)
            let ownerStudySetID = deletedNode?.studySetID
            try executeParamDelete("DELETE FROM mindmap_nodes WHERE id = ?;", id: id)
            try executeParamDelete("DELETE FROM cross_links WHERE source_node_id = ?;", id: id)
            try executeParamDelete("DELETE FROM cross_links WHERE target_node_id = ?;", id: id)
            try deleteFTSEntry(kind: .mindMapNode, entityID: id)
            if let ssID = ownerStudySetID {
                for var peer in listNodes(studySetID: ssID)
                where peer.linkedNodeIDs.contains(id) || peer.parentID == id || peer.childMindMapOwnerID == id {
                    peer.linkedNodeIDs.removeAll { $0 == id }
                    if peer.parentID == id {
                        peer.parentID = deletedNode?.parentID
                    }
                    if peer.childMindMapOwnerID == id {
                        peer.childMindMapOwnerID = deletedNode?.childMindMapOwnerID
                    }
                    try upsertNode(peer)
                }
                for var frame in listFrames(studySetID: ssID) where frame.nodeIDs.contains(id) {
                    frame.nodeIDs.removeAll { $0 == id }
                    try upsertFrame(frame)
                }
                for var ex in listExcerpts(studySetID: ssID) where ex.linkedNodeID == id {
                    ex.linkedNodeID = nil
                    try upsertExcerpt(ex)
                }
                for var card in listFlashcards(studySetID: ssID) where card.sourceNodeID == id {
                    card.sourceNodeID = nil
                    try upsertFlashcard(card)
                }
                if let oldOwnerID = deletedNode?.childMindMapOwnerID, oldOwnerID != id {
                    let remainingNodes = listNodes(studySetID: ssID)
                    if !remainingNodes.contains(where: { $0.childMindMapOwnerID == oldOwnerID }),
                       var ownerNode = remainingNodes.first(where: { $0.id == oldOwnerID }),
                       ownerNode.hasChildMindMap {
                        ownerNode.hasChildMindMap = false
                        try upsertNode(ownerNode)
                    }
                }
            }
        }
    }

    public func upsertFrame(_ frame: MindMapFrame) throws {
        lock.lock()
        defer { lock.unlock() }
        let json = try encodeJSON(frame)
        let sql = "INSERT OR REPLACE INTO mindmap_frames (id, study_set_id, payload_json) VALUES (?, ?, ?);"
        var stmt: OpaquePointer?
        guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(stmt) }
        bindText(stmt, 1, frame.id)
        bindText(stmt, 2, frame.studySetID)
        bindText(stmt, 3, json)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
        notifyIfTopLevel()
    }

    public func getFrame(id: String) -> MindMapFrame? {
        queryPayloadsSingleParam(
            "SELECT payload_json FROM mindmap_frames WHERE id = ? LIMIT 1;",
            param: id,
            as: MindMapFrame.self
        ).first
    }

    public func listFrames(studySetID: String) -> [MindMapFrame] {
        queryPayloadsSingleParam("SELECT payload_json FROM mindmap_frames WHERE study_set_id = ?;", param: studySetID, as: MindMapFrame.self)
    }

    public func deleteFrame(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try executeParamDelete("DELETE FROM mindmap_frames WHERE id = ?;", id: id)
        notifyIfTopLevel()
    }

    public func getCrossLink(id: String) -> CrossLink? {
        querySinglePayload("SELECT payload_json FROM cross_links WHERE id = ?;", param: id, as: CrossLink.self)
    }

    public func upsertCrossLink(_ link: CrossLink) throws {
        try withTransaction(broadcastChanges: true) {
            let json = try encodeJSON(link)
            let sql = "INSERT OR REPLACE INTO cross_links (id, study_set_id, source_node_id, target_node_id, payload_json) VALUES (?, ?, ?, ?, ?);"
            var stmt: OpaquePointer?
            guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
                throw MarginDatabaseError.prepareFailed(lastErrorMessage())
            }
            defer { releaseStatement(stmt) }
            bindText(stmt, 1, link.id)
            bindText(stmt, 2, link.studySetID)
            bindText(stmt, 3, link.sourceNodeID)
            bindText(stmt, 4, link.targetNodeID)
            bindText(stmt, 5, json)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
            if link.sourceNodeID != link.targetNodeID,
               var srcNode = getNode(id: link.sourceNodeID),
               var dstNode = getNode(id: link.targetNodeID) {
                if !srcNode.linkedNodeIDs.contains(link.targetNodeID) {
                    srcNode.linkedNodeIDs.append(link.targetNodeID)
                    try upsertNode(srcNode)
                }
                if !dstNode.linkedNodeIDs.contains(link.sourceNodeID) {
                    dstNode.linkedNodeIDs.append(link.sourceNodeID)
                    try upsertNode(dstNode)
                }
            }
        }
    }

    public func listCrossLinks(studySetID: String) -> [CrossLink] {
        queryPayloadsSingleParam("SELECT payload_json FROM cross_links WHERE study_set_id = ?;", param: studySetID, as: CrossLink.self)
    }

    public func deleteCrossLink(id: String) throws {
        try withTransaction(broadcastChanges: true) {
            let existing = getCrossLink(id: id)
            try executeParamDelete("DELETE FROM cross_links WHERE id = ?;", id: id)
            if let existing {
                let remaining = listCrossLinks(studySetID: existing.studySetID)
                let stillConnected = remaining.contains {
                    ($0.sourceNodeID == existing.sourceNodeID && $0.targetNodeID == existing.targetNodeID) ||
                    ($0.sourceNodeID == existing.targetNodeID && $0.targetNodeID == existing.sourceNodeID)
                }
                if !stillConnected {
                    if var srcNode = getNode(id: existing.sourceNodeID),
                       srcNode.linkedNodeIDs.contains(existing.targetNodeID) {
                        srcNode.linkedNodeIDs.removeAll { $0 == existing.targetNodeID }
                        try upsertNode(srcNode)
                    }
                    if var dstNode = getNode(id: existing.targetNodeID),
                       dstNode.linkedNodeIDs.contains(existing.sourceNodeID) {
                        dstNode.linkedNodeIDs.removeAll { $0 == existing.sourceNodeID }
                        try upsertNode(dstNode)
                    }
                }
            }
        }
    }

    // MARK: - Flashcards & Review Logs CRUD

    public func upsertFlashcard(_ card: Flashcard) throws {
        try withTransaction(broadcastChanges: true) {
            let json = try encodeJSON(card)
            let sql = """
            INSERT OR REPLACE INTO flashcards (id, study_set_id, deck_name, due_at, state, payload_json)
            VALUES (?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
                throw MarginDatabaseError.prepareFailed(lastErrorMessage())
            }
            defer { releaseStatement(stmt) }
            bindText(stmt, 1, card.id)
            bindText(stmt, 2, card.studySetID)
            bindText(stmt, 3, card.deckName)
            sqlite3_bind_double(stmt, 4, card.dueAt.timeIntervalSince1970)
            sqlite3_bind_int(stmt, 5, Int32(card.state.rawValue))
            bindText(stmt, 6, json)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
            try replaceFTSEntry(
                kind: .flashcard,
                entityID: card.id,
                studySetID: card.studySetID,
                documentID: card.documentID,
                pageIndex: card.pageIndex,
                title: card.frontTitle,
                body: [card.frontPrompt, card.backContent, card.clozeMarkup].joined(separator: "\n"),
                tags: card.tags
            )
        }
    }

    public func getFlashcard(id: String) -> Flashcard? {
        querySinglePayload("SELECT payload_json FROM flashcards WHERE id = ?;", param: id, as: Flashcard.self)
    }

    public func listFlashcards(studySetID: String? = nil, dueOnlyAt referenceDate: Date? = nil) -> [Flashcard] {
        var cards: [Flashcard]
        if let studySetID {
            cards = queryPayloadsSingleParam(
                "SELECT payload_json FROM flashcards WHERE study_set_id = ? ORDER BY due_at ASC;",
                param: studySetID,
                as: Flashcard.self
            )
        } else {
            cards = queryPayloads("SELECT payload_json FROM flashcards ORDER BY due_at ASC;", as: Flashcard.self)
        }
        if let referenceDate {
            cards = cards.filter { $0.dueAt <= referenceDate }
        }
        return cards
    }

    public func deleteFlashcard(id: String) throws {
        try withTransaction(broadcastChanges: true) {
            try executeParamDelete("DELETE FROM flashcards WHERE id = ?;", id: id)
            try deleteFTSEntry(kind: .flashcard, entityID: id)
        }
    }

    public func insertReviewLog(_ log: ReviewLog) throws {
        lock.lock()
        defer { lock.unlock() }
        let json = try encodeJSON(log)
        let sql = "INSERT OR REPLACE INTO review_logs (id, card_id, study_set_id, reviewed_at, payload_json) VALUES (?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(stmt) }
        bindText(stmt, 1, log.id)
        bindText(stmt, 2, log.cardID)
        bindText(stmt, 3, log.studySetID)
        sqlite3_bind_double(stmt, 4, log.reviewedAt.timeIntervalSince1970)
        bindText(stmt, 5, json)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
        notifyIfTopLevel()
    }

    public func listReviewLogs(studySetID: String? = nil) -> [ReviewLog] {
        if let studySetID {
            return queryPayloadsSingleParam(
                "SELECT payload_json FROM review_logs WHERE study_set_id = ? ORDER BY reviewed_at DESC;",
                param: studySetID,
                as: ReviewLog.self
            )
        }
        return queryPayloads("SELECT payload_json FROM review_logs ORDER BY reviewed_at DESC;", as: ReviewLog.self)
    }

    public func rebindReviewLogs(fromCardID oldCardID: String, toCardID newCardID: String, studySetID: String) throws {
        guard !oldCardID.isEmpty, !newCardID.isEmpty, oldCardID != newCardID else { return }
        lock.lock()
        defer { lock.unlock() }

        let selectSQL = "SELECT payload_json FROM review_logs WHERE study_set_id = ? AND card_id = ?;"
        var selectStmt: OpaquePointer?
        guard prepareStatement(selectSQL, into: &selectStmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        bindText(selectStmt, 1, studySetID)
        bindText(selectStmt, 2, oldCardID)

        var matchedLogs: [ReviewLog] = []
        while sqlite3_step(selectStmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(selectStmt, 0) {
                let raw = String(cString: cStr)
                if let data = raw.data(using: .utf8),
                   let decoded = try? decoder.decode(ReviewLog.self, from: data) {
                    matchedLogs.append(decoded)
                }
            }
        }
        releaseStatement(selectStmt)
        guard !matchedLogs.isEmpty else { return }

        let updateSQL = "UPDATE review_logs SET card_id = ?, payload_json = ? WHERE id = ?;"
        var updateStmt: OpaquePointer?
        guard prepareStatement(updateSQL, into: &updateStmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(updateStmt) }

        for var log in matchedLogs {
            log.cardID = newCardID
            let json = try encodeJSON(log)
            sqlite3_reset(updateStmt)
            sqlite3_clear_bindings(updateStmt)
            bindText(updateStmt, 1, newCardID)
            bindText(updateStmt, 2, json)
            bindText(updateStmt, 3, log.id)
            guard sqlite3_step(updateStmt) == SQLITE_DONE else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
        }
        notifyIfTopLevel()
    }

    // MARK: - Key-Value App Preferences

    public func setSetting(_ value: String, forKey key: String) {
        try? setSettingChecked(value, forKey: key)
    }

    public func setSettingChecked(_ value: String, forKey key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        defer { releaseStatement(stmt) }
        guard prepareStatement("INSERT OR REPLACE INTO app_kv (key, value) VALUES (?, ?);", into: &stmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        bindText(stmt, 1, key)
        bindText(stmt, 2, value)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    /// Restore an absent preference without replacing it with an empty value.
    public func removeSetting(forKey key: String) throws {
        try withTransaction(broadcastChanges: false) {
            var statement: OpaquePointer?
            defer { releaseStatement(statement) }
            guard prepareStatement("DELETE FROM app_kv WHERE key = ?;", into: &statement) == SQLITE_OK else {
                throw MarginDatabaseError.prepareFailed(lastErrorMessage())
            }
            let result = key.withCString {
                sqlite3_bind_text(statement, 1, $0, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            }
            guard result == SQLITE_OK else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw MarginDatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func getSetting(forKey key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard prepareStatement("SELECT value FROM app_kv WHERE key = ?;", into: &stmt) == SQLITE_OK else { return nil }
        defer { releaseStatement(stmt) }
        bindText(stmt, 1, key)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnString(stmt, 0)
    }

    // MARK: - Low-Level Helpers

    // These helpers and the pool are only used while the recursive lock is held.
    private func prepareStatement(_ sql: String, into statement: inout OpaquePointer?) -> Int32 {
        statementPool.prepare(database: db, sql: sql, statement: &statement)
    }

    private func releaseStatement(_ statement: OpaquePointer?) {
        statementPool.release(statement)
    }

    private func notifyIfTopLevel() {
        if suppressBroadcastDepth == 0 {
            postDarwinChangedNotification()
        }
    }

    private func executeParamDelete(_ sql: String, id: String) throws {
        var stmt: OpaquePointer?
        guard prepareStatement(sql, into: &stmt) == SQLITE_OK else {
            throw MarginDatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { releaseStatement(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MarginDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    private func querySinglePayload<T: Decodable>(_ sql: String, param: String, as type: T.Type) -> T? {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard prepareStatement(sql, into: &stmt) == SQLITE_OK else { return nil }
        defer { releaseStatement(stmt) }
        bindText(stmt, 1, param)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeJSON(type, from: columnString(stmt, 0))
    }

    private func queryPayloads<T: Decodable>(_ sql: String, as type: T.Type, parameters: [String] = []) -> [T] {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard prepareStatement(sql, into: &stmt) == SQLITE_OK else { return [] }
        defer { releaseStatement(stmt) }
        for (offset, value) in parameters.enumerated() {
            bindText(stmt, Int32(offset + 1), value)
        }
        var items: [T] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = decodeJSON(type, from: columnString(stmt, 0)) {
                items.append(item)
            }
        }
        return items
    }

    private func queryPayloadsSingleParam<T: Decodable>(_ sql: String, param: String, as type: T.Type) -> [T] {
        queryPayloads(sql, as: type, parameters: [param])
    }

    private func queryPayloadsTwoParams<T: Decodable>(_ sql: String, p1: String, p2: String, as type: T.Type) -> [T] {
        queryPayloads(sql, as: type, parameters: [p1, p2])
    }

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, (value as NSString).utf8String, -1, SQLITE_TRANSIENT_DESTRUCTOR)
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value {
            bindText(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnString(_ stmt: OpaquePointer?, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }

    private func columnOptionalString(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }

    private func lastErrorMessage() -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
    }
}
