import Foundation
import CoreGraphics
import CoreText
import os

/// Parent–child topology in world coordinates. Styling and edge routing are
/// deliberately kept out of the layout pass.
public struct LayoutEdge: Hashable, Sendable {
    public let parent: UUID
    public let child: UUID
    public init(parent: UUID, child: UUID) {
        self.parent = parent
        self.child = child
    }
}

public struct LayoutResult: Sendable {
    public let frames: [UUID: CGRect]
    public let edges: [LayoutEdge]
    /// Exact matrix and tree-table cell rectangles in world coordinates.
    /// An owner-specific group retains both outer and inner cells for mixed
    /// structures, e.g. a matrix cell containing a nested tree table.
    public let cellGroups: [UUID: [UUID: CGRect]]
    public let cells: [UUID: CGRect]
    private let treeTableMembers: Set<UUID>
    /// Effective outgoing structure of each visible topic, resolved before
    /// absolute positions are applied. Moving a topic does not flip its
    /// descendants' inherited direction. Empty for custom legacy results.
    public let resolvedSkeletons: [UUID: Skeleton]
    /// Children in reversed radial bands or a reversed fishbone axis. This
    /// incoming-band membership survives explicit positions and outgoing
    /// structure overrides. Empty for custom legacy results.
    public let reversedSiblingOrder: Set<UUID>
    public init(frames: [UUID: CGRect], edges: [LayoutEdge],
                cellGroups: [UUID: [UUID: CGRect]] = [:],
                resolvedSkeletons: [UUID: Skeleton] = [:],
                reversedSiblingOrder: Set<UUID> = []) {
        self.frames = frames
        self.edges = edges
        self.cellGroups = cellGroups
        self.resolvedSkeletons = resolvedSkeletons
        self.reversedSiblingOrder = reversedSiblingOrder
        var flattened: [UUID: CGRect] = [:]
        var tableMembers = Set<UUID>()
        for (owner, group) in cellGroups {
            if resolvedSkeletons[owner] == .treeTable || resolvedSkeletons[owner] == .treeTableVertical {
                tableMembers.formUnion(group.keys)
            }
            for (topic, rect) in group where topic != owner { flattened[topic] = rect }
        }
        for (owner, group) in cellGroups {
            if let rect = group[owner], flattened[owner] == nil { flattened[owner] = rect }
        }
        self.cells = flattened
        self.treeTableMembers = tableMembers
    }

    public var bounds: CGRect {
        // Accumulate extrema once rather than repeatedly reconstructing a
        // CGRect from a dictionary's randomized iteration order.
        var minX = CGFloat.infinity, minY = CGFloat.infinity
        var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        func include(_ rect: CGRect) {
            guard !rect.isNull else { return }
            minX = min(minX, rect.minX); minY = min(minY, rect.minY)
            maxX = max(maxX, rect.maxX); maxY = max(maxY, rect.maxY)
        }
        for rect in frames.values { include(rect) }
        for group in cellGroups.values {
            for cell in group.values { include(cell) }
        }
        guard minX <= maxX, minY <= maxY else { return .null }
        var value = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        // Reconstructing a span can round its maximum edge inward. Match the
        // annotation envelope so camera/export bounds contain every topic.
        if value.maxX < maxX { value.size.width = value.width.nextUp }
        if value.maxY < maxY { value.size.height = value.height.nextUp }
        return value
    }

    /// True when `id` belongs to a Tree Table (`.treeTable` or `.treeTableVertical`)
    /// cell grid, where leaf underlines and internal stub connectors are suppressed.
    public func isInsideTreeTable(_ id: UUID) -> Bool {
        if let skel = resolvedSkeletons[id], skel == .treeTable || skel == .treeTableVertical {
            return true
        }
        return treeTableMembers.contains(id)
    }
}

/// A deterministic, iterative subtree-envelope layout. Every automatic branch
/// is placed in a disjoint band (or matrix cell), including branches whose
/// descendants use a different skeleton. The solver retains only one local
/// envelope and one parent-relative offset per visible topic, not a dictionary
/// of frames at every recursion level.
public enum MindLayout {
    /// Structured tokens governing multi-line topic text wrapping and balanced
    /// line breaks across CJK and Latin scripts.
    public enum TopicWrapTokens {
        /// Standard maximum text column width for branch, study-excerpt, and floating topics.
        public static let defaultMaxTextWidth: CGFloat = 260
        /// Wider maximum text column width for central root topics.
        public static let centralMaxTextWidth: CGFloat = 320
        /// Minimum text column width when tightening wrap width for balanced line breaks.
        public static let minWrapWidth: CGFloat = 120
        /// Font-size multiplier so enlarged typography scales its wrap column proportionally.
        public static let fontScaleMultiplier: CGFloat = 14.5
        /// Minimum wrapped line count that triggers orphan-line balancing.
        public static let balancedThresholdLines: Int = 2
        /// Maximum wrapped line count eligible for orphan-line balancing.
        public static let balancedMaxLines: Int = 4
        /// Lower bound ratio of the initial wrap width when tightening for balanced lines.
        public static let balancedWidthStepRatio: CGFloat = 0.82
        /// Last-line width ratio below which a 2–4 line wrap is treated as an orphan.
        public static let orphanLineWidthRatio: CGFloat = 0.55
        /// Horizontal safety buffer reconciling CoreText measurement with AppKit
        /// CJK+Latin fallback kerning so wrapped titles never clip with an ellipsis.
        public static let horizontalSafetyBuffer: CGFloat = 6
        /// Maximum visible wrapped lines on the mind-map canvas before a very long
        /// study excerpt collapses behind a clear overflow affordance (`+N 行` / `+N lines`).
        public static let maxDisplayLines: Int = 8
        /// Vertical room reserved inside a capped topic card for the overflow affordance pill.
        public static let overflowAffordanceHeight: CGFloat = 18

        /// Returns the maximum text column width for a topic before explicit `fixedWidth` overrides.
        public static func maxTextWidth(fontSize: CGFloat, central: Bool) -> CGFloat {
            let base = central ? centralMaxTextWidth : defaultMaxTextWidth
            let scaled = fontSize.isFinite ? fontSize * fontScaleMultiplier : base
            return max(base, scaled)
        }
    }

    public static func compute(
        _ sheet: Sheet,
        focusID: UUID? = nil,
        expandedTopicIDs: Set<UUID> = []
    ) -> LayoutResult {
        if let cached = MetricsCache.shared.layoutResult(
            sheet: sheet,
            focusID: focusID,
            expandedTopicIDs: expandedTopicIDs
        ) {
            return cached
        }
        let effectiveSheet: Sheet
        if let focusID, focusID != sheet.root.id, let isolated = sheet.focused(on: focusID) {
            effectiveSheet = isolated
        } else {
            effectiveSheet = sheet
        }
        var solver = Solver(effectiveSheet, expandedTopicIDs: expandedTopicIDs)
        let result = solver.solve()
        MetricsCache.shared.storeLayoutResult(
            result,
            sheet: sheet,
            focusID: focusID,
            expandedTopicIDs: expandedTopicIDs
        )
        return result
    }

    /// Formats a 0-based sibling index according to `sheet.numberingStyle`
    /// (`"1.1"`/`"decimal"`, `"A.a"`/`"alpha"`, `"I.i"`/`"roman"`, or `"none"`).
    public static func formatNumber(_ index: Int, depth: Int, style: String?) -> String {
        let oneBased = max(1, index + 1)
        switch style?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none":
            return ""
        case "alpha", "a.a", "a":
            var n = oneBased
            var letters = ""
            while n > 0 {
                let rem = (n - 1) % 26
                letters = String(UnicodeScalar(65 + rem)!) + letters
                n = (n - 1) / 26
            }
            return depth <= 1 ? letters : letters.lowercased()
        case "roman", "i.i", "i":
            let numerals: [(Int, String)] = [
                (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"),
                (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
                (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
            ]
            var n = min(3999, oneBased)
            var result = ""
            for (value, symbol) in numerals {
                while n >= value {
                    result += symbol
                    n -= value
                }
            }
            return depth <= 1 ? result : result.lowercased()
        default:
            return String(oneBased)
        }
    }

    /// Applies `topic.style.textCase` (`uppercase`/`lowercase`/`capitalize`/`none`) to a title.
    public static func applyTextCase(_ text: String, textCase: String?) -> String {
        guard let textCase, !textCase.isEmpty else { return text }
        switch textCase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "uppercase": return text.uppercased()
        case "lowercase": return text.lowercased()
        case "capitalize": return text.capitalized
        default: return text
        }
    }

    private struct EquationSizeKey: Hashable, Sendable {
        let source: String
        let fontSize: CGFloat
    }

    private struct FontCacheKey: Hashable, Sendable {
        let name: String?
        let size: CGFloat
        let weight: Double
        let italic: Bool
    }

    private struct TextMeasureKey: Hashable, Sendable {
        let text: String
        let font: FontCacheKey
        let limit: CGFloat
        let balance: Bool
        let expanded: Bool
    }

    private struct CachedFont: @unchecked Sendable {
        let font: CTFont
        let lineHeightBase: CGFloat
        let rawLineHeight: CGFloat
    }

    /// Two-generation bounded dictionary: O(1) lookup, O(1) amortized eviction,
    /// and zero thrashing on 10,000-topic workbooks.
    private struct BoundedCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
        private let limit: Int
        private var current: [Key: Value] = [:]
        private var previous: [Key: Value] = [:]

        init(limit: Int) {
            self.limit = limit
        }

        mutating func get(_ key: Key) -> Value? {
            if let hit = current[key] { return hit }
            if let hit = previous[key] {
                insert(hit, for: key)
                return hit
            }
            return nil
        }

        mutating func insert(_ value: Value, for key: Key) {
            if current.count >= limit {
                previous = current
                current.removeAll(keepingCapacity: true)
            }
            current[key] = value
        }
    }

