import AppKit
import CoreGraphics
import CoreText
import Foundation
import SwiftUI
import MarginCore

// MARK: - Zero-WebView Native Offline Math Renderer (CoreGraphics + CoreText)

public enum MathFontStyle: Sendable, Hashable {
    case mathItalic
    case roman
    case bold
    case blackboard
    case calligraphic
    case monospace
}

public enum MathAccentKind: Sendable, Hashable {
    case hat
    case wideHat
    case bar
    case overline
    case underline
    case vec
    case tilde
    case wideTilde
    case dot
    case ddot
}

public enum MathMatrixKind: String, Sendable, Hashable {
    case plain = "matrix"
    case paren = "pmatrix"
    case bracket = "bmatrix"
    case brace = "Bmatrix"
    case vbar = "vmatrix"
    case doubleVbar = "Vmatrix"
    case cases = "cases"
    case aligned = "aligned"
}

public indirect enum MathASTNode: Sendable, Hashable {
    case empty
    case sequence([MathASTNode])
    case variable(String)
    case number(String)
    case operatorToken(String)
    case functionName(String, supportsLimits: Bool)
    case largeOperator(String)
    case space(CGFloat)
    case styled(MathFontStyle, MathASTNode)
    case accent(MathAccentKind, MathASTNode)
    case fraction(numerator: MathASTNode, denominator: MathASTNode, hasRule: Bool)
    case radical(degree: MathASTNode?, radicand: MathASTNode)
    case scripts(base: MathASTNode, sup: MathASTNode?, sub: MathASTNode?)
    case delimited(left: String, right: String, body: MathASTNode)
    case matrix(kind: MathMatrixKind, rows: [[MathASTNode]])
}

// MARK: - LaTeX Symbol Tables

enum MathSymbolCatalog {
    static let greekAndSymbols: [String: String] = [
        // Lowercase Greek
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε",
        "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "varpi": "ϖ",
        "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ",
        "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        // Uppercase Greek
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
        "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        // Calculus, Logic & Set Theory
        "infty": "∞", "partial": "∂", "nabla": "∇", "hbar": "ℏ", "ell": "ℓ", "wp": "℘",
        "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ", "emptyset": "∅", "varnothing": "∅",
        "forall": "∀", "exists": "∃", "nexists": "∄", "neg": "¬", "lnot": "¬",
        "land": "∧", "wedge": "∧", "lor": "∨", "vee": "∨",
        "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "supset": "⊃",
        "subseteq": "⊆", "supseteq": "⊇", "nsubseteq": "⊈", "cup": "∪", "cap": "∩",
        "setminus": "∖", "triangle": "△", "angle": "∠", "perp": "⊥", "parallel": "∥",
        "degree": "°", "circ": "∘", "bullet": "•", "cdot": "·", "cdots": "⋯", "ldots": "…", "dots": "…",
        "vdots": "⋮", "ddots": "⋱", "ast": "∗", "star": "⋆", "dagger": "†", "ddagger": "‡",
        "therefore": "∴", "because": "∵", "top": "⊤", "bot": "⊥", "triangleq": "≜", "backslash": "\\", "nmid": "∤",
        // Binary & Relational Operators
        "pm": "±", "mp": "∓", "times": "×", "div": "÷", "oplus": "⊕", "ominus": "⊖",
        "otimes": "⊗", "odot": "⊙", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥",
        "lesssim": "≲", "gtrsim": "≳", "ll": "≪", "gg": "≫", "prec": "≺", "succ": "≻",
        "preceq": "≼", "succeq": "≽",
        "neq": "≠", "ne": "≠", "approx": "≈", "sim": "∼", "simeq": "≃", "cong": "≅",
        "equiv": "≡", "propto": "∝", "asymp": "≍", "doteq": "≐",
        "vdash": "⊢", "dashv": "⊣", "models": "⊨", "mid": "∣",
        // Arrows
        "to": "→", "rightarrow": "→", "leftarrow": "←", "leftrightarrow": "↔",
        "Rightarrow": "⇒", "Leftarrow": "⇐", "Leftrightarrow": "⇔", "iff": "⇔", "implies": "⟹", "impliedby": "⟸",
        "mapsto": "↦", "longmapsto": "⟼", "longrightarrow": "⟶", "longleftarrow": "⟵",
        "longleftrightarrow": "⟷", "Longleftrightarrow": "⟺",
        "uparrow": "↑", "downarrow": "↓", "updownarrow": "↕", "nearrow": "↗", "searrow": "↘",
        "hookrightarrow": "↪", "twoheadrightarrow": "↠"
    ]

    static let largeOperators: [String: String] = [
        "sum": "∑", "prod": "∏", "coprod": "∐",
        "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮",
        "bigcup": "⋃", "bigcap": "⋂", "bigoplus": "⨁", "bigotimes": "⨂",
        "bigsqcup": "⨆", "bigvee": "⋁", "bigwedge": "⋀"
    ]

    static let namedFunctions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc",
        "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh",
        "log", "ln", "lg", "exp", "det", "dim", "ker", "hom", "deg",
        "arg", "gcd", "Pr", "Var", "Cov", "KL", "softmax", "mod", "sgn", "tr", "rank", "diag", "span",
        "lim", "limsup", "liminf", "sup", "inf", "max", "min", "argmax", "argmin"
    ]

    static let limitFunctions: Set<String> = [
        "lim", "limsup", "liminf", "sup", "inf", "max", "min", "argmax", "argmin", "det", "Pr"
    ]

    static let relationalAndBinaryOps: Set<String> = [
        "+", "−", "-", "=", "<", ">", "±", "∓", "×", "÷", "·", "⊕", "⊖", "⊗",
        "≤", "≥", "≠", "≈", "∼", "≃", "≅", "≡", "∝", "≪", "≫",
        "∈", "∉", "∋", "⊂", "⊃", "⊆", "⊇", "∪", "∩", "∖",
        "→", "←", "↔", "⇒", "⇐", "⇔", "⟹", "↦", "⊢", "⊨"
    ]

    static func toBlackboard(_ s: String) -> String {
        let map: [Character: String] = [
            "A": "𝔸", "B": "𝔹", "C": "ℂ", "D": "𝔻", "E": "𝔼", "F": "𝔽", "G": "𝔾",
            "H": "ℍ", "I": "𝕀", "J": "𝕁", "K": "𝕂", "L": "𝕃", "M": "𝕄", "N": "ℕ",
            "O": "𝕆", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "S": "𝕊", "T": "𝕋", "U": "𝕌",
            "V": "𝕍", "W": "𝕎", "X": "𝕏", "Y": "𝕐", "Z": "ℤ", "1": "𝟙"
        ]
        return s.map { map[$0] ?? String($0) }.joined()
    }

    static func toCalligraphic(_ s: String) -> String {
        let map: [Character: String] = [
            "A": "𝒜", "B": "ℬ", "C": "𝒞", "D": "𝒟", "E": "ℰ", "F": "ℱ", "G": "𝒢",
            "H": "ℋ", "I": "ℐ", "J": "𝒥", "K": "𝒦", "L": "ℒ", "M": "ℳ", "N": "𝒩",
            "O": "𝒪", "P": "𝒫", "Q": "𝒬", "R": "ℛ", "S": "𝒮", "T": "𝒯", "U": "𝒰",
            "V": "𝒱", "W": "𝒲", "X": "𝒳", "Y": "𝒴", "Z": "𝒵"
        ]
        return s.map { map[$0] ?? String($0) }.joined()
    }
}

// MARK: - Recursive-Descent LaTeX Parser

struct MathParser {
    private static let maxRecursionDepth = 48
    private let chars: [Character]
    private var index: Int = 0
    private var recursionDepth: Int = 0

    init(_ input: String, recallMasked: Bool = false) {
        let preprocessed = NativeMathRenderer.preprocessClozeInLatex(input, recallMasked: recallMasked)
        var cleaned = preprocessed.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("$$") && cleaned.hasSuffix("$$") && cleaned.count >= 4 {
            cleaned = String(cleaned.dropFirst(2).dropLast(2))
        } else if cleaned.hasPrefix("$") && cleaned.hasSuffix("$") && cleaned.count >= 2 {
            cleaned = String(cleaned.dropFirst().dropLast())
        } else if cleaned.hasPrefix("\\[") && cleaned.hasSuffix("\\]") && cleaned.count >= 4 {
            cleaned = String(cleaned.dropFirst(2).dropLast(2))
        } else if cleaned.hasPrefix("\\(") && cleaned.hasSuffix("\\)") && cleaned.count >= 4 {
            cleaned = String(cleaned.dropFirst(2).dropLast(2))
        }
        self.chars = Array(cleaned)
    }

