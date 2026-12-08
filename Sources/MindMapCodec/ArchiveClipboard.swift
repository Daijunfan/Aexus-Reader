import Foundation
import MindMapCore

/// The archive boundary for a clipboard selection. A capsule uses one synthetic
/// root whose children are the selected forest; its sheet metadata contains only
/// native payloads belonging to completely selected modeled annotations.
public enum ArchiveClipboard {
    /// Capture current native payloads before their original parent is omitted.
    /// The source is a value copy: pending clone provenance is materialized only
    /// in that copy, so an unsaved duplicated or pasted selection is safe to copy.
    public static func capture(topics: [Topic], from source: Sheet) -> Sheet {
        let source = prepared(source)
        let selected = Set(topics.map(\.id))
        var forest: [Topic] = []
        var pending = Array(([source.root] + source.floating).reversed())
        while let topic = pending.popLast() {
            if selected.contains(topic.id) { forest.append(topic) }
            else { pending.append(contentsOf: topic.children.reversed()) }
        }
        var included: Set<UUID> = []
        pending = forest
        while let topic = pending.popLast() {
            guard included.insert(topic.id).inserted else { continue }
            pending.append(contentsOf: topic.children)
        }

        var result = Sheet(title: "Clipboard", root: Topic(title: "Selection", children: forest))
        result.relationships = source.relationships.filter {
            included.contains($0.source) && included.contains($0.target)
        }
        result.boundaries = source.boundaries.filter {
            !$0.topics.isEmpty && $0.topics.allSatisfy { included.contains($0) }
        }
        result.summaries = source.summaries.filter {
            !$0.topics.isEmpty && $0.topics.allSatisfy { included.contains($0) }
        }

        let current = effectiveOrigins(in: source)
        var origins = ArchiveAnnotationOrigins()
        let boundaryIDs = Set(result.boundaries.map(\.id))
        let summaryIDs = Set(result.summaries.map(\.id))
        origins.boundaries = current.boundaries.filter { boundaryIDs.contains($0.key) }
        origins.summaries = current.summaries.filter { summaryIDs.contains($0.key) }

        let originals = relationshipRecords(in: source)
        var records: [JSONValue] = []
        var slots: [ArchiveImportSlot] = []
        for relationship in result.relationships {
            guard let record = originals[relationship.id] else { continue }
            slots.append(ArchiveImportSlot(slot: records.count, id: relationship.id))
            records.append(.object(record))
        }
        if !records.isEmpty { result.extras["relationships"] = .array(records) }
        if !records.isEmpty || !origins.isEmpty {
            ArchiveImportState.install(["relationships": slots], scope: "sheet", in: &result.extras,
                                       annotationOrigins: origins.isEmpty ? nil : origins)
        }
        return result
    }

    /// Give each paste its own model/native identities, consuming the clone
    /// bridge inside this isolated capsule before it reaches another sheet.
    /// Repeated pastes therefore never merge incompatible original-to-copy maps.
    public static func materialize(_ capsule: Sheet) -> Sheet {
        prepared(capsule.duplicated())
    }

    /// Merge native metadata only. Call this BEFORE inserting the capsule's
    /// topics and modeled annotations, inside the SAME workbook transaction.
    ///
    /// Existing destination clone provenance must be consumed while it still
    /// describes only the destination graph. Otherwise a later save could apply
    /// that old bridge to newly pasted annotations and lose their native payload.
    public static func mergeNativePayload(from capsule: Sheet, into destination: inout Sheet) {
        destination = prepared(destination)
        let incomingOrigins = effectiveOrigins(in: capsule)
        let incomingRelationships = relationshipRecords(in: capsule)
        guard !incomingOrigins.isEmpty || !incomingRelationships.isEmpty else { return }

        var origins = effectiveOrigins(in: destination)
        origins.merge(incomingOrigins)
        var raw = destination.extras
        var groups = ArchiveImportState.take(scope: "sheet", from: &raw) ?? [:]
        let originalRelationships = raw["relationships"]
        var records = originalRelationships?.list ?? []
        var slots = groups["relationships"] ?? archiveCompatibleSlots(
            originalRelationships, ids: Set(destination.relationships.map(\.id))
        )
        for relationship in capsule.relationships {
            guard let record = incomingRelationships[relationship.id] else { continue }
            slots.append(ArchiveImportSlot(slot: records.count, id: relationship.id))
            records.append(.object(record))
        }
        if records.count != (originalRelationships?.list?.count ?? 0) {
            raw["relationships"] = .array(records)
        }
        groups["relationships"] = slots
        // A same-name vendor field is never promoted to a live clone bridge.
        let nativeProvenance = raw.removeValue(forKey: "__aexusCloneProvenance")
        ArchiveImportState.install(groups, scope: "sheet", in: &raw,
                                   nativeCloneProvenance: nativeProvenance,
                                   annotationOrigins: origins.isEmpty ? nil : origins)
        destination.extras = raw
    }

    /// Use the same precedence as native save: current records override captured
    /// import state, which overrides an older deferred on-disk payload.
    private static func effectiveOrigins(in sheet: Sheet) -> ArchiveAnnotationOrigins {
        var origins = ArchiveAnnotationPersistence.read(in: sheet.extras["aexus"]?.dict ?? [:])
            ?? ArchiveAnnotationOrigins()
        if let imported = ArchiveImportState.annotationOrigins(in: sheet.extras) {
            origins.merge(imported)
        }
        origins.merge(ArchiveAnnotationOrigins.capture(in: sheet))
        origins.refreshChildren(in: sheet)
        origins.retain(in: sheet)
        return origins
    }

    private static func relationshipRecords(in sheet: Sheet) -> [UUID: JSONObject] {
        var raw = sheet.extras
        let imported = ArchiveImportState.take(scope: "sheet", from: &raw)
        let records = raw["relationships"]?.list ?? []
        var result: [UUID: JSONObject] = [:]
        // Older workbooks can lack import slots. Index each stable native ID once
        // rather than scanning all raw relationships for every copied record.
        for value in records {
            guard let record = value.dict, let external = record["id"]?.str, !external.isEmpty else { continue }
            let id = archiveID(external)
            if result[id] == nil { result[id] = record }
        }
        var indexed: Set<UUID> = []
        for slot in imported?["relationships"] ?? [] {
            guard records.indices.contains(slot.slot), let record = records[slot.slot].dict,
                  indexed.insert(slot.id).inserted else { continue }
            result[slot.id] = record
        }
        let selected = Set(sheet.relationships.map(\.id))
        return result.filter { selected.contains($0.key) }
    }

    /// Unlike the save-time copy, a prepared clipboard/destination sheet remains
    /// in memory. Re-quarantine any restored vendor field before another paste or
    /// save can mistake its versioned-looking contents for live clone provenance.
    private static func prepared(_ source: Sheet) -> Sheet {
        var result = source
        ArchiveClonePreparation.prepare(&result)
        guard result.extras["__aexusCloneProvenance"] != nil else { return result }
        var raw = result.extras
        let origins = ArchiveImportState.annotationOrigins(in: raw)
        let groups = ArchiveImportState.take(scope: "sheet", from: &raw) ?? [:]
        let nativeProvenance = raw.removeValue(forKey: "__aexusCloneProvenance")
        ArchiveImportState.install(groups, scope: "sheet", in: &raw,
                                   nativeCloneProvenance: nativeProvenance,
                                   annotationOrigins: origins)
        result.extras = raw
        return result
    }
}