    private struct LayoutCacheEntry: Sendable {
        let sheet: Sheet
        let focusID: UUID?
        let expandedTopicIDs: Set<UUID>
        let result: LayoutResult
    }

    /// Process-wide, thread-safe memoization of immutable CoreText and formula
    /// measurements. Keys capture every input that affects geometry, guaranteeing
    /// bit-identical frames across warm and cold solves.
    private final class MetricsCache: Sendable {
        static let shared = MetricsCache()

        private struct Storage: Sendable {
            var fonts = BoundedCache<FontCacheKey, CachedFont>(limit: 256)
            var texts = BoundedCache<TextMeasureKey, CGSize>(limit: 24_576)
            var equations = BoundedCache<EquationSizeKey, CGSize>(limit: 2_048)
            var callouts = BoundedCache<String, CGSize>(limit: 2_048)
            var layouts: [LayoutCacheEntry] = []
        }

        private let lock = OSAllocatedUnfairLock(initialState: Storage())

        func layoutResult(
            sheet: Sheet,
            focusID: UUID?,
            expandedTopicIDs: Set<UUID>
        ) -> LayoutResult? {
            lock.withLock { storage in
                for i in stride(from: storage.layouts.count - 1, through: 0, by: -1) {
                    let entry = storage.layouts[i]
                    if entry.focusID == focusID
                        && entry.expandedTopicIDs == expandedTopicIDs
                        && entry.sheet == sheet {
                        return entry.result
                    }
                }
                return nil
            }
        }

        func storeLayoutResult(
            _ result: LayoutResult,
            sheet: Sheet,
            focusID: UUID?,
            expandedTopicIDs: Set<UUID>
        ) {
            lock.withLock { storage in
                if storage.layouts.count >= 4 {
                    storage.layouts.removeFirst()
                }
                storage.layouts.append(LayoutCacheEntry(
                    sheet: sheet,
                    focusID: focusID,
                    expandedTopicIDs: expandedTopicIDs,
                    result: result
                ))
            }
        }

        func font(for key: FontCacheKey) -> CachedFont? {
            lock.withLock { $0.fonts.get(key) }
        }

        func storeFont(_ value: CachedFont, for key: FontCacheKey) {
            lock.withLock { $0.fonts.insert(value, for: key) }
        }

        func textSize(for key: TextMeasureKey) -> CGSize? {
            lock.withLock { $0.texts.get(key) }
        }

        func storeTextSize(_ value: CGSize, for key: TextMeasureKey) {
            lock.withLock { $0.texts.insert(value, for: key) }
        }

        func equationSize(for key: EquationSizeKey) -> CGSize? {
            lock.withLock { $0.equations.get(key) }
        }

        func storeEquationSize(_ value: CGSize, for key: EquationSizeKey) {
            lock.withLock { $0.equations.insert(value, for: key) }
        }

        func calloutSize(for key: String) -> CGSize? {
            lock.withLock { $0.callouts.get(key) }
        }

        func storeCalloutSize(_ value: CGSize, for key: String) {
            lock.withLock { $0.callouts.insert(value, for: key) }
        }
    }

    private enum Mode {
        case right, left, down, up, split, clockwise, counterclockwise
        case logic, logicLeft, bracket, bracketLeft, organization, organizationUp
        case tree, treeLeft, horizontalTimeline, timelineUp, timelineDown
        case verticalTimeline, fishboneLeft, fishboneRight, matrix, matrixColumn
        case treeTable, treeTableVertical

        var isTable: Bool { self == .treeTable || self == .treeTableVertical }

        /// Renderer-facing aliases retain the solver's inherited direction
        /// without making consumers infer it from mutable world positions.
        var resolvedSkeleton: Skeleton {
            switch self {
            case .right: .right
            case .left: .left
            case .down, .organization: .organization
            case .up, .organizationUp: .organizationUp
            case .split: .mindmap
            case .clockwise: .clockwise
            case .counterclockwise: .counterclockwise
            case .logic: .logic
            case .logicLeft: .logicLeft
            case .bracket: .bracket
            case .bracketLeft: .bracketLeft
            case .tree: .tree
            case .treeLeft: .treeLeft
            case .horizontalTimeline: .timelineHorizontal
            case .timelineUp: .timelineHorizontalUp
            case .timelineDown: .timelineHorizontalDown
            case .verticalTimeline: .timelineVertical
            case .fishboneLeft: .fishboneLeft
            case .fishboneRight: .fishboneRight
            case .matrix: .matrix
            case .matrixColumn: .matrixColumn
            case .treeTable: .treeTable
            case .treeTableVertical: .treeTableVertical
            }
        }

        init(_ skeleton: Skeleton) {
            switch skeleton {
            case .mindmap: self = .split
            case .clockwise: self = .clockwise
            case .counterclockwise: self = .counterclockwise
            case .left: self = .left
            case .right: self = .right
            case .logic: self = .logic
            case .logicLeft: self = .logicLeft
            case .bracket: self = .bracket
            case .bracketLeft: self = .bracketLeft
            case .organization: self = .organization
            case .organizationUp: self = .organizationUp
            case .tree: self = .tree
            case .treeLeft: self = .treeLeft
            case .timelineHorizontal: self = .horizontalTimeline
            case .timelineHorizontalUp: self = .timelineUp
            case .timelineHorizontalDown: self = .timelineDown
            case .timelineVertical: self = .verticalTimeline
            case .fishboneLeft: self = .fishboneLeft
            case .fishboneRight: self = .fishboneRight
            case .matrix: self = .matrix
            case .matrixColumn: self = .matrixColumn
            case .treeTable: self = .treeTable
            case .treeTableVertical: self = .treeTableVertical
            }
        }
    }

    private struct Node {
        let id: UUID
        let parent: Int?
        let frame: CGRect
        let calloutReserve: CGRect?
        let skeleton: Skeleton?
        let position: CGPoint?
        var children: [Int] = []
        var mode: Mode = .right
        var split: Int = 0
        var reversesIncomingSiblingOrder = false
        var leaves = 1
        var envelope: CGRect = .null
        var offset: CGPoint = .zero
        var tableGroup: Int? = nil
        var tableDepth = 0
        var tableCell: CGRect? = nil
    }

    private struct Solver {
        let sheet: Sheet
        let expandedTopicIDs: Set<UUID>
        let gap: CGFloat
        let levelGap: CGFloat
        var nodes: [Node] = []
        var roots: [Int] = []
        var tableDimensions: [Int: [Int: CGFloat]] = [:]
        var cellGroups: [Int: [Int: CGRect]] = [:]
        // Formula geometry is immutable; identical equations share metrics
        // for this solve without retaining cross-document state.
        var equationSizes: [EquationSizeKey: CGSize] = [:]
        var fonts: [FontCacheKey: CachedFont] = [:]
        let boundaryTopReserve: [UUID: CGFloat]
        let boundaryBottomReserve: [UUID: CGFloat]

