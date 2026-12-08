import Foundation
import AexusCore

public enum OutlineSortMode: String, CaseIterable, Sendable {
    case manualOrder
    case documentPage
    case colorGroup
    case updatedTime

    public var displayTitle: String {
        switch self {
        case .manualOrder: return "大纲顺序"
        case .documentPage: return "以文档页排序"
        case .colorGroup: return "以颜色排序"
        case .updatedTime: return "以日期排序"
        }
    }

    public var iconName: String {
        switch self {
        case .manualOrder: return "list.bullet.indent"
        case .documentPage: return "book.pages"
        case .colorGroup: return "paintpalette"
        case .updatedTime: return "clock"
        }
    }

    var readerIconKind: ReaderIconKind {
        switch self {
        case .manualOrder: return .outlineHierarchy
        case .documentPage: return .libraryDocuments
        case .colorGroup: return .libraryTag
        case .updatedTime: return .refresh
        }
    }
}

public struct FlattenedOutlineRow: Identifiable, Hashable, Sendable {
    public let node: MindMapNode
    public let depth: Int
    public let hasChildren: Bool
    public let totalDescendantCount: Int
    public let isAncestorContextOnly: Bool
    public let ancestorGuidesMask: [Bool]
    public let isLastSibling: Bool

    public init(
        node: MindMapNode,
        depth: Int,
        hasChildren: Bool,
        totalDescendantCount: Int,
        isAncestorContextOnly: Bool,
        ancestorGuidesMask: [Bool] = [],
        isLastSibling: Bool = false
    ) {
        self.node = node
        self.depth = depth
        self.hasChildren = hasChildren
        self.totalDescendantCount = totalDescendantCount
        self.isAncestorContextOnly = isAncestorContextOnly
        self.ancestorGuidesMask = ancestorGuidesMask
        self.isLastSibling = isLastSibling
    }

    public var id: String { node.id }
}

public enum OutlineTreeFlattener {
    // The outline draws at most fourteen indent columns, even for deeper trees.
    static let maximumVisibleGuideDepth = 14

    /// Flatten the scoped tree while retaining ancestors of filtered matches.
    /// Whole-study mode uses the caller's full study-set node collection and ignores
    /// the active child map and focused branch without changing navigation state.
    public static func flatten(
        allNodes: [MindMapNode],
        excerpts: [Excerpt],
        activeChildMapOwnerID: String?,
        focusedBranchNodeID: String?,
        filterCriteria: MindMapFilterCriteria,
        sortMode: OutlineSortMode,
        searchesTitlesOnly: Bool = false,
        searchesEntireStudySet: Bool = false
    ) -> [FlattenedOutlineRow] {
        project(
            allNodes: allNodes, excerpts: excerpts,
            activeChildMapOwnerID: activeChildMapOwnerID,
            focusedBranchNodeID: focusedBranchNodeID,
            filterCriteria: filterCriteria, sortMode: sortMode,
            searchesTitlesOnly: searchesTitlesOnly,
            searchesEntireStudySet: searchesEntireStudySet,
            includesCollapsedDescendants: false
        )
    }

    /// Structural commands use the same scope and depths without hiding folded children.
    static func expandedRows(
        allNodes: [MindMapNode],
        activeChildMapOwnerID: String?,
        focusedBranchNodeID: String?,
        searchesEntireStudySet: Bool = false
    ) -> [FlattenedOutlineRow] {
        project(
            allNodes: allNodes, excerpts: [],
            activeChildMapOwnerID: activeChildMapOwnerID,
            focusedBranchNodeID: focusedBranchNodeID,
            filterCriteria: MindMapFilterCriteria(), sortMode: .manualOrder,
            searchesTitlesOnly: false,
            searchesEntireStudySet: searchesEntireStudySet,
            includesCollapsedDescendants: true
        )
    }

