import CryptoKit
import Foundation
import ImageIO
import MarginCore
import UniformTypeIdentifiers

// MARK: - Hierarchical Markdown Exporter & Outline Importer (`MarkdownExporter`)
// Exports StudySet MindMap trees, Excerpt collections, exported media snapshots,
// inline/block LaTeX math, Cloze markers, comments, cross-links, and exact page citations.

public struct MarkdownExportOptions: Sendable, Equatable {
    public enum HierarchyStyle: String, Codable, CaseIterable, Sendable {
        case headingsAndBullets
        case pureIndentedOutline
    }

    public var hierarchyStyle: HierarchyStyle
    public var rootNodeID: String?
    public var selectedNodeIDs: Set<String>?
    public var includeFrontmatter: Bool
    public var includeTableOfContents: Bool
    public var includeExcerpts: Bool
    /// Includes comment text and comment media independently of excerpt snapshots.
    public var includeComments: Bool
    /// Includes node/excerpt snapshots; comment images follow includeComments.
    public var includeSnapshots: Bool
    public var includePageCitations: Bool
    public var includeTags: Bool
    public var includeCrossLinks: Bool
    public var includeColorSwatches: Bool
    public var renderClozeAsHighlight: Bool
    public var useObsidianWikilinks: Bool
    public var assetsFolderName: String

    public init(
        hierarchyStyle: HierarchyStyle = .headingsAndBullets,
        rootNodeID: String? = nil,
        selectedNodeIDs: Set<String>? = nil,
        includeFrontmatter: Bool = true,
        includeTableOfContents: Bool = true,
        includeExcerpts: Bool = true,
        includeComments: Bool = true,
        includeSnapshots: Bool = true,
        includePageCitations: Bool = true,
        includeTags: Bool = true,
        includeCrossLinks: Bool = true,
        includeColorSwatches: Bool = false,
        renderClozeAsHighlight: Bool = false,
        useObsidianWikilinks: Bool = false,
        assetsFolderName: String = "assets"
    ) {
        self.hierarchyStyle = hierarchyStyle
        self.rootNodeID = rootNodeID
        self.selectedNodeIDs = selectedNodeIDs
        self.includeFrontmatter = includeFrontmatter
        self.includeTableOfContents = includeTableOfContents
        self.includeExcerpts = includeExcerpts
        self.includeComments = includeComments
        self.includeSnapshots = includeSnapshots
        self.includePageCitations = includePageCitations
        self.includeTags = includeTags
        self.includeCrossLinks = includeCrossLinks
        self.includeColorSwatches = includeColorSwatches
        self.renderClozeAsHighlight = renderClozeAsHighlight
        self.useObsidianWikilinks = useObsidianWikilinks
        self.assetsFolderName = assetsFolderName
    }
}

public struct MarkdownExportResult: Sendable {
    public let markdown: String
    public let exportedFileURL: URL?
    public let copiedAssetURLs: [URL]
    public let nodeCount: Int
    public let excerptCount: Int

    public init(
        markdown: String,
        exportedFileURL: URL?,
        copiedAssetURLs: [URL],
        nodeCount: Int,
        excerptCount: Int
    ) {
        self.markdown = markdown
        self.exportedFileURL = exportedFileURL
        self.copiedAssetURLs = copiedAssetURLs
        self.nodeCount = nodeCount
        self.excerptCount = excerptCount
    }
}

public enum MarkdownExporter {
    private enum AssetSource { case file(URL), embedded(Data) }
    private typealias Asset = (source: AssetSource, relativeMarkdownPath: String)
    private typealias TopicImage = (data: Data, fileExtension: String)

    public static func exportString(
        studySet: StudySet,
        documents: [MarginDocument],
        nodes: [MindMapNode],
        excerpts: [Excerpt],
        frames: [MindMapFrame] = [],
        crossLinks: [CrossLink] = [],
        options: MarkdownExportOptions = .init()
    ) -> String {
        var assetCopies: [Asset] = []
        return buildMarkdown(
            studySet: studySet,
            documents: documents,
            nodes: nodes,
            excerpts: excerpts,
            frames: frames,
            crossLinks: crossLinks,
            options: options,
            copyAssets: false,
            topicImage: { _ in nil },
            assetPlan: &assetCopies
        ).markdown
    }

