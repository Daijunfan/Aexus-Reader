import Foundation
import CoreGraphics

public enum Skeleton: String, Codable, CaseIterable, Sendable {
    case mindmap, clockwise, left, right, logic, bracket, organization, tree, timelineHorizontal, timelineVertical, fishboneLeft, fishboneRight, matrix
    case counterclockwise, logicLeft, bracketLeft, organizationUp, treeLeft, timelineHorizontalUp, timelineHorizontalDown, matrixColumn, treeTable, treeTableVertical
    public var title: String {
        switch self {
        case .mindmap: "Mind Map"; case .clockwise: "Mind Map · Clockwise"; case .counterclockwise: "Mind Map · Counterclockwise"; case .left: "Mind Map · Left"; case .right: "Mind Map · Right"
        case .logic: "Logic Chart · Right"; case .logicLeft: "Logic Chart · Left"
        case .bracket: "Brace Map · Right"; case .bracketLeft: "Brace Map · Left"
        case .organization: "Org Chart · Down"; case .organizationUp: "Org Chart · Up"
        case .tree: "Tree Chart · Right"; case .treeLeft: "Tree Chart · Left"
        case .timelineHorizontal: "Timeline · Horizontal"; case .timelineHorizontalUp: "Timeline · Up"; case .timelineHorizontalDown: "Timeline · Down"; case .timelineVertical: "Timeline · Vertical"
        case .fishboneLeft: "Fishbone · Left"; case .fishboneRight: "Fishbone · Right"
        case .matrix: "Matrix · Rows"; case .matrixColumn: "Matrix · Columns"
        case .treeTable: "Tree Table · Horizontal"; case .treeTableVertical: "Tree Table · Vertical"
        }
    }

