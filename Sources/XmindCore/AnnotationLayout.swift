import Foundation
import CoreGraphics
import CoreText

/// Immutable, renderer-independent annotation rectangles in top-down world space.
/// Callouts include their bubble body padding; boundary/summary entries are text
/// rectangles. Tail/brace paths remain the responsibility of the renderer.
public struct AnnotationPlacements: Sendable, Equatable {
    public let callouts: [UUID: CGRect]
    public let boundaryLabels: [UUID: CGRect]
    public let summaryLabels: [UUID: CGRect]
    /// Union of the placed rectangles, not the whole map; .null when empty.
    public let bounds: CGRect

    public init(callouts: [UUID: CGRect] = [:],
                boundaryLabels: [UUID: CGRect] = [:],
                summaryLabels: [UUID: CGRect] = [:]) {
        self.callouts = callouts
        self.boundaryLabels = boundaryLabels
        self.summaryLabels = summaryLabels
        var extent = AnnotationExtent()
        for rect in callouts.values { extent.include(rect) }
        for rect in boundaryLabels.values { extent.include(rect) }
        for rect in summaryLabels.values { extent.include(rect) }
        bounds = extent.rect
    }
}

/// Annotation placement is a rebuild-time operation. It does not move topics or
/// mutate document state. All consumers must reuse the same measured rectangles.
public enum AnnotationLayout {
    public static let calloutFontSize: CGFloat = 11
    public static let boundaryFontSize: CGFloat = 12
    public static let summaryFontSize: CGFloat = 13
    public static let calloutTextInset = CGSize(width: 8, height: 5)
    public static let belowTitleTaskPillClearance: CGFloat = 20

    /// Structured layout tokens for boundary borders and header pills so
    /// layout reservation, label placement, and canvas rendering share one geometry.
    public enum BoundaryTokens {
        /// Outward padding from enclosed topic envelopes to the boundary border.
        public static let framePadding: CGFloat = 14
        /// Minimum vertical clearance between a boundary border and its header label.
        public static let headerPillVerticalGap: CGFloat = 6
        /// Horizontal inset of a boundary header pill from the boundary border.
        public static let headerPillHorizontalInset: CGFloat = 12
        /// Extra top clearance reserved in layout above the first topic of a titled boundary
        /// so the boundary border and header pill clear parent topics and collapse badges.
        public static let headerLayoutReserve: CGFloat = 18
        /// Extra outer clearance reserved in layout for boundary borders against adjacent siblings.
        public static let borderLayoutReserve: CGFloat = 12
        /// Vertical clearance below a topic with children for its `-` / `+N` collapse badge.
        public static let collapseBadgeClearance: CGFloat = 10
        /// Horizontal and vertical padding inside a rendered boundary title pill.
        public static let titlePillPadding = CGSize(width: 7, height: 3)
        /// Minimum height of a rendered boundary title pill.
        public static let titlePillMinHeight: CGFloat = 18
    }

    /// Structured layout tokens for optically integrated trailing detail badges
    /// (notes, link, attachment) rendered inside the trailing edge of a topic card.
    public enum DetailsAccessoryTokens {
        public static let iconSize: CGFloat = 12
        public static let iconSpacing: CGFloat = 4
        public static let leadingGap: CGFloat = 6
        public static let trailingPadding: CGFloat = 10
    }