        init(_ sheet: Sheet, expandedTopicIDs: Set<UUID> = []) {
            self.sheet = sheet
            self.expandedTopicIDs = expandedTopicIDs
            gap = sheet.options.compact ? 13 : 24
            levelGap = sheet.options.compact ? 32 : 54
            if sheet.boundaries.isEmpty {
                boundaryTopReserve = [:]
                boundaryBottomReserve = [:]
            } else {
                var topMap: [UUID: CGFloat] = [:]
                var bottomMap: [UUID: CGFloat] = [:]
                let borderPad = AnnotationLayout.BoundaryTokens.borderLayoutReserve
                let headerPad = AnnotationLayout.BoundaryTokens.headerLayoutReserve
                for boundary in sheet.boundaries where !boundary.topics.isEmpty {
                    let hasTitle = boundary.title.contains { !$0.isWhitespace }
                    let topReserve = borderPad + (hasTitle ? headerPad : 0)
                    if let first = boundary.topics.first {
                        topMap[first] = max(topMap[first] ?? 0, topReserve)
                    }
                    if let last = boundary.topics.last {
                        bottomMap[last] = max(bottomMap[last] ?? 0, borderPad)
                        // When a boundary spans opposite sides of a radial root (e.g.
                        // right branch + left branch), the secondary-side member also
                        // needs top clearance from non-member siblings above it.
                        if boundary.topics.count > 1,
                           sheet.root.children.contains(where: { $0.id == last }) {
                            topMap[last] = max(topMap[last] ?? 0, topReserve)
                        }
                    }
                }
                boundaryTopReserve = topMap
                boundaryBottomReserve = bottomMap
            }
        }

        mutating func solve() -> LayoutResult {
            collect()
            assignModes()
            assignTableDimensions()
            measure()
            return flatten()
        }

        /// Collect the visible forest in preorder; parents always precede
        /// children, so reversing this array yields a valid bottom-up traversal.
        mutating func collect() {
            let numbering = sheet.options.numbering
            let numberingStyle = sheet.numberingStyle
            let globalFont = sheet.globalFont
            let estimatedInitial = max(16, sheet.root.children.count + sheet.floating.count + 1)
            nodes.reserveCapacity(estimatedInitial)
            var pending: [(Topic, Int?, String, Int)] = []
            pending.reserveCapacity(estimatedInitial)
            for floating in sheet.floating.reversed() {
                pending.append((floating, nil, "", 0))
            }
            pending.append((sheet.root, nil, "", 0))
            while let (topic, parent, number, depth) = pending.popLast() {
                let index = nodes.count
                let displayTitle = topic.displayTitle
                let rawTitle = number.isEmpty ? displayTitle : number + "  " + displayTitle
                let title = MindLayout.applyTextCase(rawTitle, textCase: topic.style.textCase)
                let size = MindLayout.topicSize(topic, displayTitle: title, central: index == 0,
                                               depth: depth,
                                               globalFont: globalFont,
                                               expandedOverflow: expandedTopicIDs.contains(topic.id),
                                               equationSizes: &equationSizes,
                                               fonts: &fonts)
                let frame = CGRect(x: -size.width / 2, y: -size.height / 2,
                                   width: size.width, height: size.height)
                let calloutReserve = MindLayout.calloutEnvelopeReserve(for: topic, frame: frame, fonts: &fonts)
                nodes.append(Node(id: topic.id, parent: parent, frame: frame,
                                  calloutReserve: calloutReserve,
                                  skeleton: topic.skeleton, position: topic.position))
                if let parent {
                    nodes[parent].children.append(index)
                } else {
                    roots.append(index)
                }
                if !topic.collapsed {
                    for childIndex in topic.children.indices.reversed() {
                        // Match Canvas/Export numbering without a second walk.
                        // The disabled path creates no numeric strings.
                        let childNumber: String
                        if numbering {
                            let part = MindLayout.formatNumber(childIndex, depth: depth + 1, style: numberingStyle)
                            childNumber = part.isEmpty ? "" : (number.isEmpty ? part : number + "." + part)
                        } else {
                            childNumber = ""
                        }
                        pending.append((topic.children[childIndex], index, childNumber, depth + 1))
                    }
                }
            }
            for index in nodes.indices.reversed() {
                let children = nodes[index].children
                if !children.isEmpty {
                    nodes[index].leaves = children.reduce(0) { $0 + nodes[$1].leaves }
                }
            }
        }

        mutating func assignModes() {
            for root in roots {
                let fallback: Mode = root == 0 ? Mode(sheet.skeleton) : .right
                nodes[root].mode = nodes[root].skeleton.map(Mode.init) ?? fallback
            }
            for index in nodes.indices {
                let children = nodes[index].children
                let mode = nodes[index].mode
                if mode == .split {
                    nodes[index].split = splitPoint(children)
                } else if mode == .clockwise || mode == .counterclockwise {
                    // Stable clockwise ordering: upper-right to lower-right,
                    // then lower-left to upper-left.
                    nodes[index].split = (children.count + 1) / 2
                }
                let split = nodes[index].split
                let reversesSuffix = mode == .clockwise || mode == .counterclockwise
                    || (index == 0 && mode == .split)
                for (order, child) in children.enumerated() {
                    nodes[child].reversesIncomingSiblingOrder =
                        mode == .fishboneRight || (reversesSuffix && order >= split)
                    let inherited: Mode
                    switch mode {
                    case .split, .clockwise: inherited = order < split ? .right : .left
                    case .counterclockwise: inherited = order < split ? .left : .right
                    case .right: inherited = .right
                    case .left: inherited = .left
                    case .logic, .logicLeft, .bracket, .bracketLeft, .organization, .organizationUp:
                        inherited = mode
                    case .down, .matrix: inherited = .down
                    case .matrixColumn: inherited = .right
                    case .up: inherited = .up
                    case .tree, .treeLeft, .treeTable, .treeTableVertical: inherited = mode
                    case .horizontalTimeline:
                        inherited = order.isMultiple(of: 2) ? .down : .up
                    case .timelineUp: inherited = .up
                    case .timelineDown: inherited = .down
                    case .fishboneLeft: inherited = .right
                    case .fishboneRight: inherited = .left
                    case .verticalTimeline:
                        inherited = order.isMultiple(of: 2) ? .right : .left
                    }
                    nodes[child].mode = nodes[child].skeleton.map(Mode.init) ?? inherited
                }
            }
        }

        /// One shared column/row dimension per depth of each uninterrupted
        /// table. Explicit non-table overrides remain terminal cells in the
        /// containing table and start their own independent structure.
        mutating func assignTableDimensions() {
            let padding = max(8, gap * 0.55)
            for index in nodes.indices {
                let mode = nodes[index].mode
                guard mode.isTable else { continue }
                let parent = nodes[index].parent
                if let parent, nodes[parent].mode == mode, let group = nodes[parent].tableGroup {
                    nodes[index].tableGroup = group
                    nodes[index].tableDepth = nodes[parent].tableDepth + 1
                } else {
                    nodes[index].tableGroup = index
                }
                let group = nodes[index].tableGroup!
                let depth = nodes[index].tableDepth
                let vertical = mode == .treeTableVertical
                let size = vertical ? nodes[index].frame.height : nodes[index].frame.width
                let previous = tableDimensions[group]?[depth] ?? 0
                tableDimensions[group, default: [:]][depth] = max(previous, size + padding * 2)
                for child in nodes[index].children {
                    let next = vertical ? nodes[child].frame.height : nodes[child].frame.width
                    let old = tableDimensions[group]?[depth + 1] ?? 0
                    tableDimensions[group, default: [:]][depth + 1] = max(old, next + padding * 2)
                }
            }
        }

        /// Preserve sibling order and balance by visible leaf weight, rather
        /// than arbitrarily bisecting a set of very uneven branches.
        func splitPoint(_ children: [Int]) -> Int {
            let count = children.count
            guard count > 1 else { return count }
            let midpoint = (count + 1) / 2
            guard sheet.options.autoBalance else { return midpoint }
            let total = children.reduce(0) { $0 + nodes[$1].leaves }
            var prefix = 0
            var best = midpoint
            var bestDifference = Int.max
            for i in 1..<count {
                prefix += nodes[children[i - 1]].leaves
                let difference = abs(total - 2 * prefix)
                if difference < bestDifference ||
                    (difference == bestDifference && abs(i - midpoint) < abs(best - midpoint)) {
                    best = i
                    bestDifference = difference
                }
            }
            return best
        }

