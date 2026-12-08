import Foundation
import MindMapCore

/// Import-only bookkeeping distinguishes unsupported records from modeled
/// records later removed by the user. Slots also identify records without IDs.
struct ArchiveImportSlot {
    let slot: Int
    let id: UUID
    let childSlot: Int?

    init(slot: Int, id: UUID, childSlot: Int? = nil) {
        self.slot = slot
        self.id = id
        self.childSlot = childSlot
    }

    init?(_ value: JSONValue) {
        guard let raw = value.dict,
              let number = raw["slot"]?.num, let slot = Int(exactly: number), slot >= 0,
              let text = raw["id"]?.str, let id = UUID(uuidString: text) else { return nil }
        if let child = raw["childSlot"] {
            guard let number = child.num, let index = Int(exactly: number), index >= 0 else { return nil }
            childSlot = index
        } else {
            childSlot = nil
        }
        self.slot = slot
        self.id = id
    }

    var json: JSONValue {
        var raw: JSONObject = ["slot": .number(Double(slot)), "id": .string(id.uuidString)]
        if let childSlot { raw["childSlot"] = .number(Double(childSlot)) }
        return .object(raw)
    }
}

enum ArchiveImportState {
    static let key = "__aexusArchiveImport"

    static func install(_ groups: [String: [ArchiveImportSlot]], scope: String, in extras: inout JSONObject,
                        nativeCloneProvenance: JSONValue? = nil,
                        annotationOrigins: ArchiveAnnotationOrigins? = nil) {
        var raw: JSONObject = [
            "version": .number(1),
            "scope": .string(scope),
            "groups": .object(groups.mapValues { .array($0.map(\.json)) })
        ]
        // Preserve a vendor field with the same name, including explicit null.
        raw["original"] = extras[key]
        raw["nativeCloneProvenance"] = nativeCloneProvenance
        raw["annotationOrigins"] = annotationOrigins?.json
        extras[key] = .object(raw)
    }

    static func annotationOrigins(in extras: JSONObject) -> ArchiveAnnotationOrigins? {
        guard let raw = extras[key]?.dict, raw["version"]?.num == 1,
              raw["scope"]?.str == "sheet", raw["groups"]?.dict != nil else { return nil }
        return ArchiveAnnotationOrigins(raw["annotationOrigins"])
    }

    static func take(scope: String, from extras: inout JSONObject) -> [String: [ArchiveImportSlot]]? {
        guard let raw = extras[key]?.dict, raw["version"]?.num == 1,
              raw["scope"]?.str == scope, let values = raw["groups"]?.dict else { return nil }
        var result: [String: [ArchiveImportSlot]] = [:]
        for (name, value) in values {
            guard let array = value.list else { return nil }
            let slots = array.compactMap(ArchiveImportSlot.init)
            guard slots.count == array.count, Set(slots.map(\.slot)).count == slots.count else { return nil }
            result[name] = slots
        }
        // This state is never emitted into content.json. Restore exactly one
        // displaced original value, even when it resembles our own state.
        extras[key] = raw["original"]
        if let original = raw["nativeCloneProvenance"], extras["__aexusCloneProvenance"] == nil {
            extras["__aexusCloneProvenance"] = original
        }
        return result
    }
}

/// Keep an annotation's native payload independent of its current parent. This
/// is captured while importing, before an edit can remove that parent entirely.
struct ArchiveAnnotationOrigin {
    var owner: UUID
    var record: JSONObject
    var child: JSONObject?
    private var retained: JSONObject = [:]

    init(owner: UUID, record: JSONObject, child: JSONObject? = nil) {
        self.owner = owner
        self.record = record
        self.child = child
    }

    init?(_ value: JSONValue) {
        guard var raw = value.dict, let ownerText = raw["owner"]?.str,
              let owner = UUID(uuidString: ownerText),
              let record = raw["record"]?.dict else { return nil }
        if let value = raw["child"], value.dict == nil { return nil }
        self.owner = owner
        self.record = record
        child = raw["child"]?.dict
        for key in ["owner", "record", "child"] { raw[key] = nil }
        retained = raw
    }