    mutating func parse() -> MathASTNode {
        let nodes = parseSequence(stoppingAt: [], stopOnRightCommand: false)
        return simplify(nodes)
    }

    private func simplify(_ nodes: [MathASTNode]) -> MathASTNode {
        if nodes.isEmpty { return .empty }
        if nodes.count == 1 { return nodes[0] }
        return .sequence(nodes)
    }

    private mutating func skipWhitespace() {
        while index < chars.count && chars[index].isWhitespace {
            index += 1
        }
    }

    private mutating func parseSequence(
        stoppingAt terminators: Set<Character>,
        stopOnRightCommand: Bool
    ) -> [MathASTNode] {
        guard recursionDepth <= Self.maxRecursionDepth else {
            while index < chars.count && !terminators.contains(chars[index]) {
                index += 1
            }
            return [.variable("…")]
        }
        recursionDepth += 1
        defer { recursionDepth -= 1 }

        var items: [MathASTNode] = []
        while index < chars.count {
            skipWhitespace()
            guard index < chars.count else { break }
            let ch = chars[index]
            if terminators.contains(ch) {
                break
            }
            if stopOnRightCommand && matchesUpcomingCommand("right") {
                break
            }
            if matchesUpcomingCommand("end") {
                break
            }
            if ch == "&" {
                break
            }
            if ch == "\\" && index + 1 < chars.count && chars[index + 1] == "\\" {
                break
            }
            if let atom = parseAtomWithScripts() {
                items.append(atom)
            } else {
                index += 1
            }
        }
        return items
    }

    private func matchesUpcomingCommand(_ cmd: String) -> Bool {
        guard index < chars.count, chars[index] == "\\" else { return false }
        let start = index + 1
        let cmdChars = Array(cmd)
        guard start + cmdChars.count <= chars.count else { return false }
        for i in 0..<cmdChars.count {
            if chars[start + i] != cmdChars[i] { return false }
        }
        let after = start + cmdChars.count
        if after < chars.count && chars[after].isLetter {
            return false
        }
        return true
    }

    private mutating func parseAtomWithScripts() -> MathASTNode? {
        guard recursionDepth <= Self.maxRecursionDepth else {
            if index < chars.count { index += 1 }
            return .variable("…")
        }
        recursionDepth += 1
        defer { recursionDepth -= 1 }

        guard let base = parsePrimaryAtom() else { return nil }
        var supNode: MathASTNode?
        var subNode: MathASTNode?

        while index < chars.count {
            skipWhitespace()
            guard index < chars.count else { break }
            if matchesUpcomingCommand("limits") || matchesUpcomingCommand("nolimits") {
                index += 1
                _ = readCommandName()
                continue
            }
            let c = chars[index]
            if c == "^" {
                index += 1
                supNode = parseRequiredArgument()
            } else if c == "_" {
                index += 1
                subNode = parseRequiredArgument()
            } else if c == "'" {
                var primes = ""
                while index < chars.count && chars[index] == "'" {
                    primes.append("′")
                    index += 1
                }
                let primeNode = MathASTNode.operatorToken(primes)
                if let existing = supNode {
                    supNode = .sequence([existing, primeNode])
                } else {
                    supNode = primeNode
                }
            } else {
                break
            }
        }

        if supNode != nil || subNode != nil {
            return .scripts(base: base, sup: supNode, sub: subNode)
        }
        return base
    }

    private mutating func parseRequiredArgument() -> MathASTNode {
        skipWhitespace()
        guard index < chars.count else { return .empty }
        guard recursionDepth <= Self.maxRecursionDepth else {
            if chars[index] == "{" {
                _ = parseRawBracedString()
            } else {
                index += 1
            }
            return .variable("…")
        }
        recursionDepth += 1
        defer { recursionDepth -= 1 }

        if chars[index] == "{" {
            index += 1
            let inner = parseSequence(stoppingAt: ["}"], stopOnRightCommand: false)
            if index < chars.count && chars[index] == "}" {
                index += 1
            }
            return simplify(inner)
        }
        return parsePrimaryAtom() ?? .empty
    }

    private mutating func parseOptionalBracketArgument() -> MathASTNode? {
        skipWhitespace()
        guard index < chars.count, chars[index] == "[" else { return nil }
        index += 1
        let inner = parseSequence(stoppingAt: ["]"], stopOnRightCommand: false)
        if index < chars.count && chars[index] == "]" {
            index += 1
        }
        return simplify(inner)
    }

    private mutating func parseRawBracedString() -> String {
        skipWhitespace()
        guard index < chars.count, chars[index] == "{" else { return "" }
        index += 1
        var result = ""
        var depth = 1
        while index < chars.count && depth > 0 {
            let c = chars[index]
            index += 1
            if c == "{" {
                depth += 1
                result.append(c)
            } else if c == "}" {
                depth -= 1
                if depth > 0 { result.append(c) }
            } else {
                result.append(c)
            }
        }
        return result
    }

    private mutating func parsePrimaryAtom() -> MathASTNode? {
        skipWhitespace()
        guard index < chars.count else { return nil }
        let ch = chars[index]

        if ch == "{" {
            index += 1
            let inner = parseSequence(stoppingAt: ["}"], stopOnRightCommand: false)
            if index < chars.count && chars[index] == "}" {
                index += 1
            }
            return simplify(inner)
        }

        if ch == "\\" {
            return parseCommand()
        }

        if ch.isNumber || (ch == "." && index + 1 < chars.count && chars[index + 1].isNumber) {
            var num = ""
            while index < chars.count && (chars[index].isNumber || chars[index] == ".") {
                num.append(chars[index])
                index += 1
            }
            return .number(num)
        }

        if ch.isLetter {
            index += 1
            return .variable(String(ch))
        }

        index += 1
        if ch == "-" {
            return .operatorToken("−")
        }
        if "+=<>/*,:;!?|()[]".contains(ch) {
            return .operatorToken(String(ch))
        }
        return .variable(String(ch))
    }

    private mutating func readCommandName() -> String {
        guard index < chars.count else { return "" }
        let first = chars[index]
        if !first.isLetter {
            index += 1
            return String(first)
        }
        var name = ""
        while index < chars.count && chars[index].isLetter {
            name.append(chars[index])
            index += 1
        }
        return name
    }

    private mutating func readDelimiterToken() -> String {
        skipWhitespace()
        guard index < chars.count else { return "." }
        if chars[index] == "\\" {
            index += 1
            let cmd = readCommandName()
            switch cmd {
            case "{", "lbrace": return "{"
            case "}", "rbrace": return "}"
            case "|", "Vert": return "‖"
            case "langle": return "⟨"
            case "rangle": return "⟩"
            case "lfloor": return "⌊"
            case "rfloor": return "⌋"
            case "lceil": return "⌈"
            case "rceil": return "⌉"
            default: return cmd
            }
        }
        let c = chars[index]
        index += 1
        return String(c)
    }