    /// True only for organic curved mind-map, logic, and fishbone structures.
    /// Orthogonal/table/matrix/timeline/brace structures must stay uniform-width
    /// instead of rendering tapered icicle spikes.
    public var supportsTaperedBranches: Bool {
        switch self {
        case .mindmap, .clockwise, .counterclockwise, .left, .right,
             .logic, .logicLeft, .fishboneLeft, .fishboneRight:
            return true
        case .organization, .organizationUp, .tree, .treeLeft,
             .timelineHorizontal, .timelineHorizontalUp, .timelineHorizontalDown, .timelineVertical,
             .matrix, .matrixColumn, .treeTable, .treeTableVertical,
             .bracket, .bracketLeft:
            return false
        }
    }
}
public struct TopicStyle: Codable, Equatable, Sendable {
    public var shape: String = "rounded"
    public var fill: String? = nil
    public var border: String? = nil
    public var textColor: String? = nil
    public var fontSize: Double? = nil
    public var fontName: String? = nil
    public var lineWidth: Double = 2
    public var lineStyle: String = "curve"
    public var tapered: Bool = false
    public var handDrawn: Bool = false
    // Optional extension fields preserve decoding of older native workbooks.
    public var fillOpacity: Double? = nil
    public var borderWidth: Double? = nil
    public var borderDash: String? = nil
    /// Branch connector line dash pattern (`"solid"`, `"dashed"`, `"dotted"`),
    /// distinct from `borderDash` which styles the topic box border.
    public var branchDash: String? = nil
    public var bold: Bool? = nil
    public var italic: Bool? = nil
    public var underline: Bool? = nil
    public var strikethrough: Bool? = nil
    public var textAlignment: String? = nil
    public var fixedWidth: Double? = nil
    public var branchColor: String? = nil
    public var fontWeight: String? = nil
    public var textCase: String? = nil
    public var shadow: Bool? = nil
    public var quickStyle: String? = nil
    public init() {}
}
public enum SelectedAnnotation: Equatable, Hashable, Sendable {
    case boundary(UUID)
    case summary(UUID)
    case relationship(UUID)
    case callout(UUID)
}
public enum TopicSortOrder: String, CaseIterable, Sendable {
    case titleAsc, titleDesc, priority, dueDate, progress
    public var title: String {
        switch self {
        case .titleAsc: "Title (A-Z)"
        case .titleDesc: "Title (Z-A)"
        case .priority: "Priority"
        case .dueDate: "Due Date"
        case .progress: "Task Progress"
        }
    }
}
public enum QuickStylePreset: String, CaseIterable, Sendable {
    case veryImportant, important, crossOut, `default`
    public var title: String {
        switch self {
        case .veryImportant: "Very Important"
        case .important: "Important"
        case .crossOut: "Cross Out"
        case .default: "Default"
        }
    }
}
public struct TaskInfo: Codable, Equatable, Sendable {
    public var start: String? = nil
    public var due: String? = nil
    public var progress: Int = 0
    public var assignee: String = ""
    public init() {}
}
public struct Topic: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var children: [Topic]
    public var skeleton: Skeleton? = nil
    public var style: TopicStyle = .init()
    public var notes: String = ""
    public var labels: [String] = []
    public var markers: [String] = []
    public var link: String? = nil
    public var image: Data? = nil
    public var equation: String? = nil
    public var task: TaskInfo? = nil
    public var callout: String? = nil
    public var sticker: String? = nil
    public var calloutOffset: CGPoint? = nil
    public var calloutStyle: TopicStyle? = nil
    public var imagePlacement: String? = nil
    public var attachmentName: String? = nil
    public var attachmentResource: String? = nil
    public var collapsed: Bool = false
    public var position: CGPoint? = nil
    public var foreignID: String? = nil
    public var extras: [String: JSONValue] = [:]
    public init(id: UUID = UUID(), title: String = "Topic", children: [Topic] = []) { self.id = id; self.title = title; self.children = children }
    public func find(_ id: UUID) -> Topic? {
        guard let path = childPath(to: id) else { return nil }
        var topic = self
        for index in path { topic = topic.children[index] }
        return topic
    }
    public func parent(of id: UUID) -> UUID? {
        if children.contains(where: { $0.id == id }) { return self.id }
        var ancestors = [children.makeIterator()]
        while let last = ancestors.indices.last {
            guard let topic = ancestors[last].next() else {
                ancestors.removeLast()
                continue
            }
            if topic.children.contains(where: { $0.id == id }) { return topic.id }
            if !topic.children.isEmpty { ancestors.append(topic.children.makeIterator()) }
        }
        return nil
    }
    @discardableResult public mutating func update(_ id: UUID, _ change: (inout Topic) -> Void) -> Bool {
        guard let path = childPath(to: id) else { return false }
        update(at: path[...], change)
        return true
    }
    public mutating func remove(_ id: UUID) -> Topic? {
        guard var path = childPath(to: id), let index = path.popLast() else { return nil }
        var removed: Topic?
        update(at: path[...]) { removed = $0.children.remove(at: index) }
        return removed
    }
    public var flattened: [Topic] {
        var result: [Topic] = []; var stack = [self]
        while let next = stack.popLast() { result.append(next); stack.append(contentsOf: next.children.reversed()) }
        return result
    }
    public var count: Int {
        var result = 1
        var ancestors = [children.makeIterator()]
        while let last = ancestors.indices.last {
            guard let topic = ancestors[last].next() else {
                ancestors.removeLast()
                continue
            }
            result += 1
            if !topic.children.isEmpty { ancestors.append(topic.children.makeIterator()) }
        }
        return result
    }

    /// Locate without entering mutable array subscripts. History snapshots share
    /// these arrays, so an unsuccessful search must not detach unrelated branches.
    /// A single DFS path and ancestor stack use space proportional to tree depth.
    fileprivate func childPath(to id: UUID) -> [Int]? {
        if self.id == id { return [] }
        var ancestors: [(topic: Topic, nextChild: Int)] = [(self, 0)]
        var path: [Int] = []
        while let frame = ancestors.last {
            let index = frame.nextChild
            guard index < frame.topic.children.count else {
                ancestors.removeLast()
                if !path.isEmpty { path.removeLast() }
                continue
            }
            ancestors[ancestors.count - 1].nextChild += 1
            let child = frame.topic.children[index]
            path.append(index)
            if child.id == id { return path }
            ancestors.append((child, 0))
        }
        return nil
    }

    /// The read-only search has finished before any copy-on-write mutation begins.
    fileprivate mutating func update(at path: ArraySlice<Int>, _ change: (inout Topic) -> Void) {
        guard let index = path.first else { change(&self); return }
        children[index].update(at: path.dropFirst(), change)
    }

    /// Equal-weight progress of terminal tasks, including tasks below untracked
    /// intermediate topics. A topic without any task in its subtree returns nil.
    public var derivedTaskProgress: Int? { TaskProgressRollup.summary(self).progress }
    public func reidentified() -> Topic {
        TopicCopyContext(topics: [self]).clone(self)
    }

    /// Copy a selection as one graph, retaining links between selected branches.
    public static func reidentified(_ topics: [Topic]) -> [Topic] {
        let rootIDs = Set(topics.map(\.id))
        var nestedRoots: Set<UUID> = []
        var visited: Set<UUID> = []
        var pending = topics.flatMap(\.children)
        while let topic = pending.popLast() {
            guard visited.insert(topic.id).inserted else { continue }
            if rootIDs.contains(topic.id) { nestedRoots.insert(topic.id) }
            pending.append(contentsOf: topic.children)
        }
        var included: Set<UUID> = []
        let roots = topics.filter {
            !nestedRoots.contains($0.id) && included.insert($0.id).inserted
        }
        let context = TopicCopyContext(topics: roots)
        return roots.map { context.clone($0) }
    }
}

