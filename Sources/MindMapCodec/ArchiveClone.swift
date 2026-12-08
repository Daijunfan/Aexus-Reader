import Foundation
import MindMapCore

/// Core supplies identity provenance without knowing the native archive schema.
/// Prepare only a save-time copy; the source document and its opaque fields are
/// never mutated. Only known native definitions and references are remapped.
enum ArchiveClonePreparation {
    private static let provenanceKey = "__aexusCloneProvenance"

    static func prepare(_ sheet: inout Sheet) {
        guard let provenance = sheet.extras[provenanceKey]?.dict,
              provenance["version"]?.num == 1,
              let topicValues = provenance["topics"]?.dict,
              let annotationValues = provenance["annotations"]?.dict else { return }

        var topicIDs: [String: String] = [:]
        for (source, value) in topicValues {
            guard let text = value.str, let destination = UUID(uuidString: text) else { return }
            topicIDs[source] = destination.uuidString
        }
        // The bridge is new -> original; native import slots need original -> new.
        var annotationIDs: [UUID: UUID] = [:]
        for destinationText in annotationValues.keys.sorted() {
            guard let destination = UUID(uuidString: destinationText),
                  let sourceText = annotationValues[destinationText]?.str,
                  let source = UUID(uuidString: sourceText) else { return }
            if let existing = annotationIDs[source], existing != destination { return }
            annotationIDs[source] = destination
        }
        sheet.extras[provenanceKey] = provenance["original"]
        var context = Context(sheetID: sheet.id, topicIDs: topicIDs, annotationIDs: annotationIDs)
        // Collect definitions before rewriting forward links or shared summaries.
        context.collectChildren(in: sheet.extras, scope: "sheet")
        if let origins = ArchiveImportState.annotationOrigins(in: sheet.extras) {
            context.collect(origins)
        }
        if let origins = ArchiveAnnotationPersistence.read(in: sheet.extras["aexus"]?.dict ?? [:]) {
            context.collect(origins)
        }
        context.collect(sheet.root)
        for topic in sheet.floating { context.collect(topic) }
        sheet.root = context.rewrite(sheet.root)
        sheet.floating = sheet.floating.map { context.rewrite($0) }
        sheet.extras = context.rewriteExtras(sheet.extras, scope: "sheet")
    }

    static func splitNativeTopic(_ original: JSONObject, to rootID: String, in sheetID: UUID) -> JSONObject {
        let namespace = archiveID("summary-split:\(sheetID.uuidString):\(rootID)")
        var context = Context(sheetID: namespace, topicIDs: [:], annotationIDs: [:])
        return context.reidentifiedNativeTopic(original, to: rootID)
    }

    private struct Context {
        private static let childKeys = ["attached", "detached", "summary", "callout"]
        let sheetID: UUID
        var topicIDs: [String: String]
        let annotationIDs: [UUID: UUID]
        var styleIDs: [String: String] = [:]

        private func stableID(_ role: String, _ source: String) -> UUID {
            archiveID("clone:\(sheetID.uuidString):\(role):\(source)")
        }

        private func copiedAnnotationID(_ source: UUID, key: String) -> UUID {
            annotationIDs[source] ?? stableID(key, source.uuidString)
        }

        mutating func collect(_ topic: Topic) {
            collectChildren(in: topic.extras)
            for child in topic.children { collect(child) }
        }

        mutating func collect(_ origins: ArchiveAnnotationOrigins) {
            for origin in Array(origins.boundaries.values) + Array(origins.summaries.values) {
                collectStyle(in: origin.record)
                if let child = origin.child {
                    if let source = child["id"]?.str, !source.isEmpty, topicIDs[source] == nil {
                        topicIDs[source] = stableID("topic", source).uuidString
                    }
                    collectChildren(in: child)
                }
            }
        }

        mutating func reidentifiedNativeTopic(_ original: JSONObject, to rootID: String) -> JSONObject {
            if let source = original["id"]?.str, !source.isEmpty { topicIDs[source] = rootID }
            collectChildren(in: original)
            var result = rewriteNativeTopic(original)
            result["id"] = .string(rootID)
            return result
        }

