import Foundation
import CoreGraphics
import CoreFoundation
import PDFKit
import AppKit
import SwiftUI
import Combine
import MarginCore

// MARK: - Cloze / Emphasis Markup Engine (`{{c1::answer::hint}}`)

public struct ParsedClozeToken: Identifiable, Hashable, Sendable {
    public var id: String
    public var clozeIndex: Int
    public var answer: String
    public var hint: String?
    public var fullMatchRange: NSRange

    public init(
        id: String = UUID().uuidString,
        clozeIndex: Int,
        answer: String,
        hint: String? = nil,
        fullMatchRange: NSRange
    ) {
        self.id = id
        self.clozeIndex = clozeIndex
        self.answer = answer
        self.hint = hint
        self.fullMatchRange = fullMatchRange
    }
}

public enum ClozeMarkupEngine {
    public static let canonicalTokenPattern = #"\{\{[cC](\d+)::((?:(?!::|\}\}).)+)(?:::([^{}]*))?\}\}"#
    private static let compiledTokenRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: canonicalTokenPattern, options: [.dotMatchesLineSeparators]
    )

    /// Computes the next sequential Cloze index (`c1`, `c2`, ...) across inline `{{cN::...}}` tokens and `ClozeSpan`s.
    public static func nextClozeIndex(in text: String, spans: [ClozeSpan] = []) -> Int {
        MarginWorkspaceStore.nextClozeIndex(in: text, existingSpans: spans)
    }

    /// Parses all `{{cN::answer}}` and `{{cN::answer::hint}}` tokens in `markup` (case-insensitive `c`/`C`, preserving single colons inside answers).
    public static func parseTokens(in markup: String) -> [ParsedClozeToken] {
        guard (markup.contains("{{c") || markup.contains("{{C")),
              let regex = compiledTokenRegex else { return [] }
        let ns = markup as NSString
        let matches = regex.matches(in: markup, range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { m in
            guard m.numberOfRanges >= 3 else { return nil }
            let idxStr = ns.substring(with: m.range(at: 1))
            let ans = ns.substring(with: m.range(at: 2))
            let rawHint: String? = (m.numberOfRanges >= 4 && m.range(at: 3).location != NSNotFound)
                ? ns.substring(with: m.range(at: 3))
                : nil
            let hint = (rawHint?.isEmpty == false) ? rawHint : nil
            return ParsedClozeToken(
                clozeIndex: max(1, Int(idxStr) ?? 1),
                answer: ans,
                hint: hint,
                fullMatchRange: m.range
            )
        }
    }

    private static func firstFreeUnclozedSegmentRange(in rawText: String, blocked: [NSRange]) -> NSRange? {
        let ns = rawText as NSString
        guard ns.length > 0 else { return nil }
        let sortedBlocked = blocked.sorted { $0.location < $1.location }
        if sortedBlocked.isEmpty {
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let r = ns.range(of: trimmed)
            return r.location != NSNotFound ? r : NSRange(location: 0, length: ns.length)
        }
        let trimSet = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(CharacterSet(charactersIn: "，。；：！？、（）【】「」《》"))
        var freeSegments: [NSRange] = []
        var cursor = 0
        for b in sortedBlocked {
            if b.location > cursor {
                freeSegments.append(NSRange(location: cursor, length: b.location - cursor))
            }
            cursor = max(cursor, b.location + b.length)
        }
        if cursor < ns.length {
            freeSegments.append(NSRange(location: cursor, length: ns.length - cursor))
        }
        for seg in freeSegments {
            let rawSeg = ns.substring(with: seg)
            let cleaned = rawSeg.trimmingCharacters(in: trimSet)
            if !cleaned.isEmpty {
                let subRange = (rawSeg as NSString).range(of: cleaned)
                if subRange.location != NSNotFound {
                    return NSRange(location: seg.location + subRange.location, length: subRange.length)
                }
            }
        }
        return nil
    }

    /// Wraps an unclozed target substring (or next unclozed segment if `substring == nil`) in `{{cN::...}}` emphasis/cloze syntax,
    /// updating both `Excerpt` (`clozeSpans`, `isEmphasis`) and its linked `MindMapNode` in `MarginDatabase` without ever nesting `{{c1::{{c2::...}}}}`.
    @discardableResult
    public static func applyCloze(
        excerptID: String,
        substring: String? = nil,
        hint: String? = nil,
        clozeIndex: Int? = nil,
        database: MarginDatabase
    ) throws -> Excerpt? {
        guard var excerpt = database.getExcerpt(id: excerptID) else { return nil }
        let cleanHint = hint?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedHint = (cleanHint?.isEmpty == false) ? cleanHint : nil
        let hintSuffix = normalizedHint.map { "::\($0)" } ?? ""

        let hasInlineMarkup = excerpt.text.contains("{{")
        if hasInlineMarkup && !excerpt.clozeSpans.isEmpty {
            excerpt.text = excerpt.effectiveClozeMarkup
            excerpt.clozeSpans.removeAll()
        }

        let baseText = excerpt.text
        let ns = baseText as NSString
        guard ns.length > 0 else { return excerpt }

        let nextIdx = clozeIndex ?? nextClozeIndex(
            in: hasInlineMarkup ? excerpt.text : excerpt.effectiveClozeMarkup,
            spans: hasInlineMarkup ? [] : excerpt.clozeSpans
        )

        var chosenTarget: String? = nil
        var didMutateCloze = false

        if let sub = substring?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty {
            if let unclozedRange = MarginWorkspaceStore.findUnclozedRange(
                of: sub,
                in: baseText,
                existingSpans: hasInlineMarkup ? [] : excerpt.clozeSpans
            ) {
                let matchedTarget = ns.substring(with: unclozedRange)
                chosenTarget = matchedTarget
                if hasInlineMarkup {
                    let token = "{{c\(nextIdx)::\(matchedTarget)\(hintSuffix)}}"
                    excerpt.text = ns.replacingCharacters(in: unclozedRange, with: token)
                } else {
                    excerpt.clozeSpans.append(ClozeSpan(
                        clozeIndex: nextIdx,
                        location: unclozedRange.location,
                        length: unclozedRange.length,
                        answerText: matchedTarget,
                        hint: normalizedHint
                    ))
                }
                didMutateCloze = true
            }
        } else {
            let blocked = MarginWorkspaceStore.blockedClozeRanges(
                in: baseText,
                existingSpans: hasInlineMarkup ? [] : excerpt.clozeSpans
            )
            // Whole-excerpt emphasis/cloze ("设为重点挖空 {{c1::…}}" / ⇧⌘C without a substring) wraps the trimmed text only when no cloze exists yet; if the excerpt already contains clozes, stay idempotent without nesting or clozing connector words.
            if blocked.isEmpty, let freeRange = firstFreeUnclozedSegmentRange(in: baseText, blocked: []) {
                let segTarget = ns.substring(with: freeRange)
                chosenTarget = segTarget
                if hasInlineMarkup {
                    let token = "{{c\(nextIdx)::\(segTarget)\(hintSuffix)}}"
                    excerpt.text = ns.replacingCharacters(in: freeRange, with: token)
                } else {
                    excerpt.clozeSpans.append(ClozeSpan(
                        clozeIndex: nextIdx,
                        location: freeRange.location,
                        length: freeRange.length,
                        answerText: segTarget,
                        hint: normalizedHint
                    ))
                }
                didMutateCloze = true
            }
        }

        excerpt.isEmphasis = true
        excerpt.updatedAt = Date()

        try database.inTransaction {
            try database.upsertExcerpt(excerpt)
            if let nodeID = excerpt.linkedNodeID, var node = database.getNode(id: nodeID) {
                var nodeChanged = false
                if didMutateCloze, let target = chosenTarget {
                    let token = "{{c\(nextIdx)::\(target)\(hintSuffix)}}"
                    if node.bodyText.isEmpty {
                        node.bodyText = excerpt.effectiveClozeMarkup
                        nodeChanged = true
                    } else if let nsRange = MarginWorkspaceStore.findUnclozedRange(of: target, in: node.bodyText),
                              let swiftRange = Range(nsRange, in: node.bodyText) {
                        node.bodyText.replaceSubrange(swiftRange, with: token)
                        nodeChanged = true
                    }
                } else if !node.bodyText.contains("{{") && excerpt.effectiveClozeMarkup.contains("{{") {
                    let plainExcerpt = renderDisplayString(
                        from: excerpt.effectiveClozeMarkup, maskUnrevealed: false
                    )
                    // Repeating whole-excerpt emphasis must preserve a card body
                    // the reader independently rewrote after creating the excerpt.
                    if node.bodyText.isEmpty || node.bodyText == plainExcerpt {
                        node.bodyText = excerpt.effectiveClozeMarkup
                        nodeChanged = true
                    }
                }
                if nodeChanged {
                    node.updatedAt = Date()
                    try database.upsertNode(node)
                }
            }
        }
        return excerpt
    }

    /// Strips `{{cN::answer::hint}}` back to clean readable plain text while optionally masking unrevealed clozes.
    public static func renderDisplayString(
        from markup: String,
        maskUnrevealed: Bool,
        revealedIndices: Set<Int> = []
    ) -> String {
        let tokens = parseTokens(in: markup)
        guard !tokens.isEmpty else { return markup }
        var output = markup as NSString
        for token in tokens.sorted(by: { $0.fullMatchRange.location > $1.fullMatchRange.location }) {
            let replacement: String
            if maskUnrevealed && !revealedIndices.contains(token.clozeIndex) {
                let label = token.hint ?? "…"
                replacement = "[c\(token.clozeIndex): \(label)]"
            } else {
                replacement = token.answer
            }
            output = output.replacingCharacters(in: token.fullMatchRange, with: replacement) as NSString
        }
        return output as String
    }
}

// MARK: - Multi-Format Hierarchical Table of Contents (TOC) Engine & MindMap Importer

public enum DocumentTOCEdit: Sendable {
    case rename(itemID: String, title: String)
    /// Removes the selected item and its complete subtree.
    case delete(itemID: String)
    /// Moves the subtree under its previous sibling.
    case indent(itemID: String)
    /// Moves the subtree immediately after its parent, retaining other siblings' parents.
    case outdent(itemID: String)
    /// A nil parent inserts at the root. Siblings are ordered by page, preserving ties.
    case insert(title: String, pageIndex: Int, parentID: String?)
}

