import SwiftUI
import MindMapCore

/// Holds the immutable vector path across SwiftUI redraws and tab changes.
@MainActor final class TopicEquationPreview: ObservableObject {
    struct Rendering {
        let layout: MathLayout
        let path: Path
    }
    @Published private(set) var rendering: Rendering? = nil
    private var source: String?

    init(source: String) { update(source) }

    func update(_ value: String) {
        guard value != source else { return }
        source = value
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            rendering = nil
            return
        }
        let layout = MathTypesetter.layout(value, fontSize: 22)
        rendering = Rendering(layout: layout, path: Path(MathTypesetter.path(layout)))
    }
}

/// Foundation retains block identities even though a single Text ignores them.
/// Keep its inline attributes, and give each structural block its own native row.
@MainActor final class TopicNotesPreview: ObservableObject {
    struct Block: Identifiable {
        let id: Int
        let text: AttributedString
        let heading: Int?
        let code: Bool
        let thematicBreak: Bool
        let listDepth: Int
        let quoteDepth: Int
        let marker: String?
        var table: DetailMarkdownTable? = nil
    }
    @Published private(set) var blocks: [Block] = []
    private var source: String?
    private var renderedSource: String?
    private var pendingUpdate: Task<Void, Never>?

    init(source: String) { update(source, immediately: true) }

    deinit { pendingUpdate?.cancel() }

    /// Keep initial and hidden snapshot rendering deterministic. Interactive
    /// edits coalesce before parsing the complete Markdown on the main actor.
    func update(_ value: String, immediately: Bool = false) {
        guard source != value || (immediately && pendingUpdate != nil) else { return }
        source = value
        pendingUpdate?.cancel()
        pendingUpdate = nil
        guard renderedSource != value else { return }
        if immediately || value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            render(value)
            return
        }
        pendingUpdate = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) }
            catch { return }
            guard !Task.isCancelled, let self, self.source == value else { return }
            self.pendingUpdate = nil
            self.render(value)
        }
    }

    private func render(_ value: String) {
        guard renderedSource != value else { return }
        renderedSource = value
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            blocks = []
            return
        }
        blocks = Self.parsedBlocks(value)
    }

    static func parsedBlocks(_ value: String) -> [Block] {
        guard let parsed = try? AttributedString(markdown: value, options: .init(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)) else {
            return Self.fallback(value)
        }
        var result: [Block] = []
        var tableIndexes: [Int: Int] = [:]
        var shownItems: Set<Int> = []
        var hasStructure = false
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let text = Self.preservingLineBreaks(AttributedString(parsed[range]))
            let components = Self.outerToInner(intent?.components ?? [])
            var heading: Int?, code = false, thematicBreak = false, listDepth = 0, quoteDepth = 0
            var ordered = false, itemOrdered = false, itemID: Int?, ordinal = 1
            for component in components {
                switch component.kind {
                case .header(let level): heading = level
                case .codeBlock: code = true
                case .thematicBreak: thematicBreak = true
                case .tableCell: hasStructure = true
                case .orderedList: listDepth += 1; ordered = true
                case .unorderedList: listDepth += 1; ordered = false
                case .listItem(let value):
                    itemID = component.identity; ordinal = value; itemOrdered = ordered
                case .blockQuote: quoteDepth += 1
                default: break
                }
            }
            hasStructure = hasStructure || heading != nil || code || thematicBreak || listDepth > 0 || quoteDepth > 0
            // A table is one block. Collect attributed cells before whitespace
            // filtering so empty cells still occupy their original columns.
            if let fragment = DetailMarkdownTable.Fragment(text: text, components: intent?.components ?? []) {
                hasStructure = true
                if let index = tableIndexes[fragment.tableID] {
                    result[index].table?.append(fragment)
                } else {
                    var marker: String?
                    if let itemID, shownItems.insert(itemID).inserted {
                        marker = itemOrdered ? "\(ordinal)." : "•"
                    }
                    tableIndexes[fragment.tableID] = result.count
                    result.append(Block(id: result.count, text: AttributedString(), heading: nil,
                                        code: false, thematicBreak: false, listDepth: listDepth,
                                        quoteDepth: quoteDepth, marker: marker,
                                        table: DetailMarkdownTable(fragment: fragment)))
                }
                continue
            }
            if !code && !thematicBreak && text.characters.allSatisfy({ $0.isWhitespace }) { continue }
            var marker: String?
            if let itemID, shownItems.insert(itemID).inserted {
                marker = itemOrdered ? "\(ordinal)." : "•"
            }
            result.append(Block(id: result.count, text: text, heading: heading, code: code,
                                thematicBreak: thematicBreak, listDepth: listDepth,
                                quoteDepth: quoteDepth, marker: marker))
        }
        // Plain notes retain their original single and blank lines, just as the
        // presentation notes do. Inline emphasis, links and code remain intact.
        return !hasStructure || result.isEmpty ? Self.fallback(value) : result
    }

    private static func preservingLineBreaks(_ text: AttributedString) -> AttributedString {
        var result = AttributedString()
        for run in text.runs {
            if var intent = run.inlinePresentationIntent,
               intent.contains(.softBreak) || intent.contains(.lineBreak) {
                let original = String(text[run.range].characters)
                var newline = AttributedString(original.contains("\n") ? original : "\n")
                newline.setAttributes(run.attributes)
                intent.remove(.softBreak)
                intent.insert(.lineBreak)
                newline.inlinePresentationIntent = intent
                result.append(newline)
            } else {
                result.append(AttributedString(text[run.range]))
            }
        }
        return result
    }

    private static func outerToInner(_ components: [PresentationIntent.IntentType]) -> [PresentationIntent.IntentType] {
        func isLeaf(_ component: PresentationIntent.IntentType) -> Bool {
            switch component.kind {
            case .paragraph, .header, .codeBlock, .thematicBreak, .tableCell: return true
            default: return false
            }
        }
        if let first = components.first, isLeaf(first) { return Array(components.reversed()) }
        if let last = components.last, isLeaf(last) { return components }
        return []
    }

    private static func fallback(_ value: String) -> [Block] {
        let text = (try? AttributedString(markdown: value, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value)
        return [Block(id: 0, text: text, heading: nil, code: false, thematicBreak: false,
                      listDepth: 0, quoteDepth: 0, marker: nil)]
    }
}
