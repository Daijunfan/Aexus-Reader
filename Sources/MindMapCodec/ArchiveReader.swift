import Foundation
import CoreGraphics
import MindMapCore

struct XmindJSONReader {
    let resources: [String: Data]
    var boundaries: [Boundary] = []
    var summaries: [Summary] = []
    private var inspectedImagePaths: Set<String> = []
    private var intrinsicImageSizes: [String: CGSize] = [:]

    init(resources: [String: Data]) {
        self.resources = resources
    }

    /// Resource bytes are authoritative for this derived cache. Remember both
    /// readable and unsupported headers once per archive path; each topic may
    /// retain its own fallback cache when those current bytes cannot be read.
    private mutating func intrinsicImageSize(at path: String) -> CGSize? {
        if inspectedImagePaths.insert(path).inserted, let data = resources[path] {
            intrinsicImageSizes[path] = archiveImageIntrinsicSize(data)
        }
        return intrinsicImageSizes[path]
    }

    mutating func topic(_ raw: JSONObject, root: Bool = false) -> Topic {
        let external = raw["id"]?.str
        let id = archiveID(external)
        let children = raw["children"]?.dict ?? [:]
        var item = Topic(id: id, title: raw["title"]?.str ?? "")
        item.foreignID = retainedID(external, id)
        item.children = objectList(children["attached"]).map { topic($0) }
        item.skeleton = Skeleton.xmind(raw["structureClass"]?.str)
        item.collapsed = raw["branch"]?.str == "folded"
        item.position = raw["position"]?.point
        item.link = raw["href"]?.str
        if let labels = raw["labels"]?.list { item.labels = labels.compactMap(\.str) }
        else if let label = raw["labels"]?.str { item.labels = [label] }
        item.markers = raw["markers"]?.list?.compactMap { entry in
            entry.str ?? entry.dict?["markerId"]?.str ?? entry.dict?["id"]?.str
        } ?? []
        item.notes = archiveNoteText(raw["notes"])
        item.callout = objectList(children["callout"]).first?["title"]?.str
        let imagePath = raw["image"]?.dict?["src"]?.str.flatMap {
            archiveResourcePath($0, resources: resources)
        }
        if let imagePath { item.image = resources[imagePath] }

        let props = raw["style"]?.dict?["properties"]?.dict ?? [:]
        item.style = nativeTopicStyle(props)

        let app = raw["aexus"]?.dict ?? [:]
        if let style = decoded(TopicStyle.self, app["style"]) {
            let native = item.style
            item.style = style
            // Older Aexus extensions did not contain the newly modeled fields.
            // New writers mark the style schema to distinguish explicit nils
            // (inherit) from native fallbacks such as combined decorations.
            if app["styleSchema"]?.num != 2 {
            item.style.fillOpacity = style.fillOpacity ?? native.fillOpacity
            item.style.borderWidth = style.borderWidth ?? native.borderWidth
            item.style.borderDash = style.borderDash ?? native.borderDash
            item.style.bold = style.bold ?? native.bold
            item.style.italic = style.italic ?? native.italic
            item.style.underline = style.underline ?? native.underline
            item.style.strikethrough = style.strikethrough ?? native.strikethrough
            item.style.textAlignment = style.textAlignment ?? native.textAlignment
            item.style.branchColor = style.branchColor ?? native.branchColor
            item.style.branchDash = style.branchDash ?? native.branchDash
            item.style.textCase = style.textCase ?? native.textCase
            item.style.fixedWidth = style.fixedWidth ?? native.fixedWidth
            }
        }
        if let previous = ArchiveNativeBaseline.read(app)?["topicProperties"]?.dict {
            ArchiveNativeBaseline.rebase(&item.style, previous: previous, current: props)
        }
        if let skeleton = app["skeleton"]?.str { item.skeleton = Skeleton(rawValue: skeleton) ?? item.skeleton }
        if root, case .null? = app["skeleton"] { item.skeleton = nil }
        if !root, ArchiveNativeBaseline.structureChanged(raw) {
            item.skeleton = Skeleton.xmind(raw["structureClass"]?.str)
        }
        item.task = decoded(TaskInfo.self, app["task"]) ?? readTaskExtension(raw)
        item.equation = app["equation"]?.str ?? readMathJaxExtension(raw)
        item.sticker = app["sticker"]?.str ?? raw["sticker"]?.str
        item.calloutOffset = app["calloutOffset"]?.point
        item.calloutStyle = decoded(TopicStyle.self, app["calloutStyle"])
        item.imagePlacement = app["imagePlacement"]?.str
        item.attachmentName = app["attachmentName"]?.str
        item.attachmentResource = app["attachmentResource"]?.str
        let nativeCallout = item.callout
        if case .null? = app["callout"] { item.callout = nil }
        else { item.callout = app["callout"]?.str ?? item.callout }
        if let previous = ArchiveNativeBaseline.read(app)?["calloutTitle"],
           previous != (nativeCallout.map(JSONValue.string) ?? .null) {
            item.callout = nativeCallout
        }

        var boundarySlots: [ArchiveImportSlot] = []
        for (slot, value) in (raw["boundaries"]?.list ?? []).enumerated() {
            guard let b = value.dict else { continue }
            let topics = rangeTopics(b["range"], in: item.children)
            guard !topics.isEmpty else { continue }
            var boundary = Boundary(topics: topics, title: b["title"]?.str ?? "")
            boundary.id = archiveID(b["id"]?.str)
            let properties = b["style"]?.dict?["properties"]?.dict ?? [:]
            boundary.lineStyle = nativeBoundaryLineStyle(properties["line-pattern"])
                ?? nativeBoundaryLineStyle(properties["border-line-pattern"])
            boundary.shape = nativeBoundaryShape(properties["shape-class"])
            boundary.fillColor = properties["svg:fill"]?.str
            boundary.borderColor = properties["line-color"]?.str ?? properties["border-line-color"]?.str
            boundary.borderWidth = nativeBorderWidth(properties["line-width"]) ?? nativeBorderWidth(properties["border-line-width"])
            boundaries.append(boundary)
            boundarySlots.append(ArchiveImportSlot(slot: slot, id: boundary.id))
        }
        let summaryChildren = children["summary"]?.list ?? []
        var summarySlots: [ArchiveImportSlot] = []
        for (slot, value) in (raw["summaries"]?.list ?? []).enumerated() {
            guard let s = value.dict else { continue }
            let topics = rangeTopics(s["range"], in: item.children)
            guard !topics.isEmpty else { continue }
            let childSlot = s["topicId"]?.str.flatMap { target in
                summaryChildren.firstIndex { $0.dict?["id"]?.str == target }
            }
            let child = childSlot.flatMap { summaryChildren[$0].dict }
            let title = child?["title"]?.str ?? s["title"]?.str ?? "Summary"
            var summary = Summary(topics: topics, title: title)
            summary.id = archiveID(s["id"]?.str)
            let sProps = s["style"]?.dict?["properties"]?.dict ?? [:]
            summary.braceShape = nativeSummaryShape(sProps["shape-class"])
            summary.lineColor = sProps["line-color"]?.str
            summaries.append(summary)
            summarySlots.append(ArchiveImportSlot(slot: slot, id: summary.id, childSlot: childSlot))
        }

        // Preserve unknown fields and nested standard payloads; never duplicate attached subtrees.
        item.extras = raw
        for key in ["id","title","href","branch","labels"] { item.extras.removeValue(forKey: key) }
        var otherChildren = children
        otherChildren.removeValue(forKey: "attached")
        if root { otherChildren.removeValue(forKey: "detached") }
        item.extras["children"] = otherChildren.isEmpty ? nil : .object(otherChildren)
        if raw["notes"] != nil {
            // Capture the text actually imported, including HTML-only notes.
            // This distinguishes a subsequent explicit clear from the default
            // empty model of a new Topic carrying an unprojected native payload.
            var importedApp = item.extras["aexus"]?.dict ?? [:]
            var baseline = importedApp["nativeBaseline"]?.dict ?? [:]
            baseline["version"] = .number(1)
            baseline["notes"] = .string(item.notes)
            importedApp["nativeBaseline"] = .object(baseline)
            item.extras["aexus"] = .object(importedApp)
        }
        if raw["boundaries"] != nil || raw["summaries"] != nil || children["summary"] != nil ||
            raw[ArchiveImportState.key] != nil {
            ArchiveImportState.install(["boundaries": boundarySlots, "summaries": summarySlots],
                                       scope: "topic", in: &item.extras)
        }
        if let imagePath, let size = intrinsicImageSize(at: imagePath) {
            // Refresh stale metadata left by an external image replacement.
            // Explicit native image.width/height remain unchanged and retain
            // precedence in TopicMedia.imageDisplaySize.
            item.setImageIntrinsicSize(size)
        }
        return item
    }