        mutating func measure() {
            for index in nodes.indices.reversed() {
                let children = nodes[index].children
                let frame = nodes[index].frame
                let split = nodes[index].split
                // Give the central radial branches their own visual rhythm.
                // Full subtree envelopes still determine collision clearance;
                // descendants, compact maps and other structures keep their gaps.
                let mainBranchGap = index == 0 && !sheet.options.compact
                    ? max(gap, min(frame.height * 1.25, levelGap * 2)) : gap
                switch nodes[index].mode {
                case .split:
                    let rightBand = Array(children.prefix(split))
                    let leftBand = index == 0
                        ? Array(children.dropFirst(split).reversed())
                        : Array(children.dropFirst(split))
                    placeBand(rightBand, parent: frame, mode: .right, siblingGap: mainBranchGap)
                    // Read the central map clockwise without reordering topics
                    // in the document. Local and floating mind maps keep their
                    // existing band order, and auto-balance keeps the same split.
                    placeBand(leftBand, parent: frame, mode: .left, siblingGap: mainBranchGap)
                    if !sheet.boundaries.isEmpty {
                        clearCrossBandBoundaries(parentIndex: index, bands: [rightBand, leftBand])
                    }
                case .clockwise:
                    let rightBand = Array(children.prefix(split))
                    let leftBand = Array(children.dropFirst(split).reversed())
                    placeBand(rightBand, parent: frame, mode: .right, siblingGap: mainBranchGap)
                    placeBand(leftBand, parent: frame, mode: .left, siblingGap: mainBranchGap)
                    if !sheet.boundaries.isEmpty {
                        clearCrossBandBoundaries(parentIndex: index, bands: [rightBand, leftBand])
                    }
                case .counterclockwise:
                    let leftBand = Array(children.prefix(split))
                    let rightBand = Array(children.dropFirst(split).reversed())
                    placeBand(leftBand, parent: frame, mode: .left, siblingGap: mainBranchGap)
                    placeBand(rightBand, parent: frame, mode: .right, siblingGap: mainBranchGap)
                    if !sheet.boundaries.isEmpty {
                        clearCrossBandBoundaries(parentIndex: index, bands: [leftBand, rightBand])
                    }
                case .right, .left, .up, .down:
                    placeBand(children, parent: frame, mode: nodes[index].mode)
                case .logic, .logicLeft:
                    placeGroupedColumn(children, parent: frame, bracket: false, left: nodes[index].mode == .logicLeft)
                case .bracket, .bracketLeft:
                    placeGroupedColumn(children, parent: frame, bracket: true, left: nodes[index].mode == .bracketLeft)
                case .organization, .organizationUp:
                    placeOrganization(children, parent: frame, up: nodes[index].mode == .organizationUp)
                case .tree, .treeLeft:
                    placeTree(children, parent: frame, left: nodes[index].mode == .treeLeft)
                case .horizontalTimeline, .timelineUp, .timelineDown:
                    let mode = nodes[index].mode
                    placeTimeline(children, parent: frame, horizontal: true,
                                  side: mode == .timelineUp ? -1 : mode == .timelineDown ? 1 : 0)
                case .verticalTimeline:
                    placeTimeline(children, parent: frame, horizontal: false, side: 0)
                case .fishboneLeft:
                    placeFishbone(children, parent: frame, direction: 1)
                case .fishboneRight:
                    placeFishbone(children, parent: frame, direction: -1)
                case .matrix, .matrixColumn:
                    placeMatrix(index, children: children, parent: frame, transposed: nodes[index].mode == .matrixColumn)
                case .treeTable, .treeTableVertical:
                    placeTreeTable(index, children: children, parent: frame, vertical: nodes[index].mode == .treeTableVertical)
                }

                var envelope = frame
                if let calloutReserve = nodes[index].calloutReserve {
                    envelope = envelope.union(calloutReserve)
                }
                for child in children {
                    let offset = nodes[child].offset
                    envelope = envelope.union(nodes[child].envelope.offsetBy(dx: offset.x, dy: offset.y))
                }
                if let group = cellGroups[index] {
                    // Keep the same union order for every solve. Randomized
                    // dictionary order otherwise introduces subpixel drift.
                    if let cell = group[index] { envelope = envelope.union(cell) }
                    for child in children {
                        if let cell = group[child] { envelope = envelope.union(cell) }
                    }
                }
                if !boundaryTopReserve.isEmpty || !boundaryBottomReserve.isEmpty {
                    let top = boundaryTopReserve[nodes[index].id] ?? 0
                    let bottom = boundaryBottomReserve[nodes[index].id] ?? 0
                    if top > 0 || bottom > 0 {
                        envelope = CGRect(
                            x: envelope.minX,
                            y: envelope.minY - top,
                            width: envelope.width,
                            height: envelope.height + top + bottom
                        )
                    }
                }
                nodes[index].envelope = envelope
            }
        }

        /// Sibling envelopes are stacked perpendicular to the growth axis.
        /// Center the band by the first and last topic anchors; a single child
        /// remains directly aligned with its parent.
        mutating func placeBand<C: BidirectionalCollection>(_ children: C, parent: CGRect, mode: Mode,
                                siblingGap: CGFloat? = nil) where C.Element == Int {
            guard let first = children.first, let last = children.last else { return }
            let horizontal = mode == .right || mode == .left
            let spacing = siblingGap ?? gap
            var cursor: CGFloat = 0
            for child in children {
                let box = nodes[child].envelope
                var offset: CGPoint
                if horizontal {
                    offset = CGPoint(x: mode == .right
                                      ? parent.maxX + levelGap - box.minX
                                      : parent.minX - levelGap - box.maxX,
                                     y: cursor - box.minY)
                    cursor += box.height + spacing
                } else {
                    offset = CGPoint(x: cursor - box.minX,
                                     y: mode == .down
                                     ? parent.maxY + levelGap - box.minY
                                     : parent.minY - levelGap - box.maxY)
                    cursor += box.width + spacing
                }
                nodes[child].offset = offset
            }
            if horizontal {
                let center = (nodes[first].offset.y + nodes[last].offset.y) / 2
                for child in children { nodes[child].offset.y -= center }
            } else {
                let center = (nodes[first].offset.x + nodes[last].offset.x) / 2
                for child in children { nodes[child].offset.x -= center }
            }
        }

        /// When a boundary spans children across opposite sides of a radial split
        /// (e.g., right-band branch + left-band branch), its axis-aligned border
        /// takes the combined vertical extrema of all bounded members. Push any
        /// outside sibling on either band cleanly clear above/below that border.
        mutating func clearCrossBandBoundaries(parentIndex: Int, bands: [[Int]]) {
            let children = nodes[parentIndex].children
            guard children.count > 1 else { return }
            var childIndexByID: [UUID: Int] = [:]
            childIndexByID.reserveCapacity(children.count)
            for child in children { childIndexByID[nodes[child].id] = child }

            let framePad = AnnotationLayout.BoundaryTokens.framePadding
            let borderPad = AnnotationLayout.BoundaryTokens.borderLayoutReserve
            let headerPad = AnnotationLayout.BoundaryTokens.headerLayoutReserve

            for boundary in sheet.boundaries {
                var memberIndices = Set<Int>()
                for id in boundary.topics {
                    if let idx = childIndexByID[id] { memberIndices.insert(idx) }
                }
                guard !memberIndices.isEmpty, memberIndices.count < children.count else { continue }

                var rawMinY = CGFloat.infinity
                var rawMaxY = -CGFloat.infinity
                for m in memberIndices {
                    let node = nodes[m]
                    let topRes = boundaryTopReserve[node.id] ?? 0
                    let botRes = boundaryBottomReserve[node.id] ?? 0
                    rawMinY = min(rawMinY, node.offset.y + node.envelope.minY + topRes)
                    rawMaxY = max(rawMaxY, node.offset.y + node.envelope.maxY - botRes)
                }
                guard rawMinY <= rawMaxY else { continue }

                let hasTitle = boundary.title.contains { !$0.isWhitespace }
                let boxMinY = rawMinY - framePad
                let boxMaxY = rawMaxY + framePad
                let topLimit = boxMinY - borderPad - (hasTitle ? headerPad : 0)
                let bottomLimit = boxMaxY + borderPad

                for band in bands where band.count > 1 {
                    let memberPositions = band.indices.filter { memberIndices.contains(band[$0]) }
                    guard let firstMemberPos = memberPositions.first,
                          let lastMemberPos = memberPositions.last else { continue }

                    if firstMemberPos > 0 {
                        var lowestAboveMaxY = -CGFloat.infinity
                        for pos in 0..<firstMemberPos where !memberIndices.contains(band[pos]) {
                            let u = band[pos]
                            lowestAboveMaxY = max(lowestAboveMaxY, nodes[u].offset.y + nodes[u].envelope.maxY)
                        }
                        if lowestAboveMaxY > topLimit {
                            let shift = lowestAboveMaxY - topLimit
                            for pos in 0..<firstMemberPos where !memberIndices.contains(band[pos]) {
                                nodes[band[pos]].offset.y -= shift
                            }
                        }
                    }

                    if lastMemberPos < band.count - 1 {
                        var highestBelowMinY = CGFloat.infinity
                        for pos in (lastMemberPos + 1)..<band.count where !memberIndices.contains(band[pos]) {
                            let d = band[pos]
                            highestBelowMinY = min(highestBelowMinY, nodes[d].offset.y + nodes[d].envelope.minY)
                        }
                        if highestBelowMinY < bottomLimit {
                            let shift = bottomLimit - highestBelowMinY
                            for pos in (lastMemberPos + 1)..<band.count where !memberIndices.contains(band[pos]) {
                                nodes[band[pos]].offset.y += shift
                            }
                        }
                    }
                }
            }
        }