/// Build every identity before cloning so forward links and floating topics work.
private struct TopicCopyContext {
    let ids: [UUID: UUID]
    let foreignIDs: [String: UUID]

    init(topics: [Topic]) {
        var ids: [UUID: UUID] = [:]
        var foreignIDs: [String: UUID] = [:]
        var pending = topics
        while let topic = pending.popLast() {
            let id = UUID()
            ids[topic.id] = id
            if let foreignID = topic.foreignID { foreignIDs[foreignID] = id }
            pending.append(contentsOf: topic.children)
        }
        self.ids = ids
        self.foreignIDs = foreignIDs
    }

    func clone(_ topic: Topic) -> Topic {
        var copy = topic
        copy.id = ids[topic.id] ?? UUID()
        copy.foreignID = nil
        copy.children = topic.children.map { clone($0) }
        if let link = topic.link?.trimmingCharacters(in: .whitespacesAndNewlines),
           link.lowercased().hasPrefix("xmind:#") {
            let encoded = String(link.dropFirst(7))
            let reference = encoded.removingPercentEncoding ?? encoded
            let target = UUID(uuidString: reference).flatMap { ids[$0] } ?? foreignIDs[reference]
            if let target { copy.link = "xmind:#" + target.uuidString }
        }
        return copy
    }
}

private struct TaskProgressAggregate {
    var total = 0
    var count = 0

    var progress: Int? {
        guard count > 0 else { return nil }
        // Incomplete terminal tasks must never round their parent up to 100%.
        return total / count
    }

    mutating func include(_ other: TaskProgressAggregate) {
        total += other.total
        count += other.count
    }

    static func terminal(_ task: TaskInfo) -> TaskProgressAggregate {
        TaskProgressAggregate(total: max(0, min(100, task.progress)), count: 1)
    }
}

private enum TaskProgressRollup {
    static func summary(_ topic: Topic) -> TaskProgressAggregate {
        var result = TaskProgressAggregate()
        for child in topic.children { result.include(summary(child)) }
        if result.count == 0, let task = topic.task { return .terminal(task) }
        return result
    }

    private struct Update {
        let progress: Int?
        let createTask: Bool
        let children: [Int: Update]
    }

    /// Read first, then mutate only changed paths. Setting an ancestor cascades
    /// to existing terminal tasks; normal rollup never invents task records.
    private static func plan(
        _ topic: Topic, setting requested: Int? = nil, at targetID: UUID? = nil,
        cascading: Bool = false
    ) -> (summary: TaskProgressAggregate, update: Update?, found: Bool) {
        let isTarget = targetID.map { $0 == topic.id } ?? false
        let shouldSet = cascading || isTarget
        var found = isTarget
        var result = TaskProgressAggregate()
        var children: [Int: Update] = [:]
        for (index, child) in topic.children.enumerated() {
            let next = plan(child, setting: requested, at: targetID, cascading: shouldSet)
            result.include(next.summary)
            found = found || next.found
            if let update = next.update { children[index] = update }
        }
        var progress: Int?
        var createTask = false
        if let average = result.progress {
            if let task = topic.task, task.progress != average { progress = average }
        } else if let task = topic.task {
            let value = shouldSet ? requested ?? task.progress : task.progress
            if shouldSet && task.progress != value { progress = value }
            result = TaskProgressAggregate(total: max(0, min(100, value)), count: 1)
        } else if isTarget, let requested {
            // No tracked descendant exists: track the explicitly edited topic.
            progress = requested
            createTask = true
            result = TaskProgressAggregate(total: requested, count: 1)
        }
        let update: Update? = progress != nil || !children.isEmpty
            ? Update(progress: progress, createTask: createTask, children: children) : nil
        return (result, update, found)
    }

    static func apply(_ topic: inout Topic) {
        if let update = plan(topic).update { apply(update, to: &topic) }
    }

    static func set(_ progress: Int, for id: UUID, in topic: inout Topic) -> Bool {
        let result = plan(topic, setting: max(0, min(100, progress)), at: id)
        guard result.found else { return false }
        if let update = result.update { apply(update, to: &topic) }
        return true
    }