    var json: JSONValue {
        var raw = retained
        raw["owner"] = .string(owner.uuidString)
        raw["record"] = .object(record)
        raw["child"] = child.map(JSONValue.object)
        return .object(raw)
    }
}

struct ArchiveAnnotationOrigins {
    var boundaries: [UUID: ArchiveAnnotationOrigin] = [:]
    var summaries: [UUID: ArchiveAnnotationOrigin] = [:]
    private var retained: JSONObject = [:]

    init() {}

    init?(_ value: JSONValue?) {
        guard var raw = value?.dict, let boundaryValues = raw["boundaries"]?.dict,
              let summaryValues = raw["summaries"]?.dict else { return nil }
        for (key, value) in boundaryValues {
            guard let id = UUID(uuidString: key), let origin = ArchiveAnnotationOrigin(value) else { return nil }
            boundaries[id] = origin
        }
        for (key, value) in summaryValues {
            guard let id = UUID(uuidString: key), let origin = ArchiveAnnotationOrigin(value) else { return nil }
            summaries[id] = origin
        }
        raw["boundaries"] = nil
        raw["summaries"] = nil
        retained = raw
    }

    var isEmpty: Bool { boundaries.isEmpty && summaries.isEmpty && retained.isEmpty }

    var json: JSONValue {
        var raw = retained
        raw["boundaries"] = .object(Dictionary(uniqueKeysWithValues: boundaries.map { ($0.key.uuidString, $0.value.json) }))
        raw["summaries"] = .object(Dictionary(uniqueKeysWithValues: summaries.map { ($0.key.uuidString, $0.value.json) }))
        return .object(raw)
    }

    mutating func merge(_ newer: ArchiveAnnotationOrigins) {
        boundaries.merge(newer.boundaries, uniquingKeysWith: { _, fresh in fresh })
        summaries.merge(newer.summaries, uniquingKeysWith: { _, fresh in fresh })
        retained.merge(newer.retained, uniquingKeysWith: { _, fresh in fresh })
    }

    mutating func retain(in sheet: Sheet) {
        let boundaryIDs = Set(sheet.boundaries.map(\.id))
        let summaryIDs = Set(sheet.summaries.map(\.id))
        boundaries = boundaries.filter { boundaryIDs.contains($0.key) }
        summaries = summaries.filter { summaryIDs.contains($0.key) }
    }

    /// A deferred group can still share its child with a native sibling group.
    /// Refresh that shared payload before persisting again, so external edits to
    /// the native child are not hidden by a stale annotation-specific snapshot.
    mutating func refreshChildren(in sheet: Sheet) {
        // Retain every definition: repeated IDs under one owner are ambiguous too.
        var current: [String: [(owner: UUID, child: JSONObject)]] = [:]
        var referencedChildren: [UUID: Set<String>] = [:]
        for topic in sheet.allTopics {
            var raw = topic.extras
            let imported = ArchiveImportState.take(scope: "topic", from: &raw)
            let records = raw["summaries"]?.list ?? []
            // Import slots prove which raw records were valid native peers. They
            // remain available for a final refresh even after an in-memory delete.
            let slots = imported?["summaries"]?.map(\.slot) ?? Array(records.indices)
            for slot in slots where records.indices.contains(slot) {
                if let id = records[slot].dict?["topicId"]?.str, !id.isEmpty {
                    referencedChildren[topic.id, default: []].insert(id)
                }
            }
            for child in objectList(raw["children"]?.dict?["summary"]) {
                guard let id = child["id"]?.str, !id.isEmpty else { continue }
                current[id, default: []].append((owner: topic.id, child: child))
            }
        }
        summaries = summaries.mapValues { origin in
            guard let id = origin.child?["id"]?.str ?? origin.record["topicId"]?.str,
                  let matches = current[id] else { return origin }
            let owned = matches.filter { $0.owner == origin.owner }
            let selected: (owner: UUID, child: JSONObject)
            if owned.count == 1 {
                selected = owned[0]
            } else if owned.isEmpty, matches.count == 1 {
                // An external editor may move the surviving native peer. Follow
                // only one unambiguous definition with consistent stored references.
                if let reference = origin.record["topicId"]?.str, reference != id { return origin }
                // A formerly duplicated child can become a unique opaque orphan
                // after saving. Its ID alone must not establish moved provenance.
                guard referencedChildren[matches[0].owner]?.contains(id) == true else { return origin }
                selected = matches[0]
            } else {
                return origin
            }
            var result = origin
            // The payload and its source owner travel together so later saves
            // and clones group this child with its actual surviving native peer.
            result.owner = selected.owner
            result.child = selected.child
            return result
        }
    }