    private func rangeTopics(_ range: JSONValue?, in children: [Topic]) -> [UUID] {
        let numbers: [Int]
        if let text = range?.str {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (text.first == "(" && text.last == ")") ||
                  (text.first == "[" && text.last == "]") else { return [] }
            let parts = text.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return [] }
            numbers = parts.compactMap { Int(String($0).trimmingCharacters(in: .whitespacesAndNewlines)) }
        } else {
            guard let values = range?.list, values.count == 2 else { return [] }
            numbers = values.compactMap { $0.num.flatMap { Int(exactly: $0) } }
        }
        guard numbers.count == 2, !children.isEmpty, let a = numbers.first, let b = numbers.last,
              a >= 0, b >= a, b < children.count else { return [] }
        return children[a...b].map(\.id)
    }

    mutating func sheet(_ raw: JSONObject) throws -> Sheet {
        guard let rootRaw = raw["rootTopic"]?.dict else { throw MindMapArchiveError.invalidContent("Sheet missing rootTopic") }
        boundaries = []; summaries = []
        let external = raw["id"]?.str, id = archiveID(external)
        let root = topic(rootRaw, root: true)
        var sheet = Sheet(id: id, title: raw["title"]?.str ?? raw["sheetTitle"]?.str ?? "Sheet", root: root)
        sheet.foreignID = retainedID(external, id)
        sheet.floating = objectList(rootRaw["children"]?.dict?["detached"]).map { topic($0) }
        sheet.skeleton = Skeleton.xmind(rootRaw["structureClass"]?.str) ?? .mindmap
        let app = raw["aexus"]?.dict ?? [:]
        if let name = app["skeleton"]?.str, let skeleton = Skeleton(rawValue: name) { sheet.skeleton = skeleton }
        var parsedThemeBackground: String? = nil
        var parsedThemeRainbow: Bool? = nil
        if let theme = raw["theme"]?.str {
            sheet.theme = theme
        } else if let themeObj = raw["theme"]?.dict {
            let parsed = parseOfficialSheetTheme(themeObj)
            sheet.theme = parsed.themeID
            parsedThemeBackground = parsed.background
            if !parsed.multiLineColors.isEmpty { parsedThemeRainbow = true }
        }
        if let theme = app["theme"]?.str { sheet.theme = theme }
        if let options = decoded(MapOptions.self, app["options"]) { sheet.options = options }
        else {
            sheet.options.background = raw["style"]?.dict?["properties"]?.dict?["svg:fill"]?.str ?? parsedThemeBackground
            if let rainbow = parsedThemeRainbow { sheet.options.rainbow = rainbow }
        }
        sheet.numberingStyle = app["numberingStyle"]?.str
        sheet.globalFont = app["globalFont"]?.str
        sheet.allowOverlap = app["allowOverlap"]?.bool ?? (raw["topicOverlapping"]?.str == "overlap")
        sheet.showLegend = app["showLegend"]?.bool ?? false
        sheet.taperedDefault = app["taperedDefault"]?.bool ?? true
        if ArchiveNativeBaseline.structureChanged(rootRaw) {
            sheet.skeleton = Skeleton.xmind(rootRaw["structureClass"]?.str) ?? .mindmap
            sheet.root.skeleton = nil
        }
        let baseline = ArchiveNativeBaseline.read(app)
        if let previous = baseline?["sheetProperties"]?.dict {
            let background = raw["style"]?.dict?["properties"]?.dict?["svg:fill"]?.str
            if previous["svg:fill"]?.str != background { sheet.options.background = background }
        }
        sheet.boundaries = ArchiveNativeBaseline.groups(
            decoded([Boundary].self, app["boundaries"]), native: boundaries,
            emitted: ArchiveNativeBaseline.emittedIDs("emittedBoundaryIDs", in: baseline)
        ) { saved, native in
            var result = native
            if Set(saved.topics) == Set(native.topics) { result.topics = saved.topics }
            result.shape = Boundary.canonicalShape(native.shape ?? saved.shape)
            result.fillColor = native.fillColor ?? saved.fillColor
            result.borderColor = native.borderColor ?? saved.borderColor
            result.borderWidth = native.borderWidth ?? saved.borderWidth
            return result
        }.map { b in
            var copy = b
            copy.shape = Boundary.canonicalShape(b.shape)
            return copy
        }
        sheet.summaries = ArchiveNativeBaseline.groups(
            decoded([Summary].self, app["summaries"]), native: summaries,
            emitted: ArchiveNativeBaseline.emittedIDs("emittedSummaryIDs", in: baseline)
        ) { saved, native in
            var result = native
            if Set(saved.topics) == Set(native.topics) { result.topics = saved.topics }
            result.braceShape = Summary.canonicalBraceShape(native.braceShape ?? saved.braceShape)
            result.lineColor = native.lineColor ?? saved.lineColor
            result.topicStyle = saved.topicStyle
            return result
        }.map { s in
            var copy = s
            copy.braceShape = Summary.canonicalBraceShape(s.braceShape)
            return copy
        }
        let ids = Set(sheet.allTopics.map(\.id))
        var relationshipSlots: [ArchiveImportSlot] = []
        sheet.relationships = []
        for (slot, value) in (raw["relationships"]?.list ?? []).enumerated() {
            guard let r = value.dict, let a = r["end1Id"]?.str, let b = r["end2Id"]?.str else { continue }
            let source = archiveID(a), target = archiveID(b)
            guard ids.contains(source), ids.contains(target) else { continue }
            var relationship = Relationship(source: source, target: target, title: r["title"]?.str ?? "")
            relationship.id = archiveID(r["id"]?.str)
            relationship.control1 = r["controlPoints"]?.dict?["0"]?.point ?? r["control1"]?.point
            relationship.control2 = r["controlPoints"]?.dict?["1"]?.point ?? r["control2"]?.point
            let rProps = r["style"]?.dict?["properties"]?.dict ?? [:]
            let rApp = r["aexus"]?.dict ?? [:]
            relationship.lineStyle = rApp["lineStyle"]?.str ?? nativeBoundaryLineStyle(rProps["line-pattern"])
            relationship.lineShape = rApp["lineShape"]?.str ?? nativeRelationshipShape(rProps["shape-class"])
            relationship.lineWidth = rApp["lineWidth"]?.num ?? nativeBorderWidth(rProps["line-width"])
            relationship.lineColor = rApp["lineColor"]?.str ?? rProps["line-color"]?.str
            relationship.startArrow = rApp["startArrow"]?.str ?? nativeArrowStyle(rProps["arrow-begin-class"])
            relationship.endArrow = rApp["endArrow"]?.str ?? nativeArrowStyle(rProps["arrow-end-class"])
            sheet.relationships.append(relationship)
            relationshipSlots.append(ArchiveImportSlot(slot: slot, id: relationship.id))
        }
        sheet.extras = raw
        for key in ["id","title","rootTopic"] { sheet.extras.removeValue(forKey: key) }
        // A bridge is created by Core in memory and is never part of native
        // content.json. An imported same-name field is therefore vendor data,
        // even if its shape happens to resemble our private bridge.
        let nativeCloneProvenance = sheet.extras.removeValue(forKey: "__aexusCloneProvenance")
        var origins = ArchiveAnnotationPersistence.read(in: app) ?? ArchiveAnnotationOrigins()
        origins.merge(ArchiveAnnotationOrigins.capture(in: sheet))
        origins.refreshChildren(in: sheet)
        // The reconciled model decides which groups still exist. Payloads never
        // recreate a group deleted here or later in either application.
        origins.retain(in: sheet)
        if raw["relationships"] != nil || raw[ArchiveImportState.key] != nil ||
            nativeCloneProvenance != nil || !origins.isEmpty {
            ArchiveImportState.install(["relationships": relationshipSlots], scope: "sheet",
                                       in: &sheet.extras, nativeCloneProvenance: nativeCloneProvenance,
                                       annotationOrigins: origins.isEmpty ? nil : origins)
        }
        return sheet
    }
}