    private static func apply(_ update: Update, to topic: inout Topic) {
        if let progress = update.progress, topic.task != nil || update.createTask {
            var task = topic.task ?? TaskInfo()
            task.progress = progress
            topic.task = task
        }
        for (index, child) in update.children {
            apply(child, to: &topic.children[index])
        }
    }
}

public enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let x = try? c.decode(Bool.self) { self = .bool(x) }
        else if let x = try? c.decode(Double.self) { self = .number(x) }
        else if let x = try? c.decode(String.self) { self = .string(x) }
        else if let x = try? c.decode([JSONValue].self) { self = .array(x) }
        else { self = .object(try c.decode([String:JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self { case .null: try c.encodeNil(); case .bool(let v): try c.encode(v); case .number(let v): try c.encode(v); case .string(let v): try c.encode(v); case .array(let v): try c.encode(v); case .object(let v): try c.encode(v) }
    }
}
/// A narrow identity bridge for the archive writer. Raw vendor payloads remain
/// opaque; only these versioned maps are composed when an unsaved copy is copied.
private enum SheetCloneProvenance {
    private static let key = "__aexusCloneProvenance"

    private struct Inherited {
        let topics: [String: UUID]
        let annotations: [UUID: UUID]
        let original: JSONValue?
    }

    private static func inherited(_ value: JSONValue?) -> Inherited? {
        guard case .object(let state)? = value,
              case .number(let version)? = state["version"], version == 1,
              case .object(let rawTopics)? = state["topics"],
              case .object(let rawAnnotations)? = state["annotations"] else { return nil }
        var topics: [String: UUID] = [:]
        for (reference, value) in rawTopics {
            guard case .string(let rawID) = value, let id = UUID(uuidString: rawID) else { return nil }
            topics[reference] = id
        }
        var annotations: [UUID: UUID] = [:]
        for (rawID, value) in rawAnnotations {
            guard let id = UUID(uuidString: rawID),
                  case .string(let rawOrigin) = value,
                  let origin = UUID(uuidString: rawOrigin) else { return nil }
            annotations[id] = origin
        }
        return Inherited(topics: topics, annotations: annotations, original: state["original"])
    }

    static func install(
        from source: Sheet, topicIDs: [UUID: UUID], foreignIDs: [String: UUID],
        annotationOrigins: [UUID: UUID], into extras: inout [String: JSONValue]
    ) {
        let previous = inherited(source.extras[key])
        var topics: [String: JSONValue] = [:]
        if let previous {
            for (reference, currentID) in previous.topics {
                if let copiedID = topicIDs[currentID] {
                    topics[reference] = .string(copiedID.uuidString)
                }
            }
        }
        // Opaque native summaries/callouts can link to another copied sheet by
        // its vendor ID. Use the same complete graph aliases as modeled links.
        for (reference, copiedID) in foreignIDs {
            let target = UUID(uuidString: reference).flatMap { topicIDs[$0] } ?? copiedID
            topics[reference] = .string(target.uuidString)
        }
        // Current model identities take precedence over ambiguous foreign aliases.
        for (currentID, copiedID) in topicIDs {
            topics[currentID.uuidString] = .string(copiedID.uuidString)
        }

        var annotations: [String: JSONValue] = [:]
        for (copiedID, currentID) in annotationOrigins {
            var origin = currentID
            if let previous {
                var visited: Set<UUID> = []
                while visited.insert(origin).inserted, let earlier = previous.annotations[origin] {
                    origin = earlier
                }
            }
            annotations[copiedID.uuidString] = .string(origin.uuidString)
        }
        var state: [String: JSONValue] = [
            "version": .number(1), "topics": .object(topics),
            "annotations": .object(annotations)
        ]
        let displaced: JSONValue?
        if let previous { displaced = previous.original }
        else { displaced = source.extras[key] }
        if let displaced { state["original"] = displaced }
        extras[key] = .object(state)
    }
}

public struct Relationship: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var source: UUID
    public var target: UUID
    public var title: String
    public var control1: CGPoint? = nil
    public var control2: CGPoint? = nil
    public var lineStyle: String? = nil
    public var lineShape: String? = nil
    public var lineWidth: Double? = nil
    public var lineColor: String? = nil
    public var startArrow: String? = nil
    public var endArrow: String? = nil
    public init(source:UUID,target:UUID,title:String = "") { self.source=source; self.target=target; self.title=title }
}
public struct Boundary: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var topics: [UUID]
    public var title: String
    /// nil preserves the original dashed appearance and older workbook decoding.
    public var lineStyle: String? = nil
    public var shape: String? = nil
    public var fillColor: String? = nil
    public var borderColor: String? = nil
    public var borderWidth: Double? = nil
    public init(topics:[UUID],title:String = "") { self.topics=topics; self.title=title }

    /// Canonicalizes boundary shape names across Inspector, Canvas, and Codec.
    /// Canonical values: `"rounded"`, `"rectangle"`, `"wave"`, `"scallop"`, `"tension"`, `"cloud"`, `"polygon"`, `"bracket"`.
    public static func canonicalShape(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        switch trimmed.lowercased() {
        case "rounded", "roundedrect", "rounded-rect": return "rounded"
        case "rect", "rectangle": return "rectangle"
        case "wave", "waves": return "wave"
        case "scallop", "scalloped", "scallops": return "scallop"
        case "tension": return "tension"
        case "cloud": return "cloud"
        case "polygon", "roundedpolygon": return "polygon"
        case "bracket", "brace": return "bracket"
        default: return trimmed.lowercased()
        }
    }

    public var resolvedShape: String { Self.canonicalShape(shape) ?? "rounded" }
}
public struct Summary: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var topics: [UUID]
    public var title: String
    public var braceShape: String? = nil
    public var lineColor: String? = nil
    public var topicStyle: TopicStyle? = nil
    public init(topics:[UUID],title:String = "Summary") { self.topics=topics; self.title=title }

    /// Canonicalizes summary brace shape names across Inspector, Canvas, and Codec.
    /// Canonical values: `"curly"`, `"square"`, `"round"`, `"angled"`.
    public static func canonicalBraceShape(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        switch trimmed.lowercased() {
        case "curly", "brace", "default": return "curly"
        case "square", "bracket": return "square"
        case "round", "rounded": return "round"
        case "angled", "angle": return "angled"
        default: return trimmed.lowercased()
        }
    }

    public var resolvedBraceShape: String { Self.canonicalBraceShape(braceShape) ?? "curly" }
}
public struct MapOptions: Codable, Equatable, Sendable {
    public var background: String? = nil
    public var rainbow = true
    public var autoBalance = true
    public var freePosition = true
    public var compact = false
    public var numbering = false
    public init() {}
}
public struct Sheet: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var root: Topic
    public var floating: [Topic] = []
    public var skeleton: Skeleton = .mindmap
    public var theme: String = "Aurora"
    public var options: MapOptions = .init()
    public var relationships: [Relationship] = []
    public var boundaries: [Boundary] = []
    public var summaries: [Summary] = []
    public var numberingStyle: String? = nil
    public var globalFont: String? = nil
    public var allowOverlap: Bool = false
    public var showLegend: Bool = false
    public var taperedDefault: Bool = true
    public var foreignID: String? = nil
    public var extras: [String:JSONValue] = [:]
    public init(id:UUID = UUID(), title:String = "Sheet 1", root:Topic = .init(title:"Central Topic")) { self.id=id; self.title=title; self.root=root }

    private enum CodingKeys: String, CodingKey {
        case id, title, root, floating, skeleton, theme, options
        case relationships, boundaries, summaries
        case numberingStyle, globalFont, allowOverlap, showLegend, taperedDefault
        case foreignID, extras
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        root = try c.decode(Topic.self, forKey: .root)
        floating = try c.decodeIfPresent([Topic].self, forKey: .floating) ?? []
        skeleton = try c.decodeIfPresent(Skeleton.self, forKey: .skeleton) ?? .mindmap
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? "Aurora"
        options = try c.decodeIfPresent(MapOptions.self, forKey: .options) ?? .init()
        relationships = try c.decodeIfPresent([Relationship].self, forKey: .relationships) ?? []
        boundaries = try c.decodeIfPresent([Boundary].self, forKey: .boundaries) ?? []
        summaries = try c.decodeIfPresent([Summary].self, forKey: .summaries) ?? []
        numberingStyle = try c.decodeIfPresent(String.self, forKey: .numberingStyle)
        globalFont = try c.decodeIfPresent(String.self, forKey: .globalFont)
        allowOverlap = try c.decodeIfPresent(Bool.self, forKey: .allowOverlap) ?? false
        showLegend = try c.decodeIfPresent(Bool.self, forKey: .showLegend) ?? false
        taperedDefault = try c.decodeIfPresent(Bool.self, forKey: .taperedDefault) ?? true
        foreignID = try c.decodeIfPresent(String.self, forKey: .foreignID)
        extras = try c.decodeIfPresent([String: JSONValue].self, forKey: .extras) ?? [:]
    }

    /// The editable starter used by explicit New Map and New Sheet actions.
    /// Keep the generic initializer empty for imports and programmatic documents.
    /// Honors UserDefaults (`aexus.defaultSkeleton`, `aexus.defaultGlobalFont`,
    /// `aexus.defaultTapered`) when set, with safe fallbacks when unset.
    public static func blankMindMap(
        title: String = "Sheet 1",
        centralTitle: String = "Central Topic",
        skeleton: Skeleton? = nil
    ) -> Sheet {
        let defaults = UserDefaults.standard
        let resolvedSkeleton: Skeleton
        if let skeleton {
            resolvedSkeleton = skeleton
        } else if let raw = defaults.string(forKey: "aexus.defaultSkeleton"),
                  let configured = Skeleton(rawValue: raw) {
            resolvedSkeleton = configured
        } else {
            resolvedSkeleton = .mindmap
        }
        let branches = (1...4).map { index in
            var topic = Topic(title: "Main Topic \(index)")
            topic.style.fontSize = 18
            return topic
        }
        var central = Topic(title: centralTitle, children: branches)
        central.style.fontSize = 28
        var sheet = Sheet(title: title, root: central)
        sheet.skeleton = resolvedSkeleton
        sheet.theme = "classic"
        sheet.options.autoBalance = true
        sheet.options.rainbow = true
        if let rawFont = defaults.string(forKey: "aexus.defaultGlobalFont")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawFont.isEmpty, rawFont.lowercased() != "system" {
            sheet.globalFont = rawFont
        }
        if defaults.object(forKey: "aexus.defaultTapered") != nil {
            sheet.taperedDefault = defaults.bool(forKey: "aexus.defaultTapered")
        }
        // No fixed positions or color overrides: the normal layout balances two
        // branches per side and later theme changes still recolor the whole map.
        return sheet
    }

    /// Returns a sheet isolated to `focusID`'s subtree and intra-subtree annotations.
    /// Returns `nil` if `focusID` does not exist on this sheet.
    public func focused(on focusID: UUID) -> Sheet? {
        if focusID == root.id { return self }
        guard var focusedRoot = find(focusID) else { return nil }
        focusedRoot.position = nil
        let subtreeIDs = Set(focusedRoot.flattened.map(\.id))
        var copy = self
        copy.root = focusedRoot
        copy.floating = []
        copy.skeleton = focusedRoot.skeleton ?? skeleton
        copy.relationships = relationships.filter { subtreeIDs.contains($0.source) && subtreeIDs.contains($0.target) }
        copy.boundaries = boundaries.compactMap { b in
            var nb = b
            nb.topics = b.topics.filter { subtreeIDs.contains($0) }
            return nb.topics.isEmpty ? nil : nb
        }
        copy.summaries = summaries.compactMap { s in
            var ns = s
            ns.topics = s.topics.filter { subtreeIDs.contains($0) }
            return ns.topics.isEmpty ? nil : ns
        }
        return copy
    }

    public var allTopics: [Topic] { root.flattened + floating.flatMap(\.flattened) }
    public func find(_ id:UUID) -> Topic? { root.find(id) ?? floating.lazy.compactMap {$0.find(id)}.first }
    public func parent(of id:UUID) -> UUID? { root.parent(of:id) ?? floating.lazy.compactMap {$0.parent(of:id)}.first }
    private struct TopicLocation {
        let floatingIndex: Int?
        var childIndices: [Int]
    }

    private func location(of id: UUID) -> TopicLocation? {
        if let path = root.childPath(to: id) {
            return TopicLocation(floatingIndex: nil, childIndices: path)
        }
        for (index, topic) in floating.enumerated() {
            if let path = topic.childPath(to: id) {
                return TopicLocation(floatingIndex: index, childIndices: path)
            }
        }
        return nil
    }

    private mutating func update(at location: TopicLocation, _ change: (inout Topic) -> Void) {
        if let index = location.floatingIndex {
            floating[index].update(at: location.childIndices[...], change)
        } else {
            root.update(at: location.childIndices[...], change)
        }
    }

    @discardableResult public mutating func update(_ id: UUID, _ change: (inout Topic) -> Void) -> Bool {
        guard let location = location(of: id) else { return false }
        update(at: location, change)
        return true
    }

    /// Expand only the target's ancestors, preserving the target's own fold state.
    /// Returns whether visibility changed; unknown targets leave the sheet untouched.
    /// Call inside the insertion transaction so one Undo restores content and folds.
    @discardableResult public mutating func revealAncestors(of id: UUID) -> Bool {
        guard let location = location(of: id) else { return false }
        var topic = location.floatingIndex.map { floating[$0] } ?? root
        var needsExpansion = false
        for index in location.childIndices {
            needsExpansion = needsExpansion || topic.collapsed
            topic = topic.children[index]
        }
        // An already-visible path must retain all its shared array storage.
        guard needsExpansion else { return false }
        func expand(_ topic: inout Topic, along path: ArraySlice<Int>) {
            guard let index = path.first else { return }
            topic.collapsed = false
            expand(&topic.children[index], along: path.dropFirst())
        }
        if let index = location.floatingIndex {
            expand(&floating[index], along: location.childIndices[...])
        } else {
            expand(&root, along: location.childIndices[...])
        }
        return true
    }

    public mutating func remove(_ id: UUID) -> Topic? {
        guard id != root.id, var location = location(of: id) else { return nil }
        if let index = location.childIndices.popLast() {
            var removed: Topic?
            update(at: location) { removed = $0.children.remove(at: index) }
            return removed
        }
        guard let index = location.floatingIndex else { return nil }
        return floating.remove(at: index)
    }
    @discardableResult public mutating func move(_ id: UUID, to parent: UUID?, index: Int? = nil, position: CGPoint? = nil) -> Bool {
        guard id != root.id, let topic = find(id) else { return false }
        if let parent {
            guard find(parent) != nil, topic.find(parent) == nil else { return false }
        }
        guard var detached = remove(id) else { return false }
        detached.position = position
        if let parent {
            return update(parent) {
                let destination = max(0, min(index ?? $0.children.count, $0.children.count))
                $0.children.insert(detached, at: destination)
                $0.collapsed = false
            }
        }
        floating.insert(detached, at: max(0, min(index ?? floating.count, floating.count)))
        return true
    }

    private struct RemovalPlan {
        let indices: Set<Int>
        let children: [Int: RemovalPlan]
    }

    /// Plan a selection in one read-only traversal; mutate only affected paths.
    /// The central root survives and related annotations are pruned once.
    @discardableResult public mutating func removeTopics(_ ids: Set<UUID>) -> Set<UUID> {
        let requested = ids.subtracting([root.id])
        guard !requested.isEmpty else { return [] }
        var removed: Set<UUID> = []
        func plan(_ topics: [Topic]) -> RemovalPlan? {
            var indices: Set<Int> = []
            var children: [Int: RemovalPlan] = [:]
            for (index, topic) in topics.enumerated() {
                if requested.contains(topic.id) {
                    indices.insert(index)
                    var pending = [topic]
                    while let next = pending.popLast() {
                        removed.insert(next.id)
                        pending.append(contentsOf: next.children)
                    }
                } else if let childPlan = plan(topic.children) {
                    children[index] = childPlan
                }
            }
            guard !indices.isEmpty || !children.isEmpty else { return nil }
            return RemovalPlan(indices: indices, children: children)
        }
        func apply(_ plan: RemovalPlan, to topics: inout [Topic]) {
            // Original indices stay valid until every surviving child is updated.
            for (index, childPlan) in plan.children {
                apply(childPlan, to: &topics[index].children)
            }
            guard !plan.indices.isEmpty else { return }
            var survivors: [Topic] = []
            survivors.reserveCapacity(topics.count - plan.indices.count)
            for (index, topic) in topics.enumerated() where !plan.indices.contains(index) {
                survivors.append(topic)
            }
            topics = survivors
        }
        let rootPlan = plan(root.children)
        let floatingPlan = plan(floating)
        guard !removed.isEmpty else { return removed }
        if let rootPlan { apply(rootPlan, to: &root.children) }
        if let floatingPlan { apply(floatingPlan, to: &floating) }
        relationships.removeAll { removed.contains($0.source) || removed.contains($0.target) }
        boundaries = boundaries.compactMap {
            var boundary = $0
            boundary.topics.removeAll { removed.contains($0) }
            return boundary.topics.isEmpty ? nil : boundary
        }
        summaries = summaries.compactMap {
            var summary = $0
            summary.topics.removeAll { removed.contains($0) }
            return summary.topics.isEmpty ? nil : summary
        }
        return removed
    }
}
public struct Workbook: Codable, Equatable, Sendable {
    public var sheets: [Sheet]
    public var resources: [String:Data] = [:]
    public var metadata: [String:JSONValue] = [:]
    public var manifest: [String:JSONValue] = [:]
    public init(sheets:[Sheet] = [Sheet()]) { self.sheets=sheets.isEmpty ? [Sheet()] : sheets }