    /// Current native records outrank a stored snapshot, including edits made by
    /// another application. Slots also preserve records imported without IDs.
    static func capture(in sheet: Sheet) -> ArchiveAnnotationOrigins {
        var result = ArchiveAnnotationOrigins()
        let boundaryIDs = Set(sheet.boundaries.map(\.id))
        let summaryIDs = Set(sheet.summaries.map(\.id))
        for topic in sheet.allTopics {
            var raw = topic.extras
            let imported = ArchiveImportState.take(scope: "topic", from: &raw) ?? [:]
            let boundaryValues = raw["boundaries"]?.list ?? []
            let boundarySlots = imported["boundaries"]
                ?? archiveCompatibleSlots(raw["boundaries"], ids: boundaryIDs)
            for slot in boundarySlots where boundaryValues.indices.contains(slot.slot) {
                guard let record = boundaryValues[slot.slot].dict else { continue }
                result.boundaries[slot.id] = ArchiveAnnotationOrigin(owner: topic.id, record: record)
            }
            let summaryValues = raw["summaries"]?.list ?? []
            let children = raw["children"]?.dict?["summary"]?.list ?? []
            let summarySlots = imported["summaries"]
                ?? archiveCompatibleSlots(raw["summaries"], ids: summaryIDs)
            for slot in summarySlots where summaryValues.indices.contains(slot.slot) {
                guard let record = summaryValues[slot.slot].dict else { continue }
                let childSlot = slot.childSlot ?? record["topicId"]?.str.flatMap { target in
                    children.firstIndex { $0.dict?["id"]?.str == target }
                }
                let child = childSlot.flatMap { children.indices.contains($0) ? children[$0].dict : nil }
                result.summaries[slot.id] = ArchiveAnnotationOrigin(owner: topic.id, record: record, child: child)
            }
        }
        return result
    }
}

/// Only non-native (for example noncontiguous) groups need a disk carrier. A
/// same-name vendor value is nested once as original and is never interpreted.
enum ArchiveAnnotationPersistence {
    private static let key = "nativeAnnotationPayloads"
    private static let format = "org.aexus.mindmap.native-annotation-payloads"

    private static func envelope(in app: JSONObject) -> JSONObject? {
        guard let raw = app[key]?.dict, raw["format"]?.str == format,
              raw["version"]?.num == 1,
              ArchiveAnnotationOrigins(raw["records"]) != nil else { return nil }
        return raw
    }

    static func read(in app: JSONObject) -> ArchiveAnnotationOrigins? {
        envelope(in: app).flatMap { ArchiveAnnotationOrigins($0["records"]) }
    }

    static func write(_ origins: ArchiveAnnotationOrigins, in app: inout JSONObject) {
        var raw: JSONObject
        if let previous = envelope(in: app) {
            raw = previous
        } else {
            guard !origins.isEmpty else { return }
            raw = ["format": .string(format), "version": .number(1)]
            raw["original"] = app[key]
        }
        // Keep the envelope even after its live records become empty: original
        // may itself resemble our format and must remain opaque on the next load.
        raw["records"] = origins.json
        app[key] = .object(raw)
    }
}

typealias ArchiveRecord = (id: UUID, value: JSONObject)

func archiveCompatibleSlots(_ value: JSONValue?, ids: Set<UUID>) -> [ArchiveImportSlot] {
    (value?.list ?? []).enumerated().compactMap { slot, value in
        guard let external = value.dict?["id"]?.str, !external.isEmpty else { return nil }
        let id = archiveID(external)
        return ids.contains(id) ? ArchiveImportSlot(slot: slot, id: id) : nil
    }
}