public enum DocumentTOCEditError: LocalizedError, Sendable {
    case unsupportedDocumentFormat
    case emptyTitle
    case invalidPageIndex
    case itemNotFound(String)
    case cannotIndent
    case cannotOutdent
    case invalidHierarchy
    case persistenceFailed
    case invalidReaderOwner
    /// The outline was saved; only registration in the GUI undo history failed.
    case undoRegistrationFailed(reason: String)

    public var persistenceSucceeded: Bool {
        if case .undoRegistrationFailed = self { return true }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .unsupportedDocumentFormat: return "仅 PDF 文档支持编辑目录"
        case .emptyTitle: return "请输入目录标题"
        case .invalidPageIndex: return "目录页码超出当前文档范围"
        case .itemNotFound: return "目录项已不存在，请刷新后重试"
        case .cannotIndent: return "当前目录项没有可作为父项的前一同级目录"
        case .cannotOutdent: return "顶层目录不能继续减少缩进"
        case .invalidHierarchy: return "目录结构无效，请重新读取目录"
        case .persistenceFailed: return "目录保存失败，请重试"
        case .invalidReaderOwner: return "请在所属的文档或学习集阅读视图中编辑目录"
        case .undoRegistrationFailed(let reason): return "目录已保存，但未能记录撤销：\(reason)"
        }
    }
}

public enum DocumentTOCEngine {
    /// For each chapter find the next sibling or ancestor that starts on a later page.
    /// The nearest-greater-page stack handles repeated pages and manually reordered entries.
    public static func chapterPageRanges(in items: [TOCItem], pageCount: Int) -> [String: ClosedRange<Int>] {
        guard pageCount > 0 else { return [:] }
        var pending = items.reversed().map { (item: $0, depth: 0) }
        var rows: [(id: String, page: Int, depth: Int)] = []
        while let (item, depth) = pending.popLast() {
            rows.append((item.id, item.pageIndex, depth))
            for child in item.children.reversed() { pending.append((child, depth + 1)) }
        }
        var result: [String: ClosedRange<Int>] = [:]
        for level in Set(rows.map(\.depth)) {
            var laterPages: [Int] = []
            for row in rows.reversed() where row.depth <= level {
                while let near = laterPages.last, near <= row.page { laterPages.removeLast() }
                if row.depth == level && (0..<pageCount).contains(row.page) {
                    result[row.id] = row.page...(min(pageCount, laterPages.last ?? pageCount) - 1)
                }
                laterPages.append(row.page)
            }
        }
        return result
    }

    public static func chapterPageRange(for itemID: String, in items: [TOCItem], pageCount: Int) -> ClosedRange<Int>? {
        chapterPageRanges(in: items, pageCount: pageCount)[itemID]
    }

    private struct VirtualTOCEnvelope: Codable {
        let version: Int
        let items: [TOCItem]
    }

    private static func customTOCKey(for documentID: String) -> String {
        "custom_toc.\(documentID)"
    }

    /// Shared persistence contract: {"version":1,"items":[TOCItem]}.
    /// An empty items array is a deliberate empty outline, not an absent override.
    public static func virtualTOCKey(for documentID: String) -> String {
        MarginDocumentTOCResolver.virtualTOCKey(for: documentID)
    }

    public static func bookmarkNoteKey(documentID: String, pageIndex: Int) -> String {
        MarginDocumentTOCResolver.bookmarkNoteKey(documentID: documentID, pageIndex: pageIndex)
    }

    /// Applies workspace-only edits to a cached source outline without reopening the file.
    /// Legacy custom entries remain readable for every document format.
    public static func resolveTOC(
        sourceItems: [TOCItem],
        for document: MarginDocument,
        database: MarginDatabase
    ) -> [TOCItem] {
        MarginDocumentTOCResolver.resolve(
            sourceItems: sourceItems,
            for: document,
            database: database
        )
    }

    /// Saves the complete virtual PDF outline. Source PDF outline data is never changed.
    @discardableResult
    public static func applyTOCEdit(
        _ edit: DocumentTOCEdit,
        to document: MarginDocument,
        sourceItems: [TOCItem],
        database: MarginDatabase
    ) throws -> [TOCItem] {
        try applyTOCEdits([edit], to: document, sourceItems: sourceItems, database: database)
    }

    /// Applies edits in caller order and persists the resulting outline exactly once.
    /// A failed edit rolls back the entire batch; an empty batch only resolves the outline.
    /// For selected sibling subtrees, indent in display order and outdent in reverse order.
    /// Callers should omit descendants whose selected ancestor already moves or is deleted.
    @discardableResult
    public static func applyTOCEdits(
        _ edits: [DocumentTOCEdit],
        to document: MarginDocument,
        sourceItems: [TOCItem],
        database: MarginDatabase
    ) throws -> [TOCItem] {
        guard !edits.isEmpty else {
            return resolveTOC(sourceItems: sourceItems, for: document, database: database)
        }
        guard document.format == .pdf else {
            throw DocumentTOCEditError.unsupportedDocumentFormat
        }
        return try database.inTransaction {
            var items = resolveTOC(sourceItems: sourceItems, for: document, database: database)
            try validateTOCIdentities(items)
            for edit in edits {
                try applyTOCEditToItems(edit, items: &items, document: document)
            }
            let normalized = normalizedTOCItems(items, for: document)
            try persistVirtualTOCItems(normalized, documentID: document.id, database: database)
            return normalized
        }
    }

    @MainActor
    @discardableResult
    public static func applyTOCEdit(
        _ edit: DocumentTOCEdit,
        to document: MarginDocument,
        sourceItems: [TOCItem],
        store: MarginWorkspaceStore
    ) throws -> [TOCItem] {
        try applyTOCEdits([edit], to: document, sourceItems: sourceItems, store: store)
    }

    /// Registers one undo entry only after the entire batch commits.
    /// Empty batches neither change workspace state nor create history.
    @MainActor
    @discardableResult
    public static func applyTOCEdits(
        _ edits: [DocumentTOCEdit],
        to document: MarginDocument,
        sourceItems: [TOCItem],
        store: MarginWorkspaceStore
    ) throws -> [TOCItem] {
        guard !edits.isEmpty else {
            return resolveTOC(sourceItems: sourceItems, for: document, database: store.database)
        }
        return try performStoreTOCChange(for: document, store: store) { database in
            try applyTOCEdits(
                edits,
                to: document,
                sourceItems: sourceItems,
                database: database
            )
        }
    }

    private static func applyTOCEditToItems(
        _ edit: DocumentTOCEdit,
        items: inout [TOCItem],
        document: MarginDocument
    ) throws {
        switch edit {
        case .rename(let itemID, let title):
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { throw DocumentTOCEditError.emptyTitle }
            let path = try requiredTOCPath(itemID: itemID, in: items)
            guard let index = path.last else { throw DocumentTOCEditError.invalidHierarchy }
            try updateTOCSiblings(&items, at: path.dropLast()) { siblings in
                siblings[index].title = cleanTitle
            }

        case .delete(let itemID):
            let path = try requiredTOCPath(itemID: itemID, in: items)
            guard let index = path.last else { throw DocumentTOCEditError.invalidHierarchy }
            try updateTOCSiblings(&items, at: path.dropLast()) { siblings in
                siblings.remove(at: index)
            }

        case .indent(let itemID):
            let path = try requiredTOCPath(itemID: itemID, in: items)
            guard let index = path.last, index > 0 else {
                throw DocumentTOCEditError.cannotIndent
            }
            try updateTOCSiblings(&items, at: path.dropLast()) { siblings in
                let movingItem = siblings.remove(at: index)
                siblings[index - 1].children.append(movingItem)
            }

        case .outdent(let itemID):
            let path = try requiredTOCPath(itemID: itemID, in: items)
            guard path.count > 1, let childIndex = path.last else {
                throw DocumentTOCEditError.cannotOutdent
            }
            let parentPath = path.dropLast()
            guard let parentIndex = parentPath.last else {
                throw DocumentTOCEditError.invalidHierarchy
            }
            try updateTOCSiblings(&items, at: parentPath.dropLast()) { siblings in
                let movingItem = siblings[parentIndex].children.remove(at: childIndex)
                siblings.insert(movingItem, at: parentIndex + 1)
            }

        case .insert(let title, let pageIndex, let parentID):
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { throw DocumentTOCEditError.emptyTitle }
            guard pageIndex >= 0, pageIndex < max(1, document.pageCount) else {
                throw DocumentTOCEditError.invalidPageIndex
            }
            let item = TOCItem(title: cleanTitle, pageIndex: pageIndex)
            let parentPath: [Int]
            if let parentID {
                parentPath = try requiredTOCPath(itemID: parentID, in: items)
            } else {
                parentPath = []
            }
            try updateTOCSiblings(&items, at: parentPath[...]) { siblings in
                siblings.append(item)
                siblings = sortedTOCItemsByPage(siblings)
            }
        }
    }

    /// Pass native-only items (loadSourceTOC with includeHeuristicFallback: false).
    /// Persisting even an empty native tree prevents old custom entries from reappearing.
    @discardableResult
    public static func resetTOC(
        for document: MarginDocument,
        nativeItems: [TOCItem],
        database: MarginDatabase
    ) throws -> [TOCItem] {
        guard document.format == .pdf else {
            throw DocumentTOCEditError.unsupportedDocumentFormat
        }
        return try database.inTransaction {
            let normalized = normalizedTOCItems(nativeItems, for: document)
            try persistVirtualTOCItems(normalized, documentID: document.id, database: database)
            return normalized
        }
    }

    @MainActor
    @discardableResult
    public static func resetTOC(
        for document: MarginDocument,
        nativeItems: [TOCItem],
        store: MarginWorkspaceStore
    ) throws -> [TOCItem] {
        try performStoreTOCChange(for: document, store: store) { database in
            try resetTOC(
                for: document,
                nativeItems: nativeItems,
                database: database
            )
        }
    }

