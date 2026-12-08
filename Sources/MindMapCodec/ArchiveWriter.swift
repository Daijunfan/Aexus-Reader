import Foundation
import MindMapCore

struct XmindJSONWriter {
    var resources: [String: Data]
    var emittedBoundaryIDs: Set<UUID> = []
    var emittedSummaryIDs: Set<UUID> = []
    var annotationPlan: ArchiveAnnotationPlan? = nil

    mutating func topic(_ item: Topic, sheet: Sheet, root: Bool = false) -> JSONObject {
        var raw = item.extras
        let imported = ArchiveImportState.take(scope: "topic", from: &raw) ?? [:]
        raw["id"] = .string(item.foreignID ?? item.id.uuidString)
        raw["class"] = raw["class"] ?? .string("topic")
        raw["title"] = .string(item.title)
        raw["titleUnedited"] = nil
        raw["position"] = archiveCoordinate(item.position, preserving: raw["position"])
        raw["href"] = item.link.map(JSONValue.string)
        raw["branch"] = item.collapsed ? .string("folded") : nil
        raw["labels"] = item.labels.isEmpty ? nil : .array(item.labels.map(JSONValue.string))
        let skeleton = root ? (item.skeleton ?? sheet.skeleton) : item.skeleton
        let oldClass = raw["structureClass"]?.str
        if let skeleton {
            if !(root && raw["structureClass"] != nil && Skeleton.xmind(oldClass) == nil && skeleton == .mindmap), Skeleton.xmind(oldClass) != skeleton { raw["structureClass"] = .string(skeleton.xmindName) }
        } else if Skeleton.xmind(oldClass) != nil { raw["structureClass"] = nil }

        let oldMarkers = raw["markers"]?.list ?? []
        func markerID(_ entry: JSONValue) -> String? {
            entry.str ?? entry.dict?["markerId"]?.str ?? entry.dict?["id"]?.str
        }
        if item.markers != oldMarkers.compactMap(markerID) {
            var usedMarkers: Set<Int> = []
            var markers = item.markers.map { marker -> JSONValue in
                if let index = oldMarkers.indices.first(where: {
                    !usedMarkers.contains($0) && markerID(oldMarkers[$0]) == marker
                }) {
                    usedMarkers.insert(index)
                    return oldMarkers[index]
                }
                return .object(["markerId": .string(marker)])
            }
            markers.append(contentsOf: oldMarkers.filter { markerID($0) == nil })
            raw["markers"] = markers.isEmpty ? nil : .array(markers)
        }
        var notes = raw["notes"]?.dict ?? [:]
        var plain = notes["plain"]?.dict ?? [:]
        let previous = archiveNoteText(raw["notes"])
        let importedNotes = ArchiveNativeBaseline.read(raw["aexus"]?.dict ?? [:])?["notes"]?.str
        // A newly authored Topic may carry native HTML before its editable text
        // has been projected. Its default empty notes are not a user clear.
        // Imported topics carry the reader's baseline, including through clones.
        let canClearNotes = importedNotes != nil || plain["content"]?.str != nil ||
            raw["notes"]?.str != nil
        if !item.notes.isEmpty {
            plain["content"] = .string(item.notes)
            notes["plain"] = .object(plain)
            if previous != item.notes { notes["html"] = nil }
        } else if !previous.isEmpty && canClearNotes {
            plain["content"] = nil
            notes["plain"] = plain.isEmpty ? nil : .object(plain)
            notes["html"] = nil
        }
        raw["notes"] = notes.isEmpty ? nil : .object(notes)

        if let image = item.image {
            var imageInfo = raw["image"]?.dict ?? [:]
            let original = imageInfo["src"]?.str
            let originalPath = original.flatMap { archiveResourcePath($0, resources: resources) }
            let path: String
            if let originalPath, resources[originalPath] == image {
                path = originalPath
            } else {
                let fileExtension: String
                if image.starts(with: [0xff, 0xd8, 0xff]) { fileExtension = "jpg" }
                else if image.starts(with: [0x47, 0x49, 0x46]) { fileExtension = "gif" }
                else if image.starts(with: [0x89, 0x50, 0x4e, 0x47]) { fileExtension = "png" }
                else { fileExtension = "img" }
                let stem = "resources/\(item.id.uuidString)"
                var candidate = "\(stem).\(fileExtension)"
                var suffix = 1
                // An imported resource at this generated name may still be used
                // by another topic or an opaque vendor payload. Never replace it.
                while let existing = resources[candidate], existing != image {
                    candidate = "\(stem)-\(suffix).\(fileExtension)"
                    suffix += 1
                }
                path = candidate
            }
            resources[path] = image
            imageInfo["src"] = originalPath == path
                ? original.map(JSONValue.string) : .string("xap:\(path)")
            raw["image"] = .object(imageInfo)
        } else if let src = raw["image"]?.dict?["src"]?.str,
                  archiveResourcePath(src, resources: resources) != nil {
            // Relative and percent-encoded references are editable images too;
            // clearing one must not resurrect it on the next load.
            raw["image"] = nil
        } else if item.image == nil, var imageInfo = raw["image"]?.dict,
                  imageInfo["src"]?.str == nil {
            imageInfo["width"] = nil
            imageInfo["height"] = nil
            raw["image"] = imageInfo.isEmpty ? nil : .object(imageInfo)
        }

        var style = raw["style"]?.dict ?? [:]
        var props = style["properties"]?.dict ?? [:]
        let defaultStyle = TopicStyle()
        func writeNative<T: Equatable>(_ key: String, _ v: T?, read: (JSONValue?) -> T?, encode: (T) -> JSONValue) {
            if let v {
                if read(props[key]) != v { props[key] = encode(v) }
            } else if read(props[key]) != nil { props[key] = nil }
        }
        if item.style.shape != defaultStyle.shape || nativeShape(props["shape-class"]) != nil {
            if nativeShape(props["shape-class"]) != item.style.shape {
                let shape = item.style.shape == "rounded" ? "roundedRect" : (item.style.shape == "rectangle" ? "rect" : item.style.shape)
                props["shape-class"] = .string("org.xmind.topicShape.\(shape)")
            }
        }
        writeNative("svg:fill", item.style.fill, read: { $0?.str }, encode: JSONValue.string)
        writeNative("border-line-color", item.style.border, read: { $0?.str }, encode: JSONValue.string)
        writeNative("fo:color", item.style.textColor, read: { $0?.str }, encode: JSONValue.string)
        // Equal semantic values retain their original native unit representation.
        writeNative("fo:font-size", item.style.fontSize, read: nativeFiniteNumber, encode: { .string("\($0)pt") })
        writeNative("fo:font-family", item.style.fontName, read: { $0?.str }, encode: JSONValue.string)
        writeNative("svg:fill-opacity",item.style.fillOpacity,read:nativeOpacity,encode:JSONValue.number)
        writeNative("border-line-width",item.style.borderWidth,read:nativeBorderWidth,encode:{ .string("\($0)pt") })
        writeNative("border-line-pattern",item.style.borderDash,read:nativeBorderDash,encode:{ .string($0 == "dashed" ? "dash" : $0 == "dotted" ? "dot" : $0) })
        writeNative("fo:font-weight",item.style.bold,read:nativeWeight,encode:{ .string($0 ? "bold" : "normal") })
        writeNative("fo:font-style",item.style.italic,read:nativeItalic,encode:{ .string($0 ? "italic" : "normal") })
        writeNative("fo:text-align",item.style.textAlignment,read:nativeAlignment,encode:JSONValue.string)
        writeNative("line-color",item.style.branchColor,read:{ $0?.str },encode:JSONValue.string)
        writeNative("line-pattern",item.style.branchDash,read:nativeBorderDash,encode:{ .string($0 == "dashed" ? "dash" : $0 == "dotted" ? "dot" : $0) })
        writeNative("fo:text-transform",item.style.textCase,read:nativeTextCase,encode:JSONValue.string)
        writeNative("svg:width",item.style.fixedWidth,read:nativeFiniteNumber,encode:{ .string("\($0)") })
        let oldDecoration = props["fo:text-decoration"]
        let underline = item.style.underline, strike = item.style.strikethrough
        if nativeDecoration(oldDecoration,token:"underline") != underline ||
            nativeDecoration(oldDecoration,token:"line-through") != strike {
            var tokens = decorationTokens(oldDecoration).filter { !["underline","line-through","strikethrough","none"].contains($0.lowercased()) }
            if underline == true { tokens.append("underline") }
            if strike == true { tokens.append("line-through") }
            if tokens.isEmpty && (underline == false || strike == false) { tokens.append("none") }
            props["fo:text-decoration"] = tokens.isEmpty ? nil : .string(tokens.joined(separator:" "))
        }
        if item.style.lineWidth != defaultStyle.lineWidth || nativeFiniteNumber(props["line-width"]) != nil {
            if nativeFiniteNumber(props["line-width"]) != item.style.lineWidth {
                props["line-width"] = .string(String(item.style.lineWidth))
            }
        }
        if item.style.lineStyle != defaultStyle.lineStyle || nativeLineStyle(props["line-class"]) != nil {
            if nativeLineStyle(props["line-class"]) != item.style.lineStyle {
                props["line-class"] = .string("org.xmind.branchConnection.\(item.style.lineStyle)")
            }
        }
        if !props.isEmpty || !style.isEmpty { style["properties"] = .object(props); style["id"] = style["id"] ?? .string(item.id.uuidString + "-style"); raw["style"] = .object(style) }

        var children = raw["children"]?.dict ?? [:]
        children["attached"] = jsonList(item.children.map { topic($0, sheet: sheet) })
        if root { children["detached"] = jsonList(sheet.floating.map { topic($0, sheet: sheet) }) }
        var callouts = children["callout"]?.list ?? []
        let explicitlyClearedCallout: Bool
        if case .null? = raw["aexus"]?.dict?["callout"] { explicitlyClearedCallout = true }
        else { explicitlyClearedCallout = false }
        let firstCalloutObject = callouts.firstIndex { $0.dict != nil }
        let primaryCallout = explicitlyClearedCallout ? nil : firstCalloutObject.flatMap {
            callouts[$0].dict?["title"]?.str != nil ? $0 : nil
        }
        if let callout = item.callout {
            if let index = primaryCallout, var first = callouts[index].dict {
                if first["id"]?.str?.isEmpty != false {
                    first["id"] = .string(item.id.uuidString + "-callout")
                }
                first["title"] = .string(callout)
                first["titleUnedited"] = nil
                callouts[index] = .object(first)
            } else {
                let usedIDs = Set(callouts.compactMap { $0.dict?["id"]?.str })
                let base = item.id.uuidString + "-callout"
                var id = base
                var suffix = 1
                while usedIDs.contains(id) {
                    id = base + "-" + String(suffix)
                    suffix += 1
                }
                callouts.insert(.object(["id": .string(id), "title": .string(callout)]), at: 0)
            }
        } else if let index = primaryCallout {
            // Clearing the editable callout removes only that native record.
            // Additional imported callouts remain opaque, not collateral loss.
            callouts.remove(at: index)
        }
        if children["callout"]?.list != nil || !callouts.isEmpty {
            children["callout"] = archiveRawList(callouts)
        }

        let index = Dictionary(item.children.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        func range(_ ids: [UUID]) -> String? {
            let indices = ids.compactMap { index[$0] }.sorted()
            guard !indices.isEmpty, indices.count == ids.count, let a = indices.first, let b = indices.last, b - a + 1 == indices.count else { return nil }
            return "(\(a),\(b))"
        }

        let oldBoundaryValue = raw["boundaries"]
        let boundarySlots = imported["boundaries"] ?? archiveCompatibleSlots(
            oldBoundaryValue, ids: annotationPlan?.boundaryIDs ?? [])
        let canClearBoundaryStyle = imported["boundaries"] != nil || raw["aexus"] != nil
        var bounds: [ArchiveRecord] = []
        for b in annotationPlan?.boundariesByOwner[item.id] ?? [] {
            guard let span = range(b.topics) else { continue }
            var data = archiveOriginal(b.id, value: oldBoundaryValue, slots: boundarySlots)
                ?? annotationPlan?.origins.boundaries[b.id]?.record ?? [:]
            if data["id"]?.str?.isEmpty != false { data["id"] = .string(b.id.uuidString) }
            data["range"] = .string(span)
            data["title"] = .string(b.title)
            var style = data["style"]?.dict ?? [:]
            var properties = style["properties"]?.dict ?? [:]
            if let pattern = b.lineStyle.flatMap({ nativeBoundaryLineStyle(.string($0)) }) {
                let native = pattern == "dashed" ? "dash" : pattern == "dotted" ? "dot" : "solid"
                properties["line-pattern"] = .string(native)
                if nativeBoundaryLineStyle(properties["border-line-pattern"]) != nil {
                    properties["border-line-pattern"] = .string(native)
                }
            } else {
                // Clearing a modeled pattern must not resurrect it on reload;
                // unknown vendor values remain untouched.
                if nativeBoundaryLineStyle(properties["line-pattern"]) != nil { properties["line-pattern"] = nil }
                if nativeBoundaryLineStyle(properties["border-line-pattern"]) != nil { properties["border-line-pattern"] = nil }
            }
            if let shape = Boundary.canonicalShape(b.shape) {
                let native = shape == "rounded" ? "roundedRect" : (shape == "rectangle" ? "rect" : shape)
                properties["shape-class"] = .string("org.xmind.boundaryShape.\(native)")
            } else if canClearBoundaryStyle, nativeBoundaryShape(properties["shape-class"]) != nil {
                properties["shape-class"] = nil
            }
            if let fill = b.fillColor, !fill.isEmpty {
                properties["svg:fill"] = .string(fill)
            } else if canClearBoundaryStyle, properties["svg:fill"]?.str != nil {
                properties["svg:fill"] = nil
            }
            if let border = b.borderColor, !border.isEmpty {
                properties["line-color"] = .string(border)
                if properties["border-line-color"]?.str != nil {
                    properties["border-line-color"] = .string(border)
                }
            } else if canClearBoundaryStyle {
                if properties["line-color"]?.str != nil { properties["line-color"] = nil }
                if properties["border-line-color"]?.str != nil { properties["border-line-color"] = nil }
            }
            if let width = b.borderWidth {
                if nativeBorderWidth(properties["line-width"]) != width {
                    properties["line-width"] = .string("\(width)pt")
                }
                if nativeBorderWidth(properties["border-line-width"]) != nil,
                   nativeBorderWidth(properties["border-line-width"]) != width {
                    properties["border-line-width"] = .string("\(width)pt")
                }
            } else if canClearBoundaryStyle {
                if nativeBorderWidth(properties["line-width"]) != nil { properties["line-width"] = nil }
                if nativeBorderWidth(properties["border-line-width"]) != nil { properties["border-line-width"] = nil }
            }
            if !style.isEmpty || !properties.isEmpty {
                style["properties"] = properties.isEmpty ? nil : .object(properties)
                style["id"] = style["id"] ?? .string(b.id.uuidString + "-style")
                data["style"] = .object(style)
            }
            bounds.append((b.id, data))
            emittedBoundaryIDs.insert(b.id)
        }
        raw["boundaries"] = archiveMerge(oldBoundaryValue, slots: boundarySlots, updates: bounds)

        let oldSummaryValue = raw["summaries"]
        let oldSummaryChildren = children["summary"]?.list ?? []
        let baseSummarySlots = imported["summaries"] ?? archiveCompatibleSlots(
            oldSummaryValue, ids: annotationPlan?.summaryIDs ?? [])
        let summarySlots = baseSummarySlots.map { entry -> ArchiveImportSlot in
            guard entry.childSlot == nil, let values = oldSummaryValue?.list,
                  values.indices.contains(entry.slot),
                  let target = values[entry.slot].dict?["topicId"]?.str else { return entry }
            let childSlot = oldSummaryChildren.firstIndex { $0.dict?["id"]?.str == target }
            return ArchiveImportSlot(slot: entry.slot, id: entry.id, childSlot: childSlot)
        }
        let modeledChildSlots = Set(summarySlots.compactMap(\.childSlot))
        var summaryUpdates: [ArchiveRecord] = []
        var requestedChildren: [String: JSONObject] = [:]
        var requestedOrder: [String] = []
        let canClearSummaryStyle = imported["summaries"] != nil || raw["aexus"] != nil
        for s in annotationPlan?.summariesByOwner[item.id] ?? [] {
            guard let span = range(s.topics),
                  let child = annotationPlan?.summaryChildren[s.id],
                  let topicID = child["id"]?.str else { continue }
            var data = archiveOriginal(s.id, value: oldSummaryValue, slots: summarySlots)
                ?? annotationPlan?.origins.summaries[s.id]?.record ?? [:]
            if requestedChildren[topicID] == nil { requestedOrder.append(topicID) }
            requestedChildren[topicID] = child
            if data["id"]?.str?.isEmpty != false { data["id"] = .string(s.id.uuidString) }
            data["range"] = .string(span)
            data["topicId"] = .string(topicID)
            if data["title"] != nil { data["title"] = .string(s.title) }
            var sStyle = data["style"]?.dict ?? [:]
            var sProps = sStyle["properties"]?.dict ?? [:]
            if let brace = Summary.canonicalBraceShape(s.braceShape) {
                let native = brace == "angled" ? "angle" : brace
                sProps["shape-class"] = .string("org.xmind.summaryShape.\(native)")
            } else if canClearSummaryStyle, nativeSummaryShape(sProps["shape-class"]) != nil {
                sProps["shape-class"] = nil
            }
            if let color = s.lineColor, !color.isEmpty {
                sProps["line-color"] = .string(color)
            } else if canClearSummaryStyle, sProps["line-color"]?.str != nil {
                sProps["line-color"] = nil
            }
            if !sStyle.isEmpty || !sProps.isEmpty {
                sStyle["properties"] = sProps.isEmpty ? nil : .object(sProps)
                sStyle["id"] = sStyle["id"] ?? .string(s.id.uuidString + "-style")
                data["style"] = .object(sStyle)
            }
            summaryUpdates.append((s.id, data))
            emittedSummaryIDs.insert(s.id)
        }
        let summaryList = archiveMerge(oldSummaryValue, slots: summarySlots, updates: summaryUpdates)
        let referencedChildIDs = Set((summaryList?.list ?? []).compactMap { $0.dict?["topicId"]?.str })
        var summaryChildren: [JSONValue] = []
        for (slot, original) in oldSummaryChildren.enumerated() {
            if let id = original.dict?["id"]?.str,
               let updated = requestedChildren.removeValue(forKey: id) {
                summaryChildren.append(.object(updated))
            } else if !modeledChildSlots.contains(slot) ||
                original.dict?["id"]?.str.map({ referencedChildIDs.contains($0) }) == true {
                summaryChildren.append(original)
            }
        }
        // A moved or noncontiguous group no longer leaves a duplicate native
        // child in its old parent. Deferred rich payloads live at sheet scope.
        for id in requestedOrder {
            if let child = requestedChildren.removeValue(forKey: id) {
                summaryChildren.append(.object(child))
            }
        }
        raw["summaries"] = summaryList
        if children["summary"]?.list != nil || !summaryChildren.isEmpty {
            children["summary"] = archiveRawList(summaryChildren)
        }
        raw["children"] = children.isEmpty ? nil : .object(children)

        var app = raw["aexus"]?.dict ?? [:]
        if item.image == nil, raw["image"]?.dict?["src"]?.str == nil {
            app["imageIntrinsicSize"] = nil
        }
        app["skeleton"] = item.skeleton.map { .string($0.rawValue) } ?? (root ? .null : nil)
        app["style"] = item.style != defaultStyle ? value(item.style) : nil
        app["styleSchema"] = app["style"] == nil ? nil : .number(2)
        var baseline = app["nativeBaseline"]?.dict ?? [:]
        baseline["version"] = .number(1)
        baseline["topicProperties"] = .object(props.filter { ArchiveNativeBaseline.topicKeys.contains($0.key) })
        baseline["structureClass"] = raw["structureClass"] ?? .null
        baseline["notes"] = raw["notes"] == nil ? nil : .string(archiveNoteText(raw["notes"]))
        // Snapshot the native first callout, including a retained opaque tail
        // after an explicit clear. Subsequent external edits must outrank the
        // cached extension without reviving that unchanged tail on a no-op save.
        baseline["calloutTitle"] = objectList(children["callout"]).first?["title"] ?? .null
        app["nativeBaseline"] = .object(baseline)
        app["task"] = item.task.flatMap { value($0) }
        app["equation"] = item.equation.map(JSONValue.string)
        writeTaskExtension(item.task, into: &raw)
        writeMathJaxExtension(item.equation, into: &raw)
        app["sticker"] = item.sticker.map(JSONValue.string)
        app["calloutOffset"] = item.calloutOffset.map(JSONValue.point)
        app["calloutStyle"] = item.calloutStyle.flatMap { value($0) }
        app["imagePlacement"] = item.imagePlacement.map(JSONValue.string)
        app["attachmentName"] = item.attachmentName.map(JSONValue.string)
        app["attachmentResource"] = item.attachmentResource.map(JSONValue.string)
        // An explicit clear keeps an imported tail from becoming the next
        // editable callout on reload; later additions prepend a new primary.
        app["callout"] = item.callout.map(JSONValue.string) ?? (callouts.isEmpty ? nil : .null)
        raw["aexus"] = app.isEmpty ? nil : .object(app)
        return raw
    }

    mutating func sheet(_ input: Sheet) -> JSONObject {
        var sheet = input
        ArchiveClonePreparation.prepare(&sheet)
        annotationPlan = ArchiveAnnotationPlan(sheet: sheet)
        emittedBoundaryIDs.removeAll(keepingCapacity: true)
        emittedSummaryIDs.removeAll(keepingCapacity: true)
        var raw = sheet.extras
        let imported = ArchiveImportState.take(scope: "sheet", from: &raw) ?? [:]
        raw["id"] = .string(sheet.foreignID ?? sheet.id.uuidString)
        raw["class"] = raw["class"] ?? .string("sheet")
        raw["title"] = .string(sheet.title)
        if raw["sheetTitle"] != nil { raw["sheetTitle"] = .string(sheet.title) }
        raw["rootTopic"] = .object(topic(sheet.root, sheet: sheet, root: true))
        let ids = Dictionary(sheet.allTopics.map { ($0.id, $0.foreignID ?? $0.id.uuidString) }, uniquingKeysWith: { first, _ in first })
        let oldRelationshipValue = raw["relationships"]
        let relationshipSlots = imported["relationships"] ?? archiveCompatibleSlots(
            oldRelationshipValue, ids: Set(sheet.relationships.map(\.id)))
        var relationships: [ArchiveRecord] = []
        for r in sheet.relationships {
            guard let source = ids[r.source], let target = ids[r.target] else { continue }
            var data = archiveOriginal(r.id, value: oldRelationshipValue, slots: relationshipSlots) ?? [:]
            if data["id"]?.str?.isEmpty != false { data["id"] = .string(r.id.uuidString) }
            data["end1Id"] = .string(source); data["end2Id"] = .string(target)
            data["title"] = .string(r.title)
            var controls = data["controlPoints"]?.dict ?? [:]
            // mind-map legacy relationships can carry polar angle/amount controls.
            // Preserve unmodeled values rather than silently discarding them.
            controls["0"] = archiveCoordinate(r.control1, preserving: controls["0"])
            controls["1"] = archiveCoordinate(r.control2, preserving: controls["1"])
            data["controlPoints"] = controls.isEmpty ? nil : .object(controls)
            // Clear duplicate legacy Cartesian values too, keeping their unknown
            // fields while preventing the reader fallback from reviving a point.
            if data["control1"]?.point != nil {
                data["control1"] = archiveCoordinate(r.control1, preserving: data["control1"])
            }
            if data["control2"]?.point != nil {
                data["control2"] = archiveCoordinate(r.control2, preserving: data["control2"])
            }
            let canClearRelStyle = imported["relationships"] != nil || raw["aexus"] != nil || data["aexus"] != nil
            var rStyle = data["style"]?.dict ?? [:]
            var rProps = rStyle["properties"]?.dict ?? [:]
            if let lineStyle = r.lineStyle, !lineStyle.isEmpty {
                let native = lineStyle == "dashed" ? "dash" : lineStyle == "dotted" ? "dot" : lineStyle
                rProps["line-pattern"] = .string(native)
            } else if canClearRelStyle, nativeBoundaryLineStyle(rProps["line-pattern"]) != nil {
                rProps["line-pattern"] = nil
            }
            if let lineShape = r.lineShape, !lineShape.isEmpty {
                let native = lineShape == "curve" ? "curved" : lineShape == "elbow" ? "angled" : lineShape
                rProps["shape-class"] = .string("org.xmind.relationshipShape.\(native)")
            } else if canClearRelStyle, nativeRelationshipShape(rProps["shape-class"]) != nil {
                rProps["shape-class"] = nil
            }
            if let lineWidth = r.lineWidth {
                if nativeBorderWidth(rProps["line-width"]) != lineWidth {
                    rProps["line-width"] = .string("\(lineWidth)pt")
                }
            } else if canClearRelStyle, nativeBorderWidth(rProps["line-width"]) != nil {
                rProps["line-width"] = nil
            }
            if let lineColor = r.lineColor, !lineColor.isEmpty {
                rProps["line-color"] = .string(lineColor)
            } else if canClearRelStyle, rProps["line-color"]?.str != nil {
                rProps["line-color"] = nil
            }
            if let startArrow = r.startArrow, !startArrow.isEmpty {
                rProps["arrow-begin-class"] = .string("org.xmind.arrowShape.\(startArrow)")
            } else if canClearRelStyle, nativeArrowStyle(rProps["arrow-begin-class"]) != nil {
                rProps["arrow-begin-class"] = nil
            }
            if let endArrow = r.endArrow, !endArrow.isEmpty {
                rProps["arrow-end-class"] = .string("org.xmind.arrowShape.\(endArrow)")
            } else if canClearRelStyle, nativeArrowStyle(rProps["arrow-end-class"]) != nil {
                rProps["arrow-end-class"] = nil
            }
            if !rStyle.isEmpty || !rProps.isEmpty {
                rStyle["properties"] = rProps.isEmpty ? nil : .object(rProps)
                rStyle["id"] = rStyle["id"] ?? .string(r.id.uuidString + "-style")
                data["style"] = .object(rStyle)
            }
            var rApp = data["aexus"]?.dict ?? [:]
            rApp["lineStyle"] = r.lineStyle.map(JSONValue.string)
            rApp["lineShape"] = r.lineShape.map(JSONValue.string)
            rApp["lineWidth"] = r.lineWidth.map(JSONValue.number)
            rApp["lineColor"] = r.lineColor.map(JSONValue.string)
            rApp["startArrow"] = r.startArrow.map(JSONValue.string)
            rApp["endArrow"] = r.endArrow.map(JSONValue.string)
            data["aexus"] = rApp.isEmpty ? nil : .object(rApp)
            relationships.append((r.id, data))
        }
        raw["relationships"] = archiveMerge(oldRelationshipValue, slots: relationshipSlots, updates: relationships)
        var style = raw["style"]?.dict ?? [:], props = style["properties"]?.dict ?? [:]
        if let background = sheet.options.background { props["svg:fill"] = .string(background) }
        else if props["svg:fill"]?.str != nil { props["svg:fill"] = nil }
        if !props.isEmpty || !style.isEmpty { style["properties"] = .object(props); raw["style"] = .object(style) }
        if sheet.allowOverlap { raw["topicOverlapping"] = .string("overlap") }
        else if raw["topicOverlapping"]?.str == "overlap" { raw["topicOverlapping"] = nil }

        var app = raw["aexus"]?.dict ?? [:]
        app["skeleton"] = .string(sheet.skeleton.rawValue)
        app["theme"] = .string(sheet.theme)
        app["options"] = value(sheet.options)
        app["numberingStyle"] = sheet.numberingStyle.map(JSONValue.string)
        app["globalFont"] = sheet.globalFont.map(JSONValue.string)
        app["allowOverlap"] = sheet.allowOverlap ? .bool(true) : nil
        app["showLegend"] = sheet.showLegend ? .bool(true) : nil
        app["taperedDefault"] = sheet.taperedDefault ? nil : .bool(false)
        // Arbitrary non-sibling selections cannot be represented by mind-map ranges.
        // Keep the entire editable group model as a namespaced extension.
        let canonicalBoundaries = sheet.boundaries.map { b -> Boundary in
            var copy = b
            copy.shape = Boundary.canonicalShape(b.shape)
            return copy
        }
        let canonicalSummaries = sheet.summaries.map { s -> Summary in
            var copy = s
            copy.braceShape = Summary.canonicalBraceShape(s.braceShape)
            return copy
        }
        app["boundaries"] = canonicalBoundaries.isEmpty ? nil : value(canonicalBoundaries)
        app["summaries"] = canonicalSummaries.isEmpty ? nil : value(canonicalSummaries)
        ArchiveAnnotationPersistence.write(annotationPlan?.deferred ?? ArchiveAnnotationOrigins(), in: &app)
        var baseline = app["nativeBaseline"]?.dict ?? [:]
        baseline["version"] = .number(1)
        baseline["sheetProperties"] = .object(props.filter { $0.key == "svg:fill" })
        baseline["emittedBoundaryIDs"] = .array(emittedBoundaryIDs.map(\.uuidString).sorted().map(JSONValue.string))
        baseline["emittedSummaryIDs"] = .array(emittedSummaryIDs.map(\.uuidString).sorted().map(JSONValue.string))
        app["nativeBaseline"] = .object(baseline)
        raw["aexus"] = .object(app)
        return raw
    }
}