/// Update modeled records in their original positions, retain opaque entries
/// exactly, omit intentionally deleted records, and append only new records.
func archiveMerge(_ value: JSONValue?, slots: [ArchiveImportSlot],
                          updates: [ArchiveRecord]) -> JSONValue? {
    guard value?.list != nil || !updates.isEmpty else { return value }
    let original = value?.list ?? []
    let imported = Dictionary(slots.map { ($0.slot, $0.id) }, uniquingKeysWith: { first, _ in first })
    let indices = Dictionary(grouping: updates.indices, by: { updates[$0].id })
    var cursors: [UUID: Int] = [:]
    var emitted: Set<Int> = []
    var result: [JSONValue] = []
    result.reserveCapacity(original.count + updates.count)
    for (slot, entry) in original.enumerated() {
        guard let id = imported[slot] else {
            result.append(entry)
            continue
        }
        let cursor = cursors[id, default: 0]
        if let candidates = indices[id], cursor < candidates.count {
            let index = candidates[cursor]
            result.append(.object(updates[index].value))
            emitted.insert(index)
            cursors[id] = cursor + 1
        }
    }
    for (index, update) in updates.enumerated() where !emitted.contains(index) {
        result.append(.object(update.value))
    }
    if result.isEmpty, original.isEmpty, value?.list != nil { return .array([]) }
    return result.isEmpty ? nil : .array(result)
}

func archiveOriginal(_ id: UUID, value: JSONValue?, slots: [ArchiveImportSlot]) -> JSONObject? {
    if let entry = slots.first(where: { $0.id == id }), let array = value?.list,
       array.indices.contains(entry.slot) {
        return array[entry.slot].dict
    }
    // Native workbooks can predate this bookkeeping. Only stable external IDs
    // can identify an original record; hashing a missing ID creates a new UUID.
    return objectList(value).first { raw in
        guard let external = raw["id"]?.str, !external.isEmpty else { return false }
        return archiveID(external) == id
    }
}

func archiveRawList(_ values: [JSONValue]) -> JSONValue? {
    values.isEmpty ? nil : .array(values)
}

/// Collect definitions, not arbitrary strings or references, when reserving
/// clone identities. Unknown vendor objects remain outside the native schema.
enum ArchiveNativeDefinitions {
    static func ids(in root: JSONObject, sheet: Bool = false) -> Set<String> {
        var result: Set<String> = []
        var pending: [(JSONObject, Bool)] = [(root, sheet)]
        while let (raw, isSheet) = pending.popLast() {
            if let id = raw["id"]?.str, !id.isEmpty { result.insert(id) }
            if let style = raw["style"]?.dict, style["properties"]?.dict != nil,
               let id = style["id"]?.str, !id.isEmpty { result.insert(id) }
            for key in isSheet ? ["relationships"] : ["boundaries", "summaries"] {
                for record in objectList(raw[key]) {
                    if let id = record["id"]?.str, !id.isEmpty { result.insert(id) }
                    if let style = record["style"]?.dict, style["properties"]?.dict != nil,
                       let id = style["id"]?.str, !id.isEmpty { result.insert(id) }
                }
            }
            if let children = raw["children"]?.dict {
                for key in ["attached", "detached", "summary", "callout"] {
                    pending.append(contentsOf: objectList(children[key]).map { ($0, false) })
                }
            }
        }
        return result
    }
}

/// Allocate summary children across the whole sheet before serializing any
/// parent. One source may move intact or split into several independently
/// editable rich subtrees; opaque references keep their original child.
struct ArchiveAnnotationPlan {
    let origins: ArchiveAnnotationOrigins
    let deferred: ArchiveAnnotationOrigins
    let summaryChildren: [UUID: JSONObject]
    let boundaryIDs: Set<UUID>
    let summaryIDs: Set<UUID>
    let boundariesByOwner: [UUID: [Boundary]]
    let summariesByOwner: [UUID: [Summary]]

    private struct Source: Hashable {
        let owner: UUID
        let childID: String
    }
    private struct Request {
        let id: UUID
        let owner: UUID
        let child: JSONObject
    }
    private struct Variant {
        let owner: UUID
        let child: JSONObject
        var ids: [UUID]
    }

