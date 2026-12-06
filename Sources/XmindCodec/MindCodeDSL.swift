import Foundation
import XmindCore

// MARK: - Public Types

public enum MindCodeLanguage: String, CaseIterable, Sendable {
    case markdown
    case mermaid

    public var displayLabel: String {
        switch self {
        case .markdown: "Markdown"
        case .mermaid: "Mermaid"
        }
    }

    public var fileExtension: String {
        switch self {
        case .markdown: "md"
        case .mermaid: "mmd"
        }
    }
}

public struct MindCodeDiagnostic: Equatable, Sendable {
    public let line: Int
    public let message: String
    public let isError: Bool

    public init(line: Int, message: String, isError: Bool = false) {
        self.line = line
        self.message = message
        self.isError = isError
    }
}

public struct MindCodeExample: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let markdown: String
    public let mermaid: String

    public init(id: String, title: String, markdown: String, mermaid: String) {
        self.id = id
        self.title = title
        self.markdown = markdown
        self.mermaid = mermaid
    }
}

public struct MindCodeParseResult: Sendable {
    public let sheet: Sheet
    public let sheets: [Sheet]
    public let topicCount: Int
    public let language: MindCodeLanguage
    public let diagnostics: [MindCodeDiagnostic]
    public let hasExplicitTheme: Bool
    public let hasExplicitSkeleton: Bool
    public let hasExplicitRainbow: Bool
    public let hasExplicitTapered: Bool
    public let hasExplicitCompact: Bool
    public let hasExplicitNumbering: Bool

    public init(
        sheet: Sheet,
        sheets: [Sheet],
        topicCount: Int,
        language: MindCodeLanguage,
        diagnostics: [MindCodeDiagnostic],
        hasExplicitTheme: Bool,
        hasExplicitSkeleton: Bool,
        hasExplicitRainbow: Bool,
        hasExplicitTapered: Bool,
        hasExplicitCompact: Bool,
        hasExplicitNumbering: Bool
    ) {
        self.sheet = sheet
        self.sheets = sheets
        self.topicCount = topicCount
        self.language = language
        self.diagnostics = diagnostics
        self.hasExplicitTheme = hasExplicitTheme
        self.hasExplicitSkeleton = hasExplicitSkeleton
        self.hasExplicitRainbow = hasExplicitRainbow
        self.hasExplicitTapered = hasExplicitTapered
        self.hasExplicitCompact = hasExplicitCompact
        self.hasExplicitNumbering = hasExplicitNumbering
    }
}

// MARK: - MindCodeDSL Engine

public enum MindCodeDSL {

    // MARK: Built-in Starter Examples

    public static let examples: [MindCodeExample] = [
        MindCodeExample(
            id: "product-roadmap",
            title: "Product Roadmap",
            markdown: """
            ---
            theme: snowbrush
            skeleton: mindmap
            rainbow: true
            tapered: true
            ---
            # Q4 Product Roadmap
            > Core initiatives for the v2.0 desktop release.

            ## Core Engine
            - [x] [Live Code DSL](https://docs.example.com/dsl) [P1] (core, launch) due:2026-11-10 @Alice
              > Bi-directional Markdown and Mermaid sync with stable UUIDs.
            - [ ] Incremental Layout Cache [P2] (perf) due:2026-11-24 @Bob
              - Subtree dirty tracking
              - Viewport culling

            ## User Experience
            > [!TIP] Keep primary toolbar uncluttered for first-time users.
            - [x] Dark Mode Polish (design)
            - [ ] Smart Canvas Paste (ux)
              - Markdown outline detection
              - Mermaid mindmap import

            ## Go-To-Market
            - [ ] Interactive Demo Gallery (marketing)
            - [ ] Release Notes & Benchmarks [P3] (docs)
            """,
            mermaid: """
            %% theme: snowbrush
            %% skeleton: mindmap
            %% rainbow: true
            mindmap
              root((Q4 Product Roadmap))
                Core Engine
                  [Live Code DSL]
                  [Incremental Layout Cache]
                    Subtree dirty tracking
                    Viewport culling
                User Experience
                  (Dark Mode Polish)
                  (Smart Canvas Paste)
                    Markdown outline detection
                    Mermaid mindmap import
                Go-To-Market
                  (Interactive Demo Gallery)
                  (Release Notes & Benchmarks)
            """
        ),
        MindCodeExample(
            id: "system-architecture",
            title: "System Architecture",
            markdown: """
            ---
            theme: ocean
            skeleton: logic
            rainbow: true
            ---
            # Distributed Sync Architecture
            > High-throughput event pipeline with deterministic conflict resolution.

            ## Edge Ingestion
            - API Gateway (edge, tls)
              - Rate limiter
              - JWT verification
            - WebSocket Hub (realtime)
              $$
              T_{p99} = T_{net} + T_{queue} + T_{exec}
              $$

            ## Core Services
            - Document CRDT Engine (core, rust)
              > Merges concurrent topic mutations in O(k log n).
            - Search Indexer (async)
              - Full-text tokenizer
              - Incremental inverted index

            ## Storage Layer
            - Primary Postgres Cluster (durability)
            - Object Store Snapshots (s3, backup)
            """,
            mermaid: """
            %% theme: ocean
            %% skeleton: logic
            mindmap
              root((Distributed Sync Architecture))
                Edge Ingestion
                  [API Gateway]
                    Rate limiter
                    JWT verification
                  [WebSocket Hub]
                Core Services
                  {{Document CRDT Engine}}
                  [Search Indexer]
                    Full-text tokenizer
                    Incremental inverted index
                Storage Layer
                  ((Primary Postgres Cluster))
                  ((Object Store Snapshots))
            """
        ),
        MindCodeExample(
            id: "study-notes",
            title: "Study Notes",
            markdown: """
            ---
            theme: academic
            skeleton: mindmap
            rainbow: true
            ---
            # Machine Learning Foundations

            ## Optimization
            - Gradient Descent [P1] (core)
              $$
              \\theta_{t+1} = \\theta_t - \\eta \\nabla L(\\theta_t)
              $$
              > Choose learning rate carefully to avoid divergence.
            - Adam Optimizer [P2] (adaptive)
              - First moment estimate
              - Second moment bias correction

            ## Information Theory
            - Cross-Entropy Loss [P1] (classification)
              $$
              H(p, q) = -\\sum_x p(x) \\log q(x)
              $$
            - KL Divergence (regularization)

            ## Generalization
            - Bias-Variance Tradeoff [P2]
            - Regularization Techniques
              - L2 Weight Decay
              - Dropout & Early Stopping
            """,
            mermaid: """
            %% theme: academic
            %% skeleton: mindmap
            mindmap
              root((Machine Learning Foundations))
                Optimization
                  (Gradient Descent)
                  (Adam Optimizer)
                    First moment estimate
                    Second moment bias correction
                Information Theory
                  (Cross-Entropy Loss)
                  (KL Divergence)
                Generalization
                  (Bias-Variance Tradeoff)
                  (Regularization Techniques)
                    L2 Weight Decay
                    Dropout & Early Stopping
            """
        ),
        MindCodeExample(
            id: "org-chart",
            title: "Org Chart",
            markdown: """
            ---
            theme: aurora
            skeleton: org
            rainbow: true
            tapered: false
            ---
            # Engineering Organization

            ## Platform Engineering
            - Core Infrastructure (@Maya)
              - Cloud Runtime
              - Observability
            - Developer Experience (@Liam)

            ## Product Engineering
            - Desktop App (@Chloe)
              - Canvas Renderer
              - Inspector & Themes
            - Sync & Storage (@Noah)

            ## Design & Research
            - Design Systems (@Zoe)
            - User Research (@Ethan)
            """,
            mermaid: """
            %% theme: aurora
            %% skeleton: org
            %% tapered: false
            mindmap
              root[Engineering Organization]
                Platform Engineering
                  [Core Infrastructure]
                    Cloud Runtime
                    Observability
                  [Developer Experience]
                Product Engineering
                  [Desktop App]
                    Canvas Renderer
                    Inspector & Themes
                  [Sync & Storage]
                Design & Research
                  [Design Systems]
                  [User Research]
            """
        ),
        MindCodeExample(
            id: "fishbone-analysis",
            title: "Fishbone Analysis",
            markdown: """
            ---
            theme: sunset
            skeleton: fishbone
            rainbow: true
            ---
            # Checkout Latency Spike

            ## Application
            - Unbounded JSON serialization [P1]
            - Synchronous webhook calls

            ## Database
            - Missing composite index [P1]
            - Connection pool exhaustion

            ## Infrastructure
            - Cross-region DNS lookup
            - Cold container autoscaling

            ## Third-Party APIs
            - Payment gateway timeout retries
            - Fraud scoring p99 spike
            """,
            mermaid: """
            %% theme: sunset
            %% skeleton: fishbone
            mindmap
              root((Checkout Latency Spike))
                Application
                  Unbounded JSON serialization
                  Synchronous webhook calls
                Database
                  Missing composite index
                  Connection pool exhaustion
                Infrastructure
                  Cross-region DNS lookup
                  Cold container autoscaling
                Third-Party APIs
                  Payment gateway timeout retries
                  Fraud scoring p99 spike
            """
        ),
        MindCodeExample(
            id: "project-timeline",
            title: "Project Timeline",
            markdown: """
            ---
            theme: forest
            skeleton: timeline
            rainbow: true
            tapered: false
            ---
            # v2.0 Launch Schedule

            ## Phase 1 · Discovery
            - [x] User interviews due:2026-10-05
            - [x] Architecture RFC due:2026-10-12

            ## Phase 2 · Implementation
            - [x] Core parser & codec due:2026-10-28
            - [ ] Split-pane live editor due:2026-11-10

            ## Phase 3 · Beta & QA
            - [ ] Internal dogfooding due:2026-11-20
            - [ ] Performance regression sweep due:2026-11-28

            ## Phase 4 · General Availability
            - [ ] Production release due:2026-12-05
            - [ ] Post-launch telemetry review due:2026-12-12
            """,
            mermaid: """
            %% theme: forest
            %% skeleton: timeline
            %% tapered: false
            mindmap
              root((v2.0 Launch Schedule))
                Phase 1 · Discovery
                  User interviews
                  Architecture RFC
                Phase 2 · Implementation
                  Core parser & codec
                  Split-pane live editor
                Phase 3 · Beta & QA
                  Internal dogfooding
                  Performance regression sweep
                Phase 4 · General Availability
                  Production release
                  Post-launch telemetry review
            """
        )
    ]

    // MARK: Language Detection