    /// UI entry points call this outside caller-owned transactions, so history is
    /// registered only after the complete write transaction has committed.
    @MainActor
    private static func performStoreTOCChange(
        for document: MarginDocument,
        store: MarginWorkspaceStore,
        mutation: (MarginDatabase) throws -> [TOCItem]
    ) throws -> [TOCItem] {
        let database = store.database
        let key = virtualTOCKey(for: document.id)
        let change = try database.inTransaction {
            try validateStoreTOCOwner(for: document, store: store)
            let beforeValue = database.getSetting(forKey: key)
            let items = try mutation(database)
            let afterValue = database.getSetting(forKey: key)
            return (items: items, beforeValue: beforeValue, afterValue: afterValue)
        }

        // A history failure cannot undo a committed write or overwrite a newer edit.
        // Publishing on both paths makes readers resolve the actual persisted tree.
        defer { store.contentMutationRevision &+= 1 }
        do {
            try MarginUndoManager.shared.recordDocumentTOCChange(
                in: store,
                documentID: document.id,
                beforeValue: change.beforeValue,
                afterValue: change.afterValue,
                actionName: "编辑目录"
            )
        } catch {
            throw DocumentTOCEditError.undoRegistrationFailed(reason: error.localizedDescription)
        }
        return change.items
    }

    @MainActor
    private static func validateStoreTOCOwner(
        for document: MarginDocument,
        store: MarginWorkspaceStore
    ) throws {
        guard let storedDocument = store.database.getDocument(id: document.id),
              !storedDocument.isTrashed, storedDocument.format == .pdf,
              storedDocument.filePath == document.filePath else {
            throw DocumentTOCEditError.invalidReaderOwner
        }
        switch store.activeRoute {
        case .documentReader(let documentID):
            guard documentID == document.id, store.activeDocument?.id == documentID,
                  store.activeDocument?.isTrashed == false else {
                throw DocumentTOCEditError.invalidReaderOwner
            }
        case .studySet(let studySetID):
            guard store.activeStudySet?.id == studySetID,
                  store.activeStudySet?.isTrashed == false,
                  let studySet = store.database.getStudySet(id: studySetID),
                  !studySet.isTrashed, studySet.documentIDs.contains(document.id) else {
                throw DocumentTOCEditError.invalidReaderOwner
            }
        case .library, .reviewDeck:
            throw DocumentTOCEditError.invalidReaderOwner
        }
    }

    private static func loadVirtualTOCItems(
        documentID: String,
        database: MarginDatabase
    ) -> [TOCItem]? {
        guard let json = database.getSetting(forKey: virtualTOCKey(for: documentID)),
              let data = json.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(VirtualTOCEnvelope.self, from: data),
              envelope.version == 1 else { return nil }
        return envelope.items
    }

    private static func persistVirtualTOCItems(
        _ items: [TOCItem],
        documentID: String,
        database: MarginDatabase
    ) throws {
        try validateTOCIdentities(items)
        let data = try JSONEncoder().encode(VirtualTOCEnvelope(version: 1, items: items))
        guard let json = String(data: data, encoding: .utf8) else {
            throw DocumentTOCEditError.persistenceFailed
        }
        let key = virtualTOCKey(for: documentID)
        database.setSetting(json, forKey: key)
        guard database.getSetting(forKey: key) == json else {
            throw DocumentTOCEditError.persistenceFailed
        }
    }

    private static func persistLegacyCustomTOCItems(
        _ items: [TOCItem],
        documentID: String,
        database: MarginDatabase
    ) throws {
        let data = try JSONEncoder().encode(items)
        guard let json = String(data: data, encoding: .utf8) else {
            throw DocumentTOCEditError.persistenceFailed
        }
        let key = customTOCKey(for: documentID)
        database.setSetting(json, forKey: key)
        guard database.getSetting(forKey: key) == json else {
            throw DocumentTOCEditError.persistenceFailed
        }
    }

    private static func validateTOCIdentities(_ items: [TOCItem]) throws {
        var pending = items
        var seen = Set<String>()
        while let item = pending.popLast() {
            guard !item.id.isEmpty, seen.insert(item.id).inserted else {
                throw DocumentTOCEditError.invalidHierarchy
            }
            pending.append(contentsOf: item.children)
        }
    }

    private static func clampedTOCPageIndex(_ pageIndex: Int, pageCount: Int) -> Int {
        guard pageIndex != NSNotFound else { return 0 }
        return min(max(0, pageIndex), max(1, pageCount) - 1)
    }

    private static func normalizedTOCItems(
        _ items: [TOCItem],
        for document: MarginDocument,
        depth: Int = 0
    ) -> [TOCItem] {
        items.map { item in
            var normalized = item
            normalized.level = depth
            normalized.pageIndex = clampedTOCPageIndex(item.pageIndex, pageCount: document.pageCount)
            normalized.children = normalizedTOCItems(item.children, for: document, depth: depth + 1)
            return normalized
        }
    }

    private static func sortedTOCItemsByPage(_ items: [TOCItem]) -> [TOCItem] {
        items.enumerated().sorted { lhs, rhs in
            if lhs.element.pageIndex == rhs.element.pageIndex { return lhs.offset < rhs.offset }
            return lhs.element.pageIndex < rhs.element.pageIndex
        }.map { $0.element }
    }

    private static func requiredTOCPath(itemID: String, in items: [TOCItem]) throws -> [Int] {
        guard let path = tocPath(itemID: itemID, in: items) else {
            throw DocumentTOCEditError.itemNotFound(itemID)
        }
        return path
    }

    private static func tocPath(itemID: String, in items: [TOCItem]) -> [Int]? {
        for (index, item) in items.enumerated() {
            if item.id == itemID { return [index] }
            if let nested = tocPath(itemID: itemID, in: item.children) {
                return [index] + nested
            }
        }
        return nil
    }

    private static func updateTOCSiblings(
        _ items: inout [TOCItem],
        at parentPath: ArraySlice<Int>,
        edit: (inout [TOCItem]) throws -> Void
    ) throws {
        guard let index = parentPath.first else {
            try edit(&items)
            return
        }
        guard items.indices.contains(index) else { throw DocumentTOCEditError.invalidHierarchy }
        try updateTOCSiblings(&items[index].children, at: parentPath.dropFirst(), edit: edit)
    }

    private static func removingTOCItem(_ itemID: String, from items: [TOCItem]) -> [TOCItem] {
        items.compactMap { item in
            guard item.id != itemID else { return nil }
            var retained = item
            retained.children = removingTOCItem(itemID, from: item.children)
            return retained
        }
    }

    /// Loads source headings with stable identities, without reading or mutating workspace state.
    public static func loadSourceTOC(
        for document: MarginDocument,
        includeHeuristicFallback: Bool = true
    ) -> [TOCItem] {
        guard !Task.isCancelled else { return [] }
        var source = extractNativeTOC(filePath: document.filePath, format: document.format)
        if source.isEmpty && includeHeuristicFallback && !Task.isCancelled {
            source = extractHeuristicTOC(filePath: document.filePath, format: document.format)
        }
        guard !Task.isCancelled else { return [] }

        func stableItems(_ items: [TOCItem], parentPath: String) -> [TOCItem] {
            items.enumerated().map { index, item in
                let path = parentPath.isEmpty ? String(index) : "\(parentPath).\(index)"
                var stableItem = item
                stableItem.id = "source-toc:\(document.id):\(path)"
                stableItem.children = stableItems(item.children, parentPath: path)
                return stableItem
            }
        }
        return stableItems(source, parentPath: "")
    }

    /// Loads merged TOC items (native headings + persistent user-created entries).
    public static func loadTOC(
        for document: MarginDocument,
        database: MarginDatabase,
        includeHeuristicFallback: Bool = true
    ) -> [TOCItem] {
        let source = loadSourceTOC(
            for: document,
            includeHeuristicFallback: includeHeuristicFallback
        )
        return resolveTOC(sourceItems: source, for: document, database: database)
    }

    /// Extracts native embedded TOC (`PDFOutline` for PDF, `#` headings for Markdown).
    public static func extractNativeTOC(filePath: String, format: DocumentFormat? = nil) -> [TOCItem] {
        let url = URL(fileURLWithPath: (filePath as NSString).expandingTildeInPath)
        let fmt = format ?? DocumentFormat.detect(from: url)

        switch fmt {
        case .pdf:
            guard let pdf = PDFDocument(url: url), let root = pdf.outlineRoot else { return [] }
            func walk(_ outline: PDFOutline, level: Int) -> [TOCItem] {
                var items: [TOCItem] = []
                for i in 0..<outline.numberOfChildren {
                    guard !Task.isCancelled else { return [] }
                    guard let child = outline.child(at: i) else { continue }
                    let destPage = child.destination?.page
                        ?? (child.action as? PDFActionGoTo)?.destination.page
                    let rawPageIndex = destPage.map { pdf.index(for: $0) } ?? 0
                    let pageIdx = clampedTOCPageIndex(rawPageIndex, pageCount: pdf.pageCount)
                    let rawLabel = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    items.append(TOCItem(
                        title: rawLabel.isEmpty ? "章节 \(i + 1)" : rawLabel,
                        pageIndex: pageIdx,
                        level: level,
                        children: walk(child, level: level + 1)
                    ))
                }
                return items
            }
            return walk(root, level: 0)

        case .markdown:
            // Plain .txt documents share the text surface but have no Markdown outline.
            // Use the same decoding contract as the live reader, including UTF-16/BOM.
            guard url.pathExtension.lowercased() != "txt", !Task.isCancelled,
                  let content = try? UniversalDocumentConverter.decodeText(at: url),
                  !Task.isCancelled else { return [] }
            return parseMarkdownHeadings(content)

        case .epub:
            return NativeEPUBParser.parseBook(at: url)?.toc ?? []

        case .image, .media:
            return []
        }
    }