        /// Indented outline/tree: each subtree occupies its own row range.
        mutating func placeTree(_ children: [Int], parent: CGRect, left: Bool) {
            var cursor = parent.maxY + gap
            let indent = levelGap * 0.72
            // A locally mirrored/mixed subtree can grow back through the
            // outline's vertical trunk. Reserve a single shared inset so
            // sibling anchors still align, while every complete subtree
            // remains on the outward side of the routing gutter.
            let backward = children.reduce(CGFloat.zero) { extent, child in
                let node = nodes[child]
                return max(extent, left ? node.envelope.maxX - node.frame.maxX
                                        : node.frame.minX - node.envelope.minX)
            }
            for child in children {
                let box = nodes[child].envelope
                nodes[child].offset = CGPoint(
                    x: left ? parent.maxX - indent - backward - nodes[child].frame.maxX
                            : parent.minX + indent + backward - nodes[child].frame.minX,
                    y: cursor - box.minY
                )
                cursor += box.height + gap
            }
        }

        /// Right-facing grouped trees align topic leading edges on a shared
        /// column instead of independently offsetting every branch. Mixed
        /// descendants may protrude toward the parent; reserve their maximum
        /// backward extent so the entire column remains collision-free.
        /// Logic uses a generous orthogonal routing gutter; bracket groups use
        /// a tighter vertical rhythm and a separate brace gutter.
        mutating func placeGroupedColumn(_ children: [Int], parent: CGRect, bracket: Bool, left: Bool) {
            guard !children.isEmpty else { return }
            let routingGap = levelGap * (bracket ? 0.90 : 1.45)
            let rowGap = gap * (bracket ? 0.55 : 1.05)
            let backward = children.reduce(CGFloat.zero) { extent, child in
                max(extent, left ? nodes[child].envelope.maxX - nodes[child].frame.maxX
                                 : nodes[child].frame.minX - nodes[child].envelope.minX)
            }
            let leading = left ? parent.minX - routingGap - backward : parent.maxX + routingGap + backward
            var cursor: CGFloat = 0
            for child in children {
                let node = nodes[child]
                nodes[child].offset = CGPoint(x: leading - (left ? node.frame.maxX : node.frame.minX),
                                              y: cursor - node.envelope.minY)
                cursor += node.envelope.height + rowGap
            }
            // Brackets enclose the entire group; logic buses align to the
            // midpoint of the outer topic anchors.
            let center: CGFloat
            if bracket {
                center = (cursor - rowGap) / 2
            } else {
                center = (nodes[children[0]].offset.y + nodes[children[children.count - 1]].offset.y) / 2
            }
            for child in children { nodes[child].offset.y -= center }
        }

        /// Organization charts have a true shared reporting tier. Direct
        /// children's top edges coincide even when their labels have different
        /// heights; complete mixed subtree envelopes get disjoint columns.
        mutating func placeOrganization(_ children: [Int], parent: CGRect, up: Bool) {
            guard !children.isEmpty else { return }
            let backward = children.reduce(CGFloat.zero) { extent, child in
                max(extent, up ? nodes[child].envelope.maxY - nodes[child].frame.maxY
                               : nodes[child].frame.minY - nodes[child].envelope.minY)
            }
            let tierTop = up ? parent.minY - levelGap * 1.15 - backward : parent.maxY + levelGap * 1.15 + backward
            let columnGap = gap * 1.25
            var cursor: CGFloat = 0
            for child in children {
                let node = nodes[child]
                nodes[child].offset = CGPoint(x: cursor - node.envelope.minX,
                                              y: tierTop - (up ? node.frame.maxY : node.frame.minY))
                cursor += node.envelope.width + columnGap
            }
            let center = (cursor - columnGap) / 2
            for child in children { nodes[child].offset.x -= center }
        }

        /// Chronological milestones advance monotonically along an axis.
        /// Each event has its own station, with alternating outward-facing
        /// detail lanes. The complete subtree never intrudes on the axis or
        /// another station, including a locally overridden skeleton.
        mutating func placeTimeline(_ children: [Int], parent: CGRect, horizontal: Bool, side: Int) {
            let stationGap = max(gap * 1.5, levelGap * 0.75)
            let clearance = max(levelGap * 0.75, (horizontal ? parent.height : parent.width) / 2 + gap * 0.55)
            var cursor = (horizontal ? parent.maxX : parent.maxY) + stationGap
            for (order, child) in children.enumerated() {
                let box = nodes[child].envelope
                let positive = side == 0 ? order.isMultiple(of: 2) : side > 0
                if horizontal {
                    nodes[child].offset = CGPoint(
                        x: cursor - box.minX,
                        y: positive ? clearance - box.minY : -clearance - box.maxY
                    )
                    cursor += box.width + stationGap
                } else {
                    nodes[child].offset = CGPoint(
                        x: positive ? clearance - box.minX : -clearance - box.maxX,
                        y: cursor - box.minY
                    )
                    cursor += box.height + stationGap
                }
            }
        }

        /// Ishikawa diagram: each upper/lower pair of primary causes shares
        /// a station on the central spine. Reserve the *diagonal rib* as well
        /// as its subtree, then advance toward the tail. Child causes inherit
        /// the horizontal tail direction unless explicitly overridden.
        ///
        /// StructureGeometry uses the same 0.65 run/rise projection:
        /// stationX = child.midX - direction * 0.65 * abs(child.midY-parent.midY).
        /// Thus each major cause has a genuine angled connection, and paired
        /// causes land at the same station even with asymmetrical mixed trees.
        mutating func placeFishbone(_ children: [Int], parent: CGRect, direction: CGFloat) {
            let clearance = max(parent.height / 2 + gap, levelGap * 1.15)
            let stationGap = max(levelGap * 0.75, gap * 1.3)
            var cursor = (direction > 0 ? parent.maxX : -parent.minX) + stationGap
            var i = 0
            while i < children.count {
                let end = min(i + 2, children.count)
                var leading: CGFloat = 0
                var trailing: CGFloat = 0
                for order in i..<end {
                    let child = children[order]
                    let box = nodes[child].envelope
                    let y = order.isMultiple(of: 2) ? clearance - box.minY : -clearance - box.maxY
                    let run = abs(y) * 0.65
                    nodes[child].offset = CGPoint(x: direction * run, y: y)
                    leading = min(leading, run + (direction > 0 ? box.minX : -box.maxX))
                    trailing = max(trailing, run + (direction > 0 ? box.maxX : -box.minX))
                }
                let station = cursor - leading
                for order in i..<end { nodes[children[order]].offset.x += direction * station }
                cursor = station + trailing + stationGap
                i = end
            }
        }

        /// A matrix is a grid, not a collection of individually centered
        /// boxes. Each column has a shared topic centerline; each row has a
        /// shared topic top baseline. Column widths and row heights reserve
        /// the asymmetric extents of complete mixed child subtrees.
        mutating func placeMatrix(_ owner: Int, children: [Int], parent: CGRect, transposed: Bool) {
            guard !children.isEmpty else { return }
            let short = max(1, Int(ceil(sqrt(Double(children.count)))))
            let long = (children.count + short - 1) / short
            let columns = transposed ? long : short
            let rows = transposed ? short : long
            func coordinate(_ i: Int) -> (Int, Int) {
                transposed ? (i / rows, i % rows) : (i % columns, i / columns)
            }
            var left = Array(repeating: CGFloat.zero, count: columns)
            var right = left
            var above = Array(repeating: CGFloat.zero, count: rows)
            var below = above
            for (i, child) in children.enumerated() {
                let node = nodes[child]
                let (col, row) = coordinate(i)
                left[col] = max(left[col], -node.envelope.minX)
                right[col] = max(right[col], node.envelope.maxX)
                above[row] = max(above[row], node.frame.minY - node.envelope.minY)
                below[row] = max(below[row], node.envelope.maxY - node.frame.minY)
            }
            let cellPadding = max(16, gap * 0.85)
            // Reserve extra bottom clearance inside matrix cells for below-frame
            // task metadata pills (@Owner, due date, rollup 1/1) and note/link badges.
            let bottomPadding = cellPadding + 10
            let widths = zip(left, right).map { $0 + $1 + cellPadding * 2 }
            let heights = zip(above, below).map { $0 + $1 + cellPadding + bottomPadding }
            let totalWidth = widths.reduce(0, +)
            let totalHeight = heights.reduce(0, +)
            var columnOrigins: [CGFloat] = []
            var rowOrigins: [CGFloat] = []
            var x = transposed ? parent.maxX + levelGap * 1.20 : parent.midX - totalWidth / 2
            var y = transposed ? parent.midY - totalHeight / 2 : parent.maxY + levelGap * 1.20
            for width in widths { columnOrigins.append(x); x += width }
            for height in heights { rowOrigins.append(y); y += height }
            var group: [Int: CGRect] = [:]
            for (i, child) in children.enumerated() {
                let (col, row) = coordinate(i)
                let x = columnOrigins[col]
                let y = rowOrigins[row]
                nodes[child].offset = CGPoint(
                    x: x + cellPadding + left[col],
                    y: y + cellPadding + above[row] - nodes[child].frame.minY
                )
                group[child] = CGRect(x: x, y: y, width: widths[col], height: heights[row])
            }
            cellGroups[owner] = group
        }