    private static func project(
        allNodes: [MindMapNode],
        excerpts: [Excerpt],
        activeChildMapOwnerID: String?,
        focusedBranchNodeID: String?,
        filterCriteria: MindMapFilterCriteria,
        sortMode: OutlineSortMode,
        searchesTitlesOnly: Bool,
        searchesEntireStudySet: Bool,
        includesCollapsedDescendants: Bool
    ) -> [FlattenedOutlineRow] {
        var nodeByID: [String: MindMapNode] = [:]
        var scopedIDs: [String] = []
        nodeByID.reserveCapacity(allNodes.count)
        scopedIDs.reserveCapacity(allNodes.count)
        for node in allNodes {
            let isInScope: Bool
            if searchesEntireStudySet {
                isInScope = true
            } else if let owner = activeChildMapOwnerID {
                isInScope = node.childMindMapOwnerID == owner || node.id == owner
            } else {
                isInScope = node.childMindMapOwnerID == nil
            }
            guard isInScope else { continue }
            // Repeated imported IDs retain their latest value without trapping.
            if nodeByID.updateValue(node, forKey: node.id) == nil {
                scopedIDs.append(node.id)
            }
        }
        guard !scopedIDs.isEmpty else { return [] }

        func precedes(_ lhsID: String, _ rhsID: String) -> Bool {
            guard let lhs = nodeByID[lhsID], let rhs = nodeByID[rhsID] else {
                return lhsID < rhsID
            }
            switch sortMode {
            case .manualOrder:
                break
            case .documentPage:
                let lhsPage = lhs.pageIndex ?? Int.max
                let rhsPage = rhs.pageIndex ?? Int.max
                if lhsPage != rhsPage { return lhsPage < rhsPage }
            case .colorGroup:
                if lhs.colorIndex != rhs.colorIndex { return lhs.colorIndex < rhs.colorIndex }
            case .updatedTime:
                // Keep the stored case name compatible; reader's date order is
                // creation order, so editing a card must not move its row.
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhsID < rhsID
        }

        var rawChildren: [String: [String]] = [:]
        var roots: [String] = []
        for id in scopedIDs {
            guard let node = nodeByID[id] else { continue }
            if !searchesEntireStudySet, let owner = activeChildMapOwnerID, id == owner {
                roots.append(id)
            } else if let parent = node.parentID, nodeByID[parent] != nil {
                rawChildren[parent, default: []].append(id)
            } else {
                roots.append(id)
            }
        }
        roots.sort(by: precedes)
        for id in Array(rawChildren.keys) {
            rawChildren[id]?.sort(by: precedes)
        }
        let focusedID: String? = searchesEntireStudySet
            ? nil
            : focusedBranchNodeID.flatMap { nodeByID[$0] == nil ? nil : $0 }
        if let focusedID { roots = [focusedID] }

        struct Entry {
            let id: String
            let parentID: String?
        }
        var orderedEntries: [Entry] = []
        var parentByID: [String: String] = [:]
        var children: [String: [String]] = [:]
        var projectedRoots: [String] = []
        var visited = Set<String>()
        orderedEntries.reserveCapacity(scopedIDs.count)
        visited.reserveCapacity(scopedIDs.count)

        // Build an acyclic projection iteratively. A malformed cycle is shown once,
        // and cannot overflow the call stack or count its own root as a descendant.
        func collect(_ rootID: String) {
            var pending = [Entry(id: rootID, parentID: nil)]
            while let entry = pending.popLast() {
                guard visited.insert(entry.id).inserted else { continue }
                orderedEntries.append(entry)
                if let parent = entry.parentID {
                    parentByID[entry.id] = parent
                    children[parent, default: []].append(entry.id)
                } else {
                    projectedRoots.append(entry.id)
                }
                for child in (rawChildren[entry.id] ?? []).reversed() {
                    pending.append(Entry(id: child, parentID: entry.id))
                }
            }
        }
        for root in roots { collect(root) }
        if focusedID == nil {
            for id in scopedIDs.filter({ !visited.contains($0) }).sorted(by: precedes) {
                collect(id)
            }
        }

        var descendantCounts: [String: Int] = [:]
        descendantCounts.reserveCapacity(orderedEntries.count)
        for entry in orderedEntries.reversed() {
            if let parent = entry.parentID {
                let childCount = descendantCounts[entry.id, default: 0] + 1
                descendantCounts[parent, default: 0] += childCount
            }
        }

        let isFilterActive = filterCriteria.isActive
        var directMatches = Set<String>()
        var visibleIDs = Set<String>()
        if isFilterActive {
            let excerptByID = Dictionary(excerpts.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            let searchText = filterCriteria.searchText
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            // Keep every non-text criterion in the shared matcher so category
            // unions, cross-category intersections and cloze rules stay unchanged.
            var nonTextCriteria = filterCriteria
            nonTextCriteria.searchText = ""

            func matchesSearch(_ node: MindMapNode) -> Bool {
                guard !searchText.isEmpty else { return true }
                if searchesTitlesOnly {
                    return node.title.lowercased().contains(searchText)
                }

                var textCriteria = MindMapFilterCriteria()
                textCriteria.searchText = searchText
                return textCriteria.matches(
                    node: node,
                    excerpt: node.excerptID.flatMap { excerptByID[$0] },
                    additionalExcerpts: node.mergedExcerptIDs.compactMap { excerptByID[$0] }
                )
            }

            for entry in orderedEntries {
                guard let node = nodeByID[entry.id],
                      nonTextCriteria.matches(node: node, excerpt: node.excerptID.flatMap { excerptByID[$0] }),
                      matchesSearch(node) else {
                    continue
                }
                directMatches.insert(entry.id)
                var current: String? = entry.id
                // Each ancestor is added at most once across all matches.
                while let id = current, visibleIDs.insert(id).inserted {
                    current = parentByID[id]
                }
            }
        }
        func visibleSlice(_ ids: [String]) -> [String] {
            isFilterActive ? ids.filter { visibleIDs.contains($0) } : ids
        }

        struct RowEntry {
            let id: String
            let depth: Int
            let isLast: Bool
            let guides: [Bool]
        }
        var pendingRows: [RowEntry] = []
        func pushRows(_ ids: [String], depth: Int, guides: [Bool]) {
            for (index, id) in ids.enumerated().reversed() {
                pendingRows.append(RowEntry(id: id, depth: depth, isLast: index == ids.count - 1, guides: guides))
            }
        }
        pushRows(visibleSlice(projectedRoots), depth: 0, guides: [])
        var rows: [FlattenedOutlineRow] = []
        rows.reserveCapacity(orderedEntries.count)
        while let entry = pendingRows.popLast() {
            guard let node = nodeByID[entry.id] else { continue }
            let childIDs = children[entry.id] ?? []
            rows.append(FlattenedOutlineRow(
                node: node,
                depth: entry.depth,
                hasChildren: !childIDs.isEmpty,
                totalDescendantCount: descendantCounts[entry.id, default: 0],
                isAncestorContextOnly: isFilterActive && !directMatches.contains(entry.id),
                ancestorGuidesMask: entry.guides,
                isLastSibling: entry.isLast
            ))
            guard includesCollapsedDescendants || !node.isCollapsed || isFilterActive else { continue }
            var guides = entry.guides
            if entry.depth > 0 && guides.count < maximumVisibleGuideDepth {
                guides.append(!entry.isLast)
            }
            pushRows(visibleSlice(childIDs), depth: entry.depth + 1, guides: guides)
        }
        return rows
    }
}