    /// MarginNote 4 "智能构建目录结构（端侧离线）" equivalent:
    /// Scans PDF pages for numbered academic headings (`第X章`, `Chapter N`, `1.`, `1.1 `, `一、`) and prominent title lines.
    public static func extractHeuristicTOC(filePath: String, format: DocumentFormat? = nil) -> [TOCItem] {
        let url = URL(fileURLWithPath: (filePath as NSString).expandingTildeInPath)
        let fmt = format ?? DocumentFormat.detect(from: url)
        guard fmt == .pdf, let pdf = PDFDocument(url: url) else { return [] }

        let maxScanPages = min(pdf.pageCount, 520)
        let chapterRegex = try? NSRegularExpression(
            pattern: #"^(?:第[一二三四五六七八九十百零\d]+[章节篇部]|Chapter\s+\d+|CHAPTER\s+\d+|Part\s+[IVX\d]+|[一二三四五六七八九十]+、)"#
        )
        let subSecRegex = try? NSRegularExpression(
            pattern: #"^(\d+(?:\.\d+){0,2})\s+[A-Za-z\u4e00-\u9fa5]"#
        )

        var flat: [(title: String, pageIndex: Int, level: Int)] = []
        var seenTitles = Set<String>()

        for pageIdx in 0..<maxScanPages {
            guard !Task.isCancelled else { return [] }
            guard let raw = pdf.page(at: pageIdx)?.string else { continue }
            let lines = raw
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            for (lineOrdinal, line) in lines.prefix(18).enumerated() {
                guard line.count >= 2 && line.count <= 68 else { continue }
                let ns = line as NSString
                let fullRange = NSRange(location: 0, length: ns.length)

                var detectedLevel: Int? = nil
                if let r = chapterRegex, r.firstMatch(in: line, range: fullRange) != nil {
                    detectedLevel = 0
                } else if let r = subSecRegex, let m = r.firstMatch(in: line, range: fullRange) {
                    let numToken = ns.substring(with: m.range(at: 1))
                    let dotCount = numToken.filter { $0 == "." }.count
                    detectedLevel = min(2, dotCount)
                } else if pageIdx == 0 && lineOrdinal == 0 && line.count <= 48 {
                    detectedLevel = 0
                }

                if let level = detectedLevel {
                    let dedupKey = line.lowercased()
                    if !seenTitles.contains(dedupKey) {
                        seenTitles.insert(dedupKey)
                        flat.append((line, pageIdx, level))
                    }
                }
            }
        }

        return buildTreeFromFlatLevels(flat)
    }

    /// Compatibility entry point. New callers should use applyTOCEdit to receive save errors.
    /// A missing or non-PDF document is not edited; old non-PDF entries remain readable.
    @discardableResult
    public static func addCustomTOCItem(
        documentID: String,
        title: String,
        pageIndex: Int,
        level: Int = 0,
        database: MarginDatabase
    ) -> TOCItem {
        let document = database.getDocument(id: documentID)
        let safePage = clampedTOCPageIndex(pageIndex, pageCount: document?.pageCount ?? Int.max)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = TOCItem(
            title: cleanTitle.isEmpty ? "自定义章节 · P.\(safePage + 1)" : cleanTitle,
            pageIndex: safePage,
            level: max(0, level)
        )
        guard let document, document.format == .pdf else { return item }
        do {
            if var overridden = loadVirtualTOCItems(documentID: documentID, database: database) {
                overridden.append(item)
                let normalized = normalizedTOCItems(sortedTOCItemsByPage(overridden), for: document)
                try persistVirtualTOCItems(normalized, documentID: documentID, database: database)
            }
            var existing = loadCustomTOCItems(documentID: documentID, database: database)
            existing.append(item)
            try persistLegacyCustomTOCItems(
                sortedTOCItemsByPage(existing),
                documentID: documentID,
                database: database
            )
        } catch {
            // Keep the historical nonthrowing signature; applyTOCEdit exposes the error.
        }
        return item
    }

    @MainActor
    @discardableResult
    public static func addCustomTOCItem(
        documentID: String,
        title: String,
        pageIndex: Int,
        level: Int = 0,
        store: MarginWorkspaceStore
    ) -> TOCItem {
        let beforeCustom = store.database.getSetting(forKey: customTOCKey(for: documentID))
        let beforeVirtual = store.database.getSetting(forKey: virtualTOCKey(for: documentID))
        let created = addCustomTOCItem(
            documentID: documentID,
            title: title,
            pageIndex: pageIndex,
            level: level,
            database: store.database
        )
        if beforeCustom != store.database.getSetting(forKey: customTOCKey(for: documentID))
            || beforeVirtual != store.database.getSetting(forKey: virtualTOCKey(for: documentID)) {
            store.contentMutationRevision &+= 1
        }
        return created
    }

    public static func deleteCustomTOCItem(
        documentID: String,
        itemID: String,
        database: MarginDatabase
    ) {
        guard let document = database.getDocument(id: documentID), document.format == .pdf else { return }
        do {
            if let overridden = loadVirtualTOCItems(documentID: documentID, database: database) {
                let retained = removingTOCItem(itemID, from: overridden)
                if retained != overridden {
                    try persistVirtualTOCItems(
                        normalizedTOCItems(retained, for: document),
                        documentID: documentID,
                        database: database
                    )
                }
            }
            let existing = loadCustomTOCItems(documentID: documentID, database: database)
            let retained = removingTOCItem(itemID, from: existing)
            if retained != existing {
                try persistLegacyCustomTOCItems(retained, documentID: documentID, database: database)
            }
        } catch {
            // Keep the historical nonthrowing signature; applyTOCEdit exposes the error.
        }
    }

    @MainActor
    public static func deleteCustomTOCItem(
        documentID: String,
        itemID: String,
        store: MarginWorkspaceStore
    ) {
        let beforeCustom = store.database.getSetting(forKey: customTOCKey(for: documentID))
        let beforeVirtual = store.database.getSetting(forKey: virtualTOCKey(for: documentID))
        deleteCustomTOCItem(documentID: documentID, itemID: itemID, database: store.database)
        if beforeCustom != store.database.getSetting(forKey: customTOCKey(for: documentID))
            || beforeVirtual != store.database.getSetting(forKey: virtualTOCKey(for: documentID)) {
            store.contentMutationRevision &+= 1
        }
    }

    public static func loadCustomTOCItems(documentID: String, database: MarginDatabase) -> [TOCItem] {
        guard let json = database.getSetting(forKey: customTOCKey(for: documentID)),
              let data = json.data(using: .utf8),
              let items = try? JSONDecoder().decode([TOCItem].self, from: data) else {
            return []
        }
        return items
    }

    /// MarginNote 4 "将目录树导入脑图" — Converts the hierarchical `[TOCItem]` tree into structured `MindMapNode` branches!
    @MainActor
    @discardableResult
    public static func importTOCToMindMap(
        items: [TOCItem],
        document: MarginDocument,
        store: MarginWorkspaceStore
    ) -> Int {
        guard !items.isEmpty, !store.isDocumentReaderVisible,
              let ss = store.activeStudySet else { return 0 }
        MarginUndoManager.shared.recordSnapshot(in: store, actionName: "导入目录树到脑图")

        let rootAnchorID = store.focusedNodeID
            ?? store.nodes.first(where: { $0.parentID == nil })?.id
        let baseAnchor = rootAnchorID.flatMap { id in store.nodes.first(where: { $0.id == id }) }
        var createdCount = 0
        var nextYCursor = (baseAnchor?.y ?? 120.0)

        var toInsert: [MindMapNode] = []

        func walk(_ tocList: [TOCItem], parentID: String?, depth: Int) {
            for (idx, item) in tocList.enumerated() {
                let xPos = (baseAnchor?.x ?? 80.0) + Double((depth + 1) * 280)
                let yPos = nextYCursor
                nextYCursor += 104.0
                let colorIdx = (depth * 3 + 7) % 16

                let node = MindMapNode(
                    studySetID: ss.id,
                    parentID: parentID,
                    childMindMapOwnerID: store.activeChildMindMapOwnerID,
                    title: item.title,
                    bodyText: "章节定位 · P.\(item.pageIndex + 1)",
                    documentID: document.id,
                    pageIndex: item.pageIndex,
                    colorIndex: colorIdx,
                    x: xPos,
                    y: yPos,
                    width: 236,
                    height: 76,
                    sortOrder: idx
                )
                toInsert.append(node)
                createdCount += 1
                if !item.children.isEmpty {
                    walk(item.children, parentID: node.id, depth: depth + 1)
                }
            }
        }

        walk(items, parentID: rootAnchorID, depth: 0)

        try? store.database.inTransaction {
            for node in toInsert {
                try store.database.upsertNode(node)
            }
        }
        store.reloadActiveStudySetContents(for: ss)
        store.layoutRefreshTrigger = UUID()
        store.showToast("已将 \(createdCount) 个目录章节导入脑图")
        return createdCount
    }

    // MARK: - Helpers

    private static func parseMarkdownHeadings(_ content: String) -> [TOCItem] {
        let headings = extractMarkdownHeadings(from: content)
        return buildTreeFromFlatLevels(headings.map {
            (title: $0.title, pageIndex: $0.pageIndex, level: $0.level)
        })
    }

    /// Flat ATX headings in source order, shared with the continuous Markdown reader.
    /// Every entry uses page zero; the reader locates its title within that page.
    /// Source outline loading builds the tree separately and assigns document-scoped IDs.
    /// This intentionally does not interpret Setext, HTML or nested container blocks.
    public static func extractMarkdownHeadings(from content: String) -> [TOCItem] {
        var headings: [TOCItem] = []
        var fence: (marker: Character, length: Int)?
        var inMathBlock = false

        func trimmingSpacesAndTabs(_ text: Substring) -> Substring {
            var result = text
            while result.first == " " || result.first == "\t" {
                result = result.dropFirst()
            }
            while result.last == " " || result.last == "\t" {
                result = result.dropLast()
            }
            return result
        }

        for (lineIndex, rawLine) in content.components(separatedBy: .newlines).enumerated() {
            guard !Task.isCancelled else { return [] }
            // A byte-order marker is an input-encoding artifact only at the file start.
            // Keep any later U+FEFF characters as actual document content.
            let line = lineIndex == 0 && rawLine.hasPrefix("\u{FEFF}")
                ? String(rawLine.dropFirst())
                : rawLine
            let indentation = line.prefix { $0 == " " }.count
            let candidate = line.dropFirst(indentation)

            if let activeFence = fence {
                if indentation <= 3, candidate.first == activeFence.marker {
                    let markerCount = candidate.prefix { $0 == activeFence.marker }.count
                    let suffix = candidate.dropFirst(markerCount)
                    if markerCount >= activeFence.length,
                       suffix.allSatisfy({ $0 == " " || $0 == "\t" }) {
                        fence = nil
                    }
                }
                continue
            }

            // Match the native reader's block-math extension. Fence-like lines
            // inside math are literal, just as math delimiters inside code are.
            if line.trimmingCharacters(in: .whitespaces) == "$$" {
                inMathBlock.toggle()
                continue
            }
            if inMathBlock { continue }

            // A leading tab reaches at least column four and cannot open an ATX
            // heading or a top-level fence. Do not trim indentation into validity.
            guard indentation <= 3 else { continue }
            if let marker = candidate.first, marker == "`" || marker == "~" {
                let markerCount = candidate.prefix { $0 == marker }.count
                if markerCount >= 3 {
                    let info = candidate.dropFirst(markerCount)
                    if marker == "~" || !info.contains("`") {
                        fence = (marker: marker, length: markerCount)
                        continue
                    }
                }
            }

            let hashes = candidate.prefix { $0 == "#" }.count
            guard (1...6).contains(hashes) else { continue }
            let remainder = candidate.dropFirst(hashes)
            guard remainder.isEmpty || remainder.first == " " || remainder.first == "\t" else {
                continue
            }
            var title = trimmingSpacesAndTabs(remainder)
            let closingHashes = title.reversed().prefix { $0 == "#" }.count
            if closingHashes > 0 {
                let beforeClosing = title.dropLast(closingHashes)
                if beforeClosing.isEmpty || beforeClosing.last == " " || beforeClosing.last == "\t" {
                    title = trimmingSpacesAndTabs(beforeClosing)
                }
            }
            // Empty headings have no useful navigation label. Keep inline markup
            // intact because the current reader matches the same visible heading text.
            guard !title.isEmpty else { continue }
            headings.append(TOCItem(title: String(title), pageIndex: 0, level: hashes - 1))
        }
        return headings
    }