        /// A hierarchical table has one cell per topic. In the horizontal
        /// variant each parent cell spans its descendant row block and each
        /// depth has a shared column width. Vertical is its true transpose.
        /// Unlike the matrix, rows/columns are determined by the tree, not
        /// sqrt(count), and sibling blocks share boundaries without overlap.
        mutating func placeTreeTable(_ owner: Int, children: [Int], parent: CGRect, vertical: Bool) {
            let node = nodes[owner]
            guard let table = node.tableGroup else { return }
            let padding = max(8, gap * 0.55)
            let width = tableDimensions[table]?[node.tableDepth]
                ?? (vertical ? parent.height : parent.width) + padding * 2
            let nextWidth = tableDimensions[table]?[node.tableDepth + 1] ?? width
            let ownPerpendicular = (vertical ? parent.width : parent.height) + padding * 2
            let size = children.map { child -> CGFloat in
                let box = nodes[child].envelope
                // A true nested cell is already padded; mixed overrides
                // receive the same clear border around the entire block.
                let existing = nodes[child].mode == node.mode && nodes[child].tableCell != nil
                return (vertical ? box.width : box.height) + (existing ? 0 : padding * 2)
            }
            let total = size.reduce(0, +)
            let span = max(ownPerpendicular, total)
            var cursor = -total / 2
            var group: [Int: CGRect] = [:]
            let ownCell = vertical
                ? CGRect(x: -span / 2, y: -width / 2, width: span, height: width)
                : CGRect(x: -width / 2, y: -span / 2, width: width, height: span)
            group[owner] = ownCell
            nodes[owner].tableCell = ownCell
            for (i, child) in children.enumerated() {
                let box = nodes[child].envelope
                let nested = nodes[child].mode == node.mode && nodes[child].tableCell != nil
                let inset = nested ? 0 : padding
                let transverse = cursor + inset - (vertical ? box.minX : box.minY)
                // Uninterrupted table columns retain their shared boundary,
                // independent of a neighboring branch's mixed structure.
                // A mixed branch occupies a terminal merged cell enclosing
                // its entire subtree, with an entry gutter on either side.
                let extent = vertical ? box.height : box.width
                let minimum = vertical ? box.minY : box.minX
                let cellExtent = nested ? nextWidth : max(nextWidth, extent + padding * 2)
                let advance = nested
                    ? width / 2 + nextWidth / 2
                    : width / 2 + (cellExtent - extent) / 2 - minimum
                let offset = vertical ? CGPoint(x: transverse, y: advance) : CGPoint(x: advance, y: transverse)
                nodes[child].offset = offset
                if nested, let cell = nodes[child].tableCell {
                    group[child] = cell.offsetBy(dx: offset.x, dy: offset.y)
                } else {
                    group[child] = vertical
                        ? CGRect(x: cursor, y: width / 2, width: size[i], height: cellExtent)
                        : CGRect(x: width / 2, y: cursor, width: cellExtent, height: size[i])
                }
                cursor += size[i]
            }
            cellGroups[owner] = group
        }

        func flatten() -> LayoutResult {
            var frames: [UUID: CGRect] = [:]
            var edges: [LayoutEdge] = []
            var resolvedSkeletons: [UUID: Skeleton] = [:]
            var reversedSiblingOrder: Set<UUID> = []
            var origins = Array(repeating: CGPoint.zero, count: nodes.count)
            frames.reserveCapacity(nodes.count)
            edges.reserveCapacity(max(0, nodes.count - roots.count))
            resolvedSkeletons.reserveCapacity(nodes.count)

            // A floating topic with an explicit anchor retains its world
            // position. Unpositioned floating branches are packed below the
            // union of the central and explicitly positioned trees.
            var occupied = CGRect.null
            for root in roots {
                if let position = finite(nodes[root].position) {
                    origins[root] = position
                } else if root != 0 {
                    continue
                }
                let p = origins[root]
                occupied = occupied.union(nodes[root].envelope.offsetBy(dx: p.x, dy: p.y))
            }
            // Attached free-positioned subtrees can extend far beyond their
            // automatic envelopes. Include those absolute anchors before
            // placing unanchored floating branches; never pack a floating
            // topic on top of a manually moved branch.
            if sheet.options.freePosition {
                for node in nodes where node.parent != nil {
                    if let position = finite(node.position) {
                        occupied = occupied.union(node.envelope.offsetBy(dx: position.x, dy: position.y))
                    }
                }
            }
            for root in roots where root != 0 && finite(nodes[root].position) == nil {
                let box = nodes[root].envelope
                let p = CGPoint(x: -box.midX, y: occupied.maxY + levelGap * 1.5 - box.minY)
                origins[root] = p
                occupied = occupied.union(box.offsetBy(dx: p.x, dy: p.y))
            }
            for index in nodes.indices {
                let node = nodes[index]
                if let parent = node.parent {
                    let anchor = origins[parent]
                    if sheet.options.freePosition, let explicit = finite(node.position) {
                        origins[index] = explicit
                    } else {
                        origins[index] = CGPoint(x: anchor.x + node.offset.x,
                                                 y: anchor.y + node.offset.y)
                    }
                    edges.append(LayoutEdge(parent: nodes[parent].id, child: node.id))
                }
                let p = origins[index]
                frames[node.id] = node.frame.offsetBy(dx: p.x, dy: p.y)
                resolvedSkeletons[node.id] = node.mode.resolvedSkeleton
                if node.reversesIncomingSiblingOrder { reversedSiblingOrder.insert(node.id) }
            }
            var worldGroups: [UUID: [UUID: CGRect]] = [:]
            worldGroups.reserveCapacity(cellGroups.count)
            for (owner, group) in cellGroups {
                let anchor = origins[owner]
                var world: [UUID: CGRect] = [:]
                for (topic, cell) in group {
                    let expected = nodes[topic].offset
                    let delta = topic == owner ? CGPoint.zero : CGPoint(
                        x: origins[topic].x - anchor.x - expected.x,
                        y: origins[topic].y - anchor.y - expected.y)
                    world[nodes[topic].id] = cell.offsetBy(dx: anchor.x + delta.x, dy: anchor.y + delta.y)
                }
                worldGroups[nodes[owner].id] = world
            }
            return LayoutResult(frames: frames, edges: edges, cellGroups: worldGroups,
                                resolvedSkeletons: resolvedSkeletons,
                                reversedSiblingOrder: reversedSiblingOrder)
        }

        func finite(_ point: CGPoint?) -> CGPoint? {
            guard let point, point.x.isFinite, point.y.isFinite else { return nil }
            return point
        }
    }