    private mutating func parseCommand() -> MathASTNode {
        index += 1
        guard index < chars.count else { return .empty }
        let cmd = readCommandName()

        switch cmd {
        case ",": return .space(0.17)
        case ":", ">": return .space(0.22)
        case ";": return .space(0.28)
        case "!": return .space(-0.12)
        case " ": return .space(0.32)
        case "quad": return .space(1.0)
        case "qquad": return .space(2.0)

        case "{", "lbrace": return .operatorToken("{")
        case "}", "rbrace": return .operatorToken("}")
        case "%", "$", "&", "#", "_": return .operatorToken(cmd)
        case "|", "Vert": return .operatorToken("‖")
        case "langle": return .operatorToken("⟨")
        case "rangle": return .operatorToken("⟩")
        case "lfloor": return .operatorToken("⌊")
        case "rfloor": return .operatorToken("⌋")
        case "lceil": return .operatorToken("⌈")
        case "rceil": return .operatorToken("⌉")

        case "frac", "dfrac", "tfrac", "cfrac":
            let num = parseRequiredArgument()
            let den = parseRequiredArgument()
            return .fraction(numerator: num, denominator: den, hasRule: true)
        case "binom", "dbinom", "tbinom":
            let num = parseRequiredArgument()
            let den = parseRequiredArgument()
            return .delimited(
                left: "(",
                right: ")",
                body: .fraction(numerator: num, denominator: den, hasRule: false)
            )

        case "sqrt":
            let deg = parseOptionalBracketArgument()
            let rad = parseRequiredArgument()
            return .radical(degree: deg, radicand: rad)

        case "left":
            let leftDelim = readDelimiterToken()
            let bodyNodes = parseSequence(stoppingAt: [], stopOnRightCommand: true)
            var rightDelim = "."
            skipWhitespace()
            if matchesUpcomingCommand("right") {
                index += 1
                _ = readCommandName()
                rightDelim = readDelimiterToken()
            }
            return .delimited(left: leftDelim, right: rightDelim, body: simplify(bodyNodes))

        case "begin":
            let envName = parseRawBracedString().trimmingCharacters(in: .whitespaces)
            return parseEnvironment(named: envName)

        case "displaystyle", "textstyle", "scriptstyle", "scriptscriptstyle", "limits", "nolimits", "relax":
            return .empty

        case "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr":
            let d = readDelimiterToken()
            return .operatorToken(d)

        case "overset", "stackrel":
            let topNode = parseRequiredArgument()
            let baseNode = parseRequiredArgument()
            return .scripts(base: baseNode, sup: topNode, sub: nil)

        case "underset":
            let botNode = parseRequiredArgument()
            let baseNode = parseRequiredArgument()
            return .scripts(base: baseNode, sup: nil, sub: botNode)

        case "operatorname":
            skipWhitespace()
            var hasStar = false
            if index < chars.count && chars[index] == "*" {
                hasStar = true
                index += 1
            }
            let raw = parseRawBracedString()
            return .functionName(raw, supportsLimits: hasStar)

        case "text", "textrm", "mbox":
            let raw = parseRawBracedString()
            return .styled(.roman, .variable(raw))
        case "mathrm":
            return .styled(.roman, parseRequiredArgument())
        case "mathbf", "boldsymbol", "bm":
            return .styled(.bold, parseRequiredArgument())
        case "mathbb":
            return .styled(.blackboard, parseRequiredArgument())
        case "mathcal", "mathscr":
            return .styled(.calligraphic, parseRequiredArgument())
        case "mathtt", "texttt":
            return .styled(.monospace, parseRequiredArgument())
        case "mathit":
            return .styled(.mathItalic, parseRequiredArgument())

        case "hat": return .accent(.hat, parseRequiredArgument())
        case "widehat": return .accent(.wideHat, parseRequiredArgument())
        case "bar": return .accent(.bar, parseRequiredArgument())
        case "overline": return .accent(.overline, parseRequiredArgument())
        case "underline": return .accent(.underline, parseRequiredArgument())
        case "vec", "overrightarrow": return .accent(.vec, parseRequiredArgument())
        case "tilde": return .accent(.tilde, parseRequiredArgument())
        case "widetilde": return .accent(.wideTilde, parseRequiredArgument())
        case "dot": return .accent(.dot, parseRequiredArgument())
        case "ddot": return .accent(.ddot, parseRequiredArgument())

        default:
            if let largeOp = MathSymbolCatalog.largeOperators[cmd] {
                return .largeOperator(largeOp)
            }
            if MathSymbolCatalog.namedFunctions.contains(cmd) {
                return .functionName(cmd, supportsLimits: MathSymbolCatalog.limitFunctions.contains(cmd))
            }
            if let sym = MathSymbolCatalog.greekAndSymbols[cmd] {
                if MathSymbolCatalog.relationalAndBinaryOps.contains(sym) {
                    return .operatorToken(sym)
                }
                return .variable(sym)
            }
            return .functionName(cmd, supportsLimits: false)
        }
    }