    public var storedActiveSheetIndex: Int {
        guard case .string(let identifier)? = metadata["activeSheetId"] else { return 0 }
        let nativeID = UUID(uuidString: identifier)
        return sheets.firstIndex {
            $0.foreignID == identifier || $0.id == nativeID
        } ?? 0
    }

    /// A new local map with four editable main topics and fresh identities.
    public static func blankMindMap(title: String = "Central Topic") -> Workbook {
        Workbook(sheets: [.blankMindMap(centralTitle: title)])
    }

    public static func sample() -> Workbook {
        let root = Topic(title:"Aexus Reader", children:[
            Topic(title:"Ideas",children:[Topic(title:"Capture"),Topic(title:"Explore")]),
            Topic(title:"Plan",children:[Topic(title:"Milestones"),Topic(title:"Priorities")]),
            Topic(title:"Create",children:[Topic(title:"Design"),Topic(title:"Build")]),
            Topic(title:"Review",children:[Topic(title:"Reflect"),Topic(title:"Refine")])])
        return Workbook(sheets:[Sheet(title:"Welcome",root:root)])
    }
}

public extension Sheet {
    /// Set terminal task progress, cascading through tracked descendants when
    /// present. An otherwise untracked target becomes a task only on explicit edit.
    @discardableResult
    mutating func setTaskProgress(_ progress: Int, for id: UUID) -> Bool {
        if TaskProgressRollup.set(progress, for: id, in: &root) { return true }
        for index in floating.indices {
            if TaskProgressRollup.set(progress, for: id, in: &floating[index]) { return true }
        }
        return false
    }