    /// Returns the number of inline trailing detail badges (`notes`, non-empty `link`,
    /// or non-empty attachment) rendered inside a topic card (0...3).
    public static func inlineDetailsAccessoryCount(for topic: Topic) -> Int {
        var count = 0
        if !topic.notes.isEmpty { count += 1 }
        if let link = topic.link, !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { count += 1 }
        let hasAttachmentName = !(topic.attachmentName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasAttachmentResource = !(topic.attachmentResource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if hasAttachmentName || hasAttachmentResource { count += 1 }
        return count
    }

    /// Returns the horizontal width reserved inside a topic's inline title row for
    /// trailing detail icons (`0` when the topic has no notes, link, or attachment).
    public static func inlineDetailsAccessoryWidth(for topic: Topic) -> CGFloat {
        let count = inlineDetailsAccessoryCount(for: topic)
        guard count > 0 else { return 0 }
        return DetailsAccessoryTokens.leadingGap
            + CGFloat(count) * DetailsAccessoryTokens.iconSize
            + CGFloat(max(0, count - 1)) * DetailsAccessoryTokens.iconSpacing
    }

    /// Returns the outward-padded world-space border rectangle for a boundary group envelope.
    public static func boundaryBox(for groupEnvelope: CGRect) -> CGRect {
        guard annotationFinite(groupEnvelope) else { return .null }
        return groupEnvelope.insetBy(dx: -BoundaryTokens.framePadding, dy: -BoundaryTokens.framePadding)
    }

    /// Returns the world-space header pill rectangle for a boundary title.
    /// When `placedLabel` is provided from `AnnotationPlacements.boundaryLabels`,
    /// centers the pill around that collision-free placement; otherwise places
    /// it above the top-left border using `BoundaryTokens`.
    public static func boundaryHeaderPillRect(textSize: CGSize, box: CGRect, placedLabel: CGRect? = nil) -> CGRect {
        let w = ceil(textSize.width) + BoundaryTokens.titlePillPadding.width * 2
        let h = max(BoundaryTokens.titlePillMinHeight, ceil(textSize.height) + BoundaryTokens.titlePillPadding.height * 2)
        if let placed = placedLabel, annotationFinite(placed) {
            return CGRect(x: placed.midX - w / 2, y: placed.midY - h / 2, width: w, height: h)
        }
        return CGRect(
            x: box.minX + BoundaryTokens.headerPillHorizontalInset,
            y: box.minY - h - BoundaryTokens.headerPillVerticalGap,
            width: w,
            height: h
        )
    }

    /// Returns true when the topic renders below-title task metadata pills
    /// (due date, assignee, or descendant task rollup badge under `frame.maxY`).
    public static func hasBelowTitleTaskPills(_ topic: Topic, descendantTaskCount: Int = 0) -> Bool {
        let hasDue = !(topic.task?.due?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasAssignee = !(topic.task?.assignee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasRollup = descendantTaskCount > 0
        return hasDue || hasAssignee || hasRollup
    }

    /// Returns the topic's boundary/summary envelope rect, extending bottom (`maxY`)
    /// by `+20pt` when below-title task metadata pills are displayed.
    public static func envelopeFrame(for topic: Topic, frame: CGRect, descendantTaskCount: Int = 0) -> CGRect {
        guard hasBelowTitleTaskPills(topic, descendantTaskCount: descendantTaskCount) else { return frame }
        return CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height + belowTitleTaskPillClearance)
    }

    /// Computes the number of tasks strictly in descendants for every topic in `sheet`.
    public static func descendantTaskCounts(in sheet: Sheet) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        func walk(_ topic: Topic) -> Int {
            var descendants = 0
            for child in topic.children {
                descendants += walk(child)
            }
            counts[topic.id] = descendants
            return descendants + (topic.task != nil ? 1 : 0)
        }
        _ = walk(sheet.root)
        for floating in sheet.floating { _ = walk(floating) }
        return counts
    }

    /// Returns the union envelope of `topicIDs` (including visible subtrees and
    /// below-title task pill clearance) for boundary/summary framing.
    public static func groupEnvelope(for topicIDs: [UUID], in sheet: Sheet, layout: LayoutResult) -> CGRect {
        let descTasks = descendantTaskCounts(in: sheet)
        var lookup: [UUID: Topic] = [:]
        for topic in sheet.allTopics { lookup[topic.id] = topic }
        var extent = AnnotationExtent()
        var pending = topicIDs
        var seen = Set<UUID>()
        while let id = pending.popLast() {
            guard seen.insert(id).inserted, let frame = layout.frames[id], annotationFinite(frame) else { continue }
            if let topic = lookup[id] {
                extent.include(envelopeFrame(for: topic, frame: frame, descendantTaskCount: descTasks[id] ?? 0))
                if !topic.collapsed { pending.append(contentsOf: topic.children.map(\.id)) }
            } else {
                extent.include(frame)
            }
        }
        return extent.rect
    }

    /// Returns the below-title task metadata pill obstacle rect for a topic, if any.
    public static func taskMetadataPillRect(for topic: Topic, frame: CGRect, descendantTaskCount: Int = 0) -> CGRect? {
        guard hasBelowTitleTaskPills(topic, descendantTaskCount: descendantTaskCount) else { return nil }
        var totalWidth: CGFloat = 0
        var pillCount = 0
        if descendantTaskCount > 0 {
            let total = descendantTaskCount + (topic.task != nil ? 1 : 0)
            let textLen = "\(total)/\(total)".count
            totalWidth += CGFloat(textLen) * 6.5 + 12
            pillCount += 1
        }
        if let due = topic.task?.due?.trimmingCharacters(in: .whitespacesAndNewlines), !due.isEmpty {
            totalWidth += CGFloat(due.count) * 6.2 + 12
            pillCount += 1
        }
        if let assignee = topic.task?.assignee.trimmingCharacters(in: .whitespacesAndNewlines), !assignee.isEmpty {
            totalWidth += CGFloat(assignee.count + 1) * 6.2 + 12
            pillCount += 1
        }
        if pillCount > 1 { totalWidth += CGFloat(pillCount - 1) * 4 }
        return CGRect(x: frame.minX + 4, y: frame.maxY + 2, width: max(36, totalWidth), height: 18)
    }

    public static func compute(_ sheet: Sheet, layout: LayoutResult) -> AnnotationPlacements {
        // One visible preorder serves callouts, badges and reverse subtree unions.
        // Do not flatten every referenced branch separately for every annotation.
        let descTaskCounts = descendantTaskCounts(in: sheet)
        var nodes: [AnnotationNode] = []
        var pending = Array(([sheet.root] + sheet.floating).reversed())
        var visited = Set<UUID>()
        var hasCallouts = false
        while let topic = pending.popLast() {
            guard visited.insert(topic.id).inserted else { continue }
            if let frame = layout.frames[topic.id], annotationFinite(frame) {
                let callout = topic.callout.flatMap { annotationHasText($0) ? $0 : nil }
                let descTasks = descTaskCounts[topic.id] ?? 0
                let hasTaskPills = hasBelowTitleTaskPills(topic, descendantTaskCount: descTasks)
                let taskPillRect = taskMetadataPillRect(for: topic, frame: frame, descendantTaskCount: descTasks)
                nodes.append(AnnotationNode(id: topic.id, frame: frame,
                                            children: topic.collapsed ? [] : topic.children.map(\.id),
                                            hasAnyChildren: !topic.children.isEmpty,
                                            callout: callout, calloutOffset: topic.calloutOffset,
                                            notes: !topic.notes.isEmpty, link: topic.link != nil,
                                            hasTaskPills: hasTaskPills, taskPillRect: taskPillRect))
                hasCallouts = hasCallouts || callout != nil
            }
            if !topic.collapsed { pending.append(contentsOf: topic.children.reversed()) }
        }
        let hasGroups = sheet.boundaries.contains { annotationHasText($0.title) }
            || sheet.summaries.contains { annotationHasText($0.title) }
        // Empty maps avoid CoreText setup and spatial-index construction entirely.
        guard hasCallouts || hasGroups else { return AnnotationPlacements() }

        var envelopes: [UUID: CGRect] = [:]
        if !sheet.boundaries.isEmpty || !sheet.summaries.isEmpty {
            envelopes.reserveCapacity(nodes.count)
            for node in nodes.reversed() {
                var extent = AnnotationExtent()
                let nodeEnvelope = node.hasTaskPills
                    ? CGRect(x: node.frame.minX, y: node.frame.minY,
                             width: node.frame.width, height: node.frame.height + belowTitleTaskPillClearance)
                    : node.frame
                extent.include(nodeEnvelope)
                for child in node.children {
                    if let rect = envelopes[child] { extent.include(rect) }
                }
                envelopes[node.id] = extent.rect
            }
        }
        func group(_ ids: [UUID]) -> CGRect {
            var extent = AnnotationExtent()
            for id in ids {
                if let rect = envelopes[id] { extent.include(rect) }
            }
            return extent.rect
        }
        let boundaries: [AnnotationGroup] = sheet.boundaries.compactMap {
            // Untitled boundaries still draw an outline that labels must avoid.
            let frame = group($0.topics)
            guard annotationFinite(frame) else { return nil }
            return AnnotationGroup(id: $0.id, title: $0.title, frame: frame)
        }
        let summaries: [AnnotationGroup] = sheet.summaries.compactMap {
            let frame = group($0.topics)
            guard annotationFinite(frame) else { return nil }
            return AnnotationGroup(id: $0.id, title: $0.title, frame: frame)
        }
        guard hasCallouts || boundaries.contains(where: { annotationHasText($0.title) })
            || summaries.contains(where: { annotationHasText($0.title) })
        else { return AnnotationPlacements() }

        let rootMidX = layout.frames[sheet.root.id]?.midX ?? 0
        var metrics = AnnotationMetrics()
        var obstacles = AnnotationGrid()
        var known = Set<UUID>()
        for node in nodes {
            known.insert(node.id)
            obstacles.insert(node.frame.insetBy(dx: -4, dy: -4))
            if node.hasAnyChildren {
                let skel = layout.resolvedSkeletons[node.id]
                if skel == .tree || skel == .treeLeft || skel == .organization {
                    let badgeRect = CGRect(
                        x: node.frame.midX - 10,
                        y: node.frame.maxY - 2,
                        width: 20,
                        height: BoundaryTokens.collapseBadgeClearance + 2
                    )
                    obstacles.insert(badgeRect.insetBy(dx: -3, dy: -2))
                } else if skel == .organizationUp {
                    let badgeRect = CGRect(
                        x: node.frame.midX - 10,
                        y: node.frame.minY - BoundaryTokens.collapseBadgeClearance,
                        width: 20,
                        height: BoundaryTokens.collapseBadgeClearance + 2
                    )
                    obstacles.insert(badgeRect.insetBy(dx: -3, dy: -2))
                }
            }
            if let pillRect = node.taskPillRect {
                obstacles.insert(pillRect.insetBy(dx: -4, dy: -4))
            }
            if node.notes || node.link {
                let badge = ([node.notes ? "≡" : nil, node.link ? "↗" : nil].compactMap { $0 }).joined(separator: "  ")
                let size = metrics.size(badge, kind: .badge)
                let badgeCount = (node.notes ? 1 : 0) + (node.link ? 1 : 0)
                let nativeWidth = CGFloat(badgeCount - 1) * 18 + 14
                let badgeWidth = max(size.width, nativeWidth)
                let badgeHeight = max(17, size.height)
                // Canvas uses 14pt icons at an 18pt stride; export uses text
                // in a 17pt row. Reserve both the bottom-left region and the
                // top-right region (used when task pills or downward edges occupy bottom).
                let bottomRect = CGRect(x: node.frame.minX + 3, y: node.frame.maxY + 1,
                                        width: badgeWidth, height: badgeHeight)
                obstacles.insert(bottomRect.insetBy(dx: -4, dy: -4))
                let topRightRect = CGRect(x: node.frame.maxX - badgeWidth - 4,
                                          y: node.frame.minY - badgeHeight - 1,
                                          width: badgeWidth, height: badgeHeight)
                obstacles.insert(topRightRect.insetBy(dx: -4, dy: -4))
            }
        }
        // Custom layout results may contain an otherwise unknown visible topic.
        // Keep every supplied visible body as an obstacle without changing order.
        for id in layout.frames.keys.filter({ !known.contains($0) }).sorted(by: { $0.uuidString < $1.uuidString }) {
            if let frame = layout.frames[id], annotationFinite(frame) {
                obstacles.insert(frame.insetBy(dx: -4, dy: -4))
            }
        }

        // Boundaries and table cells have translucent interiors, so protect
        // their strokes rather than reserving whole regions. Owner-specific
        // cells retain both a merged outer slot and any nested table inside it.
        for boundary in boundaries {
            obstacles.insertPerimeter(boundaryBox(for: boundary.frame))
        }
        for (owner, cells) in layout.cellGroups where layout.frames[owner] != nil {
            for (topic, rect) in cells where layout.frames[topic] != nil {
                obstacles.insertPerimeter(rect)
            }
        }

        // The existing summary brace spans offsets 15...39 on the outward
        // side. Reserve its entire vertical strip before any callout is placed,
        // even when the summary has no text, so moving a bubble cannot merely
        // exchange a topic collision for a brace collision.
        for summary in summaries {
            let r = summary.frame
            let x = r.midX < rootMidX ? r.minX - 39 : r.maxX + 15
            let strip = CGRect(x: x, y: r.minY, width: 24, height: r.height)
            obstacles.insert(strip.insetBy(dx: -4, dy: -4))
        }

        // Keep a topic-only copy of the obstacle grid for bounded local fallback
        // before registering branch edges and structural connectors.
        var bodyObstacles = obstacles
        if nodes.count <= 2_000 {
            let scene = StructureGeometry.compute(sheet, layout: layout)
            for connection in scene.connections {
                obstacles.insertPath(connection.points, cubic: connection.kind == .cubic, trimEnds: 6)
            }
            for decoration in scene.decorations {
                if decoration.kind == .matrixCell || decoration.kind == .matrixHeader { continue }
                if decoration.points.count >= 2 {
                    obstacles.insertPath(decoration.points, cubic: false, trimEnds: 2)
                }
            }
        }

        var callouts: [UUID: CGRect] = [:], boundaryLabels: [UUID: CGRect] = [:], summaryLabels: [UUID: CGRect] = [:]
        // Callout bodies reserve their space first, before boundary/summary text.
        // `Topic.calloutOffset` is applied ONCE canonically here relative to the
        // owner topic's frame center (`r.midX`, `r.midY`). Renderers (Canvas &
        // Export) must consume `placements.callouts[id]` directly without adding
        // `calloutOffset` a second time.
        for node in nodes {
            guard let title = node.callout else { continue }
            let size = metrics.size(title, kind: .callout), r = node.frame
            if let offset = node.calloutOffset, offset.x.isFinite, offset.y.isFinite {
                let clampedX = max(-4000, min(4000, offset.x))
                let clampedY = max(-4000, min(4000, offset.y))
                let manual = CGRect(x: r.midX + clampedX - size.width / 2,
                                    y: r.midY + clampedY - size.height / 2,
                                    width: size.width, height: size.height)
                if annotationFinite(manual) {
                    obstacles.insert(manual.insetBy(dx: -4, dy: -4))
                    bodyObstacles.insert(manual.insetBy(dx: -4, dy: -4))
                    callouts[node.id] = manual
                    continue
                }
            }
            let badgeTopClearance: CGFloat = (node.notes || node.link) ? 24 : 10
            let above = r.minY - size.height - badgeTopClearance
            let below = r.maxY + ((node.notes || node.link) ? 24 : 12)
            let candidates = [
                CGRect(x: r.midX + 8, y: above, width: size.width, height: size.height),
                CGRect(x: r.midX - size.width - 8, y: above, width: size.width, height: size.height),
                CGRect(x: r.midX - size.width / 2, y: above, width: size.width, height: size.height),
                CGRect(x: r.maxX + 12, y: r.midY - size.height / 2, width: size.width, height: size.height),
                CGRect(x: r.minX - size.width - 12, y: r.midY - size.height / 2, width: size.width, height: size.height),
                CGRect(x: r.midX + 8, y: below, width: size.width, height: size.height),
                CGRect(x: r.midX - size.width - 8, y: below, width: size.width, height: size.height),
                CGRect(x: r.midX - size.width / 2, y: below, width: size.width, height: size.height),
            ]
            // Prefer edge-clear local spots near the owner; if edges crowd every
            // local candidate, prefer a topic-clear local spot over teleporting
            // across the entire map.
            if let rect = obstacles.placeCallout(candidates, fallbackGrid: bodyObstacles) {
                bodyObstacles.insert(rect.insetBy(dx: -4, dy: -4))
                callouts[node.id] = rect
            }
        }
        for boundary in boundaries {
            guard annotationHasText(boundary.title) else { continue }
            let size = metrics.size(boundary.title, kind: .boundary)
            let r = boundaryBox(for: boundary.frame)
            let pillH = max(BoundaryTokens.titlePillMinHeight, size.height + BoundaryTokens.titlePillPadding.height * 2)
            let pillExtraY = (pillH - size.height) / 2
            let gap = BoundaryTokens.headerPillVerticalGap + pillExtraY
            let insetX = BoundaryTokens.headerPillHorizontalInset
            let above = r.minY - size.height - gap
            let below = r.maxY + gap
            let candidates = [
                CGRect(x: r.minX + insetX, y: above, width: size.width, height: size.height),
                CGRect(x: r.maxX - size.width - insetX, y: above, width: size.width, height: size.height),
                CGRect(x: r.minX + insetX, y: below, width: size.width, height: size.height),
                CGRect(x: r.maxX - size.width - insetX, y: below, width: size.width, height: size.height),
                CGRect(x: r.maxX + insetX, y: r.minY + 8, width: size.width, height: size.height),
                CGRect(x: r.minX - size.width - insetX, y: r.minY + 8, width: size.width, height: size.height),
            ]
            if let rect = obstacles.place(candidates) { boundaryLabels[boundary.id] = rect }
        }
        for summary in summaries {
            guard annotationHasText(summary.title) else { continue }
            let size = metrics.size(summary.title, kind: .summary), r = summary.frame
            let left = r.midX < rootMidX
            // Keep 8pt between the brace tip (39pt out) and its label.
            let x = left ? r.minX - 47 - size.width : r.maxX + 47
            let outwardEdge = left ? x + size.width : x
            let candidates = [
                CGRect(x: x, y: r.midY - size.height / 2, width: size.width, height: size.height),
                CGRect(x: x, y: r.minY, width: size.width, height: size.height),
                CGRect(x: x, y: r.maxY - size.height, width: size.width, height: size.height),
                CGRect(x: x, y: r.minY - size.height - 16, width: size.width, height: size.height),
                CGRect(x: x, y: r.maxY + 16, width: size.width, height: size.height),
            ]
            // Renderers connect from the outward brace tip. A label on the
            // opposite side makes that connector cross its own topic group.
            // Keep this constraint during local offsets and outer-lane fallback.
            if let rect = obstacles.place(candidates, allowing: {
                left ? $0.maxX <= outwardEdge : $0.minX >= outwardEdge
            }) { summaryLabels[summary.id] = rect }
        }
        return AnnotationPlacements(callouts: callouts, boundaryLabels: boundaryLabels, summaryLabels: summaryLabels)
    }
}

private func annotationHasText(_ value: String) -> Bool {
    value.contains { !$0.isWhitespace }
}

private func annotationFinite(_ rect: CGRect) -> Bool {
    !rect.isNull && !rect.isInfinite && rect.width > 0 && rect.height > 0
        && rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
}

/// Extrema avoid dictionary-order-dependent accumulation of reconstructed CGRects.
private struct AnnotationExtent {
    private var minX = CGFloat.infinity, minY = CGFloat.infinity
    private var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
    mutating func include(_ value: CGRect) {
        guard annotationFinite(value) else { return }
        minX = min(minX, value.minX); minY = min(minY, value.minY)
        maxX = max(maxX, value.maxX); maxY = max(maxY, value.maxY)
    }
    var rect: CGRect {
        guard minX <= maxX, minY <= maxY else { return .null }
        var value = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        // Subtracting extrema and adding the origin back can round a maximum
        // edge inward. Keep exact spans unchanged and round only that edge out.
        if value.maxX < maxX { value.size.width = value.width.nextUp }
        if value.maxY < maxY { value.size.height = value.height.nextUp }
        return annotationFinite(value) ? value : .null
    }
}

private struct AnnotationNode {
    let id: UUID
    let frame: CGRect
    let children: [UUID]
    let hasAnyChildren: Bool
    let callout: String?
    let calloutOffset: CGPoint?
    let notes: Bool
    let link: Bool
    let hasTaskPills: Bool
    let taskPillRect: CGRect?
}

private struct AnnotationGroup {
    let id: UUID
    let title: String
    let frame: CGRect
}

private struct AnnotationMetrics {
    enum Kind: Hashable { case callout, boundary, summary, badge }
    private struct Key: Hashable { let text: String; let kind: Kind }
    private var cache: [Key: CGSize] = [:]
    private var fonts: [Kind: CTFont] = [:]

    private mutating func font(_ kind: Kind) -> CTFont {
        if let value = fonts[kind] { return value }
        let size: CGFloat
        switch kind {
        case .callout: size = AnnotationLayout.calloutFontSize
        case .boundary: size = AnnotationLayout.boundaryFontSize
        case .summary: size = AnnotationLayout.summaryFontSize
        case .badge: size = 10
        }
        let base = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let value: CTFont
        if kind == .callout { value = base }
        else {
            let descriptor = CTFontDescriptorCreateWithAttributes([
                kCTFontTraitsAttribute as String: [kCTFontWeightTrait as String: 0.23]
            ] as CFDictionary)
            value = CTFontCreateCopyWithAttributes(base, size, nil, descriptor)
        }
        fonts[kind] = value
        return value
    }

    mutating func size(_ text: String, kind: Kind) -> CGSize {
        let key = Key(text: text, kind: kind)
        if let value = cache[key] { return value }
        let face = font(kind)
        let padding = kind == .callout ? AnnotationLayout.calloutTextInset : .zero
        let maximumWidth: CGFloat = kind == .badge ? 80 : 240
        let textWidth = maximumWidth - 2 * padding.width
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let attributes = [NSAttributedString.Key(rawValue: kCTFontAttributeName as String): face]
        let attributed = NSAttributedString(string: normalized, attributes: attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let measured = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude), nil)
        let lineHeight = max(1, CTFontGetAscent(face) + CTFontGetDescent(face) + CTFontGetLeading(face))
        let explicitLines = max(1, normalized.reduce(1) { $1 == "\n" ? $0 + 1 : $0 })
        let width = min(maximumWidth, max(kind == .callout ? 60 : 1,
                                        ceil(measured.width.isFinite ? measured.width : textWidth) + 2 * padding.width + 2))
        let measuredHeight = measured.height.isFinite ? measured.height : lineHeight * CGFloat(explicitLines)
        let height = max(kind == .callout ? 28 : 1,
                         ceil(max(measuredHeight, lineHeight * CGFloat(explicitLines))) + 2 * padding.height + 2)
        let value = CGSize(width: width, height: height)
        cache[key] = value
        return value
    }
}

/// Dynamic uniform grid. Normal topic/label candidates examine a few cells.
/// Long perimeters use buckets on their narrow axis; only rectangles spanning
/// many cells on both axes need a side list.
private struct AnnotationGrid {
    private struct Cell: Hashable { let x: Int; let y: Int }
    private struct Span { let x0: Int; let x1: Int; let y0: Int; let y1: Int }
    private struct Perimeter: Hashable {
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat
    }
    private let cellSize: CGFloat = 256
    private var cells: [Cell: [Int]] = [:]
    private var horizontalStrips: [Int: [Int]] = [:]
    private var verticalStrips: [Int: [Int]] = [:]
    private var perimeters = Set<Perimeter>()
    private var rectangles: [CGRect] = []
    private var wide: [Int] = []
    private var extent = AnnotationExtent()