    private mutating func parseEnvironment(named envName: String) -> MathASTNode {
        let matrixKind: MathMatrixKind = MathMatrixKind(rawValue: envName) ?? {
            if envName.contains("align") || envName.contains("gather") { return .aligned }
            if envName.contains("case") { return .cases }
            return .plain
        }()

        var rows: [[MathASTNode]] = []
        var currentRow: [MathASTNode] = []

        while index < chars.count {
            let cellItems = parseSequence(stoppingAt: [], stopOnRightCommand: false)
            currentRow.append(simplify(cellItems))
            skipWhitespace()
            guard index < chars.count else { break }

            if matchesUpcomingCommand("end") {
                index += 1
                _ = readCommandName()
                _ = parseRawBracedString()
                break
            } else if chars[index] == "&" {
                index += 1
            } else if chars[index] == "\\" && index + 1 < chars.count && chars[index + 1] == "\\" {
                index += 2
                _ = parseOptionalBracketArgument()
                rows.append(currentRow)
                currentRow = []
            } else {
                index += 1
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        return .matrix(kind: matrixKind, rows: rows)
    }
}

// MARK: - Typographic Layout Box

struct MathLayoutBox {
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    let isLargeOpOrLimitBase: Bool
    let drawBlock: (CGContext, CGFloat, CGFloat) -> Void

    var totalHeight: CGFloat { ascent + descent }

    static let empty = MathLayoutBox(width: 0, ascent: 0, descent: 0, isLargeOpOrLimitBase: false) { _, _, _ in }
}

// MARK: - CoreGraphics + CoreText Math Layout Engine

enum MathLayoutEngine {
    struct RenderContext {
        var fontSize: CGFloat
        var color: CGColor
        var fontStyle: MathFontStyle
        var displayMode: Bool

        func scaled(_ factor: CGFloat, display: Bool = false) -> RenderContext {
            RenderContext(
                fontSize: max(8.5, fontSize * factor),
                color: color,
                fontStyle: fontStyle,
                displayMode: display
            )
        }

        func withStyle(_ style: MathFontStyle) -> RenderContext {
            RenderContext(fontSize: fontSize, color: color, fontStyle: style, displayMode: displayMode)
        }

        var axisHeight: CGFloat { fontSize * 0.27 }
        var ruleThickness: CGFloat { max(0.85, fontSize * 0.058) }
    }

    private static func makeCTFont(size: CGFloat, style: MathFontStyle, forText text: String) -> CTFont {
        let hasCJK = text.unicodeScalars.contains {
            ($0.value >= 0x2E80 && $0.value <= 0x9FFF) || ($0.value >= 0xFF00 && $0.value <= 0xFFEF)
        }
        if hasCJK {
            return CTFontCreateWithName("PingFangSC-Regular" as CFString, size, nil)
        }
        switch style {
        case .mathItalic:
            if text.count == 1, let scalar = text.unicodeScalars.first,
               (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122) {
                return CTFontCreateWithName("TimesNewRomanPS-ItalicMT" as CFString, size, nil)
            }
            return CTFontCreateWithName("TimesNewRomanPSMT" as CFString, size, nil)
        case .roman:
            return CTFontCreateWithName("TimesNewRomanPSMT" as CFString, size, nil)
        case .bold:
            return CTFontCreateWithName("TimesNewRomanPS-BoldMT" as CFString, size, nil)
        case .blackboard, .calligraphic:
            return CTFontCreateWithName("STIXTwoMath-Regular" as CFString, size, nil)
        case .monospace:
            return CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        }
    }

    static func textBox(_ rawText: String, style: MathFontStyle, ctx: RenderContext, isLargeOp: Bool = false) -> MathLayoutBox {
        guard !rawText.isEmpty else { return .empty }
        let transformed: String
        switch style {
        case .blackboard:
            transformed = MathSymbolCatalog.toBlackboard(rawText)
        case .calligraphic:
            transformed = MathSymbolCatalog.toCalligraphic(rawText)
        default:
            transformed = rawText
        }

        let effectiveSize = isLargeOp ? (ctx.displayMode ? ctx.fontSize * 1.48 : ctx.fontSize * 1.18) : ctx.fontSize
        let font = makeCTFont(size: effectiveSize, style: style, forText: transformed)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): ctx.color
        ]
        let attrStr = NSAttributedString(string: transformed, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let rawWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let italicPad: CGFloat = (style == .mathItalic && transformed.count == 1) ? effectiveSize * 0.06 : 0
        let width = max(1, rawWidth + italicPad)

        if isLargeOp {
            let total = ascent + descent
            let centeredAscent = total * 0.5 + ctx.axisHeight
            let centeredDescent = max(2, total - centeredAscent)
            let drawOffsetY = centeredAscent - ascent
            return MathLayoutBox(
                width: width + effectiveSize * 0.10,
                ascent: centeredAscent,
                descent: centeredDescent,
                isLargeOpOrLimitBase: true
            ) { cg, x, baselineY in
                cg.saveGState()
                cg.textMatrix = .identity
                cg.textPosition = CGPoint(x: x + effectiveSize * 0.05, y: baselineY + drawOffsetY)
                CTLineDraw(line, cg)
                cg.restoreGState()
            }
        }

        return MathLayoutBox(
            width: width,
            ascent: max(effectiveSize * 0.62, ascent),
            descent: max(effectiveSize * 0.16, descent),
            isLargeOpOrLimitBase: false
        ) { cg, x, baselineY in
            cg.saveGState()
            cg.textMatrix = .identity
            cg.textPosition = CGPoint(x: x, y: baselineY)
            CTLineDraw(line, cg)
            cg.restoreGState()
        }
    }

    static let maxLayoutDepth = 48

    static func layout(_ node: MathASTNode, ctx: RenderContext, depth: Int = 0) -> MathLayoutBox {
        guard depth <= maxLayoutDepth else {
            return textBox("…", style: .roman, ctx: ctx)
        }
        switch node {
        case .empty:
            return .empty

        case .variable(let s):
            return textBox(s, style: ctx.fontStyle, ctx: ctx)

        case .number(let n):
            let numStyle: MathFontStyle = (ctx.fontStyle == .bold) ? .bold : (ctx.fontStyle == .monospace ? .monospace : .roman)
            return textBox(n, style: numStyle, ctx: ctx)

        case .operatorToken(let op):
            let core = textBox(op, style: .roman, ctx: ctx)
            let isSpaced = MathSymbolCatalog.relationalAndBinaryOps.contains(op)
            let pad: CGFloat = isSpaced ? ctx.fontSize * 0.22 : ctx.fontSize * 0.04
            return MathLayoutBox(
                width: core.width + pad * 2,
                ascent: core.ascent,
                descent: core.descent,
                isLargeOpOrLimitBase: false
            ) { cg, x, y in
                core.drawBlock(cg, x + pad, y)
            }

        case .functionName(let name, let supportsLimits):
            let core = textBox(name, style: .roman, ctx: ctx)
            let rightPad = ctx.fontSize * 0.14
            return MathLayoutBox(
                width: core.width + rightPad,
                ascent: core.ascent,
                descent: core.descent,
                isLargeOpOrLimitBase: supportsLimits
            ) { cg, x, y in
                core.drawBlock(cg, x, y)
            }

        case .largeOperator(let sym):
            return textBox(sym, style: .roman, ctx: ctx, isLargeOp: true)

        case .space(let em):
            return MathLayoutBox(width: max(0, ctx.fontSize * em), ascent: 0, descent: 0, isLargeOpOrLimitBase: false) { _, _, _ in }

        case .styled(let style, let inner):
            return layout(inner, ctx: ctx.withStyle(style), depth: depth + 1)

        case .sequence(let items):
            var boxes: [MathLayoutBox] = []
            boxes.reserveCapacity(items.count)
            for item in items {
                boxes.append(layout(item, ctx: ctx, depth: depth + 1))
            }
            let totalWidth = boxes.reduce(0) { $0 + $1.width }
            let maxAscent = boxes.map { $0.ascent }.max() ?? 0
            let maxDescent = boxes.map { $0.descent }.max() ?? 0
            return MathLayoutBox(
                width: totalWidth,
                ascent: maxAscent,
                descent: maxDescent,
                isLargeOpOrLimitBase: false
            ) { cg, x, y in
                var cursorX = x
                for b in boxes {
                    b.drawBlock(cg, cursorX, y)
                    cursorX += b.width
                }
            }

        case .fraction(let numNode, let denNode, let hasRule):
            let childFactor: CGFloat = ctx.displayMode ? 0.88 : 0.76
            let subCtx = ctx.scaled(childFactor, display: false)
            let numBox = layout(numNode, ctx: subCtx, depth: depth + 1)
            let denBox = layout(denNode, ctx: subCtx, depth: depth + 1)
            let hPad = ctx.fontSize * 0.18
            let innerWidth = max(numBox.width, denBox.width) + hPad * 2
            let axis = ctx.axisHeight
            let gap = ctx.fontSize * 0.16
            let rule = ctx.ruleThickness

            let numBaselineOffset = axis + rule * 0.5 + gap + numBox.descent
            let denBaselineOffset = axis - rule * 0.5 - gap - denBox.ascent

            let totalAscent = numBaselineOffset + numBox.ascent
            let totalDescent = max(0, -denBaselineOffset + denBox.descent)
            let outerPad = ctx.fontSize * 0.10

            return MathLayoutBox(
                width: innerWidth + outerPad * 2,
                ascent: totalAscent,
                descent: totalDescent,
                isLargeOpOrLimitBase: false
            ) { cg, x, y in
                let startX = x + outerPad
                let numX = startX + (innerWidth - numBox.width) * 0.5
                let denX = startX + (innerWidth - denBox.width) * 0.5
                numBox.drawBlock(cg, numX, y + numBaselineOffset)
                denBox.drawBlock(cg, denX, y + denBaselineOffset)
                if hasRule {
                    cg.saveGState()
                    cg.setStrokeColor(ctx.color)
                    cg.setLineWidth(rule)
                    cg.move(to: CGPoint(x: startX, y: y + axis))
                    cg.addLine(to: CGPoint(x: startX + innerWidth, y: y + axis))
                    cg.strokePath()
                    cg.restoreGState()
                }
            }

        case .radical(let degNode, let radNode):
            let radBox = layout(radNode, ctx: ctx.scaled(0.96, display: false), depth: depth + 1)
            let rule = ctx.ruleThickness
            let topGap = ctx.fontSize * 0.14
            let hookWidth = max(ctx.fontSize * 0.56, (radBox.totalHeight + topGap) * 0.36)
            let rightPad = ctx.fontSize * 0.12

            var degBox: MathLayoutBox?
            var leftPrefixWidth: CGFloat = 0
            if let degNode {
                let dBox = layout(degNode, ctx: ctx.scaled(0.56, display: false), depth: depth + 1)
                degBox = dBox
                leftPrefixWidth = max(0, dBox.width - hookWidth * 0.45)
            }

            let totalAscent = radBox.ascent + topGap + rule * 2
            let totalDescent = radBox.descent + rule
            let totalWidth = leftPrefixWidth + hookWidth + radBox.width + rightPad

            return MathLayoutBox(
                width: totalWidth,
                ascent: totalAscent,
                descent: totalDescent,
                isLargeOpOrLimitBase: false
            ) { cg, x, y in
                let hookStartX = x + leftPrefixWidth
                let radStartX = hookStartX + hookWidth
                let topY = y + radBox.ascent + topGap + rule
                let bottomY = y - radBox.descent

                if let dBox = degBox {
                    let degX = x
                    let degY = bottomY + (topY - bottomY) * 0.56
                    dBox.drawBlock(cg, degX, degY)
                }

                radBox.drawBlock(cg, radStartX, y)

                cg.saveGState()
                cg.setStrokeColor(ctx.color)
                cg.setLineWidth(rule * 1.1)
                cg.setLineJoin(.round)
                cg.setLineCap(.round)

                let midHookY = bottomY + (topY - bottomY) * 0.42
                cg.move(to: CGPoint(x: hookStartX + hookWidth * 0.08, y: midHookY))
                cg.addLine(to: CGPoint(x: hookStartX + hookWidth * 0.24, y: midHookY + rule * 2.2))
                cg.addLine(to: CGPoint(x: hookStartX + hookWidth * 0.52, y: bottomY))
                cg.addLine(to: CGPoint(x: radStartX, y: topY))
                cg.addLine(to: CGPoint(x: radStartX + radBox.width + rightPad * 0.6, y: topY))
                cg.strokePath()
                cg.restoreGState()
            }

        case .scripts(let baseNode, let supNode, let subNode):
            let baseBox = layout(baseNode, ctx: ctx, depth: depth + 1)
            let scriptCtx = ctx.scaled(0.68, display: false)
            let supBox = supNode.map { layout($0, ctx: scriptCtx, depth: depth + 1) }
            let subBox = subNode.map { layout($0, ctx: scriptCtx, depth: depth + 1) }

            if ctx.displayMode && baseBox.isLargeOpOrLimitBase {
                var maxW = baseBox.width
                if let supBox { maxW = max(maxW, supBox.width) }
                if let subBox { maxW = max(maxW, subBox.width) }
                let gap = ctx.fontSize * 0.10
                let totalAscent = baseBox.ascent + (supBox.map { gap + $0.totalHeight } ?? 0)
                let totalDescent = baseBox.descent + (subBox.map { gap + $0.totalHeight } ?? 0)

                return MathLayoutBox(
                    width: maxW + ctx.fontSize * 0.08,
                    ascent: totalAscent,
                    descent: totalDescent,
                    isLargeOpOrLimitBase: false
                ) { cg, x, y in
                    let centerX = x + maxW * 0.5
                    baseBox.drawBlock(cg, centerX - baseBox.width * 0.5, y)
                    if let supBox {
                        let supBaseline = y + baseBox.ascent + gap + supBox.descent
                        supBox.drawBlock(cg, centerX - supBox.width * 0.5, supBaseline)
                    }
                    if let subBox {
                        let subBaseline = y - baseBox.descent - gap - subBox.ascent
                        subBox.drawBlock(cg, centerX - subBox.width * 0.5, subBaseline)
                    }
                }
            }

            let scriptGap = ctx.fontSize * 0.04
            var supShift = max(ctx.fontSize * 0.42, baseBox.ascent - scriptCtx.fontSize * 0.36)
            var subShift = max(ctx.fontSize * 0.22, baseBox.descent + scriptCtx.fontSize * 0.18)

            if let supBox, let subBox {
                let supBottom = supShift - supBox.descent
                let subTop = -subShift + subBox.ascent
                let minClearance = ctx.fontSize * 0.14
                if supBottom - subTop < minClearance {
                    let adjust = (minClearance - (supBottom - subTop)) * 0.5
                    supShift += adjust
                    subShift += adjust
                }
            }

            let rightW = max(supBox?.width ?? 0, subBox?.width ?? 0)
            let totalAscent = max(baseBox.ascent, supBox.map { supShift + $0.ascent } ?? 0)
            let totalDescent = max(baseBox.descent, subBox.map { subShift + $0.descent } ?? 0)

            return MathLayoutBox(
                width: baseBox.width + scriptGap + rightW + ctx.fontSize * 0.05,
                ascent: totalAscent,
                descent: totalDescent,
                isLargeOpOrLimitBase: false
            ) { cg, x, y in
                baseBox.drawBlock(cg, x, y)
                let scriptX = x + baseBox.width + scriptGap
                if let supBox {
                    supBox.drawBlock(cg, scriptX, y + supShift)
                }
                if let subBox {
                    subBox.drawBlock(cg, scriptX, y - subShift)
                }
            }

        case .accent(let kind, let baseNode):
            let baseBox = layout(baseNode, ctx: ctx, depth: depth + 1)
            let rule = ctx.ruleThickness
            let gap = ctx.fontSize * 0.11
            let extraTop: CGFloat = (kind == .underline) ? 0 : ctx.fontSize * 0.24
            let extraBottom: CGFloat = (kind == .underline) ? (gap + rule * 2) : 0

            return MathLayoutBox(
                width: baseBox.width,
                ascent: baseBox.ascent + extraTop,
                descent: baseBox.descent + extraBottom,
                isLargeOpOrLimitBase: false
            ) { cg, x, y in
                baseBox.drawBlock(cg, x, y)
                cg.saveGState()
                cg.setStrokeColor(ctx.color)
                cg.setFillColor(ctx.color)
                cg.setLineWidth(rule)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)

                let topY = y + baseBox.ascent + gap
                let midX = x + baseBox.width * 0.5
                let spanW = max(ctx.fontSize * 0.36, baseBox.width * 0.86)

                switch kind {
                case .bar, .overline:
                    let w = (kind == .overline) ? baseBox.width : spanW
                    let sx = midX - w * 0.5
                    cg.move(to: CGPoint(x: sx, y: topY))
                    cg.addLine(to: CGPoint(x: sx + w, y: topY))
                    cg.strokePath()
                case .underline:
                    let botY = y - baseBox.descent - gap
                    cg.move(to: CGPoint(x: x, y: botY))
                    cg.addLine(to: CGPoint(x: x + baseBox.width, y: botY))
                    cg.strokePath()
                case .hat, .wideHat:
                    let w = (kind == .wideHat) ? baseBox.width * 0.94 : min(baseBox.width * 0.85, ctx.fontSize * 0.55)
                    let h = ctx.fontSize * 0.16
                    cg.move(to: CGPoint(x: midX - w * 0.5, y: topY))
                    cg.addLine(to: CGPoint(x: midX, y: topY + h))
                    cg.addLine(to: CGPoint(x: midX + w * 0.5, y: topY))
                    cg.strokePath()
                case .vec:
                    let sx = midX - spanW * 0.5
                    let ex = midX + spanW * 0.5
                    let ay = topY + ctx.fontSize * 0.05
                    cg.move(to: CGPoint(x: sx, y: ay))
                    cg.addLine(to: CGPoint(x: ex, y: ay))
                    cg.move(to: CGPoint(x: ex - ctx.fontSize * 0.16, y: ay + ctx.fontSize * 0.10))
                    cg.addLine(to: CGPoint(x: ex, y: ay))
                    cg.addLine(to: CGPoint(x: ex - ctx.fontSize * 0.16, y: ay - ctx.fontSize * 0.10))
                    cg.strokePath()
                case .tilde, .wideTilde:
                    let w = (kind == .wideTilde) ? baseBox.width * 0.92 : min(baseBox.width * 0.85, ctx.fontSize * 0.56)
                    let sx = midX - w * 0.5
                    let h = ctx.fontSize * 0.10
                    let wy = topY + h * 0.6
                    cg.move(to: CGPoint(x: sx, y: wy))
                    cg.addCurve(
                        to: CGPoint(x: sx + w, y: wy),
                        control1: CGPoint(x: sx + w * 0.33, y: wy + h * 1.8),
                        control2: CGPoint(x: sx + w * 0.66, y: wy - h * 1.8)
                    )
                    cg.strokePath()
                case .dot:
                    let r = max(1.1, rule * 1.15)
                    cg.fillEllipse(in: CGRect(x: midX - r, y: topY, width: r * 2, height: r * 2))
                case .ddot:
                    let r = max(1.1, rule * 1.1)
                    let dx = ctx.fontSize * 0.13
                    cg.fillEllipse(in: CGRect(x: midX - dx - r, y: topY, width: r * 2, height: r * 2))
                    cg.fillEllipse(in: CGRect(x: midX + dx - r, y: topY, width: r * 2, height: r * 2))
                }
                cg.restoreGState()
            }

        case .delimited(let leftDelim, let rightDelim, let bodyNode):
            let bodyBox = layout(bodyNode, ctx: ctx, depth: depth + 1)
            return wrapWithDelimiters(bodyBox: bodyBox, left: leftDelim, right: rightDelim, ctx: ctx)

        case .matrix(let kind, let rows):
            let cellCtx = ctx.scaled(0.90, display: false)
            let colCount = rows.map { $0.count }.max() ?? 0
            guard !rows.isEmpty, colCount > 0 else { return .empty }

            var grid: [[MathLayoutBox]] = []
            var colWidths = Array(repeating: CGFloat(0), count: colCount)
            var rowAscents = Array(repeating: CGFloat(0), count: rows.count)
            var rowDescents = Array(repeating: CGFloat(0), count: rows.count)

            for (rIdx, row) in rows.enumerated() {
                var rBoxes: [MathLayoutBox] = []
                for cIdx in 0..<colCount {
                    let b = cIdx < row.count ? layout(row[cIdx], ctx: cellCtx, depth: depth + 1) : .empty
                    rBoxes.append(b)
                    colWidths[cIdx] = max(colWidths[cIdx], b.width)
                    rowAscents[rIdx] = max(rowAscents[rIdx], max(cellCtx.fontSize * 0.65, b.ascent))
                    rowDescents[rIdx] = max(rowDescents[rIdx], max(cellCtx.fontSize * 0.22, b.descent))
                }
                grid.append(rBoxes)
            }

            let colGap = (kind == .cases || kind == .aligned) ? ctx.fontSize * 0.55 : ctx.fontSize * 0.65
            let rowGap = ctx.fontSize * 0.28
            let innerW = colWidths.reduce(0, +) + CGFloat(max(0, colCount - 1)) * colGap
            let innerH = zip(rowAscents, rowDescents).reduce(CGFloat(0)) { $0 + $1.0 + $1.1 } + CGFloat(max(0, rows.count - 1)) * rowGap

            let axis = ctx.axisHeight
            let totalAscent = innerH * 0.5 + axis
            let totalDescent = max(2, innerH - totalAscent)

            let coreBox = MathLayoutBox(
                width: innerW,
                ascent: totalAscent,
                descent: totalDescent,
                isLargeOpOrLimitBase: false
            ) { cg, x, y in
                var currentTopY = y + totalAscent
                for rIdx in 0..<grid.count {
                    let rAsc = rowAscents[rIdx]
                    let rDesc = rowDescents[rIdx]
                    let rowBaselineY = currentTopY - rAsc
                    var colX = x
                    for cIdx in 0..<colCount {
                        let cell = grid[rIdx][cIdx]
                        let cellDrawX: CGFloat
                        if kind == .cases || (kind == .aligned && cIdx % 2 == 1) {
                            cellDrawX = colX
                        } else if kind == .aligned && cIdx % 2 == 0 {
                            cellDrawX = colX + colWidths[cIdx] - cell.width
                        } else {
                            cellDrawX = colX + (colWidths[cIdx] - cell.width) * 0.5
                        }
                        cell.drawBlock(cg, cellDrawX, rowBaselineY)
                        colX += colWidths[cIdx] + colGap
                    }
                    currentTopY -= (rAsc + rDesc + rowGap)
                }
            }

            switch kind {
            case .plain, .aligned:
                return coreBox
            case .paren:
                return wrapWithDelimiters(bodyBox: coreBox, left: "(", right: ")", ctx: ctx)
            case .bracket:
                return wrapWithDelimiters(bodyBox: coreBox, left: "[", right: "]", ctx: ctx)
            case .brace:
                return wrapWithDelimiters(bodyBox: coreBox, left: "{", right: "}", ctx: ctx)
            case .vbar:
                return wrapWithDelimiters(bodyBox: coreBox, left: "|", right: "|", ctx: ctx)
            case .doubleVbar:
                return wrapWithDelimiters(bodyBox: coreBox, left: "‖", right: "‖", ctx: ctx)
            case .cases:
                return wrapWithDelimiters(bodyBox: coreBox, left: "{", right: ".", ctx: ctx)
            }
        }
    }