    /// Update existing parent tasks from terminal descendants in one pass.
    /// Dates, assignees and leaf task values are never rewritten.
    mutating func rollUpTaskProgress() {
        TaskProgressRollup.apply(&root)
        for index in floating.indices { TaskProgressRollup.apply(&floating[index]) }
    }

    func duplicated() -> Sheet {
        reidentifiedSheet(self, using: TopicCopyContext(topics: [root] + floating), title: title + " Copy")
    }
}

/// Share a topic identity map when importing several sheets so local links can
/// cross sheet boundaries without accidentally pointing back into the source.
private func reidentifiedSheet(_ source: Sheet, using context: TopicCopyContext, title: String) -> Sheet {
    var copy = source
    copy.id = UUID()
    copy.foreignID = nil
    copy.title = title
    copy.root = context.clone(source.root)
    copy.floating = source.floating.map { context.clone($0) }
    var annotationOrigins: [UUID: UUID] = [:]
    copy.relationships = source.relationships.compactMap { original in
        guard let sourceID = context.ids[original.source], let targetID = context.ids[original.target] else { return nil }
        var relationship = original
        relationship.id = UUID()
        relationship.source = sourceID
        relationship.target = targetID
        annotationOrigins[relationship.id] = original.id
        return relationship
    }
    copy.boundaries = source.boundaries.compactMap { original in
        var boundary = original
        boundary.id = UUID()
        boundary.topics = original.topics.compactMap { context.ids[$0] }
        guard !boundary.topics.isEmpty else { return nil }
        annotationOrigins[boundary.id] = original.id
        return boundary
    }
    copy.summaries = source.summaries.compactMap { original in
        var summary = original
        summary.id = UUID()
        summary.topics = original.topics.compactMap { context.ids[$0] }
        guard !summary.topics.isEmpty else { return nil }
        annotationOrigins[summary.id] = original.id
        return summary
    }
    SheetCloneProvenance.install(
        from: source, topicIDs: context.ids, foreignIDs: context.foreignIDs,
        annotationOrigins: annotationOrigins, into: &copy.extras
    )
    return copy
}

public extension Workbook {
    /// An editable, independent copy retaining names, media, annotations and links.
    func reidentified() -> Workbook {
        var copy = self
        let context = TopicCopyContext(topics: sheets.flatMap { [$0.root] + $0.floating })
        copy.sheets = sheets.map { reidentifiedSheet($0, using: context, title: $0.title) }
        if case .string(let activeID)? = metadata["activeSheetId"],
           let index = sheets.firstIndex(where: {
               $0.foreignID == activeID || $0.id == UUID(uuidString: activeID)
           }) {
            copy.metadata["activeSheetId"] = .string(copy.sheets[index].id.uuidString)
        }
        return copy
    }

    mutating func rollUpTaskProgress() {
        for index in sheets.indices { sheets[index].rollUpTaskProgress() }
    }
}