    private static func buildTreeFromFlatLevels(_ flat: [(title: String, pageIndex: Int, level: Int)]) -> [TOCItem] {
        guard !flat.isEmpty else { return [] }
        var roots: [TOCItem] = []
        var stack: [TOCItem] = []

        func flushTopIntoParent() {
            guard let top = stack.popLast() else { return }
            if var parent = stack.popLast() {
                parent.children.append(top)
                stack.append(parent)
            } else {
                roots.append(top)
            }
        }

        for entry in flat {
            let item = TOCItem(title: entry.title, pageIndex: entry.pageIndex, level: entry.level)
            while let last = stack.last, last.level >= item.level {
                flushTopIntoParent()
            }
            stack.append(item)
        }
        while !stack.isEmpty {
            flushTopIntoParent()
        }
        return roots
    }
}

// MARK: - Pending Selection & Annotation Undo/Redo Coordinator

public struct PendingReaderSelection: Equatable, Sendable {
    public enum SourceKind: String, Sendable {
        case textSelection
        case rectSelection
        case lassoSelection
        case ocrSelection
        case existingExcerpt
    }

    public var id: UUID = UUID()
    public var sourceKind: SourceKind
    public var documentID: String
    public var pageIndex: Int
    public var selectedText: String
    public var ocrText: String?
    public var croppedImagePath: String?
    /// Exact rects in PDF page point coordinates (or normalized [0,1] when non-PDF)
    public var pageRects: [CodableRect]
    /// Normalized [0,1] lasso polygon points (when `sourceKind == .lassoSelection`)
    public var lassoNormalizedPoints: [CodablePoint]?
    /// Anchor rect in overlay SwiftUI view coordinates (origin top-left) for pinning FloatingExcerptActionBar
    public var overlayAnchorRect: CGRect
    public var existingExcerptID: String?
    /// Source-relative geometry for rich-text reflow; legacy and PDF selections use nil.
    public var textGeometryAnchor: ReaderTextGeometryAnchor?

    var excerptPayload: (kind: ExcerptKind, text: String) {
        let recognized = ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = recognized.isEmpty ? selectedText.trimmingCharacters(in: .whitespacesAndNewlines) : recognized
        let kind: ExcerptKind
        switch sourceKind {
        case .ocrSelection: kind = .ocrText
        case .rectSelection: kind = ocrText == nil ? .rectImage : .ocrText
        case .lassoSelection: kind = ocrText == nil ? .lassoImage : .ocrText
        case .textSelection, .existingExcerpt: kind = .text
        }
        return (kind, text.isEmpty ? "区域摘录 · P.\(pageIndex + 1)" : text)
    }

    public init(
        sourceKind: SourceKind,
        documentID: String,
        pageIndex: Int,
        selectedText: String = "",
        ocrText: String? = nil,
        croppedImagePath: String? = nil,
        pageRects: [CodableRect] = [],
        lassoNormalizedPoints: [CodablePoint]? = nil,
        overlayAnchorRect: CGRect,
        existingExcerptID: String? = nil,
        textGeometryAnchor: ReaderTextGeometryAnchor? = nil
    ) {
        self.sourceKind = sourceKind
        self.documentID = documentID
        self.pageIndex = pageIndex
        self.selectedText = selectedText
        self.ocrText = ocrText
        self.croppedImagePath = croppedImagePath
        self.pageRects = pageRects
        self.lassoNormalizedPoints = lassoNormalizedPoints
        self.overlayAnchorRect = overlayAnchorRect
        self.existingExcerptID = existingExcerptID
        self.textGeometryAnchor = textGeometryAnchor
    }
}

// MARK: - Authentic MarginNote 4 Three Excerpt Fill Styles (`线+填充` / `仅填充` / `仅线`)

public enum MN4ExcerptFillStyle: String, CaseIterable, Codable, Sendable {
    /// Fill 1 (`mbooks-annotation2*`): Translucent pastel fill + crisp swatch border / underline
    case borderAndFill
    /// Fill 2 (`mbooks-annotation0*`): Pure pastel marker fill without border
    case fillOnly
    /// Fill 3 (`mbooks-annotation1*`): Crisp swatch border / underline only without interior fill
    case borderOnly

    public var displayTitle: String {
        switch self {
        case .borderAndFill: return "线+填充"
        case .fillOnly: return "仅填充"
        case .borderOnly: return "仅线"
        }
    }

    public var englishTitle: String {
        switch self {
        case .borderAndFill: return "Fill + Line"
        case .fillOnly: return "Fill Only"
        case .borderOnly: return "Line Only"
        }
    }

    public var nextStyle: MN4ExcerptFillStyle {
        switch self {
        case .borderAndFill: return .fillOnly
        case .fillOnly: return .borderOnly
        case .borderOnly: return .borderAndFill
        }
    }
}

// MARK: - Zero-Overhead Headless Snapshot Compact HUD Compositing Bridge

@MainActor
private final class MN4HeadlessHUDMirrorNSView: NSView {
    var renderProvider: (() -> CGImage?)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !(self.window?.isVisible ?? false),
              bounds.width > 8, bounds.height > 8,
              let cg = renderProvider?(),
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: bounds)
        ctx.restoreGState()
    }
}

private struct MN4HeadlessHUDMirrorRepresentable: NSViewRepresentable {
    let palette: MarginThemePalette
    let snapshotRoot: AnyView

    func makeNSView(context: Context) -> MN4HeadlessHUDMirrorNSView {
        let v = MN4HeadlessHUDMirrorNSView()
        let root = snapshotRoot
        v.renderProvider = { [weak v] in
            guard let v, v.bounds.width > 4, v.bounds.height > 4 else { return nil }
            let renderer = ImageRenderer(
                content: root.frame(width: v.bounds.width, height: v.bounds.height)
            )
            renderer.scale = 2.0
            renderer.isOpaque = false
            return renderer.cgImage
        }
        return v
    }

    func updateNSView(_ nsView: MN4HeadlessHUDMirrorNSView, context: Context) {
        let root = snapshotRoot
        nsView.renderProvider = { [weak nsView] in
            guard let nsView, nsView.bounds.width > 4, nsView.bounds.height > 4 else { return nil }
            let renderer = ImageRenderer(
                content: root.frame(width: nsView.bounds.width, height: nsView.bounds.height)
            )
            renderer.scale = 2.0
            renderer.isOpaque = false
            return renderer.cgImage
        }
        nsView.needsDisplay = true
    }
}

/// Attaches a zero-hit-test passive NSView mirror over compact floating reader HUDs ONLY in headless snapshot mode
/// (ActivationPolicy.prohibited) using SwiftUI ImageRenderer (zero nested NSHostingView, zero layout cycle),
/// so HeadlessUISnapshotEngine.walkCompactHUDs composites Pen-Box, Excerpt Bar, and Page Pill above PDF pages.
public struct MN4HeadlessCompactHUDHost<Content: View>: View {
    public let palette: MarginThemePalette
    private let content: Content

    public init(palette: MarginThemePalette, @ViewBuilder content: () -> Content) {
        self.palette = palette
        self.content = content()
    }

    public var body: some View {
        if NSApplication.shared.activationPolicy() == .prohibited {
            content
                .overlay(
                    MN4HeadlessHUDMirrorRepresentable(
                        palette: palette,
                        snapshotRoot: AnyView(
                            content
                                .padding(4)
                                .environment(\.colorScheme, palette.isDark ? .dark : .light)
                                .environment(\.mn4SuppressAppKitCursorShield, true)
                        )
                    )
                    .padding(-4)
                    .allowsHitTesting(false)
                )
        } else {
            content
        }
    }
}

@MainActor
public final class ReaderAnnotationSessionController: ObservableObject {
    public static let shared = ReaderAnnotationSessionController()

    // Owns publication of selection UI; completed continuous saves stay independent.
    private(set) var selectionUIRequestID: UUID? = nil

    @discardableResult
    func beginSelectionUIRequest() -> UUID {
        let requestID = UUID()
        selectionUIRequestID = requestID
        return requestID
    }

    func invalidateSelectionUIRequest() {
        selectionUIRequestID = nil
    }

    func invalidateSelectionUIRequest(matching requestID: UUID) {
        if selectionUIRequestID == requestID {
            selectionUIRequestID = nil
        }
    }

    public enum UndoableOp {
        case addAnnotation(PageAnnotation)
        case removeAnnotation(PageAnnotation)
        case addExcerpt(Excerpt, MindMapNode?)
        case removeExcerpt(Excerpt, MindMapNode?)
    }

    public struct TimedUndoOp {
        public let studySetID: String
        public let capturedAt: Date
        public let actionName: String
        public let op: UndoableOp
    }