    private static func wrapWithDelimiters(
        bodyBox: MathLayoutBox,
        left: String,
        right: String,
        ctx: RenderContext
    ) -> MathLayoutBox {
        let axis = ctx.axisHeight
        let halfSpan = max(
            ctx.fontSize * 0.52,
            max(bodyBox.ascent - axis, bodyBox.descent + axis) + ctx.fontSize * 0.10
        )
        let totalAscent = axis + halfSpan
        let totalDescent = max(2, halfSpan - axis)
        let leftW = (left == "." || left.isEmpty) ? 0 : max(ctx.fontSize * 0.34, halfSpan * 0.28)
        let rightW = (right == "." || right.isEmpty) ? 0 : max(ctx.fontSize * 0.34, halfSpan * 0.28)
        let innerPad = ctx.fontSize * 0.08

        return MathLayoutBox(
            width: leftW + innerPad * 2 + bodyBox.width + rightW,
            ascent: totalAscent,
            descent: totalDescent,
            isLargeOpOrLimitBase: false
        ) { cg, x, y in
            let topY = y + totalAscent
            let botY = y - totalDescent
            if leftW > 0 {
                drawScalableDelimiter(left, in: CGRect(x: x, y: botY, width: leftW, height: topY - botY), isLeft: true, ctx: ctx, cg: cg)
            }
            bodyBox.drawBlock(cg, x + leftW + innerPad, y)
            if rightW > 0 {
                let rx = x + leftW + innerPad * 2 + bodyBox.width
                drawScalableDelimiter(right, in: CGRect(x: rx, y: botY, width: rightW, height: topY - botY), isLeft: false, ctx: ctx, cg: cg)
            }
        }
    }