    private static func owners(_ groups: [(UUID, [UUID])], in topics: [Topic]) -> [UUID: UUID] {
        var parents: [UUID: (owner: UUID, index: Int)] = [:]
        for topic in topics {
            for (index, child) in topic.children.enumerated() where parents[child.id] == nil {
                parents[child.id] = (topic.id, index)
            }
        }
        var result: [UUID: UUID] = [:]
        for (id, members) in groups {
            guard let first = members.first, let origin = parents[first],
                  Set(members).count == members.count else { continue }
            let positions = members.compactMap { member -> Int? in
                guard let parent = parents[member], parent.owner == origin.owner else { return nil }
                return parent.index
            }
            guard positions.count == members.count, let a = positions.min(), let b = positions.max(),
                  b - a + 1 == positions.count else { continue }
            result[id] = origin.owner
        }
        return result
    }

    init(sheet: Sheet) {
        let topics = sheet.allTopics
        var origins = ArchiveAnnotationPersistence.read(in: sheet.extras["aexus"]?.dict ?? [:])
            ?? ArchiveAnnotationOrigins()
        if let imported = ArchiveImportState.annotationOrigins(in: sheet.extras) { origins.merge(imported) }
        origins.merge(ArchiveAnnotationOrigins.capture(in: sheet))
        origins.refreshChildren(in: sheet)
        origins.retain(in: sheet)
        self.origins = origins
        let boundaryOwners = Self.owners(sheet.boundaries.map { ($0.id, $0.topics) }, in: topics)
        let summaryOwners = Self.owners(sheet.summaries.map { ($0.id, $0.topics) }, in: topics)
        let boundaryIDs = Set(sheet.boundaries.map(\.id))
        let summaryIDs = Set(sheet.summaries.map(\.id))
        self.boundaryIDs = boundaryIDs
        self.summaryIDs = summaryIDs
        // Index writer candidates by occurrence, not annotation identity. Native
        // files can repeat annotation IDs under distinct parents; an ID->owner
        // map would put both records in the final owner's bucket and delete the
        // earlier imported payload. Repeated topic IDs likewise need every direct
        // parent candidate. The writer's unchanged range() remains authoritative.
        var candidateParents: [UUID: Set<UUID>] = [:]
        for topic in topics {
            for child in topic.children {
                candidateParents[child.id, default: []].insert(topic.id)
            }
        }
        var boundariesByOwner: [UUID: [Boundary]] = [:]
        var summariesByOwner: [UUID: [Summary]] = [:]
        for boundary in sheet.boundaries {
            guard let first = boundary.topics.first else { continue }
            for owner in candidateParents[first] ?? [] {
                boundariesByOwner[owner, default: []].append(boundary)
            }
        }
        for summary in sheet.summaries {
            guard let first = summary.topics.first else { continue }
            for owner in candidateParents[first] ?? [] {
                summariesByOwner[owner, default: []].append(summary)
            }
        }
        self.boundariesByOwner = boundariesByOwner
        self.summariesByOwner = summariesByOwner
        var deferred = origins
        deferred.boundaries = origins.boundaries.filter { boundaryOwners[$0.key] == nil }
        deferred.summaries = origins.summaries.filter { summaryOwners[$0.key] == nil }
        self.deferred = deferred

        var currentChildren: [Source: JSONObject] = [:]
        var opaqueSources: Set<Source> = []
        var currentIDs = ArchiveNativeDefinitions.ids(in: sheet.extras, sheet: true)
        for topic in topics {
            currentIDs.insert(topic.foreignID ?? topic.id.uuidString)
            currentIDs.formUnion(ArchiveNativeDefinitions.ids(in: topic.extras))
            var raw = topic.extras
            let imported = ArchiveImportState.take(scope: "topic", from: &raw) ?? [:]
            let records = raw["summaries"]?.list ?? []
            let children = raw["children"]?.dict?["summary"]?.list ?? []
            let slots = imported["summaries"]
                ?? archiveCompatibleSlots(raw["summaries"], ids: summaryIDs)
            let modeledRecords = Set(slots.map(\.slot))
            let modeledChildren = Set(slots.compactMap { slot -> Int? in
                if let index = slot.childSlot, children.indices.contains(index) { return index }
                guard records.indices.contains(slot.slot),
                      let target = records[slot.slot].dict?["topicId"]?.str else { return nil }
                return children.firstIndex { $0.dict?["id"]?.str == target }
            })
            for (index, value) in children.enumerated() {
                guard let child = value.dict, let id = child["id"]?.str, !id.isEmpty else { continue }
                let source = Source(owner: topic.id, childID: id)
                currentChildren[source] = child
                if !modeledChildren.contains(index) { opaqueSources.insert(source) }
            }
            for (index, value) in records.enumerated() where !modeledRecords.contains(index) {
                if let id = value.dict?["topicId"]?.str {
                    opaqueSources.insert(Source(owner: topic.id, childID: id))
                }
            }
        }

        var reserved = currentIDs
        for origin in Array(origins.boundaries.values) + Array(origins.summaries.values) {
            reserved.formUnion(ArchiveNativeDefinitions.ids(in: origin.record))
            if let child = origin.child { reserved.formUnion(ArchiveNativeDefinitions.ids(in: child)) }
        }
        func freshID(_ id: UUID) -> String {
            let base = id.uuidString + "-topic"
            var candidate = base
            var suffix = 1
            while reserved.contains(candidate) {
                candidate = base + "-" + String(suffix)
                suffix += 1
            }
            reserved.insert(candidate)
            return candidate
        }
        func canonical(_ original: JSONObject, id: String, title: String? = nil) -> JSONObject {
            var child = original
            child["id"] = .string(id)
            if let title { child["title"] = .string(title) }
            child["titleUnedited"] = nil
            return child
        }

        var requests: [Source: [Request]] = [:]
        var sourceOrder: [Source] = []
        for summary in sheet.summaries {
            guard let owner = summaryOwners[summary.id] else { continue }
            let origin = origins.summaries[summary.id]
            let nativeID = origin?.child?["id"]?.str ?? origin?.record["topicId"]?.str
            let sourceID = nativeID.flatMap { $0.isEmpty ? nil : $0 }
                ?? (summary.id.uuidString + "-topic")
            let source = Source(owner: origin?.owner ?? owner, childID: sourceID)
            if requests[source] == nil { sourceOrder.append(source) }
            let child = canonical(origin?.child ?? [:], id: sourceID, title: summary.title)
            requests[source, default: []].append(Request(id: summary.id, owner: owner, child: child))
        }

        var childrenBySummary: [UUID: JSONObject] = [:]
        var allocatedRootIDs: Set<String> = []
        for source in sourceOrder {
            let group = requests[source] ?? []
            var variants: [Variant] = []
            for request in group {
                if let index = variants.firstIndex(where: { $0.owner == request.owner && $0.child == request.child }) {
                    variants[index].ids.append(request.id)
                } else {
                    variants.append(Variant(owner: request.owner, child: request.child, ids: [request.id]))
                }
            }
            let original = currentChildren[source].map { canonical($0, id: source.childID) }
            var primary: Int?
            if opaqueSources.contains(source) {
                primary = variants.firstIndex { $0.owner == source.owner && $0.child == original }
            } else {
                primary = variants.firstIndex { $0.owner == source.owner && $0.child == original }
                    ?? variants.firstIndex { $0.owner == source.owner }
                    ?? variants.indices.first
            }
            // A cached child may have been moved elsewhere by an external editor.
            // Reuse its ID only when this source still owns that native definition.
            if (currentIDs.contains(source.childID) && currentChildren[source] == nil) ||
                allocatedRootIDs.contains(source.childID) {
                primary = nil
            }
            for (index, variant) in variants.enumerated() {
                var child = variant.child
                if index != primary {
                    let seed = variant.ids[0]
                    while true {
                        let id = freshID(seed)
                        let copy = ArchiveClonePreparation.splitNativeTopic(child, to: id, in: sheet.id)
                        let definitions = ArchiveNativeDefinitions.ids(in: copy)
                        // Root was just reserved; all other copied definitions
                        // must avoid every live or deferred native identity too.
                        if definitions.subtracting([id]).isDisjoint(with: reserved) {
                            child = copy
                            reserved.formUnion(definitions)
                            break
                        }
                    }
                } else {
                    reserved.formUnion(ArchiveNativeDefinitions.ids(in: child))
                }
                if let id = child["id"]?.str { allocatedRootIDs.insert(id) }
                for id in variant.ids { childrenBySummary[id] = child }
            }
        }
        summaryChildren = childrenBySummary
    }
}