    @discardableResult
    public static func exportToFile(
        studySet: StudySet,
        documents: [MarginDocument],
        nodes: [MindMapNode],
        excerpts: [Excerpt],
        frames: [MindMapFrame] = [],
        crossLinks: [CrossLink] = [],
        to destinationURL: URL,
        options: MarkdownExportOptions = .init(),
        topicImages: [String: Data] = [:]
    ) throws -> MarkdownExportResult {
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        var assetPlan: [Asset] = []
        let built = try buildMarkdown(
            studySet: studySet,
            documents: documents,
            nodes: nodes,
            excerpts: excerpts,
            frames: frames,
            crossLinks: crossLinks,
            options: options,
            // Snapshot and comment options decide which links are rendered. Every
            // rendered media link needs its asset, even when snapshots are disabled.
            copyAssets: true,
            topicImage: { id in
                guard let data = topicImages[id] else { return nil }
                guard let ext = imageExtension(data) else {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "无法识别主题 \(id) 的图片格式"])
                }
                return (data, ext)
            },
            assetPlan: &assetPlan
        )

        let copiedURLs = try materializeAssets(assetPlan, relativeTo: parentDir)
        try Data(built.markdown.utf8).write(to: destinationURL, options: .atomic)
        return MarkdownExportResult(
            markdown: built.markdown,
            exportedFileURL: destinationURL,
            copiedAssetURLs: copiedURLs,
            nodeCount: built.exportedNodeCount,
            excerptCount: built.exportedExcerptCount
        )
    }

    private static func buildMarkdown(
        studySet: StudySet,
        documents: [MarginDocument],
        nodes: [MindMapNode],
        excerpts: [Excerpt],
        frames: [MindMapFrame],
        crossLinks: [CrossLink],
        options: MarkdownExportOptions,
        copyAssets: Bool,
        topicImage: (String) throws -> TopicImage?,
        assetPlan: inout [Asset]
    ) rethrows -> (markdown: String, exportedNodeCount: Int, exportedExcerptCount: Int) {
        let docMap = Dictionary(documents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let excerptMap = Dictionary(excerpts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let nodeByID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let isScopedExport = (options.rootNodeID != nil) || (options.selectedNodeIDs != nil)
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
        let activeNodes: [MindMapNode]
        if let scopedNodeIDs {
            activeNodes = nodes.filter { scopedNodeIDs.contains($0.id) }
        } else {
            activeNodes = nodes
        }
        let activeNodeIDs = Set(activeNodes.map(\.id))

        var childrenByParent: [String?: [MindMapNode]] = [:]
        for node in activeNodes {
            let candidateParent = node.parentID ?? node.childMindMapOwnerID
            let pid = (candidateParent != nil && candidateParent != node.id && activeNodeIDs.contains(candidateParent!)) ? candidateParent : nil
            childrenByParent[pid, default: []].append(node)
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

        // Precompute exact reachable subtree node IDs from `roots` so scoped exports never leak unrelated frames/links/counts.
        var reachableNodeIDs = Set<String>()
        var stack = roots.map(\.id)
        while let cur = stack.popLast() {
            if reachableNodeIDs.insert(cur).inserted {
                if let kids = childrenByParent[cur] {
                    stack.append(contentsOf: kids.map(\.id))
                }
            }
        }

        var outgoingLinks: [String: [CrossLink]] = [:]
        for link in crossLinks {
            if isScopedExport {
                guard reachableNodeIDs.contains(link.sourceNodeID),
                      reachableNodeIDs.contains(link.targetNodeID) else { continue }
            }
            outgoingLinks[link.sourceNodeID, default: []].append(link)
        }

        var visitedNodes = Set<String>()
        var referencedExcerptIDs = Set<String>()
        var treeLines: [String] = []

        for root in roots {
            try renderNodeTree(
                node: root,
                depth: 0,
                childrenByParent: childrenByParent,
                docMap: docMap,
                excerptMap: excerptMap,
                nodeByID: nodeByID,
                outgoingLinks: outgoingLinks,
                options: options,
                copyAssets: copyAssets,
                topicImage: topicImage,
                assetPlan: &assetPlan,
                visited: &visitedNodes,
                referencedExcerptIDs: &referencedExcerptIDs,
                into: &treeLines
            )
        }

        let scopedDocuments: [MarginDocument] = {
            guard isScopedExport else { return documents }
            var refDocIDs = Set<String>()
            for nid in visitedNodes {
                if let n = nodeByID[nid] {
                    if let did = n.documentID { refDocIDs.insert(did) }
                    if let eid = n.excerptID, let did = excerptMap[eid]?.documentID { refDocIDs.insert(did) }
                    for mid in n.mergedExcerptIDs {
                        if let did = excerptMap[mid]?.documentID { refDocIDs.insert(did) }
                    }
                }
            }
            return documents.filter { refDocIDs.contains($0.id) }
        }()

        let exportedNodeCount = visitedNodes.count
        let exportedExcerptCount = isScopedExport ? referencedExcerptIDs.count : excerpts.count

        let isoFormatter = ISO8601DateFormatter()
        var out: [String] = []

        if options.includeFrontmatter {
            out.append("---")
            out.append("title: \"\(escapeYAML(studySet.title))\"")
            if options.useObsidianWikilinks {
                out.append("aliases: [\"\(escapeYAML(studySet.title))\"]")
            }
            out.append("study_set_id: \"\(studySet.id)\"")
            out.append("exported_at: \"\(isoFormatter.string(from: Date()))\"")
            out.append("documents_count: \(scopedDocuments.count)")
            out.append("nodes_count: \(exportedNodeCount)")
            out.append("excerpts_count: \(exportedExcerptCount)")
            if !studySet.tags.isEmpty {
                let yamlTags = studySet.tags.map { "\"\(escapeYAML($0))\"" }.joined(separator: ", ")
                out.append("tags: [\(yamlTags)]")
            }
            out.append("---")
            out.append("")
        }

        out.append("# \(studySet.title)")
        out.append("")

        if !scopedDocuments.isEmpty {
            let docNames = scopedDocuments.map { doc in
                let extent = doc.format == .media ? doc.readingExtentLabel : "\(doc.pageCount)p"
                return options.useObsidianWikilinks ? "[[\(doc.title)]] (\(extent))" : "`\(doc.title)` (\(extent))"
            }.joined(separator: " · ")
            out.append("> **关联文献**：\(docNames)")
            out.append("")
        }

        if options.includeTableOfContents && roots.count > 1 && options.hierarchyStyle == .headingsAndBullets {
            out.append("## 目录导航")
            out.append("")
            for (idx, root) in roots.enumerated() {
                let headingTitle = effectiveNodeTitle(root)
                let anchor = slugifyAnchor(headingTitle)
                out.append("\(idx + 1). [\(headingTitle)](#\(anchor))")
            }
            out.append("")
        }

        let scopedFrameEntries: [(frame: MindMapFrame, memberTitles: [String])] = frames.compactMap { frame in
            if isScopedExport {
                guard !frame.nodeIDs.isEmpty,
                      frame.nodeIDs.allSatisfy({ visitedNodes.contains($0) }) else {
                    return nil
                }
            }
            let scopedMemberIDs = frame.nodeIDs.filter { visitedNodes.contains($0) }
            guard !scopedMemberIDs.isEmpty else { return nil }
            let titles = scopedMemberIDs.compactMap { nodeByID[$0] }.map { effectiveNodeTitle($0) }
            return titles.isEmpty ? nil : (frame, titles)
        }
        if !scopedFrameEntries.isEmpty {
            out.append("## 脑图分组框概览")
            out.append("")
            for entry in scopedFrameEntries {
                let swatch = MarginTokens.swatch(entry.frame.colorIndex)
                out.append("- **[\(entry.frame.title)]** (\(swatch.name))：\(entry.memberTitles.joined(separator: "、"))")
            }
            out.append("")
        }

        out.append(contentsOf: treeLines)

        let unmappedExcerpts = excerpts
            .filter { !referencedExcerptIDs.contains($0.id) && ($0.linkedNodeID == nil || !visitedNodes.contains($0.linkedNodeID!)) }
            .sorted {
                if $0.documentID != $1.documentID { return $0.documentID < $1.documentID }
                if $0.pageIndex != $1.pageIndex { return $0.pageIndex < $1.pageIndex }
                return $0.createdAt < $1.createdAt
            }

        if options.includeExcerpts && !unmappedExcerpts.isEmpty && options.rootNodeID == nil && options.selectedNodeIDs == nil {
            out.append("## 未入脑图摘录汇总")
            out.append("")
            for ex in unmappedExcerpts {
                let swatch = MarginTokens.swatch(ex.colorIndex)
                let docTitle = docMap[ex.documentID]?.title ?? "原文档"
                let text = formatClozeText(ex.effectiveClozeMarkup, renderAsHighlight: options.renderClozeAsHighlight)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let location = ex.mediaRange?.label ?? "p. \(ex.pageIndex + 1)"
                let citation = options.includePageCitations ? " — *[\(docTitle), \(location)]*" : ""
                let colorPrefix = options.includeColorSwatches ? "`[\(swatch.name)]` " : ""
                if !text.isEmpty {
                    let quoted = text.components(separatedBy: .newlines).map { "> \($0)" }.joined(separator: "\n")
                    out.append("\(quoted)")
                    out.append("> \(colorPrefix)\(citation)")
                } else if let ocr = ex.ocrText, !ocr.isEmpty {
                    out.append("> \(ocr)\(citation)")
                }
                if options.includeSnapshots, let imgPath = ex.imagePath, !imgPath.isEmpty {
                    let mdRel = registerAsset(sourcePath: imgPath, prefix: "excerpt_\(ex.id.prefix(8))", copyAssets: copyAssets, assetPlan: &assetPlan, folderName: options.assetsFolderName)
                    out.append("")
                    out.append("![摘录截图 \(location)](\(mdRel))")
                }
                if options.includeComments {
                    let comment = normalizedReaderCommentText(ex.commentText)
                    if !comment.isEmpty {
                        out.append("")
                        out.append("- **批注**：\(comment.replacingOccurrences(of: "\n", with: "\n  "))")
                    }
                }
                if options.includeTags {
                    let tags = Array(Set(ex.tags.compactMap { raw -> String? in
                        let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !tag.isEmpty, tag != "#" else { return nil }
                        return tag.hasPrefix("#") ? tag : "#\(tag)"
                    })).sorted()
                    if !tags.isEmpty {
                        out.append("")
                        out.append(tags.joined(separator: " "))
                    }
                }
                out.append("")
            }
        }

        let finalMarkdown = out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        return (finalMarkdown, exportedNodeCount, exportedExcerptCount)
    }

    private static func normalizedReaderCommentText(_ raw: String?) -> String {
        (raw ?? "").replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func renderNodeTree(
        node: MindMapNode,
        depth: Int,
        childrenByParent: [String?: [MindMapNode]],
        docMap: [String: MarginDocument],
        excerptMap: [String: Excerpt],
        nodeByID: [String: MindMapNode],
        outgoingLinks: [String: [CrossLink]],
        options: MarkdownExportOptions,
        copyAssets: Bool,
        topicImage: (String) throws -> TopicImage?,
        assetPlan: inout [Asset],
        visited: inout Set<String>,
        referencedExcerptIDs: inout Set<String>,
        into out: inout [String]
    ) rethrows {
        guard !visited.contains(node.id) else { return }
        visited.insert(node.id)

        if let eid = node.excerptID { referencedExcerptIDs.insert(eid) }
        for mid in node.mergedExcerptIDs { referencedExcerptIDs.insert(mid) }

        let title = effectiveNodeTitle(node)
        let swatch = MarginTokens.swatch(node.colorIndex)
        let colorTag = options.includeColorSwatches ? " `[\(swatch.name)]`" : ""

        let docID = node.documentID ?? node.excerptID.flatMap { excerptMap[$0]?.documentID }
        let pageIdx = node.pageIndex ?? node.excerptID.flatMap { excerptMap[$0]?.pageIndex }
        let citationBadge: String = {
            guard options.includePageCitations else { return "" }
            let docTitle = docID.flatMap { docMap[$0]?.title } ?? "原文档"
            if let range = node.excerptID.flatMap({ excerptMap[$0]?.mediaRange }) {
                return " *[\(docTitle), \(range.label)]*"
            }
            guard let pageIdx else { return "" }
            return " *([\(docTitle), p. \(pageIdx + 1)](aexus-margin://jump?doc=\(docID ?? "")&page=\(pageIdx + 1)&node=\(node.id)))*"
        }()

        let useHeading = (options.hierarchyStyle == .headingsAndBullets && depth <= 3)
        let bulletIndent: String
        if useHeading {
            let hashes = String(repeating: "#", count: min(6, depth + 2))
            out.append("\(hashes) \(title)\(colorTag)\(citationBadge)")
            out.append("")
            bulletIndent = ""
        } else {
            let level = options.hierarchyStyle == .pureIndentedOutline ? depth : max(0, depth - 4)
            bulletIndent = String(repeating: "  ", count: level)
            out.append("\(bulletIndent)- **\(title)**\(colorTag)\(citationBadge)")
        }

        let contentIndent = useHeading ? "" : (bulletIndent + "  ")

        if options.includeExcerpts {
            var quoteBlocks: [String] = []
            if let eid = node.excerptID, let ex = excerptMap[eid] {
                let formatted = formatClozeText(ex.effectiveClozeMarkup, renderAsHighlight: options.renderClozeAsHighlight)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !formatted.isEmpty && formatted != title {
                    quoteBlocks.append(formatted)
                } else if let ocr = ex.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty, ocr != title {
                    quoteBlocks.append(ocr)
                }
            } else {
                let rawBody = formatClozeText(node.bodyText, renderAsHighlight: options.renderClozeAsHighlight)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !rawBody.isEmpty && rawBody != title {
                    quoteBlocks.append(rawBody)
                }
            }

            for mid in node.mergedExcerptIDs where mid != node.excerptID {
                if let mex = excerptMap[mid] {
                    let mText = formatClozeText(mex.effectiveClozeMarkup, renderAsHighlight: options.renderClozeAsHighlight)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !mText.isEmpty && !quoteBlocks.contains(mText) {
                        let location = mex.mediaRange?.label ?? "p. \(mex.pageIndex + 1)"
                        let mPage = options.includePageCitations ? " *(\(location))*" : ""
                        quoteBlocks.append("\(mText)\(mPage)")
                    }
                }
            }

            for block in quoteBlocks {
                for line in block.components(separatedBy: .newlines) {
                    out.append("\(contentIndent)> \(line)")
                }
                if useHeading { out.append("") }
            }
        }

        if options.includeSnapshots {
            var snapPaths: [String] = []
            if let primary = node.imagePath ?? node.excerptID.flatMap({ excerptMap[$0]?.imagePath }), !primary.isEmpty {
                snapPaths.append(primary)
            }
            for mid in node.mergedExcerptIDs {
                if let mImg = excerptMap[mid]?.imagePath, !mImg.isEmpty, !snapPaths.contains(mImg) {
                    snapPaths.append(mImg)
                }
            }
            var includedNativeImage = false
            if let native = try topicImage(node.id) {
                // Migrated capture topics often contain the same bytes as their
                // source snapshot. An archived copy also survives a missing original.
                let primary = snapPaths.first.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                let original = primary.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
                if native.data != original {
                    let name = "topic_\(digest(native.data)).\(native.fileExtension)"
                    let path = "\(options.assetsFolderName)/\(name)"
                    assetPlan.append((.embedded(native.data), path))
                    out.append("\(contentIndent)![\(escapedImageTitle(title))](\(escapedAssetPath(path)))")
                    includedNativeImage = true
                    if let primary, !FileManager.default.fileExists(atPath: primary.path) { snapPaths.removeFirst() }
                }
            }
            for (imgIdx, snapPath) in snapPaths.enumerated() {
                let relPath = registerAsset(
                    sourcePath: snapPath,
                    prefix: imgIdx == 0 ? "node_\(node.id.prefix(8))" : "node_\(node.id.prefix(8))_m\(imgIdx)",
                    copyAssets: copyAssets,
                    assetPlan: &assetPlan,
                    folderName: options.assetsFolderName
                )
                let alt = imgIdx == 0 && !includedNativeImage ? title : "\(title) · 摘录图 \(imgIdx + 1)"
                out.append("\(contentIndent)![\(escapedImageTitle(alt))](\(relPath))")
            }
            if (!snapPaths.isEmpty || includedNativeImage) && useHeading { out.append("") }
        }

        if options.includeComments && !node.comments.isEmpty {
            for comment in node.comments {
                let trimmed = normalizedReaderCommentText(comment.content)
                switch comment.kind {
                case .plainText, .markdown:
                    if !trimmed.isEmpty {
                        let indentedComment = trimmed.replacingOccurrences(of: "\n", with: "\n\(contentIndent)  ")
                        out.append("\(contentIndent)- **批注**：\(indentedComment)")
                    }
                case .latex:
                    if !trimmed.isEmpty {
                        if trimmed.contains("\n") || trimmed.hasPrefix("$$") {
                            let cleanFormula = trimmed
                                .trimmingCharacters(in: CharacterSet(charactersIn: "$"))
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            out.append("\(contentIndent)$$")
                            for fLine in cleanFormula.components(separatedBy: .newlines) {
                                out.append("\(contentIndent)\(fLine)")
                            }
                            out.append("\(contentIndent)$$")
                        } else {
                            let cleanFormula = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "$"))
                            out.append("\(contentIndent)$$\(cleanFormula)$$")
                        }
                    }
                case .image:
                    if let cImg = comment.imagePath, !cImg.isEmpty {
                        let relPath = registerAsset(
                            sourcePath: cImg,
                            prefix: "comment_\(comment.id.prefix(8))",
                            copyAssets: copyAssets,
                            assetPlan: &assetPlan,
                            folderName: options.assetsFolderName
                        )
                        out.append("\(contentIndent)![评论配图](\(relPath))")
                    }
                case .drawing:
                    if let dImg = comment.imagePath, !dImg.isEmpty {
                        let relPath = registerAsset(
                            sourcePath: dImg,
                            prefix: "drawing_\(comment.id.prefix(8))",
                            copyAssets: copyAssets,
                            assetPlan: &assetPlan,
                            folderName: options.assetsFolderName
                        )
                        out.append("\(contentIndent)![手绘涂鸦](\(relPath))")
                    } else if !comment.drawingStrokes.isEmpty {
                        out.append("\(contentIndent)- *手绘涂鸦（共 \(comment.drawingStrokes.count) 笔）*")
                    }
                }
            }
            if useHeading { out.append("") }
        }

        if options.includeComments {
            var seenComments = Set(node.comments.map { normalizedReaderCommentText($0.content) }.filter { !$0.isEmpty })
            let sourceExcerptIDs = [node.excerptID].compactMap { $0 } + node.mergedExcerptIDs
            var appendedReaderComment = false
            for excerptID in sourceExcerptIDs {
                let comment = normalizedReaderCommentText(excerptMap[excerptID]?.commentText)
                guard !comment.isEmpty, seenComments.insert(comment).inserted else { continue }
                let indentedComment = comment.replacingOccurrences(of: "\n", with: "\n\(contentIndent)  ")
                out.append("\(contentIndent)- **批注**：\(indentedComment)")
                appendedReaderComment = true
            }
            if appendedReaderComment && useHeading { out.append("") }
        }

        if options.includeCrossLinks {
            let links = outgoingLinks[node.id] ?? []
            for link in links {
                if let target = nodeByID[link.targetNodeID] {
                    let targetTitle = effectiveNodeTitle(target)
                    let labelPart = link.label.isEmpty ? "关联" : link.label
                    let arrow = link.style == .bidirectional ? "⟷" : "⟶"
                    let formattedTarget = options.useObsidianWikilinks ? "[[\(targetTitle)]]" : "**\(targetTitle)**"
                    out.append("\(contentIndent)- 🔗 *\(labelPart)* \(arrow) \(formattedTarget)")
                }
            }
            if !links.isEmpty && useHeading { out.append("") }
        }

        if options.includeTags && !node.tags.isEmpty {
            let formattedTags = node.tags.map { $0.hasPrefix("#") ? "`\($0)`" : "`#\($0)`" }.joined(separator: " ")
            out.append("\(contentIndent)\(formattedTags)")
            if useHeading { out.append("") }
        }

        let children = childrenByParent[node.id] ?? []
        for child in children {
            try renderNodeTree(
                node: child,
                depth: depth + 1,
                childrenByParent: childrenByParent,
                docMap: docMap,
                excerptMap: excerptMap,
                nodeByID: nodeByID,
                outgoingLinks: outgoingLinks,
                options: options,
                copyAssets: copyAssets,
                topicImage: topicImage,
                assetPlan: &assetPlan,
                visited: &visited,
                referencedExcerptIDs: &referencedExcerptIDs,
                into: &out
            )
        }
    }

    // MARK: - Import Markdown Outline into MindMap Nodes

    public static func importOutline(
        markdown: String,
        studySetID: String,
        defaultDocumentID: String? = nil
    ) -> [MindMapNode] {
        var result: [MindMapNode] = []
        var headingStack: [(level: Int, id: String)] = []
        var bulletStack: [(indent: Int, id: String)] = []
        var siblingCounter: [String?: Int] = [:]
        var yCursor: Double = 80

        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var inFrontmatter = false
        var lineIdx = 0

        while lineIdx < lines.count {
            let rawLine = lines[lineIdx]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if lineIdx == 0 && trimmed == "---" {
                inFrontmatter = true
                lineIdx += 1
                continue
            }
            if inFrontmatter {
                if trimmed == "---" { inFrontmatter = false }
                lineIdx += 1
                continue
            }

            if trimmed.hasPrefix("# ") && result.isEmpty && headingStack.isEmpty {
                lineIdx += 1
                continue
            }

            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" }).count
                let afterHashes = trimmed.dropFirst(hashes)
                if afterHashes.first == " " {
                    let rawTitle = String(afterHashes.dropFirst()).trimmingCharacters(in: .whitespaces)
                    while let last = headingStack.last, last.level >= hashes {
                        headingStack.removeLast()
                    }
                    bulletStack.removeAll()
                    let parentID = headingStack.last?.id
                    let nodeID = UUID().uuidString
                    let order = siblingCounter[parentID, default: 0]
                    siblingCounter[parentID] = order + 1

                    let parsedPage = extractPageIndexFromCitation(in: rawTitle)
                    let cleanTitle = stripCitationSuffix(from: rawTitle)
                    let depth = headingStack.count
                    let node = MindMapNode(
                        id: nodeID,
                        studySetID: studySetID,
                        parentID: parentID,
                        title: cleanTitle,
                        documentID: defaultDocumentID,
                        pageIndex: parsedPage,
                        colorIndex: depth % 12,
                        x: 80 + Double(depth) * 300,
                        y: yCursor,
                        sortOrder: order
                    )
                    yCursor += 116
                    result.append(node)
                    headingStack.append((level: hashes, id: nodeID))
                    lineIdx += 1
                    continue
                }
            }

            if trimmed.hasPrefix("$$") {
                if !result.isEmpty {
                    if trimmed.count > 4 && trimmed.hasSuffix("$$") {
                        let inlineLatex = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !inlineLatex.isEmpty {
                            result[result.count - 1].comments.append(CommentBlock(kind: .latex, content: inlineLatex))
                        }
                        lineIdx += 1
                        continue
                    } else {
                        var mathLines: [String] = []
                        let mathIndent = indentationWidth(rawLine)
                        let afterOpen = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                        if !afterOpen.isEmpty { mathLines.append(afterOpen) }
                        lineIdx += 1
                        while lineIdx < lines.count {
                            let mathLine = removingIndentation(lines[lineIdx], columns: mathIndent)
                            let mTrimmed = mathLine.trimmingCharacters(in: .whitespaces)
                            if mTrimmed == "$$" {
                                lineIdx += 1
                                break
                            } else if mTrimmed.hasSuffix("$$") {
                                if let closingRange = mathLine.range(of: "$$", options: .backwards) {
                                    let beforeClose = String(mathLine[..<closingRange.lowerBound])
                                    if !beforeClose.trimmingCharacters(in: .whitespaces).isEmpty {
                                        mathLines.append(beforeClose)
                                    }
                                }
                                lineIdx += 1
                                break
                            }
                            mathLines.append(mathLine)
                            lineIdx += 1
                        }
                        let formula = mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !formula.isEmpty {
                            result[result.count - 1].comments.append(CommentBlock(kind: .latex, content: formula))
                        }
                        continue
                    }
                }
            }

            if trimmed.hasPrefix("`#") && !result.isEmpty {
                let extractedTags = trimmed
                    .components(separatedBy: .whitespaces)
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "`#")) }
                    .filter { !$0.isEmpty }
                for t in extractedTags where !result[result.count - 1].tags.contains(t) {
                    result[result.count - 1].tags.append(t)
                }
                lineIdx += 1
                continue
            }

            if trimmed.hasPrefix("> ") || trimmed == ">" {
                let quoteLine = String(trimmed.dropFirst(trimmed.hasPrefix("> ") ? 2 : 1))
                if quoteLine.hasPrefix("**关联文献**") {
                    lineIdx += 1
                    continue
                }
                if !result.isEmpty {
                    let restoredCloze = restoreObsidianHighlightToClozeIfNeeded(quoteLine)
                    let existing = result[result.count - 1].bodyText
                    result[result.count - 1].bodyText = existing.isEmpty ? restoredCloze : (existing + "\n" + restoredCloze)
                }
                lineIdx += 1
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let leadingSpaces = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
                let itemContent = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)

                if itemContent.hasPrefix("**批注**：") || itemContent.hasPrefix("**批注**:") {
                    guard !result.isEmpty else {
                        lineIdx += 1
                        continue
                    }
                    let prefix = itemContent.hasPrefix("**批注**：") ? "**批注**：" : "**批注**:"
                    var commentLines = [String(itemContent.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)]
                    let continuationIndent = leadingSpaces + 2
                    var nextIndex = lineIdx + 1
                    while nextIndex < lines.count {
                        let nextLine = lines[nextIndex]
                        let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                        if indentationWidth(nextLine) >= continuationIndent {
                            commentLines.append(removingIndentation(nextLine, columns: continuationIndent))
                        } else if nextTrimmed.isEmpty {
                            var lookahead = nextIndex + 1
                            while lookahead < lines.count,
                                  lines[lookahead].trimmingCharacters(in: .whitespaces).isEmpty {
                                lookahead += 1
                            }
                            guard lookahead < lines.count,
                                  indentationWidth(lines[lookahead]) >= continuationIndent
                                    || !isCommentBoundary(lines[lookahead]) else { break }
                            commentLines.append("")
                        } else {
                            // Older exports emitted unindented continuation lines.
                            guard !isCommentBoundary(nextLine) else { break }
                            commentLines.append(nextLine)
                        }
                        nextIndex += 1
                    }
                    let content = commentLines.joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !content.isEmpty {
                        result[result.count - 1].comments.append(CommentBlock(kind: .plainText, content: content))
                    }
                    lineIdx = nextIndex
                    continue
                }
                if itemContent.hasPrefix("🔗 ") {
                    lineIdx += 1
                    continue
                }

                while let last = bulletStack.last, last.indent >= leadingSpaces {
                    bulletStack.removeLast()
                }
                let parentID = bulletStack.last?.id ?? headingStack.last?.id
                let nodeID = UUID().uuidString
                let order = siblingCounter[parentID, default: 0]
                siblingCounter[parentID] = order + 1

                let parsedPage = extractPageIndexFromCitation(in: itemContent)
                let cleanTitle = stripBoldWrapper(stripCitationSuffix(from: itemContent))
                let depth = headingStack.count + bulletStack.count
                let node = MindMapNode(
                    id: nodeID,
                    studySetID: studySetID,
                    parentID: parentID,
                    title: cleanTitle,
                    documentID: defaultDocumentID,
                    pageIndex: parsedPage,
                    colorIndex: depth % 12,
                    x: 80 + Double(depth) * 300,
                    y: yCursor,
                    sortOrder: order
                )
                yCursor += 108
                result.append(node)
                bulletStack.append((indent: leadingSpaces, id: nodeID))
            }

            lineIdx += 1
        }

        return result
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
        if trimmed.hasPrefix("#") {
            let hashes = trimmed.prefix(while: { $0 == "#" }).count
            if trimmed.dropFirst(hashes).first == " " { return true }
        }
        return trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ")
            || trimmed.hasPrefix(">") || trimmed.hasPrefix("![")
            || trimmed.hasPrefix("$$") || trimmed.hasPrefix("`#") || trimmed == "---"
    }

    private static func effectiveNodeTitle(_ node: MindMapNode) -> String {
        let clean = stripInlineMN4HTML(node.title).trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { return clean }
        let body = stripInlineMN4HTML(node.bodyText).trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty {
            let singleLine = body.replacingOccurrences(of: "\n", with: " ")
            return singleLine.count > 64 ? String(singleLine.prefix(64)) + "…" : singleLine
        }
        if let firstComment = node.comments.first(where: { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            let singleLine = stripInlineMN4HTML(firstComment.content)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ")
            return singleLine.count > 48 ? String(singleLine.prefix(48)) + "…" : singleLine
        }
        if let img = node.imagePath, !img.isEmpty {
            return node.pageIndex.map { "插图摘录 · P.\($0 + 1)" } ?? "插图摘录"
        }
        if let pIdx = node.pageIndex {
            return "页码卡片 · P.\(pIdx + 1)"
        }
        return "空白卡片"
    }

    private static func stripInlineMN4HTML(_ raw: String) -> String {
        guard raw.contains("<") || raw.contains("&") else { return raw }
        var work = raw
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
        if let tagRegex = try? NSRegularExpression(pattern: #"</?(?:b|strong|i|em|u|s|span|font|p|div)(?:\s+[^>]*)?>"#, options: [.caseInsensitive]) {
            let ns = work as NSString
            work = tagRegex.stringByReplacingMatches(in: work, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        return work
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func formatClozeText(_ raw: String, renderAsHighlight: Bool) -> String {
        guard renderAsHighlight, (raw.contains("{{c") || raw.contains("{{C")) else { return raw }
        let pattern = #"\{\{[cC]\d+::((?:(?!::|\}\}).)+)(?:::[^{}]*)?\}\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return raw }
        let ns = raw as NSString
        return regex.stringByReplacingMatches(in: raw, range: NSRange(location: 0, length: ns.length), withTemplate: "==$1==")
    }

    private static func registerAsset(
        sourcePath: String,
        prefix: String,
        copyAssets: Bool,
        assetPlan: inout [Asset],
        folderName: String
    ) -> String {
        let expandedPath = (sourcePath as NSString).expandingTildeInPath
        let srcURL = URL(fileURLWithPath: expandedPath).standardizedFileURL
        let ext = srcURL.pathExtension.isEmpty ? "png" : srcURL.pathExtension
        let safeBase = srcURL.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: " ", with: "_")
        let safePrefix = prefix.contains("/") || prefix.contains("\\") ? "asset_" + digest(Data(prefix.utf8)) : prefix
        let filename = "\(safePrefix)_\(safeBase).\(ext)"
        let rel = "\(folderName)/\(filename)"
        if copyAssets {
            // Keep filesystem paths unescaped; URL escaping belongs only in Markdown.
            assetPlan.append((.file(srcURL), rel))
        }
        return escapedAssetPath(rel)
    }

    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func imageExtension(_ bytes: Data) -> String? {
        if let source = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(source) > 0,
           let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
           let ext = type.preferredFilenameExtension { return ext }
        // ImageIO support for SVG varies by OS version. Preserve vector bytes.
        let header = String(decoding: bytes.prefix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let svgRoot = #"^(?:<\?[^>]*>\s*|<!--[\s\S]*?-->\s*|<!DOCTYPE\s+svg[^>]*>\s*)*<svg[\s>/]"#
        if header.hasPrefix("<"), header.range(of: svgRoot, options: .regularExpression) != nil { return "svg" }
        return nil
    }

    private static func escapedImageTitle(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
    }

    private static func escapedAssetPath(_ path: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }

    private static func materializeAssets(
        _ assetPlan: [Asset],
        relativeTo parentDir: URL
    ) throws -> [URL] {
        guard !assetPlan.isEmpty else { return [] }
        let fm = FileManager.default
        let stagingDir = parentDir.appendingPathComponent(".aexus-md-assets-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        var prepared: [(stagedURL: URL, destinationURL: URL)] = []
        var exportedURLs: [URL] = []
        var seenDestinations = Set<String>()
        for (index, item) in assetPlan.enumerated() {
            let destinationURL = parentDir.appendingPathComponent(item.relativeMarkdownPath)
                .standardizedFileURL
            guard seenDestinations.insert(destinationURL.path).inserted else { continue }

            let stagedURL = stagingDir.appendingPathComponent(String(index))
            switch item.source {
            case .file(let source):
                let sourceURL = source.standardizedFileURL.resolvingSymlinksInPath()
                let sourceAttributes = try fm.attributesOfItem(atPath: sourceURL.path)
                let resolvedDestination = destinationURL.resolvingSymlinksInPath()
                let destinationAttributes = try? fm.attributesOfItem(atPath: resolvedDestination.path)
                let sameIdentity: Bool = {
                    guard let sourceDevice = sourceAttributes[.systemNumber] as? NSNumber,
                          let sourceInode = sourceAttributes[.systemFileNumber] as? NSNumber,
                          let destinationDevice = destinationAttributes?[.systemNumber] as? NSNumber,
                          let destinationInode = destinationAttributes?[.systemFileNumber] as? NSNumber else {
                        return false
                    }
                    return sourceDevice.uint64Value == destinationDevice.uint64Value
                        && sourceInode.uint64Value == destinationInode.uint64Value
                }()
                if sourceURL == resolvedDestination || sameIdentity {
                    exportedURLs.append(destinationURL)
                    continue
                }
                try fm.copyItem(at: sourceURL, to: stagedURL)
            case .embedded(let data):
                try data.write(to: stagedURL)
            }
            prepared.append((stagedURL, destinationURL))
            exportedURLs.append(destinationURL)
        }

        for item in prepared {
            try fm.createDirectory(at: item.destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: item.destinationURL.path) {
                _ = try fm.replaceItemAt(
                    item.destinationURL,
                    withItemAt: item.stagedURL,
                    backupItemName: nil,
                    options: .usingNewMetadataOnly
                )
            } else {
                try fm.moveItem(at: item.stagedURL, to: item.destinationURL)
            }
        }
        return exportedURLs
    }

    private static func escapeYAML(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func slugifyAnchor(_ title: String) -> String {
        title.lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func stripCitationSuffix(from raw: String) -> String {
        var cleaned = raw
        if let range = cleaned.range(of: " *([", options: .backwards) {
            cleaned = String(cleaned[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        if let swRange = cleaned.range(of: " `[", options: .backwards), cleaned.hasSuffix("]`") {
            cleaned = String(cleaned[..<swRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return cleaned
    }

    private static func extractPageIndexFromCitation(in raw: String) -> Int? {
        let pattern = #"p\.\s*(\d+)\]\(aexus-margin://jump"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = raw as NSString
        guard let m = regex.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2,
              let page1 = Int(ns.substring(with: m.range(at: 1))),
              page1 >= 1 else { return nil }
        return page1 - 1
    }

    private static func restoreObsidianHighlightToClozeIfNeeded(_ raw: String) -> String {
        guard raw.contains("=="), !raw.contains("{{c") else { return raw }
        let pattern = #"==([^=\n]+)=="#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return raw }
        let ns = raw as NSString
        let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return raw }
        var out = raw
        for (idx, m) in matches.enumerated().reversed() where m.numberOfRanges >= 2 {
            let inner = ns.substring(with: m.range(at: 1))
            if let swiftRange = Range(m.range, in: out) {
                out.replaceSubrange(swiftRange, with: "{{c\(idx + 1)::\(inner)}}")
            }
        }
        return out
    }

    private static func stripBoldWrapper(_ raw: String) -> String {
        if raw.hasPrefix("**") && raw.hasSuffix("**") && raw.count > 4 {
            return String(raw.dropFirst(2).dropLast(2))
        }
        return raw
    }
}