    private static func drawScalableDelimiter(
        _ token: String,
        in rect: CGRect,
        isLeft: Bool,
        ctx: RenderContext,
        cg: CGContext
    ) {
        cg.saveGState()
        cg.setStrokeColor(ctx.color)
        cg.setLineWidth(ctx.ruleThickness * 1.15)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)

        let minX = rect.minX + rect.width * 0.18
        let maxX = rect.maxX - rect.width * 0.18
        let midY = rect.midY

        switch token {
        case "(":
            cg.move(to: CGPoint(x: maxX, y: rect.maxY))
            cg.addQuadCurve(to: CGPoint(x: maxX, y: rect.minY), control: CGPoint(x: minX - rect.width * 0.22, y: midY))
            cg.strokePath()
        case ")":
            cg.move(to: CGPoint(x: minX, y: rect.maxY))
            cg.addQuadCurve(to: CGPoint(x: minX, y: rect.minY), control: CGPoint(x: maxX + rect.width * 0.22, y: midY))
            cg.strokePath()
        case "[":
            cg.move(to: CGPoint(x: maxX, y: rect.maxY))
            cg.addLine(to: CGPoint(x: minX, y: rect.maxY))
            cg.addLine(to: CGPoint(x: minX, y: rect.minY))
            cg.addLine(to: CGPoint(x: maxX, y: rect.minY))
            cg.strokePath()
        case "]":
            cg.move(to: CGPoint(x: minX, y: rect.maxY))
            cg.addLine(to: CGPoint(x: maxX, y: rect.maxY))
            cg.addLine(to: CGPoint(x: maxX, y: rect.minY))
            cg.addLine(to: CGPoint(x: minX, y: rect.minY))
            cg.strokePath()
        case "{":
            let tipX = minX
            let spineX = (minX + maxX) * 0.52
            let endX = maxX
            let r = min(rect.width * 0.35, rect.height * 0.10)
            cg.move(to: CGPoint(x: endX, y: rect.maxY))
            cg.addQuadCurve(to: CGPoint(x: spineX, y: rect.maxY - r), control: CGPoint(x: spineX, y: rect.maxY))
            cg.addLine(to: CGPoint(x: spineX, y: midY + r))
            cg.addQuadCurve(to: CGPoint(x: tipX, y: midY), control: CGPoint(x: spineX, y: midY))
            cg.addQuadCurve(to: CGPoint(x: spineX, y: midY - r), control: CGPoint(x: spineX, y: midY))
            cg.addLine(to: CGPoint(x: spineX, y: rect.minY + r))
            cg.addQuadCurve(to: CGPoint(x: endX, y: rect.minY), control: CGPoint(x: spineX, y: rect.minY))
            cg.strokePath()
        case "}":
            let tipX = maxX
            let spineX = (minX + maxX) * 0.48
            let startX = minX
            let r = min(rect.width * 0.35, rect.height * 0.10)
            cg.move(to: CGPoint(x: startX, y: rect.maxY))
            cg.addQuadCurve(to: CGPoint(x: spineX, y: rect.maxY - r), control: CGPoint(x: spineX, y: rect.maxY))
            cg.addLine(to: CGPoint(x: spineX, y: midY + r))
            cg.addQuadCurve(to: CGPoint(x: tipX, y: midY), control: CGPoint(x: spineX, y: midY))
            cg.addQuadCurve(to: CGPoint(x: spineX, y: midY - r), control: CGPoint(x: spineX, y: midY))
            cg.addLine(to: CGPoint(x: spineX, y: rect.minY + r))
            cg.addQuadCurve(to: CGPoint(x: startX, y: rect.minY), control: CGPoint(x: spineX, y: rect.minY))
            cg.strokePath()
        case "|":
            let cx = rect.midX
            cg.move(to: CGPoint(x: cx, y: rect.maxY))
            cg.addLine(to: CGPoint(x: cx, y: rect.minY))
            cg.strokePath()
        case "‖":
            let d = max(1.6, rect.width * 0.18)
            cg.move(to: CGPoint(x: rect.midX - d, y: rect.maxY))
            cg.addLine(to: CGPoint(x: rect.midX - d, y: rect.minY))
            cg.move(to: CGPoint(x: rect.midX + d, y: rect.maxY))
            cg.addLine(to: CGPoint(x: rect.midX + d, y: rect.minY))
            cg.strokePath()
        case "⟨":
            cg.move(to: CGPoint(x: maxX, y: rect.maxY))
            cg.addLine(to: CGPoint(x: minX, y: midY))
            cg.addLine(to: CGPoint(x: maxX, y: rect.minY))
            cg.strokePath()
        case "⟩":
            cg.move(to: CGPoint(x: minX, y: rect.maxY))
            cg.addLine(to: CGPoint(x: maxX, y: midY))
            cg.addLine(to: CGPoint(x: minX, y: rect.minY))
            cg.strokePath()
        default:
            let cx = isLeft ? minX : maxX
            cg.move(to: CGPoint(x: cx, y: rect.maxY))
            cg.addLine(to: CGPoint(x: cx, y: rect.minY))
            cg.strokePath()
        }