    private func span(_ rect: CGRect) -> Span? {
        guard annotationFinite(rect),
              let x0 = Int(exactly: floor(rect.minX / cellSize)),
              let x1 = Int(exactly: floor(rect.maxX / cellSize)),
              let y0 = Int(exactly: floor(rect.minY / cellSize)),
              let y1 = Int(exactly: floor(rect.maxY / cellSize)) else { return nil }
        let columns = floor(rect.maxX / cellSize) - floor(rect.minX / cellSize) + 1
        let rows = floor(rect.maxY / cellSize) - floor(rect.minY / cellSize) + 1
        guard columns <= 32, rows <= 32, columns * rows <= 128 else { return nil }
        return Span(x0: x0, x1: x1, y0: y0, y1: y1)
    }

    private func axisRange(_ minimum: CGFloat, _ maximum: CGFloat) -> ClosedRange<Int>? {
        let first = floor(minimum / cellSize), last = floor(maximum / cellSize)
        // Check the floating-point span before converting or subtracting Ints.
        // A strip occupies at most 32 buckets, regardless of its long edge.
        guard first.isFinite, last.isFinite, first <= last, last - first < 32,
              let lower = Int(exactly: first), let upper = Int(exactly: last) else { return nil }
        return lower...upper
    }

    mutating func insert(_ rect: CGRect) {
        guard annotationFinite(rect) else { return }
        let index = rectangles.count
        rectangles.append(rect)
        extent.include(rect)
        if let span = span(rect) {
            for y in span.y0...span.y1 {
                for x in span.x0...span.x1 { cells[Cell(x: x, y: y), default: []].append(index) }
            }
        } else if let rows = axisRange(rect.minY, rect.maxY) {
            for y in rows { horizontalStrips[y, default: []].append(index) }
        } else if let columns = axisRange(rect.minX, rect.maxX) {
            for x in columns { verticalStrips[x, default: []].append(index) }
        } else {
            wide.append(index)
        }
    }