    @Published public var pendingSelection: PendingReaderSelection? = nil
    @Published public var isPenBoxPinnedVisible: Bool = false
    @Published public var excerptFillStyle: MN4ExcerptFillStyle = ReaderAnnotationSessionController.persistedFillStyle() {
        didSet {
            if !isReloadingPreferences, oldValue != excerptFillStyle {
                UserDefaults.standard.set(excerptFillStyle.rawValue, forKey: "mn4.readerExcerptFillStyle")
            }
        }
    }
    @Published public var activeMarginExpansion: PageMarginExpansion = .none
    @Published public private(set) var marginExpansionsByDocument: [String: PageMarginExpansion] = [:]

    /// Pane-local margin state. The legacy activeMarginExpansion property remains
    /// available for primary toolbar routing and is intentionally not mirrored here.
    public func marginExpansion(for documentID: String) -> PageMarginExpansion {
        marginExpansionsByDocument[documentID] ?? .none
    }

    public func setMarginExpansion(_ expansion: PageMarginExpansion, documentID: String) {
        guard !documentID.isEmpty, marginExpansion(for: documentID) != expansion else { return }
        if expansion == .none {
            marginExpansionsByDocument.removeValue(forKey: documentID)
        } else {
            marginExpansionsByDocument[documentID] = expansion
        }
    }
    @Published public var strokeLineWidth: Double = 2.6 {
        didSet { persistNumberPreference("reader.pen-width", at: \.strokeLineWidth, oldValue: oldValue) }
    }
    @Published public var highlighterLineWidth: Double = 14.0 {
        didSet { persistNumberPreference("reader.highlighter-width", at: \.highlighterLineWidth, oldValue: oldValue) }
    }
    @Published public var strokeOpacity: Double = 0.92 {
        didSet { persistNumberPreference("reader.stroke-opacity", at: \.strokeOpacity, oldValue: oldValue) }
    }
    @Published public var autoHorizontalExpandRect: Bool = false {
        didSet { persistBooleanPreference("excerpt.auto-horizontal-expand", value: autoHorizontalExpandRect, oldValue: oldValue) }
    }
    @Published public var continuousExcerptMode: Bool = false {
        didSet { persistBooleanPreference("excerpt.continuous", value: continuousExcerptMode, oldValue: oldValue) }
    }
    @Published public var bindInkToFocusedCard: Bool = false {
        didSet { persistBooleanPreference("excerpt.bind-ink-to-card", value: bindInkToFocusedCard, oldValue: oldValue) }
    }
    @Published public var revealedRecallExcerptIDs: Set<String> = []
    @Published public var isRunningBatchOCR: Bool = false
    @Published public var batchOCRProgressText: String? = nil
    @Published public var activeImageViewportFrame: CGRect? = nil
    @Published public var activeImageViewportFrames: [String: CGRect] = [:]

    @Published private(set) public var undoStack: [UndoableOp] = []
    @Published private(set) public var redoStack: [UndoableOp] = []
    @Published private(set) public var timedUndoStack: [TimedUndoOp] = []
    @Published private(set) public var timedRedoStack: [TimedUndoOp] = []

    private var defaultsObservation: AnyCancellable?
    private var isReloadingPreferences = false