        cg.restoreGState()
    }
}

// MARK: - Immutable Raster Requests & Serial SwiftUI Rendering

struct NativeMathRenderRequest: Hashable, Sendable {
    let latex: String
    let fontSize: CGFloat
    let rgba: MarginRGBA
    let displayMode: Bool
    let scale: CGFloat
    let recallMasked: Bool

    init(
        latex: String,
        fontSize: CGFloat,
        rgba: MarginRGBA?,
        colorHex: String = MarginTokens.palette(for: .lightWhite).primaryText.hexString,
        displayMode: Bool,
        scale: CGFloat,
        recallMasked: Bool
    ) {
        self.latex = latex
        self.fontSize = NativeMathRenderer.normalizedFontSize(fontSize)
        self.rgba = NativeMathRenderer.normalizedColor(rgba, colorHex: colorHex)
        self.displayMode = displayMode
        self.scale = (scale.isFinite && scale > 0) ? min(4.0, max(1.0, scale)) : 2.0
        self.recallMasked = recallMasked
    }

    var cacheKey: NSString {
        let colorKey = "\(rgba.r),\(rgba.g),\(rgba.b),\(rgba.a)"
        return "\(fontSize)|\(scale)|\(displayMode ? 1 : 0)|\(recallMasked ? 1 : 0)|\(colorKey)|\(latex)" as NSString
    }

    func hasSameLayout(as other: NativeMathRenderRequest) -> Bool {
        latex == other.latex
            && fontSize == other.fontSize
            && displayMode == other.displayMode
            && recallMasked == other.recallMasked
    }
}

/// A CGContext snapshot is immutable after makeImage(). Only that immutable
/// CGImage and value metadata cross the actor boundary; no NSImage, CGContext,
/// mutable drawing state, or CoreText layout closure is sent to the view.
final class NativeMathRaster: @unchecked Sendable {
    let image: CGImage?
    let size: CGSize
    let accessibilityText: String

    init(image: CGImage?, size: CGSize, accessibilityText: String) {
        self.image = image
        self.size = size
        self.accessibilityText = accessibilityText
    }
}

/// Each operation has no suspension point while laying out or drawing. This
/// bounds interactive formula work to one raster at a time, off the main actor.
actor NativeMathRenderWorker {
    static let shared = NativeMathRenderWorker()

    func measuredSize(for request: NativeMathRenderRequest) -> CGSize? {
        guard !Task.isCancelled else { return nil }
        let size = autoreleasepool {
            NativeMathRenderer.measuredRasterSize(for: request)
        }
        guard !Task.isCancelled else { return nil }
        return size
    }

    func raster(for request: NativeMathRenderRequest) -> NativeMathRaster? {
        guard !Task.isCancelled else { return nil }
        let raster = autoreleasepool {
            NativeMathRenderer.renderRaster(for: request)
        }
        guard !Task.isCancelled else { return nil }
        return raster
    }
}

// MARK: - Public NativeMathRenderer API (Supports both static enum calls & .shared)

public final class NativeMathCacheInstance: @unchecked Sendable {
    fileprivate final class CachedASTEntry {
        let node: MathASTNode

        init(_ node: MathASTNode) {
            self.node = node
        }
    }

    fileprivate final class CachedLayoutEntry {
        let box: MathLayoutBox
        let rgba: MarginRGBA
        let size: CGSize
        let baselineFromBottom: CGFloat

        init(box: MathLayoutBox, rgba: MarginRGBA, fontSize: CGFloat) {
            self.box = box
            self.rgba = rgba
            let width = box.width.isFinite ? box.width : 16
            let height = box.totalHeight.isFinite ? box.totalHeight : fontSize
            self.size = CGSize(
                width: ceil(min(2048, max(8, width + 8))),
                height: ceil(min(2048, max(fontSize, height + 6)))
            )
            self.baselineFromBottom = 3 + (box.descent.isFinite ? max(0, box.descent) : 0)
        }
    }

    fileprivate static let imageCostLimit = 32 * 1024 * 1024
    fileprivate static let maximumCachedSourceBytes = 8 * 1024

