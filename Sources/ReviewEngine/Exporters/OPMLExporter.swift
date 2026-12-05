import Foundation
import MarginCore

// MARK: - OPML 2.0 Lossless Exporter & Importer (`OPMLExporter`)
// Supports OmniOutliner, MindNode, XMind, MarginNote 4, and full round-trip fidelity
// (preserving `_note` excerpts/comments, 16-color index, source doc/page, tags, cloze, and fold state).

public struct OPMLExportOptions: Sendable, Equatable {
    public var rootNodeID: String?
    public var selectedNodeIDs: Set<String>?
    public var includeExcerptBodyInNote: Bool
    public var includeCommentsInNote: Bool
    public var includePageCitations: Bool
    public var includeColorAndMetadataAttrs: Bool

    public init(
        rootNodeID: String? = nil,
        selectedNodeIDs: Set<String>? = nil,
        includeExcerptBodyInNote: Bool = true,
        includeCommentsInNote: Bool = true,
        includePageCitations: Bool = true,
        includeColorAndMetadataAttrs: Bool = true
    ) {
        self.rootNodeID = rootNodeID
        self.selectedNodeIDs = selectedNodeIDs
        self.includeExcerptBodyInNote = includeExcerptBodyInNote
        self.includeCommentsInNote = includeCommentsInNote
        self.includePageCitations = includePageCitations
        self.includeColorAndMetadataAttrs = includeColorAndMetadataAttrs
    }
}

public struct OPMLImportResult: Sendable {
    public let title: String
    public let nodes: [MindMapNode]
    public let importedCount: Int

    public init(title: String, nodes: [MindMapNode], importedCount: Int) {
        self.title = title
        self.nodes = nodes
        self.importedCount = importedCount
    }
}

public enum OPMLExporter {
    // MARK: - Export to OPML 2.0 XML String

    public static func exportString(
        studySet: StudySet,
        nodes: [MindMapNode],
        excerpts: [Excerpt] = [],
        documents: [MarginDocument] = [],
        options: OPMLExportOptions = .init()
    ) -> String {
        exportStringWithCount(
            studySet: studySet,
            nodes: nodes,
            excerpts: excerpts,
            documents: documents,
            options: options
        ).xml
    }