        private func rewrittenOrigins(_ origins: ArchiveAnnotationOrigins) -> ArchiveAnnotationOrigins {
            func rewrite(_ original: ArchiveAnnotationOrigin, id: UUID, kind: String) -> ArchiveAnnotationOrigin {
                var result = original
                result.owner = topicIDs[original.owner.uuidString].flatMap(UUID.init(uuidString:))
                    ?? stableID("annotation-owner", original.owner.uuidString)
                result.record["id"] = .string(id.uuidString)
                if kind == "summaries", let source = result.record["topicId"]?.str,
                   let destination = topicIDs[source] {
                    result.record["topicId"] = .string(destination)
                }
                rewriteStyle(in: &result.record)
                result.child = original.child.map(rewriteNativeTopic)
                return result
            }
            var result = origins
            result.boundaries.removeAll(keepingCapacity: true)
            result.summaries.removeAll(keepingCapacity: true)
            for (source, origin) in origins.boundaries {
                if let destination = annotationIDs[source] {
                    result.boundaries[destination] = rewrite(origin, id: destination, kind: "boundaries")
                }
            }
            for (source, origin) in origins.summaries {
                if let destination = annotationIDs[source] {
                    result.summaries[destination] = rewrite(origin, id: destination, kind: "summaries")
                }
            }
            return result
        }

        mutating func collectStyle(in raw: JSONObject) {
            guard let style = raw["style"]?.dict, style["properties"]?.dict != nil,
                  let source = style["id"]?.str, !source.isEmpty else { return }
            styleIDs[source] = styleIDs[source] ?? stableID("style", source).uuidString
        }

        mutating func collectChildren(in raw: JSONObject, scope: String = "topic") {
            collectStyle(in: raw)
            let annotationKeys = scope == "sheet" ? ["relationships"] : ["boundaries", "summaries"]
            for key in annotationKeys {
                for value in raw[key]?.list ?? [] {
                    if let record = value.dict { collectStyle(in: record) }
                }
            }
            guard let children = raw["children"]?.dict else { return }
            for key in Self.childKeys {
                for value in children[key]?.list ?? [] {
                    guard let child = value.dict else { continue }
                    if let source = child["id"]?.str, !source.isEmpty, topicIDs[source] == nil {
                        topicIDs[source] = stableID("topic", source).uuidString
                    }
                    collectChildren(in: child)
                }
            }
        }

        func rewrite(_ topic: Topic) -> Topic {
            var copy = topic
            copy.extras = rewriteExtras(topic.extras, scope: "topic")
            copy.children = topic.children.map { rewrite($0) }
            // Core already remaps modeled links when copying. Later user edits,
            // including explicit links back to the source sheet, are authoritative.
            return copy
        }

        func rewriteExtras(_ extras: JSONObject, scope: String) -> JSONObject {
            var raw = extras
            let origins = scope == "sheet" ? ArchiveImportState.annotationOrigins(in: extras) : nil
            let previousState = ArchiveImportState.take(scope: scope, from: &raw)
            var groups = previousState ?? [:]
            let keys = scope == "sheet" ? ["relationships"] : ["boundaries", "summaries"]
            rewriteStyle(in: &raw)
            rewriteChildren(in: &raw)
            var needsState = previousState != nil || origins != nil
            let originalAnnotationIDs = Set(annotationIDs.keys)
            for key in keys {
                let original = raw[key]
                let sourceSlots = groups[key] ?? archiveCompatibleSlots(original, ids: originalAnnotationIDs)
                let copiedSlots = sourceSlots.map { slot in
                    ArchiveImportSlot(slot: slot.slot, id: copiedAnnotationID(slot.id, key: key),
                                      childSlot: slot.childSlot)
                }
                // Retain slots for already-deleted annotations too. Their new
                // IDs are absent from the model, so the normal merge deletes them.
                raw[key] = rewriteAnnotations(original, key: key, slots: copiedSlots)
                groups[key] = copiedSlots
                needsState = needsState || original != nil
            }
            if scope == "sheet", var app = raw["aexus"]?.dict,
               let stored = ArchiveAnnotationPersistence.read(in: app) {
                ArchiveAnnotationPersistence.write(rewrittenOrigins(stored), in: &app)
                raw["aexus"] = .object(app)
            }
            if needsState {
                ArchiveImportState.install(groups, scope: scope, in: &raw,
                                           annotationOrigins: origins.map(rewrittenOrigins))
            }
            return raw
        }