    public static func detectLanguage(_ source: String) -> MindCodeLanguage {
        let normalized = normalizeNewlines(source)
        let lines = normalized.components(separatedBy: "\n")
        var inMermaidFence = false
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                if lang == "mermaid" {
                    inMermaidFence = true
                    continue
                }
                if inMermaidFence {
                    break
                }
                continue
            }
            if trimmed.hasPrefix("%%") { continue }
            let lower = trimmed.lowercased()
            if isMermaidMindmapHeader(lower) {
                return .mermaid
            }
            // First substantive non-comment line is not `mindmap`
            return inMermaidFence ? .mermaid : .markdown
        }
        return inMermaidFence ? .mermaid : .markdown
    }

    private static func isMermaidMindmapHeader(_ lowerTrimmed: String) -> Bool {
        if lowerTrimmed == "mindmap" { return true }
        if lowerTrimmed.hasPrefix("mindmap") {
            let after = lowerTrimmed.dropFirst("mindmap".count)
            guard let first = after.first, first == " " || first == "\t" else { return false }
            let rest = after.trimmingCharacters(in: .whitespaces)
            return rest.isEmpty || rest.hasPrefix("%%")
        }
        return false
    }

    // MARK: Alias Resolution

    public static func resolveTheme(_ raw: String) -> ThemePalette? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if let direct = ThemePalette.named(cleaned) { return direct }
        let collapsed = cleaned.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: "")
        return ThemePalette.all.first {
            $0.id.lowercased() == collapsed ||
            $0.name.lowercased().replacingOccurrences(of: " ", with: "") == collapsed
        }
    }

    public static func resolveSkeleton(_ raw: String) -> Skeleton? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return nil }
        if let exact = Skeleton.allCases.first(where: { $0.rawValue.lowercased() == cleaned }) {
            return exact
        }
        let normalized = cleaned
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: " ", with: "-")
        switch normalized {
        case "mindmap", "mind-map", "mind": return .mindmap
        case "clockwise", "cw": return .clockwise
        case "counterclockwise", "counter-clockwise", "ccw": return .counterclockwise
        case "left", "mindmap-left": return .left
        case "right", "mindmap-right": return .right
        case "logic", "logic-right", "logic-chart": return .logic
        case "logic-left", "logicleft": return .logicLeft
        case "brace", "bracket", "brace-right", "bracket-right", "brace-map": return .bracket
        case "brace-left", "bracket-left", "bracketleft": return .bracketLeft
        case "org", "org-down", "org-chart", "organization": return .organization
        case "org-up", "organization-up", "organizationup": return .organizationUp
        case "tree", "tree-right", "tree-chart": return .tree
        case "tree-left", "treeleft": return .treeLeft
        case "timeline", "timeline-h", "timeline-horizontal", "timelinehorizontal": return .timelineHorizontal
        case "timeline-up", "timeline-horizontal-up", "timelinehorizontalup": return .timelineHorizontalUp
        case "timeline-down", "timeline-horizontal-down", "timelinehorizontaldown": return .timelineHorizontalDown
        case "timeline-v", "timeline-vertical", "timelinevertical": return .timelineVertical
        case "fishbone", "fishbone-right", "fishboneright": return .fishboneRight
        case "fishbone-left", "fishboneleft": return .fishboneLeft
        case "treetable", "tree-table", "treetable-h", "tree-table-horizontal": return .treeTable
        case "treetable-v", "tree-table-v", "tree-table-vertical", "treetablevertical": return .treeTableVertical
        case "matrix", "matrix-rows": return .matrix
        case "matrix-cols", "matrix-columns", "matrixcolumn": return .matrixColumn
        default: return nil
        }
    }

    public static func skeletonAlias(for skeleton: Skeleton) -> String {
        switch skeleton {
        case .mindmap: "mindmap"
        case .clockwise: "clockwise"
        case .counterclockwise: "counterclockwise"
        case .left: "left"
        case .right: "right"
        case .logic: "logic"
        case .logicLeft: "logic-left"
        case .bracket: "brace"
        case .bracketLeft: "brace-left"
        case .organization: "org"
        case .organizationUp: "org-up"
        case .tree: "tree"
        case .treeLeft: "tree-left"
        case .timelineHorizontal: "timeline"
        case .timelineHorizontalUp: "timeline-up"
        case .timelineHorizontalDown: "timeline-down"
        case .timelineVertical: "timeline-v"
        case .fishboneRight: "fishbone"
        case .fishboneLeft: "fishbone-left"
        case .treeTable: "treetable"
        case .treeTableVertical: "treetable-v"
        case .matrix: "matrix"
        case .matrixColumn: "matrix-cols"
        }
    }

    // MARK: Primary Parse Entry Point

    public static func parse(
        _ source: String,
        language: MindCodeLanguage? = nil,
        baseSheet: Sheet? = nil
    ) -> MindCodeParseResult {
        let resolvedLanguage = language ?? detectLanguage(source)
        switch resolvedLanguage {
        case .markdown:
            return parseMarkdown(source, baseSheet: baseSheet)
        case .mermaid:
            return parseMermaid(source, baseSheet: baseSheet)
        }
    }

    // MARK: Smart Paste Subtree Helper

    /// Detects whether clipboard/pasted text is structured Markdown (headings, bullets,
    /// or indented outline) or a Mermaid `mindmap` block, and returns the parsed top-level
    /// `Topic` subtree(s). Returns `nil` for ordinary plain text so normal paste is untouched.
    public static func parseSubtrees(_ source: String) -> [Topic]? {
        let normalized = normalizeNewlines(source)
        let trimmedAll = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAll.isEmpty else { return nil }

        if detectLanguage(normalized) == .mermaid {
            let parsed = parseMermaid(normalized, baseSheet: nil)
            return [parsed.sheet.root]
        }

        let lines = normalized.components(separatedBy: "\n")
        var hasHeading = false
        var hasListItem = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if isATXHeading(trimmed) != nil {
                hasHeading = true
            } else if stripMarkdownListPrefix(trimmed) != nil {
                hasListItem = true
            }
        }

        guard hasHeading || hasListItem else {
            return nil
        }

        // Parse body directly to preserve multiple top-level sibling bullets without
        // wrapping them in a synthetic "Central Topic" root.
        let body = stripFrontmatterIfPresent(lines)
        let roots = parseMarkdownRoots(body.lines, lineOffset: body.lineOffset).roots
        return roots.isEmpty ? nil : roots
    }

    // MARK: Serialization

    public static func serialize(
        _ sheet: Sheet,
        language: MindCodeLanguage,
        includeFrontmatter: Bool = true
    ) -> String {
        switch language {
        case .markdown:
            return serializeMarkdownSheet(sheet, includeFrontmatter: includeFrontmatter)
        case .mermaid:
            return serializeMermaidSheet(sheet, includeFrontmatter: includeFrontmatter)
        }
    }

    public static func serialize(
        _ workbook: Workbook,
        language: MindCodeLanguage,
        includeFrontmatter: Bool = true
    ) -> String {
        let sheets = workbook.sheets.isEmpty ? [Sheet()] : workbook.sheets
        switch language {
        case .markdown:
            var parts: [String] = []
            for (idx, sheet) in sheets.enumerated() {
                parts.append(serializeMarkdownSheet(sheet, includeFrontmatter: includeFrontmatter && idx == 0))
            }
            return parts.joined(separator: "\n---\n\n")
        case .mermaid:
            // Mermaid mindmap is single-diagram; serialize active/first sheet cleanly.
            return serializeMermaidSheet(sheets[0], includeFrontmatter: includeFrontmatter)
        }
    }

    public static func serializeBranch(_ topic: Topic, language: MindCodeLanguage) -> String {
        let sheet = Sheet(title: topic.title, root: topic)
        return serialize(sheet, language: language, includeFrontmatter: false)
    }

    // MARK: - Internal Directives Struct

    private struct ParsedDirectives {
        var title: String?
        var theme: String?
        var skeleton: Skeleton?
        var rainbow: Bool?
        var tapered: Bool?
        var compact: Bool?
        var numberingEnabled: Bool?
        var numberingStyle: String?

        var hasExplicitTheme: Bool { theme != nil }
        var hasExplicitSkeleton: Bool { skeleton != nil }
        var hasExplicitRainbow: Bool { rainbow != nil }
        var hasExplicitTapered: Bool { tapered != nil }
        var hasExplicitCompact: Bool { compact != nil }
        var hasExplicitNumbering: Bool { numberingEnabled != nil }

        mutating func applyDirective(key rawKey: String, value rawValue: String, line: Int, diagnostics: inout [MindCodeDiagnostic]) {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = unquote(rawValue.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !key.isEmpty else { return }

            switch key {
            case "title":
                if !value.isEmpty { title = value }
            case "theme":
                if let palette = MindCodeDSL.resolveTheme(value) {
                    theme = palette.id
                } else if !value.isEmpty {
                    diagnostics.append(MindCodeDiagnostic(
                        line: line,
                        message: "Unknown theme '\(value)'. Keeping current theme.",
                        isError: false
                    ))
                }
            case "skeleton", "structure":
                if let sk = MindCodeDSL.resolveSkeleton(value) {
                    skeleton = sk
                } else if !value.isEmpty {
                    diagnostics.append(MindCodeDiagnostic(
                        line: line,
                        message: "Unknown skeleton '\(value)'. Keeping current structure.",
                        isError: false
                    ))
                }
            case "rainbow":
                if let b = parseBool(value) {
                    rainbow = b
                } else if !value.isEmpty {
                    diagnostics.append(MindCodeDiagnostic(line: line, message: "Expected true/false for 'rainbow', got '\(value)'.", isError: false))
                }
            case "tapered":
                if let b = parseBool(value) {
                    tapered = b
                } else if !value.isEmpty {
                    diagnostics.append(MindCodeDiagnostic(line: line, message: "Expected true/false for 'tapered', got '\(value)'.", isError: false))
                }
            case "compact":
                if let b = parseBool(value) {
                    compact = b
                } else if !value.isEmpty {
                    diagnostics.append(MindCodeDiagnostic(line: line, message: "Expected true/false for 'compact', got '\(value)'.", isError: false))
                }
            case "numbering":
                switch value.lowercased() {
                case "decimal", "1.1", "1", "numbers", "true", "yes", "on":
                    numberingEnabled = true
                    numberingStyle = "1.1"
                case "alpha", "a.a", "letters":
                    numberingEnabled = true
                    numberingStyle = "A.a"
                case "roman", "i.i":
                    numberingEnabled = true
                    numberingStyle = "I.i"
                case "none", "off", "false", "no":
                    numberingEnabled = false
                    numberingStyle = nil
                case "":
                    break
                default:
                    diagnostics.append(MindCodeDiagnostic(
                        line: line,
                        message: "Unknown numbering style '\(value)'. Expected decimal, alpha, roman, or none.",
                        isError: false
                    ))
                }
            default:
                break
            }
        }

        func configure(_ sheet: inout Sheet, baseSheet: Sheet?) {
            if let base = baseSheet {
                sheet.theme = base.theme
                sheet.skeleton = base.skeleton
                sheet.options = base.options
                sheet.taperedDefault = base.taperedDefault
                sheet.numberingStyle = base.numberingStyle
                sheet.globalFont = base.globalFont
                sheet.allowOverlap = base.allowOverlap
                sheet.showLegend = base.showLegend
            } else {
                sheet.theme = "aurora"
                sheet.skeleton = .mindmap
                sheet.options.rainbow = true
                sheet.options.autoBalance = true
            }
            if let theme {
                sheet.theme = theme
                sheet.options.background = nil
            }
            if let skeleton { sheet.skeleton = skeleton }
            if let rainbow { sheet.options.rainbow = rainbow }
            if let tapered { sheet.taperedDefault = tapered }
            if let compact { sheet.options.compact = compact }
            if let numberingEnabled {
                sheet.options.numbering = numberingEnabled
                sheet.numberingStyle = numberingStyle
            }
            if let title, !title.isEmpty {
                sheet.title = title
            }
        }
    }

    // MARK: - Markdown Parsing Implementation

    private static func parseMarkdown(_ source: String, baseSheet: Sheet?) -> MindCodeParseResult {
        let normalized = normalizeNewlines(source)
        let allLines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var diagnostics: [MindCodeDiagnostic] = []
        var directives = ParsedDirectives()

        // 1. Optional YAML frontmatter at top
        var bodyStartIndex = 0
        var firstNonEmpty = 0
        while firstNonEmpty < allLines.count && allLines[firstNonEmpty].trimmingCharacters(in: .whitespaces).isEmpty {
            firstNonEmpty += 1
        }
        if firstNonEmpty < allLines.count && allLines[firstNonEmpty].trimmingCharacters(in: .whitespaces) == "---" {
            var closingIndex: Int? = nil
            for i in (firstNonEmpty + 1)..<allLines.count {
                if allLines[i].trimmingCharacters(in: .whitespaces) == "---" {
                    closingIndex = i
                    break
                }
            }
            if let end = closingIndex {
                for i in (firstNonEmpty + 1)..<end {
                    let line = allLines[i].trimmingCharacters(in: .whitespaces)
                    if line.isEmpty || line.hasPrefix("#") { continue }
                    if let colon = line.firstIndex(of: ":") {
                        let key = String(line[..<colon])
                        let val = String(line[line.index(after: colon)...])
                        directives.applyDirective(key: key, value: val, line: i + 1, diagnostics: &diagnostics)
                    } else {
                        diagnostics.append(MindCodeDiagnostic(
                            line: i + 1,
                            message: "Expected 'key: value' in frontmatter.",
                            isError: false
                        ))
                    }
                }
                bodyStartIndex = end + 1
            } else {
                // Unclosed frontmatter while user is actively typing
                diagnostics.append(MindCodeDiagnostic(
                    line: firstNonEmpty + 1,
                    message: "Unclosed YAML frontmatter (add closing '---').",
                    isError: false
                ))
                var consumed = firstNonEmpty + 1
                while consumed < allLines.count {
                    let line = allLines[consumed].trimmingCharacters(in: .whitespaces)
                    if line.isEmpty { consumed += 1; continue }
                    if line.hasPrefix("#") || stripMarkdownListPrefix(line) != nil {
                        break
                    }
                    if let colon = line.firstIndex(of: ":") {
                        let key = String(line[..<colon])
                        let val = String(line[line.index(after: colon)...])
                        directives.applyDirective(key: key, value: val, line: consumed + 1, diagnostics: &diagnostics)
                        consumed += 1
                    } else {
                        break
                    }
                }
                bodyStartIndex = consumed
            }
        }

        // 2. Split body into multi-sheet sections on standalone `---` or `***`
        let bodyLines = bodyStartIndex < allLines.count ? Array(allLines[bodyStartIndex...]) : []
        let sections = splitMarkdownBodySections(bodyLines, baseLineOffset: bodyStartIndex)

        var sheets: [Sheet] = []
        let defaultTitle = directives.title ?? baseSheet?.title ?? "Sheet 1"

        for (sectionIndex, section) in sections.enumerated() {
            let parsed = parseMarkdownRoots(section.lines, lineOffset: section.lineOffset)
            diagnostics.append(contentsOf: parsed.diagnostics)
            guard !parsed.roots.isEmpty else { continue }

            let fallbackName = sections.count > 1 ? "\(defaultTitle) \(sectionIndex + 1)" : defaultTitle
            var sheet: Sheet
            if parsed.roots.count == 1 {
                let root = parsed.roots[0]
                let sheetTitle = (sectionIndex == 0 ? directives.title : nil) ?? (root.title.isEmpty ? fallbackName : root.title)
                sheet = Sheet(title: sheetTitle, root: root)
            } else {
                let rootTitle = (sectionIndex == 0 ? directives.title : nil) ?? fallbackName
                sheet = Sheet(title: rootTitle, root: Topic(title: rootTitle, children: parsed.roots))
            }
            directives.configure(&sheet, baseSheet: baseSheet)
            if sectionIndex == 0, let base = baseSheet {
                sheet.root = preserveMarkdownStylesFromBase(existing: base.root, parsed: sheet.root)
                sheet.floating = base.floating
            }
            if sectionIndex > 0 {
                // Subsequent sheets use their own heading title unless empty
                sheet.title = sheet.root.title.isEmpty ? fallbackName : sheet.root.title
            }
            sheets.append(sheet)
        }

        if sheets.isEmpty {
            let placeholderTitle = directives.title ?? baseSheet?.root.title ?? "Central Topic"
            var fallback = Sheet(title: placeholderTitle, root: Topic(title: placeholderTitle))
            directives.configure(&fallback, baseSheet: baseSheet)
            if let base = baseSheet {
                fallback.floating = base.floating
            }
            sheets = [fallback]
        }

        let totalTopics = sheets.reduce(0) { $0 + $1.allTopics.count }
        return MindCodeParseResult(
            sheet: sheets[0],
            sheets: sheets,
            topicCount: totalTopics,
            language: .markdown,
            diagnostics: diagnostics,
            hasExplicitTheme: directives.hasExplicitTheme,
            hasExplicitSkeleton: directives.hasExplicitSkeleton,
            hasExplicitRainbow: directives.hasExplicitRainbow,
            hasExplicitTapered: directives.hasExplicitTapered,
            hasExplicitCompact: directives.hasExplicitCompact,
            hasExplicitNumbering: directives.hasExplicitNumbering
        )
    }

    private struct LineSection {
        let lines: [String]
        let lineOffset: Int
    }

    private static func splitMarkdownBodySections(_ lines: [String], baseLineOffset: Int) -> [LineSection] {
        var sections: [LineSection] = []
        var current: [String] = []
        var currentOffset = baseLineOffset
        var inMath = false
        var fenceMarker: String? = nil

        for (idx, line) in lines.enumerated() {
            let trimmed = trimHorizontalWhitespace(line)
            if !inMath {
                if let activeFence = fenceMarker {
                    if trimmed.hasPrefix(activeFence) {
                        fenceMarker = nil
                    }
                } else if trimmed.hasPrefix("```") {
                    fenceMarker = "```"
                } else if trimmed.hasPrefix("~~~") {
                    fenceMarker = "~~~"
                }
            }
            let inFence = fenceMarker != nil
            if !inFence && trimmed == "$$" { inMath.toggle() }
            if !inFence && !inMath && (trimmed == "---" || trimmed == "***") {
                if current.contains(where: { !trimHorizontalWhitespace($0).isEmpty }) {
                    sections.append(LineSection(lines: current, lineOffset: currentOffset))
                }
                current = []
                currentOffset = baseLineOffset + idx + 1
            } else {
                current.append(line)
            }
        }
        if current.contains(where: { !trimHorizontalWhitespace($0).isEmpty }) {
            sections.append(LineSection(lines: current, lineOffset: currentOffset))
        }
        return sections
    }

    private static func parseMarkdownRoots(
        _ lines: [String],
        lineOffset: Int
    ) -> (roots: [Topic], diagnostics: [MindCodeDiagnostic]) {
        struct NodeItem {
            var level: Int
            var topic: Topic
        }
        var stack: [NodeItem] = []
        var roots: [Topic] = []
        var diagnostics: [MindCodeDiagnostic] = []
        var lastHeadingLevel = 0
        var listIndentStack: [(indent: Int, level: Int)] = []
        var inMath = false
        var inCallout = false
        var fenceMarker: String? = nil
        var mathBuffer: [String] = []

        func flush(_ targetLevel: Int) {
            while stack.count > 1, let top = stack.last, top.level >= targetLevel {
                let popped = stack.removeLast()
                stack[stack.count - 1].topic.children.append(popped.topic)
            }
            if stack.count == 1, let top = stack.last, top.level >= targetLevel {
                roots.append(stack.removeLast().topic)
            }
        }

        func push(_ topic: Topic, level: Int) {
            flush(level)
            stack.append(NodeItem(level: level, topic: topic))
        }

        func appendNote(_ line: String) {
            guard !stack.isEmpty else { return }
            if stack[stack.count - 1].topic.notes.isEmpty {
                stack[stack.count - 1].topic.notes = line
            } else {
                stack[stack.count - 1].topic.notes += "\n" + line
            }
        }

        func appendCallout(_ line: String) {
            guard !stack.isEmpty else { return }
            let existing = stack[stack.count - 1].topic.callout ?? ""
            stack[stack.count - 1].topic.callout = existing.isEmpty ? line : (existing + "\n" + line)
        }

        for (idx, rawLine) in lines.enumerated() {
            let lineNo = lineOffset + idx + 1
            let trimmed = trimHorizontalWhitespace(rawLine)

            // Fenced code blocks (``` or ~~~) stay inside the current topic's notes
            if let activeFence = fenceMarker {
                appendNote(trimmed.hasPrefix(activeFence) ? trimmed : rawLine)
                if trimmed.hasPrefix(activeFence) {
                    fenceMarker = nil
                }
                continue
            }
            if !inMath && (trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")) {
                inCallout = false
                fenceMarker = trimmed.hasPrefix("```") ? "```" : "~~~"
                appendNote(trimmed)
                continue
            }

            if trimmed == "$$" {
                if inMath {
                    let eq = mathBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !eq.isEmpty && !stack.isEmpty { stack[stack.count - 1].topic.equation = eq }
                    mathBuffer = []
                    inMath = false
                } else {
                    inMath = true
                    mathBuffer = []
                }
                continue
            }
            if inMath {
                mathBuffer.append(trimmed)
                continue
            }
            if trimmed.isEmpty {
                inCallout = false
                continue
            }

            // Single-line display math $$...$$
            if trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$") && trimmed.count > 4 {
                inCallout = false
                let eq = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !eq.isEmpty && !stack.isEmpty { stack[stack.count - 1].topic.equation = eq }
                continue
            }

            // Blockquote (notes or callout: `> **Callout:** ...`, `> [!NOTE] ...`, `> [!TIP] ...`, etc.)
            if trimmed.utf8.first == 0x3E {
                let content = trimHorizontalWhitespace(String(trimmed.dropFirst()))
                if content.hasPrefix("**Callout:**") {
                    inCallout = true
                    let calloutText = trimHorizontalWhitespace(String(content.dropFirst("**Callout:**".count)))
                    if !stack.isEmpty { stack[stack.count - 1].topic.callout = calloutText }
                } else if content.utf8.first == 0x5B, let alertText = parseGitHubAlertCallout(content) {
                    inCallout = true
                    if !stack.isEmpty {
                        if let existing = stack[stack.count - 1].topic.callout, !existing.isEmpty {
                            stack[stack.count - 1].topic.callout = existing + "\n" + alertText
                        } else {
                            stack[stack.count - 1].topic.callout = alertText
                        }
                    }
                } else if inCallout, !stack.isEmpty {
                    appendCallout(content)
                } else {
                    appendNote(content)
                }
                continue
            }
            inCallout = false

            // Plain `Callout: text` line under a topic
            if !stack.isEmpty, let firstB = trimmed.utf8.first, (firstB == 0x63 || firstB == 0x43), trimmed.lowercased().hasPrefix("callout:") {
                let text = trimHorizontalWhitespace(String(trimmed.dropFirst("callout:".count)))
                if !text.isEmpty { appendCallout(text) }
                continue
            }

            // ATX heading (# ... ######)
            if trimmed.utf8.first == 0x23, let heading = isATXHeading(trimmed) {
                listIndentStack.removeAll(keepingCapacity: true)
                if heading.text.isEmpty {
                    diagnostics.append(MindCodeDiagnostic(line: lineNo, message: "Empty heading skipped.", isError: false))
                    continue
                }
                lastHeadingLevel = heading.level
                push(parseMarkdownTopicLine(heading.text), level: heading.level)
                continue
            }

            // Bullet or numbered list item
            if let listContent = stripMarkdownListPrefix(trimmed) {
                let cleaned = trimHorizontalWhitespace(listContent)
                if cleaned.isEmpty {
                    diagnostics.append(MindCodeDiagnostic(line: lineNo, message: "Empty list item skipped.", isError: false))
                    continue
                }
                let indentWidth = indentationWidth(of: rawLine)
                let baseLevel = max(1, lastHeadingLevel) + 1
                while let last = listIndentStack.last, last.indent >= indentWidth {
                    listIndentStack.removeLast()
                }
                let listLevel = (listIndentStack.last?.level ?? (baseLevel - 1)) + 1
                listIndentStack.append((indent: indentWidth, level: listLevel))
                push(parseMarkdownTopicLine(cleaned), level: listLevel)
                continue
            }

            // Bare incomplete bullet while typing (e.g. "-" or "*" or "+")
            if trimmed == "-" || trimmed == "*" || trimmed == "+" {
                diagnostics.append(MindCodeDiagnostic(line: lineNo, message: "Incomplete bullet item.", isError: false))
                continue
            }

            // Plain paragraph under current topic -> note
            if !stack.isEmpty {
                appendNote(trimmed)
            } else {
                push(parseMarkdownTopicLine(trimmed), level: 1)
            }
        }

        if inMath {
            diagnostics.append(MindCodeDiagnostic(
                line: lineOffset + lines.count,
                message: "Unclosed math block (missing closing '$$').",
                isError: false
            ))
            let eq = mathBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !eq.isEmpty && !stack.isEmpty { stack[stack.count - 1].topic.equation = eq }
        }

        flush(Int.min)
        return (roots, diagnostics)
    }

    private static func parseGitHubAlertCallout(_ content: String) -> String? {
        let prefixes = ["[!NOTE]", "[!TIP]", "[!IMPORTANT]", "[!WARNING]", "[!CAUTION]"]
        let upper = content.uppercased()
        for prefix in prefixes {
            if upper.hasPrefix(prefix) {
                let rest = String(content.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                return rest.isEmpty ? String(prefix.dropFirst(2).dropLast(1)) : rest
            }
        }
        return nil
    }

    private static func parseMarkdownTopicLine(_ raw: String) -> Topic {
        var text = trimHorizontalWhitespace(raw)
        var task: TaskInfo? = nil
        var markers: [String] = []

        // 1. Leading checkbox
        if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") {
            var info = TaskInfo(); info.progress = 100; task = info
            text = trimHorizontalWhitespace(String(text.dropFirst(4)))
        } else if text.hasPrefix("[ ] ") {
            var info = TaskInfo(); info.progress = 0; task = info
            text = trimHorizontalWhitespace(String(text.dropFirst(4)))
        }

        var link: String? = nil
        var labels: [String] = []

        // 2. Trailing task bracket like [75%, due: 2026-12-15, @Alice] or [50%]
        // Respect backslash escapes: `\[50%, extra\]` is literal title text, not a task bracket.
        if text.utf8.last == 0x5D,
           let lastIdx = text.indices.last,
           !isEscaped(at: lastIdx, in: text),
           let openBracket = findLastUnescapedIndex(of: "[", in: text, before: lastIdx) {
            let inside = String(text[text.index(after: openBracket)..<lastIdx])
            let parts = inside.split(separator: ",").map { trimHorizontalWhitespace(String($0)) }
            if let first = parts.first, first.hasSuffix("%"), let pct = Int(first.dropLast()) {
                var info = task ?? TaskInfo()
                info.progress = max(0, min(100, pct))
                for part in parts.dropFirst() {
                    if part.lowercased().hasPrefix("due:") {
                        info.due = trimHorizontalWhitespace(String(part.dropFirst(4)))
                    } else if part.hasPrefix("@") {
                        info.assignee = String(part.dropFirst())
                    }
                }
                task = info
                text = trimHorizontalWhitespace(String(text[..<openBracket]))
            }
        }

        // 3. Extract inline link [Title](url) at start (preserving escaped brackets like \[v2\])
        var trailingRemainder = ""
        if text.utf8.first == 0x5B, let closeBracket = findUnescapedIndex(of: "]", in: text, from: text.index(after: text.startIndex)) {
            let afterBracket = text.index(after: closeBracket)
            if afterBracket < text.endIndex && text[afterBracket] == "(",
               let closeParen = findUnescapedIndex(of: ")", in: text, from: text.index(after: afterBracket)) {
                let labelText = String(text[text.index(after: text.startIndex)..<closeBracket])
                let url = String(text[text.index(after: afterBracket)..<closeParen])
                let remainder = trimHorizontalWhitespace(String(text[text.index(after: closeParen)...]))
                link = url
                text = labelText
                trailingRemainder = remainder
            }
        }

        // Helper to extract metadata tokens (`[P1]`..`[P7]`, `due:YYYY-MM-DD`, `@Assignee`, `#tag`, `(tags / due / @assignee)`)
        func extractMetadata(from input: String, allowLeadingParenGroup: Bool) -> String {
            var working = input
            let originallyEndedWithParen = trimHorizontalWhitespace(input).utf8.last == 0x29
            var extractedPriority = false

            // Extract unescaped inline priority markers [P1]..[P7] in one precompiled pass.
            if working.utf8.contains(0x5B) {
                let ns = working as NSString
                let matches = priorityMarkerRegex.matches(in: working, range: NSRange(location: 0, length: ns.length))
                if !matches.isEmpty {
                    extractedPriority = true
                    for match in matches where match.numberOfRanges > 1 {
                        let digit = ns.substring(with: match.range(at: 1))
                        let markerID = "priority-\(digit)"
                        if !markers.contains(markerID) { markers.append(markerID) }
                    }
                    for match in matches.reversed() {
                        if let swiftRange = Range(match.range, in: working) {
                            working.replaceSubrange(swiftRange, with: "")
                        }
                    }
                }
            }

            // Extract inline `due:YYYY-MM-DD` (not escaped as `due\:`, standalone)
            if working.utf8.contains(0x3A) && working.contains("due:") {
                working = extractRegexTokens(in: working, regex: dueTokenRegex) { match in
                    var info = task ?? TaskInfo()
                    info.due = match
                    task = info
                }
            }

            // Extract inline `@Assignee` (standalone token, not escaped `\@` or email)
            if working.utf8.contains(0x40) {
                working = extractRegexTokens(in: working, regex: assigneeTokenRegex) { match in
                    var info = task ?? TaskInfo()
                    info.assignee = match
                    task = info
                }
            }

            // Extract inline `#tag` tokens (standalone, not escaped `\#`, never inside URLs like https://example.com#anchor,
            // and never inside unescaped `(...)` groups such as `(#tag 1, #tag 2)`)
            if working.utf8.contains(0x23) {
                working = extractInlineHashTags(in: working) { tag in
                    if !labels.contains(tag) { labels.append(tag) }
                }
            }

            working = trimHorizontalWhitespace(working)

            // Trailing `(tag1, tag2)`, `(#Needs Review)`, or `(2026-12-15, @Alice)` — respect escaped `\( ... \)`,
            // never strip a lone `(Draft)` into an empty title, and preserve natural parentheticals
            // like `# Product Roadmap (Q3)` or `API Gateway (v2) @Alice due:2026-05-01 #backend`.
            if working.utf8.last == 0x29,
               let lastIdx = working.indices.last,
               !isEscaped(at: lastIdx, in: working),
               let openParen = findTrailingParenGroup(in: working),
               !isEscaped(at: openParen, in: working),
               (allowLeadingParenGroup || openParen > working.startIndex) {
                let rawInside = String(working[working.index(after: openParen)..<lastIdx])
                let hasUnescapedParen = findUnescapedIndex(of: "(", in: rawInside, from: rawInside.startIndex) != nil
                    || findUnescapedIndex(of: ")", in: rawInside, from: rawInside.startIndex) != nil
                if !rawInside.isEmpty && !hasUnescapedParen {
                    let rawTokens = splitUnescaped(rawInside, separator: ",")
                        .map { trimHorizontalWhitespace($0) }
                        .filter { !$0.isEmpty }
                    let isExplicitMeta: (String) -> Bool = { rawTok in
                        let lower = rawTok.lowercased()
                        return lower.hasPrefix("due:")
                            || isISODate(rawTok)
                            || (rawTok.hasPrefix("@") && rawTok.count > 1)
                            || (rawTok.hasPrefix("#") && rawTok.count > 1)
                    }
                    let shouldParseAsMetadata = allowLeadingParenGroup
                        || rawTokens.count >= 2
                        || rawTokens.allSatisfy(isExplicitMeta)
                        || (extractedPriority && originallyEndedWithParen)
                    if !rawTokens.isEmpty && shouldParseAsMetadata {
                        for rawTok in rawTokens {
                            let lower = rawTok.lowercased()
                            if lower.hasPrefix("due:") {
                                var info = task ?? TaskInfo()
                                info.due = unescapeMarkdownInline(trimHorizontalWhitespace(String(rawTok.dropFirst(4))))
                                task = info
                            } else if isISODate(rawTok) {
                                var info = task ?? TaskInfo()
                                info.due = rawTok
                                task = info
                            } else if rawTok.hasPrefix("@") && rawTok.count > 1 {
                                var info = task ?? TaskInfo()
                                info.assignee = unescapeMarkdownInline(String(rawTok.dropFirst()))
                                task = info
                            } else if rawTok.hasPrefix("#") && rawTok.count > 1 {
                                let label = unescapeMarkdownInline(trimHorizontalWhitespace(String(rawTok.dropFirst())))
                                if !label.isEmpty && !labels.contains(label) { labels.append(label) }
                            } else {
                                let label = unescapeMarkdownInline(rawTok)
                                if !label.isEmpty && !labels.contains(label) { labels.append(label) }
                            }
                        }
                        working = trimHorizontalWhitespace(String(working[..<openParen]))
                    }
                }
            }

            if working.contains("  ") {
                working = working.replacingOccurrences(of: "  ", with: " ")
            }
            return trimHorizontalWhitespace(working)
        }

        if link != nil {
            let cleanedRemainder = extractMetadata(from: trailingRemainder, allowLeadingParenGroup: true)
            if !cleanedRemainder.isEmpty {
                text = "\(text) \(cleanedRemainder)"
            }
        } else {
            text = extractMetadata(from: text, allowLeadingParenGroup: false)
        }

        var topic = Topic(title: unescapeMarkdownInline(text))
        topic.link = link
        topic.task = task
        topic.labels = labels
        topic.markers = markers
        return topic
    }

    // MARK: - Mermaid `mindmap` Parsing Implementation

    private static func parseMermaid(_ source: String, baseSheet: Sheet?) -> MindCodeParseResult {
        let normalized = normalizeNewlines(source)
        let rawLines = normalized.components(separatedBy: "\n")
        var diagnostics: [MindCodeDiagnostic] = []
        var directives = ParsedDirectives()

        // Strip optional ```mermaid ... ``` fences while preserving 1-based line numbers
        var indexedLines: [(lineNo: Int, text: String)] = []
        var insideFence = false
        var sawMermaidFence = false

        for (idx, line) in rawLines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !insideFence {
                    let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                    if lang == "mermaid" || lang.isEmpty {
                        insideFence = true
                        sawMermaidFence = true
                        continue
                    }
                } else {
                    insideFence = false
                    break
                }
            }
            if sawMermaidFence && !insideFence { continue }
            indexedLines.append((idx + 1, line))
        }

        // Check for legacy Mermaid `flowchart` / `graph` syntax so older exported .mmd files still import cleanly.
        if let firstContent = indexedLines.first(where: { entry in
            let t = entry.text.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.hasPrefix("%%")
        }) {
            let firstLower = firstContent.text.trimmingCharacters(in: .whitespaces).lowercased()
            if firstLower.hasPrefix("flowchart ") || firstLower == "flowchart"
                || firstLower.hasPrefix("graph ") || firstLower == "graph" {
                return parseMermaidFlowchart(
                    indexedLines: indexedLines,
                    baseSheet: baseSheet
                )
            }
        }

        // Parse top directives & locate `mindmap` header
        var treeLines: [(lineNo: Int, text: String)] = []
        var sawMindmapHeader = false

        for entry in indexedLines {
            let trimmed = entry.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("%%") {
                let comment = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if let colon = comment.firstIndex(of: ":") {
                    let key = String(comment[..<colon])
                    let val = String(comment[comment.index(after: colon)...])
                    let normalizedKey = key.trimmingCharacters(in: .whitespaces).lowercased()
                    if ["title", "theme", "skeleton", "structure", "rainbow", "tapered", "compact", "numbering"].contains(normalizedKey) {
                        directives.applyDirective(key: key, value: val, line: entry.lineNo, diagnostics: &diagnostics)
                    }
                }
                continue
            }
            if !sawMindmapHeader {
                let lower = trimmed.lowercased()
                if isMermaidMindmapHeader(lower) {
                    sawMindmapHeader = true
                    continue
                } else {
                    diagnostics.append(MindCodeDiagnostic(
                        line: entry.lineNo,
                        message: "Expected 'mindmap' header in Mermaid mode; parsing indented tree anyway.",
                        isError: false
                    ))
                    sawMindmapHeader = true
                    treeLines.append(entry)
                    continue
                }
            }
            treeLines.append(entry)
        }

        // Build topic tree by indentation stack
        struct MermaidNode {
            var indent: Int
            var topic: Topic
        }
        var stack: [MermaidNode] = []
        var roots: [Topic] = []

        func flush(toIndent targetIndent: Int) {
            while stack.count > 1, let top = stack.last, top.indent >= targetIndent {
                let popped = stack.removeLast()
                stack[stack.count - 1].topic.children.append(popped.topic)
            }
            if stack.count == 1, let top = stack.last, top.indent >= targetIndent {
                roots.append(stack.removeLast().topic)
            }
        }

        for entry in treeLines {
            let trimmed = entry.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("%%") { continue }

            // Handle `::icon(...)` attached to previous topic
            if trimmed.hasPrefix("::icon(") && trimmed.hasSuffix(")") {
                let iconSpec = String(trimmed.dropFirst("::icon(".count).dropLast()).trimmingCharacters(in: .whitespaces)
                if !stack.isEmpty, let marker = mapMermaidIconToMarker(iconSpec) {
                    if !stack[stack.count - 1].topic.markers.contains(marker) {
                        stack[stack.count - 1].topic.markers.append(marker)
                    }
                }
                continue
            }

            // Ignore Mermaid CSS class directives like `:::urgent` gracefully
            if trimmed.hasPrefix(":::") { continue }

            let indent = indentationWidth(of: entry.text)
            let topic = parseMermaidNode(trimmed)
            guard !topic.title.isEmpty else {
                diagnostics.append(MindCodeDiagnostic(line: entry.lineNo, message: "Empty Mermaid node skipped.", isError: false))
                continue
            }
            flush(toIndent: indent)
            stack.append(MermaidNode(indent: indent, topic: topic))
        }

        flush(toIndent: Int.min)

        var sheet: Sheet
        let defaultTitle = directives.title ?? baseSheet?.title ?? "Sheet 1"
        if roots.isEmpty {
            let placeholder = directives.title ?? baseSheet?.root.title ?? "Central Topic"
            sheet = Sheet(title: placeholder, root: Topic(title: placeholder))
        } else if roots.count == 1 {
            let root = roots[0]
            sheet = Sheet(title: directives.title ?? (root.title.isEmpty ? defaultTitle : root.title), root: root)
        } else {
            sheet = Sheet(title: defaultTitle, root: Topic(title: defaultTitle, children: roots))
        }

        directives.configure(&sheet, baseSheet: baseSheet)
        if let base = baseSheet {
            sheet.root = reconcileMermaidWithBase(existing: base.root, parsed: sheet.root)
            sheet.floating = base.floating
        }

        return MindCodeParseResult(
            sheet: sheet,
            sheets: [sheet],
            topicCount: sheet.allTopics.count,
            language: .mermaid,
            diagnostics: diagnostics,
            hasExplicitTheme: directives.hasExplicitTheme,
            hasExplicitSkeleton: directives.hasExplicitSkeleton,
            hasExplicitRainbow: directives.hasExplicitRainbow,
            hasExplicitTapered: directives.hasExplicitTapered,
            hasExplicitCompact: directives.hasExplicitCompact,
            hasExplicitNumbering: directives.hasExplicitNumbering
        )
    }

    /// Backward-compatible parser for legacy Mermaid `flowchart LR/TD/BT/RL` exports
    /// (`id["label"]`, `a --> b`, `a -.->|"rel"| b`, and optional `subgraph ... end`).
    private static func parseMermaidFlowchart(
        indexedLines: [(lineNo: Int, text: String)],
        baseSheet: Sheet?
    ) -> MindCodeParseResult {
        var diagnostics: [MindCodeDiagnostic] = []
        var directives = ParsedDirectives()
        var direction = "LR"

        struct SubgraphBucket {
            var title: String?
            var nodeOrder: [String] = []
            var labels: [String: String] = [:]
            var edges: [(String, String)] = []
            var relationships: [(String, String, String)] = []
        }

        var buckets: [SubgraphBucket] = []
        var activeBucket = SubgraphBucket(title: nil)
        var insideSubgraph = false

        func unescapeFlowchartLabel(_ raw: String) -> String {
            var s = raw
            s = s.replacingOccurrences(of: "<br/>", with: "\n")
            s = s.replacingOccurrences(of: "<br>", with: "\n")
            s = s.replacingOccurrences(of: "#quot;", with: "\"")
            s = s.replacingOccurrences(of: "#124;", with: "|")
            s = s.replacingOccurrences(of: "#93;", with: "]")
            s = s.replacingOccurrences(of: "#92;", with: "\\")
            s = s.replacingOccurrences(of: "#91;", with: "[")
            s = s.replacingOccurrences(of: "#62;", with: ">")
            s = s.replacingOccurrences(of: "#60;", with: "<")
            s = s.replacingOccurrences(of: "#38;", with: "&")
            s = s.replacingOccurrences(of: "#35;", with: "#")
            return s
        }

        func registerNode(_ id: String, label: String?, in bucket: inout SubgraphBucket) {
            if bucket.labels[id] == nil {
                bucket.nodeOrder.append(id)
                bucket.labels[id] = label ?? id
            } else if let label {
                bucket.labels[id] = label
            }
        }

        func parseNodeToken(_ rawToken: String) -> (id: String, label: String?) {
            let token = rawToken.trimmingCharacters(in: .whitespaces)
            guard !token.isEmpty else { return ("", nil) }
            // Match id["label"], id("label"), id(("label")), or id[label]
            let delimiters: [(open: String, close: String)] = [
                ("[\"", "\"]"), ("((\"", "\"))"), ("(\"", "\")"), ("[", "]"), ("((", "))"), ("(", ")")
            ]
            for (open, close) in delimiters {
                if let openRange = token.range(of: open), token.hasSuffix(close) {
                    let id = String(token[..<openRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let start = openRange.upperBound
                    let end = token.index(token.endIndex, offsetBy: -close.count)
                    if !id.isEmpty && start <= end {
                        let rawLabel = String(token[start..<end])
                        return (id, unescapeFlowchartLabel(rawLabel))
                    }
                }
            }
            return (token, nil)
        }

        for entry in indexedLines {
            let trimmed = entry.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("%%") {
                let comment = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if let colon = comment.firstIndex(of: ":") {
                    let key = String(comment[..<colon])
                    let val = String(comment[comment.index(after: colon)...])
                    let normalizedKey = key.trimmingCharacters(in: .whitespaces).lowercased()
                    if ["title", "theme", "skeleton", "structure", "rainbow", "tapered", "compact", "numbering"].contains(normalizedKey) {
                        directives.applyDirective(key: key, value: val, line: entry.lineNo, diagnostics: &diagnostics)
                    }
                }
                continue
            }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("flowchart") || lower.hasPrefix("graph") {
                let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2 {
                    direction = String(parts[1]).uppercased()
                }
                continue
            }
            if lower.hasPrefix("subgraph ") {
                if !activeBucket.nodeOrder.isEmpty {
                    buckets.append(activeBucket)
                }
                let rest = String(trimmed.dropFirst("subgraph ".count)).trimmingCharacters(in: .whitespaces)
                let parsed = parseNodeToken(rest)
                activeBucket = SubgraphBucket(title: parsed.label ?? (rest.isEmpty ? nil : rest))
                insideSubgraph = true
                continue
            }
            if lower == "end" && insideSubgraph {
                buckets.append(activeBucket)
                activeBucket = SubgraphBucket(title: nil)
                insideSubgraph = false
                continue
            }

            // Dotted relationship edge: a -.->|"label"| b  or  a -.-> b
            if let relRange = trimmed.range(of: "-.->") {
                let left = String(trimmed[..<relRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                var right = String(trimmed[relRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                var relTitle = ""
                if right.hasPrefix("|"), let endPipe = right.dropFirst().firstIndex(of: "|") {
                    var rawRel = String(right[right.index(after: right.startIndex)..<endPipe])
                        .trimmingCharacters(in: .whitespaces)
                    if rawRel.hasPrefix("\"") && rawRel.hasSuffix("\"") && rawRel.count >= 2 {
                        rawRel = String(rawRel.dropFirst().dropLast())
                    }
                    relTitle = unescapeFlowchartLabel(rawRel)
                    right = String(right[right.index(after: endPipe)...]).trimmingCharacters(in: .whitespaces)
                }
                let lhs = parseNodeToken(left)
                let rhs = parseNodeToken(right)
                if !lhs.id.isEmpty && !rhs.id.isEmpty {
                    registerNode(lhs.id, label: lhs.label, in: &activeBucket)
                    registerNode(rhs.id, label: rhs.label, in: &activeBucket)
                    activeBucket.relationships.append((lhs.id, rhs.id, relTitle))
                }
                continue
            }

            // Tree edge: a --> b
            if let edgeRange = trimmed.range(of: "-->") {
                let left = String(trimmed[..<edgeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let right = String(trimmed[edgeRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                let lhs = parseNodeToken(left)
                let rhs = parseNodeToken(right)
                if !lhs.id.isEmpty && !rhs.id.isEmpty {
                    registerNode(lhs.id, label: lhs.label, in: &activeBucket)
                    registerNode(rhs.id, label: rhs.label, in: &activeBucket)
                    activeBucket.edges.append((lhs.id, rhs.id))
                }
                continue
            }

            // Standalone node definition: id["label"]
            let node = parseNodeToken(trimmed)
            if !node.id.isEmpty && node.label != nil {
                registerNode(node.id, label: node.label, in: &activeBucket)
            }
        }

        if !activeBucket.nodeOrder.isEmpty {
            buckets.append(activeBucket)
        }

        let fallbackSkeleton: Skeleton? = {
            switch direction {
            case "TD", "TB": return .organization
            case "BT": return .organizationUp
            case "RL": return .left
            default: return nil
            }
        }()

        var sheets: [Sheet] = []
        for (idx, bucket) in buckets.enumerated() {
            var childrenMap: [String: [String]] = [:]
            var hasParent = Set<String>()
            for (src, dst) in bucket.edges {
                childrenMap[src, default: []].append(dst)
                hasParent.insert(dst)
            }
            let rootIDs = bucket.nodeOrder.filter { !hasParent.contains($0) }
            let effectiveRoots = rootIDs.isEmpty ? (bucket.nodeOrder.first.map { [$0] } ?? []) : rootIDs

            var uuidMap: [String: UUID] = [:]
            var visited = Set<String>()

            func buildTopic(_ nodeID: String) -> Topic {
                visited.insert(nodeID)
                let title = bucket.labels[nodeID] ?? nodeID
                var topic = Topic(title: title)
                uuidMap[nodeID] = topic.id
                for childID in childrenMap[nodeID] ?? [] where !visited.contains(childID) {
                    topic.children.append(buildTopic(childID))
                }
                return topic
            }

            let builtRoots = effectiveRoots.map(buildTopic)
            let sheetTitle = bucket.title ?? directives.title ?? (builtRoots.first?.title ?? baseSheet?.title ?? "Sheet \(idx + 1)")
            let rootTopic: Topic
            if builtRoots.count == 1 {
                rootTopic = builtRoots[0]
            } else if builtRoots.isEmpty {
                rootTopic = Topic(title: sheetTitle)
            } else {
                rootTopic = Topic(title: sheetTitle, children: builtRoots)
            }
            var sheet = Sheet(title: sheetTitle, root: rootTopic)
            if directives.skeleton == nil, let fallbackSkeleton {
                sheet.skeleton = fallbackSkeleton
            }
            for (src, dst, relTitle) in bucket.relationships {
                if let a = uuidMap[src], let b = uuidMap[dst] {
                    sheet.relationships.append(Relationship(source: a, target: b, title: relTitle))
                }
            }
            directives.configure(&sheet, baseSheet: idx == 0 ? baseSheet : nil)
            sheets.append(sheet)
        }

        if sheets.isEmpty {
            let placeholder = directives.title ?? baseSheet?.root.title ?? "Central Topic"
            var fallback = Sheet(title: placeholder, root: Topic(title: placeholder))
            directives.configure(&fallback, baseSheet: baseSheet)
            sheets = [fallback]
        }

        let primary = sheets[0]
        return MindCodeParseResult(
            sheet: primary,
            sheets: sheets,
            topicCount: primary.allTopics.count,
            language: .mermaid,
            diagnostics: diagnostics,
            hasExplicitTheme: directives.hasExplicitTheme,
            hasExplicitSkeleton: directives.hasExplicitSkeleton,
            hasExplicitRainbow: directives.hasExplicitRainbow,
            hasExplicitTapered: directives.hasExplicitTapered,
            hasExplicitCompact: directives.hasExplicitCompact,
            hasExplicitNumbering: directives.hasExplicitNumbering
        )
    }

    private static func parseMermaidNode(_ raw: String) -> Topic {
        // Strip optional inline `::icon(...)` suffix if present on same line (not inside quotes)
        var trimmed = raw.trimmingCharacters(in: .whitespaces)
        var inlineMarker: String? = nil
        if !isWholeQuotedString(trimmed), let iconRange = trimmed.range(of: "::icon("), trimmed.hasSuffix(")") {
            let iconSpec = String(trimmed[iconRange.upperBound..<trimmed.index(before: trimmed.endIndex)])
            inlineMarker = mapMermaidIconToMarker(iconSpec)
            trimmed = String(trimmed[..<iconRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        }

        // Standalone quoted node (e.g. `"API(v2)"`, `"(Draft)"`, `"%% Secret"`, `":::Special"`, `"\"Quoted\""`)
        if isWholeQuotedString(trimmed) {
            var topic = Topic(title: unquoteMermaid(trimmed))
            if let inlineMarker {
                topic.markers.append(inlineMarker)
            }
            return topic
        }

        // Order matters: check multi-char delimiters before single-char ones.
        let patterns: [(open: String, close: String, shape: String)] = [
            ("(((", ")))", "ellipse"),
            ("((", "))", "ellipse"),
            ("))", "((", "cloud"),
            (")", "(", "cloud"),
            ("{{", "}}", "hexagon"),
            ("(", ")", "rounded"),
            ("[", "]", "rectangle")
        ]

        var title = trimmed
        var shape: String? = nil

        for (open, close, candidateShape) in patterns {
            if let openRange = trimmed.range(of: open), trimmed.hasSuffix(close) {
                let prefix = String(trimmed[..<openRange.lowerBound])
                // Prefix must either be empty or a valid Mermaid node identifier (alphanumeric, _, -)
                let validIDPrefix = prefix.isEmpty || prefix.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
                let contentStart = openRange.upperBound
                let contentEnd = trimmed.index(trimmed.endIndex, offsetBy: -close.count)
                if validIDPrefix && contentStart <= contentEnd {
                    let inner = String(trimmed[contentStart..<contentEnd]).trimmingCharacters(in: .whitespaces)
                    if mermaidInnerSpansCleanly(inner, open: open, close: close) {
                        title = unquoteMermaid(inner)
                        shape = candidateShape
                        break
                    }
                }
            }
        }

        if shape == nil {
            title = unquoteMermaid(trimmed)
        }

        var topic = Topic(title: title)
        if let shape {
            topic.style.shape = shape
        }
        if let inlineMarker {
            topic.markers.append(inlineMarker)
        }
        return topic
    }

    private static func mapMermaidIconToMarker(_ raw: String) -> String? {
        let lower = raw.lowercased()
        if lower.contains("star") { return "star-yellow" }
        if lower.contains("flag") { return "flag-red" }
        if lower.contains("check") || lower.contains("done") { return "task-done" }
        if lower.contains("fire") || lower.contains("bolt") || lower.contains("exclamation") { return "priority-1" }
        if lower.contains("heart") || lower.contains("smile") { return "smiley-smile" }
        if lower.contains("book") || lower.contains("lightbulb") || lower.contains("idea") { return "symbol-idea" }
        return nil
    }

    // MARK: - Markdown Serializer

    private static let cachedTwoSpaceIndents: [String] = (0..<24).map { String(repeating: "  ", count: $0) }

    @inline(__always)
    private static func twoSpaceIndent(_ depth: Int) -> String {
        depth < cachedTwoSpaceIndents.count ? cachedTwoSpaceIndents[depth] : String(repeating: "  ", count: depth)
    }

    private static func serializeMarkdownSheet(_ sheet: Sheet, includeFrontmatter: Bool) -> String {
        var out = ""
        out.reserveCapacity(4096)
        if includeFrontmatter {
            var fmLines: [String] = []
            let trimmedSheetTitle = sheet.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedRootTitle = sheet.root.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedSheetTitle.isEmpty && trimmedSheetTitle != trimmedRootTitle {
                fmLines.append("title: \(trimmedSheetTitle)")
            }
            let themeLower = sheet.theme.lowercased()
            if !themeLower.isEmpty && themeLower != "aurora" {
                fmLines.append("theme: \(sheet.theme)")
            }
            if sheet.skeleton != .mindmap {
                fmLines.append("skeleton: \(skeletonAlias(for: sheet.skeleton))")
            }
            if !sheet.options.rainbow {
                fmLines.append("rainbow: false")
            }
            if !sheet.taperedDefault {
                fmLines.append("tapered: false")
            }
            if sheet.options.compact {
                fmLines.append("compact: true")
            }
            if sheet.options.numbering {
                let style = sheet.numberingStyle ?? "1.1"
                let label: String
                switch style {
                case "A.a": label = "alpha"
                case "I.i": label = "roman"
                default: label = "decimal"
                }
                fmLines.append("numbering: \(label)")
            }
            if !fmLines.isEmpty {
                out += "---\n"
                for l in fmLines {
                    out += l
                    out += "\n"
                }
                out += "---\n"
            }
        }

        // Root topic as # Heading
        out += "# "
        appendFormattedMarkdownTopic(sheet.root, includeCheckbox: false, to: &out)
        out += "\n"
        appendMarkdownDetails(for: sheet.root, indent: "", to: &out)

        // Main topics as ## Headings
        for main in sheet.root.children {
            out += "\n## "
            appendFormattedMarkdownTopic(main, includeCheckbox: false, to: &out)
            out += "\n"
            appendMarkdownDetails(for: main, indent: "", to: &out)
            for child in main.children {
                emitMarkdownBullet(child, depth: 0, to: &out)
            }
        }

        // Leave sheet.floating untouched (do not dump into a fake attached branch)

        return out
    }

    private static func emitMarkdownBullet(_ topic: Topic, depth: Int, to out: inout String) {
        let indent = twoSpaceIndent(depth)
        out += indent
        out += "- "
        appendFormattedMarkdownTopic(topic, includeCheckbox: true, to: &out)
        out += "\n"
        if !topic.notes.isEmpty || topic.equation != nil || topic.callout != nil {
            appendMarkdownDetails(for: topic, indent: twoSpaceIndent(depth + 1), to: &out)
        }
        for child in topic.children {
            emitMarkdownBullet(child, depth: depth + 1, to: &out)
        }
    }

    private static func appendFormattedMarkdownTopic(_ topic: Topic, includeCheckbox: Bool, to out: inout String) {
        if includeCheckbox, let task = topic.task {
            out += task.progress >= 100 ? "[x] " : "[ ] "
        }
        let escapedTitle = escapeMarkdownInline(topic.title)
        if let rawLink = topic.link?.trimmingCharacters(in: .whitespacesAndNewlines), !rawLink.isEmpty {
            let safeURL = rawLink
                .replacingOccurrences(of: " ", with: "%20")
                .replacingOccurrences(of: "(", with: "%28")
                .replacingOccurrences(of: ")", with: "%29")
            out += "["
            out += escapedTitle.isEmpty ? "Link" : escapedTitle
            out += "]("
            out += safeURL
            out += ")"
        } else {
            out += escapedTitle
        }
        // Priority markers
        for marker in topic.markers {
            if marker.hasPrefix("priority-"), let n = Int(marker.dropFirst("priority-".count)), (1...7).contains(n) {
                out += " [P\(n)]"
            }
        }
        // Labels
        if !topic.labels.isEmpty {
            if topic.labels.count == 1, let single = topic.labels.first {
                if isSimpleHashTag(single) {
                    out += " #"
                    out += single
                } else {
                    out += " (#"
                    out += escapeMarkdownLabel(single)
                    out += ")"
                }
            } else {
                out += " ("
                for (i, label) in topic.labels.enumerated() {
                    if i > 0 { out += ", " }
                    out += escapeMarkdownLabel(label)
                }
                out += ")"
            }
        }
        // Task metadata
        if let task = topic.task {
            let pct = max(0, min(100, task.progress))
            let hasMeta = (task.due?.isEmpty == false) || !task.assignee.isEmpty
            if !includeCheckbox || (pct > 0 && pct < 100) || hasMeta {
                var parts: [String] = ["\(pct)%"]
                if let due = task.due?.trimmingCharacters(in: .whitespacesAndNewlines), !due.isEmpty {
                    parts.append("due: \(due)")
                }
                let assignee = task.assignee.trimmingCharacters(in: .whitespacesAndNewlines)
                if !assignee.isEmpty {
                    parts.append("@\(escapeMarkdownInline(assignee))")
                }
                out += " ["
                out += parts.joined(separator: ", ")
                out += "]"
            }
        }
    }

    private static func appendMarkdownDetails(for topic: Topic, indent: String, to out: inout String) {
        if !topic.notes.isEmpty {
            let normalizedNotes = normalizeNewlines(topic.notes)
            if !normalizedNotes.utf8.contains(0x0A) {
                out += indent
                out += "> "
                out += normalizedNotes
                out += "\n"
            } else {
                for line in normalizedNotes.split(separator: "\n", omittingEmptySubsequences: false) {
                    out += indent
                    if line.isEmpty {
                        out += ">\n"
                    } else {
                        out += "> "
                        out += line
                        out += "\n"
                    }
                }
            }
        }
        if let eq = topic.equation?.trimmingCharacters(in: .whitespacesAndNewlines), !eq.isEmpty {
            let unwrapped = unwrapLatex(eq)
            out += "\(indent)$$\n\(indent)\(unwrapped)\n\(indent)$$\n"
        }
        if let callout = topic.callout?.trimmingCharacters(in: .whitespacesAndNewlines), !callout.isEmpty {
            let lines = normalizeNewlines(callout).split(separator: "\n", omittingEmptySubsequences: false)
            for (idx, line) in lines.enumerated() {
                out += indent
                if idx == 0 {
                    out += "> **Callout:** "
                } else {
                    out += "> "
                }
                out += line
                out += "\n"
            }
        }
    }

    // MARK: - Mermaid Serializer

    private static func serializeMermaidSheet(_ sheet: Sheet, includeFrontmatter: Bool) -> String {
        var out = ""
        if includeFrontmatter {
            let trimmedSheetTitle = sheet.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedRootTitle = sheet.root.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedSheetTitle.isEmpty && trimmedSheetTitle != trimmedRootTitle {
                out += "%% title: \(trimmedSheetTitle)\n"
            }
            let themeLower = sheet.theme.lowercased()
            if !themeLower.isEmpty && themeLower != "aurora" {
                out += "%% theme: \(sheet.theme)\n"
            }
            if sheet.skeleton != .mindmap {
                out += "%% skeleton: \(skeletonAlias(for: sheet.skeleton))\n"
            }
            if !sheet.options.rainbow {
                out += "%% rainbow: false\n"
            }
            if !sheet.taperedDefault {
                out += "%% tapered: false\n"
            }
            if sheet.options.compact {
                out += "%% compact: true\n"
            }
            if sheet.options.numbering {
                let style = sheet.numberingStyle ?? "1.1"
                let label: String
                switch style {
                case "A.a": label = "alpha"
                case "I.i": label = "roman"
                default: label = "decimal"
                }
                out += "%% numbering: \(label)\n"
            }
        }
        out += "mindmap\n"
        let rootText = formatMermaidTitle(sheet.root.title)
        let rootShape = sheet.root.style.shape.lowercased()
        out += "  " + wrapMermaidNode(id: "root", title: rootText, shape: rootShape.isEmpty ? "rounded" : rootShape) + "\n"
        for child in sheet.root.children {
            emitMermaidNode(child, depth: 2, to: &out)
        }
        return out
    }

    private static func emitMermaidNode(_ topic: Topic, depth: Int, to out: inout String) {
        let indent = String(repeating: "  ", count: depth)
        let title = formatMermaidTitle(topic.title)
        let shape = topic.style.shape.lowercased()
        if shape == "rounded" || shape.isEmpty {
            out += "\(indent)\(title)\n"
        } else {
            out += "\(indent)\(wrapMermaidNode(id: nil, title: title, shape: shape))\n"
        }
        for child in topic.children {
            emitMermaidNode(child, depth: depth + 1, to: &out)
        }
    }

    private static func wrapMermaidNode(id: String?, title: String, shape: String) -> String {
        let prefix = id ?? ""
        switch shape {
        case "ellipse", "circle": return "\(prefix)((\(title)))"
        case "rectangle", "rect": return "\(prefix)[\(title)]"
        case "cloud": return "\(prefix)))\(title)(("
        case "hexagon": return "\(prefix){{\(title)}}"
        case "rounded", "pill": return "\(prefix)(\(title))"
        default: return prefix.isEmpty ? title : "\(prefix)(\(title))"
        }
    }

    private static func formatMermaidTitle(_ raw: String) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        let text = singleLine.isEmpty ? "Topic" : singleLine
        let needsQuote = text.contains(where: { "()[]{}\"".contains($0) })
            || text.hasPrefix("%%")
            || text.hasPrefix("::")
        if needsQuote {
            let escaped = text
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        return text
    }

    // MARK: - Low-Level String Utilities

    private static func normalizeNewlines(_ input: String) -> String {
        guard input.utf8.contains(0x0D) else { return input }
        return input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Fast pure-Swift horizontal whitespace trimmer avoiding Foundation CharacterSet bridging on ASCII lines.
    @inline(__always)
    private static func trimHorizontalWhitespace(_ s: String) -> String {
        let utf8 = s.utf8
        guard let first = utf8.first, let last = utf8.last else { return s }
        if first > 0x20 && first < 0x80 && last > 0x20 && last < 0x80 {
            return s
        }
        if (first < 0x80 && last < 0x80) {
            var start = utf8.startIndex
            var end = utf8.endIndex
            while start < end && (utf8[start] == 0x20 || utf8[start] == 0x09) {
                utf8.formIndex(after: &start)
            }
            while end > start {
                let prev = utf8.index(before: end)
                if utf8[prev] == 0x20 || utf8[prev] == 0x09 {
                    end = prev
                } else {
                    break
                }
            }
            if start == utf8.startIndex && end == utf8.endIndex { return s }
            return String(s[start..<end])
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static func stripFrontmatterIfPresent(_ lines: [String]) -> (lines: [String], lineOffset: Int) {
        var firstNonEmpty = 0
        while firstNonEmpty < lines.count && lines[firstNonEmpty].trimmingCharacters(in: .whitespaces).isEmpty {
            firstNonEmpty += 1
        }
        if firstNonEmpty < lines.count && lines[firstNonEmpty].trimmingCharacters(in: .whitespaces) == "---" {
            for i in (firstNonEmpty + 1)..<lines.count {
                if lines[i].trimmingCharacters(in: .whitespaces) == "---" {
                    let start = i + 1
                    return (start < lines.count ? Array(lines[start...]) : [], start)
                }
            }
        }
        return (lines, 0)
    }

    private static func isATXHeading(_ trimmed: String) -> (level: Int, text: String)? {
        guard trimmed.hasPrefix("#") else { return nil }
        var hashes = 0
        for c in trimmed {
            if c == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes) else { return nil }
        let after = trimmed.dropFirst(hashes)
        if after.isEmpty {
            return (hashes, "")
        }
        guard after.first == " " || after.first == "\t" else { return nil }
        return (hashes, String(after).trimmingCharacters(in: .whitespaces))
    }

    private static func stripMarkdownListPrefix(_ trimmed: String) -> String? {
        for prefix in ["- ", "* ", "+ "] {
            if trimmed.hasPrefix(prefix) { return String(trimmed.dropFirst(prefix.count)) }
        }
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex && trimmed[idx].isNumber { idx = trimmed.index(after: idx) }
        if idx > trimmed.startIndex && idx < trimmed.endIndex && trimmed[idx] == "." {
            let afterDot = trimmed.index(after: idx)
            if afterDot < trimmed.endIndex && trimmed[afterDot] == " " {
                return String(trimmed[trimmed.index(after: afterDot)...])
            }
        }
        return nil
    }

    private static func indentationWidth(of line: String) -> Int {
        var width = 0
        for c in line {
            if c == " " { width += 1 }
            else if c == "\t" { width += 4 }
            else { break }
        }
        return width
    }

    private static func parseBool(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0": return false
        default: return nil
        }
    }

    private static func unquote(_ raw: String) -> String {
        if raw.count >= 2 && ((raw.hasPrefix("\"") && raw.hasSuffix("\"")) || (raw.hasPrefix("'") && raw.hasSuffix("'"))) {
            return String(raw.dropFirst().dropLast())
        }
        return raw
    }

    private static func unwrapLatex(_ equation: String) -> String {
        if equation.hasPrefix("$$") && equation.hasSuffix("$$") && equation.count >= 4 {
            return String(equation.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if equation.hasPrefix("$") && equation.hasSuffix("$") && equation.count >= 2 && !equation.hasPrefix("$$") {
            return String(equation.dropFirst(1).dropLast(1)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return equation
    }

    private static func isISODate(_ raw: String) -> Bool {
        let parts = raw.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2 else { return false }
        return parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    private static func findTrailingParenGroup(in text: String) -> String.Index? {
        if let openRange = text.range(of: " (", options: .backwards) {
            return text.index(after: openRange.lowerBound)
        }
        if text.hasPrefix("(") {
            return text.startIndex
        }
        return nil
    }

    private static func findUnescapedIndex(of target: Character, in text: String, from start: String.Index) -> String.Index? {
        var idx = start
        var escaping = false
        while idx < text.endIndex {
            let c = text[idx]
            if escaping {
                escaping = false
            } else if c == "\\" {
                escaping = true
            } else if c == target {
                return idx
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private static func unescapeMarkdownInline(_ input: String) -> String {
        guard input.utf8.contains(0x5C) else { return input }
        var result = ""
        result.reserveCapacity(input.utf8.count)
        var escaping = false
        for c in input {
            if escaping {
                result.append(c)
                escaping = false
            } else if c == "\\" {
                escaping = true
            } else {
                result.append(c)
            }
        }
        if escaping { result.append("\\") }
        return result
    }

    private static func isSimpleHashTag(_ label: String) -> Bool {
        guard !label.isEmpty else { return false }
        var isASCIIOnly = true
        for b in label.utf8 {
            if b >= 0x80 {
                isASCIIOnly = false
                break
            }
            let valid = (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F || b == 0x2D
            if !valid { return false }
        }
        if isASCIIOnly { return true }
        return label.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-"
        }
    }

    private static func escapeMarkdownInline(_ input: String) -> String {
        // Fast UTF-8 pre-scan: skip Character array allocation when no special character is present.
        var needsEscape = false
        for b in input.utf8 {
            switch b {
            case 0x0A, 0x0D, 0x23, 0x40, 0x3A, 0x5C, 0x60, 0x2A, 0x5B, 0x5D, 0x28, 0x29, 0x3C, 0x3E, 0x7C:
                needsEscape = true
            default:
                break
            }
            if needsEscape { break }
        }
        if !needsEscape { return input }

        var result = ""
        result.reserveCapacity(input.utf8.count + 4)
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isNewline {
                result += " "
                i += 1
                continue
            }
            let atWordStart = (i == 0) || chars[i - 1].isWhitespace || chars[i - 1].isNewline
            if atWordStart && (c == "#" || c == "@") {
                result.append("\\")
                result.append(c)
                i += 1
                continue
            }
            if atWordStart && i + 3 < chars.count && (c == "d" || c == "D") {
                let slice = String(chars[i..<(i + 4)]).lowercased()
                if slice == "due:" {
                    result.append(contentsOf: chars[i..<(i + 3)])
                    result.append("\\:")
                    i += 4
                    continue
                }
            }
            if "\\`*[]()<>|".contains(c) { result.append("\\") }
            result.append(c)
            i += 1
        }
        return result
    }

    private static func isEscaped(at index: String.Index, in text: String) -> Bool {
        var count = 0
        var cursor = index
        while cursor > text.startIndex {
            cursor = text.index(before: cursor)
            if text[cursor] == "\\" {
                count += 1
            } else {
                break
            }
        }
        return count % 2 == 1
    }

    private static func findLastUnescapedIndex(of target: Character, in text: String, before end: String.Index) -> String.Index? {
        var cursor = end
        while cursor > text.startIndex {
            cursor = text.index(before: cursor)
            if text[cursor] == target && !isEscaped(at: cursor, in: text) {
                return cursor
            }
        }
        return nil
    }

    private static func isWholeQuotedString(_ text: String) -> Bool {
        guard text.count >= 2, let quote = text.first, (quote == "\"" || quote == "'") else {
            return false
        }
        var idx = text.index(after: text.startIndex)
        var escaping = false
        while idx < text.endIndex {
            let c = text[idx]
            if escaping {
                escaping = false
            } else if c == "\\" {
                escaping = true
            } else if c == quote {
                return text.index(after: idx) == text.endIndex
            }
            idx = text.index(after: idx)
        }
        return false
    }

    private static func unquoteMermaid(_ raw: String) -> String {
        guard isWholeQuotedString(raw), let quote = raw.first else {
            return raw
        }
        let inner = raw.dropFirst().dropLast()
        var result = ""
        result.reserveCapacity(inner.count)
        var escaping = false
        for c in inner {
            if escaping {
                if c == quote || c == "\\" {
                    result.append(c)
                } else {
                    result.append("\\")
                    result.append(c)
                }
                escaping = false
            } else if c == "\\" {
                escaping = true
            } else {
                result.append(c)
            }
        }
        if escaping { result.append("\\") }
        return result
    }

    private static func mermaidInnerSpansCleanly(_ inner: String, open: String, close: String) -> Bool {
        if isWholeQuotedString(inner) {
            return true
        }
        // Inverted cloud delimiters `))` / `((` and `)` / `(`
        if open.first == ")" {
            return !inner.contains(close)
        }
        // Balanced symmetric pairs: ensure no unquoted close delimiter prematurely closes the outer wrapper
        guard let openChar = open.first, let closeChar = close.first else { return true }
        var depth = 0
        var inQuote: Character? = nil
        var escaping = false
        for c in inner {
            if escaping {
                escaping = false
                continue
            }
            if c == "\\" && inQuote != nil {
                escaping = true
                continue
            }
            if let q = inQuote {
                if c == q { inQuote = nil }
                continue
            }
            if c == "\"" || c == "'" {
                inQuote = c
                continue
            }
            if c == openChar {
                depth += 1
            } else if c == closeChar {
                depth -= 1
                if depth < 0 { return false }
            }
        }
        return depth == 0
    }

    // MARK: - Base-Sheet Reconciliation Helpers

    private static func matchTopicIndices(existing: [Topic], parsed: [Topic]) -> [Int?] {
        var usedIndices: Set<Int> = []
        var matched: [Int?] = Array(repeating: nil, count: parsed.count)
        for (pIdx, pTopic) in parsed.enumerated() {
            if let eIdx = existing.indices.first(where: { !usedIndices.contains($0) && existing[$0].title == pTopic.title }) {
                usedIndices.insert(eIdx)
                matched[pIdx] = eIdx
            }
        }
        for pIdx in parsed.indices where matched[pIdx] == nil {
            if pIdx < existing.count && !usedIndices.contains(pIdx) {
                usedIndices.insert(pIdx)
                matched[pIdx] = pIdx
            }
        }
        return matched
    }

    /// Preserves existing topic styles (including shape) during Markdown live-code parsing
    /// since Markdown syntax does not represent topic box shapes.
    private static func preserveMarkdownStylesFromBase(existing: Topic, parsed: Topic) -> Topic {
        var result = parsed
        result.style = existing.style
        let matched = matchTopicIndices(existing: existing.children, parsed: parsed.children)
        result.children = parsed.children.enumerated().map { pIdx, pChild in
            if let eIdx = matched[pIdx] {
                return preserveMarkdownStylesFromBase(existing: existing.children[eIdx], parsed: pChild)
            }
            return pChild
        }
        return result
    }

    /// Reconciles a Mermaid-parsed topic tree against `baseSheet` so rich topic metadata
    /// omitted from Mermaid syntax (`notes`, `link`, `labels`, `markers`, `task`, `callout`,
    /// `equation`, `image`, `sticker`, `skeleton`, etc.) is never wiped on Mermaid live edits.
    private static func reconcileMermaidWithBase(existing: Topic, parsed: Topic) -> Topic {
        var result = parsed
        result.id = existing.id
        result.collapsed = existing.collapsed
        result.position = existing.position
        result.foreignID = existing.foreignID
        result.notes = parsed.notes.isEmpty ? existing.notes : parsed.notes
        result.link = parsed.link ?? existing.link
        result.labels = parsed.labels.isEmpty ? existing.labels : parsed.labels
        result.task = parsed.task ?? existing.task
        result.callout = parsed.callout ?? existing.callout
        result.calloutOffset = existing.calloutOffset
        result.calloutStyle = existing.calloutStyle
        result.equation = parsed.equation ?? existing.equation
        result.image = parsed.image ?? existing.image
        result.imagePlacement = parsed.imagePlacement ?? existing.imagePlacement
        result.attachmentName = parsed.attachmentName ?? existing.attachmentName
        result.attachmentResource = parsed.attachmentResource ?? existing.attachmentResource
        result.sticker = parsed.sticker ?? existing.sticker
        result.skeleton = parsed.skeleton ?? existing.skeleton
        result.extras = existing.extras

        // Preserve existing markers and append any newly parsed Mermaid `::icon(...)` markers
        var mergedMarkers = existing.markers
        for marker in parsed.markers where !mergedMarkers.contains(marker) {
            mergedMarkers.append(marker)
        }
        result.markers = mergedMarkers

        // Preserve existing style properties while applying Mermaid's authoritative shape
        var mergedStyle = existing.style
        mergedStyle.shape = parsed.style.shape
        result.style = mergedStyle

        let matched = matchTopicIndices(existing: existing.children, parsed: parsed.children)
        result.children = parsed.children.enumerated().map { pIdx, pChild in
            if let eIdx = matched[pIdx] {
                return reconcileMermaidWithBase(existing: existing.children[eIdx], parsed: pChild)
            }
            return pChild
        }
        return result
    }

    private static func escapeMarkdownLabel(_ label: String) -> String {
        escapeMarkdownInline(label).replacingOccurrences(of: ",", with: "\\,")
    }

    private static func splitUnescaped(_ text: String, separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var escaping = false
        for c in text {
            if escaping {
                current.append("\\")
                current.append(c)
                escaping = false
            } else if c == "\\" {
                escaping = true
            } else if c == separator {
                parts.append(current)
                current = ""
            } else {
                current.append(c)
            }
        }
        if escaping { current.append("\\") }
        parts.append(current)
        return parts
    }

    private static let priorityMarkerRegex = try! NSRegularExpression(pattern: #"(?<!\\)\[[Pp]([1-7])(?<!\\)\]"#)
    private static let dueTokenRegex = try! NSRegularExpression(pattern: #"(?:^|\s)due:(\d{4}-\d{2}-\d{2})(?=$|\s|[,)])"#)
    private static let assigneeTokenRegex = try! NSRegularExpression(pattern: #"(?:^|\s)@([A-Za-z0-9_\-\.]+)(?=$|\s|[,)])"#)
    private static let inlineHashTagRegex = try! NSRegularExpression(pattern: #"(?:^|\s)#([\p{L}\p{N}_\-]+)(?=$|\s)"#)

    private static func extractInlineHashTags(in input: String, onMatch: (String) -> Void) -> String {
        guard input.contains("#") else { return input }
        let ns = input as NSString
        let matches = inlineHashTagRegex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        // Compute balanced unescaped `(...)` ranges so `#tag` inside `(#tag 1, #tag 2)` is left for paren metadata parsing.
        var parenRanges: [Range<String.Index>] = []
        if input.contains("(") {
            var openStack: [String.Index] = []
            var idx = input.startIndex
            var escaping = false
            while idx < input.endIndex {
                let c = input[idx]
                if escaping {
                    escaping = false
                } else if c == "\\" {
                    escaping = true
                } else if c == "(" {
                    openStack.append(idx)
                } else if c == ")", let openIdx = openStack.popLast() {
                    parenRanges.append(openIdx..<input.index(after: idx))
                }
                idx = input.index(after: idx)
            }
        }

        let validMatches: [NSTextCheckingResult]
        if parenRanges.isEmpty {
            validMatches = matches
        } else {
            validMatches = matches.filter { match in
                guard let swiftRange = Range(match.range, in: input) else { return false }
                return !parenRanges.contains { $0.lowerBound <= swiftRange.lowerBound && swiftRange.upperBound <= $0.upperBound }
            }
        }
        guard !validMatches.isEmpty else { return input }

        for match in validMatches {
            if match.numberOfRanges > 1 {
                let captureRange = match.range(at: 1)
                if captureRange.location != NSNotFound {
                    onMatch(ns.substring(with: captureRange))
                }
            }
        }
        var mutable = input
        for match in validMatches.reversed() {
            if let swiftRange = Range(match.range, in: mutable) {
                mutable.replaceSubrange(swiftRange, with: "")
            }
        }
        return mutable
    }

    private static func extractRegexTokens(in input: String, regex: NSRegularExpression, onMatch: (String) -> Void) -> String {
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        for match in matches {
            if match.numberOfRanges > 1 {
                let captureRange = match.range(at: 1)
                if captureRange.location != NSNotFound {
                    onMatch(ns.substring(with: captureRange))
                }
            }
        }
        var mutable = input
        for match in matches.reversed() {
            if let swiftRange = Range(match.range, in: mutable) {
                mutable.replaceSubrange(swiftRange, with: "")
            }
        }
        return mutable
    }
}