    private static func resolveWeight(for style: TopicStyle, central: Bool, depth: Int) -> Double {
        switch style.fontWeight?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "ultralight": return -0.8
        case "thin": return -0.6
        case "light": return -0.4
        case "regular", "normal": return 0.0
        case "medium": return 0.23
        case "semibold": return 0.3
        case "bold": return 0.4
        case "heavy": return 0.56
        case "black": return 0.62
        default:
            if style.bold == true { return 0.4 }
            if style.bold == false { return 0.0 }
            return central ? 0.4 : (depth == 1 ? 0.3 : 0.0)
        }
    }

    private static func resolveFont(name: String?, size: CGFloat, weight: Double, italic: Bool,
                                    cache: inout [FontCacheKey: CachedFont]) -> (FontCacheKey, CachedFont) {
        let normalizedName: String?
        if let name, !name.isEmpty {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            normalizedName = trimmed.isEmpty ? nil : trimmed
        } else {
            normalizedName = nil
        }
        let key = FontCacheKey(name: normalizedName, size: size, weight: weight, italic: italic)
        if let cached = cache[key] { return (key, cached) }
        if let global = MetricsCache.shared.font(for: key) {
            cache[key] = global
            return (key, global)
        }
        let base: CTFont
        if let normalizedName {
            base = CTFontCreateWithName(normalizedName as CFString, size, nil)
        } else {
            base = CTFontCreateUIFontForLanguage(.system, size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        }
        var traits: [String: Any] = [kCTFontWeightTrait as String: weight]
        if italic {
            traits[kCTFontSymbolicTrait as String] = CTFontSymbolicTraits.italicTrait.rawValue
        }
        let descriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontTraitsAttribute as String: traits
        ] as CFDictionary)
        let resolved = CTFontCreateCopyWithAttributes(base, size, nil, descriptor)
        let rawLineHeight = CTFontGetAscent(resolved) + CTFontGetDescent(resolved) + CTFontGetLeading(resolved)
        let entry = CachedFont(
            font: resolved,
            lineHeightBase: ceil(rawLineHeight + 2),
            rawLineHeight: max(1, rawLineHeight)
        )
        MetricsCache.shared.storeFont(entry, for: key)
        cache[key] = entry
        return (key, entry)
    }

    private static func normalizeLineEndings(_ text: String) -> String {
        guard text.utf8.contains(UInt8(ascii: "\r")) else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func calloutEnvelopeReserve(for topic: Topic, frame: CGRect,
                                               fonts: inout [FontCacheKey: CachedFont]) -> CGRect? {
        guard let raw = topic.callout, raw.contains(where: { !$0.isWhitespace }) else { return nil }
        let normalized = normalizeLineEndings(raw)
        let w: CGFloat
        let h: CGFloat
        if let cached = MetricsCache.shared.calloutSize(for: normalized) {
            w = cached.width
            h = cached.height
        } else {
            let (_, fontEntry) = resolveFont(name: nil, size: AnnotationLayout.calloutFontSize, weight: 0.0,
                                             italic: false, cache: &fonts)
            let padding = AnnotationLayout.calloutTextInset
            let maxW: CGFloat = 240
            let textW = maxW - 2 * padding.width
            let attributed = NSAttributedString(
                string: normalized,
                attributes: [NSAttributedString.Key(rawValue: kCTFontAttributeName as String): fontEntry.font]
            )
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let measured = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter, CFRange(location: 0, length: 0), nil,
                CGSize(width: textW, height: CGFloat.greatestFiniteMagnitude), nil
            )
            let lineHeight = fontEntry.rawLineHeight
            let explicitLines = max(1, normalized.reduce(1) { $1 == "\n" ? $0 + 1 : $0 })
            w = min(maxW, max(60, ceil(measured.width.isFinite ? measured.width : textW) + 2 * padding.width + 2))
            let rawH = max(28, ceil(max(measured.height.isFinite ? measured.height : lineHeight, lineHeight * CGFloat(explicitLines))) + 2 * padding.height + 2)
            // Cap reservation height so pathological multi-hundred-line callouts don't blow up tree spacing.
            h = min(120, rawH)
            MetricsCache.shared.storeCalloutSize(CGSize(width: w, height: h), for: normalized)
        }
        if let offset = topic.calloutOffset, offset.x.isFinite, offset.y.isFinite {
            let clampedX = max(-320, min(320, offset.x))
            let clampedY = max(-240, min(240, offset.y))
            return CGRect(x: clampedX - w / 2, y: clampedY - h / 2, width: w, height: h)
        }
        // Matches AnnotationLayout's preferred above-right callout placement + 10pt tail clearance.
        return CGRect(x: 8, y: frame.minY - h - 14, width: w, height: h + 14)
    }

    private static func measureLineWidths(
        framesetter: CTFramesetter,
        width: CGFloat,
        frameHeight: CGFloat,
        lineHeight: CGFloat
    ) -> [CGFloat] {
        let safeHeight = max(1, ceil(frameHeight) + ceil(lineHeight) * 2)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: max(1, width), height: safeHeight), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var widths: [CGFloat] = []
        widths.reserveCapacity(lines.count)
        for line in lines {
            let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
            widths.append(max(0, w))
        }
        return widths
    }

    private static func measureWrappedText(
        normalized: String,
        fontEntry: CachedFont,
        textLimit: CGFloat,
        lineHeight: CGFloat,
        allowBalancedWrap: Bool,
        expandedOverflow: Bool
    ) -> CGSize {
        let attributed = NSAttributedString(
            string: normalized,
            attributes: [NSAttributedString.Key(rawValue: kCTFontAttributeName as String): fontEntry.font]
        )
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: textLimit, height: CGFloat.greatestFiniteMagnitude), nil
        )
        let explicitLines = max(1, normalized.reduce(1) { $1 == "\n" ? $0 + 1 : $0 })
        let trailingNewlineExtra: CGFloat = normalized.hasSuffix("\n") ? lineHeight : 0
        var bestW = suggested.width.isFinite ? suggested.width : textLimit
        var bestH = suggested.height.isFinite ? suggested.height : lineHeight * CGFloat(explicitLines)

        var effectiveLineCount = explicitLines
        // When a topic wraps across multiple lines, record the true line count so
        // AppKit's `.usesFontLeading` never clips the last line, and tighten wrap
        // width cleanly within `balancedWidthStepRatio` for balanced CJK/Latin lines.
        if bestH > fontEntry.rawLineHeight * 1.45 {
            let initialLines = measureLineWidths(
                framesetter: framesetter,
                width: textLimit,
                frameHeight: bestH,
                lineHeight: lineHeight
            )
            let baseLineCount = initialLines.count
            effectiveLineCount = max(effectiveLineCount, baseLineCount)
            if allowBalancedWrap, explicitLines == 1,
               baseLineCount >= TopicWrapTokens.balancedThresholdLines,
               baseLineCount <= TopicWrapTokens.balancedMaxLines,
               let maxLineW = initialLines.max(),
               maxLineW > 0,
               let lastLineW = initialLines.last {
                let initialRatio = lastLineW / maxLineW
                if initialRatio < TopicWrapTokens.orphanLineWidthRatio {
                    let minWidth = max(
                        TopicWrapTokens.minWrapWidth,
                        textLimit * TopicWrapTokens.balancedWidthStepRatio
                    )
                    var hi = min(textLimit, ceil(bestW))
                    if minWidth < hi - 2 {
                        let minProbe = CTFramesetterSuggestFrameSizeWithConstraints(
                            framesetter, CFRange(location: 0, length: 0), nil,
                            CGSize(width: minWidth, height: CGFloat.greatestFiniteMagnitude), nil
                        )
                        let minProbeW = minProbe.width.isFinite ? minProbe.width : minWidth
                        let minProbeH = minProbe.height.isFinite ? minProbe.height : bestH
                        let minProbeLines = measureLineWidths(
                            framesetter: framesetter,
                            width: minWidth,
                            frameHeight: minProbeH,
                            lineHeight: lineHeight
                        )
                        if minProbeLines.count == baseLineCount,
                           let pMax = minProbeLines.max(), pMax > 0,
                           let pLast = minProbeLines.last,
                           (pLast / pMax) >= initialRatio {
                            bestW = minProbeW
                            bestH = minProbeH
                        } else {
                            var lo = minWidth
                            var bestRatio = initialRatio
                            for _ in 0..<5 {
                                let mid = (lo + hi) * 0.5
                                let probe = CTFramesetterSuggestFrameSizeWithConstraints(
                                    framesetter, CFRange(location: 0, length: 0), nil,
                                    CGSize(width: mid, height: CGFloat.greatestFiniteMagnitude), nil
                                )
                                let probeW = probe.width.isFinite ? probe.width : mid
                                let probeH = probe.height.isFinite ? probe.height : bestH
                                let probeLines = measureLineWidths(
                                    framesetter: framesetter,
                                    width: mid,
                                    frameHeight: probeH,
                                    lineHeight: lineHeight
                                )
                                if probeLines.count == baseLineCount {
                                    if let pMax = probeLines.max(), pMax > 0, let pLast = probeLines.last {
                                        let pRatio = pLast / pMax
                                        if pRatio >= bestRatio {
                                            bestW = probeW
                                            bestH = probeH
                                            bestRatio = pRatio
                                        }
                                    }
                                    hi = mid
                                } else {
                                    lo = mid
                                }
                            }
                        }
                    }
                }
            }
        }

        // Safety buffer guarantees native AppKit rendering never truncates wrapped lines with ellipsis.
        // Topics up to `maxDisplayLines` (8) render in full; longer study passages cap cleanly with
        // room for an explicit "+N lines" overflow affordance pill.
        let measuredTextWidth = ceil(bestW) + TopicWrapTokens.horizontalSafetyBuffer
        let measuredTextHeight: CGFloat
        if effectiveLineCount > TopicWrapTokens.maxDisplayLines {
            if expandedOverflow {
                measuredTextHeight = ceil(
                    max(bestH + trailingNewlineExtra, lineHeight * CGFloat(effectiveLineCount))
                        + TopicWrapTokens.overflowAffordanceHeight
                )
            } else {
                measuredTextHeight = ceil(
                    lineHeight * CGFloat(TopicWrapTokens.maxDisplayLines)
                        + TopicWrapTokens.overflowAffordanceHeight
                )
            }
        } else {
            measuredTextHeight = ceil(max(bestH + trailingNewlineExtra, lineHeight * CGFloat(effectiveLineCount)))
        }
        return CGSize(width: measuredTextWidth, height: measuredTextHeight)
    }

    /// CoreText-accurate topic sizing honoring `fixedWidth`, `fontWeight`,
    /// `globalFont`, `textCase`, inline left-side task checkbox/markers/stickers,
    /// below-title metadata pills, and `imagePlacement`.
    private static func topicSize(_ topic: Topic, displayTitle: String, central: Bool,
                                  depth: Int,
                                  globalFont: String?,
                                  expandedOverflow: Bool,
                                  equationSizes: inout [EquationSizeKey: CGSize],
                                  fonts: inout [FontCacheKey: CachedFont]) -> CGSize {
        let requested = topic.style.fontSize ?? (central ? 22 : 15)
        let fontSize = CGFloat(requested.isFinite ? min(144, max(8, requested)) : 15)
        let paddingX: CGFloat = central ? 24 : 15
        let paddingY: CGFloat = central ? 14 : 9

        // Inline accessories inside the topic row (left task checkbox/markers/sticker + trailing detail icons).
        let taskCheckboxWidth: CGFloat = topic.task != nil ? 18 : 0
        let markerWidth: CGFloat = CGFloat(min(8, topic.markers.count)) * 16
        let hasSticker = !(topic.sticker?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let stickerWidth: CGFloat = hasSticker ? 38 : 0
        let detailsAccessoryWidth = AnnotationLayout.inlineDetailsAccessoryWidth(for: topic)
        let inlineAccessoryWidth = taskCheckboxWidth + markerWidth + stickerWidth + detailsAccessoryWidth

        let imageSize = topic.imageDisplaySize ?? .zero
        let hasImage = imageSize.width > 0 && imageSize.height > 0
        let placement = topic.resolvedImagePlacement
        let sideImage = hasImage && (placement == "left" || placement == "right")

        let explicitFixedWidth: CGFloat? = topic.style.fixedWidth.flatMap {
            $0.isFinite && $0 > 0 ? CGFloat(max(48, min(1200, $0))) : nil
        }
        let effectiveImageSize: CGSize
        if sideImage, let fixed = explicitFixedWidth {
            effectiveImageSize = TopicMedia.effectiveSideImageSize(
                for: imageSize,
                availableContentWidth: max(1, fixed - 16)
            )
        } else {
            effectiveImageSize = imageSize
        }
        let defaultTextLimit = TopicWrapTokens.maxTextWidth(fontSize: fontSize, central: central)
        let nonMarkerAccessoryWidth = taskCheckboxWidth + stickerWidth + detailsAccessoryWidth
        let textLimit: CGFloat
        let stackedMarkerHeight: CGFloat
        if let fixed = explicitFixedWidth {
            let availableContentWidth: CGFloat
            if sideImage {
                let sideReserved = 8 + effectiveImageSize.width + TopicMedia.imageSpacing
                availableContentWidth = max(24, fixed - paddingX - sideReserved)
            } else {
                availableContentWidth = max(24, fixed - paddingX * 2)
            }
            let remainingAfterNonMarker = max(24, availableContentWidth - nonMarkerAccessoryWidth)
            let markerCount = min(8, topic.markers.count)
            let stackMarkersAbove = markerCount > 0 && (remainingAfterNonMarker - markerWidth < TopicMedia.minimumSideImageTitleWidth)
            if stackMarkersAbove {
                textLimit = remainingAfterNonMarker
                let perRow = max(1, Int(floor((remainingAfterNonMarker + 2) / 15)))
                let rows = (markerCount + perRow - 1) / perRow
                stackedMarkerHeight = CGFloat(rows) * 16 + 2
            } else {
                textLimit = max(24, remainingAfterNonMarker - markerWidth)
                stackedMarkerHeight = 0
            }
        } else {
            textLimit = defaultTextLimit
            stackedMarkerHeight = 0
        }

        let fontName = topic.style.fontName ?? globalFont
        let weight = resolveWeight(for: topic.style, central: central, depth: depth)
        let (fontKey, fontEntry) = resolveFont(name: fontName, size: fontSize, weight: weight,
                                               italic: topic.style.italic == true, cache: &fonts)

        let normalized = normalizeLineEndings(displayTitle)
        let lineHeight = max(fontSize * 1.32, fontEntry.lineHeightBase)
        let measuredTextWidth: CGFloat
        let measuredTextHeight: CGFloat
        if normalized.isEmpty {
            measuredTextWidth = 0
            measuredTextHeight = lineHeight
        } else {
            let allowBalancedWrap = explicitFixedWidth == nil
            let textKey = TextMeasureKey(
                text: normalized,
                font: fontKey,
                limit: textLimit,
                balance: allowBalancedWrap,
                expanded: expandedOverflow
            )
            if let cached = MetricsCache.shared.textSize(for: textKey) {
                measuredTextWidth = cached.width
                measuredTextHeight = cached.height
            } else {
                let measured = measureWrappedText(
                    normalized: normalized,
                    fontEntry: fontEntry,
                    textLimit: textLimit,
                    lineHeight: lineHeight,
                    allowBalancedWrap: allowBalancedWrap,
                    expandedOverflow: expandedOverflow
                )
                measuredTextWidth = measured.width
                measuredTextHeight = measured.height
                MetricsCache.shared.storeTextSize(measured, for: textKey)
            }
        }

        let labelHeight: CGFloat = topic.labels.isEmpty ? 0 : 19
        let hasTaskMetaPills: Bool = {
            guard let task = topic.task else { return false }
            let hasStart = !(task.start?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let hasDue = !(task.due?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let hasAssignee = !task.assignee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return hasStart || hasDue || hasAssignee || task.progress > 0
        }()
        let taskMetaHeight: CGFloat = hasTaskMetaPills ? 18 : 0

        var equationSize = CGSize.zero
        if let equation = topic.equation,
           !equation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let key = EquationSizeKey(source: equation, fontSize: fontSize)
            if let cached = equationSizes[key] {
                equationSize = cached
            } else if let global = MetricsCache.shared.equationSize(for: key) {
                equationSize = global
                equationSizes[key] = global
            } else {
                let math = MathTypesetter.layout(equation, fontSize: fontSize)
                equationSize = math.isEmpty ? .zero : math.size
                equationSizes[key] = equationSize
                MetricsCache.shared.storeEquationSize(equationSize, for: key)
            }
        }
        let equationHeight: CGFloat = equationSize.height > 0 ? equationSize.height + 8 : 0

        let effectiveInlineAccessoryWidth = stackedMarkerHeight > 0 ? nonMarkerAccessoryWidth : inlineAccessoryWidth
        let titleRowWidth = measuredTextWidth + effectiveInlineAccessoryWidth
        let titleRowHeight = max(measuredTextHeight + stackedMarkerHeight, hasSticker ? 36 : 0)
        let textColumnWidth = max(titleRowWidth, equationSize.width)
        let textColumnHeight = titleRowHeight + labelHeight + taskMetaHeight + equationHeight

        let contentWidth: CGFloat
        let contentHeight: CGFloat
        if sideImage {
            contentWidth = textColumnWidth + effectiveImageSize.width + TopicMedia.imageSpacing
            contentHeight = max(textColumnHeight, effectiveImageSize.height)
        } else {
            let verticalImageHeight: CGFloat = hasImage ? (effectiveImageSize.height + TopicMedia.imageSpacing) : 0
            contentWidth = max(textColumnWidth, effectiveImageSize.width)
            contentHeight = textColumnHeight + verticalImageHeight
        }

        let minWidth: CGFloat = central ? 144 : 82
        let minHeight: CGFloat = central ? 54 : 34
        let finalWidth = explicitFixedWidth ?? max(minWidth, contentWidth + paddingX * 2)
        let finalHeight = max(minHeight, contentHeight + paddingY * 2)
        return CGSize(width: ceil(finalWidth), height: ceil(finalHeight))
    }
}