    // NSCache synchronizes access; cached entries are immutable after publication.
    fileprivate let cache: NSCache<NSString, NativeMathRaster> = {
        let cache = NSCache<NSString, NativeMathRaster>()
        cache.countLimit = 512
        cache.totalCostLimit = NativeMathCacheInstance.imageCostLimit
        return cache
    }()
    fileprivate let astCache: NSCache<NSString, CachedASTEntry> = {
        let cache = NSCache<NSString, CachedASTEntry>()
        cache.countLimit = 256
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()
    fileprivate let layoutCache: NSCache<NSString, CachedLayoutEntry> = {
        let cache = NSCache<NSString, CachedLayoutEntry>()
        cache.countLimit = 128
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    public func renderImage(
        latex: String,
        fontSize: CGFloat = 15,
        rgba: MarginRGBA? = nil,
        colorHex: String = MarginTokens.palette(for: .lightWhite).primaryText.hexString,
        displayMode: Bool = true,
        scale: CGFloat = 2.0,
        recallMasked: Bool = false
    ) -> NSImage {
        NativeMathRenderer.renderImage(
            latex: latex,
            fontSize: fontSize,
            rgba: rgba,
            colorHex: colorHex,
            displayMode: displayMode,
            scale: scale,
            recallMasked: recallMasked
        )
    }

    public func clearCache() {
        cache.removeAllObjects()
        astCache.removeAllObjects()
        layoutCache.removeAllObjects()
    }
}

public enum NativeMathRenderer {
    public static let shared = NativeMathCacheInstance()

    /// Preserves balanced LaTeX groups when revealing or masking an entire cloze.
    public static func preprocessClozeInLatex(_ latex: String, recallMasked: Bool) -> String {
        let tokens = CardClozeMarkup.tokens(in: latex)
        guard !tokens.isEmpty else { return latex }
        let source = latex as NSString
        let output = NSMutableString()
        var cursor = 0
        for token in tokens {
            if token.range.location > cursor {
                output.append(source.substring(with: NSRange(
                    location: cursor,
                    length: token.range.location - cursor
                )))
            }
            if recallMasked {
                let hint = token.hint?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "{", with: "")
                    .replacingOccurrences(of: "}", with: "")
                    .replacingOccurrences(of: "\\", with: "")
                if let hint, !hint.isEmpty {
                    output.append("{\\text{[\(hint)]}}")
                } else {
                    output.append("{\\text{[...]}}")
                }
            } else {
                output.append("{\(token.answer)}")
            }
            cursor = NSMaxRange(token.range)
        }
        if cursor < source.length {
            output.append(source.substring(from: cursor))
        }
        return output as String
    }

    public static func parseAST(_ latex: String, recallMasked: Bool = false) -> MathASTNode {
        let key = "\(recallMasked ? 1 : 0)|\(latex)" as NSString
        if let cached = shared.astCache.object(forKey: key) {
            return cached.node
        }
        var parser = MathParser(latex, recallMasked: recallMasked)
        let node = parser.parse()
        let sourceBytes = latex.utf8.count
        if sourceBytes <= NativeMathCacheInstance.maximumCachedSourceBytes {
            shared.astCache.setObject(
                NativeMathCacheInstance.CachedASTEntry(node),
                forKey: key,
                cost: sourceBytes * 64 + 512
            )
        }
        return node
    }

    public static func measure(
        latex: String,
        fontSize: CGFloat = 15,
        displayMode: Bool = true,
        recallMasked: Bool = false
    ) -> (size: CGSize, baselineFromBottom: CGFloat) {
        let safeFontSize = normalizedFontSize(fontSize)
        let source = preprocessClozeInLatex(
            latex.trimmingCharacters(in: .whitespacesAndNewlines),
            recallMasked: recallMasked
        )
        guard !source.isEmpty else {
            return (CGSize(width: 4, height: safeFontSize), 3)
        }
        let layout = preparedLayout(
            latex: source,
            fontSize: safeFontSize,
            rgba: MarginTokens.palette(for: .lightWhite).primaryText,
            displayMode: displayMode,
            requiresMatchingColor: false
        )
        return (layout.size, layout.baselineFromBottom)
    }

    @discardableResult
    public static func draw(
        latex: String,
        in cgContext: CGContext,
        at origin: CGPoint,
        fontSize: CGFloat = 15,
        color: CGColor,
        displayMode: Bool = true,
        recallMasked: Bool = false
    ) -> CGSize {
        let safeFontSize = normalizedFontSize(fontSize)
        let ast = parseAST(latex, recallMasked: recallMasked)
        let ctx = MathLayoutEngine.RenderContext(
            fontSize: safeFontSize,
            color: color,
            fontStyle: .mathItalic,
            displayMode: displayMode
        )
        let box = MathLayoutEngine.layout(ast, ctx: ctx)
        let padX: CGFloat = 4
        let padY: CGFloat = 3
        box.drawBlock(cgContext, origin.x + padX, origin.y + padY + box.descent)
        return CGSize(width: ceil(box.width + padX * 2), height: ceil(box.totalHeight + padY * 2))
    }

    public static func renderImage(
        latex: String,
        fontSize: CGFloat = 15,
        color: NSColor,
        displayMode: Bool = true,
        scale: CGFloat = 2.0,
        recallMasked: Bool = false
    ) -> NSImage {
        let srgb = color.usingColorSpace(.sRGB)
            ?? MarginTokens.palette(for: .lightWhite).primaryText.nsColor
        let rgba = MarginRGBA(
            r: Double(srgb.redComponent),
            g: Double(srgb.greenComponent),
            b: Double(srgb.blueComponent),
            a: Double(srgb.alphaComponent)
        )
        return renderImage(
            latex: latex,
            fontSize: fontSize,
            rgba: rgba,
            displayMode: displayMode,
            scale: scale,
            recallMasked: recallMasked
        )
    }

    public static func renderImage(
        latex: String,
        fontSize: CGFloat = 15,
        rgba: MarginRGBA? = nil,
        colorHex: String = MarginTokens.palette(for: .lightWhite).primaryText.hexString,
        displayMode: Bool = true,
        scale: CGFloat = 2.0,
        recallMasked: Bool = false
    ) -> NSImage {
        let request = NativeMathRenderRequest(
            latex: latex,
            fontSize: fontSize,
            rgba: rgba,
            colorHex: colorHex,
            displayMode: displayMode,
            scale: scale,
            recallMasked: recallMasked
        )
        let raster = renderRaster(for: request)
        guard let image = raster.image else { return NSImage(size: raster.size) }
        // Exporters retain their synchronous API. AppKit wrappers stay on the
        // caller's executor and are never shared with the SwiftUI render actor.
        return NSImage(cgImage: image, size: raster.size)
    }

    /// A cache lookup only: safe in a View body, with no parsing or raster work.
    static func cachedRaster(for request: NativeMathRenderRequest) -> NativeMathRaster? {
        shared.cache.object(forKey: request.cacheKey)
    }

    static func measuredRasterSize(for request: NativeMathRenderRequest) -> CGSize {
        if let cached = cachedRaster(for: request) { return cached.size }
        let source = preprocessClozeInLatex(
            request.latex.trimmingCharacters(in: .whitespacesAndNewlines),
            recallMasked: request.recallMasked
        )
        guard !source.isEmpty else {
            return CGSize(width: 4, height: request.fontSize)
        }
        return preparedLayout(
            latex: source,
            fontSize: request.fontSize,
            rgba: request.rgba,
            displayMode: request.displayMode,
            requiresMatchingColor: true
        ).size
    }

    /// CoreGraphics/CoreText only. Live views call this from the serial worker;
    /// explicit offscreen capture and export may complete it synchronously.
    static func renderRaster(for request: NativeMathRenderRequest) -> NativeMathRaster {
        if let cached = cachedRaster(for: request) { return cached }
        let source = preprocessClozeInLatex(
            request.latex.trimmingCharacters(in: .whitespacesAndNewlines),
            recallMasked: request.recallMasked
        )
        guard !source.isEmpty else {
            return NativeMathRaster(
                image: nil,
                size: CGSize(width: 4, height: request.fontSize),
                accessibilityText: source
            )
        }
        let layout = preparedLayout(
            latex: source,
            fontSize: request.fontSize,
            rgba: request.rgba,
            displayMode: request.displayMode,
            requiresMatchingColor: true
        )
        let logicalWidth = layout.size.width
        let logicalHeight = layout.size.height
        let pixelWidth = min(4096, max(1, Int(ceil(logicalWidth * request.scale))))
        let pixelHeight = min(4096, max(1, Int(ceil(logicalHeight * request.scale))))
        let effectiveScaleX = CGFloat(pixelWidth) / max(1, logicalWidth)
        let effectiveScaleY = CGFloat(pixelHeight) / max(1, logicalHeight)

        guard let bitmap = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NativeMathRaster(image: nil, size: layout.size, accessibilityText: source)
        }

        bitmap.scaleBy(x: effectiveScaleX, y: effectiveScaleY)
        bitmap.setAllowsAntialiasing(true)
        bitmap.setShouldAntialias(true)
        bitmap.setAllowsFontSmoothing(true)
        bitmap.setShouldSmoothFonts(false)
        layout.box.drawBlock(bitmap, 4, layout.baselineFromBottom)

        guard let cgImage = bitmap.makeImage() else {
            return NativeMathRaster(image: nil, size: layout.size, accessibilityText: source)
        }
        let raster = NativeMathRaster(image: cgImage, size: layout.size, accessibilityText: source)
        let cost = cgImage.bytesPerRow * cgImage.height
        if cost <= NativeMathCacheInstance.imageCostLimit,
           request.latex.utf8.count <= NativeMathCacheInstance.maximumCachedSourceBytes {
            shared.cache.setObject(raster, forKey: request.cacheKey, cost: cost)
        }
        return raster
    }

    fileprivate static func normalizedFontSize(_ value: CGFloat) -> CGFloat {
        (value.isFinite && value > 0) ? min(144, max(6, value)) : 15
    }

    private static func preparedLayout(
        latex: String,
        fontSize: CGFloat,
        rgba: MarginRGBA,
        displayMode: Bool,
        requiresMatchingColor: Bool
    ) -> NativeMathCacheInstance.CachedLayoutEntry {
        let key = "\(fontSize)|\(displayMode ? 1 : 0)|\(latex)" as NSString
        if let cached = shared.layoutCache.object(forKey: key),
           !requiresMatchingColor || cached.rgba == rgba {
            return cached
        }
        let context = MathLayoutEngine.RenderContext(
            fontSize: fontSize,
            color: rgba.cgColor,
            fontStyle: .mathItalic,
            displayMode: displayMode
        )
        let box = MathLayoutEngine.layout(parseAST(latex), ctx: context)
        let layout = NativeMathCacheInstance.CachedLayoutEntry(
            box: box,
            rgba: rgba,
            fontSize: fontSize
        )
        let sourceBytes = latex.utf8.count
        if sourceBytes <= NativeMathCacheInstance.maximumCachedSourceBytes {
            // Approximate retained CoreText/closure cost; bitmap cost is measured above.
            shared.layoutCache.setObject(layout, forKey: key, cost: sourceBytes * 192 + 1024)
        }
        return layout
    }

    fileprivate static func normalizedColor(_ rgba: MarginRGBA?, colorHex: String) -> MarginRGBA {
        let fallback = MarginTokens.palette(for: .lightWhite).primaryText
        let source: MarginRGBA
        if let rgba {
            source = rgba
        } else {
            var clean = colorHex.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.hasPrefix("#") { clean.removeFirst() }
            if clean.count == 6, let value = UInt32(clean, radix: 16) {
                source = MarginRGBA(hex: value)
            } else {
                source = fallback
            }
        }
        func component(_ value: Double, fallback: Double) -> Double {
            value.isFinite ? min(1, max(0, value)) : fallback
        }
        return MarginRGBA(
            r: component(source.r, fallback: fallback.r),
            g: component(source.g, fallback: fallback.g),
            b: component(source.b, fallback: fallback.b),
            a: component(source.a, fallback: fallback.a)
        )
    }
}