        private func rewriteNativeTopic(_ input: JSONObject) -> JSONObject {
            var raw = input
            if let source = raw["id"]?.str, let destination = topicIDs[source] {
                raw["id"] = .string(destination)
            }
            if let link = raw["href"]?.str { raw["href"] = .string(rewriteLink(link)) }
            rewriteStyle(in: &raw)
            // These opaque children were never wrapped by XmindJSONReader.
            // Their private-looking vendor fields must remain opaque.
            raw["boundaries"] = rewriteAnnotations(raw["boundaries"], key: "boundaries", slots: [])
            raw["summaries"] = rewriteAnnotations(raw["summaries"], key: "summaries", slots: [])
            rewriteChildren(in: &raw)
            return raw
        }

        private func rewriteChildren(in raw: inout JSONObject) {
            guard var children = raw["children"]?.dict else { return }
            for key in Self.childKeys {
                guard let values = children[key]?.list else { continue }
                children[key] = .array(values.map { value -> JSONValue in
                    guard let topic = value.dict else { return value }
                    return .object(rewriteNativeTopic(topic))
                })
            }
            raw["children"] = .object(children)
        }

        private func rewriteAnnotations(_ value: JSONValue?, key: String,
                                        slots: [ArchiveImportSlot]) -> JSONValue? {
            guard let values = value?.list else { return value }
            let forcedIDs = Dictionary(slots.map { ($0.slot, $0.id) },
                                       uniquingKeysWith: { first, _ in first })
            let referenceKeys: [String]
            switch key {
            case "relationships": referenceKeys = ["end1Id", "end2Id"]
            case "summaries": referenceKeys = ["topicId"]
            default: referenceKeys = []
            }
            return .array(values.enumerated().map { index, value in
                guard var record = value.dict else { return value }
                if let destination = forcedIDs[index] {
                    record["id"] = .string(destination.uuidString)
                } else if let source = record["id"]?.str, !source.isEmpty {
                    record["id"] = .string(stableID(key, source).uuidString)
                }
                for referenceKey in referenceKeys {
                    if let source = record[referenceKey]?.str, let destination = topicIDs[source] {
                        record[referenceKey] = .string(destination)
                    }
                }
                rewriteStyle(in: &record)
                return .object(record)
            })
        }

        private func rewriteStyle(in raw: inout JSONObject) {
            guard var style = raw["style"]?.dict, let source = style["id"]?.str,
                  let destination = styleIDs[source] else { return }
            // Inline definitions and all copy-local references share one new
            // identity. References to definitions outside the copy stay intact.
            style["id"] = .string(destination)
            raw["style"] = .object(style)
        }

        private func rewriteLink(_ link: String) -> String {
            // Normalize only the lookup syntax. Imported IDs remain case-sensitive,
            // and external or unmapped links keep their exact original spelling.
            let normalized = link.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.prefix(7).lowercased() == "xmind:#" else { return link }
            let encoded = String(normalized.dropFirst(7))
            let source = encoded.removingPercentEncoding ?? encoded
            // Canonical UUID identity has the same precedence as modeled links.
            // Non-UUID foreign identifiers remain case-sensitive.
            let destination = UUID(uuidString: source).flatMap { topicIDs[$0.uuidString] }
                ?? topicIDs[source]
            guard let destination else { return link }
            return "xmind:#" + destination
        }
    }
}