    mutating func insertPerimeter(_ rect: CGRect) {
        guard annotationFinite(rect) else { return }
        let key = Perimeter(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
        // An uninterrupted tree table shares cells between parent and child
        // groups. Hash the full geometry once, without quadratic array scans.
        guard perimeters.insert(key).inserted else { return }
        let clearance: CGFloat = 4
        let thickness = clearance * 2
        insert(CGRect(x: rect.minX - clearance, y: rect.minY - clearance,
                      width: rect.width + thickness, height: thickness))
        insert(CGRect(x: rect.minX - clearance, y: rect.maxY - clearance,
                      width: rect.width + thickness, height: thickness))
        insert(CGRect(x: rect.minX - clearance, y: rect.minY - clearance,
                      width: thickness, height: rect.height + thickness))
        insert(CGRect(x: rect.maxX - clearance, y: rect.minY - clearance,
                      width: thickness, height: rect.height + thickness))
    }

    private func intersects(_ rect: CGRect) -> Bool {
        guard annotationFinite(rect) else { return true }
        guard let span = span(rect) else { return rectangles.contains { $0.intersects(rect) } }
        for y in span.y0...span.y1 {
            for x in span.x0...span.x1 {
                for index in cells[Cell(x: x, y: y)] ?? [] where rectangles[index].intersects(rect) { return true }
            }
        }
        // Intersecting strips share at least one cell on their indexed axis.
        // Keep CGRect's exact collision semantics after this broad-phase lookup.
        for y in span.y0...span.y1 {
            for index in horizontalStrips[y] ?? [] where rectangles[index].intersects(rect) { return true }
        }
        for x in span.x0...span.x1 {
            for index in verticalStrips[x] ?? [] where rectangles[index].intersects(rect) { return true }
        }
        return wide.contains { rectangles[$0].intersects(rect) }
    }

    mutating func insertPath(_ points: [CGPoint], cubic: Bool, trimEnds: CGFloat) {
        guard points.count >= 2 else { return }
        let samples: [CGPoint]
        if cubic, points.count == 4 {
            let steps = 6
            samples = (0...steps).map { i in
                let t = CGFloat(i) / CGFloat(steps), u = 1 - t
                let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, e = t * t * t
                return CGPoint(x: a * points[0].x + b * points[1].x + c * points[2].x + e * points[3].x,
                               y: a * points[0].y + b * points[1].y + c * points[2].y + e * points[3].y)
            }
        } else {
            samples = points
        }
        let count = samples.count - 1
        for i in 0..<count {
            var a = samples[i], b = samples[i + 1]
            let dx = b.x - a.x, dy = b.y - a.y
            let length = hypot(dx, dy)
            guard length.isFinite, length > 1 else { continue }
            if trimEnds > 0 {
                let startTrim = i == 0 ? min(trimEnds, length * 0.35) : 0
                let endTrim = i == count - 1 ? min(trimEnds, length * 0.35) : 0
                if startTrim + endTrim >= length { continue }
                let ux = dx / length, uy = dy / length
                a = CGPoint(x: a.x + ux * startTrim, y: a.y + uy * startTrim)
                b = CGPoint(x: b.x - ux * endTrim, y: b.y - uy * endTrim)
            }
            let subLen = hypot(b.x - a.x, b.y - a.y)
            let pieces = max(1, min(6, Int(ceil(subLen / 64))))
            for p in 0..<pieces {
                let t0 = CGFloat(p) / CGFloat(pieces), t1 = CGFloat(p + 1) / CGFloat(pieces)
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                let rect = CGRect(x: min(p0.x, p1.x) - 3, y: min(p0.y, p1.y) - 3,
                                  width: abs(p1.x - p0.x) + 6, height: abs(p1.y - p0.y) + 6)
                insert(rect)
            }
        }
    }

    mutating func placeCallout(_ candidates: [CGRect], fallbackGrid: AnnotationGrid) -> CGRect? {
        func valid(_ rect: CGRect) -> Bool { annotationFinite(rect) && !intersects(rect) }
        func validBodyOnly(_ rect: CGRect) -> Bool { annotationFinite(rect) && !fallbackGrid.intersects(rect) }
        func reserved(_ rect: CGRect) -> CGRect { rect.insetBy(dx: -4, dy: -4) }
        for rect in candidates where valid(rect) {
            insert(reserved(rect))
            return rect
        }
        let directions: [(CGFloat, CGFloat)] = [
            (0, -1), (0, 1), (1, 0), (-1, 0),
            (1, -1), (-1, -1), (1, 1), (-1, 1)
        ]
        for distance: CGFloat in [16, 32, 52, 76, 104, 140] {
            for base in candidates {
                for (dx, dy) in directions {
                    let rect = base.offsetBy(dx: dx * distance, dy: dy * distance)
                    if valid(rect) { insert(reserved(rect)); return rect }
                }
            }
        }
        // Stay local near the owner if a topic-clear spot exists rather than
        // teleporting the callout across the entire map.
        for rect in candidates where validBodyOnly(rect) {
            insert(reserved(rect))
            return rect
        }
        for distance: CGFloat in [16, 32, 56, 88, 128] {
            for base in candidates {
                for (dx, dy) in directions {
                    let rect = base.offsetBy(dx: dx * distance, dy: dy * distance)
                    if validBodyOnly(rect) { insert(reserved(rect)); return rect }
                }
            }
        }
        return place(candidates)
    }

    mutating func place(_ candidates: [CGRect],
                        allowing isAllowed: (CGRect) -> Bool = { _ in true }) -> CGRect? {
        func valid(_ rect: CGRect) -> Bool {
            annotationFinite(rect) && isAllowed(rect) && !intersects(rect)
        }
        func reserved(_ rect: CGRect) -> CGRect { rect.insetBy(dx: -4, dy: -4) }
        // Keep the existing location whenever it is clear; alternate positions
        // retain the annotation's semantic constraints throughout every search.
        for rect in candidates where valid(rect) {
            insert(reserved(rect))
            return rect
        }
        // A bounded local search handles crowded neighboring rows without
        // building a combinatorial global label-placement problem.
        for distance: CGFloat in [24, 48, 96] {
            for base in candidates {
                for delta in [CGPoint(x: 0, y: -distance), CGPoint(x: 0, y: distance),
                              CGPoint(x: distance, y: 0), CGPoint(x: -distance, y: 0)] {
                    let rect = base.offsetBy(dx: delta.x, dy: delta.y)
                    if valid(rect) { insert(reserved(rect)); return rect }
                }
            }
        }
        guard let preferred = candidates.first(where: { annotationFinite($0) && isAllowed($0) })
        else { return nil }
        let all = extent.rect
        guard annotationFinite(all) else { insert(reserved(preferred)); return preferred }
        // Clear outer lanes also cover extremely dense/manual maps. The same
        // constraint applies here, so a fallback cannot reverse a summary.
        let size = preferred.size
        let alternatives = [
            CGRect(x: all.maxX + 8, y: preferred.minY, width: size.width, height: size.height),
            CGRect(x: all.minX - size.width - 8, y: preferred.minY, width: size.width, height: size.height),
            CGRect(x: preferred.minX, y: all.minY - size.height - 8, width: size.width, height: size.height),
            CGRect(x: preferred.minX, y: all.maxY + 8, width: size.width, height: size.height),
        ]
        let sorted = alternatives.enumerated().sorted {
            let a = hypot($0.element.midX - preferred.midX, $0.element.midY - preferred.midY)
            let b = hypot($1.element.midX - preferred.midX, $1.element.midY - preferred.midY)
            return a == b ? $0.offset < $1.offset : a < b
        }
        for (_, rect) in sorted where valid(rect) {
            insert(reserved(rect))
            return rect
        }
        return nil
    }
}