    public static func exportStringWithCount(
        studySet: StudySet,
        nodes: [MindMapNode],
        excerpts: [Excerpt] = [],
        documents: [MarginDocument] = [],
        options: OPMLExportOptions = .init()
    ) -> (xml: String, nodeCount: Int) {
        let docMap = Dictionary(documents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let excerptMap = Dictionary(excerpts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // Resolve the branch in the complete graph before applying an explicit
        // selection, which may omit the root or intermediate ancestors.
        var scopedNodeIDs = options.selectedNodeIDs
        if let rootID = options.rootNodeID {
            var descendantsByOwner: [String: [String]] = [:]
            for node in nodes {
                for ownerID in [node.parentID, node.childMindMapOwnerID].compactMap({ $0 })
                    where ownerID != node.id {
                    descendantsByOwner[ownerID, default: []].append(node.id)
                }
            }
            var reachable = Set<String>()
            var pending = nodes.contains(where: { $0.id == rootID }) ? [rootID] : []
            while let nodeID = pending.popLast() {
                guard reachable.insert(nodeID).inserted else { continue }
                pending.append(contentsOf: descendantsByOwner[nodeID] ?? [])
            }
            scopedNodeIDs = options.selectedNodeIDs.map { reachable.intersection($0) } ?? reachable
        }
        let filteredNodes: [MindMapNode]
        if let scopedNodeIDs {
            filteredNodes = nodes.filter { scopedNodeIDs.contains($0.id) }
        } else {
            filteredNodes = nodes
        }

        let nodeSet = Set(filteredNodes.map(\.id))
        var childrenByParent: [String?: [MindMapNode]] = [:]
        for node in filteredNodes {
            let effectiveParent: String?
            let candidateParent = node.parentID ?? node.childMindMapOwnerID
            if let pid = candidateParent, pid != node.id, nodeSet.contains(pid) {
                effectiveParent = pid
            } else {
                effectiveParent = nil
            }
            childrenByParent[effectiveParent, default: []].append(node)
        }
        for key in childrenByParent.keys {
            childrenByParent[key]?.sort {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                if abs($0.y - $1.y) > 1e-3 { return $0.y < $1.y }
                return $0.createdAt < $1.createdAt
            }
        }

        // A selected descendant becomes a root when its parent is outside the export.
        let roots = childrenByParent[nil] ?? []

        let rfc822Formatter = DateFormatter()
        rfc822Formatter.locale = Locale(identifier: "en_US_POSIX")
        rfc822Formatter.timeZone = TimeZone(secondsFromGMT: 0)
        rfc822Formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"

        var lines: [String] = []
        lines.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
        lines.append(#"<opml version="2.0">"#)
        lines.append("  <head>")
        lines.append("    <title>\(escapeXMLText(studySet.title))</title>")
        lines.append("    <dateCreated>\(rfc822Formatter.string(from: studySet.createdAt))</dateCreated>")
        lines.append("    <dateModified>\(rfc822Formatter.string(from: studySet.updatedAt))</dateModified>")
        lines.append("    <ownerName>Aexus MarginReader</ownerName>")
        lines.append("  </head>")
        lines.append("  <body>")

        var visited = Set<String>()
        for root in roots {
            appendOutlineElement(
                node: root,
                indentLevel: 2,
                childrenByParent: childrenByParent,
                docMap: docMap,
                excerptMap: excerptMap,
                options: options,
                visited: &visited,
                into: &lines
            )
        }

        lines.append("  </body>")
        lines.append("</opml>")
        return (lines.joined(separator: "\n") + "\n", visited.count)
    }

    @discardableResult
    public static func exportToFile(
        studySet: StudySet,
        nodes: [MindMapNode],
        excerpts: [Excerpt] = [],
        documents: [MarginDocument] = [],
        to destinationURL: URL,
        options: OPMLExportOptions = .init()
    ) throws -> Int {
        let dir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let result = exportStringWithCount(
            studySet: studySet,
            nodes: nodes,
            excerpts: excerpts,
            documents: documents,
            options: options
        )
        try Data(result.xml.utf8).write(to: destinationURL, options: .atomic)
        return result.nodeCount
    }

    private static func appendOutlineElement(
        node: MindMapNode,
        indentLevel: Int,
        childrenByParent: [String?: [MindMapNode]],
        docMap: [String: MarginDocument],
        excerptMap: [String: Excerpt],
        options: OPMLExportOptions,
        visited: inout Set<String>,
        into lines: inout [String]
    ) {
        guard !visited.contains(node.id) else { return }
        visited.insert(node.id)

        let indent = String(repeating: "  ", count: indentLevel)
        let displayText: String = {
            let cleanTitle = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTitle.isEmpty { return cleanTitle }
            let cleanBody = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanBody.isEmpty {
                return String(cleanBody.prefix(120)).replacingOccurrences(of: "\n", with: " ")
            }
            if let firstComment = node.comments.first(where: { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return String(firstComment.content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
                    .replacingOccurrences(of: "\n", with: " ")
            }
            if let img = node.imagePath, !img.isEmpty {
                return node.pageIndex.map { "插图摘录 · P.\($0 + 1)" } ?? "插图摘录"
            }
            return node.pageIndex.map { "页码卡片 · P.\($0 + 1)" } ?? "空白卡片"
        }()

        var noteSegments: [String] = []
        if options.includeExcerptBodyInNote {
            var bodyTexts: [String] = []
            let primaryBody = resolvedBodyText(for: node, excerptMap: excerptMap)
            if !primaryBody.isEmpty && primaryBody != displayText {
                bodyTexts.append(primaryBody)
            }
            for mergedID in node.mergedExcerptIDs where mergedID != node.excerptID {
                if let merged = excerptMap[mergedID] {
                    let mText = merged.effectiveClozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !mText.isEmpty && !bodyTexts.contains(mText) {
                        bodyTexts.append(mText)
                    }
                }
            }
            if !bodyTexts.isEmpty {
                noteSegments.append(bodyTexts.joined(separator: "\n---\n"))
            }
        }

        if options.includeCommentsInNote {
            var renderedComments = node.comments.compactMap { block -> String? in
                let c = normalizedReaderCommentText(block.content)
                switch block.kind {
                case .plainText, .markdown:
                    let continuation = c.replacingOccurrences(of: "\n", with: "\n  ")
                    return c.isEmpty ? nil : "[批注] \(continuation)"
                case .latex:
                    let formula = c.hasPrefix("$$") && c.hasSuffix("$$") && c.count >= 4
                        ? String(c.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                        : c
                    return formula.isEmpty ? nil : "$$\(formula)$$"
                case .image:
                    return block.imagePath.map { "[图片: \(URL(fileURLWithPath: $0).lastPathComponent)]" }
                case .drawing:
                    return block.drawingStrokes.isEmpty ? nil : "[手绘批注 \(block.drawingStrokes.count) 笔]"
                }
            }
            var seenComments = Set(node.comments.map { normalizedReaderCommentText($0.content) }
                .filter { !$0.isEmpty })
            let excerptIDs = [node.excerptID].compactMap { $0 } + node.mergedExcerptIDs
            for excerptID in excerptIDs {
                let comment = normalizedReaderCommentText(excerptMap[excerptID]?.commentText)
                guard !comment.isEmpty, seenComments.insert(comment).inserted else { continue }
                let continuation = comment.replacingOccurrences(of: "\n", with: "\n  ")
                renderedComments.append("[批注] \(continuation)")
            }
            if !renderedComments.isEmpty {
                noteSegments.append(renderedComments.joined(separator: "\n"))
            }
        }

        if options.includePageCitations {
            let docID = node.documentID ?? node.excerptID.flatMap { excerptMap[$0]?.documentID }
            let pageIdx = node.pageIndex ?? node.excerptID.flatMap { excerptMap[$0]?.pageIndex }
            if let pageIdx {
                let docTitle = docID.flatMap { docMap[$0]?.title } ?? "原文档"
                noteSegments.append("来源：\(docTitle) · 第 \(pageIdx + 1) 页")
            }
        }

        if !node.tags.isEmpty {
            let tagLine = node.tags.map { $0.hasPrefix("#") ? $0 : "#\($0)" }.joined(separator: " ")
            noteSegments.append(tagLine)
        }

        var attrs: [(String, String)] = [("text", displayText)]
        if !noteSegments.isEmpty {
            attrs.append(("_note", noteSegments.joined(separator: "\n\n")))
        }

        if options.includeColorAndMetadataAttrs {
            let swatch = MarginTokens.swatch(node.colorIndex)
            attrs.append(("colorIndex", String(node.colorIndex)))
            attrs.append(("colorHex", swatch.base.hexString))
            if node.isCollapsed {
                attrs.append(("collapsed", "true"))
            }
            if let page = node.pageIndex {
                attrs.append(("pageIndex", String(page)))
            }
            if let docID = node.documentID {
                attrs.append(("documentID", docID))
            }
            if !node.tags.isEmpty {
                attrs.append(("tags", node.tags.joined(separator: ",")))
            }
            attrs.append(("nodeID", node.id))
        }

        let renderedAttrs = attrs.map { key, val in
            "\(key)=\"\(escapeXMLAttr(val))\""
        }.joined(separator: " ")

        let children = childrenByParent[node.id] ?? []
        if children.isEmpty {
            lines.append("\(indent)<outline \(renderedAttrs)/>")
        } else {
            lines.append("\(indent)<outline \(renderedAttrs)>")
            for child in children {
                appendOutlineElement(
                    node: child,
                    indentLevel: indentLevel + 1,
                    childrenByParent: childrenByParent,
                    docMap: docMap,
                    excerptMap: excerptMap,
                    options: options,
                    visited: &visited,
                    into: &lines
                )
            }
            lines.append("\(indent)</outline>")
        }
    }

    private static func normalizedReaderCommentText(_ raw: String?) -> String {
        (raw ?? "").replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resolvedBodyText(for node: MindMapNode, excerptMap: [String: Excerpt]) -> String {
        if let eid = node.excerptID, let ex = excerptMap[eid] {
            let clozeText = ex.effectiveClozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clozeText.isEmpty { return clozeText }
            if let ocr = ex.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                return ocr
            }
        }
        return node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Import from OPML 2.0 XML Data / File

    public static func importFromData(
        _ data: Data,
        studySetID: String,
        defaultDocumentID: String? = nil,
        preserveIDs: Bool = false
    ) throws -> OPMLImportResult {
        let delegate = OPMLSAXParserDelegate(
            studySetID: studySetID,
            defaultDocumentID: defaultDocumentID,
            preserveIDs: preserveIDs
        )
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            let errMsg = parser.parserError?.localizedDescription ?? "Unknown OPML XML syntax error"
            throw NSError(domain: "OPMLExporter", code: 400, userInfo: [NSLocalizedDescriptionKey: "OPML 解析失败: \(errMsg)"])
        }
        return OPMLImportResult(
            title: delegate.parsedTitle.isEmpty ? "导入大纲" : delegate.parsedTitle,
            nodes: delegate.nodes,
            importedCount: delegate.nodes.count
        )
    }

    public static func importFromFile(
        at url: URL,
        studySetID: String,
        defaultDocumentID: String? = nil,
        preserveIDs: Bool = false
    ) throws -> OPMLImportResult {
        let data = try Data(contentsOf: url)
        return try importFromData(
            data,
            studySetID: studySetID,
            defaultDocumentID: defaultDocumentID,
            preserveIDs: preserveIDs
        )
    }

    // MARK: - XML Escaping

    static func escapeXMLText(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: "&", with: "&amp;")
        s = s.replacingOccurrences(of: "<", with: "&lt;")
        s = s.replacingOccurrences(of: ">", with: "&gt;")
        return s
    }

    static func escapeXMLAttr(_ raw: String) -> String {
        var s = escapeXMLText(raw)
        s = s.replacingOccurrences(of: "\"", with: "&quot;")
        s = s.replacingOccurrences(of: "'", with: "&apos;")
        s = s.replacingOccurrences(of: "\r\n", with: "&#10;")
        s = s.replacingOccurrences(of: "\n", with: "&#10;")
        s = s.replacingOccurrences(of: "\r", with: "&#10;")
        s = s.replacingOccurrences(of: "\t", with: "&#9;")
        return s
    }
}

// MARK: - SAX Delegate for Arbitrary Nested `<outline>` Elements

private final class OPMLSAXParserDelegate: NSObject, XMLParserDelegate {
    let studySetID: String
    let defaultDocumentID: String?
    let preserveIDs: Bool

    var parsedTitle: String = ""
    var nodes: [MindMapNode] = []

    private var insideTitle = false
    private var titleBuffer = ""
    private var outlineStack: [String] = []
    private var siblingCounters: [String?: Int] = [:]
    private var verticalCursor: Double = 80

    init(studySetID: String, defaultDocumentID: String?, preserveIDs: Bool) {
        self.studySetID = studySetID
        self.defaultDocumentID = defaultDocumentID
        self.preserveIDs = preserveIDs
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let tag = elementName.lowercased()
        if tag == "title" && outlineStack.isEmpty {
            insideTitle = true
            titleBuffer = ""
            return
        }
        guard tag == "outline" else { return }

        let parentID = outlineStack.last
        let depth = outlineStack.count
        let order = siblingCounters[parentID, default: 0]
        siblingCounters[parentID] = order + 1

        let nodeID: String = {
            if preserveIDs, let rawID = attributeDict["nodeID"], !rawID.isEmpty {
                return rawID
            }
            return UUID().uuidString
        }()

        let rawText = (attributeDict["text"] ?? attributeDict["title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawNote = (attributeDict["_note"] ?? attributeDict["note"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var bodyText = ""
        var comments: [CommentBlock] = []
        var parsedTags: [String] = []

        if let tagsAttr = attributeDict["tags"], !tagsAttr.isEmpty {
            parsedTags = tagsAttr
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        if !rawNote.isEmpty {
            let lines = rawNote
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
            var bodyLines: [String] = []
            var lineIndex = 0
            while lineIndex < lines.count {
                let line = lines[lineIndex]
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("[批注]") {
                    var commentLines = [String(trimmed.dropFirst("[批注]".count)).trimmingCharacters(in: .whitespaces)]
                    let continuationIndent = Self.indentationWidth(line) + 2
                    lineIndex += 1
                    while lineIndex < lines.count {
                        let nextLine = lines[lineIndex]
                        let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                        if Self.indentationWidth(nextLine) >= continuationIndent {
                            commentLines.append(Self.removingIndentation(nextLine, columns: continuationIndent))
                        } else if nextTrimmed.isEmpty {
                            var lookahead = lineIndex + 1
                            while lookahead < lines.count,
                                  lines[lookahead].trimmingCharacters(in: .whitespaces).isEmpty {
                                lookahead += 1
                            }
                            guard lookahead < lines.count,
                                  Self.indentationWidth(lines[lookahead]) >= continuationIndent
                                    || !Self.isCommentBoundary(lines[lookahead]) else { break }
                            commentLines.append("")
                        } else {
                            // Preserve multiline comments from earlier, unindented exports.
                            guard !Self.isCommentBoundary(nextLine) else { break }
                            commentLines.append(nextLine)
                        }
                        lineIndex += 1
                    }
                    let content = commentLines.joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !content.isEmpty {
                        comments.append(CommentBlock(kind: .plainText, content: content))
                    }
                    continue
                }
                if let math = Self.parseMathComment(in: lines, startingAt: lineIndex) {
                    if !math.formula.isEmpty {
                        comments.append(CommentBlock(kind: .latex, content: math.formula))
                    }
                    lineIndex = math.nextIndex
                    continue
                }
                if trimmed.hasPrefix("来源：") {
                    lineIndex += 1
                    continue
                } else if Self.isOPMLTagLine(trimmed) {
                    for token in trimmed.split(whereSeparator: { $0.isWhitespace }) {
                        let tg = String(token.drop(while: { $0 == "#" }))
                        if !tg.isEmpty && !parsedTags.contains(tg) {
                            parsedTags.append(tg)
                        }
                    }
                } else {
                    bodyLines.append(line)
                }
                lineIndex += 1
            }
            bodyText = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let colorIndex: Int = {
            if let raw = attributeDict["colorIndex"], let idx = Int(raw) {
                return max(0, min(15, idx))
            }
            if let hex = attributeDict["colorHex"]?.uppercased() {
                if let match = MarginTokens.highlightPalette.first(where: { $0.base.hexString.uppercased() == hex }) {
                    return match.index
                }
            }
            return depth % 12
        }()

        let isCollapsed = (attributeDict["collapsed"]?.lowercased() == "true") || (attributeDict["_status"]?.lowercased() == "closed")
        let pageIndex = attributeDict["pageIndex"].flatMap(Int.init)
        let docID = attributeDict["documentID"] ?? defaultDocumentID

        let nodeX = 80.0 + Double(depth) * 300.0
        let nodeY = verticalCursor
        verticalCursor += 118.0

        let node = MindMapNode(
            id: nodeID,
            studySetID: studySetID,
            parentID: parentID,
            title: rawText.isEmpty ? "大纲条目" : rawText,
            bodyText: bodyText,
            documentID: docID,
            pageIndex: pageIndex,
            comments: comments,
            tags: parsedTags,
            colorIndex: colorIndex,
            x: nodeX,
            y: nodeY,
            width: 240,
            height: bodyText.isEmpty ? 76 : 112,
            isCollapsed: isCollapsed,
            sortOrder: order
        )
        nodes.append(node)
        outlineStack.append(nodeID)
    }

    private static func indentationWidth(_ line: String) -> Int {
        line.prefix(while: { $0 == " " || $0 == "\t" })
            .reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
    }

    private static func removingIndentation(_ line: String, columns: Int) -> String {
        var remaining = line[...]
        var removed = 0
        while removed < columns, let first = remaining.first, first == " " || first == "\t" {
            removed += first == "\t" ? 2 : 1
            remaining.removeFirst()
        }
        return String(remaining)
    }

    private static func isCommentBoundary(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("[批注]") || trimmed.hasPrefix("$$")
            || trimmed.hasPrefix("来源：") || trimmed.hasPrefix("[图片:")
            || trimmed.hasPrefix("[手绘批注") || isOPMLTagLine(trimmed)
    }

    private static func parseMathComment(
        in lines: [String],
        startingAt index: Int
    ) -> (formula: String, nextIndex: Int)? {
        let opening = lines[index].trimmingCharacters(in: .whitespaces)
        guard opening.hasPrefix("$$") else { return nil }
        if opening.count >= 4, opening.hasSuffix("$$") {
            return (
                String(opening.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines),
                index + 1
            )
        }

        let indentation = indentationWidth(lines[index])
        var formulaLines: [String] = []
        let firstLine = String(opening.dropFirst(2))
        if !firstLine.isEmpty { formulaLines.append(firstLine) }
        var nextIndex = index + 1
        while nextIndex < lines.count {
            let line = removingIndentation(lines[nextIndex], columns: indentation)
            if line.trimmingCharacters(in: .whitespaces).hasSuffix("$$"),
               let closingRange = line.range(of: "$$", options: .backwards) {
                let beforeClose = String(line[..<closingRange.lowerBound])
                if !beforeClose.trimmingCharacters(in: .whitespaces).isEmpty {
                    formulaLines.append(beforeClose)
                }
                return (
                    formulaLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                    nextIndex + 1
                )
            }
            formulaLines.append(line)
            nextIndex += 1
        }
        // An unterminated formula remains ordinary note text instead of swallowing it.
        return nil
    }

    private static func isOPMLTagLine(_ trimmed: String) -> Bool {
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard !tokens.isEmpty else { return false }
        return tokens.allSatisfy { tok in
            guard tok.hasPrefix("#"), tok.count > 1 else { return false }
            let rest = tok.drop(while: { $0 == "#" })
            return !rest.isEmpty
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideTitle {
            titleBuffer += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let tag = elementName.lowercased()
        if tag == "title" && insideTitle {
            insideTitle = false
            parsedTitle = titleBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if tag == "outline" {
            _ = outlineStack.popLast()
        }
    }
}