    public init() {
        defaultsObservation = NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reloadPersistedPreferences()
                }
            }
        reloadPersistedPreferences()
    }

    nonisolated private static func persistedPreference(_ key: String) -> MarginPreferenceValue? {
        guard let definition = try? MarginPreferenceCatalog.definition(for: key) else { return nil }
        guard let raw = UserDefaults.standard.object(forKey: definition.storageKey) else {
            return definition.defaultValue
        }
        let input: String
        if let text = raw as? String {
            input = text
        } else if let number = raw as? NSNumber {
            switch definition.kind {
            case .choice, .text:
                return definition.defaultValue
            case .number, .integer:
                guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return definition.defaultValue }
            case .boolean:
                break
            }
            input = number.stringValue
        } else {
            return definition.defaultValue
        }
        return (try? definition.parse(input)) ?? definition.defaultValue
    }

    nonisolated private static func persistedFillStyle() -> MN4ExcerptFillStyle {
        guard case .string(let raw)? = persistedPreference("excerpt.fill-style"),
              let style = MN4ExcerptFillStyle(rawValue: raw) else { return .borderAndFill }
        return style
    }

    private func withoutPreferenceWrites(_ body: () -> Void) {
        let previous = isReloadingPreferences
        isReloadingPreferences = true
        defer { isReloadingPreferences = previous }
        body()
    }

    private func persistNumberPreference(
        _ key: String,
        at keyPath: ReferenceWritableKeyPath<ReaderAnnotationSessionController, Double>,
        oldValue: Double
    ) {
        guard !isReloadingPreferences,
              let definition = try? MarginPreferenceCatalog.definition(for: key) else { return }
        let value = self[keyPath: keyPath]
        guard case .number(let validated)? = try? definition.parse(String(value)) else {
            let fallback = (try? definition.parse(String(oldValue))) ?? definition.defaultValue
            if case .number(let restored) = fallback {
                withoutPreferenceWrites { self[keyPath: keyPath] = restored }
            }
            return
        }
        guard oldValue != validated else { return }
        UserDefaults.standard.set(validated, forKey: definition.storageKey)
    }

    private func persistBooleanPreference(_ key: String, value: Bool, oldValue: Bool) {
        guard !isReloadingPreferences, value != oldValue,
              let definition = try? MarginPreferenceCatalog.definition(for: key),
              case .boolean(let validated)? = try? definition.parse(value ? "true" : "false") else { return }
        UserDefaults.standard.set(validated, forKey: definition.storageKey)
    }

    private func reloadPersistedPreferences() {
        withoutPreferenceWrites {
            let numbers: [(String, ReferenceWritableKeyPath<ReaderAnnotationSessionController, Double>)] = [
                ("reader.pen-width", \.strokeLineWidth),
                ("reader.highlighter-width", \.highlighterLineWidth),
                ("reader.stroke-opacity", \.strokeOpacity)
            ]
            for (key, keyPath) in numbers {
                if case .number(let value)? = Self.persistedPreference(key), self[keyPath: keyPath] != value {
                    self[keyPath: keyPath] = value
                }
            }
            let flags: [(String, ReferenceWritableKeyPath<ReaderAnnotationSessionController, Bool>)] = [
                ("excerpt.auto-horizontal-expand", \.autoHorizontalExpandRect),
                ("excerpt.continuous", \.continuousExcerptMode),
                ("excerpt.bind-ink-to-card", \.bindInkToFocusedCard)
            ]
            for (key, keyPath) in flags {
                if case .boolean(let value)? = Self.persistedPreference(key), self[keyPath: keyPath] != value {
                    self[keyPath: keyPath] = value
                }
            }
            let style = Self.persistedFillStyle()
            if excerptFillStyle != style { excerptFillStyle = style }
        }
    }

    public func setPenBoxVisible(_ visible: Bool, in store: MarginWorkspaceStore) {
        isPenBoxPinnedVisible = visible
        if !visible && store.readerToolMode != .selectText {
            store.readerToolMode = .selectText
        }
    }

    public var canUndo: Bool { !timedUndoStack.isEmpty || MarginUndoManager.shared.canUndo }
    public var canRedo: Bool { !timedRedoStack.isEmpty || MarginUndoManager.shared.canRedo }

    private func documentID(for operation: UndoableOp) -> String {
        switch operation {
        case .addAnnotation(let annotation), .removeAnnotation(let annotation):
            return annotation.documentID
        case .addExcerpt(let excerpt, _), .removeExcerpt(let excerpt, _):
            return excerpt.documentID
        }
    }

    private func belongsToCurrentReader(_ operation: TimedUndoOp, store: MarginWorkspaceStore) -> Bool {
        guard let ownerID = store.readerAnnotationStudySetID,
              operation.studySetID == ownerID else { return false }
        return !ownerID.isEmpty || documentID(for: operation.op) == store.activeDocument?.id
    }

    public func canUnifiedUndo(in store: MarginWorkspaceStore) -> Bool {
        timedUndoStack.contains { belongsToCurrentReader($0, store: store) }
            || MarginUndoManager.shared.canUndo(in: store)
    }

    public func canUnifiedRedo(in store: MarginWorkspaceStore) -> Bool {
        timedRedoStack.contains { belongsToCurrentReader($0, store: store) }
            || MarginUndoManager.shared.canRedo(in: store)
    }

    public func latestUnifiedUndoName(in store: MarginWorkspaceStore) -> String? {
        guard let ownerKey = MarginUndoManager.shared.activeOwnerKey(in: store) else { return nil }
        let lastAnn = timedUndoStack.last { belongsToCurrentReader($0, store: store) }
        let lastSnap = MarginUndoManager.shared.undoStacks[ownerKey]?.last
        if let a = lastAnn, let s = lastSnap {
            return a.capturedAt >= s.capturedAt ? a.actionName : s.actionName
        }
        return lastAnn?.actionName ?? MarginUndoManager.shared.latestUndoActionName(in: store)
    }

    public func latestUnifiedRedoName(in store: MarginWorkspaceStore) -> String? {
        guard let ownerKey = MarginUndoManager.shared.activeOwnerKey(in: store) else { return nil }
        let lastAnn = timedRedoStack.last { belongsToCurrentReader($0, store: store) }
        let lastSnap = MarginUndoManager.shared.redoStacks[ownerKey]?.last
        if let a = lastAnn, let s = lastSnap {
            return a.capturedAt >= s.capturedAt ? a.actionName : s.actionName
        }
        return lastAnn?.actionName ?? MarginUndoManager.shared.latestRedoActionName(in: store)
    }

    public func recordAndPersistAnnotation(_ annotation: PageAnnotation, store: MarginWorkspaceStore, editing: Bool = false) {
        var finalAnn = annotation
        guard let ownerID = store.readerAnnotationStudySetID,
              annotation.studySetID == ownerID,
              !ownerID.isEmpty || annotation.documentID == store.activeDocument?.id else { return }
        if store.isDocumentReaderVisible {
            finalAnn.linkedNodeID = nil
        } else if bindInkToFocusedCard, let focusedID = store.focusedNodeID {
            finalAnn.linkedNodeID = focusedID
        }
        let snapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "手绘批注")
        let didSave: Bool
        do {
            didSave = try store.database.inTransaction { () throws -> Bool in
                guard let liveDocument = store.database.getDocument(id: finalAnn.documentID),
                      !liveDocument.isTrashed else { return false }
                let layers: ReaderInkLayerState
                let study: StudySet?
                if !ownerID.isEmpty {
                    guard let liveStudySet = store.database.getStudySet(id: ownerID),
                          !liveStudySet.isTrashed,
                          liveStudySet.documentIDs.contains(finalAnn.documentID) else { return false }
                    layers = liveStudySet.inkLayersByDocument?[finalAnn.documentID] ?? .init()
                    study = liveStudySet
                } else {
                    layers = liveDocument.inkLayers ?? .init()
                    study = nil
                }
                if let original = store.database.getAnnotation(id: finalAnn.id) {
                    guard original.studySetID == ownerID, original.documentID == finalAnn.documentID,
                          layers.isEditable(original) else { return false }
                    finalAnn.inkLayerID = original.inkLayerID
                    finalAnn.attachedNotebookAnchor = original.attachedNotebookAnchor
                } else {
                    guard !editing else { return false }
                    finalAnn.inkLayerID = layers.layerForNewAnnotation(finalAnn.kind)
                    if let study {
                        finalAnn.attachedNotebookAnchor = store.database.attachedNotebookAnchor(
                            in: study, notebookID: finalAnn.documentID, pageIndex: finalAnn.pageIndex
                        )
                    }
                }
                try store.database.upsertAnnotation(finalAnn)
                return true
            }
        } catch {
            store.showToast("批注保存失败，请重试")
            return
        }
        guard didSave else {
            store.showToast("文档、学习集或当前手写层已变更，未保存批注")
            return
        }
        // Study and document snapshots both include annotations. One canonical
        // history invalidates the owner's old redo branch after any new edit.
        if let snapshot { MarginUndoManager.shared.pushSnapshot(snapshot) }
        if store.isDocumentReaderVisible {
            store.reloadActiveDocumentContents()
        } else if let studySet = store.activeStudySet {
            store.annotations = store.database.listAnnotations(studySetID: studySet.id)
            store.contentMutationRevision &+= 1
        }
    }

    public func eraseAnnotations(ids: [String], store: MarginWorkspaceStore) {
        guard !ids.isEmpty, let ownerID = store.readerAnnotationStudySetID else { return }
        let targetIDs = Set(ids)
        let candidates = store.annotations.filter {
            targetIDs.contains($0.id) && $0.studySetID == ownerID
                && (!ownerID.isEmpty || $0.documentID == store.activeDocument?.id)
                && store.readerInkLayers(for: $0.documentID).isEditable($0)
        }
        guard !candidates.isEmpty else { return }
        let snapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "擦除笔迹")
        let didErase: Bool
        do {
            didErase = try store.database.inTransaction {
                let study = ownerID.isEmpty ? nil : store.database.getStudySet(id: ownerID)
                if !ownerID.isEmpty, study?.isTrashed != false { return false }
                var changed = false
                for candidate in candidates {
                    guard let ann = store.database.getAnnotation(id: candidate.id), ann.studySetID == ownerID,
                          ann.documentID == candidate.documentID else { continue }
                    let layers = ownerID.isEmpty ? store.database.getDocument(id: ann.documentID)?.inkLayers
                        : study?.inkLayersByDocument?[ann.documentID]
                    guard (layers ?? .init()).isEditable(ann) else { continue }
                    try store.database.deleteAnnotation(id: ann.id)
                    changed = true
                }
                return changed
            }
        } catch {
            store.showToast("擦除笔迹失败，请重试")
            return
        }
        guard didErase else { return }
        // One eraser gesture is one transaction and one undo step, including
        // study-set mode. No per-annotation secondary redo branch is created.
        if let snapshot { MarginUndoManager.shared.pushSnapshot(snapshot) }
        if store.isDocumentReaderVisible {
            store.reloadActiveDocumentContents()
        } else if let studySet = store.activeStudySet {
            store.annotations = store.database.listAnnotations(studySetID: studySet.id)
            store.contentMutationRevision &+= 1
        }
    }

    public func recordExcerptCreation(excerpt: Excerpt, node: MindMapNode?) {
        // Excerpt & linked MindMapNode snapshots are already recorded in MarginUndoManager.shared inside store.createExcerpt
    }

    @discardableResult
    public func updateExcerptColor(id: String, colorIndex: Int, store: MarginWorkspaceStore) -> Bool {
        do { return try store.recolorReaderExcerpt(id: id, colorIndex: colorIndex) }
        catch { store.showToast(error.localizedDescription); return false }
    }

    public func deleteExcerpt(id: String, store: MarginWorkspaceStore) {
        do {
            guard try store.deleteReaderExcerpt(id: id) else { return }
            revealedRecallExcerptIDs.remove(id)
            if pendingSelection?.existingExcerptID == id { clearSelectionAfterCommittedChange() }
            store.showToast("已删除摘录")
        } catch {
            store.showToast(error.localizedDescription)
        }
    }

    private func clearSelectionAfterCommittedChange() {
        invalidateSelectionUIRequest()
        pendingSelection = nil
        ReaderAnnotationShortcutHotkeysView.clearAllWindowPDFSelections()
        ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
    }

    public func undo(store: MarginWorkspaceStore) {
        unifiedUndo(in: store)
    }

    public func redo(store: MarginWorkspaceStore) {
        unifiedRedo(in: store)
    }

    private func applyTimedOperation(
        _ operation: UndoableOp, reverting: Bool, store: MarginWorkspaceStore
    ) throws {
        try store.database.inTransaction {
            switch (operation, reverting) {
            case (.addAnnotation(let annotation), true), (.removeAnnotation(let annotation), false):
                try store.database.deleteAnnotation(id: annotation.id)
            case (.addAnnotation(let annotation), false), (.removeAnnotation(let annotation), true):
                try store.database.upsertAnnotation(annotation)
            case (.addExcerpt(let excerpt, let node), true), (.removeExcerpt(let excerpt, let node), false):
                try store.database.deleteExcerpt(id: excerpt.id)
                if let node, !store.isDocumentReaderVisible {
                    try store.database.deleteNode(id: node.id)
                }
            case (.addExcerpt(let excerpt, let node), false), (.removeExcerpt(let excerpt, let node), true):
                try store.database.upsertExcerpt(excerpt)
                if let node, !store.isDocumentReaderVisible {
                    try store.database.upsertNode(node)
                }
            }
        }
        if store.isDocumentReaderVisible {
            store.reloadActiveDocumentContents()
        } else if let studySet = store.activeStudySet {
            store.reloadActiveStudySetContents(for: studySet)
        }
    }

    public func unifiedUndo(in store: MarginWorkspaceStore) {
        guard let ownerID = store.readerAnnotationStudySetID,
              let ownerKey = MarginUndoManager.shared.activeOwnerKey(in: store) else { return }
        let lastAnnIdx = timedUndoStack.lastIndex { belongsToCurrentReader($0, store: store) }
        let lastSnap = MarginUndoManager.shared.undoStacks[ownerKey]?.last

        if let idx = lastAnnIdx {
            let timed = timedUndoStack[idx]
            if lastSnap.map({ timed.capturedAt >= $0.capturedAt }) ?? true {
                do {
                    try applyTimedOperation(timed.op, reverting: true, store: store)
                } catch {
                    store.showToast("撤销批注失败，请重试")
                    return
                }
                timedUndoStack.remove(at: idx)
                undoStack = timedUndoStack.map(\.op)
                timedRedoStack.append(TimedUndoOp(
                    studySetID: ownerID,
                    capturedAt: Date(),
                    actionName: timed.actionName,
                    op: timed.op
                ))
                redoStack = timedRedoStack.map(\.op)
                clearSelectionAfterCommittedChange()
                store.showToast("已撤销：\(timed.actionName)")
                return
            }
        }

        if MarginUndoManager.shared.canUndo(in: store) {
            guard MarginUndoManager.shared.undo(in: store) else { return }
            clearSelectionAfterCommittedChange()
        }
    }

    public func unifiedRedo(in store: MarginWorkspaceStore) {
        guard let ownerID = store.readerAnnotationStudySetID,
              let ownerKey = MarginUndoManager.shared.activeOwnerKey(in: store) else { return }
        let lastAnnIdx = timedRedoStack.lastIndex { belongsToCurrentReader($0, store: store) }
        let lastSnap = MarginUndoManager.shared.redoStacks[ownerKey]?.last

        if let idx = lastAnnIdx {
            let timed = timedRedoStack[idx]
            if lastSnap.map({ timed.capturedAt >= $0.capturedAt }) ?? true {
                do {
                    try applyTimedOperation(timed.op, reverting: false, store: store)
                } catch {
                    store.showToast("重做批注失败，请重试")
                    return
                }
                timedRedoStack.remove(at: idx)
                redoStack = timedRedoStack.map(\.op)
                timedUndoStack.append(TimedUndoOp(
                    studySetID: ownerID,
                    capturedAt: Date(),
                    actionName: timed.actionName,
                    op: timed.op
                ))
                undoStack = timedUndoStack.map(\.op)
                clearSelectionAfterCommittedChange()
                store.showToast("已重做：\(timed.actionName)")
                return
            }
        }

        if MarginUndoManager.shared.canRedo(in: store) {
            guard MarginUndoManager.shared.redo(in: store) else { return }
            clearSelectionAfterCommittedChange()
        }
    }

    /// Merges a newly selected excerpt directly into the currently focused MindMap card.
    public func mergeSelectionIntoFocusedNode(
        selection: PendingReaderSelection,
        colorIndex: Int,
        store: MarginWorkspaceStore
    ) {
        guard !store.isDocumentReaderVisible else {
            _ = commitSelectionAsExcerpt(
                selection: selection, colorIndex: colorIndex,
                autoAddNode: false, insertAsChild: false, store: store
            )
            return
        }
        guard let studySet = store.activeStudySet, let focusID = store.focusedNodeID else {
            _ = commitSelectionAsExcerpt(
                selection: selection,
                colorIndex: colorIndex,
                autoAddNode: true,
                insertAsChild: true,
                store: store
            )
            return
        }

        let snapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "合并摘录至卡片")
        let recognizedText = selection.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effectiveText = recognizedText.isEmpty
            ? selection.selectedText.trimmingCharacters(in: .whitespacesAndNewlines) : recognizedText
        let kind: ExcerptKind
        if !recognizedText.isEmpty || selection.sourceKind == .ocrSelection {
            kind = .ocrText
        } else {
            switch selection.sourceKind {
            case .lassoSelection: kind = .lassoImage
            case .rectSelection: kind = .rectImage
            case .textSelection, .existingExcerpt: kind = .text
            case .ocrSelection: kind = .ocrText
            }
        }

        let mergedNode: MindMapNode?
        do {
            mergedNode = try store.database.inTransaction { () throws -> MindMapNode? in
                guard store.database.getStudySet(id: studySet.id) != nil,
                      var target = store.database.getNode(id: focusID),
                      target.studySetID == studySet.id else { return nil }
                let excerpt = Excerpt(
                    studySetID: studySet.id,
                    documentID: selection.documentID,
                    pageIndex: selection.pageIndex,
                    kind: kind,
                    text: effectiveText.isEmpty ? "截图摘录 · P.\(selection.pageIndex + 1)" : effectiveText,
                    ocrText: selection.ocrText,
                    imagePath: selection.croppedImagePath,
                    rects: selection.pageRects,
                    colorIndex: colorIndex,
                    linkedNodeID: target.id,
                    textGeometryAnchor: selection.textGeometryAnchor
                )
                if !effectiveText.isEmpty {
                    target.bodyText = [target.bodyText, effectiveText].filter { !$0.isEmpty }.joined(separator: "\n\n")
                }
                if !target.mergedExcerptIDs.contains(excerpt.id) { target.mergedExcerptIDs.append(excerpt.id) }
                if target.imagePath == nil { target.imagePath = selection.croppedImagePath }
                target.height = max(target.height, min(260, target.height + 36))
                target.updatedAt = Date()
                try store.database.upsertExcerpt(excerpt)
                try store.database.upsertNode(target)
                return target
            }
        } catch {
            store.showToast("合并摘录失败，请重试")
            return
        }
        guard let mergedNode else {
            store.showToast("目标卡片已变更，请重新选择")
            return
        }
        if let snapshot { MarginUndoManager.shared.pushSnapshot(snapshot) }
        store.reloadActiveStudySetContents(for: studySet)
        store.layoutRefreshTrigger = UUID()
        invalidateSelectionUIRequest()
        if !continuousExcerptMode { pendingSelection = nil }
        ReaderAnnotationShortcutHotkeysView.clearAllWindowPDFSelections()
        ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
        store.showToast("已合并摘录至卡片「\(mergedNode.title)」")
    }

    @discardableResult
    public func commitSelectionAsExcerpt(
        selection: PendingReaderSelection,
        colorIndex: Int,
        autoAddNode: Bool?,
        insertAsChild: Bool?,
        clozeSpans: [ClozeSpan] = [],
        store: MarginWorkspaceStore,
        preserveSelectionUI: Bool = false
    ) -> (Excerpt, MindMapNode?) {
        let payload = selection.excerptPayload

        let (ex, node) = store.createExcerpt(
            documentID: selection.documentID,
            pageIndex: selection.pageIndex,
            kind: payload.kind,
            text: payload.text,
            ocrText: selection.ocrText,
            imagePath: selection.croppedImagePath,
            rects: selection.pageRects,
            colorIndex: colorIndex,
            clozeSpans: clozeSpans,
            autoAddNode: store.isDocumentReaderVisible ? false : autoAddNode,
            insertAsChild: store.isDocumentReaderVisible ? false : insertAsChild,
            textGeometryAnchor: selection.textGeometryAnchor
        )
        guard store.database.getExcerpt(id: ex.id) != nil else {
            return (ex, node)
        }
        recordExcerptCreation(excerpt: ex, node: node)
        if !preserveSelectionUI {
            // An explicit save consumes its pending OCR request even when the
            // continuous mode keeps the selection visible. Background completed
            // captures must leave a newer request and its selection UI untouched.
            invalidateSelectionUIRequest()
            if !continuousExcerptMode {
                pendingSelection = nil
            }
            ReaderAnnotationShortcutHotkeysView.clearAllWindowPDFSelections()
            ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
        }
        return (ex, node)
    }

    public func clearCrossPaneTextSelections(
        exceptDocumentID: String?,
        excludingPDFView: PDFView? = nil,
        excludingTextView: NSTextView? = nil
    ) {
        var windows: [NSWindow] = []
        if let key = NSApplication.shared.keyWindow { windows.append(key) }
        if let main = NSApplication.shared.mainWindow, !windows.contains(where: { $0 === main }) {
            windows.append(main)
        }
        for win in NSApplication.shared.windows where win.isVisible && !windows.contains(where: { $0 === win }) {
            windows.append(win)
        }

        func walk(_ view: NSView) {
            if let pdf = view as? PDFView {
                if let exPDF = excludingPDFView {
                    if pdf !== exPDF {
                        pdf.clearSelection()
                    }
                } else if let exceptID = exceptDocumentID, !exceptID.isEmpty,
                          let mpdf = pdf as? MarginInteractivePDFView,
                          mpdf.readerDocumentID == exceptID {
                    // Keep active PDF pane selection
                } else {
                    pdf.clearSelection()
                }
                return
            }
            if let tv = view as? MarginReaderSelectableTextView {
                let shouldKeep: Bool = {
                    if let exTV = excludingTextView {
                        return tv === exTV
                    }
                    if let exceptID = exceptDocumentID, !exceptID.isEmpty {
                        return tv.readerDocumentID == exceptID
                    }
                    return false
                }()
                if !shouldKeep {
                    if tv.selectedRange().length > 0 {
                        tv.setSelectedRange(NSRange(location: 0, length: 0))
                    }
                    tv.onCommitExcerptClearSelection?()
                }
                return
            }
            for sub in view.subviews {
                walk(sub)
            }
        }

        for win in windows {
            if let root = win.contentView {
                walk(root)
            }
        }
    }
}

// MARK: - Unified PDFView Viewport & Selection Visibility Helpers

@MainActor
public extension PDFView {
    /// Checks whether `(pageIndex, rects)` belongs to a currently visible page (`visiblePages`, or `currentPage` in `.singlePage`)
    /// and its converted bounds intersect `self.bounds`.
    func isSelectionVisibleInViewport(
        pageIndex: Int,
        rects: [CodableRect],
        insetTolerance: CGFloat = 0
    ) -> Bool {
        guard pageIndex >= 0, pageIndex < readerPageCount else { return false }
        let visible = self.displayMode == .singlePage ? self.currentPage.map { [$0] } ?? [] : self.visiblePages
        let candidates = readerPages(at: pageIndex).filter { visible.isEmpty || visible.contains($0) }
        func hasFiniteArea(_ rect: CGRect) -> Bool {
            !rect.isNull && !rect.isInfinite
                && rect.origin.x.isFinite && rect.origin.y.isFinite
                && rect.size.width.isFinite && rect.size.height.isFinite
                && rect.size.width > 0 && rect.size.height > 0
                && rect.maxX.isFinite && rect.maxY.isFinite
        }

        guard insetTolerance.isFinite, hasFiniteArea(self.bounds),
              self.bounds.width > 1, self.bounds.height > 1 else { return false }
        let viewport = insetTolerance == 0
            ? self.bounds : self.bounds.insetBy(dx: insetTolerance, dy: insetTolerance)
        guard hasFiniteArea(viewport) else { return false }
        for page in candidates {
            let crop = readerSourceCrop(for: page)
            if rects.isEmpty {
                let pageInView = self.convert(crop, from: page)
                if hasFiniteArea(pageInView), viewport.intersects(pageInView) { return true }
                continue
            }
            let media = readerMediaBox(for: page)
            for docRect in rects {
                guard docRect.x.isFinite, docRect.y.isFinite,
                      docRect.width.isFinite, docRect.height.isFinite,
                      docRect.width > 0, docRect.height > 0 else { continue }
                let looksNormalized = docRect.isNormalized || (
                    docRect.x >= 0 && docRect.y >= 0 &&
                    docRect.x <= 1.0 && docRect.y <= 1.0 &&
                    docRect.width > 0 && docRect.width <= 1.0 &&
                    docRect.height > 0 && docRect.height <= 1.0
                )
                let pdfRect: CGRect
                if looksNormalized {
                    guard hasFiniteArea(media) else { continue }
                    pdfRect = CGRect(
                        x: media.minX + CGFloat(docRect.x) * media.width,
                        y: media.minY + CGFloat(docRect.y) * media.height,
                        width: CGFloat(docRect.width) * media.width,
                        height: CGFloat(docRect.height) * media.height
                    )
                } else {
                    pdfRect = docRect.cgRect
                }
                guard hasFiniteArea(pdfRect) else { continue }
                let visibleRect = readerFolds == nil ? pdfRect : pdfRect.intersection(crop)
                guard hasFiniteArea(visibleRect) else { continue }
                let rectInView = self.convert(visibleRect, from: page)
                // An enclosing union can cross the viewport while every actual selected
                // region is offscreen. Visibility must belong to one real selected region.
                if hasFiniteArea(rectInView), viewport.intersects(rectInView) {
                    return true
                }
            }
        }
        return false
    }

    /// True iff `currentSelection` has non-empty text and a page-scoped selection
    /// rectangle intersecting the current viewport.
    var hasVisibleCurrentSelection: Bool {
        return firstVisibleSelectedPage != nil
    }

    /// Preserves selection page order while requiring a real selected region to be visible.
    var firstVisibleSelectedPage: PDFPage? {
        guard let sel = self.currentSelection,
              let raw = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let pdfDoc = self.document else {
            return nil
        }
        let vis = self.visiblePages
        for page in sel.pages where page.document === pdfDoc {
            if self.displayMode == .singlePage {
                guard self.currentPage === page else { continue }
            } else if !vis.isEmpty && !vis.contains(page) {
                continue
            }
            guard let pageIndex = readerPageIndex(for: page),
                  let pageContent = ReaderPDFSelectionContent.content(of: sel, on: page,
                      clip: readerFolds == nil ? nil : readerSourceCrop(for: page)),
                  self.isSelectionVisibleInViewport(
                      pageIndex: pageIndex,
                      rects: pageContent.rects
                  ) else { continue }
            return page
        }
        return nil
    }
}
